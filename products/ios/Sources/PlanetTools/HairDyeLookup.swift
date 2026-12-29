import Foundation
import MCP
import PlanetCore

enum HairDyeLookup {
    private static let name: Value = ["type": "string", "minLength": 1, "maxLength": 300]
    static let tool = Tool(name: "plan_hair_dye", title: "What hair color can I dye with my flowers?",
        description: "How do I get lavender hair? What can I dye with my flowers? Which color do 40 white lilies and 30 red roses give? Use target for a hair family or shade, language for game names and said_counts with name and quantity for this answer only. Otherwise check the dated bag. Show the pair, amounts, gaps and unknowns. Flowers dye the base, Spellbubbles the highlights. Name the inferred family and explain the random shade. Ask about unclear flowers.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "target": name, "language": CatalogueLanguage.schema,
            "said_counts": ["type": "array", "minItems": 1, "maxItems": 500,
                "items": ["type": "object", "additionalProperties": false, "required": ["name", "quantity"],
                    "properties": ["name": name, "quantity": ["type": "integer", "minimum": 0]]]]]],
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, plan: PlayGoals?, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        func text(_ value: Value?) throws -> String {
            guard case .string(let raw) = value, (1...300).contains(raw.count),
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give the flower or hair color name.")
            }
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard arguments.keys.allSatisfy({ ["target", "language", "said_counts"].contains($0) }) else {
            throw MCPError.invalidParams("Use target, language and said_counts.")
        }
        let target = try arguments["target"].map { try text($0) }
        var counts: [(name: String, quantity: Int)] = []
        if let value = arguments["said_counts"] {
            guard case .array(let rows) = value, (1...500).contains(rows.count) else {
                throw MCPError.invalidParams("Give 1 to 500 counted flowers.")
            }
            for row in rows {
                guard case .object(let fields) = row, fields.count == 2,
                      case .int(let quantity) = fields["quantity"], quantity >= 0 else {
                    throw MCPError.invalidParams("Give a name and a whole count of zero or more for each flower.")
                }
                counts.append((try text(fields["name"]), quantity))
            }
        }
        return try await reader.hairDyeReport(target: target, language: CatalogueLanguage.read(arguments["language"]),
                                              saidCounts: counts, plan: plan, showPlayer: showPlayer)
    }
}
