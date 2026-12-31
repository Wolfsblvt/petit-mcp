import Foundation
import MCP
import PlanetCore

enum FlowerBreedingLookup {
    static let tool = Tool(name: "plan_flower_breeding", title: "Breed flowers and check my parents",
        description: "How do I start breeding flowers, or which flowers do I need for a purple one? Pass target as a flower, color or catalogue ID. Show all choices for a color. To check or plan planting, pass plants_in_bed as flower catalogue IDs and whole-plant counts currently in the garden. Saved bag counts are picked flowers and cannot satisfy parent steps. Omit target to find crosses possible from plants_in_bed. Breeding can take several tries.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "target": ["type": "string", "minLength": 1, "maxLength": 300], "language": CatalogueLanguage.schema,
            "plants_in_bed": ["type": "object", "additionalProperties": ["type": "integer", "minimum": 0]]]],
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, plan: PlayGoals?,
                       showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ ["target", "language", "plants_in_bed"].contains($0) }) else {
            throw MCPError.invalidParams("Give a flower or color, the game language, or whole-plant counts in plants_in_bed.")
        }
        var target: String?
        if let value = arguments["target"] {
            guard case .string(let name) = value, (1...300).contains(name.count),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give a flower or color, or omit target to check your bag.")
            }
            target = name
        }
        var plantsInBed: [String: Int] = [:]
        if let value = arguments["plants_in_bed"] {
            guard case .object(let values) = value, values.count <= 500 else {
                throw MCPError.invalidParams("Give plants_in_bed as flower catalogue IDs mapped to nonnegative whole-plant counts.")
            }
            for (id, count) in values {
                guard case .int(let amount) = count, amount >= 0 else {
                    throw MCPError.invalidParams("Give plants_in_bed as flower catalogue IDs mapped to nonnegative whole-plant counts.")
                }
                plantsInBed[id] = amount
            }
            let guide = try await reader.flowerBreedingGuide(language: CatalogueLanguage.read(arguments["language"]))
            let knownIDs = Set(guide.flowers.map(\.id))
            guard plantsInBed.keys.allSatisfy(knownIDs.contains) else {
                throw MCPError.invalidParams("Use only flower catalogue IDs from the current breeding guide.")
            }
        }
        return try await reader.flowerPlanAnswer(target: target, language: CatalogueLanguage.read(arguments["language"]),
                                                plan: plan, showPlayer: showPlayer, plantsInBed: plantsInBed)
    }
}
