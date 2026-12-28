import Foundation

private struct Salon {
    struct Flower {
        let id, name, english, tier: String
        let colors: [String]
        let need: Int
    }

    struct Pair {
        let a, b, family: String
    }

    static let cost = ["Common": 30, "Uncommon": 3, "Rare": 2, "Stellar": 1]
    static let purpleShades = ["lavender", "lilac", "violet", "mauve", "lavendel", "lavande", "lavanda",
                               "ラベンダー", "라벤더", "薰衣草", "薰衣草色", "lavender hair"]
    let costRule: String
    let colors, families: [String: String]
    let pairs: [Pair]
    let flowers: [Flower]

    init(_ table: CatalogueValue, language: String) throws {
        let sections = table["sections"]?.array ?? []
        func rows(_ id: String) -> [CatalogueValue] {
            sections.first { $0["id"]?.string == id }?["rows"]?.array ?? []
        }
        // The source gives the costs in prose. Check the published quantities before comparing stacks.
        guard let rule = rows("rules").first(where: { $0["fact"]?.english == "Flowers per dye" })?["value"],
              let english = rule.english, let costRule = rule.localized(language),
              Self.cost.allSatisfy({ english.contains("\($0.value) \($0.key)") }) else {
            throw CatalogueReader.Failure.unavailable
        }
        self.costRule = costRule
        var colors: [String: String] = [:], families: [String: String] = [:]
        var pairs: [Pair] = [], flowers: [Flower] = []
        for row in rows("combinations") {
            guard let a = row["flowerA"]?.english, let b = row["flowerB"]?.english, a != b,
                  let family = row["dye"]?.english, !family.isEmpty,
                  let first = row["flowerA"]?.localized(language), let second = row["flowerB"]?.localized(language),
                  let label = row["dye"]?.localized(language),
                  !pairs.contains(where: { Set([$0.a, $0.b]) == Set([a, b]) }) else {
                throw CatalogueReader.Failure.unavailable
            }
            colors[a] = first
            colors[b] = second
            families[family] = label
            pairs.append(Pair(a: a, b: b, family: family))
        }
        for row in rows("flowers") {
            guard let items = row["colour"]?.array, items.count == 1, let item = items.first,
                  let id = item["ref"]?.string, !id.isEmpty, !flowers.contains(where: { $0.id == id }),
                  let english = item["name"]?.english, !english.isEmpty,
                  let name = item["name"]?.localized(language), let tier = row["tier"]?.english,
                  let need = Self.cost[tier], let group = row["countsAs"]?.english else {
                throw CatalogueReader.Failure.unavailable
            }
            let groups = group.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard groups.allSatisfy({ colors[$0] != nil }) else { throw CatalogueReader.Failure.unavailable }
            flowers.append(Flower(id: id, name: name, english: english, tier: tier, colors: groups, need: need))
        }
        guard !pairs.isEmpty, !flowers.isEmpty, families.keys.allSatisfy({ colors[$0] != nil }) else { throw CatalogueReader.Failure.unavailable }
        self.colors = colors
        self.families = families
        self.pairs = pairs
        self.flowers = flowers
    }

    func family(for target: String) -> String? {
        let query = RecipeGuide.catalogueNameKey(target)
        for (key, name) in families {
            if [key, name, colors[key] ?? key].map(RecipeGuide.catalogueNameKey).contains(query) { return key }
        }
        return Self.purpleShades.contains(query) ? "Purple" : nil
    }

    func matches(_ text: String) -> [Flower] {
        let query = RecipeGuide.catalogueNameKey(text)
        var forms = [query]
        if query.hasSuffix("ies") { forms.append(String(query.dropLast(3)) + "y") }
        if query.hasSuffix("es") { forms.append(String(query.dropLast(2))) }
        if query.hasSuffix("s") { forms.append(String(query.dropLast())) }
        return flowers.filter { flower in
            [flower.id, flower.name, flower.english].map(RecipeGuide.catalogueNameKey).contains { forms.contains($0) }
        }
    }

    func report(target: String?, said: [(name: String, quantity: Int)], plan: PlayGoals?) -> String {
        var lines = ["Miracle Parade · https://miracleparade.com/data/hair-dye",
                     "Nimue’s Spellbound Salon · Flowers dye the base color. Spellbubbles dye highlights.",
                     "The shade is random, equally likely within the family. Each pair is a separate try.",
                     costRule, "Check the amount for each matching color.",
                     "The guide leaves mixing rarities unclear. Uncounted flowers are unknown.",
                     "For a flower you need, try plan_flower_breeding with its name or color."]
        var family: String?
        if let target {
            guard let key = self.family(for: target), let name = families[key] else {
                return (lines + ["Which family do you mean? " + families.values.sorted().joined(separator: ", ")])
                    .joined(separator: "\n")
            }
            family = key
            lines.append("Taking \(target) as the \(name) family. The exact shade is uncertain.")
        }

        var counts: [String: Int] = [:], evidence: [String: String] = [:], clues = Set<String>()
        if said.isEmpty {
            let bag = FlowerBag(plan ?? PlayGoals(), names: flowers.map { ($0.id, $0.name) })
            counts = bag.counts
            evidence = bag.evidence
        } else {
            lines.append("Using only the counts you gave now. Nothing was saved.")
            var quantities: [String: Set<Int>] = [:]
            for row in said {
                let found = matches(row.name)
                if found.count == 1, let flower = found.first {
                    quantities[flower.id, default: []].insert(row.quantity)
                    continue
                }
                let query = RecipeGuide.catalogueNameKey(row.name)
                if found.isEmpty, let color = colors.keys.sorted().first(where: { key in
                    [key, colors[key] ?? key].contains { query.hasPrefix(RecipeGuide.catalogueNameKey($0) + " ") }
                }) {
                    clues.insert(color)
                    let examples = flowers.filter { $0.colors.contains(color) }.prefix(3).map(\.name)
                    lines.append("\(row.name) · if it counts as \(colors[color] ?? color), check the exact flower and tier. " +
                                 "Examples: " + examples.joined(separator: ", "))
                } else {
                    let choices = found.map(\.name).joined(separator: ", ")
                    lines.append("\(row.name) · give the exact flower name or catalogue ID. \(choices)")
                }
            }
            for flower in flowers {
                guard let values = quantities[flower.id] else { continue }
                if values.count == 1, let count = values.first {
                    counts[flower.id] = count
                    evidence[flower.id] = "\(count) given now"
                } else {
                    lines.append("\(flower.name) · conflicting quantities. Check this stack.")
                }
            }
        }

        let known = Set(flowers.filter { evidence[$0.id] != nil }.flatMap(\.colors)).union(clues)
        if family == nil && known.isEmpty {
            return (lines + ["Give flower names and counts or ask for a hair color."]).joined(separator: "\n")
        }
        var selected = pairs.filter { $0.family == family || (family == nil && known.contains($0.a) && known.contains($0.b)) }
        if selected.isEmpty && family == nil {
            selected = pairs.filter { known.contains($0.a) || known.contains($0.b) }
        }

        func available(_ color: String) -> [Flower] {
            flowers.filter { $0.colors.contains(color) && (counts[$0.id] ?? 0) >= $0.need }
        }
        var ready: [String] = [], checks: [String] = []
        for pair in selected {
            let first = available(pair.a), second = available(pair.b)
            let label = "\(colors[pair.a] ?? pair.a) + \(colors[pair.b] ?? pair.b) → \(families[pair.family] ?? pair.family)"
            let choices = first.flatMap { a in second.filter { a.id != $0.id }.map { (a, $0) } }
            if let (a, b) = choices.first(where: { $0.0.tier == $0.1.tier }) {
                ready.append("\(label) · ready with \(a.need) × \(a.name) + \(b.need) × \(b.name)")
            } else if !choices.isEmpty {
                checks.append("\(label) · check mixed rarities in game")
            } else if !first.isEmpty && !second.isEmpty {
                checks.append("\(label) · check a second flower type")
            } else if (!first.isEmpty || clues.contains(pair.a)) && (!second.isEmpty || clues.contains(pair.b)) {
                checks.append("\(label) · if confirmed, check the exact flowers and tiers")
            } else {
                checks.append("\(label) · check bag")
            }
        }
        lines += ready + checks
        let needed = Set(selected.flatMap { [$0.a, $0.b] })
        for color in needed.sorted() where !flowers.contains(where: { $0.colors.contains(color) && evidence[$0.id] != nil }) {
            let examples = flowers.filter { $0.colors.contains(color) }.prefix(3).map { "\($0.need) × \($0.name)" }
            if !examples.isEmpty {
                lines.append("\(colors[color] ?? color) · uncounted examples: " + examples.joined(separator: " or "))
            }
        }
        for flower in flowers where !needed.isDisjoint(with: flower.colors) {
            guard let reading = evidence[flower.id] else { continue }
            let groups = flower.colors.map { colors[$0] ?? $0 }.joined(separator: " or ")
            var line = "\(flower.name) · \(groups) · \(flower.tier) · need \(flower.need) · \(reading)"
            if let count = counts[flower.id], count < flower.need { line += " · short by \(flower.need - count)" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

extension CatalogueReader {
    /// Match the player's words and counted stacks after reading the whole public salon table.
    public func hairDye(target: String?, language: String, saidCounts: [(name: String, quantity: Int)],
                        plan: PlayGoals?) async throws -> String {
        let table = try await read(CatalogueValue.self, path: "datasets/hair-dye", route: "datasets",
                                   params: [], language: language, publicGuide: true)
        return try Salon(table, language: language).report(target: target, said: saidCounts, plan: plan)
    }
}
