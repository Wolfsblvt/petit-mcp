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
                                           restocks: restocks, localizedRestocks: row["restocks"]?.object?.compactMapValues(\.string),
                                           level: row["level"]?.whole, limit: row["limit"]?.whole)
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
                                       restocks: row["stand"]?.localized(language), localizedRestocks: row["stand"]?.object?.compactMapValues(\.string),
                                       level: nil, limit: nil)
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

    static func shelfRows(_ listings: [Self]) -> [ShopAnswer.Shelf] {
        let groups = Dictionary(grouping: listings, by: \.shelf)
        return groups.keys.sorted().compactMap { key in
            guard let rows = groups[key], let first = rows.first else { return nil }
            return ShopAnswer.Shelf(id: key, shop: first.price.shop, listings: rows.count,
                                    currencies: Set(rows.map(\.displayCurrency)).sorted(), cheapest: cheapest(rows))
        }
    }

    /// What a better Glenn’s Goods adds, counted from the shop level each offer needs.
    static func levels(_ listings: [Self], copy: AdviceLanguage = .tool) -> [String] {
        let glenn = listings.compactMap { row -> (level: Int, row: Self)? in
            guard row.shelf.hasPrefix("glenn-"), let level = row.price.level else { return nil }
            return (level, row)
        }
        let higher = Set(glenn.map { $0.level }.filter { $0 > 1 }).sorted()
        guard !higher.isEmpty else { return [] }
        let opensAt = Dictionary(glenn.map { ($0.row.shelf, $0.level) }, uniquingKeysWith: min)
        var lines = [copy.core("What a higher shop level adds")]
        for level in higher {
            let added = glenn.filter { $0.level == level }.map { $0.row }
            let shelves = Dictionary(grouping: added, by: \.price.shop).map { (count: $0.value.count, shop: $0.key) }
                .sorted { (-$0.count, $0.shop) < (-$1.count, $1.shop) }
            let breakdown = copy.names(shelves.map { "\($0.shop) \($0.count)" })
            lines.append(copy.coreCount("Shop level %2$@ · %1$lld more items · %3$@", added.count, level, breakdown, one: "Shop level %2$@ · %1$lld more item · %3$@"))
            let fresh = Set(added.filter { opensAt[$0.shelf] == level }.map(\.price.shop)).sorted()
            if !fresh.isEmpty { lines.append(copy.core("  New shelves · %@", copy.names(fresh))) }
        }
        lines.append(copy.core("Several shelves also show more items a day at a higher level. No table gives the cost of a level or how to reach it. Ask what the upgrade screen in game says. https://miracleparade.com/guides/glenns-goods"))
        return lines
    }

    /// One row per currency, leaving out free starter offers.
    static func cheapest(_ listings: [Self]) -> [ShopAnswer.Lowest] {
        Set(listings.map { $0.price.currency }).sorted().compactMap { currency in
            let offers = listings.filter { $0.price.currency == currency && $0.price.amount > 0 }
            guard let lowest = offers.min(by: { ($0.price.amount, $0.name) < ($1.price.amount, $1.name) }) else { return nil }
            return ShopAnswer.Lowest(name: lowest.name, amount: lowest.price.amount, currency: lowest.displayCurrency,
                                     conditional: lowest.conditional)
        }
    }
}

/// One answer from the public shop table, as rows. The shop screen draws these rows and Sprout says `text`,
/// so the two never disagree.
public struct ShopAnswer: Sendable {
    /// One sale as the table lists it. Stock, unlocks and today's shelf are only known in game.
    public struct Offer: Sendable, Identifiable {
        public let id: String
        public let name: String
        public let itemID: String?
        public let shelf: String
        public let price: FurniturePrice
        /// A temporary or free introductory offer.
        public let conditional: Bool
        let line: String

        func line(copy: AdviceLanguage, names: GameNames?) -> String {
            guard copy.usesLocalizedProse else { return line }
            return "\(names?.playerName(itemID, fallback: name) ?? name) · \(shelf) · \(price.presentation(copy: copy))"
        }
    }

    /// The lowest priced listing in one currency.
    public struct Lowest: Sendable, Identifiable {
        public let name: String
        public let amount: Int
        public let currency: String
        public let conditional: Bool
        public var id: String { currency }

        func line(copy: AdviceLanguage) -> String { copy.core("Cheapest · %@ · %@ %@", name, amount, currency) + (conditional ? copy.core(" · temporary") : "") }
    }

    public struct Shelf: Sendable, Identifiable {
        /// The shelf ID that opens its prices.
        public let id: String
        public let shop: String
        public let listings: Int
        public let currencies: [String]
        public let cheapest: [Lowest]

        func lines(copy: AdviceLanguage) -> [String] {
            [copy.coreCount("%2$@ [%3$@] · %1$lld listings · %4$@", listings, shop, id, copy.names(currencies), one: "%2$@ [%3$@] · %1$lld listing · %4$@")] + cheapest.map { $0.line(copy: copy) }
        }
    }

    /// The amount each offer was compared with. A saved count carries its date and where it came from.
    public struct Budget: Sendable {
        public let amount: Int
        public let currency: String
        public let savedAt: Date?
        public let savedSource: String?

        public func savedSource(copy: AdviceLanguage) -> String? { savedSource.map { copy.core($0) } }

        func line(copy: AdviceLanguage) -> String {
            guard let savedAt, let savedSource else { return copy.core("Your budget · %@ %@", amount, currency) }
            return copy.core("Saved on this planet · %@ %@ · %@ · %@. Check the current balance in game.", amount, currency, copy.stamp(savedAt), copy.core(savedSource))
        }
    }

    /// One of several items that share a name. `itemID` picks it where the table gives one.
    public struct Choice: Sendable, Identifiable {
        public let name: String
        public let itemID: String?
        public var id: String { itemID ?? name }

        var label: String { itemID.map { "\(name) [\($0)]" } ?? name }
    }

    /// Why a named item has no listing.
    public enum Missing: Sendable {
        /// The chosen shop does not list it. Another one may.
        case otherShop
        /// The item exists, but no published shop lists it.
        case unsold(name: String, id: String)
        /// No item has exactly this name. These are close.
        case similar([String])
        case unknownName
        /// The name list could not be read.
        case unchecked

        func text(for item: String, copy: AdviceLanguage) -> String {
            switch self {
            case .otherShop: return copy.core("This shop does not list %@. Search again without a shop.", item)
            case .unsold(let name, let id):
                return copy.core("%@ [%@] exists, but no published shop lists it. ", name, id)
                    + copy.core("Look for where it comes from with search_game_guides. If the guides do not say, it is unknown.")
            case .similar(let names): return copy.core("No item is called exactly %@. Is it one of these? %@", item, copy.names(names))
            case .unknownName:
                return copy.core("No published item is called %@. Say that first, and ask which item the player means. ", item)
                    + copy.core("Do not suggest shops, events or drops for it.")
            case .unchecked: return copy.core("No matching public listing. Try a shop or shelf name.")
            }
        }
    }

    public enum Kind: Sendable {
        /// Several items share the name.
        case chooseItem([Choice])
        /// A budget only compares offers in one currency.
        case chooseCurrency([String])
        case noListing
        case missingItem(String, Missing)
        /// No count of this currency is saved for the open planet.
        case noBalance(currency: String)
        /// The saved count is dated in the future or waits for a recount.
        case staleBalance(currency: String, date: String)
        case shelves([Shelf])
        case offers
    }

    static let source = "Miracle Parade · https://miracleparade.com/data/shops"
    public static let giftariumMissing = "The Giftarium and its Omni-Voucher prices could not be read. They are missing here, not empty."
    public static let caution = "Check today’s stock, unlocks and purchase limits in game. Each price is for one item."
    public static func giftariumMissing(copy: AdviceLanguage) -> String { copy.core(giftariumMissing) }
    public static func caution(copy: AdviceLanguage) -> String { copy.core(caution) }

    public let kind: Kind
    public let budget: Budget?
    /// Every currency the matching listings ask for, before a budget narrows them.
    public let currencies: [String]
    /// Offers matching the question before paging.
    public let matching: Int
    /// The cheapest standing offer per currency, when the first page spans more than one.
    public let cheapest: [Lowest]
    public let standing: [Offer]
    public let conditional: [Offer]
    public let nextOffset: Int?
    /// Set when a saved copy of a table answered instead of the source.
    public let notice: String?
    let savedReference: Date?
    /// What a higher Glenn’s Goods level adds to the shelves in this answer.
    public let shopLevels: [String]
    var displayShopLevels: [String] = []
    public func shopLevels(copy: AdviceLanguage) -> [String] {
        copy.usesLocalizedProse ? displayShopLevels : shopLevels
    }
    /// The Giftarium keeps its prices in a second table, which can fail on its own.
    public internal(set) var giftariumRead = true

    private func sources(copy: AdviceLanguage) -> String {
        Self.source + "\n" + (giftariumRead ? "Giftarium · https://miracleparade.com/data/neighbor-services" : copy.core("The Giftarium and its Omni-Voucher prices could not be read. They are missing here, not empty."))
    }

    init(_ kind: Kind, budget: Budget? = nil, currencies: [String] = [], matching: Int = 0, cheapest: [Lowest] = [],
         standing: [Offer] = [], conditional: [Offer] = [], nextOffset: Int? = nil, notice: String? = nil,
         savedReference: Date? = nil, shopLevels: [String] = []) {
        self.kind = kind
        self.budget = budget
        self.currencies = currencies
        self.matching = matching
        self.cheapest = cheapest
        self.standing = standing
        self.conditional = conditional
        self.nextOffset = nextOffset
        self.notice = notice
        self.savedReference = savedReference
        self.shopLevels = shopLevels
    }

    public var text: String { text(copy: .tool) }

    public func notice(copy: AdviceLanguage) -> String? {
        copy.usesLocalizedProse
            ? savedReference.map { copy.core("Shops · Saved reference from %@. Check prices and stock in game.", copy.stamp($0)) }
            : notice
    }

    public func text(copy: AdviceLanguage, names: GameNames? = nil) -> String {
        let visibleNotice = notice(copy: copy)
        switch kind {
        case .chooseItem(let choices):
            return copy.core("Which item do you mean? %@", copy.names(choices.map(\.label)))
        case .chooseCurrency(let currencies):
            return copy.core("Which currency? %@", copy.names(currencies)) + "\n" + sources(copy: copy)
        case .noListing:
            return copy.core("No matching public listing. Try a shop or shelf name.\n") + sources(copy: copy)
        case .missingItem(let item, let missing):
            return missing.text(for: item, copy: copy) + "\n" + sources(copy: copy)
        case .noBalance(let currency):
            return copy.core("No confirmed %@ balance for this planet. Give an amount or check the backpack.\n", currency) + sources(copy: copy)
        case .staleBalance(let currency, let date):
            let stamp = copy.usesLocalizedProse ? PlanetReading.instant(date).map(copy.stamp) ?? date : date
            return copy.core("Check the %@ count dated %@ before shopping.\n", currency, stamp) + sources(copy: copy)
        case .shelves(let shelves):
            var lines = [sources(copy: copy), copy.core(Self.caution)]
            if let visibleNotice { lines.append(visibleNotice) }
            lines += shelves.flatMap { $0.lines(copy: copy) }
            lines += shopLevels(copy: copy)
            lines.append(copy.core("Use a shelf ID as shop to see its prices."))
            return lines.joined(separator: "\n")
        case .offers:
            var lines = [sources(copy: copy), copy.core(Self.caution)]
            if let visibleNotice { lines.append(visibleNotice) }
            if let budget {
                lines += [budget.line(copy: copy), copy.core("Each offer is compared separately.")]
                if matching == 0 { lines.append(copy.core("No matching offers within that amount.")) }
            }
            lines.append(copy.core("%@ matching offers", matching))
            if !cheapest.isEmpty {
                lines += cheapest.map { $0.line(copy: copy) }
                lines.append(copy.core("Pass one currency to see what it buys, cheapest first."))
            }
            lines += standing.map { $0.line(copy: copy, names: names) }
            if !conditional.isEmpty {
                lines.append(copy.core("Temporary or introductory offers · check conditions in game"))
                lines += conditional.map { $0.line(copy: copy, names: names) }
            }
            if standing.isEmpty && conditional.isEmpty && matching > 0 { lines.append(copy.core("No further offers.")) }
            if let nextOffset { lines.append(copy.core("Next offset · %@", nextOffset)) }
            return lines.joined(separator: "\n")
        }
    }
}

extension CatalogueReader {
    /// Tell an item no published shop lists from a name the catalogue does not know. The name is compared on the phone.
    private func unlisted(_ item: String, language: String) async throws -> ShopAnswer.Missing {
        let index: [(row: IndexName, english: IndexName?)]
        do { index = try await nameIndex(language: language) } catch {
            try Task.checkCancellation()
            return .unchecked
        }
        let key = RecipeGuide.catalogueNameKey(item)
        func names(_ entry: (row: IndexName, english: IndexName?)) -> [String] {
            [entry.row.displayName, entry.english?.displayName].compactMap { $0 }
        }
        if let entry = index.first(where: { $0.row.id == item || names($0).map(RecipeGuide.catalogueNameKey).contains(key) }) {
            return .unsold(name: names(entry).first ?? item, id: entry.row.id)
        }
        let words = key.split(separator: " ")
        let close = key.count > 2 ? index.compactMap { entry -> String? in
            let own = entry.row.displayName, other = entry.english?.displayName
            return words.allSatisfy { GameNames.finds(String($0), in: [own], aliases: [other]) } ? own ?? other : nil
        } : []
        if !close.isEmpty {
            return .similar(Array(close.sorted { ($0.count, $0) < ($1.count, $1) }.prefix(3)))
        }
        return .unknownName
    }

    /// Compare independent offers on the phone. Only the two fixed public tables can leave the device.
    public func shopReport(shop: String?, item: String?, kind: String?, currency: String?, budget: Int?,
                           affordable: Bool, plan: PlayGoals?, limit: Int, offset: Int, language: String = "eng", at now: Date = .now) async throws -> String {
        try await shopAnswer(shop: shop, item: item, kind: kind, currency: currency, budget: budget, affordable: affordable,
                             plan: plan, limit: limit, offset: offset, language: language, at: now).text
    }

    /// The same comparison as rows, for the shop screen.
    public func shopAnswer(shop: String?, item: String?, kind: String?, currency: String?, budget: Int?,
                           affordable: Bool, plan: PlayGoals?, limit: Int, offset: Int, language: String = "eng", at now: Date = .now) async throws -> ShopAnswer {
        guard (1...50).contains(limit), offset >= 0, budget.map({ $0 >= 0 }) != false else { throw Failure.invalidQuery }
        let listings = try await shopListings(language: language)
        var answer = try await compare(listings.rows, saved: listings.dates, shop: shop, item: item, kind: kind, currency: currency,
                                       budget: budget, affordable: affordable, plan: plan, limit: limit, offset: offset, language: language, at: now)
        answer.giftariumRead = listings.giftariumRead
        return answer
    }

    func shopListings(language: String) async throws -> (rows: [ShopListing], dates: [Date?], giftariumRead: Bool) {
        let (table, tableDate) = try await wholeTable(CatalogueValue.self, path: "datasets/shops", route: "datasets", language: language)
        let listed = ShopListing.read(table, language: language)
        guard !listed.isEmpty else { throw Failure.unavailable }
        do {
            let (services, date) = try await wholeTable(CatalogueValue.self, path: "datasets/neighbor-services", route: "datasets", language: language)
            let vouchers = ShopListing.readGiftarium(services, language: language)
            return (listed + vouchers, [tableDate, date], !vouchers.isEmpty)
        } catch { try Task.checkCancellation() }
        return (listed, [tableDate], false)
    }

    private func compare(_ listed: [ShopListing], saved dates: [Date?], shop: String?, item: String?, kind: String?, currency: String?,
                         budget: Int?, affordable: Bool, plan: PlayGoals?, limit: Int, offset: Int, language: String,
                         at now: Date) async throws -> ShopAnswer {
        var rows = listed
        var saved = dates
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
                if let typed = try? await offers(rows, ofKind: item, language: language) {
                    named = typed.rows
                    saved.append(typed.savedAt)
                }
                try Task.checkCancellation()
            }
            rows = named
            itemListed = !named.isEmpty
            if !exact.isEmpty && Set(rows.map { $0.id ?? $0.english }).count > 1 {
                let choices = rows.map { ShopAnswer.Choice(name: $0.name, itemID: $0.id) }
                let byLabel = Dictionary(choices.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
                return ShopAnswer(.chooseItem(byLabel.keys.sorted().compactMap { byLabel[$0] }))
            }
        }
        if let kind {
            let typed = try await offers(rows, ofKind: kind, language: language)
            rows = typed.rows
            saved.append(typed.savedAt)
        }
        if let currency {
            rows = rows.filter { [$0.price.currency, $0.displayCurrency].map(ShopListing.currencyKey).contains(ShopListing.currencyKey(currency)) }
        }
        guard !rows.isEmpty else {
            // An item filtered out by type or currency is on a shelf, so its name is fine.
            guard let item, !itemListed else { return ShopAnswer(.noListing) }
            if shop != nil { return ShopAnswer(.missingItem(item, .otherShop)) }
            return ShopAnswer(.missingItem(item, try await unlisted(item, language: language)))
        }
        let asked = Set(rows.map(\.displayCurrency)).sorted()
        var compared: ShopAnswer.Budget?
        if affordable || budget != nil {
            let currencies = Set(rows.map { $0.price.currency }).sorted()
            guard currencies.count == 1, let unit = currencies.first else {
                return ShopAnswer(.chooseCurrency(asked), currencies: asked)
            }
            let display = rows.first { $0.displayCurrency != unit }?.displayCurrency ?? unit
            let amount: Int
            if let budget {
                amount = budget
                compared = .init(amount: amount, currency: display, savedAt: nil, savedSource: nil)
            } else {
                guard let plan else { return ShopAnswer(.noBalance(currency: display)) }
                let (count, currencyDate) = try await savedBalance(unit, in: plan, language: language)
                saved.append(currencyDate)
                guard let stack = count else { return ShopAnswer(.noBalance(currency: display)) }
                guard stack.observedAt <= now, !plan.needsRecount(stack, ingredientID: stack.itemID) else {
                    return ShopAnswer(.staleBalance(currency: display, date: stack.observedAt.ISO8601Format()))
                }
                amount = stack.quantity
                compared = .init(amount: amount, currency: display, savedAt: stack.observedAt, savedSource: stack.sourceLabel)
            }
            rows = rows.filter { $0.price.amount <= amount }
        } else if item == nil, kind == nil, Set(rows.map(\.shelf)).count > 1 {
            var shelves = ShopAnswer(.shelves(ShopListing.shelfRows(rows)), currencies: asked, notice: Self.shopNotice(saved),
                              savedReference: saved.compactMap { $0 }.min(),
                              shopLevels: ShopListing.levels(rows))
            shelves.displayShopLevels = ShopListing.levels(rows, copy: .player)
            return shelves
        }
        rows.sort {
            ($0.conditional ? 1 : 0, $0.price.currency, $0.price.amount, $0.name, $0.shelf)
                < ($1.conditional ? 1 : 0, $1.price.currency, $1.price.amount, $1.name, $1.shelf)
        }
        let page = Array(rows.enumerated().dropFirst(offset).prefix(limit)).map { index, row in
            ShopAnswer.Offer(id: "\(index)·\(row.shelf)·\(row.id ?? row.name)", name: row.name, itemID: row.id, shelf: row.shelf,
                             price: row.price, conditional: row.conditional, line: row.line)
        }
        // Rows sort by currency, so the first page alone can hide everything sold for another one.
        let cheapest = ShopListing.cheapest(rows.filter { !$0.conditional })
        return ShopAnswer(.offers, budget: compared, currencies: asked, matching: rows.count,
                          cheapest: offset == 0 && cheapest.count > 1 ? cheapest : [],
                          standing: page.filter { !$0.conditional }, conditional: page.filter(\.conditional),
                          nextOffset: offset + page.count < rows.count ? offset + page.count : nil,
                          notice: Self.shopNotice(saved), savedReference: saved.compactMap { $0 }.min())
    }

    private static func shopNotice(_ dates: [Date?]) -> String? {
        savedNotice("Shops", dates: dates, check: "Check prices and stock in game.")
    }

    /// Prefer the catalogue’s own item type. A name holds it only sometimes.
    private func offers(_ rows: [ShopListing], ofKind said: String, language: String) async throws -> (rows: [ShopListing], savedAt: Date?) {
        let kind = ItemKind.nameWord(said)
        let named = rows.filter { $0.matchesKind(kind) }
        guard !ShopListing.broadKinds.contains(RecipeGuide.catalogueNameKey(kind)) else { return (named, nil) }
        let clothes = (exact: ItemKind.clothes(kind), wider: ItemKind.widerClothes(kind))
        let isClothing = clothes.exact != nil || clothes.wider != nil
        do {
            let path = isClothing ? "clothing" : "furniture"
            let (table, date) = try await wholeTable([CatalogueValue].self, path: path, route: path, language: language)
            var types: [String: [String]] = [:]
            for piece in table {
                guard let id = piece["id"]?.string else { continue }
                types[id] = isClothing ? [piece["category"]?.string].compactMap { $0 } : ItemKind.labels(piece, language: language)
            }
            func offers(ofType word: String) -> [ShopListing] {
                rows.filter { row in (row.id.flatMap { types[$0] } ?? []).contains { ItemKind.isType(word, $0) } }
            }
            let typed = offers(ofType: isClothing ? clothes.exact ?? kind : ItemKind.type(kind))
            if !typed.isEmpty { return (typed, date) }
            if named.isEmpty, let wider = clothes.wider ?? ItemKind.widerType(kind) { return (offers(ofType: wider), date) }
            return (named, date)
        } catch {
            try Task.checkCancellation()
            // Without the types, the shelf and item names still answer.
            guard !named.isEmpty else { throw error }
            return (named, nil)
        }
    }

    func savedBalance(_ currency: String, in plan: PlayGoals, language: String) async throws -> (BagCrop?, Date?) {
        let counts = plan.ingredientBag.filter { $0.itemID.hasPrefix("currency.") }
        guard !counts.isEmpty else { return (nil, nil) }
        let (table, date) = try await wholeTable([CatalogueValue].self, path: "currency", route: "currency", language: language)
        let keys = table.compactMap { row -> String? in
            guard let name = row["name"]?.label, ShopListing.currencyKey(name) == ShopListing.currencyKey(currency) else { return nil }
            return row["id"]?.string
        }
        guard keys.count == 1, let id = keys.first else { return (nil, date) }
        return (counts.first { $0.itemID == id }, date)
    }
}
