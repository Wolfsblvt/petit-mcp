import MCP
import PlanetCore

enum NeighborLookup {
    static let plan = Tool(name: "plan_neighbor_gift", title: "Plan a Neighbor gift visit",
        description: "When asked, save a selected catalogue gift for a Neighbor in this plan. Replaces the gift on an open visit to that Neighbor. Use lookup_neighbor_gifts for the slug and gift ID.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["slug", "gift_id"],
                      "properties": ["slug": ["type": "string"], "gift_id": ["type": "string"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static func save(_ arguments: [String: Value], guide: NeighborGuide, journal: PlayGoalJournal,
                     scope: PlayGoalScope) async throws -> PlayGoal {
        guard arguments.count == 2, case .string(let slug) = arguments["slug"], case .string(let id) = arguments["gift_id"],
              !id.isEmpty else { throw MCPError.invalidParams("Supply the Neighbor slug and listed gift ID.") }
        let visit = try await guide.visit(slug)
        do { return try await journal.planGiftVisit(visit, giftID: id, in: scope) }
        catch PlayGoalJournal.InputError.invalidGoal { throw MCPError.invalidParams("Choose a gift listed for this Neighbor.") }
        catch PlayGoalJournal.InputError.ambiguousGoal { throw MCPError.invalidParams("Several visits to this Neighbor are open. Finish the earlier visit first.") }
    }

    static let tool = Tool(name: "lookup_neighbor_gifts", title: "What should I bring a Neighbor?",
        description: "Search the public Miracle Parade catalogue by Neighbor name. Use a returned slug for loved, liked and disliked gifts and the listed birthday.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]]],
                      "properties": ["query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ arguments: [String: Value], guide: NeighborGuide) async throws -> String {
        guard arguments.count == 1 else { throw MCPError.invalidParams("Supply one Neighbor name or catalogue slug.") }
        if case .string(let query) = arguments["query"] {
            let matches = try await guide.search(query)
            if matches.isEmpty { return "Miracle Parade returned no Neighbors with that name." }
            return matches.map { "\($0.title) (slug: \($0.slug))" }.joined(separator: "\n")
        }
        guard case .string(let slug) = arguments["slug"] else { throw MCPError.invalidParams("Use a returned Neighbor slug.") }
        return try await guide.visit(slug).report
    }
}
