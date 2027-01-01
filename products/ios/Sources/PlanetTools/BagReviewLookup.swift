import Foundation
import MCP
import PlanetCore

enum BagReviewLookup {
    static let earnings = Tool(name: "plan_earn_dough", title: "How do I earn the most Dough tonight?",
        description: "What sells best right now? Compare spare stock, catches, gathering and cooking. For furniture use find_crafts_from_my_bag with for_dough. Pass minutes, game conditions, language and said_counts by name for this answer only. planet_hour now is the hour on the planet’s game server, or on game_server. Season defaults to the current calendar; use year for all seasons. Use keep_in_bag for extra holds by ID. Keep collection needs. Use missing_dough for a date from saved balances. Give dated prices per item, not an evening total.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "minutes": ["type": "integer", "minimum": 1, "maximum": 1440],
            "missing_dough": ["type": "integer", "minimum": 0],
            "language": CatalogueLanguage.schema, "said_counts": PantryLookup.saidCountsSchema,
            "keep_in_bag": NeighborGiftRoundLookup.reserveSchema,
            "season": ["type": "string", "enum": ["spring", "summer", "autumn", "winter", "year"]],
            "planet_hour": ["oneOf": [["type": "integer", "minimum": 0, "maximum": 23],
                                     ["type": "string", "description": "Now, tonight (22) or by day (12)"]]],
            "game_server": BeforeResetLookup.clockFields["game_server"]!,
            "weather": ["type": "string", "enum": ["rain", "snow", "dry"]],
            "galaxy": CatchAndGiveLookup.galaxyField,
            "region": ["type": "string", "enum": ["hexia", "tafa", "starsea"]]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func earn(_ args: [String: Value], reader: CatalogueReader, plan: PlayGoals?,
                     shop: HomeShopReading?, priceTime: Date, readings: [PlanetReading] = [],
                     role: PlanetReading.Role? = nil, copy: AdviceLanguage = .tool) async throws
        -> (text: String, plan: DoughPlan) {
        let conditions: Set<String> = ["language", "season", "planet_hour", "game_server", "weather", "region", "galaxy"]
        guard args.keys.allSatisfy(conditions.union(["minutes", "said_counts", "keep_in_bag", "missing_dough"]).contains) else {
            throw MCPError.invalidParams("Use game conditions, minutes, counts or reserves.")
        }
        var minutes: Int?
        if let value = args["minutes"] {
            guard case .int(let count) = value, (1...1440).contains(count) else {
                throw MCPError.invalidParams("Give 1 to 1440 minutes.")
            }
            minutes = count
        }
        var question = try CatchAndGiveLookup.question(args.filter { conditions.contains($0.key) }, plan: plan, readings: readings, role: role)
        question.bestPaidFirst = true
        if copy.usesLocalizedProse { question.language = GameLanguage.selected.rawValue }
        let said = try args["said_counts"].map(PantryLookup.saidStacks) ?? []
        let keep = try NeighborGiftRoundLookup.reserves(args["keep_in_bag"])
        var outlook: String?
        if let value = args["missing_dough"] {
            guard case .int(let amount) = value, amount >= 0 else {
                throw MCPError.invalidParams("Give a nonnegative whole Dough amount.")
            }
            let unit = copy.usesLocalizedProse ? GameMoney.name("Dough", language: question.language) : "Dough"
            outlook = DoughOutlook(counts: plan?.doughCounts ?? [], missing: amount,
                                  currency: unit, dateLabel: copy.stamp, copy: copy).report
        }
        let report = try await reader.doughPlan(plan: plan, said: said, keep: keep, question: question,
                                               minutes: minutes, shop: shop, priceTime: priceTime, presentation: copy)
        let text = [question.clock?.line(copy: copy), outlook, report.text].compactMap { $0 }.joined(separator: "\n\n")
        return (text, report)
    }

    static let tool = Tool(name: "review_bag_space", title: "My bag is full. What can I spare?",
        description: "How do I get more room? Lists what each larger house adds to Storage. Check counted stacks against open goals, learned dishes and extra keep_in_bag quantities by catalogue ID. Give language and said_counts by game name for this answer only, even without a planet. Show the dated remainder, recounts, cooking leads, Neighbor gifts and normal Dough prices. Also use for the rarest or most valuable thing in the bag: compare listed creature rarity and normal Dough per item. For creatures, include the player's dated Omni-Gallery mark when known; an unmarked creature has unknown donation status. A donated catch can be compared with the exhibit by stars or Radiant quality in game before the player decides what to do with it. Never add a hold automatically or recommend throwing anything away. Spare is only what this plan leaves. Use the returned offset for more stacks with the same inputs.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "said_counts": PantryLookup.saidCountsSchema,
            "keep_in_bag": NeighborGiftRoundLookup.reserveSchema, "offset": ["type": "integer", "minimum": 0]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ args: [String: Value], reader: CatalogueReader, plan: PlayGoals?, card: PlanetReading?,
                       showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy(["language", "said_counts", "keep_in_bag", "offset"].contains),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use a language, said counts, extra reserves or a nonnegative stack offset.")
        }
        let said = try args["said_counts"].map(PantryLookup.saidStacks) ?? []
        let keep = try NeighborGiftRoundLookup.reserves(args["keep_in_bag"])
        let language = try CatalogueLanguage.read(args["language"])
        return try await reader.reviewBagAnswer(plan: plan, card: card, said: said, keep: keep, language: language,
                                               offset: offset, showPlayer: showPlayer)
    }
}
