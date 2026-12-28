import Foundation

/// A public quest table. The player's search and journal stay on the device.
public struct MemoGuide: Decodable, Sendable {
    private struct Person: Decodable, Sendable {
        let ref: String?
        let name: [String: String]?
    }

    private struct Row: Decodable, Sendable {
        let memo, feature, unlock, description: [String: String]?
        let neighbor: [Person]?

        var title: String { memo?["eng"] ?? feature?["eng"] ?? "" }
        func title(in language: String) -> String { memo?.gameName(language) ?? feature?.gameName(language) ?? title }

        /// A recipe can be named by the Memo itself, its instruction or its story.
        var recipeClues: [String] {
            [memo?["eng"], unlock?["eng"], description?["eng"]].compactMap { $0 }
        }

        // The source gives a sentence instead of a Memo ID. Only join an explicit requirement.
        var requiredMemo: String? {
            guard let condition = unlock?["eng"] else { return nil }
            let prefix = "Finish the memo \""
            let text = condition.hasSuffix(".") ? String(condition.dropLast()) : condition
            guard text.hasPrefix(prefix), text.hasSuffix("\"") else { return nil }
            let title = text.dropFirst(prefix.count).dropLast()
            guard !title.isEmpty, !title.contains("\"") else { return nil }
            return MemoGuide.key(String(title))
        }

        func clues(in language: String) -> [String] {
            var lines: [String] = []
            let people = (neighbor ?? []).compactMap { $0.name?.gameName(language) ?? $0.ref }
            if !people.isEmpty { lines.append("Neighbors: " + people.joined(separator: ", ")) }
            if let condition = unlock?["eng"] { lines.append("Requirement: " + condition) }
            if let story = description?["eng"] { lines.append("Story clues: " + story) }
            if description?["eng"] == nil && unlock?["eng"] == nil { lines.append("Check the objective in your in-game Memo.") }
            return lines
        }
    }

    private struct Section: Decodable, Sendable {
        let id: String
        let rows: [Row]
    }

    public struct Entry: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let category: String
        public let details: String
        public let neighborNames: [String]
        let recipeClues: [String]

        public func goal(sample: Bool) -> PlayGoal {
            var goal = PlayGoal(title: category == "Feature" ? "Unlock " + title : "Memo · " + title)
            let source = sample ? "Sample story" : "Miracle Parade reference · Check your current stage in game."
            goal.setNote(details + "\n" + source)
            return goal
        }
    }

    // These Memos name an appliance explicitly. Recipe discovery levels are separate.
    private static let appliances = [
        "oven": "Try Out New Kitchen Appliances",
        "blender": "More New Kitchen Appliances"
    ]

    static func applianceMemo(for station: String?) -> String? {
        station.flatMap { appliances[key($0)] }
    }

    /// Recognize the appliance locally, including a question phrased in full.
    public static func applianceClues(in query: String) -> [String] {
        let words = Set(key(query).split { !$0.isLetter }.map(String.init))
        return appliances.keys.sorted().compactMap { name in
            guard words.contains(name) || words.contains(name + "s"), let memo = appliances[name] else { return nil }
            return "\(name.capitalized) · Talk to Mobai. Check the Memo “\(memo)” for your current stage.\nhttps://miracleparade.com/data/quests"
        }
    }

    private let sections: [Section]
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/quests?langs=eng")!

    private enum CodingKeys: CodingKey { case sections }
    private var language = "eng"

    public static func load(using reader: CatalogueReader = .shared, language: String = "eng") async throws -> Self {
        var guide = try await reader.read(Self.self, path: "datasets/quests", route: "datasets", params: [],
                                          language: language, publicGuide: true)
        guide.language = language
        guard guide.sections.contains(where: {
            ["feature-unlocks", "neighbor-memos", "planet-memos"].contains($0.id) && !$0.rows.isEmpty
        }) else { throw CatalogueReader.Failure.unavailable }
        return guide
    }

    private static func key(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil).replacingOccurrences(of: "’", with: "'")
    }

    /// Show features by default. Keep every possible Memo when titles coincide.
    public func search(_ query: String = "", neighbor: String = "") -> [Entry] {
        let key = Self.key(query)
        let wanted = Self.applianceMemo(for: key).map(Self.key) ?? key
        let person = Self.key(neighbor)
        let features = sections.filter { $0.id == "feature-unlocks" }.flatMap(\.rows)
        let memos = sections.filter { ["neighbor-memos", "planet-memos"].contains($0.id) }
        var exact: [Entry] = []
        var partial: [Entry] = []
        func append(_ row: Row, _ id: String, _ category: String, _ details: [String], recipeClues: [String]) {
            let names = (row.neighbor ?? []).compactMap { $0.name?.gameName(language) }
            let item = Entry(id: id, title: row.title(in: language), category: category, details: details.joined(separator: "\n"),
                             neighborNames: names, recipeClues: recipeClues)
            if Self.key(row.title) == wanted || Self.key(item.title) == wanted { exact.append(item) } else { partial.append(item) }
        }
        if person.isEmpty {
            for (index, row) in features.enumerated() where !row.title.isEmpty {
                guard wanted.isEmpty || Self.key(row.title).contains(wanted) || Self.key(row.title(in: language)).contains(wanted) else { continue }
                var details = row.clues(in: language)
                var requiredMemos: [Row] = []
                if let required = row.requiredMemo {
                    requiredMemos = memos.flatMap(\.rows).filter { Self.key($0.title) == required }
                    if requiredMemos.count > 1 { details.append("Several Memos share this title. Check which one is active.") }
                    for candidate in requiredMemos { details += [candidate.title(in: language)] + candidate.clues(in: language) }
                }
                append(row, "feature-\(index)", "Feature", details, recipeClues: requiredMemos.flatMap(\.recipeClues))
            }
        }
        if !wanted.isEmpty || !person.isEmpty {
            for section in memos {
                for (index, row) in section.rows.enumerated() where !row.title.isEmpty {
                    let title = Self.key(row.title)
                    guard wanted.isEmpty || title.contains(wanted) || Self.key(row.title(in: language)).contains(wanted) else { continue }
                    let people = (row.neighbor ?? []).flatMap { [$0.ref, $0.name?["eng"], $0.name?[language]] }.compactMap { $0 }
                    guard person.isEmpty || people.contains(where: { Self.key($0) == person }) else { continue }
                    let unlocks = features.filter { $0.requiredMemo == title }.map { $0.title(in: language) }
                    var details = row.clues(in: language)
                    if !unlocks.isEmpty { details.append("Unlocks: " + unlocks.joined(separator: ", ")) }
                    append(row, "\(section.id)-\(index)", section.id == "planet-memos" ? "Planet Memo" : "Neighbor Memo",
                           details, recipeClues: row.recipeClues)
                }
            }
        }
        return exact + partial
    }
}
