import Foundation
import MCP
import PlanetCore

enum OmnidexLookup {
    static let tool = Tool(name: "plan_omnidex_rewards", title: "Which Omnidex reward is closest?",
        description: "Compare reported subgroup counts with public milestones, even without a planet. Include dated category counts and score when available. Do not divide a combined plants or creatures count.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "subgroup_counts": ["type": "object", "additionalProperties": false, "properties":
                .object(Dictionary(uniqueKeysWithValues: OmnidexRewards.subgroups.map {
                    ($0, Value.object(["type": "integer", "minimum": 0]))
                }))]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], role: PlanetReading.Role?, readings: [PlanetReading],
                    reader: CatalogueReader) async throws -> String {
        guard args.keys.allSatisfy({ $0 == "subgroup_counts" }),
              case .object(let values) = args["subgroup_counts"] ?? .object([:]) else {
            throw MCPError.invalidParams("Supply only subgroup counts for this planet.")
        }
        var counts: [String: Int] = [:]
        for (key, value) in values {
            guard OmnidexRewards.subgroups.contains(key), case .int(let count) = value, count >= 0 else {
                throw MCPError.invalidParams("Use nonnegative whole numbers for fish, insects, shore-dwellers, crops or flowers.")
            }
            counts[key] = count
        }
        if role == nil && counts.isEmpty {
            return "Give a discovery count for fish, insects, shore-dwellers, crops or flowers, or open a planet with saved counts."
        }
        let guide = try await OmnidexRewards.load(using: reader)
        let report = guide.plan(role: role, readings: readings, counts: counts).report
        return [guide.offlineNotice, report].compactMap { $0 }.joined(separator: "\n")
    }
}
