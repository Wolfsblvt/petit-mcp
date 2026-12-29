import Foundation

/// A shop row with its own currency. A rotating shelf is a possibility, even for a standing price.
public struct FurniturePrice: Sendable {
    public let shop, currency: String
    public internal(set) var displayCurrency: String? = nil
    public let amount: Int
    public let temporary: Bool
    public let restocks: String?
    var localizedRestocks: [String: String]? = nil
    public let level, limit: Int?

    /// The currency name in the player's game language where the table gives one.
    public var unit: String { displayCurrency ?? currency }

    /// What the table says about buying it: a temporary offer, the restock rhythm, the shop level and the purchase limit.
    public var terms: [String] {
        var terms: [String] = []
        if temporary { terms.append("temporary offer, check in game") }
        if let restocks { terms.append(restocks) }
        if let level, level > 1 { terms.append("Shop level \(level)") }
        if let limit, limit > 0 { terms.append("up to \(limit) per purchase") }
        return terms
    }

    public func terms(copy: AdviceLanguage) -> [String] {
        copy.usesLocalizedProse ? presentationTerms(copy: copy) : terms
    }

    private func presentationTerms(copy: AdviceLanguage) -> [String] {
        var terms: [String] = []
        if temporary { terms.append(copy.core("Temporary offer · check in game")) }
        if let schedule = schedule(copy: copy) { terms.append(schedule) }
        if let level, level > 1 { terms.append(copy.core("Shop level %@", level)) }
        if let limit, limit > 0 { terms.append(copy.core("Up to %@ per purchase", limit)) }
        return terms
    }

    /// The listed price for several pieces. Nil for one piece, or when the sum cannot be held.
    public func total(for quantity: Int) -> Int? {
        let total = amount.multipliedReportingOverflow(by: quantity)
        return quantity > 1 && !total.overflow ? total.partialValue : nil
    }

    func line(quantity: Int = 1, displayCurrency: String? = nil) -> String {
        let currency = displayCurrency ?? self.displayCurrency ?? self.currency
        var line = "\(shop) · \(amount) \(currency) each"
        if temporary { line += " · temporary offer, check in game" }
        if let total = total(for: quantity) { line += " · \(total) \(currency) for \(quantity)" }
        if let restocks { line += " · " + restocks }
        if let level, level > 1 { line += " · Shop level \(level)" }
        if let limit, limit > 0 { line += " · up to \(limit) per purchase" }
        return line
    }

    func presentation(copy: AdviceLanguage) -> String {
        let amount = self.amount.formatted(.number.locale(PlayerLanguage.locale))
        return ([copy.core("%@ %@ each", amount, unit)] + presentationTerms(copy: copy)).joined(separator: " · ")
    }

    func schedule(copy: AdviceLanguage) -> String? {
        guard let restocks else { return nil }
        guard copy.usesLocalizedProse else { return restocks }
        let code = GameLanguage.preferred([PlayerLanguage.identifier]).rawValue
        if let text = localizedRestocks?[code], !text.isEmpty { return copy.publishedTime(text) }
        let translated = copy.core(restocks)
        if translated != restocks { return translated }
        let time = copy.publishedTime(restocks)
        return time != restocks ? time : copy.core("Published shelf note (original wording): %@", restocks)
    }

    static func read(_ table: CatalogueValue, language: String = "eng") -> [String: [FurniturePrice]] {
        var prices: [String: [FurniturePrice]] = [:]
        for listing in ShopListing.read(table, language: language) {
            guard let id = listing.id, RecipeGuide.isFurnitureID(id), listing.price.amount > 0 else { continue }
            prices[id, default: []].append(listing.price)
        }
        return prices
    }
}

extension CatalogueValue {
    func localized(_ language: String) -> String? {
        self[language]?.label.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? label
    }

    func facts(_ labels: Set<String>, language: String) -> [String] {
        (self["extra"]?.array ?? []).compactMap { fact in
            guard let label = fact["label"]?.label, labels.contains(label) else { return nil }
            return fact["value"]?.localized(language)
        }
    }

    var label: String? {
        guard let text = (english ?? string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    var whole: Int? {
        if case .integer(let value) = self { return value }
        return nil
    }

    var dimension: Double? {
        switch self {
        case .integer(let n) where n > 0: return Double(n)
        case .number(let n) where n > 0 && n.isFinite: return n
        default: return nil
        }
    }

    func field(_ key: String) -> CatalogueValue? {
        self[key]?["value"] ?? self[key]
    }

    func tags(_ key: String) -> [String] {
        (field(key)?.array ?? []).compactMap { tag in
            guard let text = tag.string, let colon = text.firstIndex(of: ":") else { return nil }
            return String(text[text.index(after: colon)...])
        }
    }
}

/// The public facts shared by individual furniture queries and a decorating plan.
struct FurniturePiece: Sendable {
    let id, name, english, description, kind, place: String
    let displayTheme: String?
    /// The type in the game language, where it differs from `kind`.
    let displayKind: String?
    let theme: String?
    let colors, materials, sources: [String]
    let size: DecoratingGuide.Size?
    let leafType: String?
    let craftable: Bool
    /// The Giftarium has another name in most game languages, so read it from the English source.
    let giftarium: Bool
    let prices: [FurniturePrice]

    private static let roomKinds: Set<String> = ["Beds", "Cabinets", "Racks & Shelves", "Storage Containers", "Rugs",
        "Home Goods", "Hanging Decor", "Bathroom", "Home Appliances", "Kitchen Appliances", "Hanging Plants"]
    private static let gardenKinds: Set<String> = ["Street Decor", "Playground Decor", "Farm Decor", "Landscape Plants", "Paths & Bridges"]

    init?(_ row: CatalogueValue, prices: [String: [FurniturePrice]], language: String = "eng") {
        guard let id = row["id"]?.string, RecipeGuide.isFurnitureID(id) else { return nil }
        self.id = id
        name = row["name"]?.localized(language) ?? id
        english = row["name"]?.label ?? name
        description = row["description"]?.label ?? ""
        let types = ItemKind.labels(row, language: language)
        kind = types.first ?? ""
        displayKind = types.dropFirst().first
        theme = row.field("setTheme")?.label
        displayTheme = row.field("setTheme")?.localized(language)
        colors = row.tags("colors")
        materials = row.tags("materials")
        craftable = row["recipe"]?.object != nil
        self.prices = prices[id] ?? []
        let slot = row.field("slot")?.string
        leafType = row.field("leafType")?.string
        if slot == "furniture:interior-fixture" || Self.roomKinds.contains(kind) {
            place = "room"
        } else if slot == "furniture:outdoor-feature" || row["category"]?.string == "outdoor" || Self.gardenKinds.contains(kind) {
            place = "garden"
        } else {
            place = "either"
        }
        let footprint = row.field("footprint")?.object ?? row.field("size")?.object
        if let width = footprint?["w"]?.dimension, let depth = footprint?["h"]?.dimension {
            size = .init(width: width, depth: depth)
        } else {
            size = nil
        }
        let shown = (row.field("sources")?.array ?? []).compactMap { $0["label"] }
        var clues = shown.compactMap { $0.localized(language) }
        var published = shown.compactMap(\.label)
        for fact in row["extra"]?.array ?? [] {
            guard let label = fact["label"]?.label, ["How to get", "Obtained from"].contains(label),
                  let value = fact["value"]?.localized(language) else { continue }
            if let source = fact["value"]?.label { published.append(source) }
            if !clues.contains(value) { clues.append(value) }
        }
        sources = clues
        giftarium = published.contains { $0.localizedCaseInsensitiveContains("giftarium") }
    }

    func standingPrice(in currency: String? = nil) -> FurniturePrice? {
        prices.filter { !$0.temporary && (currency == nil || $0.currency == currency || $0.displayCurrency == currency) }.min { $0.amount < $1.amount }
    }
}

extension CatalogueReader {
    /// Only fixed public tables enter these requests. A missing shop table leaves the furniture usable.
    /// `savedAt` is the oldest saved copy used when the source could not be reached.
    func furnitureTable(language: String = "eng") async throws -> (pieces: [FurniturePiece], pricesAvailable: Bool, savedAt: Date?) {
        let (rows, date) = try await wholeTable([CatalogueValue].self, path: "furniture", route: "furniture", language: language)
        let shops = try await furnitureReference("shops", language: language)
        let prices = shops.map { FurniturePrice.read($0.table, language: language) } ?? [:]
        var seen = Set<String>()
        let pieces = rows.compactMap { FurniturePiece($0, prices: prices, language: language) }.filter { seen.insert($0.id).inserted }
        return (pieces, shops != nil, [date, shops?.savedAt].compactMap { $0 }.min())
    }

    func furnitureReference(_ key: String, language: String = "eng") async throws -> (table: CatalogueValue, savedAt: Date?)? {
        do {
            let (table, date) = try await wholeTable(CatalogueValue.self, path: "datasets/" + key, route: "datasets", language: language)
            return table["sections"]?.array == nil ? nil : (table, date)
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}
