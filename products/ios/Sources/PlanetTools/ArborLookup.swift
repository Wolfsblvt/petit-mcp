import Foundation
import MCP
import PlanetCore

enum ArborLookup {
    static let tool = Tool(name: "plan_luca_arbor", title: "What is my next Luca Arbor reward?",
        description: "Use this planet’s dated tree level or a player-reported current_level. Choose a node or milestone and optionally compare its cost to available_luca. Only the public table is requested.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["current_level": ["type": "integer", "minimum": 1],
                                     "node": ["type": "string", "minLength": 1],
                                     "available_luca": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], readings: [PlanetReading], role: PlanetReading.Role?,
                    reader: CatalogueReader, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ ["current_level", "node", "available_luca"].contains($0) }) else {
            throw MCPError.invalidParams("Supply a current_level, node or available_luca.")
        }
        func integer(_ key: String, minimum: Int) throws -> Int? {
            guard let value = args[key] else { return nil }
            guard case .int(let count) = value, count >= minimum else {
                throw MCPError.invalidParams("\(key) must be a whole number of at least \(minimum).")
            }
            return count
        }
        var node: String?
        if let value = args["node"] {
            guard case .string(let name) = value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Supply a node or milestone name.")
            }
            node = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let level = try integer("current_level", minimum: 1)
        let budget = try integer("available_luca", minimum: 0)
        let guide = try await ArborGuide.load(using: reader)
        func report(_ copy: AdviceLanguage) -> String {
            guide.report(readings: readings, role: role, level: level, node: node, availableLuca: budget, copy: copy)
        }
        return (report(.tool), showPlayer ? report(.player) : nil)
    }
}
