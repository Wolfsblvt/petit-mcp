import Foundation

/// A plot assessment uses only the conditions the player has actually checked.
public struct FarmingGuide: Decodable, Sendable {
    public enum Grade: String, CaseIterable, Sendable {
        case regular, plump, strange, dreamcrown, radiantCrown = "radiant_crown", stunted
        public var label: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized }
    }

    private struct Section: Decodable {
        let id: String
        let rows: [Row]
    }

    private struct Row: Decodable {
        let grade, how, check, effect, goal, perk, limits, mix: [String: String]?
        let level: Int?
        let fertilizer, reward: [Item]?
    }

    private struct Item: Decodable {
        let name: [String: String]?
        let qty: Int?

        var label: String? {
            guard let text = name?["eng"] else { return nil }
            return text + (qty.map { " × \($0)" } ?? "")
        }
    }

    public struct Plan: Sendable {
        public let care, target, nextLevel, fertilizers: [String]
    }

    private let sections: [Section]
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/farming?langs=eng")!
    public static let coverage = "Conditions and skill are your report. Growth stages don’t give a harvest time. A grade is never guaranteed."

    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        try await reader.read(Self.self, path: "datasets/farming", route: "datasets", params: [])
    }

    private func rows(_ id: String) -> [Row] { sections.first { $0.id == id }?.rows ?? [] }

    public func plan(grade: Grade, skill: Int?, watered: Bool?, pests: Bool?) -> Plan {
        var care: [String] = []
        if grade != .stunted {
            for (check, needed, question, action) in [
                ("The plot is watered", watered.map { !$0 }, "Check whether you watered this stage.", "Water this plot."),
                ("Pests are on the plant", pests, "Check the plant for pests.", "Remove the pests.")
            ] where needed != false {
                guard let rule = rows("care").first(where: { $0.check?["eng"] == check }) else {
                    care.append("No guide entry for “\(check)”.")
                    continue
                }
                let reason = rule.effect?["eng"].map { " " + $0 } ?? ""
                care.append((needed == nil ? question : action) + reason)
            }
            if care.isEmpty { care.append("Watered and free of pests at this stage.") }
        }

        var target = [grade.label]
        if let row = rows("grades").first(where: { $0.grade?["eng"] == grade.label }) {
            if let level = row.level {
                target.append("Requires Farming Skill \(level).")
                if let skill {
                    target.append(skill >= level ? "Your level meets the requirement." : "Your current level is \(skill). Level up first.")
                }
            }
            if let how = row.how?["eng"] { target.append(how) }
        } else { target.append("No growing conditions listed for this grade.") }

        var next: [String] = []
        var fertilizers: [String] = []
        if let skill {
            let later = rows("levels").filter { ($0.level ?? 0) > skill }
            if let row = later.min(by: { ($0.level ?? 0) < ($1.level ?? 0) }), let level = row.level {
                next = ["Farming Skill \(level)"] + [row.goal?["eng"], row.perk?["eng"]].compactMap { $0 }
                next += (row.reward ?? []).compactMap(\.label)
            }
            for row in rows("fertilizers") {
                guard let level = row.level, level <= skill else { continue }
                let names = (row.fertilizer ?? []).compactMap(\.label)
                guard !names.isEmpty else { continue }
                let notes = [row.effect?["eng"], row.limits?["eng"], row.mix?["eng"]].compactMap { $0 }
                fertilizers.append((["\(names.joined(separator: ", ")) · Level \(level)"] + notes).joined(separator: "\n"))
            }
        }
        return Plan(care: care, target: target, nextLevel: next, fertilizers: fertilizers)
    }
}
