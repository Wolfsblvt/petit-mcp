import Foundation

/// A sale on one shelf. Hairstyles and other offers can have a name without an item ID.
struct ShopListing: Sendable {
    let shelf, englishShop: String
    var name, english: String
    let id: String?
    let price: FurniturePrice
    let displayCurrency: String

    var conditional: Bool { price.temporary || price.amount == 0 }

    static func read(_ table: CatalogueValue, language: String = "eng") -> [Self] {
        var listings: [Self] = []
        for section in table["sections"]?.array ?? [] {
            guard let shelf = section["id"]?.label, shelf != "box-contents" else { continue }
            let shop = section["title"]?.localized(language) ?? (shelf == "glenn-offers" ? "Glenn’s Goods" : shelf)
            for row in section["rows"]?.array ?? [] {
                guard let items = row["item"]?.array, items.count == 1, let item = items.first,
                      let name = item["name"]?.localized(language) ?? item["ref"]?.label,
                      let currency = row["currency"]?.label, let amount = row["price"]?.whole, amount >= 0 else { continue }
                let restocks = row["restocks"]?.label
                let terms = restocks?.lowercased() ?? ""
                let temporary = shelf == "glenn-offers" || terms.hasPrefix("temporary") || terms.hasPrefix("limited time")
                let listed = row["currency"]?.localized(language)
                let display = listed == currency ? GameMoney.name(currency, language: language) : listed ?? currency
                let price = FurniturePrice(shop: shop, currency: currency, displayCurrency: display,
                                           amount: amount, temporary: temporary,
                                           restocks: restocks, level: row["level"]?.whole, limit: row["limit"]?.whole)
                listings.append(Self(shelf: shelf, englishShop: section["title"]?.label ?? shop,
                                     name: name, english: item["name"]?.label ?? name, id: item["ref"]?.label, price: price,
                                     displayCurrency: display))
            }
        }
        return listings
    }

    static let giftarium = "giftarium"

    /// The Giftarium keeps its Omni-Voucher prices in another public table. Here it is one more shelf.
    static func readGiftarium(_ table: CatalogueValue, language: String = "eng") -> [Self] {
        guard let section = table["sections"]?.array?.first(where: { $0["id"]?.label == giftarium }) else { return [] }
        let shop = section["title"]?.localized(language) ?? "Giftarium"
        return (section["rows"]?.array ?? []).compactMap { row in
            guard let items = row["item"]?.array, items.count == 1, let item = items.first,
                  let prices = row["price"]?.array, prices.count == 1, let listed = prices.first,
                  let name = item["name"]?.localized(language) ?? item["ref"]?.label,
                  let currency = listed["name"]?.label, let amount = listed["qty"]?.whole, amount > 0 else { return nil }
            let display = listed["name"]?.localized(language) ?? currency
            let price = FurniturePrice(shop: shop, currency: currency, displayCurrency: display, amount: amount, temporary: false,
                                       restocks: row["stand"]?.localized(language), level: nil, limit: nil)
            return Self(shelf: giftarium, englishShop: "Omni-Gallery: Giftarium souvenirs", name: name,
                        english: item["name"]?.label ?? name, id: item["ref"]?.label, price: price, displayCurrency: display)
        }
    }

    static func matches(_ query: String, _ text: String) -> Bool {
        let wanted = ItemKind.words(query)
        let available = Set(ItemKind.words(text))
        return !wanted.isEmpty && wanted.allSatisfy { word in
            available.contains(word) || GiftFinder.singularForms(word).contains(where: available.contains)
        }
    }

    /// The shelves already answer these.
    static let broadKinds: Set<String> = ["clothes", "clothing", "apparel", "wearables", "neighbor outfits",
        "neighbour outfits", "neighbor clothing", "neighbour clothing", "outfit", "outfits", "furniture", "furnishings", "seed", "seeds"]

    func matchesKind(_ kind: String) -> Bool {
        let category = id?.components(separatedBy: ".").first ?? ""
        switch RecipeGuide.catalogueNameKey(kind) {
        case "clothes", "clothing", "apparel", "wearables": return category == "clothing" || shelf.hasPrefix("wardrobe")
        case "neighbor outfits", "neighbour outfits", "neighbor clothing", "neighbour clothing": return shelf.hasPrefix("wardrobe")
        case "outfit", "outfits": return shelf.hasPrefix("wardrobe") || shelf.contains("outfits")
        case "furniture", "furnishings": return category == "furniture"
        case "seed", "seeds": return shelf.contains("seeds") || Self.matches("seeds", name)
        default:
            let subtitle = price.shop.split(separator: ":", maxSplits: 1).dropFirst().joined()
            return [name, shelf, subtitle, category].contains { Self.matches(kind, $0) }
        }
    }

    static func currencyKey(_ text: String) -> String {
        let key = RecipeGuide.catalogueNameKey(text)
        if let currency = DecoratingReading.currency(key) { return currency }
        if ["voucher", "vouchers", "omni voucher", "omni vouchers", "omni-vouchers"].contains(key) { return "omni-voucher" }
        return key == "neighbor outfit tokens" ? "neighbor outfit token" : key
    }

    var line: String {
        let title = id.map { "\(name) [\($0)]" } ?? name
        return "\(title) · \(shelf) · " + price.line(displayCurrency: displayCurrency)
    }

    static func shelves(_ listings: [Self]) -> [String] {
        let groups = Dictionary(grouping: listings, by: \.shelf)
        return groups.keys.sorted().compactMap { key in
            guard let rows = groups[key], let first = rows.first else { return nil }
            let title = "\(first.price.shop) [\(key)] · \(rows.count) listings · " + Set(rows.map(\.displayCurrency)).sorted().joined(separator: ", ")
            return ([title] + cheapest(rows)).joined(separator: "\n")
        }
    }

    /// What a better Glenn’s Goods adds, counted from the shop level each offer needs.
    static func levels(_ listings: [Self]) -> [String] {
        let glenn = listings.compactMap { row -> (level: Int, row: Self)? in
            guard row.shelf.hasPrefix("glenn-"), let level = row.price.level else { return nil }
            return (level, row)
        }
        let higher = Set(glenn.map { $0.level }.filter { $0 > 1 }).sorted()
        guard !higher.isEmpty else { return [] }
        let opensAt = Dictionary(glenn.map { ($0.row.shelf, $0.level) }, uniquingKeysWith: min)
        var lines = ["What a higher shop level adds"]
        for level in higher {
            let added = glenn.filter { $0.level == level }.map { $0.row }
            let shelves = Dictionary(grouping: added, by: \.price.shop).map { (count: $0.value.count, shop: $0.key) }
                .sorted { (-$0.count, $0.shop) < (-$1.count, $1.shop) }
            lines.append("Shop level \(level) · \(added.count) more \(added.count == 1 ? "item" : "items") · "
                + shelves.map { "\($0.shop) \($0.count)" }.joined(separator: ", "))
            let fresh = Set(added.filter { opensAt[$0.shelf] == level }.map(\.price.shop)).sorted()
            if !fresh.isEmpty { lines.append("  New shelves · " + fresh.joined(separator: ", ")) }
        }
        lines.append("Several shelves also show more items a day at a higher level. No table gives the cost of a level or how to reach it. "
            + "Ask what the upgrade screen in game says. https://miracleparade.com/guides/glenns-goods")
        return lines
    }

    /// One line per currency, leaving out free starter offers.
    static func cheapest(_ listings: [Self]) -> [String] {
        Set(listings.map { $0.price.currency }).sorted().compactMap { currency in
            let offers = listings.filter { $0.price.currency == currency && $0.price.amount > 0 }
            guard let lowest = offers.min(by: { ($0.price.amount, $0.name) < ($1.price.amount, $1.name) }) else { return nil }
            let condition = lowest.conditional ? " · temporary" : ""
            return "Cheapest · \(lowest.name) · \(lowest.price.amount) \(lowest.displayCurrency)" + condition
        }
    }
}

extension CatalogueReader {
    /// Tell an item no published shop lists from a name the catalogue does not know. The name is compared on the phone.
    private func unlisted(_ item: String, language: String) async throws -> String {
        let index: [(row: IndexName, english: IndexName?)]
        do { index = try await nameIndex(language: language) } catch {
            try Task.checkCancellation()
            return "No matching public listing. Try a shop or shelf name."
        }
        let key = RecipeGuide.catalogueNameKey(item)
        func names(_ entry: (row: IndexName, english: IndexName?)) -> [String] {
            [entry.row.displayName, entry.english?.displayName].compactMap { $0 }
        }
        if let entry = index.first(where: { $0.row.id == item || names($0).map(RecipeGuide.catalogueNameKey).contains(key) }) {
            return "\(names(entry).first ?? item) [\(entry.row.id)] exists, but no published shop lists it. "
                + "Look for where it comes from with search_game_guides. If the guides do not say, it is unknown."
        }
        let words = key.split(separator: " ")
        let close = key.count > 2 ? index.compactMap { entry in
            names(entry).first { name in
                let known = RecipeGuide.catalogueNameKey(name)
                return words.allSatisfy { known.contains($0) }
            }
        } : []
        if !close.isEmpty {
            let shortest = close.sorted { ($0.count, $0) < ($1.count, $1) }.prefix(3)
            return "No item is called exactly \(item). Is it one of these? " + shortest.joined(separator: ", ")
        }
        return "No published item is called \(item). Say that first, and ask which item the player means. "
            + "Do not suggest shops, events or drops for it."
    }

    /// Compare independent offers on the phone. Only the two fixed public tables can leave the device.
    public func shopReport(shop: String?, item: String?, kind: String?, currency: String?, budget: Int?,
                           affordable: Bool, plan: PlayGoals?, limit: Int, offset: Int, language: String = "eng", at now: Date = .now) async throws -> String {
        guard (1...50).contains(limit), offset >= 0, budget.map({ $0 >= 0 }) != false else { throw Failure.invalidQuery }
        let table = try await read(CatalogueValue.self, path: "datasets/shops", route: "datasets", params: [], language: language)
        var rows = ShopListing.read(table, language: language)
        guard !rows.isEmpty else { throw Failure.unavailable }
        var vouchers: [ShopListing] = []
        do {
            vouchers = ShopListing.readGiftarium(try await read(CatalogueValue.self, path: "datasets/neighbor-services", route: "datasets",
                                                                params: [], language: language), language: language)
        } catch { try Task.checkCancellation() }
        rows += vouchers
        if let shop {
            // A shelf ID is copied as it stands. “Loomix” is the shop, even when one shelf has the ID “loomix”.
            let exact = rows.filter { $0.shelf == shop.trimmingCharacters(in: .whitespacesAndNewlines) }
            rows = exact.isEmpty ? rows.filter { ShopListing.matches(shop, $0.price.shop) || ShopListing.matches(shop, $0.englishShop) || ShopListing.matches(shop, $0.shelf) } : exact
        }
        if language != "eng", rows.contains(where: { $0.id == $0.name }) {
            // Some shelves publish only item references. Resolve them from the public index, never by a player query.
            do {
                let index = try await nameIndex(language: language)
                let names = Dictionary(index.map { ($0.row.id, $0) }, uniquingKeysWith: { first, _ in first })
                for i in rows.indices {
                    guard let id = rows[i].id, rows[i].name == id, let entry = names[id] else { continue }
                    rows[i].name = entry.row.name ?? entry.english?.name ?? id
                    rows[i].english = entry.english?.name ?? rows[i].name
                }
            } catch {
                try Task.checkCancellation()
                // The published reference and listed price remain available.
            }
        }
        var itemListed = false
        if let item {
            let key = RecipeGuide.catalogueNameKey(item)
            let exact = rows.filter { $0.id == key || [$0.name, $0.english].map(RecipeGuide.catalogueNameKey).contains(key) }
            var named = exact.isEmpty ? rows.filter { ShopListing.matches(item, $0.name) || ShopListing.matches(item, $0.english) } : exact
            if named.isEmpty, kind == nil {
                // “Carpet” names no item, but it is a type of furniture.
                named = (try? await offers(rows, ofKind: item, language: language)) ?? []
                try Task.checkCancellation()
            }
            rows = named
            itemListed = !named.isEmpty
            let choices = Set(rows.map { row in row.id.map { id in "\(row.name) [\(id)]" } ?? row.name })
            if !exact.isEmpty && Set(rows.map { $0.id ?? $0.english }).count > 1 {
                return "Which item do you mean? " + choices.sorted().joined(separator: ", ")
            }
        }
        if let kind { rows = try await offers(rows, ofKind: kind, language: language) }
        if let currency {
            rows = rows.filter { [$0.price.currency, $0.displayCurrency].map(ShopListing.currencyKey).contains(ShopListing.currencyKey(currency)) }
        }
        let source = "Miracle Parade · https://miracleparade.com/data/shops\n" + (vouchers.isEmpty
            ? "The Giftarium and its Omni-Voucher prices could not be read. They are missing here, not empty."
            : "Giftarium · https://miracleparade.com/data/neighbor-services")
        guard !rows.isEmpty else {
            // An item filtered out by type or currency is on a shelf, so its name is fine.
            guard let item, !itemListed else { return "No matching public listing. Try a shop or shelf name.\n" + source }
            if shop != nil { return "This shop does not list \(item). Search again without a shop.\n" + source }
            return try await unlisted(item, language: language) + "\n" + source
        }
        var lines = [source, "Check today’s stock, unlocks and purchase limits in game. Each price is for one item."]
        if affordable || budget != nil {
            let currencies = Set(rows.map { $0.price.currency }).sorted()
            guard currencies.count == 1, let unit = currencies.first else {
                return "Which currency? " + Set(rows.map(\.displayCurrency)).sorted().joined(separator: ", ") + "\n" + source
            }
            let display = rows.first { $0.displayCurrency != unit }?.displayCurrency ?? unit
            let amount: Int
            if let budget {
                amount = budget
                lines.append("Your budget · \(amount) \(display)")
            } else {
                guard let plan, let stack = try await savedBalance(unit, in: plan, language: language) else {
                    return "No confirmed \(display) balance for this planet. Give an amount or check the backpack.\n" + source
                }
                let date = stack.observedAt.ISO8601Format()
                guard stack.observedAt <= now, !plan.needsRecount(stack, ingredientID: stack.itemID) else {
                    return "Check the \(display) count dated \(date) before shopping.\n" + source
                }
                amount = stack.quantity
                lines.append("Saved on this planet · \(amount) \(display) · \(date) · \(stack.sourceLabel). Check the current balance in game.")
            }
            lines.append("Each offer is compared separately.")
            rows = rows.filter { $0.price.amount <= amount }
            if rows.isEmpty { lines.append("No matching offers within that amount.") }
        } else if item == nil, kind == nil, Set(rows.map(\.shelf)).count > 1 {
            lines += ShopListing.shelves(rows)
            if shop != nil { lines += ShopListing.levels(rows) }
            lines.append("Use a shelf ID as shop to see its prices.")
            return lines.joined(separator: "\n")
        }
        rows.sort {
            ($0.conditional ? 1 : 0, $0.price.currency, $0.price.amount, $0.name, $0.shelf)
                < ($1.conditional ? 1 : 0, $1.price.currency, $1.price.amount, $1.name, $1.shelf)
        }
        let page = rows.dropFirst(offset).prefix(limit)
        lines.append("\(rows.count) matching offers")
        // Rows sort by currency, so the first page alone can hide everything sold for another one.
        let cheapest = ShopListing.cheapest(rows.filter { !$0.conditional })
        if offset == 0, cheapest.count > 1 {
            lines += cheapest
            lines.append("Pass one currency to see what it buys, cheapest first.")
        }
        lines += page.filter { !$0.conditional }.map(\.line)
        let conditional = page.filter(\.conditional)
        if !conditional.isEmpty {
            lines.append("Temporary or introductory offers · check conditions in game")
            lines += conditional.map(\.line)
        }
        if page.isEmpty && !rows.isEmpty { lines.append("No further offers.") }
        if offset + page.count < rows.count { lines.append("Next offset · \(offset + page.count)") }
        return lines.joined(separator: "\n")
    }

    /// Prefer the catalogue’s own item type. A name holds it only sometimes.
    private func offers(_ rows: [ShopListing], ofKind said: String, language: String) async throws -> [ShopListing] {
        let kind = ItemKind.nameWord(said)
        let named = rows.filter { $0.matchesKind(kind) }
        guard !ShopListing.broadKinds.contains(RecipeGuide.catalogueNameKey(kind)) else { return named }
        let clothes = (exact: ItemKind.clothes(kind), wider: ItemKind.widerClothes(kind))
        let isClothing = clothes.exact != nil || clothes.wider != nil
        do {
            let path = isClothing ? "clothing" : "furniture"
            let table = try await read([CatalogueValue].self, path: path, route: path, params: [], language: language)
            var types: [String: [String]] = [:]
            for piece in table {
                guard let id = piece["id"]?.string else { continue }
                types[id] = isClothing ? [piece["category"]?.string].compactMap { $0 } : ItemKind.labels(piece, language: language)
            }
            func offers(ofType word: String) -> [ShopListing] {
                rows.filter { row in (row.id.flatMap { types[$0] } ?? []).contains { ItemKind.isType(word, $0) } }
            }
            let typed = offers(ofType: isClothing ? clothes.exact ?? kind : ItemKind.type(kind))
            if !typed.isEmpty { return typed }
            if named.isEmpty, let wider = clothes.wider ?? ItemKind.widerType(kind) { return offers(ofType: wider) }
            return named
        } catch {
            try Task.checkCancellation()
            // Without the types, the shelf and item names still answer.
            guard !named.isEmpty else { throw error }
            return named
        }
    }

    private func savedBalance(_ currency: String, in plan: PlayGoals, language: String) async throws -> BagCrop? {
        let counts = plan.ingredientBag.filter { $0.itemID.hasPrefix("currency.") }
        guard !counts.isEmpty else { return nil }
        let table = try await read([CatalogueValue].self, path: "currency", route: "currency", params: [], language: language)
        let keys = table.compactMap { row -> String? in
            guard let name = row["name"]?.label, ShopListing.currencyKey(name) == ShopListing.currencyKey(currency) else { return nil }
            return row["id"]?.string
        }
        guard keys.count == 1, let id = keys.first else { return nil }
        return counts.first { $0.itemID == id }
    }
}
