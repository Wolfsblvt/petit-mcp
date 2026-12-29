import Foundation
import MCP
import PlanetCore

/// “What can I catch?” and “Who would like this?”, with the same names and meaning as the servers' tools.
/// The open planet's marks, roster and gift reports join on the device; only whole public tables are requested.
enum CatchAndGiveLookup {
    static let catchTool = Tool(name: "find_what_to_catch", title: "What can I catch?",
        description: "For what to catch and who would like it, use plan_catch_and_give. "
            + "Which missing fish share one spot tonight? Welche fehlenden Fische kann ich gleichzeitig am selben Ort fangen? "
            + "Use same_spot true, kind fish, planet_hour tonight. Rank needed kinds and name what leaves. "
            + "For now, compare only season and weather supplied by the player. For other hours, season defaults to the current calendar; use year for all seasons. For rain use weather rain. "
            + "Use galaxy for a one-question choice. Otherwise use the saved galaxy or last reading. Say which. "
            + "Use language for creature names. List fish, bugs or shore creatures by season, hour, weather, region "
            + "(hexia, tafa, starsea) or habitat (river, sea, lake...). Use it for “What can I fish in winter, and where?”, "
            + "“Was kann ich nachts im Fluss angeln?” or “which bugs only come in spring”. Leave out what the player did not say. "
            + "For “Which fish sell for the most tonight?” set kind fish, planet_hour tonight and best_paid_first true. Compare listed one-star prices. "
            + "For what disappears when a season ends, set season and gone_next_season true. "
            + "For planet_hour, use now, tonight (22) or by day (12). Now uses the open planet’s server or the saved server. Pass game_server if the player named it. Ask for the server only if the tool says it is unknown. Say the returned time, identify unknown season and weather, and keep catches with no listed hour or an unclear window unconfirmed. Without an hour, some rows say they are not out right now. Creatures listed only in the asked season, time or weather "
            + "come first among equally good fits with the same saved status. On a planet, what they already discovered or donated is told apart from what "
            + "is new to them; a creature with no saved mark stays unknown, and Omnidex totals cannot identify one. Set "
            + "skip_ones_i_have to hide the rest. To name something they describe, use identify_what_i_found. "
            + "For a hint before names, use narrow_creature_sighting.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "kind": ["type": "string", "enum": ["fish", "bug", "shore"]],
            "season": ["type": "string", "enum": ["spring", "summer", "autumn", "winter", "year"]],
            "same_spot": ["type": "boolean"],
            "planet_hour": ["oneOf": [["type": "integer", "minimum": 0, "maximum": 23],
                                     ["type": "string", "description": "now, day, by day, morning, evening, night or tonight"]]],
            "game_server": BeforeResetLookup.clockFields["game_server"]!,
            "weather": ["type": "string", "enum": ["rain", "snow", "dry"]],
            "galaxy": galaxyField,
            "region": ["type": "string", "enum": .array(CatchGuide.Region.allCases.map { .string($0.rawValue) })],
            "habitat": ["type": "string", "description": .string("A catalogue habitat such as " + CreatureGuide.knownHabitats.joined(separator: ", ")
                + ", or river, sea, high lake.")],
            "best_paid_first": ["type": "boolean"],
            "gone_next_season": ["type": "boolean"],
            "skip_ones_i_have": ["type": "boolean"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 50],
            "offset": ["type": "integer", "minimum": 0]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let giftTool = Tool(name: "find_who_likes_item", title: "Who would like this?",
        description: "Start from one item and see which Neighbors are known to love, like or dislike it, and why. Use it for “Who should "
            + "I give my strawberries to?”, “Wem schenke ich diese Erdbeeren?” or “does anyone like this?”. Pass the item's "
            + "in-game name with language, or its public ID. English plurals work. The reason "
            + "is either an exact gift listing or a liked trait such as a colour or an ingredient, and the two are shown apart. On a "
            + "planet its Neighbors come first with their dated Favor level; add clock (game server or next reset) to see which gifts "
            + "are already reported today. A Neighbor with no listed reaction is unknown. The player's bag and roster stay on this "
            + "device. To compare gifts from the saved bag, use plan_neighbor_gift_from_journal.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["item"], "properties": [
            "language": CatalogueLanguage.schema, "item": ["type": "string", "minLength": 1, "maxLength": 300],
            "clock": ["type": "object", "additionalProperties": false, "properties": .object(BeforeResetLookup.clockFields)]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    private static let outingFields: Set<String> = ["language", "kind", "season", "planet_hour", "weather", "region", "galaxy", "habitat", "limit", "offset"]

    static let outingTool: Tool = {
        var properties: [String: Value] = [:]
        if case .object(let schema) = catchTool.inputSchema, case .object(let fields) = schema["properties"] {
            properties = fields.filter { outingFields.contains($0.key) }
        }
        properties["clock"] = ["type": "object", "additionalProperties": false, "properties": .object(BeforeResetLookup.clockFields)]
        return Tool(name: "plan_catch_and_give", title: "What should I catch tonight, and who would love it?",
            description: "Find fish, insects or shore creatures to catch tonight and who would like each. Was fange ich heute Abend und wem schenke ich es? Use planet_hour now for the game server’s current hour, or tonight for 22:00. Use the planet’s saved roster and gifts since reset. Separate listed gifts from likely trait matches. Other Neighbors are public matches whose residence is unconfirmed.",
            inputSchema: ["type": "object", "additionalProperties": false, "properties": .object(properties)],
            annotations: .init(readOnlyHint: true, openWorldHint: true))
    }()

    static let galaxyField: Value = ["type": "string", "enum": ["Hexia", "Taffeh"],
                                     "description": "Use only for this question. Otherwise use the saved galaxy."]

    static func home(_ value: Value?, plan: PlayGoals?, readings: [PlanetReading]) throws -> HomeGalaxy {
        guard let value else { return HomeGalaxy(plan: plan, readings: readings) }
        guard case .string(let name) = value, ["Hexia", "Taffeh"].contains(name) else {
            throw MCPError.invalidParams("Use Hexia or Taffeh.")
        }
        return HomeGalaxy(asked: name)
    }

    private static let catchFields: Set = ["language", "kind", "season", "planet_hour", "game_server", "weather", "region", "galaxy", "habitat",
                                           "best_paid_first", "gone_next_season", "same_spot", "skip_ones_i_have", "limit", "offset"]

    static func question(_ arguments: [String: Value], plan: PlayGoals? = nil, readings: [PlanetReading] = [],
                         role: PlanetReading.Role? = nil, at now: Date = .now) throws -> CatchGuide.Question {
        guard arguments.keys.allSatisfy({ catchFields.contains($0) }) else {
            throw MCPError.invalidParams("Use kind, season, planet_hour, weather, region, habitat, best_paid_first, gone_next_season, skip_ones_i_have, limit or offset.")
        }
        var question = CatchGuide.Question()
        question.language = try CatalogueLanguage.read(arguments["language"])
        guard case .bool(let paid) = arguments["best_paid_first"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for best_paid_first.")
        }
        question.bestPaidFirst = paid
        guard case .bool(let leaving) = arguments["gone_next_season"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for gone_next_season.")
        }
        question.goneNextSeason = leaving
        guard case .bool(let shared) = arguments["same_spot"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for same_spot.")
        }
        question.sameSpot = shared
        if let field = arguments["kind"] {
            guard case .string(let word) = field,
                  let kind = CatchGuide.kindWords[word.trimmingCharacters(in: .whitespaces).lowercased()] else {
                throw MCPError.invalidParams("Choose fish, bug or shore, or leave out kind.")
            }
            question.kind = kind
        }
        if let field = arguments["season"] {
            guard case .string(let value) = field else {
                throw MCPError.invalidParams("Choose spring, summer, autumn, winter or year.")
            }
            let word = value.lowercased()
            if word == "year" {
                question.wholeYear = true
            } else {
                guard let season = CreatureGuide.Season(rawValue: word == "fall" ? "autumn" : word) else {
                    throw MCPError.invalidParams("Choose spring, summer, autumn, winter or year.")
                }
                question.season = season
            }
        }
        if let field = arguments["planet_hour"] {
            switch field {
            case .int(let hour) where (0...23).contains(hour):
                question.hour = hour
            case .string(let word):
                switch word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "day", "by day", "daytime", "morning", "noon", "midday", "afternoon": question.hour = 12
                case "night", "at night", "tonight", "nighttime", "evening", "midnight": question.hour = 22
                case "now":
                    let clock = try clockForNow(arguments["game_server"], role: role, readings: readings, at: now)
                    question.clock = clock
                    question.hour = clock.hour
                default: throw MCPError.invalidParams("Use a game hour from 0 to 23, by day or tonight.")
                }
            default: throw MCPError.invalidParams("Use a game hour from 0 to 23, by day or tonight.")
            }
        }
        if let field = arguments["weather"] {
            guard case .string(let value) = field, let weather = CreatureGuide.Weather(rawValue: value.lowercased()) else {
                throw MCPError.invalidParams("Choose rain, snow or dry.")
            }
            question.weather = weather
        }
        if let field = arguments["region"] {
            guard case .string(let value) = field, let region = CatchGuide.Region(rawValue: value.lowercased()) else {
                throw MCPError.invalidParams("Choose hexia, tafa or starsea, or leave out region.")
            }
            question.region = region
        }
        if let field = arguments["habitat"] {
            guard case .string(let word) = field,
                  let habitat = CatchGuide.habitatWords[word.trimmingCharacters(in: .whitespaces).lowercased()] else {
                throw MCPError.invalidParams("Choose a habitat such as " + CreatureGuide.knownHabitats.joined(separator: ", ") + ".")
            }
            question.habitat = habitat
        }
        question.useHome(try home(arguments["galaxy"], plan: plan, readings: readings))
        return question
    }

    /// The clock on the server the player named, on their planet's, or on the only one among their readings.
    static func gameClock(_ named: Value?, role: PlanetReading.Role?, readings: [PlanetReading], at now: Date) throws -> BeforeResetGuide.Clock? {
        let server: BeforeResetGuide.Server?
        if let named {
            guard case .string(let value) = named, let match = BeforeResetGuide.Server(region: value) else {
                throw MCPError.invalidParams("Choose the player’s game server.")
            }
            server = match
        } else if let role {
            server = ShoppingLookup.gameServer(role)
        } else {
            let servers = Set(readings.compactMap { ShoppingLookup.gameServer($0.role) })
            server = servers.count == 1 ? servers.first : nil
        }
        return server.map { BeforeResetGuide.Clock($0, at: now) }
    }

    /// “Now” needs a server. Without one the answer asks instead of taking the phone's hour.
    static func clockForNow(_ named: Value?, role: PlanetReading.Role?, readings: [PlanetReading], at now: Date) throws -> BeforeResetGuide.Clock {
        guard let clock = try gameClock(named, role: role, readings: readings, at: now) else {
            throw MCPError.invalidParams("The player’s game server is unknown, so no hour was assumed. Ask which one they play on, then pass it as game_server.")
        }
        return clock
    }

    static func catchReport(_ arguments: [String: Value], plan: PlayGoals?, hasPlanet: Bool, reader: CatalogueReader,
                            sample: Bool, readings: [PlanetReading] = [], role: PlanetReading.Role? = nil,
                            display: Bool = false, at now: Date = .now) async throws -> (text: String, card: AnswerCard?, displayText: String?, displayCard: AnswerCard?) {
        var asked = try question(arguments, plan: plan, readings: readings, role: role, at: now)
        if asked.hour == nil && !asked.sameSpot {
            asked.clock = try gameClock(arguments["game_server"], role: role, readings: readings, at: now)
        }
        guard case .bool(let skip) = arguments["skip_ones_i_have"] ?? .bool(false),
              case .int(let limit) = arguments["limit"] ?? .int(CatchGuide.pageSize), (1...50).contains(limit),
              case .int(let offset) = arguments["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use true or false for skip_ones_i_have, a limit from 1 to 50 and a nonnegative offset.")
        }
        let resolved = await asked.resolvingSeason(using: reader, sample: sample)
        let displayNames = display && !sample ? await reader.displayNames() : nil
        let answer = try await CatchGuide.answer(resolved, using: reader, sample: sample, plan: hasPlanet ? plan : nil,
                                                 skipOnesIHave: skip, limit: limit, offset: offset,
                                                 displayNames: display ? displayNames ?? GameNames() : nil)
        let text = [asked.clock?.line(copy: .tool), answer.text].compactMap { $0 }.joined(separator: "\n")
        return (text, answer.card(offset: offset, sample: sample),
                display ? [asked.clock?.line(copy: .player), answer.text(copy: .player, names: displayNames)]
                    .compactMap { $0 }.joined(separator: "\n") : nil,
                display ? answer.card(offset: offset, sample: sample, names: displayNames) : nil)
    }

    static func outingReport(_ arguments: [String: Value], plan: PlayGoals?, card: PlanetReading?, reader: CatalogueReader,
                             sample: Bool, readings: [PlanetReading], role: PlanetReading.Role?, at now: Date = .now,
                             display: Bool) async throws -> (text: String, display: String?, card: AnswerCard?, nextOffset: Int?) {
        guard Set(arguments.keys).isSubset(of: outingFields.union(["clock"])),
              case .int(let limit) = arguments["limit"] ?? .int(CatchGuide.pageSize), (1...50).contains(limit),
              case .int(let offset) = arguments["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Choose catch conditions, a limit from 1 to 50 and a nonnegative offset.")
        }
        let withClock = BeforeResetLookup.homeClock(arguments, role: role)
        guard case .object(let clockFields) = withClock["clock"] ?? .object([:]) else {
            throw MCPError.invalidParams("Give a game server or the next reset in clock.")
        }
        let clock = try BeforeResetLookup.clockPlan(clockFields, at: now)
        var asked = arguments.filter { outingFields.contains($0.key) }
        asked["planet_hour"] = asked["planet_hour"] ?? .string("tonight")
        asked["game_server"] = clockFields["game_server"]
        if display && asked["language"] == nil { asked["language"] = .string(GameLanguage.selected.rawValue) }
        let player = AdviceLanguage.player
        if case .string(let hour) = asked["planet_hour"], hour.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "now",
           try gameClock(asked["game_server"], role: role, readings: readings, at: now) == nil {
            let message = "Choose your game server to see what’s out right now, or ask about tonight."
            return (message, display ? player.tools(message) : nil, nil, nil)
        }
        let search = try question(asked, plan: plan, readings: readings, role: role, at: now)
        let resolved = await search.resolvingSeason(using: reader, sample: sample)
        let planet = role == nil ? nil : plan.map { GiftFinder.Planet(card: card, plan: $0, giftCutoff: clock.gameDayStart, now: now) }
        let outing: CatchGiftOuting
        do {
            outing = try await CatchGiftOuting.load(resolved, using: reader, sample: sample, planet: planet, limit: limit, offset: offset)
        } catch {
            try Task.checkCancellation()
            let message = "Couldn’t open public catch windows. Check the game for what’s out and where to look."
            return (message, display ? player.tools(message) : nil, nil, nil)
        }
        func text(_ copy: AdviceLanguage) -> String {
            let resetBasis = copy.tools(clock.usedReportedReset ? "reported reset" : "published server schedule")
            let giftDay = planet?.giftCutoff.map { copy.tools("Game day started %@ · %@.", copy.stamp($0), resetBasis) }
            return [search.clock?.line(copy: copy), giftDay, outing.text(copy: copy)].compactMap { $0 }.joined(separator: "\n")
        }
        return (text(.tool), display ? text(player) : nil, outing.card(), outing.nextOffset)
    }

    static func giftReport(_ arguments: [String: Value], role: PlanetReading.Role?, plan: PlayGoals, card: PlanetReading?,
                           reader: CatalogueReader, now: Date = .now, showPlayer: Bool = false) async throws
        -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["item", "clock", "language"].contains),
              case .string(let item) = arguments["item"], !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Name one item as it appears in the game, or give its catalogue ID.")
        }
        var cutoff: Date?
        var preface: [String] = []
        var shown: [String] = []
        let copy = AdviceLanguage.player
        if let value = arguments["clock"] {
            guard case .object(let fields) = value else { throw MCPError.invalidParams("Give the game server or the next reset in clock.") }
            let clock = try BeforeResetLookup.clockPlan(fields, at: now)
            guard let start = clock.gameDayStart else {
                throw MCPError.invalidParams("Choose the game server or give the next reset time shown in game with its time zone offset.")
            }
            cutoff = start
            preface.append("Game day started \(clock.local(start)) · \(clock.usedReportedReset ? "reported reset" : "published server schedule").")
            let basis = copy.tools(clock.usedReportedReset ? "reported reset" : "published server schedule")
            shown.append(copy.tools("Game day started %@ · %@.", copy.stamp(start), basis))
        }
        let planet = role.map { _ in GiftFinder.Planet(card: card, plan: plan, giftCutoff: cutoff, now: now) }
        if role == nil, cutoff != nil {
            let message = "Gift reports belong to a planet. Open one to check today's gifts."
            preface.append(message)
            shown.append(copy.tools(message))
        }
        let copies: [AdviceLanguage] = showPlayer ? [.tool, .player] : [.tool]
        let answers = try await GiftFinder.lookupReplies(item, using: reader, planet: planet,
            language: CatalogueLanguage.read(arguments["language"]), copies: copies)
        return ((preface + [answers[0].text]).joined(separator: "\n"),
                showPlayer ? (shown + [answers[1].text(copy: copy)]).joined(separator: "\n") : nil)
    }
}
