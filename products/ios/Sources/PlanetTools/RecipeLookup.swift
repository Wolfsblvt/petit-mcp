import Foundation
import MCP
import PlanetCore

enum RecipeLookup {
    static let tool = Tool(name: "lookup_cooking_recipe", title: "Look up a recipe",
        description: "Search cooking and crafting recipes by query or slug. Read a saved recipe offline with saved_goal_id. On a planet see how many crafts the counted bag covers, use crafts to scale requirements, and use price_surplus to compare the remaining harvest at the selected shop.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]], ["required": ["saved_goal_id"]]],
                      "properties": ["query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1],
                                     "saved_goal_id": ["type": "string", "format": "uuid"],
                                     "crafts": ["type": "integer", "minimum": 1], "price_surplus": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ arguments: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal, scope: PlayGoalScope,
                    shop: HomeShopReading?, sampleDate: Date?) async throws -> String {
        if let value = arguments["saved_goal_id"] {
            guard case .string(let text) = value, let id = UUID(uuidString: text),
                  arguments.keys.allSatisfy({ ["saved_goal_id", "crafts", "price_surplus"].contains($0) }) else { throw MCPError.invalidParams("Use a goal ID from this plan.") }
            let plan = try await goals.read(scope)
            guard let recipe = plan.goals.first(where: { $0.id == id })?.recipe else {
                return "This plan has no saved recipe for that goal."
            }
            var lines = ["Saved on this device: " + recipe.savedAt.ISO8601Format()] + recipe.instructions
            if scope.role != nil {
                guard case .int(let crafts) = arguments["crafts"] ?? .int(1), crafts > 0,
                      case .bool(let price) = arguments["price_surplus"] ?? .bool(false) else {
                    throw MCPError.invalidParams("Use a positive craft count and a boolean price_surplus.")
                }
                let packing = recipe.packing(in: plan, crafts: crafts)
                if price, sampleDate != nil { lines.append("Sample prices at the time of the reading.") }
                lines.append(price ? packing.sale(in: plan, using: shop, at: sampleDate ?? .now) : packing.report)
                if let batch = recipe.largestCountedBatch(in: plan) {
                    lines.append("Largest batch from the recorded counts: \(batch). Uncounted stacks may cover more.")
                }
                if !recipe.ingredientChoices.isEmpty {
                    lines.append("Ingredient options: " + recipe.ingredientChoices.map { "\($0.name) [\($0.id)]" }.joined(separator: ", "))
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
                             priceSurplus: Bool? = nil) async throws -> String {
        var arguments: [String: Value] = [:]
        arguments["query"] = query.map(Value.string)
        arguments["slug"] = slug.map(Value.string)
        arguments["saved_goal_id"] = savedGoalID.map(Value.string)
        arguments["crafts"] = crafts.map(Value.int)
        arguments["price_surplus"] = priceSurplus.map(Value.bool)
        let result = try await client.callTool(name: RecipeLookup.tool.name, arguments: arguments)
        let answer = result.content.compactMap { part -> String? in
            guard case .text(let text, _, _) = part else { return nil }
            return text
        }.joined(separator: "\n")
        if result.isError == true { throw MCPError.internalError(answer) }
        return answer
    }
}
