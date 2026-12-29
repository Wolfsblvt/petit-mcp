import Foundation

/// Name something the player found from how it looks, using the public descriptions.
///
/// This mirrors `identify_what_i_found` on the servers. Only whole public tables are requested. The player's words
/// and marks are compared on this device.
public enum FoundThing {
    public enum Kind: String, CaseIterable, Sendable { case fish, bug, shore, plant }

    static let listed = 6
    private static let plantWords: Set<String> = [
        "plant", "plants", "flower", "flowers", "crop", "crops", "mushroom", "mushrooms", "fruit", "fruits",
        "shell", "shells", "forage", "tree", "trees"
    ]
    private static let filler: Set<String> = [
        "the", "and", "with", "like", "looks", "looking", "very", "that", "this", "thing", "something", "kind", "has",
        "its", "for", "from", "are", "was", "not", "but", "some", "maybe"
    ]

    public static func kind(_ word: String) -> Kind? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return plantWords.contains(word) ? .plant : CatchGuide.kindWords[word].flatMap { Kind(rawValue: $0.rawValue) }
    }

    /// Fold simple English endings, so striped, stripes and stripe agree.
    static func stem(_ word: String) -> String {
        var word = word
        for ending in ["ing", "ed", "es", "s", "y", "e"] where word.hasSuffix(ending) && word.count - ending.count >= 3 {
            word.removeLast(ending.count)
            break
        }
        if word.count > 3, let last = word.last, word.dropLast().last == last { word.removeLast() }
        return word
    }

    private static func spoken(_ text: String) -> [String] {
        text.lowercased().split { !($0.isASCII && $0.isLetter) }.map(String.init).filter { $0.count >= 3 && !filler.contains($0) }
    }

    private static func words(_ text: String) -> Set<String> { Set(spoken(text).map(stem)) }

    private static func fact(_ row: CatalogueValue, _ label: String) -> String? {
        row["extra"]?.array?.first { $0["label"]?.english == label }?["value"]?.english
    }

    private static func isCreature(_ row: CatalogueValue) -> Bool { row["id"]?.string?.hasPrefix("critter.") == true }

    private static func kind(of row: CatalogueValue) -> Kind? {
        guard isCreature(row) else { return .plant }
        return row["category"]?.string.flatMap { CatchGuide.categoryKind[$0] }.flatMap { Kind(rawValue: $0.rawValue) }
    }

    /// One crop has up to four grades with near-identical looks. Only its ordinary grade is compared.
    private static func isExtraGrade(_ row: CatalogueValue) -> Bool {
        fact(row, "Crop") != nil && fact(row, "Rank") != "Normal"
    }

    struct Match {
        let row: CatalogueValue
        let words: [String]
    }

    /// Rare words count more, and a word in the name counts double.
    static func rank(_ rows: [CatalogueValue], looks: [String]) -> [Match] {
        var asked: [(stem: String, word: String)] = []
        for word in looks.flatMap(spoken) where !asked.contains(where: { $0.stem == stem(word) }) {
            asked.append((stem(word), word))
        }
        let described = rows.map { row in
            var text = (row["countsAs"]?.array ?? []).compactMap { $0["name"]?.english }
            text += [row["description"]?.english, row["creatureClass"]?.english, fact(row, "Type")].compactMap { $0 }
            return (row: row, name: words(row["name"]?.english ?? ""), text: words(text.joined(separator: " ")))
        }
        var seen: [String: Int] = [:]
        for entry in described { for word in entry.name.union(entry.text) { seen[word, default: 0] += 1 } }
        let scored = described.compactMap { entry -> (score: Double, id: String, match: Match)? in
            let matched = asked.filter { entry.name.contains($0.stem) || entry.text.contains($0.stem) }
            guard !matched.isEmpty else { return nil }
            let score = matched.reduce(0.0) { total, word in
                total + log(1 + Double(rows.count) / Double(seen[word.stem] ?? 1)) * (entry.name.contains(word.stem) ? 2 : 1)
            }
            return (score, entry.row["id"]?.string ?? "", Match(row: entry.row, words: matched.map(\.word)))
        }
        return scored.sorted { left, right in
            if left.score != right.score { return left.score > right.score }
            if left.match.words.count != right.match.words.count { return left.match.words.count > right.match.words.count }
            return left.id < right.id
        }.map(\.match)
    }

    public static func answer(looks: [String], kind asked: Kind?, habitat: String?, language: String, plan: PlayGoals?,
                              using reader: CatalogueReader, sample: Bool = false) async throws -> String {
        try await report(looks: looks, kind: asked, habitat: habitat, language: language, plan: plan,
                         using: reader, sample: sample, showPlayer: false).text
    }

    /// Word both replies from one ranking and one set of public tables.
    public static func report(looks: [String], kind asked: Kind?, habitat: String?, language: String, plan: PlayGoals?,
                              using reader: CatalogueReader, sample: Bool, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        var rows: [CatalogueValue] = []
        var missing: [String] = []
        if sample {
            rows = try CatchGuide.sampleTable()
        } else {
            for table in ["critter", "forage", "crop"] {
                do {
                    if table == "critter" {
                        rows += try await CatchGuide.loadTable(using: reader, language: language).rows
                    } else {
                        rows += try await reader.read([CatalogueValue].self, path: table, route: table + "-list", params: [],
                                                      language: language, publicGuide: true)
                    }
                } catch {
                    try Task.checkCancellation()
                    missing.append(table)
                }
            }
            guard !rows.isEmpty else { throw CatalogueReader.Failure.unavailable }
        }
        rows = rows.filter { $0["id"]?.string != nil && $0["name"] != nil }
        let pool = rows.filter { row in
            !isExtraGrade(row) && (asked == nil || kind(of: row) == asked)
                && (habitat == nil || !isCreature(row) || row["habitat"]?.string == habitat)
        }
        let matches = rank(pool, looks: looks)
        let marks = plan.map { CatchGuide.marks(for: rows.filter(isCreature), plan: $0, language: language).evidence }
        let currency = GameMoney.name("Dough", language: language)
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            let place = habitat.map { CreatureGuide.habitatTitle($0, copy: copy) }
            let title: [String?] = [copy.core("What did I find"), copy.names(looks), asked.map { copy.core($0.rawValue) }, place]
            var lines = [title.compactMap { $0 }.joined(separator: " · ")]
            if sample { lines.append(copy.core("Sample creatures")) }
            if matches.isEmpty {
                lines.append(copy.core("Nothing matches these words. Try other words for the same look, or leave out the kind and place."))
            }
            for (index, match) in matches.prefix(listed).enumerated() {
                lines.append("\(index + 1) · " + line(match, language: language, currency: currency, marks: marks, copy: copy))
                if let looks = match.row["description"]?.english { lines.append(looks) }
            }
            if matches.count > listed {
                lines.append(copy.core("%@ more share a word. One more detail narrows it down.", matches.count - listed))
            }
            if !missing.isEmpty { lines.append(copy.core("These public tables did not load · %@", missing.joined(separator: ", "))) }
            lines.append(copy.core("A match is a possibility, not proof. Descriptions are English, and some never mention a color. A creature without a saved mark is unknown. Everyday creatures have no listed rarity."))
            lines.append("Miracle Parade · https://miracleparade.com")
            return lines.joined(separator: "\n")
        }
    }

    private static func line(_ match: Match, language: String, currency: String, marks: [String: [CatchGuide.Mark]]?,
                             copy: AdviceLanguage) -> String {
        let row = match.row
        let id = row["id"]?.string ?? ""
        var parts = [row["name"]?.localized(language) ?? id, copy.core("matches %@", copy.names(match.words))]
        if let kind = kind(of: row) { parts.append(copy.core(kind == .shore ? "shore creature" : kind.rawValue)) }
        if isCreature(row) {
            if let place = CreatureGuide.habitatTitle(of: row, language: language) { parts.append(place) }
            if let rarity = CatchGuide.rarity(of: row) { parts.append(rarity) }
            parts += CatchGuide.listedWindows(row["spawn"]?.array ?? [], localized: copy.usesLocalizedProse).prefix(2)
            if let exhibit = fact(row, "Exhibit") { parts.append(copy.core("exhibit %@", exhibit)) }
            if let marks {
                let status = CatchGuide.status(marks[id] ?? [])
                parts.append(copy.isTool ? "you: " + status.rawValue : copy.core("In your journal: %@", status.label(copy: copy)))
            }
        } else if let place = fact(row, "Obtained from") {
            parts.append(copy.core("from %@", place))
        }
        if let price = row["sellPrice"]?.listedPrice { parts.append(copy.core("sells for %@ %@", price.formatted(), currency)) }
        if let dishes = row["cooksInto"]?.array?.count, dishes > 0 { parts.append(copy.coreCount("used in %1$lld dishes", dishes)) }
        return parts.joined(separator: " · ")
    }
}
