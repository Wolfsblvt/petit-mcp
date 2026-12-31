import Foundation
import MCP
import PlanetCore

enum FlowerBreedingLookup {
    static let tool = Tool(name: "plan_flower_breeding", title: "Breed flowers and check my parents",
        description: "How do I start breeding flowers, or which flowers do I need for a purple one? Pass target as a flower, color or catalogue ID. Show all choices for a color. Omit target for new colors the counted bag can breed now. Give beginner bed steps even when counts are unknown. Explain dates, reservations, seed purchases and pairs in order. Breeding can take several tries.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "target": ["type": "string", "minLength": 1, "maxLength": 300], "language": CatalogueLanguage.schema]],
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, plan: PlayGoals?,
                       showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ $0 == "target" || $0 == "language" }) else {
            throw MCPError.invalidParams("Give a flower or color and the game language.")
        }
        var target: String?
        if let value = arguments["target"] {
            guard case .string(let name) = value, (1...300).contains(name.count),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give a flower or color, or omit target to check your bag.")
            }
            target = name
        }
        return try await reader.flowerPlanAnswer(target: target, language: CatalogueLanguage.read(arguments["language"]),
                                                plan: plan, showPlayer: showPlayer)
    }
}
