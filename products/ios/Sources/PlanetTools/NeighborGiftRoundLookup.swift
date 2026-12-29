import Foundation
import MCP
import PlanetCore

enum NeighborGiftRoundLookup {
    static let reserveSchema: Value = ["type": "object", "additionalProperties": ["type": "integer", "minimum": 0]]

    static let tool = Tool(name: "plan_neighbor_gift_round", title: "What gifts can I bring everyone today?",
        description: "Who can I give something to today? Plan loved or liked gifts and learned dishes from one shared bag, protecting other gifts, open recipes and keep_in_bag counts. Without saved residents, name spare stacks and who likes them, then ask who lives here. Use clock for the server or reset, or gifted_since for a custom round. Set for_tomorrow for a gift after the next reset, even to someone who already has today’s. Use candidates for named stops or lowest_favor_first to order by the Card. Check date-only reports, eligibility, counts and task credit in game. Alternatives are swaps.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "gifted_since": ["type": "string", "format": "date-time"],
            "clock": ["type": "object", "additionalProperties": false, "properties": .object(BeforeResetLookup.clockFields)],
            "candidates": ["type": "array", "minItems": 1, "maxItems": 100, "items": ["type": "string", "minLength": 1, "maxLength": 300]],
            "lowest_favor_first": ["type": "boolean"], "for_tomorrow": ["type": "boolean"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 100],
            "keep_in_bag": reserveSchema
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let wardrobe = Tool(name: "get_neighbor_wardrobe_guide", title: "Clothing gifts, outfit suggestions and dyeing rules",
        description: "Read dated community guidance for wearable daily gifts, suggesting existing outfits, and dyeing rules. For hair colors from flowers use plan_hair_dye. Check the in-game Memo and item compatibility. This does not inspect a player's wardrobe.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["topic"], "properties": [
            "topic": ["type": "string", "enum": ["clothing_gifts", "outfit_suggestions", "dye"]]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func report(_ arguments: [String: Value], guide: NeighborGuide, readings: [PlanetReading],
                       plan: PlayGoals, recipes: RecipeGuide, now: Date = .now) async throws -> String {
        try await answer(arguments, guide: guide, readings: readings, plan: plan, recipes: recipes, now: now).text
    }

    /// The round in words, with its card when at least one stop is named.
    static func answer(_ arguments: [String: Value], guide: NeighborGuide, readings: [PlanetReading],
                       plan: PlayGoals, recipes: RecipeGuide, now: Date = .now, copy: AdviceLanguage = .tool) async throws -> (text: String, cards: [AnswerCard]) {
        guard arguments.keys.allSatisfy({ ["gifted_since", "clock", "candidates", "lowest_favor_first", "limit", "keep_in_bag", "for_tomorrow"].contains($0) }),
              case .bool(let lowest) = arguments["lowest_favor_first"] ?? .bool(false),
              case .bool(let tomorrow) = arguments["for_tomorrow"] ?? .bool(false), !tomorrow || arguments["gifted_since"] == nil,
              case .int(let limit) = arguments["limit"] ?? .int(100), (1...100).contains(limit) else {
            throw MCPError.invalidParams("Use an optional round start, Neighbor list, favor ordering, limit from 1 to 100 and exact stock reserves.")
        }
        let reserves = try reserves(arguments["keep_in_bag"])
        let (plan, nameNote) = await recipes.naming(plan, language: copy.usesLocalizedProse ? GameLanguage.selected.rawValue : "eng", copy: copy)
        let cutoff: Date?
        var dateEvidence = nameNote.map { $0 + "\n" } ?? ""
        if let value = arguments["clock"] {
            guard case .object(let fields) = value, arguments["gifted_since"] == nil else {
                throw MCPError.invalidParams("Choose a game clock or an explicit gift round start.")
            }
            let clock = try BeforeResetLookup.clockPlan(fields, at: now, language: copy)
            guard let start = clock.gameDayStart, let reset = clock.reset else {
                throw MCPError.invalidParams("Choose the game server or give the next reset time shown in game with its time zone offset.")
            }
            cutoff = tomorrow ? reset : start
            let basis = clock.usedReportedReset ? copy.tools("reported reset") : copy.tools("published server schedule")
            dateEvidence += copy.tools("Game day started %@ · %@.\n", clock.local(start), basis)
            if let words = clock.inWords { dateEvidence += words + "\n" }
            if !tomorrow, let counters = plan.checklist?.giftFootprints(since: start, through: now, copy: copy), !counters.isEmpty {
                dateEvidence += counters.joined(separator: "\n") + "\n"
                    + copy.tools("Check task credit in game. Gift reports are separate.") + "\n"
            }
        } else if let value = arguments["gifted_since"] {
            guard case .string(let stamp) = value, let date = PlanetReading.instant(stamp) else {
                throw MCPError.invalidParams("Give the gift round start with a time zone offset.")
            }
            cutoff = date
        } else { cutoff = nil }
        if tomorrow { dateEvidence += copy.tools("Planned for after the next reset. Today’s gifts no longer count then. Bring these once it has passed.\n") }
        let candidates: [String]?
        if let value = arguments["candidates"] {
            guard case .array(let rows) = value, (1...100).contains(rows.count) else {
                throw MCPError.invalidParams("Supply one to one hundred Neighbor names.")
            }
            candidates = try rows.map { row in
                guard case .string(let input) = row, let name = trimmedName(input) else {
                    throw MCPError.invalidParams("Supply nonempty Neighbor names.")
                }
                return name
            }
        } else { candidates = nil }
        let roster = PlanetReading.rosterForPlanning(in: readings, at: now)
        if let pending = roster.pending {
            dateEvidence += copy.tools("Check the roster observation time · %@. The later Card is outside this plan.\n", copy.stamp(pending))
        }
        let round = try await guide.planGiftRound(card: roster.card, in: plan, recipes: recipes, since: cutoff, candidates: candidates,
                                              lowestFavorFirst: lowest, limit: limit, keeping: reserves, at: now, language: GameLanguage.selected.rawValue, copy: copy)
        var card = round.card(copy: copy)
        if tomorrow { card?.summary.append(copy.tools("Planned for after the next reset. Bring these once it has passed.")) }
        if let pending = roster.pending {
            card?.cautions.insert(copy.tools("A later Planet Card is outside this plan. Check its observation time · %@.", copy.stamp(pending)), at: 0)
        }
        return (dateEvidence + round.text, [card].compactMap { $0 })
    }

    static func reserves(_ value: Value?) throws -> [String: Int] {
        guard case .object(let reserveCounts) = value ?? .object([:]) else {
            throw MCPError.invalidParams("Use keep_in_bag with exact catalogue IDs and quantities.")
        }
        var reserves: [String: Int] = [:]
        for (id, value) in reserveCounts {
            guard RecipeGuide.isGatheringItemID(id), case .int(let count) = value, count >= 0 else {
                throw MCPError.invalidParams("Keep whole nonnegative quantities by exact public ingredient or gift ID.")
            }
            if count > 0 { reserves[id] = count }
        }
        return reserves
    }

    private static func trimmedName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...300).contains(name.count) ? name : nil
    }

    static func wardrobeReport(_ arguments: [String: Value], showPlayer: Bool) throws -> (text: String, display: String?) {
        guard arguments.count == 1, case .string(let topic) = arguments["topic"] else {
            throw MCPError.invalidParams("Choose clothing_gifts, outfit_suggestions or dye.")
        }
        let wardrobeURL = "https://gamewith.ai/petitplanet/en/articles/neighbor-wardrobe-guide"
        let guide: String
        let sources: [String]
        switch topic {
        case "clothing_gifts":
            guide = "Unlock the wardrobe through Glenn’s bonfire outfit Memo and buy Neighbor-sized clothing with outfit tokens. Give a compatible item from the clothing tab in the daily gift interaction to add it to their wardrobe. Read the current gift counter in game."
            sources = ["Neighbor Wardrobe guide, Dec 18 · " + wardrobeURL,
                       "Miracle Parade gift guide, Dec 20 · https://miracleparade.com/guides/neighbor-gift-guide"]
        case "outfit_suggestions":
            guide = "At Bond 5, use the outfit suggestion interaction to choose clothes the Neighbor already owns. The daily gift interaction is the separate action for giving a new item."
            sources = ["Neighbor Wardrobe guide, Dec 18 · " + wardrobeURL]
        case "dye":
            guide = "Community guides describe dyeing hair with flowers or Spellbubbles at Nimue’s salon and dyeing furniture. Clothes come in fixed color variants. Dyeing does not give a new daily gift to a Neighbor."
            sources = ["Miracle Parade · https://miracleparade.com/guides/change-clothes-hair-eyes",
                       "Gameta · https://gameta.gg/petit-planet/guides/how-to-change-clothes-hair-and-eyes/"]
        default: throw MCPError.invalidParams("Choose clothing_gifts, outfit_suggestions or dye.")
        }
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            ([copy.tools(guide)] + sources
                + [copy.tools("Community guidance checked Dec 22. Check the current Memo, wardrobe and item compatibility in game.")])
                .joined(separator: "\n")
        }
    }
}
