import Foundation

/// Counts a player said in chat, matched to public items. Nothing here is saved.
public struct SaidCounts: Sendable {
    public let counts: [String: Int]
    public let names: [String: String]
    /// What could not be matched, one line each, so the assistant can ask which item the player meant.
    public let unresolved: [String]
    var uncertainIDs: Set<String> = []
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
    func resolve(_ said: [HarvestStack], language: String = "eng") async throws -> SaidCounts {
        let labels = said.map(\.crop)
        let index = try await matchNames(labels + labels.compactMap(Self.singular), inventoryOnly: true, language: language)
        let open = Dictionary(index.unresolved.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var names: [String: String] = [:]
        var quantities: [String: Set<Int>] = [:]
        var unresolved: [String] = []
        var uncertain = Set<String>()
        var seen = Set<String>()
        for stack in said {
            // An unclear name is asked about. Only a name with no match at all is tried in the singular.
            let singular = open[stack.crop]?.reason == .noExactMatch ? Self.singular(stack.crop) : nil
            if let entry = index.matched[stack.crop] ?? singular.flatMap({ index.matched[$0] }) {
                names[entry.id] = entry.name
                quantities[entry.id, default: []].insert(stack.quantity)
            } else if seen.insert(RecipeGuide.catalogueNameKey(stack.crop)).inserted {
                let choices = open[singular ?? stack.crop]?.candidates ?? []
                if open[singular ?? stack.crop]?.reason == .ambiguous {
                    uncertain.formUnion(choices.map(\.id))
                }
                unresolved.append(choices.isEmpty ? "\(stack.crop) · no exact match in the public list"
                    : "\(stack.crop) · could mean " + choices.prefix(5).map(\.line).joined(separator: "; "))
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
        return SaidCounts(counts: counts, names: names, unresolved: unresolved, uncertainIDs: uncertain)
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
        let keep: Int
        let keepReasons: [String]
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
            func worth(_ row: (stack: PricedStack, unit: Int, name: String)) -> Int { row.unit * (row.stack.quantity - row.stack.keep) }
            priced.sort { first, second in
                if worth(first) != worth(second) { return worth(first) > worth(second) }
                if first.unit != second.unit { return first.unit > second.unit }
                return first.stack.id < second.stack.id
            }
            var total = 0
            for row in priced {
                let sell = row.stack.quantity - row.stack.keep
                total += row.unit * sell
                var line = "\(row.name) [\(row.stack.id)] · \(row.stack.quantity) counted · \(row.unit) each"
                if row.stack.keep > 0 { line += " · keep \(row.stack.keep)" }
                line += " · \(sell) to sell · \(row.unit * sell) \(currency)"
                if !row.stack.keepReasons.isEmpty { line += " · kept for " + row.stack.keepReasons.joined(separator: "; ") }
                lines.append(line)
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
    public func saidCounts(_ said: [HarvestStack], language: String = "eng") async throws -> SaidCounts {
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
                let said = try await reader.resolve(named, language: language)
                for (id, count) in said.counts { ids[id, default: 0] += count }
                names = said.names
                unresolved = said.unresolved
            } catch {
                return Task.isCancelled ? "Stopped." : "The public name list could not be read, so these names are not priced. Try again shortly."
            }
        }
        let stacks = ids.map { CatalogueReader.PricedStack(id: $0.key, name: names[$0.key], quantity: $0.value, keep: 0, keepReasons: []) }
        return await reader.normalPriceReport(stacks, unresolved: unresolved, language: language)
    }

    /// Rank the recorded bag surplus at normal prices, keeping one cook of each learned dish, what open goals need
    /// and the player's own minimums. A learned dish keeps what its recipe would use. The player decides.
    public func normalPrices(bag stored: PlayGoals, keeping minimums: [String: Int], language: String = "eng", at now: Date = .now) async -> String {
        let (plan, _) = await reader.naming(stored, language: language)
        var reasons: [String: (quantity: Int, why: [String])] = [:]
        func hold(_ uses: [String: Int], _ reason: String) {
            for (id, amount) in uses where amount > 0 {
                reasons[id, default: (0, [])].quantity += amount
                reasons[id, default: (0, [])].why.append(reason)
            }
        }
        var unchecked = 0
        if let table = try? await dishGuide(language: language) {
            for dish in table.learned(in: plan, at: now).prefix(Self.keepDishes) {
                guard let slug = dish.slug, let detail = try? await recipe(slug, language: language), !detail.isMaterialCraft else { unchecked += 1; continue }
                let card = SavedRecipe(detail)
                let packed = RecipePacking.cooking([(card, 1)], in: plan, reserving: [:])
                hold(packed.ingredientUses, (dish.name ?? detail.title) + " (learned dish)")
            }
        }
        for goal in plan.openPackingGoals {
            guard let card = goal.recipe else { continue }
            hold(RecipePacking.cooking([(card, goal.batchSize)], in: plan, reserving: [:]).ingredientUses, goal.title + " (open goal)")
        }
        var stacks: [CatalogueReader.PricedStack] = []
        for stack in plan.recordedIngredients + plan.cropBag.filter({ $0.catalogueItemID != nil }) {
            guard stack.quantity > 0 else { continue }
            let id = stack.catalogueItemID ?? stack.itemID
            guard RecipeGuide.isPublicItemID(id) else { continue }
            let held = reasons[id]
            let floor = max(held?.quantity ?? 0, minimums[stack.itemID] ?? 0, minimums[id] ?? 0)
            var why = held?.why ?? []
            if (minimums[stack.itemID] ?? minimums[id] ?? 0) > 0 { why.append("your minimum") }
            stacks.append(.init(id: id, name: stack.name, quantity: stack.quantity, keep: min(stack.quantity, floor), keepReasons: why))
        }
        var report = await reader.normalPriceReport(stacks, unresolved: [], language: language)
        if stacks.isEmpty { report += "\nRecord counts in the bag first. Saved counts are what this prices." }
        if unchecked > 0 { report += "\n\(unchecked) learned dishes could not be read, so what they need is not set aside." }
        return report
    }

    private static let keepDishes = 12
}
