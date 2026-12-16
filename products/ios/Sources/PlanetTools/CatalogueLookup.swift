import Foundation
import MCP
import PlanetCore

enum CatalogueLookup {
    static let tool = Tool(name: "search_catalogue", title: "Find a game item by name",
        description: "Find public items, materials, crops, recipes and other entries by name. Use it when the player names an item and you need its exact catalogue ID for a gathering trip. This sends the search term to Miracle Parade. Use only a public game name and clarify if multiple entries match.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["query"],
                      "properties": ["query": ["type": "string", "minLength": 1, "maxLength": 100],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 25]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader) async throws -> String {
        guard arguments.keys.allSatisfy({ $0 == "query" || $0 == "limit" }),
              case .string(let query) = arguments["query"],
              (1...100).contains(query.trimmingCharacters(in: .whitespacesAndNewlines).count),
              case .int(let limit) = arguments["limit"] ?? .int(8), (1...25).contains(limit) else {
            throw MCPError.invalidParams("Enter a public game name of up to 100 characters and an optional result limit from 1 to 25.")
        }
        let matches = try await reader.searchEntries(query, limit: limit)
        guard !matches.isEmpty else { return "Miracle Parade returned no entries for this search." }
        let rows = matches.map { "\($0.name) · \($0.kind) · catalogue ID \($0.id) · slug \($0.slug)" }
        return (["Miracle Parade · public catalogue results"] + rows).joined(separator: "\n")
    }
}
