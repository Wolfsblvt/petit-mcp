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

    static let subgroupCounts: Value = ["type": "object", "additionalProperties": false, "properties":
        .object(Dictionary(uniqueKeysWithValues: OmnidexRewards.subgroups.map {
            ($0, Value.object(["type": "integer", "minimum": 0]))
        }))]

    /// Discovery counts the player reports for this visit. They are never saved.
    static func counts(_ value: Value?) throws -> [String: Int] {
        guard case .object(let values) = value ?? .object([:]) else {
            throw MCPError.invalidParams("Supply subgroup counts as an object.")
        }
        var counts: [String: Int] = [:]
        for (key, value) in values {
            guard OmnidexRewards.subgroups.contains(key), case .int(let count) = value, count >= 0 else {
                throw MCPError.invalidParams("Use nonnegative whole numbers for fish, insects, shore-dwellers, crops or flowers.")
            }
            counts[key] = count
        }
        return counts
    }

    /// Put the closest known discovery reward first, leaving the other moves and their budget intact.
    /// Without a known milestone the move stays out and the reason explains what is missing.
    static func priorityMove(role: PlanetReading.Role?, readings: [PlanetReading], counts: [String: Int],
                             reader: CatalogueReader) async -> (move: String?, reason: String?) {
        if role == nil && counts.isEmpty {
            return (nil, "For reward advice, supply a discovery count or open a planet with a saved Planet Card.")
        }
        let guide: OmnidexRewards
        do { guide = try await OmnidexRewards.load(using: reader) }
        catch { return (nil, "The Omnidex reward table couldn’t be read. Try again later.") }
        let plan = guide.plan(role: role, readings: readings, counts: counts)
        let nearest = plan.nearest
        guard let gap = nearest.first?.gap else {
            if plan.tracks.isEmpty {
                return (nil, counts.isEmpty ? "For reward advice, supply a discovery count or save a Planet Card for this planet."
                                            : "No matching discovery counts yet. Try supplying a fish or flower count.")
            }
            return (nil, "No higher reward is listed for the counts you have. Check claims in your Omnidex.")
        }
        let names = nearest.map { $0.id.capitalized }.joined(separator: " or ")
        let entry = gap == 1 ? "new discovery" : "new discoveries"
        var lines = ["Closest Omnidex reward first · Open \(names) in your Omnidex and look for an undiscovered entry.",
                     "Your closest known reward takes \(gap) \(entry) in \(names)."]
        for track in nearest {
            lines.append([track.summary, track.prizes, track.source].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        if nearest.contains(where: { $0.id == "dishes" }) {
            lines.append("For a dish to try, use plan_dish_discoveries with this planet’s recipe notes.")
        }
        if let notice = guide.offlineNotice { lines.append(notice) }
        lines.append("Choose one track. Discoveries and reward claims need in-game confirmation.")
        return (lines.joined(separator: "\n"), nil)
    }

    static func run(_ args: [String: Value], role: PlanetReading.Role?, readings: [PlanetReading],
                    reader: CatalogueReader) async throws -> String {
        guard args.keys.allSatisfy({ $0 == "subgroup_counts" }) else {
            throw MCPError.invalidParams("Supply only subgroup counts for this planet.")
        }
        let counts = try Self.counts(args["subgroup_counts"])
        if role == nil && counts.isEmpty {
            return "Give a discovery count for fish, insects, shore-dwellers, crops or flowers, or open a planet with saved counts."
        }
        let guide = try await OmnidexRewards.load(using: reader)
        let report = guide.plan(role: role, readings: readings, counts: counts).report
        return [guide.offlineNotice, report].compactMap { $0 }.joined(separator: "\n")
    }
}
