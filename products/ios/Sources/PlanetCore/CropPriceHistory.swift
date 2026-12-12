import Foundation

/// A past home display never retains board listings or buyer codes.
struct HomePrices: Codable, Equatable, Sendable {
    let observedAt: Date
    let endsAt: Date?
    let bids: [HomeShopReading.Bid]

    init(_ reading: HomeShopReading) {
        observedAt = reading.observedAt
        endsAt = reading.endsAt
        bids = reading.bids
    }

    func quote(for itemID: String) -> (value: Int?, label: String) {
        let prices = Set(bids.filter { $0.itemID == itemID }.map(\.unitPrice))
        if prices.isEmpty {
            let unidentified = bids.contains { ($0.itemID ?? "").isEmpty }
            return (nil, unidentified ? "Unidentified crops in display" : "Not listed")
        }
        guard prices.count == 1, let first = prices.first, let value = first else {
            return (nil, prices.count == 1 ? "Price unknown" : "Conflicting or incomplete bids")
        }
        return (value, "\(value) Dough per unit")
    }
}

public struct CropPricePoint: Identifiable, Sendable {
    public let id: Date
    public let endsAt: Date?
    public let price: String
    public let change: Int?

    // The exported cursor must select the very same instant, even for sub-millisecond readings.
    var timestamp: String {
        let seconds = id.timeIntervalSinceReferenceDate
        let whole = seconds.rounded(.down)
        let fraction = Int(((seconds - whole) * 1_000_000_000).rounded())
        let stamp = Date(timeIntervalSinceReferenceDate: whole).ISO8601Format()
        return fraction == 0 ? stamp : String(stamp.dropLast()) + String(format: ".%09dZ", fraction)
    }

    public var comparison: String? {
        guard let change else { return nil }
        if change == 0 { return "Unchanged" }
        return "\(change > 0 ? "+" : "")\(change) Dough per unit"
    }
}

extension HomeShopReading {
    private var pricesByDate: [HomePrices] {
        ((otherPrices ?? []) + [HomePrices(self)]).sorted { $0.observedAt < $1.observedAt }
    }

    /// Keep a grade discoverable even when the selected display no longer lists it.
    public var historicalCrops: [Bid] {
        var seen = Set<String>()
        return pricesByDate.reversed().flatMap(\.bids).filter { bid in
            guard let id = bid.itemID, !id.isEmpty else { return false }
            return seen.insert(id).inserted
        }
    }

    public var hasOtherPrices: Bool { otherPrices?.isEmpty == false }

    /// Only adjacent observations of the same grade earn a change.
    public func priceHistory(itemID: String) -> [CropPricePoint] {
        var previous: Int?
        return pricesByDate.map { display in
            let quote = display.quote(for: itemID)
            let change = previous.flatMap { old in quote.value.map { $0 - old } }
            previous = quote.value
            return CropPricePoint(id: display.observedAt, endsAt: display.endsAt, price: quote.label, change: change)
        }
    }

    public func priceHistoryReport(crop: String, limit: Int, before: Date?) -> String {
        let key = crop.trimmingCharacters(in: .whitespacesAndNewlines)
        let bids = pricesByDate.flatMap(\.bids)
        let matches = Set(bids.compactMap { bid -> String? in
            guard let id = bid.itemID, !id.isEmpty,
                  id == key || bid.name?.caseInsensitiveCompare(key) == .orderedSame else { return nil }
            return id
        })
        guard let id = matches.first else { return "No saved home bid matches that crop name or grade ID." }
        guard matches.count == 1 else { return "Choose one grade ID: " + matches.sorted().joined(separator: ", ") }
        let points = priceHistory(itemID: id).filter { point in before.map { point.id < $0 } ?? true }
        guard !points.isEmpty else { return "No earlier home readings." }
        var lines = ["Starmigo · home bids [\(id)] on this device. No planet ID. Changes between readings are unknown."]
        for (index, point) in points.suffix(limit).enumerated() {
            var line = point.timestamp + " · " + point.price
            if index > 0, let delta = point.comparison { line += " · " + delta }
            if let end = point.endsAt { line += " · period end " + end.ISO8601Format() }
            lines.append(line)
        }
        if points.count > limit { lines.append("Use the first timestamp as before for earlier bids.") }
        return lines.joined(separator: "\n")
    }
}
