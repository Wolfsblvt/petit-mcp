import Foundation
import MCP
import PlanetCore

enum RecipeLookup {
    private enum BagCheck {
        case saved(UUID)
        case preview(String)
    }

    private static let additionalRecipes: Value = [
        "type": "array", "items": ["type": "object", "additionalProperties": false,
            "required": ["saved_goal_id", "crafts"],
            "properties": ["saved_goal_id": ["type": "string", "format": "uuid"],
                           "crafts": ["type": "integer", "minimum": 1]]]]

    static let tool = Tool(name: "lookup_cooking_recipe", title: "Look up a recipe",
        description: "Search cooking and crafting recipes locally by game name in query or by slug. Pass language for names. Read a saved recipe offline with saved_goal_id. On a planet, preview a public slug with crafts before saving. A saved recipe goal checks its saved batch unless crafts is given. For either bag check, include saved recipes in also_make and open gifts in gift_goals to share one bag. If a reported gift may have used a stack, ask for a fresh count before cooking. Pass follow-up counts by catalogue item ID in counts_for_this_check to use them for this answer without saving. Zero is a reported count. Use price_surplus with saved_goal_id only.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]], ["required": ["saved_goal_id"]]],
                      "properties": ["language": CatalogueLanguage.schema, "query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1],
                                     "saved_goal_id": ["type": "string", "format": "uuid"],
                                     "also_make": additionalRecipes,
                                     "find_stops": ["type": "boolean", "description": "On request, look up possible gathering stops for unfilled slots by public item ID. Requires a planet bag check."],
                                     "gift_goals": ["type": "array", "items": ["type": "string", "format": "uuid"]],
                                     "crafts": ["type": "integer", "minimum": 1, "description": "Include with slug to check this quantity against the planet’s bag without saving a goal. With saved_goal_id, overrides the saved batch for this check."],
                                     "counts_for_this_check": ["type": "object", "minProperties": 1, "maxProperties": 500,
                                                               "additionalProperties": ["type": "integer", "minimum": 0],
                                                               "description": "Counts the player just gave, by catalogue item ID. They replace saved counts for this answer only and are never saved."],
                                     "price_surplus": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let gathering = Tool(name: "plan_gathering_trip", title: "Plan a gathering trip",
        description: "Plan where to get materials to reach stated final quantities on the open planet. Use exact public item IDs from search_catalogue, a recipe, a gift or the recorded ingredients in get_crop_bag. Unknown or possibly spent stacks need a recount. Only public IDs go to Miracle Parade.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["targets"],
                      "properties": ["targets": ["type": "object", "minProperties": 1, "maxProperties": 50,
                                                  "additionalProperties": ["type": "integer", "minimum": 1]]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func gatheringReport(_ arguments: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal,
                                scope: PlayGoalScope, sample: Bool) async throws -> String {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the planet whose bag you want to check.") }
        guard arguments.count == 1, case .object(let rows) = arguments["targets"], (1...50).contains(rows.count) else {
            throw MCPError.invalidParams("Provide one to fifty catalogue IDs with desired final quantities in targets.")
        }
        var targets: [String: Int] = [:]
        for (id, value) in rows {
            guard RecipeGuide.isGatheringItemID(id), case .int(let count) = value, count > 0 else {
                throw MCPError.invalidParams("Use an exact public catalogue ID and a positive whole number for each target.")
            }
            targets[id] = count
        }
        let plan = try await goals.read(scope)
        return try await guide.gathering(targets: targets, in: plan, sample: sample)
    }

    static func run(_ input: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal, scope: PlayGoalScope,
                    shop: HomeShopReading?, sampleDate: Date?) async throws -> String {
        try await answer(input, guide: guide, goals: goals, scope: scope, shop: shop, sampleDate: sampleDate).text
    }

    /// The lookup in words, with a card once one recipe is chosen. A name search stays a list to choose from.
    static func answer(_ input: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal, scope: PlayGoalScope,
                       shop: HomeShopReading?, sampleDate: Date?) async throws -> (text: String, cards: [AnswerCard]) {
        var arguments = input
        let language = try CatalogueLanguage.read(arguments.removeValue(forKey: "language"))
        if arguments.count == 1, case .string(let query) = arguments["query"] {
            let recipes = try await guide.localRecipeMatches(query, language: language)
            if recipes.isEmpty { return ("Miracle Parade returned no recipes for that name.", []) }
            let heading = recipes.count > 1 ? "Which recipe do you mean?" : "Miracle Parade recipe matches:"
            return (([heading] + recipes.map { "\($0.title) (slug: \($0.slug))" }).joined(separator: "\n"), [])
        }
        if arguments.count == 1, case .string(let slug) = arguments["slug"] {
            let recipe = SavedRecipe(try await guide.recipe(slug, language: language))
            return (recipe.instructions.joined(separator: "\n"), [AnswerCard.recipe(recipe)])
        }

        let check: BagCheck
        let options = ["crafts", "also_make", "gift_goals", "find_stops", "price_surplus", "counts_for_this_check"]
        if case .string(let raw) = arguments["saved_goal_id"], let id = UUID(uuidString: raw),
           arguments.keys.allSatisfy({ $0 == "saved_goal_id" || options.contains($0) }) {
            check = .saved(id)
        } else if case .string(let slug) = arguments["slug"], arguments["crafts"] != nil,
                  arguments.keys.allSatisfy({ $0 == "slug" || options.contains($0) }) {
            check = .preview(slug)
        } else {
            throw MCPError.invalidParams("Choose a recipe name, a returned slug or a saved goal ID. Include crafts to preview a slug against the bag.")
        }
        guard scope.role != nil || arguments.count == 1 else {
            throw MCPError.invalidParams("Open the planet whose bag you want to check.")
        }
        var requestedCrafts: Int?
        if let value = arguments["crafts"] {
            guard case .int(let count) = value, count > 0 else {
                throw MCPError.invalidParams("Use a positive craft count and booleans for price_surplus and find_stops.")
            }
            requestedCrafts = count
        }
        guard case .bool(let price) = arguments["price_surplus"] ?? .bool(false),
              case .bool(let findStops) = arguments["find_stops"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use a positive craft count and booleans for price_surplus and find_stops.")
        }
        let toldCounts = try countsForThisCheck(arguments["counts_for_this_check"])
        guard toldCounts.isEmpty || !price else {
            throw MCPError.invalidParams("Price the surplus from saved counts. Leave out counts_for_this_check or record the counts first.")
        }
        guard case .array(let extra) = arguments["also_make"] ?? .array([]) else {
            throw MCPError.invalidParams("Use a list of additional recipe goals.")
        }
        var orders: [(UUID, Int)] = []
        for entry in extra {
            guard case .object(let row) = entry, row.count == 2,
                  case .string(let key) = row["saved_goal_id"], let goal = UUID(uuidString: key),
                  case .int(let count) = row["crafts"], count > 0 else {
                throw MCPError.invalidParams("Give each additional recipe a saved_goal_id and a positive craft count.")
            }
            orders.append((goal, count))
        }
        guard case .array(let requested) = arguments["gift_goals"] ?? .array([]) else {
            throw MCPError.invalidParams("Supply a list of open gift goal IDs.")
        }
        let visits = try requested.map { value -> UUID in
            guard case .string(let text) = value, let id = UUID(uuidString: text) else {
                throw MCPError.invalidParams("Choose the gift goal ID from this plan.")
            }
            return id
        }

        let recipe: SavedRecipe
        let plan: PlayGoals
        let packing: RecipePacking
        var lines: [String]
        var nameNote: String?
        var cardNotes: [String] = []
        var savedGoal: UUID?
        switch check {
        case .preview(let previewSlug):
            guard !price else { throw MCPError.invalidParams("Use a saved planet recipe to price the surplus.") }
            recipe = SavedRecipe(try await guide.recipe(previewSlug, language: language))
            let stored = try await goals.read(scope)
            let named = await guide.naming(stored.forThisCheck(toldCounts), language: language)
            plan = named.plan
            nameNote = named.note
            packing = plan.packRecipes(orders, giftGoals: visits, preview: (recipe, requestedCrafts ?? 1))
            lines = ["Preview only. Your goals, visit and counts stay unchanged."] + recipe.instructions
            cardNotes.append(lines[0])
            if !recipe.ingredientChoices.isEmpty { lines.append(optionsLine(recipe, label: "Preview ingredients")) }
        case .saved(let id):
            let stored = try await goals.read(scope)
            let named = await guide.naming(stored.forThisCheck(toldCounts), language: language)
            plan = named.plan
            nameNote = named.note
            guard let goal = plan.goals.first(where: { $0.id == id }), let saved = goal.recipe else {
                return ("This plan has no saved recipe for that goal.", [])
            }
            recipe = saved
            savedGoal = id
            lines = ["Saved on this device: " + recipe.savedAt.ISO8601Format()] + recipe.instructions
            if goal.batchSize > 1 { lines.append("Saved batch: \(goal.batchSize) crafts.") }
            guard scope.role != nil else { return (lines.joined(separator: "\n"), [AnswerCard.recipe(recipe, savedGoal: id)]) }
            orders.insert((id, requestedCrafts ?? goal.batchSize), at: 0)
            packing = plan.packRecipes(orders, giftGoals: visits)
        }
        if let nameNote { lines.append(nameNote) }
        if !toldCounts.isEmpty {
            var relevant = Set(recipe.ingredientChoices.map(\.id))
            for order in orders {
                relevant.formUnion(plan.goals.first { $0.id == order.0 }?.recipe?.ingredientChoices.map(\.id) ?? [])
            }
            for goal in plan.goals where visits.contains(goal.id) {
                if let item = goal.giftVisit?.item.id { relevant.insert(item) }
            }
            let used = toldCounts.keys.filter(relevant.contains).sorted()
            let unused = toldCounts.keys.filter { !relevant.contains($0) }.sorted()
            if !used.isEmpty {
                lines.append("Counts for this check only, not saved: " + used.map { "\(plan.stackLabel($0)) × \(toldCounts[$0] ?? 0)" }.joined(separator: ", ") + ".")
                cardNotes.append(lines[lines.count - 1])
            }
            if !unused.isEmpty { lines.append("Not part of this check: " + unused.map(plan.stackLabel).joined(separator: ", ") + ".") }
        }
        if price, sampleDate != nil { lines.append("Sample prices at the time of the reading.") }
        var saleCard: AnswerCard?
        if price {
            let sale = packing.saleAdvice(in: plan, using: shop, at: sampleDate ?? .now)
            lines.append(sale.text)
            saleCard = sale.card(samplePrices: sampleDate != nil)
        } else {
            lines.append(packing.report)
        }
        if !packing.smallerBatches.isEmpty || packing.smallerPreview != nil {
            lines.append("Try one change at a time. Keep the other recipes and gifts.")
            if let batch = packing.smallerPreview {
                lines.append("Preview \(recipe.title): try \(batch) instead.")
                cardNotes.append("To fit with the rest, try \(batch) of \(recipe.title) instead.")
            }
            for option in packing.smallerBatches {
                lines.append("\(option.title) [\(option.goalID)]: try \(option.crafts) instead.")
                cardNotes.append("To fit with the rest, try \(option.crafts) of \(option.title) instead.")
            }
        }
        if findStops && packing.canLookUpStops {
            do {
                let places = try await guide.gathering(for: packing, sample: recipe.source == nil || sampleDate != nil)
                lines.append(places.report)
            } catch {
                try Task.checkCancellation()
                lines.append("Gathering locations unavailable. Try Miracle Parade again later.")
            }
        }
        var largestBatch: Int?
        if extra.isEmpty, visits.isEmpty, let batch = recipe.largestCountedBatch(in: plan) {
            let source = toldCounts.isEmpty ? "the recorded counts" : "these counts"
            lines.append("Largest batch from \(source): \(batch). Uncounted stacks may cover more.")
            largestBatch = batch
            cardNotes.append("Largest batch from \(source). Uncounted stacks may cover more.")
        }
        for (goalID, _) in orders {
            guard let saved = plan.goals.first(where: { $0.id == goalID })?.recipe,
                  !saved.ingredientChoices.isEmpty else { continue }
            let label = extra.isEmpty ? "Ingredient options" : "\(saved.title) [\(goalID)] · Ingredient options"
            lines.append(optionsLine(saved, label: label))
        }
        let card = AnswerCard.recipe(recipe, packing: packing, largestBatch: largestBatch, notes: cardNotes, savedGoal: savedGoal)
        return (lines.joined(separator: "\n"), [card] + [saleCard].compactMap { $0 })
    }

    /// One-off counts follow the server's catalogue ID shape. A personal label cannot stand in for a recipe item.
    private static func countsForThisCheck(_ value: Value?) throws -> [String: Int] {
        guard let value else { return [:] }
        guard case .object(let rows) = value, (1...500).contains(rows.count) else {
            throw MCPError.invalidParams("Give counts_for_this_check as one to 500 catalogue item IDs with whole-number counts.")
        }
        var counts: [String: Int] = [:]
        for (id, count) in rows {
            guard id.range(of: #"^[a-zA-Z0-9_-]+\.[a-zA-Z0-9_.-]+\z"#, options: .regularExpression) != nil, id.count <= 160,
                  !id.hasPrefix("personal."), case .int(let quantity) = count, quantity >= 0 else {
                throw MCPError.invalidParams("Use exact catalogue item IDs and counts of zero or more in counts_for_this_check.")
            }
            counts[id] = quantity
        }
        return counts
    }

    private static func optionsLine(_ recipe: SavedRecipe, label: String) -> String {
        label + ": " + recipe.ingredientChoices.map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
    }
}

extension LocalPlanetSession {
    /// Ask the public catalogue through the same MCP operation the native assistant uses.
    public func lookupRecipe(query: String? = nil, slug: String? = nil, savedGoalID: String? = nil, crafts: Int? = nil,
                             priceSurplus: Bool? = nil, alsoMake: [(goalID: String, crafts: Int)] = [],
                             giftGoals: [String] = [], findStops: Bool? = nil,
                             countsForThisCheck: [String: Int] = [:]) async throws -> String {
        try await recipeReply(query: query, slug: slug, savedGoalID: savedGoalID, crafts: crafts,
                              priceSurplus: priceSurplus, alsoMake: alsoMake, giftGoals: giftGoals, findStops: findStops,
                              countsForThisCheck: countsForThisCheck).text
    }

    /// Keep a local recheck for saved recipes that also price the surplus.
    public func recipeReply(query: String? = nil, slug: String? = nil, savedGoalID: String? = nil, crafts: Int? = nil,
                            priceSurplus: Bool? = nil, alsoMake: [(goalID: String, crafts: Int)] = [],
                            giftGoals: [String] = [], findStops: Bool? = nil,
                            countsForThisCheck: [String: Int] = [:]) async throws -> Reply {
        var arguments: [String: Value] = [:]
        arguments["query"] = query.map(Value.string)
        arguments["slug"] = slug.map(Value.string)
        arguments["saved_goal_id"] = savedGoalID.map(Value.string)
        arguments["crafts"] = crafts.map(Value.int)
        arguments["price_surplus"] = priceSurplus.map(Value.bool)
        arguments["find_stops"] = findStops.map(Value.bool)
        if !giftGoals.isEmpty { arguments["gift_goals"] = .array(giftGoals.map(Value.string)) }
        if !countsForThisCheck.isEmpty { arguments["counts_for_this_check"] = .object(countsForThisCheck.mapValues(Value.int)) }
        if !alsoMake.isEmpty {
            arguments["also_make"] = .array(alsoMake.map { .object(["saved_goal_id": .string($0.goalID), "crafts": .int($0.crafts)]) })
        }
        return try await callForReply(RecipeLookup.tool.name, arguments: arguments)
    }
}
