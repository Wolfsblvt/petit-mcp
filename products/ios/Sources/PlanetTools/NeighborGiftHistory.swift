import Foundation
import MCP
import PlanetCore

enum NeighborGiftHistory {
    private static let identity: [String: Value] = [
        "name": ["type": "string", "minLength": 1],
        "visited_at": ["type": "string", "description": "Exact gift time, including UTC or a time zone offset."],
        "gifted_on": ["type": "string", "description": "Local calendar date YYYY-MM-DD when the time is unknown."],
        "time_zone": ["type": "string", "description": "IANA time zone for gifted_on, such as America/New_York."]
    ]

    static let record = Tool(name: "record_neighbor_gift", title: "Remember a gift I gave",
        description: "When asked, record an actual gift for the selected planet. Use gifted_on with time_zone when the player knows only the day. Reuse the Neighbor and date/time identity to correct a report. A planned gift or ordinary chat is separate.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["name", "gift"],
            "properties": .object(identity.merging([
                "gift": ["type": "string", "minLength": 1, "description": "Exact item name or public item ID."],
                "gift_source": ["type": "string", "enum": ["player_report", "screenshot"]],
                "note": ["type": "string", "maxLength": 1500]
            ]) { _, supplied in supplied })],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let list = Tool(name: "list_neighbor_gifts", title: "What did I give before?",
        description: "Recall gifts actually reported for the selected planet, most recent day or time first. Optionally select one Neighbor or page with offset.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "name": ["type": "string", "minLength": 1], "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let forget = Tool(name: "forget_neighbor_gift", title: "Forget a gift report",
        description: "When asked, remove one actual gift report on the selected planet. Use the Neighbor and its exact time or date/time-zone from list_neighbor_gifts.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["name"], "properties": .object(identity)],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    private static func timing(_ args: [String: Value]) throws -> ReportedGift.Timing {
        if case .string(let stamp) = args["visited_at"], args["gifted_on"] == nil, args["time_zone"] == nil,
           let instant = PlanetReading.instant(stamp) { return .instant(instant) }
        if args["visited_at"] == nil, case .string(let day) = args["gifted_on"], case .string(let zone) = args["time_zone"] {
            let timing = ReportedGift.Timing.day(date: day, timeZone: zone)
            if timing.dayBounds != nil { return timing }
        }
        throw MCPError.invalidParams("Give an exact gift time with its offset, or a valid local gift date and IANA time zone.")
    }

    static func save(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                     showTranslation: Bool) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ identity[$0] != nil || ["gift", "gift_source", "note"].contains($0) }),
              case .string(let name) = args["name"], case .string(let gift) = args["gift"],
              case .string(let origin) = args["gift_source"] ?? .string("player_report"), let source = ReportedGift.Source(rawValue: origin),
              case .string(let note) = args["note"] ?? .string("") else {
            throw MCPError.invalidParams("Give the Neighbor and actual gift. Supply a screenshot source only for a confirmed history entry.")
        }
        let report = ReportedGift(name: name, gift: gift, timing: try timing(args), source: source, note: note)
        do { try await journal.recordGift(report, in: scope) }
        catch PlayGoalJournal.InputError.invalidVisit { throw MCPError.invalidParams("Choose a planet and a valid date for a gift already given.") }
        let player = AdviceLanguage.player
        let display = showTranslation ? player.tools("Recorded gift · %@", report.report(copy: .player)) + "\n"
            + player.tools("Ask me to remove this gift report to take it back.") : nil
        return ("Recorded gift · " + report.report, display)
    }

    static func history(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                        copy: AdviceLanguage = .tool) async throws -> String {
        guard args.keys.allSatisfy(["name", "offset"].contains), case .string(let name) = args["name"] ?? .string(""),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use an optional Neighbor name and a nonnegative offset.")
        }
        let reports = try await journal.read(scope).giftReports
            .filter { name.isEmpty || $0.name.caseInsensitiveCompare(name) == .orderedSame }
            .sorted { ($0.timing.earliest ?? .distantPast) > ($1.timing.earliest ?? .distantPast) }
        let page = reports.dropFirst(offset).prefix(20)
        guard !page.isEmpty else { return copy.tools("No gift reports on this page.") }
        let lines = page.map { $0.report(copy: copy) }
        let remaining = reports.count - offset
        let next = copy == .player ? copy.tools("Ask me for earlier gift reports.") : copy.tools("Next offset: %@", offset + page.count)
        return (remaining > page.count ? lines + [next] : lines).joined(separator: "\n")
    }

    static func remove(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                       showTranslation: Bool) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ identity[$0] != nil }), case .string(let name) = args["name"], !name.isEmpty else {
            throw MCPError.invalidParams("Give the Neighbor and the date or exact time of the report to forget.")
        }
        let removed = try await journal.forgetGift(name: name, timing: try timing(args), in: scope)
        let key = removed ? "Removed the gift report for %@." : "No matching gift report for %@."
        let player = AdviceLanguage.player
        let restore = removed ? " " + player.tools("Tell me what you gave and when to record the gift again.") : ""
        return (AdviceLanguage.tool.tools(key, name), showTranslation ? player.tools(key, name) + restore : nil)
    }

    static func roundReport(_ round: NeighborRound, plan: PlayGoals, since cutoff: Date, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        var lines = [copy.tools("Gift round since %@ · %@ · %@", copy.stamp(cutoff), round.card.source, copy.stamp(round.card.observedAt))]
        if let warning = plan.laterGiftWarning(copy: copy) { lines.append(warning) }
        for stop in round.stops {
            let label = round.card.roster?.label(for: stop.name, names: names, copy: copy) ?? names.neighbor(named: stop.name)
            switch plan.giftTiming(for: stop.name, since: cutoff) {
            case .recorded: lines.append(copy.tools("%@ · Gift already reported this round.", label))
            case .checkGift: lines.append(copy.tools("%@ · A date-only report overlaps the start. Check whether the gift already counts.", label))
            case .unreported: lines.append(copy.tools("%@ · No gift confirmed for this round.", label))
            }
        }
        let goals = round.remainingGiftIDs(in: plan, since: cutoff)
        if !goals.isEmpty {
            lines.append(copy.tools("Packing check for open gift goals. Confirm uncertain stops in game before using a gift."))
            lines.append(plan.packRecipes([], giftGoals: goals, names: names, copy: copy).report)
        }
        lines.append(copy.tools("Check the in-game task counter for actual credit."))
        return lines.joined(separator: "\n")
    }
}
