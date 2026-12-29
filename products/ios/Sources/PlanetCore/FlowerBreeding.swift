import Foundation

/// A flower is identified by its catalogue ID. Seed listings have names but no flower IDs.
private struct FlowerGuide {
    struct Flower {
        let id, name, english: String
        let seed, englishSeed: String?
    }

    struct Pair: Equatable {
        let a, b: String
        var needs: [String: Int] { a == b ? [a: 2] : [a: 1, b: 1] }
    }

    let flowers: [Flower]
    let byID: [String: Flower]
    let pairs: [String: [Pair]]

    init(_ table: CatalogueValue, language: String) throws {
        let sections = table["sections"]?.array ?? []
        func rows(_ id: String) -> [CatalogueValue] {
            sections.first { $0["id"]?.string == id }?["rows"]?.array ?? []
        }
        func item(_ row: CatalogueValue, _ key: String) throws -> CatalogueValue {
            guard let items = row[key]?.array, items.count == 1, let item = items.first else {
                throw CatalogueReader.Failure.unavailable
            }
            return item
        }
        var flowers: [Flower] = []
        var index: [String: Flower] = [:]
        for row in rows("colours") {
            let colour = try item(row, "colour")
            guard let id = colour["ref"]?.string, !id.isEmpty, index[id] == nil,
                  let english = colour["name"]?.english, !english.isEmpty else { throw CatalogueReader.Failure.unavailable }
            let name = colour["name"]?.localized(language) ?? english
            let seed = row["seed"]?.array?.first?["name"]
            let sold = row["obtained"]?.english == "Seeds" || seed != nil
            let flower = Flower(id: id, name: name, english: english,
                                seed: sold ? (seed?.localized(language) ?? name) : nil, englishSeed: seed?.english)
            index[id] = flower
            flowers.append(flower)
        }
        var pairs: [String: [Pair]] = [:]
        for row in rows("pairs") {
            guard let result = try item(row, "result")["ref"]?.string, let flower = index[result],
                  let a = try item(row, "parentA")["ref"]?.string, index[a] != nil,
                  let b = try item(row, "parentB")["ref"]?.string, index[b] != nil else {
                throw CatalogueReader.Failure.unavailable
            }
            if flower.seed == nil { pairs[result, default: []].append(Pair(a: a, b: b)) }
        }
        guard !pairs.isEmpty else { throw CatalogueReader.Failure.unavailable }
        self.flowers = flowers
        self.byID = index
        self.pairs = pairs
    }

    func matches(_ target: String) -> [Flower] {
        let query = RecipeGuide.catalogueNameKey(target)
        let words = target.split(whereSeparator: \.isWhitespace).map { RecipeGuide.catalogueNameKey(String($0)) }
        var exact: [Flower] = [], partial: [Flower] = [], loose: [Flower] = []
        for flower in flowers {
            let names = [flower.name, flower.english].map(RecipeGuide.catalogueNameKey)
            if flower.id == query || names.contains(query) { exact.append(flower) }
            else if names.contains(where: { $0.contains(query) }) { partial.append(flower) }
            else if !words.isEmpty, names.contains(where: { name in words.allSatisfy { name.contains($0) } }) { loose.append(flower) }
        }
        return [exact, partial].first { !$0.isEmpty } ?? loose
    }

    func describe(_ pair: Pair) -> String {
        let a = byID[pair.a]?.name ?? pair.a
        let b = byID[pair.b]?.name ?? pair.b
        return pair.a == pair.b ? "2 × \(a)" : "\(a) + \(b)"
    }

    /// Reuse a parent across different pairs. Only a cross with itself requires two at once.
    func path(to target: Flower, counts: [String: Int]) throws -> [(flower: Flower, needed: Int, pair: Pair?)] {
        var order: [String] = [], chosen: [String: Pair] = [:], visiting = Set<String>()
        func shortage(_ pair: Pair) -> Int {
            pair.needs.reduce(0) { $0 + max(0, $1.value - counts[$1.key, default: 0]) }
        }
        func visit(_ id: String) throws {
            if order.contains(id) { return }
            guard visiting.insert(id).inserted else { throw CatalogueReader.Failure.unavailable }
            if let pair = pairs[id]?.min(by: { shortage($0) < shortage($1) }) {
                chosen[id] = pair
                try visit(pair.a)
                try visit(pair.b)
            }
            visiting.remove(id)
            order.append(id)
        }
        try visit(target.id)
        var needed = [target.id: 1]
        for id in order.reversed() {
            guard let amount = needed[id], counts[id, default: 0] < amount, let pair = chosen[id] else { continue }
            for (parent, quantity) in pair.needs {
                needed[parent] = max(needed[parent, default: 0], quantity)
            }
        }
        return order.compactMap { id in
            guard let flower = byID[id], let quantity = needed[id] else { return nil }
            return (flower, quantity, chosen[id])
        }
    }
}

struct FlowerBag {
    var counts: [String: Int] = [:]
    var evidence: [String: String] = [:]
    var owned = Set<String>()

    init(_ plan: PlayGoals, names: [(id: String, name: String)], copy: AdviceLanguage = .tool) {
        var holds: [String: Int] = [:]
        for goal in plan.goals where goal.isOpen {
            for item in goal.setup?.items ?? [] {
                if let id = item.selectedID { holds[id, default: 0] += item.quantity }
            }
        }
        let gifts = plan.openPackingGoals.compactMap(\.giftVisit)
        let reserved = plan.giftReserves(keeping: holds, otherGifts: gifts).reserves
        let unclear = plan.openPackingGoals.contains { goal in
            guard let recipe = goal.recipe else { return false }
            return recipe.requirements?.isEmpty != false
        }
        let stacks = plan.latestCatalogueStacks
        for flower in names {
            let id = flower.id
            guard let stack = stacks[id] else { continue }
            if stack.quantity > 0 { owned.insert(id) }
            let dated = copy.core("%@ counted · %@", copy.number(stack.quantity), copy.stamp(stack.observedAt))
            if let warning = plan.countWarning(stack, ingredientID: id, ingredientName: flower.name, copy: copy) {
                evidence[id] = dated + " · " + warning
                continue
            }
            if unclear {
                evidence[id] = dated + copy.core(" · check open recipe requirements before using this stack")
                continue
            }
            let held = reserved[id, default: 0]
            counts[id] = max(0, stack.quantity - held)
            evidence[id] = dated + (held > 0 ? copy.core(" · %@ reserved for goals · %@ free", held, counts[id] ?? 0) : "")
        }
    }

    fileprivate func describe(_ flower: FlowerGuide.Flower) -> String {
        "\(flower.name) [\(flower.id)] · " + (evidence[flower.id] ?? "Uncounted · check your bag")
    }

    fileprivate func possible(_ guide: FlowerGuide) -> [String] {
        var parents = Set<String>(), lines: [String] = []
        for flower in guide.flowers where !owned.contains(flower.id) {
            for pair in guide.pairs[flower.id] ?? [] where pair.needs.allSatisfy({ counts[$0.key, default: 0] >= $0.value }) {
                parents.formUnion([pair.a, pair.b])
                lines.append(guide.describe(pair) + " → " + describe(flower))
            }
        }
        if lines.isEmpty { return ["No confirmed pairs for a new color. Check uncounted flowers in your bag."] }
        return ["Pairs from your counted flowers · check whether you already have uncounted colors."] +
            lines + guide.flowers.filter { parents.contains($0.id) }.map(describe)
    }
}

extension CatalogueReader {
    /// Only fixed public table paths and the game language leave the phone.
    public func flowerPlan(target: String?, language: String, plan: PlayGoals?) async throws -> String {
        let table = try await read(CatalogueValue.self, path: "datasets/flower-breeding", route: "datasets",
                                   params: [], language: language, publicGuide: true)
        let guide = try FlowerGuide(table, language: language)
        let bag = FlowerBag(plan ?? PlayGoals(), names: guide.flowers.map { ($0.id, $0.name) })
        var lines = ["Miracle Parade community guide · https://miracleparade.com/data/flower-breeding",
                     "Breeding can take several tries. Check seed stock and unlocks in game."]
        guard let target else { return (lines + bag.possible(guide)).joined(separator: "\n") }
        let matches = guide.matches(target)
        guard !matches.isEmpty else { return "No matching flower in Miracle Parade. Try the in-game name or a color." }
        if matches.count > 1 { lines.append("Which flower do you want? These are separate choices.") }
        let paths = try matches.map { try guide.path(to: $0, counts: bag.counts) }
        var shops: [ShopListing] = []
        if paths.joined().contains(where: { $0.flower.seed != nil && bag.counts[$0.flower.id, default: 0] < $0.needed }) {
            do {
                let table = try await read(CatalogueValue.self, path: "datasets/shops", route: "datasets",
                                           params: [], language: language, publicGuide: true)
                shops = ShopListing.read(table, language: language)
            } catch {
                try Task.checkCancellation()
                lines.append("Shop prices unavailable.")
            }
        }
        for (flower, path) in zip(matches, paths) {
            lines.append("\n\(flower.name)")
            for step in path {
                let item = step.flower
                let available = bag.counts[item.id]
                var line = bag.describe(item) + " · need \(step.needed)"
                if let available, available >= step.needed {
                    if let seed = item.seed { line += " · sold as \(seed)" }
                    lines.append(line + " · use counted flowers")
                    continue
                }
                if let available { line += " · short by \(step.needed - available)" }
                let check = available == nil ? "If needed, " : ""
                if let seed = item.seed {
                    line += " · \(check)buy \(seed) · grows only from seeds, no listed pair makes it"
                    let offers = shops.filter {
                        !$0.price.temporary && RecipeGuide.catalogueNameKey($0.english) == RecipeGuide.catalogueNameKey(item.englishSeed ?? "")
                    }
                    for listing in offers { line += " · " + listing.price.line(displayCurrency: listing.displayCurrency) }
                    if offers.isEmpty, !shops.isEmpty { line += " · no published shop sells these seeds, so their source is unknown" }
                } else if let pair = step.pair {
                    line += " · \(check)breed " + guide.describe(pair)
                    for other in guide.pairs[item.id] ?? [] where other != pair {
                        line += " · alternative: " + guide.describe(other)
                    }
                } else {
                    line += " · no pair listed"
                }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}
