import Foundation

/// Public level rewards and node costs. All player inputs stay on the device.
public struct ArborGuide: Decodable, Sendable {
    private struct Amount: Decodable, Sendable {
        let name: [String: String]?
        let qty: Int?

        var display: String? {
            guard let title = name?["eng"], !title.isEmpty, let qty, qty >= 0 else { return nil }
            return "\(qty) × \(title)"
        }
    }

    private struct Row: Decodable, Sendable {
        let level: Int?
        let reward: [Amount]?
        let node, milestone: [String: String]?
        let cost: [Amount]?
    }

    private struct Section: Decodable, Sendable {
        let id: String
        let rows: [Row]
    }

    private let sections: [Section]
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/luca-arbor?langs=eng")!

    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        let guide = try await reader.read(Self.self, path: "datasets/luca-arbor", route: "datasets", params: [])
        guard guide.sections.contains(where: { ["nodes", "level-rewards"].contains($0.id) && !$0.rows.isEmpty }) else {
            throw CatalogueReader.Failure.unavailable
        }
        return guide
    }

    private func rows(_ id: String) -> [Row] {
        sections.filter { $0.id == id }.flatMap(\.rows)
    }

    public var nodes: [String] {
        var seen = Set<String>()
        return rows("nodes").compactMap { $0.node?["eng"] }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Every listed Luca price per node, cheapest first, so a next step is visible before choosing one.
    private func lucaCosts(copy: AdviceLanguage) -> [String] {
        var prices: [String: [Int]] = [:]
        for row in rows("nodes") {
            guard let node = row.node?["eng"], !node.isEmpty, let cost = row.cost, cost.count == 1,
                  cost[0].name?["eng"] == "Luca", let price = cost[0].qty, price >= 0 else { continue }
            prices[node, default: []].append(price)
        }
        return prices.sorted { a, b in (a.value.min() ?? 0, a.key) < (b.value.min() ?? 0, b.key) }.map { node, amounts in
            copy.core("%@: %@ Luca", copy == .player ? copy.core("“%@”", node) : node, copy.names(amounts.sorted().map(copy.number)))
        }
    }

    /// Show the next reward from a player-entered or dated tree level and the matching node milestones.
    public func report(readings: [PlanetReading], role: PlanetReading.Role?, level: Int? = nil,
                       node: String? = nil, availableLuca: Int? = nil, copy: AdviceLanguage = .tool) -> String {
        var lines: [String] = []
        let observed = readings.filter { $0.role == role && ($0.counters["profile.tree_level"] ?? 0) > 0 }
        let newest = observed.map(\.observedAt).max()
        let latest = observed.filter { $0.observedAt == newest }
        let levels = Set(latest.compactMap { $0.counters["profile.tree_level"] })
        let current = level ?? (levels.count == 1 ? levels.first : nil)
        if let current, current > 0, current < Int.max {
            let evidence = level != nil ? copy.core("player report") : latest.map(\.source).sorted().joined(separator: " / ")
            let date = level == nil ? newest.map { " · " + copy.stamp($0) } ?? "" : ""
            lines.append(copy.core("Tree level %@ · %@%@", copy.number(current), evidence, date))
            let next = current + 1
            let matches = rows("level-rewards").filter { $0.level == next }
            if matches.count == 1, let amounts = Self.amounts(matches[0].reward) {
                lines.append(copy.core("Level %@ reward: %@.", copy.number(next), copy == .player ? copy.core("“%@”", amounts) : amounts))
            } else { lines.append(copy.core("No confirmed reward listed for level %@.", copy.number(next))) }
        } else {
            lines.append(copy.core(levels.count > 1 ? "Your latest tree readings disagree. Enter the level shown in game."
                : "Enter your tree level to check the next reward."))
        }

        if let node, !node.isEmpty {
            let matches = rows("nodes").filter { row in
                [row.node?["eng"], row.milestone?["eng"]].compactMap { $0 }.contains { $0.caseInsensitiveCompare(node) == .orderedSame }
            }
            if matches.isEmpty { lines.append(copy.core("No listed node or milestone matches %@.", node)) }
            for row in matches {
                let name = [row.node?["eng"], row.milestone?["eng"]].compactMap { $0 }.joined(separator: " · ")
                let label = copy == .player ? copy.core("“%@”", name) : name
                let cost = Self.amounts(row.cost).map { copy == .player ? copy.core("“%@”", $0) : $0 }
                var line = "\(label): " + (cost ?? copy.core("cost unknown"))
                if let availableLuca, availableLuca >= 0, let cost = row.cost, cost.count == 1,
                   cost[0].name?["eng"] == "Luca", let price = cost[0].qty, price >= 0 {
                    line += price > availableLuca ? copy.core(" · %@ more Luca needed", copy.number(price - availableLuca)) : copy.core(" · within your reported Luca budget")
                }
                lines.append(line)
            }
        } else {
            lines.append(copy.core("Choose a node: %@", copy.names(nodes)))
            lines += lucaCosts(copy: copy)
            lines.append(copy.core("Luca pays for nodes. A Luca Fruit is something else: it goes into a fruit slot of the tree and restyles the planet’s grass, rivers, beaches, cliffs, reefs or sky."))
        }
        lines.append(copy.core("Check the open milestone and prerequisites in game. The readings do not identify purchased nodes."))
        lines.append(copy.core("Source: Miracle Parade · %@", Self.source.absoluteString))
        return lines.joined(separator: "\n")
    }

    private static func amounts(_ values: [Amount]?) -> String? {
        guard let values, !values.isEmpty else { return nil }
        let names = values.compactMap(\.display)
        return values.count == names.count ? names.joined(separator: ", ") : nil
    }
}
