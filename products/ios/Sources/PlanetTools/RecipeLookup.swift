import Foundation
import MCP
import PlanetCore

enum RecipeLookup {
    private static let additionalRecipes: Value = [
        "type": "array", "items": ["type": "object", "additionalProperties": false,
            "required": ["saved_goal_id", "crafts"],
            "properties": ["saved_goal_id": ["type": "string", "format": "uuid"],
                           "crafts": ["type": "integer", "minimum": 1]]]]

    static let tool = Tool(name: "lookup_cooking_recipe", title: "Look up a recipe",
        description: "Search cooking and crafting recipes by query or slug. Read a saved recipe offline with saved_goal_id. On a planet set crafts and include other saved goals in also_make to allocate the same bag once across them. Use gift_goals to reserve one item per open gift visit first. Use price_surplus to compare the remaining harvest at the selected shop.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]], ["required": ["saved_goal_id"]]],
                      "properties": ["query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1],
                                     "saved_goal_id": ["type": "string", "format": "uuid"],
                                     "also_make": additionalRecipes,
                                     "find_stops": ["type": "boolean", "description": "On request, look up possible gathering stops for unfilled slots by public item ID. Saved planet recipes only."],
                                     "gift_goals": ["type": "array", "items": ["type": "string", "format": "uuid"]],
                                     "crafts": ["type": "integer", "minimum": 1], "price_surplus": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ arguments: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal, scope: PlayGoalScope,
                    shop: HomeShopReading?, sampleDate: Date?) async throws -> String {
        if let value = arguments["saved_goal_id"] {
            guard case .string(let text) = value, let id = UUID(uuidString: text),
                  arguments.keys.allSatisfy({ ["saved_goal_id", "crafts", "also_make", "gift_goals", "price_surplus", "find_stops"].contains($0) }) else { throw MCPError.invalidParams("Use a goal ID from this plan.") }
            let plan = try await goals.read(scope)
            guard let recipe = plan.goals.first(where: { $0.id == id })?.recipe else {
                return "This plan has no saved recipe for that goal."
            }
            var lines = ["Saved on this device: " + recipe.savedAt.ISO8601Format()] + recipe.instructions
            if scope.role != nil {
                guard case .int(let crafts) = arguments["crafts"] ?? .int(1), crafts > 0,
                      case .bool(let price) = arguments["price_surplus"] ?? .bool(false),
                      case .bool(let findStops) = arguments["find_stops"] ?? .bool(false) else {
                    throw MCPError.invalidParams("Use a positive craft count and booleans for price_surplus and find_stops.")
                }
                guard case .array(let extra) = arguments["also_make"] ?? .array([]) else {
                    throw MCPError.invalidParams("Use a list of additional recipe goals.")
                }
                var orders = [(id, crafts)]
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
                let packing = plan.packRecipes(orders, giftGoals: visits)
                if price, sampleDate != nil { lines.append("Sample prices at the time of the reading.") }
                lines.append(price ? packing.sale(in: plan, using: shop, at: sampleDate ?? .now) : packing.report)
                if !packing.smallerBatches.isEmpty {
                    lines.append("Try one change at a time. Keep the other recipes and gifts.")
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
                    lines.append(label + ": " + saved.ingredientChoices.map { "\($0.name) [\($0.id)]" }.joined(separator: ", "))
                }
            } else if arguments.count != 1 { throw MCPError.invalidParams("Open the recipe goal on the planet whose bag you want to check.") }
            return lines.joined(separator: "\n")
        }
        guard arguments.count == 1 else { throw MCPError.invalidParams("Choose a recipe name, catalogue slug or saved goal ID.") }
        if case .string(let query) = arguments["query"] {
            let recipes = try await guide.search(query)
            if recipes.isEmpty { return "Miracle Parade returned no recipes for that name." }
            return (["Miracle Parade recipe matches:"] + recipes.map { "\($0.title) (slug: \($0.slug))" }).joined(separator: "\n")
        }
        guard case .string(let slug) = arguments["slug"] else { throw MCPError.invalidParams("Choose a recipe name or a returned slug.") }
        let recipe = try await guide.recipe(slug)
        return SavedRecipe(recipe).instructions.joined(separator: "\n")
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
