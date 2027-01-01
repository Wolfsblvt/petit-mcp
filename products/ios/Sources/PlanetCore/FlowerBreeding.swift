import Foundation

private let hexiaSeedPages = [
    "forage.52061": "https://starnook.ccslemon.com/items/yellow-bellflower-seeds?lang=en",
    "forage.50217": "https://starnook.ccslemon.com/items/teal-bellflower-seeds?lang=en"
]

private func standingSeedListings(_ table: CatalogueValue, language: String) -> [ShopListing] {
    ShopListing.read(table, language: language).filter { !$0.price.temporary && $0.matchesKind("seeds") }
}

/// A typed view of the public flower table, shared by the player guide and the MCP answer.
public struct FlowerBreedingGuide: Sendable {
    /// Protect the first rare bloom before harvesting it for other uses.
    public static func pickingAdvice(copy: AdviceLanguage) -> String {
        copy.core("Grow a spare before picking a rare color for gifts or dye. The plant can still breed after picking, but its color may revert.")
    }

    public struct Flower: Identifiable, Equatable {
        public let id: String
        public let name: String
        public let seed: String?
        fileprivate let englishSeed: String?

        public var hexiaSeedSource: URL? { hexiaSeedPages[id].flatMap { URL(string: $0) } }
        public func hasShopOffer(in seedNames: Set<String>) -> Bool {
            englishSeed.map { seedNames.contains(RecipeGuide.catalogueNameKey($0)) } ?? false
        }
    }

    public struct Step: Equatable {
        public let flower: Flower
        public let needed: Int
        /// Picked flowers reported in the bag. This cannot satisfy a planting step.
        public let counted: Int?
        /// Whole plants the player explicitly reports in the garden.
        public let plantsInBed: Int?
        public let evidence: String
        public let parents: [Flower]?

        /// Seed quantity suggested by the flowers still needed for this step.
        public var seedSuggestion: SeedSuggestion? {
            let quantity = needed - (plantsInBed ?? 0)
            guard quantity > 0, let name = flower.seed, let englishName = flower.englishSeed,
                  !englishName.isEmpty else { return nil }
            return SeedSuggestion(englishName: englishName, name: name, quantity: quantity)
        }
    }

    public struct Cross: Identifiable, Equatable {
        public var id: String { "\(result.id):\(first.id):\(second.id)" }
        public let first: Flower
        public let second: Flower
        public let result: Flower
    }

    public struct SeedSuggestion: Equatable {
        public let englishName: String
        public let name: String
        public let quantity: Int
    }

    private let guide: FlowerGuide

    fileprivate init(_ table: CatalogueValue, language: String) throws {
        guide = try FlowerGuide(table, language: language)
    }

    public var flowers: [Flower] { guide.flowers.map(Self.publicFlower) }

    /// Returns every distinct catalogue match so a color never silently chooses one flower.
    public func matches(_ query: String) -> [Flower] {
        guide.matches(query).map(Self.publicFlower)
    }

    /// Builds a planting path. Only explicit whole-plant counts can satisfy its steps.
    public func path(to flowerID: String, plan: PlayGoals, plantsInBed: [String: Int] = [:]) throws -> [Step] {
        guard let target = guide.byID[flowerID] else { return [] }
        let bag = FlowerBag(plan, names: guide.flowers.map { ($0.id, $0.name) }, copy: .player)
        return try guide.path(to: target, counts: plantsInBed).map { entry in
            let flower = entry.flower
            let pair = entry.pair.map { pair in
                [guide.byID[pair.a], guide.byID[pair.b]].compactMap { $0 }.map(Self.publicFlower)
            }
            return Step(flower: Self.publicFlower(flower), needed: entry.needed,
                        counted: bag.counts[flower.id], plantsInBed: plantsInBed[flower.id],
                        evidence: bag.evidence[flower.id] ?? AdviceLanguage.player.core("Uncounted · check your bag"),
                        parents: pair)
        }
    }

    /// Finds listed crosses supported by explicitly reported whole plants in the garden.
    public func possibleCrosses(plantsInBed: [String: Int] = [:]) -> [Cross] {
        var result: [Cross] = []
        for flower in guide.flowers where plantsInBed[flower.id, default: 0] == 0 {
            for pair in guide.pairs[flower.id] ?? [] where pair.needs.allSatisfy({ plantsInBed[$0.key, default: 0] >= $0.value }) {
                guard let first = guide.byID[pair.a], let second = guide.byID[pair.b] else { continue }
                result.append(Cross(first: Self.publicFlower(first), second: Self.publicFlower(second),
                                    result: Self.publicFlower(flower)))
            }
        }
        return result
    }

    private static func publicFlower(_ flower: FlowerGuide.Flower) -> Flower {
        Flower(id: flower.id, name: flower.name, seed: flower.seed, englishSeed: flower.englishSeed)
    }
}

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
    private static let genericFlowerWords: Set<String> = ["flower", "flowers", "blume", "blumen"]
    private static let germanBlueForms: Set<String> = ["blaue", "blauer", "blaues", "blauen", "blauem"]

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
        let original = RecipeGuide.catalogueNameKey(target)
        let words = ItemKind.words(original)
        let specificWords = words.filter { !Self.genericFlowerWords.contains($0) }.map {
            Self.germanBlueForms.contains($0) ? "blau" : $0
        }
        let query = specificWords.isEmpty || specificWords == words
            ? original : specificWords.joined(separator: " ")
        let terms = ItemKind.words(query)
        var exact: [Flower] = [], partial: [Flower] = [], loose: [Flower] = []
        for flower in flowers {
            let names = [flower.name, flower.english].map(RecipeGuide.catalogueNameKey)
            if flower.id == original || names.contains(original) { exact.append(flower) }
            else if GameNames.finds(query, in: [flower.name], aliases: [flower.english]) { partial.append(flower) }
            else if !terms.isEmpty, names.contains(where: { name in terms.allSatisfy { name.contains($0) } }) { loose.append(flower) }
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

    fileprivate func describe(_ flower: FlowerGuide.Flower, copy: AdviceLanguage) -> String {
        let name = copy.isTool ? "\(flower.name) [\(flower.id)]" : flower.name
        return name + " · " + (evidence[flower.id] ?? copy.core("Uncounted · check your bag"))
    }

}

extension CatalogueReader {
    public struct InvalidFlowerPlantIDs: Error {}

    private func flowerShopListings(language: String) async throws -> CatalogueValue {
        try await read(CatalogueValue.self, path: "datasets/shops", route: "datasets",
                       params: [], language: language, publicGuide: true)
    }

    /// Names of seeds with published standing offers, for the direct flower guide.
    public func flowerSeedShopNames(language: String) async throws -> Set<String> {
        let table = try await flowerShopListings(language: language)
        return Set(standingSeedListings(table, language: language)
            .map { RecipeGuide.catalogueNameKey($0.english) })
    }

    /// Reads the public reference table for the native flower guide.
    public func flowerBreedingGuide(language: String) async throws -> FlowerBreedingGuide {
        let table = try await read(CatalogueValue.self, path: "datasets/flower-breeding", route: "datasets",
                                   params: [], language: language, publicGuide: true)
        return try FlowerBreedingGuide(table, language: language)
    }

    /// Only fixed public table paths and the game language leave the phone.
    public func flowerPlan(target: String?, language: String, plan: PlayGoals?) async throws -> String {
        try await flowerPlanAnswer(target: target, language: language, plan: plan, showPlayer: false).text
    }

    public func flowerPlanAnswer(target: String?, language: String, plan: PlayGoals?, showPlayer: Bool,
                                 plantsInBed: [String: Int] = [:])
        async throws -> (text: String, display: String?) {
        let displayLanguage = showPlayer && language == "eng" ? GameLanguage.selected.rawValue : language
        let table = try await read(CatalogueValue.self, path: "datasets/flower-breeding", route: "datasets",
                                   params: [], language: displayLanguage, publicGuide: true)
        let guide = try FlowerGuide(table, language: language)
        guard plantsInBed.keys.allSatisfy({ guide.byID[$0] != nil }) else { throw InvalidFlowerPlantIDs() }
        let displayGuide = displayLanguage == language ? guide : try FlowerGuide(table, language: displayLanguage)
        let plan = plan ?? PlayGoals()
        let names = guide.flowers.map { ($0.id, $0.name) }
        let bag = FlowerBag(plan, names: names)
        let matches = target.map { name -> [FlowerGuide.Flower] in
            let original = guide.matches(name)
            return original.isEmpty ? displayGuide.matches(name) : original
        } ?? []
        let paths = try matches.map { try guide.path(to: $0, counts: plantsInBed) }
        var shopTable: CatalogueValue?
        var shopUnavailable = false
        if paths.joined().contains(where: { $0.flower.seed != nil && plantsInBed[$0.flower.id, default: 0] < $0.needed }) {
            do {
                shopTable = try await flowerShopListings(language: displayLanguage)
            } catch {
                try Task.checkCancellation()
                shopUnavailable = true
            }
        }
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            let shownGuide = copy.isTool ? guide : displayGuide
            let shownBag = copy.isTool ? bag : FlowerBag(plan, names: names, copy: copy)
            let shopLanguage = copy.isTool ? language : displayLanguage
            let shops = shopTable.map { standingSeedListings($0, language: shopLanguage) } ?? []
            var lines = [copy.core("Miracle Parade community guide · https://miracleparade.com/data/flower-breeding"),
                         copy.core("Breeding can take several tries. Check seed stock and unlocks in game."),
                         copy.core("Community planting guidance: plant two flowers of the same species next to each other, leave an empty space beside them, and water both flowers each day. A new color may grow in the open space on a later day; this is a chance, not a schedule."),
                         FlowerBreedingGuide.pickingAdvice(copy: copy),
                         copy.core("Planting sources · https://gamewith.jp/petitplanet/582799 · https://wiki.biligame.com/xbgd/%E6%9D%82%E4%BA%A4")]
            guard target != nil else {
                let crosses = shownGuide.flowers.flatMap { flower -> [String] in
                    guard plantsInBed[flower.id, default: 0] == 0 else { return [] }
                    return (shownGuide.pairs[flower.id] ?? []).compactMap { pair in
                        guard pair.needs.allSatisfy({ plantsInBed[$0.key, default: 0] >= $0.value }) else { return nil }
                        return shownGuide.describe(pair) + " → " + flower.name
                    }
                }
                return (lines + [copy.core("Only whole plants reported in your garden confirm parents. Picked flowers in your bag do not confirm a pair.")] +
                    (crosses.isEmpty ? [copy.core("No listed cross is confirmed by the plants reported in your garden.")] : crosses)).joined(separator: "\n")
            }
            guard !matches.isEmpty else { return copy.core("No matching flower in Miracle Parade. Try the in-game name or a color.") }
            if matches.count > 1 { lines.append(copy.core("Which flower do you want? These are separate choices.")) }
            if shopUnavailable { lines.append(copy.core("Shop prices unavailable.")) }
            for (flower, path) in zip(matches, paths) {
                lines.append("\n" + (shownGuide.byID[flower.id]?.name ?? flower.name))
                for step in path {
                    let item = shownGuide.byID[step.flower.id] ?? step.flower
                    let available = plantsInBed[item.id]
                    var line = copy.core("Picked flowers in bag: %@ · need %@", shownBag.describe(item, copy: copy),
                                         copy.number(step.needed))
                    if let available { line += copy.core(" · %@ whole plants in garden", copy.number(available)) }
                    if let available, available >= step.needed {
                        if let seed = item.seed { line += copy.core(" · sold as %@", seed) }
                        lines.append(line + copy.core(" · use garden plants"))
                        continue
                    }
                    if let available { line += copy.core(" · short by %@", copy.number(step.needed - available)) }
                    if let seed = item.seed {
                        line += copy.core(" · starting seed %@ · no listed parent pair", seed)
                        let offers = shops.filter {
                            RecipeGuide.catalogueNameKey($0.english) == RecipeGuide.catalogueNameKey(item.englishSeed ?? "")
                        }
                        for listing in offers {
                            line += " · " + (copy.isTool ? listing.price.line(displayCurrency: listing.displayCurrency)
                                : listing.price.shop + " · " + listing.price.presentation(copy: copy))
                        }
                        if offers.isEmpty {
                            if shopTable != nil { line += copy.core(" · no published shop listing found") }
                            line += copy.core(" · Check whether you can dig up and transplant a whole plant. The HoYoLAB guide is from Final Beta. Check the current game. · https://www.hoyolab.com/article/46890496")
                            if let source = hexiaSeedPages[item.id] {
                                line += copy.core(" · StarNook lists a chance to find these seeds in Hexia’s Starsea Voyage Surprise Chest. · %@", source)
                            }
                        }
                    } else if let pair = step.pair {
                        let plants = shownGuide.describe(pair)
                        line += available == nil ? copy.core(" · If needed, breed %@", plants) : copy.core(" · breed %@", plants)
                        for other in guide.pairs[item.id] ?? [] where other != pair {
                            line += copy.core(" · alternative: %@", shownGuide.describe(other))
                        }
                    } else {
                        line += copy.core(" · no pair listed")
                    }
                    lines.append(line)
                }
            }
            return lines.joined(separator: "\n")
        }
    }
}
