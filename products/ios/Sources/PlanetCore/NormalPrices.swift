import Foundation

/// Counts a player said in chat, matched to public items. Nothing here is saved.
public struct SaidCounts: Sendable {
    public private(set) var counts: [String: Int]
    public let names: [String: String]
    /// What could not be matched, one line each, so the assistant can ask which item the player meant.
    public let unresolved: [String]
    let displayUnresolved: [String]?
    let uncertainIDs: Set<String>
    let savedAt: Date?
    /// Items the player named without an amount. Their saved counts still stand.
    public let named: Set<String>
    public private(set) var assumed: Set<String> = []
    /// No listed dish has more than four ingredient slots.
    public static let enoughForOneDish = 4

    init(counts: [String: Int], names: [String: String], unresolved: [String], uncertainIDs: Set<String> = [], named: Set<String> = [],
         savedAt: Date? = nil, displayUnresolved: [String]? = nil) {
        self.counts = counts
        self.names = names
        self.unresolved = unresolved
        self.displayUnresolved = displayUnresolved
        self.uncertainIDs = uncertainIDs
        self.named = named
        self.savedAt = savedAt
    }

    /// Without a saved count, assume enough for one dish and let the answer say so.
    public func enoughForADish(in plan: PlayGoals) -> Self {
        var filled = self
        filled.assumed = named.subtracting(plan.countedItemIDs)
        for id in filled.assumed { filled.counts[id] = Self.enoughForOneDish }
        return filled
    }
}

/// What the player said they have. “My wheat” names a stack without giving an amount.
public struct SaidStacks: Sendable, ExpressibleByArrayLiteral {
    public var counted: [HarvestStack]
    public var named: [String]
    public var isEmpty: Bool { counted.isEmpty && named.isEmpty }

    public init(counted: [HarvestStack], named: [String] = []) {
        self.counted = counted
        self.named = named
    }

    public init(arrayLiteral elements: HarvestStack...) { self.init(counted: elements) }
}

/// A public item with its normal sell price. The price may be a number or a labelled value.
private struct PricedItem: Decodable, Sendable {
    let id: String
    let names: [String: String]
    let price: Int?

    enum CodingKeys: String, CodingKey { case id, name, sellPrice, sell_price }
    private struct Labelled: Decodable { let value: Int?, game: Int? }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        if let text = try? fields.decode(String.self, forKey: .name) { names = ["eng": text] }
        else { names = (try? fields.decode([String: String].self, forKey: .name)) ?? [:] }
        let listed = [CodingKeys.sellPrice, .sell_price].lazy.compactMap { key -> Int? in
            if let number = try? fields.decode(Int.self, forKey: key) { return number }
            if let labelled = try? fields.decode(Labelled.self, forKey: key) { return labelled.value ?? labelled.game }
            return nil
        }.first
        price = listed.flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// The public names that can be looked up for a normal sell price. Search runs entirely on the device.
public struct NormalSellIndex: Sendable {
    public struct Item: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let catalogueNumber: String?
        public let hasTranslatedName: Bool
        fileprivate let own: [String]
        fileprivate let aliases: [String]
        fileprivate let keys: [String]

        /// Starmigo's crop IDs omit the catalogue prefix. Keep the grade exact.
        public var marketID: String? {
            guard id.hasPrefix("crop.") || id.hasPrefix("forage.") else { return nil }
            return id.split(separator: ".").last.map(String.init)
        }
    }

    public struct Matches: Sendable {
        public let items: [Item]
        public let exact: Item?
    }

    public let language: String
    public let readAt: Date
    private let items: [Item]

    fileprivate init(rows: [(row: IndexName, english: IndexName?)], language: String, readAt: Date) {
        self.language = language
        self.readAt = readAt
        var seen = Set<String>()
        items = rows.compactMap { row, english in
            guard RecipeGuide.isPublicItemID(row.id), let name = row.displayName ?? english?.displayName,
                  seen.insert(row.id).inserted else { return nil }
            let own = [name, row.alt].compactMap { $0 }
            let aliases = [english?.name, english?.alt].compactMap { $0 }
            return Item(id: row.id, name: name, catalogueNumber: row.catalogueNumber ?? english?.catalogueNumber,
                        hasTranslatedName: row.displayName != nil && !row.isEnglishFallback, own: own, aliases: aliases,
                        keys: (own + aliases).map(RecipeGuide.catalogueNameKey))
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// Two familiar items to try, if the catalogue lists them.
    public var examples: [Item] {
        let familiar = ["crop.120110", "critter.41003"].compactMap { id in items.first { $0.id == id } }
        return Array((familiar + items.prefix(2).filter { !familiar.contains($0) }).prefix(2))
    }

    public func matches(_ text: String) -> Matches {
        let key = RecipeGuide.catalogueNameKey(text)
        guard !key.isEmpty else { return Matches(items: examples, exact: nil) }
        var exact: [Item] = []
        var partial: [Item] = []
        for item in items {
            if item.keys.contains(key) { exact.append(item) }
            else if GameNames.finds(key, in: item.own, aliases: item.aliases) { partial.append(item) }
        }
        if exact.isEmpty, language == "eng", let singular = CatalogueReader.singular(key) {
            exact = items.filter { $0.keys.contains(singular) }
            let ids = Set(exact.map(\.id))
            partial.removeAll { ids.contains($0.id) }
        }
        return Matches(items: exact + partial, exact: exact.count == 1 ? exact.first : nil)
    }
}

extension PlayGoals {
    /// The latest saved count for the exact public item or market grade, including a recorded zero.
    public func savedCount(for item: NormalSellIndex.Item) -> BagCrop? {
        let ingredients = recordedIngredients.filter { $0.itemID == item.id }
        let crops = cropBag.filter { stack in
            if let catalogueID = stack.catalogueItemID { return catalogueID == item.id }
            return stack.itemID == item.marketID
        }
        return (ingredients + crops).max { $0.observedAt < $1.observedAt }
    }
}

extension CatalogueReader {
    /// Read whole public language indexes; the typed name is only used on the resulting value.
    public func normalSellIndex(language: String) async throws -> NormalSellIndex {
        let reading = try await publicNameReading(language: language)
        return NormalSellIndex(rows: reading.rows, language: language, readAt: reading.readAt)
    }

    /// The same whole-table price reading as Sprout. Only the public category and language go to the server.
    public func normalSellPrice(for item: NormalSellIndex.Item, language: String) async throws -> Int? {
        try await pricedItems([item.id], language: language)[item.id]?.price
    }

    func normalSellPrices(for ids: Set<String>, language: String) async throws -> [String: Int] {
        try await pricedItems(ids, language: language).compactMapValues(\.price)
    }

    /// English plural labels such as "potatoes" or "berries". Other languages keep exact matching.
    static func singular(_ name: String) -> String? {
        let lowered = name.lowercased()
        for (suffix, replacement) in [("ies", "y"), ("oes", "o"), ("ches", "ch"), ("shes", "sh"), ("s", "")]
        where lowered.hasSuffix(suffix) && lowered.count > suffix.count + 1 {
            return String(name.dropLast(suffix.count)) + replacement
        }
        return nil
    }

    /// Match said names against the public list on this device. The catalogue never sees the player's words.
    func resolve(_ said: SaidStacks, language: String = "eng", allowSavedIndex: Bool = false,
                 player: PlayerPassage? = nil, forNormalPrice: Bool = false) async throws -> SaidCounts {
        let counted: [(name: String, quantity: Int?)] = said.counted.map { ($0.crop, $0.quantity) }
        let spoken = counted + said.named.map { ($0, nil) }
        let labels = spoken.map(\.name)
        let aliases = labels + labels.compactMap(Self.singular)
        let index: NameMatching
        let savedAt: Date?
        let priceIndex: NormalSellIndex?
        if forNormalPrice {
            let reading = try await publicNameReading(language: language)
            index = try matchNames(aliases, in: reading.rows, kind: nil, inventoryOnly: true, close: 0)
            savedAt = nil
            priceIndex = NormalSellIndex(rows: reading.rows, language: language, readAt: reading.readAt)
        } else if allowSavedIndex {
            (index, savedAt) = try await giftNames(aliases, language: language, close: 0)
            priceIndex = nil
        } else {
            index = try await matchNames(aliases, inventoryOnly: true, language: language)
            savedAt = nil
            priceIndex = nil
        }
        let open = Dictionary(index.unresolved.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var names: [String: String] = [:]
        var quantities: [String: Set<Int>] = [:]
        var unresolved: [String] = []
        var shown: [String]? = player.map { _ in [] }
        func issue(_ render: (AdviceLanguage) -> String) {
            unresolved.append(render(.tool))
            if let player { shown?.append(render(.passage(player))) }
        }
        var uncertain = Set<String>()
        var seen = Set<String>()
        for stack in spoken {
            // An unclear name is asked about. Only a name with no match at all is tried in the singular.
            let singular = open[stack.name]?.reason == .noExactMatch ? Self.singular(stack.name) : nil
            if let entry = index.matched[stack.name] ?? singular.flatMap({ index.matched[$0] }) {
                names[entry.id] = entry.name
                if let quantity = stack.quantity { quantities[entry.id, default: []].insert(quantity) }
            } else if seen.insert(RecipeGuide.catalogueNameKey(stack.name)).inserted {
                let choices = open[singular ?? stack.name]?.candidates ?? []
                if open[singular ?? stack.name]?.reason == .ambiguous {
                    uncertain.formUnion(choices.map(\.id))
                }
                issue { copy in
                    if !choices.isEmpty {
                        return copy.core("%@ · could mean %@", stack.name, choices.prefix(5).map(\.line).joined(separator: "; "))
                    }
                    guard let priceIndex else { return copy.core("%@ · no exact match in the public list", stack.name) }
                    let date = priceIndex.readAt.formatted(.dateTime.year().month().day().locale(copy.isTool ? Locale(identifier: "en_US") : PlayerLanguage.locale))
                    let miss = copy.core("%@ · no exact match in the public item list read on %@.", stack.name, date)
                    let matches = priceIndex.matches(stack.name).items
                    let alternatives = (matches.isEmpty ? priceIndex.examples : Array(matches.prefix(3))).map(\.name)
                    return alternatives.isEmpty ? miss : miss + " " + copy.core("Listed options to try: %@.", copy.names(alternatives))
                }
            }
        }
        var counts: [String: Int] = [:]
        for (id, amounts) in quantities.sorted(by: { $0.key < $1.key }) {
            if amounts.count == 1, let amount = amounts.first { counts[id] = amount }
            else {
                uncertain.insert(id)
                issue { copy in
                    let counts = amounts.sorted().map(copy.number)
                    return copy.isTool
                        ? "\(names[id] ?? id) · said as \(counts.joined(separator: " and ")). Ask which count is right"
                        : copy.core("%@ · Conflicting counts: %@. Which count is right?", names[id] ?? id, copy.names(counts))
                }
            }
        }
        return SaidCounts(counts: counts, names: names, unresolved: unresolved, uncertainIDs: uncertain,
                          named: Set(names.keys).subtracting(quantities.keys), savedAt: savedAt)
    }

    private func pricedItems(_ ids: Set<String>, language: String) async throws -> [String: PricedItem] {
        var found: [String: PricedItem] = [:]
        for kind in Set(ids.compactMap { $0.split(separator: ".").first.map(String.init) }).sorted() {
            let rows = try await read([PricedItem].self, path: kind, route: kind, params: [], language: language)
            for row in rows where ids.contains(row.id) { found[row.id] = row }
        }
        return found
    }

    struct PricedStack: Sendable {
        let id: String
        let name: String?
        let quantity: Int
    }

    func normalPriceReport(_ stacks: [PricedStack], unresolved: [String], displayUnresolved: [String]?,
                           language: String, player: PlayerPassage?) async -> (text: String, display: String?) {
        let positive = stacks.filter { $0.quantity > 0 }
        let currency = GameMoney.name("Dough", language: language)
        func render(_ body: (AdviceLanguage, [String]) -> [String]) -> (text: String, display: String?) {
            func report(_ copy: AdviceLanguage, issues: [String]) -> String {
                let heading = copy.core("Normal catalogue sell prices · %@", currency)
                return ([heading, copy.core(RecipeGuide.normalPriceCaveat)] + body(copy, issues)).joined(separator: "\n")
            }
            return (report(.tool, issues: unresolved), player.map { report(.passage($0), issues: displayUnresolved ?? []) })
        }
        guard !positive.isEmpty else {
            return render { copy, issues in
                issues.isEmpty ? [copy.core("Nothing to price. Give a name and a count.")]
                    : issues.map { copy.core("Not matched · %@", $0) }
            }
        }
        do {
            let items = try await pricedItems(Set(positive.map(\.id)), language: language)
            var priced: [(stack: PricedStack, unit: Int, name: String)] = []
            var unpriced: [PricedStack] = []
            for stack in positive {
                if let item = items[stack.id], let unit = item.price {
                    let name = item.names[language] ?? item.names["eng"] ?? stack.name ?? stack.id
                    priced.append((stack, unit, name))
                } else { unpriced.append(stack) }
            }
            func worth(_ row: (stack: PricedStack, unit: Int, name: String)) -> Int { row.unit * row.stack.quantity }
            priced.sort { first, second in
                if worth(first) != worth(second) { return worth(first) > worth(second) }
                if first.unit != second.unit { return first.unit > second.unit }
                return first.stack.id < second.stack.id
            }
            let total = priced.reduce(0) { $0 + worth($1) }
            return render { copy, issues in
                var lines = priced.map { row in
                    copy.core("%@ [%@] · %@ counted · %@ each · %@ to sell · %@ %@",
                              row.name, row.stack.id, copy.number(row.stack.quantity), copy.number(row.unit),
                              copy.number(row.stack.quantity), copy.number(worth(row)), currency)
                }
                lines.append(copy.core("Normal total if the rest is sold · %@ %@", copy.number(total), currency))
                lines += unpriced.map { stack in
                    copy.core("%@ [%@] · %@ counted · no normal price listed", stack.name ?? stack.id, stack.id, copy.number(stack.quantity))
                }
                return lines + issues.map { copy.core("Not matched · %@", $0) }
            }
        } catch {
            if Task.isCancelled { return ("Stopped.", nil) }
            return render { copy, issues in
                [copy.core("The public price list could not be read. Try again shortly, or check the shop in game.")]
                    + issues.map { copy.core("Not matched · %@", $0) }
            }
        }
    }
}

extension RecipeGuide {
    static let normalPriceCaveat = "These are the catalogue's normal sell prices, not a current bid. Today's shop or a visiting buyer may pay differently."

    /// Match counts the player said in chat. Nothing is saved.
    public func saidCounts(_ said: SaidStacks, language: String = "eng") async throws -> SaidCounts {
        try await reader.resolve(said, language: language)
    }

    /// Rank a harvest the player named at the catalogue's normal prices. Names and exact catalogue IDs both work.
    public func normalPrices(harvest: [HarvestStack], language: String = "eng") async -> String {
        await normalPriceAnswer(harvest: harvest, language: language, showPlayer: false).text
    }

    public func normalPriceAnswer(harvest: [HarvestStack], language: String, showPlayer: Bool) async -> (text: String, display: String?) {
        let player = showPlayer ? PlayerPassage.begin() : nil
        var ids: [String: Int] = [:]
        var named: [HarvestStack] = []
        for stack in harvest {
            if RecipeGuide.isPublicItemID(stack.crop) { ids[stack.crop, default: 0] += stack.quantity }
            else { named.append(stack) }
        }
        var unresolved: [String] = []
        var names: [String: String] = [:]
        var shownIssues: [String]?
        if !named.isEmpty {
            do {
                let said = try await reader.resolve(SaidStacks(counted: named), language: language, player: player, forNormalPrice: true)
                for (id, count) in said.counts { ids[id, default: 0] += count }
                names = said.names
                unresolved = said.unresolved
                shownIssues = said.displayUnresolved
            } catch {
                if Task.isCancelled { return ("Stopped.", nil) }
                return PlayerPassage.answer(showPlayer: showPlayer) {
                    $0.core("The public name list could not be read, so these names are not priced. Try again shortly.")
                }
            }
        }
        let stacks = ids.map { CatalogueReader.PricedStack(id: $0.key, name: names[$0.key], quantity: $0.value) }
        let report = await reader.normalPriceReport(stacks, unresolved: unresolved, displayUnresolved: shownIssues,
                                                    language: language, player: player)
        return (report.text, report.display.flatMap { player?.finish($0) })
    }

    /// Rank the recorded bag surplus at normal prices, keeping one cook of each learned dish, what open goals need
    /// and the player's own minimums. The bag review decides what stays, so both answers agree.
    public func normalPrices(bag plan: PlayGoals, keeping minimums: [String: Int], language: String = "eng", at now: Date = .now) async -> String {
        await normalPriceAnswer(bag: plan, keeping: minimums, language: language, at: now, showPlayer: false).text
    }

    public func normalPriceAnswer(bag plan: PlayGoals, keeping minimums: [String: Int], language: String,
                                  at now: Date = .now, showPlayer: Bool) async -> (text: String, display: String?) {
        guard !(plan.recordedIngredients + plan.cropBag).isEmpty else {
            return PlayerPassage.answer(showPlayer: showPlayer) {
                $0.core("Nothing to price. Record counts in the bag first. Saved counts are what this prices.")
            }
        }
        do {
            return try await reader.sellingReview(plan: plan, minimums: minimums, language: language, at: now, showPlayer: showPlayer)
        } catch {
            if Task.isCancelled { return ("Stopped.", nil) }
            return PlayerPassage.answer(showPlayer: showPlayer) {
                $0.core("The bag could not be compared with the public lists. Try again shortly.")
            }
        }
    }
}
