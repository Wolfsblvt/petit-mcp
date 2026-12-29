import Foundation
import MCP
import PlanetCore

enum AchievementLookup {
    static let tool = Tool(name: "plan_achievements", title: "Which achievements am I close to?",
        description: "Find easy achievement tiers for tonight, or ask by name or goal (Bug Wrangler, Dye furniture). Give count for this call only. Omit query for a shortlist. Check unknowns in game.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["query": ["type": "string", "minLength": 1],
                                     "count": ["type": "integer", "minimum": 0],
                                     "language": CatalogueLanguage.schema]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], readings: [PlanetReading], plan: PlayGoals?, reader: CatalogueReader,
                    showPlayer: Bool = false) async throws -> AchievementGuide.Answer {
        guard args.keys.allSatisfy(["query", "count", "language"].contains),
              case .string(let query) = args["query"] ?? .string(""),
              args["query"] == nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Give an achievement name or goal, or omit query for a shortlist.")
        }
        let count: Int?
        if let value = args["count"] {
            guard case .int(let number) = value, number >= 0 else {
                throw MCPError.invalidParams("Give a nonnegative whole count.")
            }
            count = number
        } else {
            count = nil
        }
        return try await AchievementGuide.shortlist(query: query, count: count, language: CatalogueLanguage.read(args["language"]),
                                                     readings: readings, plan: plan, reader: reader, showPlayer: showPlayer)
    }
}
