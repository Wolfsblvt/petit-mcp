import Foundation
import MCP
import PlanetCore

enum BeforeResetLookup {
    private static let dateTime: Value = ["type": "string", "format": "date-time"]
    private static let source: Value = ["type": "string", "enum": ["player_report", "screenshot"]]
    private static let count: Value = ["type": "integer", "minimum": 0]
    static let clockFields: [String: Value] = [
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
        description: "Order confirmed Footprints, potential snowman builds, remaining Neighbor visits and a sale by deadline. On a selected planet, use its saved Footprints, bag, roster and gift reports unless the player supplies a checklist or already-free harvest. Protect open recipe and gift goals, and keep additional minimum crop quantities by exact market ID. The planet’s own game server sets the reset unless the player gives another or a reported reset time with an offset. With an unknown server, supply the in-game date in clock to see the featured crops in game-server time. Set use_saved_plan to false for a typed-only plan. Give timestamps from screenshots and mark tasks done only when checked.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "clock": ["type": "object", "additionalProperties": false, "properties": .object(clockFields)],
            "minutes": ["type": "integer", "minimum": 1, "maximum": 1440],
            "return_at": ["type": "string", "format": "date-time",
                          "description": "Optional next return time with a UTC offset. A deadline at this exact time has passed before return."],
            "snow": ["type": "object", "additionalProperties": false, "properties": .object(snowFields)],
            "checklist": ["type": "object", "additionalProperties": false, "required": ["tasks"], "properties": .object(checklistFields)],
            "harvest": CropBagTools.harvestSchema, "home_only": CropBagTools.homeOnly,
            "keep": CropBagTools.keepSchema, "use_saved_plan": ["type": "boolean"],
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    struct Reply {
        let text: String
        let quoteEnd: Date?
        let card: AnswerCard
    }

    /// A chosen planet already says which game server it lives on. What the player reports about the clock wins.
    static func homeClock(_ arguments: [String: Value]?, role: PlanetReading.Role?) -> [String: Value] {
        var arguments = arguments ?? [:]
        let ownDay = ["gifted_since", "game_day"].contains { arguments[$0] != nil } || arguments["use_saved_plan"] == .bool(false)
        guard !ownDay, let home = ShoppingLookup.gameServer(role),
              case .object(var clock) = arguments["clock"] ?? .object([:]), clock["game_server"] == nil else { return arguments }
        clock["game_server"] = .string(home.rawValue)
        arguments["clock"] = .object(clock)
        return arguments
    }

    /// Read the same game clock for reset planning and gift rounds.
    static func clockPlan(_ fields: [String: Value], at now: Date, language: AdviceLanguage = .tool) throws -> BeforeResetGuide {
        guard fields.keys.allSatisfy({ clockFields[$0] != nil }) else {
            throw MCPError.invalidParams("Choose the game's server, local time zone or reported reset.")
        }
        let server: BeforeResetGuide.Server?
        if let value = fields["game_server"] {
            guard case .string(let name) = value, let match = BeforeResetGuide.Server(rawValue: name) else {
                throw MCPError.invalidParams("Choose the player’s game server.")
            }
            server = match
        } else { server = nil }
        let local: TimeZone
        if let value = fields["local_timezone"] {
            guard case .string(let name) = value, let zone = TimeZone(identifier: name) else {
                throw MCPError.invalidParams("Use a local time zone such as Europe/Berlin.")
            }
            local = zone
        } else { local = .current }
        return BeforeResetGuide(now: now, server: server, localZone: local,
                                reportedReset: try time(fields["next_reset_at"], label: "next reset"), language: language)
    }

    /// What an open cooking Footprint needs to name a dish: the saved plan, the recipe reference and the player's minimums.
    private struct Kitchen {
        let plan: PlayGoals
        let recipes: RecipeGuide
        let minimums: [String: Int]
    }

    static func run(_ args: [String: Value], reader: CatalogueReader, recipes: RecipeGuide, shop: HomeShopReading?,
                    playerPlan: PlayGoals? = nil, roster: PlanetReading? = nil, at now: Date,
                    sample: Bool, shopUnavailable: Bool, language: AdviceLanguage = .tool) async throws -> Reply {
        guard args.keys.allSatisfy({ ["clock", "minutes", "return_at", "snow", "checklist", "harvest", "home_only", "keep", "use_saved_plan"].contains($0) }),
              case .object(let clock) = args["clock"] ?? .object([:]),
              case .bool(let useSaved) = args["use_saved_plan"] ?? .bool(true) else {
            throw MCPError.invalidParams("Choose the game clock, saved plan and reports you want to use.")
        }
        let saved: PlayGoals?
        var nameNote: String?
        if useSaved, let playerPlan {
            let named = await reader.naming(playerPlan)
            saved = named.plan
            nameNote = named.note
        } else { saved = nil }
        let keep = try CropBagTools.quantitiesToKeep(args["keep"])
        if !keep.isEmpty && (saved == nil || args["harvest"] != nil) {
            throw MCPError.invalidParams("Use keep for the selected planet’s saved bag, or report only quantities already available to sell.")
        }
        let plan = try clockPlan(clock, at: now, language: language)
        let kitchen = saved.map { Kitchen(plan: $0, recipes: recipes, minimums: keep) }
        let local = plan.localZone
        let minutes = try LocalPlanetSession.visitMinutes(args["minutes"]) ?? saved?.minutes
        let returnAt = try time(args["return_at"], label: "return time")
        guard returnAt.map({ $0 > now }) ?? true else {
            throw MCPError.invalidParams("Choose a return time in the future.")
        }
        var gameDate = plan.gameDate
        if let value = clock["game_date"] {
            guard case .string(let date) = value, NeighborGuide.BirthdayCalendar.gameDate(date) != nil else {
                throw MCPError.invalidParams("Use YYYY-MM-DD for the in-game date.")
            }
            gameDate = gameDate ?? date
        }
        async let cropWindows = rotations(starting: gameDate, plan: plan, reader: reader)

        var details = [language.tools("Local time · %@", local.identifier)]
        if let nameNote { details.append(nameNote) }
        let activities = plan.eventActivityPlan(returnAt: returnAt)
        var actions = activities.actions
        details += activities.details
        if let reset = plan.reset {
            let basis = plan.usedReportedReset ? language.tools("player report") : language.tools("published server schedule")
            details.append(language.tools("Next game reset · %@ · %@", plan.local(reset), basis))
            if let words = plan.inWords { details.append(words) }
        } else {
            details.append(language.tools("Next game reset unconfirmed."))
            actions.append(.init(language.tools("Check the game server or give the next reset time shown in game."), by: nil, needsCheck: true,
                cardTitle: String(localized: "Check the game server or the reset time shown in game", bundle: .module)))
        }
        if clock["next_reset_at"] != nil && !plan.usedReportedReset {
            details.append(language.tools("Check the reported reset again. It falls outside the next game day."))
        }
        if let priceUpdate = plan.nextListedPriceUpdate {
            details.append(language.tools("Next published price update · %@. Check the expiry on the actual bid.", plan.local(priceUpdate)))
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
            let result = try await footprints(value, plan: plan, reader: reader, kitchen: kitchen)
            details += result.details
            if let action = result.action { actions.append(action) }
        } else if let checklist = saved?.checklist {
            let result = try await savedFootprints(checklist, plan: plan, reader: reader, kitchen: kitchen)
            details += result.details
            if let action = result.action { actions.append(action) }
        }
        if let saved, let visits = remainingVisits(saved, card: roster, plan: plan, at: now) {
            details += visits.details
            if let action = visits.action { actions.append(action) }
        }
        var quoteEnd: Date?
        if args["harvest"] != nil || saved?.cropBag.isEmpty == false ||
            saved?.harvestCountsWithoutMarketGrade.isEmpty == false || !keep.isEmpty {
            let sale = try await saleAdvice(args, shop: shop, saved: saved, keep: keep, reader: reader, at: now, language: language)
            details += sale.details
            if let quote = sale.quote {
                quoteEnd = quote.endsAt
                actions.append(.init(language.tools("Recheck the displayed bid. ") + quote.headline, by: quote.endsAt,
                    cardTitle: String(localized: "Recheck the displayed crop bid before selling", bundle: .module)))
            } else {
                actions.append(.init(language.tools("Check the saved counts, required reserves or current bids before choosing a sale."), by: nil, needsCheck: true,
                    cardTitle: String(localized: "Check counts, reserves and bids before selling", bundle: .module)))
            }
        }
        details += try await cropWindows
        // An undated count or price check leaves the daily reminder in place.
        let resetPassesBeforeReturn = plan.reset.map { reset in returnAt.map { reset <= $0 } ?? false } ?? false
        if actions.isEmpty || (plan.reset != nil && actions.allSatisfy { $0.deadline == nil })
            || (resetPassesBeforeReturn && !plan.hasConfirmedDailyAction(atResetAmong: actions)) {
            actions.append(.init(language.tools("Check unfinished Footprints and unclaimed daily rewards."), by: plan.reset, needsCheck: true,
                cardTitle: String(localized: "Check unfinished Footprints and unclaimed daily rewards", bundle: .module)))
        }
        details += [BeforeResetGuide.resetSource,
                    language.tools("Featured crops are a published rotation. The saved bid and its own expiry determine a sale. Check the game clock and task durations.")]
        return .init(text: (plan.ordered(actions, minutes: minutes, returnAt: returnAt) + details).joined(separator: "\n\n"),
                     quoteEnd: quoteEnd, card: plan.card(actions, minutes: minutes, returnAt: returnAt, sample: sample,
                                                        shopUnavailable: shopUnavailable))
    }

    /// Name roster Neighbors with no gift reported since reset. Presence still needs a look in game.
    private static func remainingVisits(_ saved: PlayGoals, card: PlanetReading?, plan: BeforeResetGuide, at now: Date)
        -> (details: [String], action: BeforeResetGuide.Action?)? {
        let language = plan.language
        let gifts = saved.laterGiftWarning(at: max(now, .now)).map { [$0] } ?? []
        guard let start = plan.gameDayStart, let card, let names = card.roster?.names, !names.isEmpty else {
            return gifts.isEmpty ? nil : (gifts, nil)
        }
        var seen = Set<String>()
        var remaining: [String] = []
        var unclear: [String] = []
        for name in names where seen.insert(name.lowercased()).inserted {
            switch saved.giftTiming(for: name, since: start, through: max(now, .now)) {
            case .unreported: remaining.append(name)
            case .checkGift: unclear.append(name)
            case .recorded: break
            }
        }
        func listed(_ names: [String]) -> String {
            names.prefix(5).joined(separator: ", ") + (names.count > 5 ? language.tools(" and %@ more", names.count - 5) : "")
        }
        var details = [language.tools("Neighbor roster · %@ · %@. Presence and gift eligibility need a check in game.", card.source, card.observedAt.ISO8601Format())] + gifts
        if !unclear.isEmpty { details.append(language.tools("Check whether an earlier gift already counts today · ") + listed(unclear)) }
        if !remaining.isEmpty {
            let names = listed(remaining)
            let cardNames = Array(remaining.prefix(5)).formatted(.list(type: .and).locale(PlayerLanguage.locale))
            let title = String(localized: "No gift reported since reset · \(cardNames)", bundle: .module)
            return (details, .init(language.tools("Visit %@. No gift is reported since reset. Plan the gift round to choose what to pack.", names),
                                   by: plan.reset, needsCheck: true, cardTitle: title))
        }
        if !unclear.isEmpty {
            let names = Array(unclear.prefix(5)).formatted(.list(type: .and).locale(PlayerLanguage.locale))
            return (details, .init(language.tools("Check whether %@ still takes a gift today.", listed(unclear)), by: plan.reset, needsCheck: true,
                cardTitle: String(localized: "Check who can still take a gift · \(names)", bundle: .module)))
        }
        return (details + [language.tools("Gifts are reported for every named Neighbor since reset.")], nil)
    }

    private static func saleAdvice(_ args: [String: Value], shop: HomeShopReading?, saved: PlayGoals?, keep: [String: Int],
                                   reader: CatalogueReader, at now: Date, language: AdviceLanguage) async throws
        -> (details: [String], quote: MarketAdvice.TimedQuote?) {
        var details: [String] = []
        var travel = try CropBagTools.travel(args)
        if let shop {
            details.append(language.tools("Saved device Starmigo display · the display has no planet ID."))
            // A board with no current deadline cannot compete with the valid home quote.
            let awayCurrent = shop.board.map { board in
                board.observedAt <= now && board.endsAt.map { now < $0 } == true
            } ?? false
            if !travel.homeOnly && !awayCurrent {
                travel.homeOnly = true
                details.append(language.tools("The saved crop board has no current confirmed expiry. Check a fresh board for away bids."))
            }
        }
        if let value = args["harvest"] {
            let harvest = try CropBagTools.harvestStacks(value)
            guard let shop else { return ([language.tools("Read a current Starmigo display before pricing those crops.")], nil) }
            let names = language == .player ? await reader.displayNames() : GameNames()
            let advice = shop.harvestAdvice(harvest, at: now, travel: travel, names: names, language: language)
            return (details + [advice.text], advice.timedQuote)
        }
        guard let saved else { return (details, nil) }
        let plan = if shop != nil { try await reader.marketSalePlan(saved) } else { saved }
        let marketIDs = Set(plan.cropBag.map(\.itemID))
        let competingGoals = plan.openPackingGoals.filter { goal in
            // An unknown recipe can still use crops. An exact unrelated requirement cannot spend this bag.
            guard !goal.packingItems.isEmpty else { return true }
            return goal.packingItems.contains { item in
                if let marketID = goal.marketIDs?[item.id] { return marketIDs.contains(marketID) }
                return item.id.hasPrefix("crop.") || item.id.hasPrefix("forage.")
            }
        }
        let names = language == .player ? await reader.displayNames() : GameNames()
        let advice = plan.bagSaleAdvice(using: shop, keep: keep, reserveVisit: false,
                                        reserveGoalIDs: Set(competingGoals.map(\.id)), at: now, travel: travel,
                                        confirmedBy: max(now, .now), names: names, language: language)
        return (details + [advice.text], advice.timedQuote)
    }

    private static func savedFootprints(_ checklist: DailyGuide.Checklist, plan: BeforeResetGuide, reader: CatalogueReader,
                                        kitchen: Kitchen?) async throws
        -> (details: [String], action: BeforeResetGuide.Action?) {
        let language = plan.language
        let tasks = checklist.footprints(since: plan.gameDayStart, through: plan.now)
        var details = [language.tools("Saved Footprints · checklist first saved %@.", checklist.savedAt.ISO8601Format())]
        if let offlineNotice = checklist.offlineNotice { details.append(offlineNotice) }
        if tasks.needsRecheck {
            details.append(language.tools("Recheck Footprints from another game day or screenshots with an unknown capture time."))
        }
        let gameLanguage = language == .player ? GameLanguage.selected : .eng
        let catalogue = gameLanguage != .eng && !tasks.open.isEmpty
            ? try? await DailyGuide.load(using: reader, language: gameLanguage.rawValue) : nil
        try Task.checkCancellation()
        let opportunity = try await footprintOpportunity(tasks.open, plan: plan, needsRecheck: tasks.needsRecheck,
                                                         savedAt: checklist.savedAt, kitchen: kitchen,
                                                         catalogue: catalogue, gameLanguage: gameLanguage)
        return (details + opportunity.details, opportunity.action)
    }

    /// Read an optional timestamp with an explicit UTC offset for a clock-driven tool.
    static func time(_ value: Value?, label: String) throws -> Date? {
        guard let value else { return nil }
        guard case .string(let stamp) = value, let instant = PlanetReading.instant(stamp) else {
            throw MCPError.invalidParams("Use a time with an explicit UTC offset for the \(label).")
        }
        return instant
    }

    private static func footprints(_ value: Value, plan: BeforeResetGuide, reader: CatalogueReader, kitchen: Kitchen?) async throws
        -> (details: [String], action: BeforeResetGuide.Action?) {
        let language = plan.language
        guard case .object(let checklist) = value, checklist.keys.allSatisfy({ checklistFields[$0] != nil }),
              case .array(let tasks) = checklist["tasks"],
              case .string(let source) = checklist["source"] ?? .string("player_report"),
              source == "player_report" || source == "screenshot" else {
            throw MCPError.invalidParams("Supply the reported tasks, their source and any observation time.")
        }
        let observedAt = try time(checklist["observed_at"], label: "task report")
        var open: [Value] = []
        var checks: [String] = []
        for task in tasks {
            guard case .object(var fields) = task else { throw MCPError.invalidParams("Give each task by board and title.") }
            let done = fields.removeValue(forKey: "done")
            let stamp = try time(fields.removeValue(forKey: "confirmed_at"), label: "task confirmation") ?? observedAt
            let (board, title, set) = try DailyLookup.parseTask(.object(fields))
            guard board == .footprints || board == .starter else { continue }
            let confirmedDone: Bool
            if let done {
                guard case .bool(let checked) = done else { throw MCPError.invalidParams("Use a checked true or false for done.") }
                confirmedDone = checked
            } else {
                confirmedDone = false
            }
            // A checked box only settles the game day in which it was observed.
            if (source == "screenshot" && done == nil) || !(stamp.map(plan.isCurrentReport) ?? (source == "player_report")) {
                let label = board.label + " · " + title + (set.map { language.tools(" · Set %@", $0) } ?? "")
                checks.append(label + (stamp.map { " · " + plan.local($0) } ?? language.tools(" · observation time unknown")))
                continue
            }
            if !confirmedDone { open.append(.object(fields)) }
        }
        var details: [String] = []
        var activities: [DailyGuide.Activity] = []
        let gameLanguage = language == .player ? GameLanguage.selected : .eng
        var catalogue: DailyGuide?
        var recheck = !checks.isEmpty
        if recheck {
            details.append(language.tools("Recheck older or unclear Footprints before relying on them."))
            details += checks
        }
        if !open.isEmpty {
            do {
                let guide = try await DailyGuide.load(using: reader, language: gameLanguage.rawValue)
                catalogue = guide
                let selection = try DailyLookup.select(open, in: guide)
                details += [guide.offlineNotice].compactMap { $0 } + selection.questions
                activities = guide.activities(openIDs: selection.ids)
                recheck = recheck || !selection.questions.isEmpty
            } catch {
                try Task.checkCancellation()
                details.append(language.tools("Footprints reference unavailable."))
                recheck = true
            }
        }
        let opportunity = try await footprintOpportunity(activities, plan: plan, needsRecheck: recheck, kitchen: kitchen,
                                                         catalogue: catalogue, gameLanguage: gameLanguage)
        return (details + opportunity.details, opportunity.action)
    }

    /// Only the seasonal reward expires at season close. Confirmed daily tasks still follow the game reset.
    private static func footprintOpportunity(_ activities: [DailyGuide.Activity], plan: BeforeResetGuide,
                                             needsRecheck: Bool, savedAt: Date? = nil, kitchen: Kitchen? = nil,
                                             catalogue: DailyGuide?, gameLanguage: GameLanguage) async throws
        -> (details: [String], action: BeforeResetGuide.Action?) {
        let language = plan.language
        let seasonActive = Snowfall.start <= plan.now && plan.now < Snowfall.end
        let seasonDeadline = min(plan.reset ?? Snowfall.end, Snowfall.end)
        var details = [DailyGuide.source.absoluteString, Snowfall.notice.absoluteString]
        if !seasonActive { details.append(language.tools("The Season of Snowfall is outside its published window.")) }
        let seasonal = seasonActive ? Snowfall.Footprints(activities, savedAt: savedAt) : nil
        func shownTask(_ task: DailyGuide.Entry) -> String {
            catalogue?.playerTitle(task, gameLanguage: gameLanguage)
                ?? DailyGuide.unconfirmedTaskLabel(task.title, gameLanguage: gameLanguage)
        }
        func shownAction(_ task: DailyGuide.Entry) -> String {
            catalogue?.playerAction(task, gameLanguage: gameLanguage)
                ?? DailyGuide.unconfirmedTaskLabel(task.action, gameLanguage: gameLanguage)
        }
        if let seasonal {
            if language.usesLocalizedProse {
                if let savedAt {
                    details.append(language.tools("Unchecked Footprints list %@ Archiboos. Checklist saved %@. Check each reward in game.",
                                                  seasonal.potential, plan.local(savedAt)))
                } else {
                    details.append(language.tools("Open Footprints list %@ Archiboos. Check each reward in game.", seasonal.potential))
                }
                details += activities.flatMap(\.tasks).compactMap { task in
                    guard let reward = task.archiboos, reward > 0 else { return nil }
                    return "\(shownTask(task)) · \(shownAction(task)) · \(reward)"
                }
            } else {
                details += [seasonal.summary, seasonal.details]
            }
        }
        details += activities.flatMap(\.tasks).filter { seasonal == nil || ($0.archiboos ?? 0) <= 0 }
            .map { language.tools("Confirmed open · %@ · %@", gameLanguage == .eng ? $0.label : shownTask($0), shownAction($0)) }
        // An open cooking Footprint can name a learned dish that the saved bag covers.
        var dish: RecipeGuide.FootprintDish?
        if let kitchen, activities.contains(where: isCookingFootprint) {
            dish = try await kitchen.recipes.footprintDish(in: kitchen.plan, clock: plan, keeping: kitchen.minimums)
            if let dish { details.append(language.tools("Dish for the cooking Footprint · ") + dish.action) }
        }
        func step(_ activity: DailyGuide.Activity) -> String {
            let action = activity.tasks.first.map(shownAction) ?? activity.action
            guard let dish, isCookingFootprint(activity) else { return action }
            return action + (language == .player && action.hasSuffix(".") ? " " : ". ") + dish.action
        }
        if let rewarded = activities.first(where: { activity in activity.tasks.contains { ($0.archiboos ?? 0) > 0 } }),
           seasonal != nil {
            let action = rewarded.tasks.first.map(shownAction) ?? rewarded.action
            return (details, .init(language.tools("Do a confirmed open Snowfall Footprint · %@", step(rewarded)), by: seasonDeadline,
                explainsDailyReset: true,
                cardTitle: String(localized: "Open Snowfall Footprint · \(action)", bundle: .module)))
        }
        if let first = activities.first {
            let action = first.tasks.first.map(shownAction) ?? first.action
            return (details, .init(language.tools("Do this confirmed open Footprint · %@", step(first)), by: plan.reset,
                explainsDailyReset: true,
                cardTitle: String(localized: "Open Footprint · \(action)", bundle: .module)))
        }
        if needsRecheck {
            let deadline = seasonActive ? seasonDeadline : plan.reset
            return (details, .init(language.tools("Check open Footprints and their rewards in game."), by: deadline, needsCheck: true,
                cardTitle: String(localized: "Check open Footprints and their rewards", bundle: .module)))
        }
        details.append(language.tools("No Footprint was confirmed open for this game day."))
        return (details, nil)
    }

    private static func isCookingFootprint(_ activity: DailyGuide.Activity) -> Bool {
        activity.action.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() == "cook a dish"
    }

    private static func rotations(starting: String?, plan: BeforeResetGuide, reader: CatalogueReader) async throws -> [String] {
        let language = plan.language
        guard let starting else {
            return [language.tools("To see the featured crops, choose the game server or enter the in-game date.")]
        }
        do {
            let calendar = try await reader.gameCalendar(starting: starting)
            let names = language == .player ? await reader.displayNames() : GameNames()
            let lines = calendar.market.compactMap { window -> String? in
                let crops = language.names(window.featuredCrops.map { name in
                    language == .player ? names.playerCropLabel(name) : name
                })
                guard !crops.isEmpty else { return nil }
                guard let start = plan.dateFromServerClock(window.start),
                      let last = plan.dateFromServerClock(window.end) else {
                    return language.tools("Published rotation · %@ · %@ to %@ in game-server time", crops, window.start, window.end)
                }
                let end = last.addingTimeInterval(1)
                guard end > plan.now else { return nil }
                let label = start <= plan.now ? language.tools("Current rotation") : language.tools("Next rotation")
                return language.tools("%@ · %@ · %@ until %@", label, crops, plan.local(start), plan.local(end))
            }
            let source = "Miracle Parade · https://miracleparade.com/calendar"
            if lines.isEmpty { return [language.tools("The calendar returned no featured crops for these windows."), source] }
            return [source] + lines.prefix(2)
        } catch {
            try Task.checkCancellation()
            return [language.tools("Featured-crop calendar unavailable. Check the game rotation separately from your bid.")]
        }
    }
}
