import Foundation
import MCP
import PlanetCore

enum RecipeLookup {
    static let tool = Tool(name: "lookup_cooking_recipe", title: "Look up a recipe",
        description: "Use a saved_goal_id from list_play_goals to read its saved recipe offline. To search Miracle Parade, send a recipe name or a returned slug for its ingredients and station.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]], ["required": ["saved_goal_id"]]],
                      "properties": ["query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1],
                                     "saved_goal_id": ["type": "string", "format": "uuid"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ arguments: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal, scope: PlayGoalScope) async throws -> String {
        guard arguments.count == 1 else { throw MCPError.invalidParams("Choose a recipe name, catalogue slug or saved goal ID.") }
        if let value = arguments["saved_goal_id"] {
            guard case .string(let text) = value, let id = UUID(uuidString: text) else { throw MCPError.invalidParams("Use a goal ID from this plan.") }
            guard let recipe = try await goals.read(scope).goals.first(where: { $0.id == id })?.recipe else {
                return "This plan has no saved recipe for that goal."
            }
            return (["Saved on this device: " + recipe.savedAt.ISO8601Format()] + recipe.instructions).joined(separator: "\n")
        }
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
    public func lookupRecipe(query: String? = nil, slug: String? = nil, savedGoalID: String? = nil) async throws -> String {
        var arguments: [String: Value] = [:]
        arguments["query"] = query.map(Value.string)
        arguments["slug"] = slug.map(Value.string)
        arguments["saved_goal_id"] = savedGoalID.map(Value.string)
        let result = try await client.callTool(name: RecipeLookup.tool.name, arguments: arguments)
        let answer = result.content.compactMap { part -> String? in
            guard case .text(let text, _, _) = part else { return nil }
            return text
        }.joined(separator: "\n")
        if result.isError == true { throw MCPError.internalError(answer) }
        return answer
    }
}
