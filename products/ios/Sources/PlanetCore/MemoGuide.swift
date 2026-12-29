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

        func clues(in language: String, copy: AdviceLanguage = .tool) -> [String] {
            var lines: [String] = []
            let people = (neighbor ?? []).compactMap { $0.name?.gameName(language) ?? $0.ref }
            if !people.isEmpty { lines.append(copy.core("Neighbors: %@", people.joined(separator: ", "))) }
            if let condition = unlock?.gameName(language) { lines.append(copy.core("Requirement: %@", condition)) }
            if let story = description?.gameName(language) { lines.append(copy.core("Story clues: %@", story)) }
            if description?.gameName(language) == nil && unlock?.gameName(language) == nil { lines.append(copy.core("Check the objective in your in-game Memo.")) }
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
        /// Labels and source wording in the language of the search.
        public let details: String
        public let neighborNames: [String]
        let recipeClues: [String]

        public func category(copy: AdviceLanguage) -> String { copy.core(category) }

        public func goal(sample: Bool) -> PlayGoal {
            let copy = AdviceLanguage.player
            var goal = PlayGoal(title: copy.core(category == "Feature" ? "Unlock %@" : "Memo · %@", title))
            let source = copy.core(sample ? "Sample story" : "Miracle Parade reference · Check your current stage in game.")
            goal.setNote(details + "\n" + source)
            return goal
        }
    }

    // The game names and everyday aliases match the server's cookware lookup.
    // Match the player's language only: "four potatoes" in English is not an oven.
    public enum Appliance: String, CaseIterable, Sendable {
        case pot = "Cooking Pot", blender = "Blender", oven = "Oven"

        /// Name an appliance the same way whether a report or a recipe calls it Oven or Ofen.
        static func key(_ name: String) -> String {
            // The Vietnamese catalogue writes a line break inside its blender's name.
            let said = MemoGuide.key(name.replacingOccurrences(of: "\\n", with: " "))
            return allCases.first { $0.names.values.contains { MemoGuide.key($0) == said } }?.rawValue.lowercased() ?? said
        }

        /// A new planet already has the pot. The other two come with a Memo.
        var memo: String? {
            switch self {
            case .pot: nil
            case .blender: "More New Kitchen Appliances"
            case .oven: "Try Out New Kitchen Appliances"
            }
        }

        var names: [GameLanguage: String] {
            switch self {
            case .pot: [
            .eng: "Cooking Pot", .deu: "Kochtopf", .fra: "Casserole", .spa: "Olla",
            .por: "Panela", .ita: "Pentola", .rus: "Кастрюля", .tur: "Pişirme Tenceresi",
            .vie: "Nồi", .tha: "หม้อปรุงอาหาร", .jpn: "鍋", .kor: "냄비",
            .chs: "煮锅", .cht: "煮鍋"
            ]
            case .blender: [
            .eng: "Blender", .deu: "Entsafter", .fra: "Mixeur", .spa: "Licuadora",
            .por: "Liquidificador", .ita: "Frullatore", .rus: "Блендер", .tur: "Blender",
            .vie: "Máy Ép Trái Cây", .tha: "เครื่องคั้นน้ำผลไม้", .jpn: "ミキサー", .kor: "착즙기",
            .chs: "榨汁机", .cht: "榨汁機"
            ]
            case .oven: [
            .eng: "Oven", .deu: "Ofen", .fra: "Four", .spa: "Horno",
            .por: "Forno", .ita: "Forno", .rus: "Духовая печь", .tur: "Fırın",
            .vie: "Lò Nướng", .tha: "เตาอบ", .jpn: "オーブン", .kor: "오븐",
            .chs: "烤箱", .cht: "烤箱"
            ]
            }
        }

        public func name(in language: GameLanguage) -> String { names[language] ?? names[.eng]! }

        func matches(_ query: String, language: GameLanguage) -> Bool {
            let local = MemoGuide.key(name(in: language))
            if [.tha, .jpn, .kor, .chs, .cht].contains(language), query.contains(local) { return true }
            let aliases: [String] = switch self {
            case .pot: []
            case .blender: ["mixer", "juicer"]
            case .oven: ["backofen"]
            }
            let words = aliases + [local, MemoGuide.key(name(in: .eng))]
            return words.contains { word in
                let pattern = #"(?<!\w)"# + NSRegularExpression.escapedPattern(for: word) + #"s?(?!\w)"#
                return query.range(of: pattern, options: .regularExpression) != nil
            }
        }
    }

    static func applianceMemo(for station: String?, language: String = "eng") -> String? {
        guard let station else { return nil }
        let code = GameLanguage(rawValue: language) ?? .eng
        return Appliance.allCases.first { $0.memo != nil && $0.matches(key(station), language: code) }?.memo
    }

    private static func appliances(in query: String, language: GameLanguage) -> [(name: String, memo: String)] {
        let said = key(query)
        return Appliance.allCases.compactMap { appliance in
            guard let memo = appliance.memo, appliance.matches(said, language: language) else { return nil }
            return (appliance.name(in: language), memo)
        }
    }

    /// Keep a useful answer even when the public quest table is unavailable.
    public static func applianceClues(in query: String, language: GameLanguage = .eng, copy: AdviceLanguage = .tool) -> [String] {
        appliances(in: query, language: language).map {
            copy.core("%@ · Talk to Mobai. Check the Memo “%@” for your current stage.\nhttps://miracleparade.com/data/quests",
                      $0.name, $0.memo)
        }
    }

    public static func applianceClues(in query: String, language: GameLanguage, passage: PlayerPassage) -> [String] {
        appliances(in: query, language: language).map {
            passage.core("%@ · Talk to Mobai. Check the Memo “%@” for your current stage.\nhttps://miracleparade.com/data/quests",
                         $0.name, $0.memo)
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

    /// Join the appliance to its published Memo by the English title. Keep all coincident titles.
    public func applianceClues(in query: String) -> [String] {
        applianceMemos(in: query).map { name, title in
            "\(name) · Talk to Mobai. Check the Memo “\(title)” for your current stage.\nhttps://miracleparade.com/data/quests"
        }
    }

    public func applianceClues(in query: String, passage: PlayerPassage) -> [String] {
        applianceMemos(in: query).map { name, title in
            passage.core("%@ · Talk to Mobai. Check the Memo “%@” for your current stage.\nhttps://miracleparade.com/data/quests",
                         name, title)
        }
    }

    private func applianceMemos(in query: String) -> [(String, String)] {
        let code = GameLanguage(rawValue: language) ?? .eng
        let rows = sections.filter { $0.id == "planet-memos" }.flatMap(\.rows)
        return Self.appliances(in: query, language: code).map { appliance in
            let titles = rows.filter { Self.key($0.title) == Self.key(appliance.memo) }.map { $0.title(in: language) }
            let title = titles.isEmpty ? appliance.memo : titles.joined(separator: "” or “")
            return (appliance.name, title)
        }
    }

    /// Show features by default. Keep every possible Memo when titles coincide.
    public func search(_ query: String = "", neighbor: String = "", copy: AdviceLanguage = .tool) -> [Entry] {
        let key = Self.key(query)
        let appliances = Self.appliances(in: query, language: GameLanguage(rawValue: language) ?? .eng)
        let wanted = appliances.isEmpty ? [key] : appliances.map { Self.key($0.memo) }
        func matches(_ row: Row) -> Bool {
            wanted.contains {
                $0.isEmpty || GameNames.finds($0, in: [row.title(in: language)], aliases: [row.title])
            }
        }
        let person = Self.key(neighbor)
        let features = sections.filter { $0.id == "feature-unlocks" }.flatMap(\.rows)
        let memos = sections.filter { ["neighbor-memos", "planet-memos"].contains($0.id) }
        var exact: [Entry] = []
        var partial: [Entry] = []
        func append(_ row: Row, _ id: String, _ category: String, _ details: [String], recipeClues: [String]) {
            let names = (row.neighbor ?? []).compactMap { $0.name?.gameName(language) }
            let item = Entry(id: id, title: row.title(in: language), category: category, details: details.joined(separator: "\n"),
                             neighborNames: names, recipeClues: recipeClues)
            if wanted.contains(Self.key(row.title)) || wanted.contains(Self.key(item.title)) { exact.append(item) } else { partial.append(item) }
        }
        if person.isEmpty {
            for (index, row) in features.enumerated() where !row.title.isEmpty {
                guard matches(row) else { continue }
                var details = row.clues(in: language, copy: copy)
                var requiredMemos: [Row] = []
                if let required = row.requiredMemo {
                    requiredMemos = memos.flatMap(\.rows).filter { Self.key($0.title) == required }
                    if requiredMemos.count > 1 { details.append(copy.core("Several Memos share this title. Check which one is active.")) }
                    for candidate in requiredMemos { details += [candidate.title(in: language)] + candidate.clues(in: language, copy: copy) }
                }
                append(row, "feature-\(index)", "Feature", details, recipeClues: requiredMemos.flatMap(\.recipeClues))
            }
        }
        if !key.isEmpty || !person.isEmpty {
            for section in memos {
                for (index, row) in section.rows.enumerated() where !row.title.isEmpty {
                    let title = Self.key(row.title)
                    guard matches(row) else { continue }
                    let people = (row.neighbor ?? []).flatMap { [$0.ref, $0.name?["eng"], $0.name?[language]] }.compactMap { $0 }
                    guard person.isEmpty || people.contains(where: { Self.key($0) == person }) else { continue }
                    let unlocks = features.filter { $0.requiredMemo == title }.map { $0.title(in: language) }
                    var details = row.clues(in: language, copy: copy)
                    if !unlocks.isEmpty { details.append(copy.core("Unlocks: %@", unlocks.joined(separator: ", "))) }
                    append(row, "\(section.id)-\(index)", section.id == "planet-memos" ? "Planet Memo" : "Neighbor Memo",
                           details, recipeClues: row.recipeClues)
                }
            }
        }
        return exact + partial
    }
}
