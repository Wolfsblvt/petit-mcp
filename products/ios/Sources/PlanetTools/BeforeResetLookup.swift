import Foundation
import MCP
import PlanetCore

enum BeforeResetLookup {
    private static let dateTime: Value = ["type": "string", "format": "date-time"]
    private static let source: Value = ["type": "string", "enum": ["player_report", "screenshot"]]
    private static let count: Value = ["type": "integer", "minimum": 0]
    private static let clockFields: [String: Value] = [
        "game_server": ["type": "string", "enum": .array(BeforeResetGuide.Server.allCases.map { .string($0.rawValue) })],
        "local_timezone": ["type": "string", "description": "IANA name. Uses this device’s time zone when omitted."],
        "next_reset_at": dateTime, "game_date": ["type": "string", "format": "date"],
    ]
    private static let snowFields: [String: Value] = [
        "source": source, "observed_at": dateTime,
        "snow_on_ground": ["type": "boolean"], "building_unlocked": ["type": "boolean"],
        "built_this_game_day": count, "snowmen_placed": count, "free_placements": count,
    ]
    private static let checklistFields: [String: Value] = [
        "source": source, "observed_at": dateTime,
        "tasks": ["type": "array", "items": DailyLookup.taskSchema(additional: [
            "done": ["type": "boolean"], "confirmed_at": dateTime,
        ])],
    ]

    static let tool = Tool(name: "plan_before_reset", title: "What should I do before reset?",
        description: "Order actually reported Snowfall tasks, snowman builds and a sale by deadline. Supply the selected game server or a reported reset time with an offset. Give timestamps from confirmed screenshots, finished tasks only when checked, and quantities available to sell. Prices are compared only from the device’s saved market display.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["clock"], "properties": [
            "clock": ["type": "object", "additionalProperties": false, "properties": .object(clockFields)],
            "minutes": ["type": "integer", "minimum": 1, "maximum": 1440],
            "snow": ["type": "object", "additionalProperties": false, "properties": .object(snowFields)],
            "checklist": ["type": "object", "additionalProperties": false, "required": ["tasks"], "properties": .object(checklistFields)],
            "harvest": CropBagTools.harvestSchema, "home_only": CropBagTools.homeOnly,
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    struct Reply {
        let text: String
        let quoteEnd: Date?
    }

    static func run(_ args: [String: Value], reader: CatalogueReader, shop: HomeShopReading?, at now: Date) async throws -> Reply {
        guard args.keys.allSatisfy({ ["clock", "minutes", "snow", "checklist", "harvest", "home_only"].contains($0) }),
              case .object(let clock) = args["clock"],
              clock.keys.allSatisfy({ clockFields[$0] != nil }) else {
            throw MCPError.invalidParams("Supply the game clock and only the reports you want to use.")
        }
        let server: BeforeResetGuide.Server?
        if let value = clock["game_server"] {
            guard case .string(let name) = value, let match = BeforeResetGuide.Server(rawValue: name) else {
                throw MCPError.invalidParams("Choose the player’s game server.")
            }
            server = match
        } else { server = nil }
        let local: TimeZone
        if let value = clock["local_timezone"] {
            guard case .string(let name) = value, let zone = TimeZone(identifier: name) else {
                throw MCPError.invalidParams("Use a local time zone such as Europe/Berlin.")
            }
            local = zone
        } else { local = .current }
        let minutes = try LocalPlanetSession.visitMinutes(args["minutes"])
        let reportedReset = try time(clock["next_reset_at"], label: "next reset")
        let plan = BeforeResetGuide(now: now, server: server, localZone: local, reportedReset: reportedReset)
        var gameDate = plan.gameDate
        if let value = clock["game_date"] {
            guard case .string(let date) = value, NeighborGuide.BirthdayCalendar.gameDate(date) != nil else {
                throw MCPError.invalidParams("Use YYYY-MM-DD for the in-game date.")
            }
            gameDate = gameDate ?? date
        }
        async let cropWindows = rotations(starting: gameDate, plan: plan, reader: reader)

        var details = ["Local time · \(local.identifier)"]
        var actions: [BeforeResetGuide.Action] = []
        if let reset = plan.reset {
            let basis = plan.usedReportedReset ? "player report" : "published server schedule"
            details.append("Next game reset · \(plan.local(reset)) · \(basis)")
        } else {
            details.append("Next game reset unconfirmed.")
            actions.append(.init("Check the game server or give the next reset time shown in game.", by: nil))
        }
        if reportedReset != nil && !plan.usedReportedReset {
            details.append("Check the reported reset again. It falls outside the next game day.")
        }
        if let priceUpdate = plan.nextListedPriceUpdate {
            details.append("Next published price update · \(plan.local(priceUpdate)). Check the expiry on the actual bid.")
        }
        if let value = args["snow"] {
            guard case .object(let fields) = value, fields.keys.allSatisfy({ snowFields[$0] != nil }),
                  let report = try? JSONDecoder().decode(BeforeResetGuide.SnowReport.self, from: JSONEncoder().encode(fields)),
                  report.countsAreNonnegative else {
                throw MCPError.invalidParams("Supply the known snow conditions and nonnegative whole counts.")
            }
            let evidence = try time(fields["observed_at"], label: "snow report")
            let snow = plan.snow(report, observedAt: evidence)
            details += [snow.detail, BeforeResetGuide.snowSource, BeforeResetGuide.cleanupSource]
            if let action = snow.action { actions.append(action) }
        }
        if let value = args["checklist"] {
            let result = try await footprints(value, plan: plan, reader: reader)
            details += result.details
            if let action = result.action { actions.append(action) }
        }
        var quoteEnd: Date?
        let requestedTravel = try CropBagTools.travel(args)
        if let value = args["harvest"] {
            let harvest = try CropBagTools.harvestStacks(value)
            if let shop {
                var travel = requestedTravel
                // A bid with an undated board cannot compete on an exact deadline. Keep a usable home quote.
                let awayCurrent = shop.board.map { board in
                    board.observedAt <= now && board.endsAt.map { now < $0 } == true
                } ?? false
                if !travel.homeOnly && !awayCurrent {
                    travel.homeOnly = true
                    details.append("The saved crop board has no current confirmed expiry. Check a fresh board for away bids.")
                }
                let advice = shop.harvestAdvice(harvest, at: now, travel: travel)
                details += ["Saved device Starmigo display · the display has no planet ID.", advice.text]
                if let breakdown = advice.harvest, breakdown.total != nil {
                    quoteEnd = breakdown.endsAt
                    actions.append(.init("Recheck the displayed bid. " + breakdown.headline, by: quoteEnd))
                } else {
                    actions.append(.init("Check the missing or expired prices before choosing a sale.", by: nil))
                }
            } else {
                actions.append(.init("Read a current Starmigo display before pricing those crops.", by: nil))
            }
        }
        details += try await cropWindows
        if actions.isEmpty {
            actions.append(.init("Check unfinished Footprints and unclaimed daily rewards.", by: plan.reset))
        }
        details += [BeforeResetGuide.resetSource,
                    "Featured crops are a published rotation. The saved bid and its own expiry determine a sale. Check the game clock and task durations."]
        return .init(text: (plan.ordered(actions, minutes: minutes) + details).joined(separator: "\n\n"), quoteEnd: quoteEnd)
    }

    private static func time(_ value: Value?, label: String) throws -> Date? {
        guard let value else { return nil }
        guard case .string(let stamp) = value, let instant = PlanetReading.instant(stamp) else {
            throw MCPError.invalidParams("Use a time with an explicit UTC offset for the \(label).")
        }
        return instant
    }

    private static func footprints(_ value: Value, plan: BeforeResetGuide, reader: CatalogueReader) async throws
        -> (details: [String], action: BeforeResetGuide.Action?) {
        guard case .object(let checklist) = value, checklist.keys.allSatisfy({ checklistFields[$0] != nil }),
              case .array(let tasks) = checklist["tasks"],
              case .string(let source) = checklist["source"] ?? .string("player_report"),
              source == "player_report" || source == "screenshot" else {
            throw MCPError.invalidParams("Supply the reported tasks, their source and any observation time.")
        }
        let observedAt = try time(checklist["observed_at"], label: "task report")
        var open: [Value] = []
        var recheck = false
        for task in tasks {
            guard case .object(var fields) = task else { throw MCPError.invalidParams("Give each task by board and title.") }
            let done = fields.removeValue(forKey: "done")
            let stamp = try time(fields.removeValue(forKey: "confirmed_at"), label: "task confirmation") ?? observedAt
            let (board, _, _) = try DailyLookup.parseTask(.object(fields))
            guard board == .footprints || board == .starter else { continue }
            if let done {
                guard case .bool(let confirmedDone) = done else { throw MCPError.invalidParams("Use a checked true or false for done.") }
                if confirmedDone { continue }
            }
            if (source == "screenshot" && done == nil) || !(stamp.map(plan.isCurrentReport) ?? (source == "player_report")) {
                recheck = true
                continue
            }
            open.append(.object(fields))
        }
        guard Snowfall.start <= plan.now && plan.now < Snowfall.end else {
            return (["The Season of Snowfall is outside its published window.", Snowfall.notice.absoluteString], nil)
        }
        let end = min(plan.reset ?? Snowfall.end, Snowfall.end)
        var details = [Snowfall.notice.absoluteString, DailyGuide.source.absoluteString]
        if recheck { details.append("Recheck older or unclear Footprints before relying on them.") }
        do {
            let guide = try await DailyGuide.load(using: reader)
            let selection = try DailyLookup.select(open, in: guide)
            details += [guide.offlineNotice].compactMap { $0 } + selection.questions
            if let eligible = Snowfall.Footprints(guide.activities(openIDs: selection.ids)) {
                details += [eligible.summary, eligible.details]
                return (details, .init("Do a confirmed open Snowfall Footprint for its listed Archiboo reward.", by: end))
            }
            recheck = recheck || !selection.questions.isEmpty
        } catch {
            try Task.checkCancellation()
            details.append("Footprints reference unavailable.")
            recheck = true
        }
        let check = recheck ? BeforeResetGuide.Action("Check open Footprints and their rewards in game.", by: end) : nil
        return (details, check)
    }

    private static func rotations(starting: String?, plan: BeforeResetGuide, reader: CatalogueReader) async throws -> [String] {
        guard let starting else { return [] }
        do {
            let calendar = try await reader.gameCalendar(starting: starting)
            let lines = calendar.market.compactMap { window -> String? in
                let crops = window.featuredCrops.joined(separator: ", ")
                guard !crops.isEmpty else { return nil }
                guard let start = plan.dateFromServerClock(window.start),
                      let last = plan.dateFromServerClock(window.end) else {
                    return "Published rotation · \(crops) · \(window.start) to \(window.end) in game-server time"
                }
                let end = last.addingTimeInterval(1)
                guard end > plan.now else { return nil }
                let label = start <= plan.now ? "Current rotation" : "Next rotation"
                return "\(label) · \(crops) · \(plan.local(start)) until \(plan.local(end))"
            }
            return ["Miracle Parade · https://miracleparade.com/calendar"] + lines.prefix(2)
        } catch {
            try Task.checkCancellation()
            return ["Featured-crop calendar unavailable. Check the game rotation separately from your bid."]
        }
    }
}
