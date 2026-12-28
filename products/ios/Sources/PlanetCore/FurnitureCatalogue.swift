import Foundation

/// A shop row with its own currency. A rotating shelf is a possibility, even for a standing price.
struct FurniturePrice: Sendable {
    let shop, currency: String
    let amount: Int
    let temporary: Bool
    let restocks: String?
    let level, limit: Int?

    func line(quantity: Int = 1) -> String {
        var line = "\(shop) · \(amount) \(currency) each"
        if temporary { line += " · temporary offer, check in game" }
        let total = amount.multipliedReportingOverflow(by: quantity)
        if quantity > 1, !total.overflow { line += " · \(total.partialValue) \(currency) for \(quantity)" }
        if let restocks { line += " · " + restocks }
        if let level, level > 1 { line += " · Shop level \(level)" }
        if let limit, limit > 0 { line += " · up to \(limit) per purchase" }
        return line
    }

    static func read(_ table: CatalogueValue) -> [String: [FurniturePrice]] {
        var prices: [String: [FurniturePrice]] = [:]
        for section in table["sections"]?.array ?? [] {
            let temporary = section["id"]?.string == "glenn-offers"
            let shop = section["title"]?.label ?? (temporary ? "Glenn’s Goods" : "Shop")
            for row in section["rows"]?.array ?? [] {
                guard let items = row["item"]?.array, items.count == 1, let id = items.first?["ref"]?.string,
                      RecipeGuide.isFurnitureID(id), case .integer(let amount) = row["price"], amount > 0,
                      let currency = row["currency"]?.label else { continue }
                let price = FurniturePrice(shop: shop, currency: currency, amount: amount, temporary: temporary,
                                           restocks: row["restocks"]?.label, level: row["level"]?.whole, limit: row["limit"]?.whole)
                prices[id, default: []].append(price)
            }
        }
        return prices
    }
}

private extension CatalogueValue {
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
    let id, name, description, kind, place: String
    let theme: String?
    let colors, materials, sources: [String]
    let size: DecoratingGuide.Size?
    let craftable: Bool
    let prices: [FurniturePrice]

    private static let roomKinds: Set<String> = ["Beds", "Cabinets", "Racks & Shelves", "Storage Containers", "Rugs",
        "Home Goods", "Hanging Decor", "Bathroom", "Home Appliances", "Kitchen Appliances", "Hanging Plants"]
    private static let gardenKinds: Set<String> = ["Street Decor", "Playground Decor", "Farm Decor", "Landscape Plants", "Paths & Bridges"]

    init?(_ row: CatalogueValue, prices: [String: [FurniturePrice]]) {
        guard let id = row["id"]?.string, RecipeGuide.isFurnitureID(id) else { return nil }
        self.id = id
        name = row["name"]?.label ?? id
        description = row["description"]?.label ?? ""
        kind = row["subCategory"]?.string ?? ""
        theme = row.field("setTheme")?.label
        colors = row.tags("colors")
        materials = row.tags("materials")
        craftable = row["recipe"]?.object != nil
        self.prices = prices[id] ?? []
        let slot = row.field("slot")?.string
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
        var clues = (row.field("sources")?.array ?? []).compactMap { $0["label"]?.label }
        for fact in row["extra"]?.array ?? [] {
            guard let label = fact["label"]?.label, ["How to get", "Obtained from"].contains(label),
                  let value = fact["value"]?.label, !clues.contains(value) else { continue }
            clues.append(value)
        }
        sources = clues
    }

    func standingPrice(in currency: String? = nil) -> FurniturePrice? {
        prices.filter { !$0.temporary && (currency == nil || $0.currency == currency) }.min { $0.amount < $1.amount }
    }
}

extension CatalogueReader {
    /// Only fixed public tables enter these requests. A missing shop table leaves the furniture usable.
    func furnitureTable() async throws -> (pieces: [FurniturePiece], pricesAvailable: Bool) {
        let rows = try await read([CatalogueValue].self, path: "furniture", route: "furniture", params: [])
        let shops = try await furnitureReference("shops")
        let prices = shops.map(FurniturePrice.read) ?? [:]
        var seen = Set<String>()
        let pieces = rows.compactMap { FurniturePiece($0, prices: prices) }.filter { seen.insert($0.id).inserted }
        return (pieces, shops != nil)
    }

    func furnitureReference(_ key: String) async throws -> CatalogueValue? {
        do {
            let table = try await read(CatalogueValue.self, path: "datasets/" + key, route: "datasets", params: [])
            return table["sections"]?.array == nil ? nil : table
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}
