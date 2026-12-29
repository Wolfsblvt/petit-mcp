import Foundation
import MCP
import PlanetCore

enum FriendVisitLookup {
    static let special = Tool(name: "find_what_is_special", title: "What is special about my planet?",
        description: "What’s the most special thing about my planet? What could I show a friend? Read places, memories, stories, finds and finished goals from this journal. Quote the player’s words as theirs. Offer the first with its reason and let them decide. A Neighbor’s favor is only a dated reading. Private pages stay out. With nothing saved, ask what they love there and add nothing yourself. For the rarest or most valuable thing in the bag use review_bag_space.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": .object([:])],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    private static let conditions: Set<String> = ["language", "season", "planet_hour", "game_server", "weather", "galaxy"]

    static let tool = Tool(name: "plan_friend_visit", title: "Get ready for a friend’s visit",
        description: "My friend is coming over to my planet, can you help me get it ready? I’m visiting a friend, what should I bring? Can we visit each other from different servers? Use part hosting when they come here and visiting when the player goes there. Call it right away without asking who the friend is. Galaxy is where the visit happens, so name the friend’s when visiting. planet_hour now is the hour on the planet’s game server, or on game_server. It checks materials for a gift, spare things and flowers after saved plans, the player’s own places to show, and one catching stop to share. Give a short plan. Counts said here are not saved, and nothing about the friend is saved or sent.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "part": ["type": "string", "enum": ["hosting", "visiting"]],
            "language": CatalogueLanguage.schema, "said_counts": PantryLookup.saidCountsSchema,
            "keep_in_bag": NeighborGiftRoundLookup.reserveSchema,
            "season": ["type": "string", "enum": ["spring", "summer", "autumn", "winter", "year"]],
            "planet_hour": ["anyOf": [["type": "integer", "minimum": 0, "maximum": 23],
                                      ["type": "string", "description": "Now, tonight (22) or by day (12)"]]],
            "game_server": BeforeResetLookup.clockFields["game_server"]!,
            "weather": ["type": "string", "enum": ["rain", "snow", "dry"]],
            "galaxy": CatchAndGiveLookup.galaxyField
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func plan(_ args: [String: Value], reader: CatalogueReader, plan: PlayGoals?, pages: [MemoryPage],
                     readings: [PlanetReading], role: PlanetReading.Role? = nil, showPlayer: Bool = false) async throws
        -> (text: String, display: String?) {
        guard args.keys.allSatisfy(conditions.union(["part", "said_counts", "keep_in_bag"]).contains),
              case .string(let part) = args["part"] ?? .string("hosting"), ["hosting", "visiting"].contains(part) else {
            throw MCPError.invalidParams("Use hosting or visiting, game conditions, counts or reserves.")
        }
        let hosting = part == "hosting"
        // The player's own galaxy says nothing about a friend's planet.
        let question = try CatchAndGiveLookup.question(args.filter { conditions.contains($0.key) },
                                                       plan: hosting ? plan : nil, readings: hosting ? readings : [], role: hosting ? role : nil)
        let report = try await reader.friendVisit(
            hosting: hosting, plan: plan, said: args["said_counts"].map(PantryLookup.saidStacks) ?? [],
            keep: NeighborGiftRoundLookup.reserves(args["keep_in_bag"]), question: question,
            show: hosting ? Array(JournalTreasures(pages: pages, plan: plan).lines.prefix(3)) : [], showPlayer: showPlayer)
        guard let clock = question.clock else { return report }
        return (clock.line(copy: .tool) + "\n\n" + report.text,
                report.display.map { clock.line(copy: .player) + "\n\n" + $0 })
    }
}
