import Foundation
import MCP
import PlanetCore

enum BagReviewLookup {
    static let tool = Tool(name: "review_bag_space", title: "My bag is full. What can I spare?",
        description: "Check counted stacks against open goals, learned dishes and extra keep_in_bag quantities by catalogue ID. Give language and said_counts by game name for this answer only, even without a planet. Show the dated remainder, recounts, cooking leads, Neighbor gifts and normal Dough prices. Spare is only what this plan leaves. Never recommend throwing anything away. Use the returned offset for more stacks with the same inputs.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "said_counts": PantryLookup.saidCountsSchema,
            "keep_in_bag": NeighborGiftRoundLookup.reserveSchema, "offset": ["type": "integer", "minimum": 0]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ args: [String: Value], reader: CatalogueReader, plan: PlayGoals?, card: PlanetReading?) async throws -> String {
        guard args.keys.allSatisfy(["language", "said_counts", "keep_in_bag", "offset"].contains),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use a language, said counts, extra reserves or a nonnegative stack offset.")
        }
        let said = try args["said_counts"].map(PantryLookup.saidStacks) ?? []
        let keep = try NeighborGiftRoundLookup.reserves(args["keep_in_bag"])
        let language = try CatalogueLanguage.read(args["language"])
        return try await reader.reviewBag(plan: plan, card: card, said: said, keep: keep, language: language, offset: offset)
    }
}
