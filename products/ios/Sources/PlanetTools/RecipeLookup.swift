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
        description: "Search cooking and crafting recipes by query or slug. Read a saved recipe offline with saved_goal_id. On a planet, preview a public slug with crafts before saving. For either bag check, include saved recipes in also_make and open gifts in gift_goals to share one bag. Use price_surplus with saved_goal_id only.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]], ["required": ["saved_goal_id"]]],
                      "properties": ["query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1],
                                     "saved_goal_id": ["type": "string", "format": "uuid"],
                                     "also_make": additionalRecipes,
                                     "find_stops": ["type": "boolean", "description": "On request, look up possible gathering stops for unfilled slots by public item ID. Requires a planet bag check."],
                                     "gift_goals": ["type": "array", "items": ["type": "string", "format": "uuid"]],
                                     "crafts": ["type": "integer", "minimum": 1, "description": "Include with slug to check this quantity against the planet’s bag without saving a goal."],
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

    static func run(_ arguments: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal, scope: PlayGoalScope,
                    shop: HomeShopReading?, sampleDate: Date?) async throws -> String {
        if arguments.count == 1, case .string(let query) = arguments["query"] {
            let recipes = try await guide.search(query)
            if recipes.isEmpty { return "Miracle Parade returned no recipes for that name." }
            return (["Miracle Parade recipe matches:"] + recipes.map { "\($0.title) (slug: \($0.slug))" }).joined(separator: "\n")
        }
        if arguments.count == 1, case .string(let slug) = arguments["slug"] {
            return SavedRecipe(try await guide.recipe(slug)).instructions.joined(separator: "\n")
        }

        let check: BagCheck
        let options = ["crafts", "also_make", "gift_goals", "find_stops", "price_surplus"]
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
        guard case .int(let crafts) = arguments["crafts"] ?? .int(1), crafts > 0,
              case .bool(let price) = arguments["price_surplus"] ?? .bool(false),
              case .bool(let findStops) = arguments["find_stops"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use a positive craft count and booleans for price_surplus and find_stops.")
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
        switch check {
        case .preview(let previewSlug):
            guard !price else { throw MCPError.invalidParams("Use a saved planet recipe to price the surplus.") }
            recipe = SavedRecipe(try await guide.recipe(previewSlug))
            let stored = try await goals.read(scope)
            let named = await guide.naming(stored)
            plan = named.plan
            nameNote = named.note
            packing = plan.packRecipes(orders, giftGoals: visits, preview: (recipe, crafts))
            lines = ["Preview only. Your goals, visit and counts stay unchanged."] + recipe.instructions
            if !recipe.ingredientChoices.isEmpty { lines.append(optionsLine(recipe, label: "Preview ingredients")) }
        case .saved(let id):
            let stored = try await goals.read(scope)
            let named = await guide.naming(stored)
            plan = named.plan
            nameNote = named.note
            guard let saved = plan.goals.first(where: { $0.id == id })?.recipe else {
                return "This plan has no saved recipe for that goal."
            }
            recipe = saved
            lines = ["Saved on this device: " + recipe.savedAt.ISO8601Format()] + recipe.instructions
            guard scope.role != nil else { return lines.joined(separator: "\n") }
            orders.insert((id, crafts), at: 0)
            packing = plan.packRecipes(orders, giftGoals: visits)
        }
        if let nameNote { lines.append(nameNote) }
        if price, sampleDate != nil { lines.append("Sample prices at the time of the reading.") }
        lines.append(price ? packing.sale(in: plan, using: shop, at: sampleDate ?? .now) : packing.report)
        if !packing.smallerBatches.isEmpty || packing.smallerPreview != nil {
            lines.append("Try one change at a time. Keep the other recipes and gifts.")
            if let batch = packing.smallerPreview {
                lines.append("Preview \(recipe.title): try \(batch) instead.")
            }
            for option in packing.smallerBatches {
                lines.append("\(option.title) [\(option.goalID)]: try \(option.crafts) instead.")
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
        if extra.isEmpty, visits.isEmpty, let batch = recipe.largestCountedBatch(in: plan) {
            lines.append("Largest batch from the recorded counts: \(batch). Uncounted stacks may cover more.")
        }
        for (goalID, _) in orders {
            guard let saved = plan.goals.first(where: { $0.id == goalID })?.recipe,
                  !saved.ingredientChoices.isEmpty else { continue }
            let label = extra.isEmpty ? "Ingredient options" : "\(saved.title) [\(goalID)] · Ingredient options"
            lines.append(optionsLine(saved, label: label))
        }
        return lines.joined(separator: "\n")
    }

    private static func optionsLine(_ recipe: SavedRecipe, label: String) -> String {
        label + ": " + recipe.ingredientChoices.map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
    }
}

extension LocalPlanetSession {
    /// Ask the public catalogue through the same MCP operation the native assistant uses.
    public func lookupRecipe(query: String? = nil, slug: String? = nil, savedGoalID: String? = nil, crafts: Int? = nil,
                             priceSurplus: Bool? = nil, alsoMake: [(goalID: String, crafts: Int)] = [],
                             giftGoals: [String] = [], findStops: Bool? = nil) async throws -> String {
        try await recipeReply(query: query, slug: slug, savedGoalID: savedGoalID, crafts: crafts,
                              priceSurplus: priceSurplus, alsoMake: alsoMake, giftGoals: giftGoals, findStops: findStops).text
    }

    /// Keep a local recheck for saved recipes that also price the surplus.
    public func recipeReply(query: String? = nil, slug: String? = nil, savedGoalID: String? = nil, crafts: Int? = nil,
                            priceSurplus: Bool? = nil, alsoMake: [(goalID: String, crafts: Int)] = [],
                            giftGoals: [String] = [], findStops: Bool? = nil) async throws -> Reply {
        var arguments: [String: Value] = [:]
        arguments["query"] = query.map(Value.string)
        arguments["slug"] = slug.map(Value.string)
        arguments["saved_goal_id"] = savedGoalID.map(Value.string)
        arguments["crafts"] = crafts.map(Value.int)
        arguments["price_surplus"] = priceSurplus.map(Value.bool)
        arguments["find_stops"] = findStops.map(Value.bool)
        if !giftGoals.isEmpty { arguments["gift_goals"] = .array(giftGoals.map(Value.string)) }
        if !alsoMake.isEmpty {
            arguments["also_make"] = .array(alsoMake.map { .object(["saved_goal_id": .string($0.goalID), "crafts": .int($0.crafts)]) })
        }
        return try await callForReply(RecipeLookup.tool.name, arguments: arguments)
    }
}
