import Foundation
import MCP
import PlanetCore

enum RecipeLookup {
    static let tool = Tool(name: "lookup_cooking_recipe", title: "Look up a recipe",
        description: "Search Miracle Parade by recipe name or get ingredients, valid substitutions and cooking station by a returned slug. Only the recipe name or slug goes to the public provider.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]]],
                      "properties": ["query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ arguments: [String: Value], guide: RecipeGuide) async throws -> String {
        guard arguments.count == 1 else { throw MCPError.invalidParams("Supply either a recipe name or its catalogue slug.") }
        if case .string(let query) = arguments["query"] {
            let recipes = try await guide.search(query)
            if recipes.isEmpty { return "Miracle Parade returned no recipes for that name." }
            return (["Miracle Parade recipe matches:"] + recipes.map { "\($0.title) (slug: \($0.slug))" }).joined(separator: "\n")
        }
        guard case .string(let slug) = arguments["slug"] else { throw MCPError.invalidParams("Choose a recipe name or a returned slug.") }
        let recipe = try await guide.recipe(slug)
        var lines = [recipe.title]
        if let station = recipe.station { lines.append("Cooked in: " + station) }
        if let quality = recipe.quality { lines.append("Quality: " + quality) }
        if let slots = recipe.dish?.slots, !slots.isEmpty {
            for slot in slots {
                var line = (slot.qty.map { "\($0) × " } ?? "") + slot.title
                if !slot.examples.isEmpty { line += " — options: " + slot.examples.joined(separator: ", ") }
                lines.append(line)
            }
        } else { lines.append(recipe.ingredients ?? "No ingredient list was supplied.") }
        lines.append("Community recipe reference: " + recipe.source.absoluteString)
        return lines.joined(separator: "\n")
    }
}

extension LocalPlanetSession {
    /// Ask the public catalogue through the same MCP operation the native assistant uses.
    public func lookupRecipe(query: String? = nil, slug: String? = nil) async throws -> String {
        var arguments: [String: Value] = [:]
        arguments["query"] = query.map(Value.string)
        arguments["slug"] = slug.map(Value.string)
        let result = try await client.callTool(name: RecipeLookup.tool.name, arguments: arguments)
        let answer = result.content.compactMap { part -> String? in
            guard case .text(let text, _, _) = part else { return nil }
            return text
        }.joined(separator: "\n")
        if result.isError == true { throw MCPError.internalError(answer) }
        return answer
    }
}
