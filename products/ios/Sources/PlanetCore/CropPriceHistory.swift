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
    fileprivate let unitBid: Int?
    public let change: Int?

    /// Compare the newest displayed price only with confirmed bids in the same chronological page.
    public static func summary(_ points: [Self]) -> String {
        let bids = points.compactMap(\.unitBid)
        var lines = ["Displays with a confirmed price · \(bids.count) of \(points.count)"]
        if bids.count > 1, let low = bids.min(), let high = bids.max() {
            lines.append("Observed low \(low) · high \(high) Dough per unit.")
            if let periods = comparePeriods(points) {
                lines.append("Earlier periods with a better bid · \(periods.higher) of \(periods.total). Repeat checks count once.")
            } else {
                lines.append("No clear comparison across price periods in these readings.")
            }
            if let newest = points.last?.unitBid {
                let earlier = bids.dropLast()
                let lower = earlier.filter { $0 < newest }.count
                let higher = earlier.filter { $0 > newest }.count
                let equal = earlier.count - lower - higher
                lines.append("Earlier displays compared with the newest · \(lower) lower · \(equal) equal · \(higher) higher.")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Only consistent bids observed before their deadline identify a price for a period.
    private static func comparePeriods(_ points: [Self]) -> (higher: Int, total: Int)? {
        guard let latest = points.last, let end = latest.endsAt, end > latest.id,
              let newest = latest.unitBid else { return nil }
        var periods: [Date: Set<Int?>] = [:]
        for point in points {
            guard let deadline = point.endsAt, deadline > point.id else { continue }
            periods[deadline, default: []].insert(point.unitBid)
        }
        guard periods[end]?.count == 1 else { return nil }
        var total = 0, higher = 0
        for (deadline, bids) in periods where deadline <= latest.id {
            guard bids.count == 1, let first = bids.first, let bid = first else { continue }
            total += 1
            if bid > newest { higher += 1 }
        }
        return total > 0 ? (higher, total) : nil
    }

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
            return CropPricePoint(id: display.observedAt, endsAt: display.endsAt, price: quote.label,
                                  unitBid: quote.value, change: change)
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
        let page = Array(points.suffix(limit))
        lines.append(CropPricePoint.summary(page))
        for (index, point) in page.enumerated() {
            var line = point.timestamp + " · " + point.price
            if index > 0, let delta = point.comparison { line += " · " + delta }
            if let end = point.endsAt { line += " · period end " + end.ISO8601Format() }
            lines.append(line)
        }
        if points.count > limit { lines.append("Use the first timestamp as before for earlier bids.") }
        return lines.joined(separator: "\n")
    }
}
