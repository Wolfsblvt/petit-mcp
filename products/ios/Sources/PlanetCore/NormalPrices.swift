import Foundation

/// Counts a player said in chat, matched to public items. Nothing here is saved.
public struct SaidCounts: Sendable {
    public private(set) var counts: [String: Int]
    public let names: [String: String]
    /// What could not be matched, one line each, so the assistant can ask which item the player meant.
    public let unresolved: [String]
    let uncertainIDs: Set<String>
    let savedAt: Date?
    /// Items the player named without an amount. Their saved counts still stand.
    public let named: Set<String>
    public private(set) var assumed: Set<String> = []
    /// No listed dish has more than four ingredient slots.
    public static let enoughForOneDish = 4

    init(counts: [String: Int], names: [String: String], unresolved: [String], uncertainIDs: Set<String> = [], named: Set<String> = [],
         savedAt: Date? = nil) {
        self.counts = counts
        self.names = names
        self.unresolved = unresolved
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

extension CatalogueReader {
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
    func resolve(_ said: SaidStacks, language: String = "eng", allowSavedIndex: Bool = false) async throws -> SaidCounts {
        let counted: [(name: String, quantity: Int?)] = said.counted.map { ($0.crop, $0.quantity) }
        let spoken = counted + said.named.map { ($0, nil) }
        let labels = spoken.map(\.name)
        let aliases = labels + labels.compactMap(Self.singular)
        let index: NameMatching
        let savedAt: Date?
        if allowSavedIndex {
            (index, savedAt) = try await giftNames(aliases, language: language, close: 0)
        } else {
            index = try await matchNames(aliases, inventoryOnly: true, language: language)
            savedAt = nil
        }
        let open = Dictionary(index.unresolved.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var names: [String: String] = [:]
        var quantities: [String: Set<Int>] = [:]
        var unresolved: [String] = []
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
                unresolved.append(choices.isEmpty ? "\(stack.name) · no exact match in the public list"
                    : "\(stack.name) · could mean " + choices.prefix(5).map(\.line).joined(separator: "; "))
            }
        }
        var counts: [String: Int] = [:]
        for (id, amounts) in quantities.sorted(by: { $0.key < $1.key }) {
            if amounts.count == 1, let amount = amounts.first { counts[id] = amount }
            else {
                uncertain.insert(id)
                unresolved.append("\(names[id] ?? id) · said as \(amounts.sorted().map(String.init).joined(separator: " and ")). Ask which count is right")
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

    func normalPriceReport(_ stacks: [PricedStack], unresolved: [String], language: String = "eng") async -> String {
        let positive = stacks.filter { $0.quantity > 0 }
        let currency = GameMoney.name("Dough", language: language)
        var lines = ["Normal catalogue sell prices · \(currency)"]
        lines.append(RecipeGuide.normalPriceCaveat)
        guard !positive.isEmpty else {
            return (lines + unresolved.map { "Not matched · " + $0 } + ["Nothing to price. Give a name and a count."]).joined(separator: "\n")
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
            var total = 0
            for row in priced {
                total += worth(row)
                lines.append("\(row.name) [\(row.stack.id)] · \(row.stack.quantity) counted · \(row.unit) each"
                    + " · \(row.stack.quantity) to sell · \(worth(row)) \(currency)")
            }
            lines.append("Normal total if the rest is sold · \(total) \(currency)")
            for stack in unpriced { lines.append("\(stack.name ?? stack.id) [\(stack.id)] · \(stack.quantity) counted · no normal price listed") }
        } catch {
            if Task.isCancelled { return "Stopped." }
            lines.append("The public price list could not be read. Try again shortly, or check the shop in game.")
        }
        return (lines + unresolved.map { "Not matched · " + $0 }).joined(separator: "\n")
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
        var ids: [String: Int] = [:]
        var named: [HarvestStack] = []
        for stack in harvest {
            if RecipeGuide.isPublicItemID(stack.crop) { ids[stack.crop, default: 0] += stack.quantity }
            else { named.append(stack) }
        }
        var unresolved: [String] = []
        var names: [String: String] = [:]
        if !named.isEmpty {
            do {
                let said = try await reader.resolve(SaidStacks(counted: named), language: language)
                for (id, count) in said.counts { ids[id, default: 0] += count }
                names = said.names
                unresolved = said.unresolved
            } catch {
                return Task.isCancelled ? "Stopped." : "The public name list could not be read, so these names are not priced. Try again shortly."
            }
        }
        let stacks = ids.map { CatalogueReader.PricedStack(id: $0.key, name: names[$0.key], quantity: $0.value) }
        return await reader.normalPriceReport(stacks, unresolved: unresolved, language: language)
    }

    /// Rank the recorded bag surplus at normal prices, keeping one cook of each learned dish, what open goals need
    /// and the player's own minimums. The bag review decides what stays, so both answers agree.
    public func normalPrices(bag plan: PlayGoals, keeping minimums: [String: Int], language: String = "eng", at now: Date = .now) async -> String {
        guard !(plan.recordedIngredients + plan.cropBag).isEmpty else {
            return "Nothing to price. Record counts in the bag first. Saved counts are what this prices."
        }
        do { return try await reader.sellingReview(plan: plan, minimums: minimums, language: language, at: now) }
        catch { return Task.isCancelled ? "Stopped." : "The bag could not be compared with the public lists. Try again shortly." }
    }
}
