import Foundation

/// One dated home crop display. Starmigo does not attach a planet ID to this reading.
public struct HomeShopReading: Codable, Equatable, Sendable {
    public enum BoardKind: String, Codable, Hashable, Sendable {
        case crops, seeds

        public var title: String { self == .crops ? "Crop board" : "Seed board" }
    }

    public struct Bid: Codable, Equatable, Sendable {
        public let itemID: String?
        public let name: String?
        public let unitPrice: Int?
        public var label: String { name ?? itemID.map { "Item " + $0 } ?? "Unnamed crop" }
    }

    public let observedAt: Date
    public let endsAt: Date?
    public let bids: [Bid]
    public internal(set) var board: CropBoard?
    public internal(set) var seedBoard: SeedBoard?
    /// A requested board that Starmigo did not return. An empty board still has an observation.
    public internal(set) var unavailableBoards: [BoardKind]?
    // Older single-display journals decode with no history.
    var otherPrices: [HomePrices]?
    var shelves: [ShopShelf]?

    public func price(for bid: Bid, units: Int? = nil, language: AdviceLanguage = .tool) -> String {
        guard let value = bid.unitPrice else { return language.core("Price unknown") }
        if let id = bid.itemID, bids.contains(where: { $0.itemID == id && $0.unitPrice != bid.unitPrice }) {
            return language.core("Conflicting or incomplete bids")
        }
        let price = language.core("%@ Dough per unit", value)
        guard let units, units > 0 else { return price }
        let (total, overflow) = value.multipliedReportingOverflow(by: units)
        return overflow ? price + language.core(" · total outside supported range") : price + language.core(" · %@ Dough for %@", total, units)
    }

    public func period(at now: Date, language: AdviceLanguage = .tool) -> String {
        guard observedAt <= now, let endsAt else { return language.core("Price period unknown") }
        return endsAt <= now ? language.core("Price period ended") : language.core("Within recorded price period")
    }

    /// Returns a future reminder instant within the price period observed by Starmigo.
    public func reminderDate(minutesBeforeEnd minutes: Int, at now: Date) -> Date? {
        guard observedAt <= now, let endsAt, minutes > 0 else { return nil }
        let date = endsAt.addingTimeInterval(-Double(minutes) * 60)
        return date > now ? date : nil
    }

    public func report(at now: Date = Date(), units: Int? = nil, names: GameNames = .init()) -> String {
        var lines = ["Starmigo home shop · " + observedAt.ISO8601Format(), period(at: now)]
        if let endsAt { lines.append("Period ends: " + endsAt.ISO8601Format()) }
        lines.append(board?.coverage ?? "No crop board from the same visit is attached.")
        for board in unavailableBoards ?? [] { lines.append(board.title + " was unavailable during this read.") }
        if bids.isEmpty { lines.append("No crops were listed in this display.") }
        for bid in bids {
            let id = bid.itemID.map { " [\($0)]" } ?? ""
            lines.append("\(names.bid(bid))\(id): \(price(for: bid, units: units))")
            if let comparison = boardComparison(for: bid, units: units, at: now) { lines.append(comparison) }
        }
        for crop in boardOnlyCrops {
            lines.append("Board only · \(names.bid(crop)) [\(crop.itemID ?? "")] · no home bid listed")
            if let comparison = boardComparison(for: crop, units: units, at: now) { lines.append(comparison) }
        }
        lines.append("This shop display has no planet identifier.")
        return lines.joined(separator: "\n")
    }
}

/// Keeps the home shop display selected from Files or reviewed on the official page.
public actor HomeShopJournal {
    public static let deviceRefreshGrantKey = "starmigoForegroundRefreshGrant"
    public static let device = HomeShopJournal(file: URL.applicationSupportDirectory
        .appendingPathComponent("PlanetJournal", isDirectory: true).appendingPathComponent("home-shop.json"),
        automaticRefreshGrantKey: deviceRefreshGrantKey)
    public enum ImportError: Error { case unsupportedPacket, noCropDisplay, conflictingReadings }
    private let file: URL
    private let automaticRefreshGrantKey: String?
    public init(file: URL, automaticRefreshGrantKey: String? = nil) {
        self.file = file
        self.automaticRefreshGrantKey = automaticRefreshGrantKey
    }

    public func read() throws -> HomeShopReading? {
        do { return try JSONDecoder().decode(HomeShopReading.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    public func importFile(_ url: URL) throws -> HomeShopReading {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try importReading(Data(contentsOf: url))
    }

    public func importReading(_ data: Data) throws -> HomeShopReading {
        let saved = try save(Self.latestDisplay(in: data))
        revokeAutomaticRefresh()
        return saved
    }

    /// Replace the saved display only after a player selects a file or confirms a live reading.
    @discardableResult
    public func save(_ reading: HomeShopReading) throws -> HomeShopReading {
        var selected = reading
        let previous = try read()
        var prices = previous?.otherPrices ?? []
        if let previous { prices.append(HomePrices(previous)) }
        prices.append(contentsOf: reading.otherPrices ?? [])
        selected.otherPrices = try Self.history(prices, excluding: reading.observedAt)
        selected.shelves = try ShopShelf.merged((previous?.shelves ?? []) + (reading.shelves ?? []))
        try write(selected)
        return selected
    }

    /// Only advance the display that authorized the check. A concurrent review or removal wins.
    public func saveAutomatic(_ newer: HomeShopReading, replacing previous: HomeShopReading,
                              grant: String, allowed: @Sendable () -> Bool = { true }) throws -> HomeShopReading? {
        try Task.checkCancellation()
        guard let automaticRefreshGrantKey, UserDefaults.standard.string(forKey: automaticRefreshGrantKey) == grant,
              newer.observedAt > previous.observedAt, try read() == previous, allowed() else { return nil }
        return try save(newer)
    }

    private func revokeAutomaticRefresh() {
        if let automaticRefreshGrantKey { UserDefaults.standard.removeObject(forKey: automaticRefreshGrantKey) }
    }

    /// Only clear the version shown when the player confirmed the change.
    public func clearHistory(of reading: HomeShopReading, keepSelected: Bool) throws -> HomeShopReading? {
        guard try read() == reading else { throw ImportError.conflictingReadings }
        guard keepSelected else {
            try FileManager.default.removeItem(at: file)
            revokeAutomaticRefresh()
            return nil
        }
        var selected = reading
        selected.otherPrices = nil
        selected.shelves = try ShopShelf.merged((reading.shelves ?? []).filter { $0.observedAt == reading.observedAt })
        try write(selected)
        return selected
    }

    private func write(_ reading: HomeShopReading) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(reading).write(to: file, options: .atomic)
    }

    private static func history(_ prices: [HomePrices], excluding date: Date) throws -> [HomePrices]? {
        var unique: [Date: HomePrices] = [:]
        for price in prices where price.observedAt != date {
            if let existing = unique[price.observedAt], existing != price { throw ImportError.conflictingReadings }
            unique[price.observedAt] = price
        }
        return unique.isEmpty ? nil : unique.values.sorted { $0.observedAt < $1.observedAt }
    }

    /// Decode the most recent readable shop in a collector export without saving it.
    public static func latestDisplay(in data: Data) throws -> HomeShopReading {
        let packet = try JSONDecoder().decode(Packet.self, from: data)
        guard (1...4).contains(where: { packet.format == "petit-readings-v\($0)" }) else { throw ImportError.unsupportedPacket }
        var observations = packet.home_price_history ?? []
        if let shop = packet.markets?.shop { observations.append(shop) }
        let displays = try observations.compactMap { try $0.display() }
        guard var latest = displays.max(by: { $0.observedAt < $1.observedAt }) else { throw ImportError.noCropDisplay }
        guard displays.allSatisfy({ $0.observedAt != latest.observedAt || $0 == latest }) else { throw ImportError.conflictingReadings }
        if let shop = packet.markets?.shop, try shop.display() == latest,
           let visit = shop.visit, !visit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let board = packet.markets?.crop_list, board.visit == visit { latest.board = board.display() }
            if let seeds = packet.markets?.seed_list, seeds.visit == visit { latest.seedBoard = seeds.seedDisplay() }
        }
        latest.otherPrices = try history(displays.map(HomePrices.init), excluding: latest.observedAt)
        var shelves = try (packet.home_stock_history ?? []).map { try $0.reading() }
        if let shop = packet.markets?.shop, shop.source == "Starmigo", shop.kind == "shop",
           let date = PlanetReading.instant(shop.observed_at) {
            shelves += ShopShelf.readings(at: date, seeds: shop.facts.seeds, goods: shop.facts.goods,
                                          seedEnd: shop.facts.seed_refresh_end_unix?.deadline,
                                          goodsEnd: shop.facts.goods_refresh_end_unix?.deadline)
        }
        latest.shelves = try ShopShelf.merged(shelves)
        return latest
    }
}

private struct Packet: Decodable {
    struct Markets: Decodable {
        let shop: Shop?
        let crop_list: BoardPacket?
        let seed_list: BoardPacket?

        private enum CodingKeys: String, CodingKey { case shop, crop_list, seed_list }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            shop = try values.decodeIfPresent(Shop.self, forKey: .shop)
            // An unreadable optional board must leave a usable home display available.
            crop_list = try? values.decode(BoardPacket.self, forKey: .crop_list)
            seed_list = try? values.decode(BoardPacket.self, forKey: .seed_list)
        }
    }
    let format: String
    let markets: Markets?
    let home_price_history: [Shop]?
    let home_stock_history: [ShelfPacket]?
}

private struct ShelfPacket: Decodable {
    let section: ShopShelf.Section
    let observed_at: String
    let items: [ShopShelf.Item]

    func reading() throws -> ShopShelf {
        guard let date = PlanetReading.instant(observed_at) else { throw HomeShopJournal.ImportError.unsupportedPacket }
        return ShopShelf(section: section, observedAt: date, items: items)
    }
}

private struct BoardPacket: Decodable {
    struct Facts: Decodable {
        let entries: [Entry]?
        let board_refresh_end_unix: Shop.Identifier?
        let filterItemID: String?

        private enum CodingKeys: String, CodingKey { case entries, board_refresh_end_unix, filter_item_id }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            entries = try values.decodeIfPresent([Entry].self, forKey: .entries)
            board_refresh_end_unix = try values.decodeIfPresent(Shop.Identifier.self, forKey: .board_refresh_end_unix)
            let filter = (try? values.decode(Shop.Identifier.self, forKey: .filter_item_id))?.text
            filterItemID = filter.flatMap { value in
                value.range(of: #"\A[0-9]*[1-9][0-9]*\z"#, options: .regularExpression) == nil ? nil : value
            }
        }
    }
    struct Entry: Decodable {
        let id: Shop.Identifier?
        let name: String?
        let unit_price: Int?
        let stale_period: Bool?
        let visit_code: String?
    }
    let source: String
    let kind: String
    let visit: String?
    let observed_at: String
    let facts: Facts

    private func listings<T>(_ rows: [Entry], make: (String, String, String?, Int?) -> T) -> [T] {
        rows.compactMap { row in
            guard row.stale_period == false,
                  let id = row.id?.text.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
                  let code = row.visit_code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else { return nil }
            return make(id, code, row.name?.trimmingCharacters(in: .whitespacesAndNewlines), row.unit_price)
        }
    }

    func display() -> CropBoard? {
        guard source == "Starmigo", kind == "crop_list", let observed = PlanetReading.instant(observed_at),
              let entries = facts.entries else { return nil }
        let offers = listings(entries) { id, code, name, price in
            CropBoard.Offer(itemID: id, code: code, unitPrice: price.flatMap { $0 >= 0 ? $0 : nil }, name: name)
        }
        return CropBoard(observedAt: observed, rowsSeen: entries.count, offers: offers,
                         endsAt: facts.board_refresh_end_unix?.deadline, filterItemID: facts.filterItemID)
    }

    func seedDisplay() -> SeedBoard? {
        guard source == "Starmigo", kind == "seed_list", let observed = PlanetReading.instant(observed_at),
              let entries = facts.entries else { return nil }
        let offers = listings(entries) { id, code, name, _ in
            SeedBoard.Listing(itemID: id, code: code, name: name)
        }
        return SeedBoard(observedAt: observed, rowsSeen: entries.count, offers: offers,
                         endsAt: facts.board_refresh_end_unix?.deadline, filterItemID: facts.filterItemID)
    }
}

private struct Shop: Decodable {
    struct Facts: Decodable {
        let crops: [Crop]?
        let seeds: [ShopShelf.Item]?
        let goods: [ShopShelf.Item]?
        let crop_refresh_end_unix: Identifier?
        let seed_refresh_end_unix: Identifier?
        let goods_refresh_end_unix: Identifier?
    }
    struct Crop: Decodable { let id: Identifier?; let name: String?; let unit_price: Int? }
    struct Identifier: Decodable {
        let text: String
        var deadline: Date? {
            guard let seconds = Int(text), (1...253402300799).contains(seconds) else { return nil }
            return Date(timeIntervalSince1970: Double(seconds))
        }
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Int.self) { text = String(number) }
            else { text = try value.decode(String.self) }
        }
    }
    let source: String
    let visit: String?
    let kind: String
    let observed_at: String
    let facts: Facts

    func display() throws -> HomeShopReading? {
        guard source == "Starmigo", kind == "shop", let crops = facts.crops else { return nil }
        guard let date = PlanetReading.instant(observed_at) else { throw HomeShopJournal.ImportError.unsupportedPacket }
        let deadline = facts.crop_refresh_end_unix?.deadline
        let bids = crops.map { crop in
            HomeShopReading.Bid(itemID: crop.id?.text, name: crop.name, unitPrice: crop.unit_price.flatMap { $0 >= 0 ? $0 : nil })
        }
        return HomeShopReading(observedAt: date, endsAt: deadline, bids: bids)
    }
}
