import Foundation

/// One dated home crop display. Starmigo does not attach a planet ID to this reading.
public struct HomeShopReading: Codable, Equatable, Sendable {
    public struct Bid: Codable, Equatable, Sendable {
        public let itemID: String?
        public let name: String?
        public let unitPrice: Int?
        public var label: String { name ?? itemID.map { "Item " + $0 } ?? "Unnamed crop" }
    }

    public let observedAt: Date
    public let endsAt: Date?
    public let bids: [Bid]

    public func price(for bid: Bid, units: Int? = nil) -> String {
        guard let value = bid.unitPrice else { return "Price unknown" }
        if let id = bid.itemID, bids.contains(where: { $0.itemID == id && $0.unitPrice != bid.unitPrice }) {
            return "Conflicting or incomplete bids"
        }
        let price = "\(value) Dough per unit"
        guard let units, units > 0 else { return price }
        let (total, overflow) = value.multipliedReportingOverflow(by: units)
        return overflow ? price + " · total outside supported range" : price + " · \(total) Dough for \(units)"
    }

    public func period(at now: Date) -> String {
        guard observedAt <= now, let endsAt else { return "Price period unknown" }
        return endsAt <= now ? "Price period ended" : "Within recorded price period"
    }

    public func report(at now: Date = Date(), units: Int? = nil) -> String {
        var lines = ["Starmigo home shop · " + observedAt.ISO8601Format(), period(at: now)]
        if let endsAt { lines.append("Period ends: " + endsAt.ISO8601Format()) }
        if bids.isEmpty { lines.append("No crops were listed in this display.") }
        for bid in bids {
            let id = bid.itemID.map { " [\($0)]" } ?? ""
            lines.append("\(bid.label)\(id): \(price(for: bid, units: units))")
        }
        lines.append("This shop display has no planet identifier.")
        return lines.joined(separator: "\n")
    }
}

/// Keeps the home shop display selected from Files or reviewed on the official page.
public actor HomeShopJournal {
    public static let device = HomeShopJournal(file: URL.applicationSupportDirectory
        .appendingPathComponent("PlanetJournal", isDirectory: true).appendingPathComponent("home-shop.json"))
    public enum ImportError: Error { case unsupportedPacket, noCropDisplay, conflictingReadings }
    private let file: URL
    public init(file: URL) { self.file = file }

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
        let latest = try Self.latestDisplay(in: data)
        try save(latest)
        return latest
    }

    /// Replace the saved display only after a player selects a file or confirms a live reading.
    public func save(_ reading: HomeShopReading) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(reading).write(to: file, options: .atomic)
    }

    /// Decode the most recent readable shop in a collector export without saving it.
    public static func latestDisplay(in data: Data) throws -> HomeShopReading {
        let packet = try JSONDecoder().decode(Packet.self, from: data)
        guard (1...4).contains(where: { packet.format == "petit-readings-v\($0)" }) else { throw ImportError.unsupportedPacket }
        var observations = packet.home_price_history ?? []
        if let shop = packet.markets?.shop { observations.append(shop) }
        let displays = try observations.compactMap { try $0.display() }
        guard let latest = displays.max(by: { $0.observedAt < $1.observedAt }) else { throw ImportError.noCropDisplay }
        guard displays.allSatisfy({ $0.observedAt != latest.observedAt || $0 == latest }) else { throw ImportError.conflictingReadings }
        return latest
    }
}

private struct Packet: Decodable {
    struct Markets: Decodable { let shop: Shop? }
    let format: String
    let markets: Markets?
    let home_price_history: [Shop]?
}

private struct Shop: Decodable {
    struct Facts: Decodable {
        let crops: [Crop]?
        let crop_refresh_end_unix: Identifier?
    }
    struct Crop: Decodable { let id: Identifier?; let name: String?; let unit_price: Int? }
    struct Identifier: Decodable {
        let text: String
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Int.self) { text = String(number) }
            else { text = try value.decode(String.self) }
        }
    }
    let source: String
    let kind: String
    let observed_at: String
    let facts: Facts

    func display() throws -> HomeShopReading? {
        guard source == "Starmigo", kind == "shop", let crops = facts.crops else { return nil }
        guard let date = PlanetReading.instant(observed_at) else { throw HomeShopJournal.ImportError.unsupportedPacket }
        let deadline = facts.crop_refresh_end_unix.flatMap { Int($0.text) }.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
        let bids = crops.map { crop in
            HomeShopReading.Bid(itemID: crop.id?.text, name: crop.name, unitPrice: crop.unit_price.flatMap { $0 >= 0 ? $0 : nil })
        }
        return HomeShopReading(observedAt: date, endsAt: deadline, bids: bids)
    }
}
