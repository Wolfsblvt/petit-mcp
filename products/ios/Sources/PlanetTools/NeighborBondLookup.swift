import Foundation
import MCP
import PlanetCore

enum NeighborBondLookup {
    static let tool = Tool(name: "plan_neighbor_bonds", title: "Whose friendship should I raise first?",
        description: "What do I unlock next from Glenn or each Neighbor? Compare BFF outfits and Secret Recipes. Use reward for a named gift, aim=neglected for visits, and progress for reported Bond levels. At a reported Bond 8, explain the optional Friendship Flower. When journal writing is available, offer to remember a bloom in the player's words and save only on explicit request. Show only the next Memo unless asked for later ones.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "neighbor": MoveInLookup.name, "reward": MoveInLookup.name, "language": CatalogueLanguage.schema,
            "aim": ["type": "string", "enum": ["quickest", "neglected"]], "later_memos": ["type": "boolean"],
            "progress": ["type": "array", "maxItems": 50, "items": [
                "type": "object", "additionalProperties": false, "required": ["neighbor", "bond_level"],
                "properties": ["neighbor": MoveInLookup.name, "bond_level": MoveInLookup.count, "observed_at": MoveInLookup.date]
            ]]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], readings: [PlanetReading], plan: PlayGoals?, reader: CatalogueReader,
                    showPlayer: Bool) async throws -> (text: String, display: String?) {
        let now = Date.now
        let invalid = MCPError.invalidParams("Give one reported Bond level per Neighbor and choose quickest or neglected.")
        guard args.keys.allSatisfy(["neighbor", "reward", "language", "aim", "later_memos", "progress"].contains),
              case .string(let aim) = args["aim"] ?? .string("quickest"), ["quickest", "neglected"].contains(aim),
              case .bool(let later) = args["later_memos"] ?? .bool(false),
              case .array(let rows) = args["progress"] ?? .array([]), rows.count <= 50 else { throw invalid }
        let progress = try rows.map { value in
            guard case .object(let fields) = value, fields["bond_level"] != nil, fields["starsea_encounters"] == nil else {
                throw invalid
            }
            return try MoveInLookup.progress(fields, now: now)
        }
        return try await NeighborBonds.report(neighbor: MoveInLookup.text(args["neighbor"]),
                                              reward: MoveInLookup.text(args["reward"]), neglected: aim == "neglected",
                                              progress: progress, later: later, language: CatalogueLanguage.read(args["language"]),
                                              readings: readings, plan: plan, reader: reader, now: now, showPlayer: showPlayer)
    }
}
