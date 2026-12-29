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

    func quote(for itemID: String, language: AdviceLanguage = .tool) -> (value: Int?, label: String) {
        let prices = Set(bids.filter { $0.itemID == itemID }.map(\.unitPrice))
        if prices.isEmpty {
            let unidentified = bids.contains { ($0.itemID ?? "").isEmpty }
            return (nil, unidentified ? language.core("Unidentified crops in display") : language.core("Not listed"))
        }
        guard prices.count == 1, let first = prices.first, let value = first else {
            return (nil, prices.count == 1 ? language.core("Price unknown") : language.core("Conflicting or incomplete bids"))
        }
        return (value, language.core("%@ Dough per unit", value))
    }
}

public struct CropPricePoint: Identifiable, Sendable {
    public let id: Date
    public let endsAt: Date?
    public let price: String
    fileprivate let unitBid: Int?
    public let change: Int?

    /// Compare the newest displayed price only with confirmed bids in the same chronological page.
    public static func summary(_ points: [Self], language: AdviceLanguage = .tool) -> String {
        let bids = points.compactMap(\.unitBid)
        var lines = [language.core("Displays with a confirmed price · %@ of %@", bids.count, points.count)]
        if bids.count > 1, let low = bids.min(), let high = bids.max() {
            lines.append(language.core("Observed low %@ · high %@ Dough per unit.", low, high))
            if let periods = comparePeriods(points) {
                lines.append(language.core("Earlier periods with a better bid · %@ of %@. Repeat checks count once.", periods.higher, periods.total))
            } else {
                lines.append(language.core("No clear comparison across price periods in these readings."))
            }
            if let newest = points.last?.unitBid {
                let earlier = bids.dropLast()
                let lower = earlier.filter { $0 < newest }.count
                let higher = earlier.filter { $0 > newest }.count
                let equal = earlier.count - lower - higher
                lines.append(language.core("Earlier displays compared with the newest · %@ lower · %@ equal · %@ higher.", lower, equal, higher))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Only consistent bids observed before their deadline identify a price for a period.
    private static func confirmedPeriods(_ points: [Self]) -> [Date: (bid: Int, seen: Date)] {
        var periods: [Date: [Self]] = [:]
        for point in points {
            guard let deadline = point.endsAt, deadline > point.id else { continue }
            periods[deadline, default: []].append(point)
        }
        return periods.compactMapValues { readings in
            guard let last = readings.last, let bid = last.unitBid,
                  readings.allSatisfy({ $0.unitBid == bid }) else { return nil }
            return (bid, last.id)
        }
    }

    private static func comparePeriods(_ points: [Self]) -> (higher: Int, total: Int)? {
        guard let latest = points.last, let end = latest.endsAt, end > latest.id else { return nil }
        let periods = confirmedPeriods(points)
        guard let newest = periods[end] else { return nil }
        let earlier = periods.filter { $0.key <= latest.id }
        guard !earlier.isEmpty else { return nil }
        return (earlier.values.filter { $0.bid > newest.bid }.count, earlier.count)
    }

    /// Try a watch threshold against this page of home bids without changing the saved target.
    public static func targetHistory(_ points: [Self], minimum: Int, language: AdviceLanguage = .tool,
                                     formatDate: (Date) -> String = { $0.formatted() }) -> String {
        let periods = confirmedPeriods(points)
        guard !periods.isEmpty else { return language.core("No confirmed home price periods to check against this target.") }
        let met = periods.values.filter { $0.bid >= minimum }
        let result = periods.count == 1
            ? language.core("Home bids at %@ Dough or more · %@ of %@ confirmed period.", minimum, met.count, periods.count)
            : language.core("Home bids at %@ Dough or more · %@ of %@ confirmed periods.", minimum, met.count, periods.count)
        guard let last = met.max(by: { $0.seen < $1.seen }) else { return result }
        let date = language.usesLocalizedProse ? language.stamp(last.seen) : formatDate(last.seen)
        return [result, language.core("Last seen at or above target · %@ Dough per unit · %@", last.bid, date)].joined(separator: "\n")
    }

    // The exported cursor must select the very same instant, even for sub-millisecond readings.
    var timestamp: String {
        let seconds = id.timeIntervalSinceReferenceDate
        let whole = seconds.rounded(.down)
        let fraction = Int(((seconds - whole) * 1_000_000_000).rounded())
        let stamp = Date(timeIntervalSinceReferenceDate: whole).ISO8601Format()
        return fraction == 0 ? stamp : String(stamp.dropLast()) + String(format: ".%09dZ", fraction)
    }

    public var comparison: String? { comparison(language: .tool) }

    public func comparison(language: AdviceLanguage) -> String? {
        guard let change else { return nil }
        if change == 0 { return language.core("Unchanged") }
        let amount = "\(change > 0 ? "+" : "")\(change)"
        return language.core("%@ Dough per unit", amount)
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

    /// Compare confirmed home bids for the same grade in the two selected displays.
    public func bidChanges(since: Date?, at now: Date) -> String {
        bidChangeReport(since: since, at: now).text
    }

    /// Return the next change to the period shown with this exact pair of displays.
    public func bidChangeReport(since: Date?, at now: Date, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> (text: String, next: Date?) {
        let displays = pricesByDate
        guard let latest = displays.last else { return (copy.core("No saved home bids."), nil) }
        let stamp = copy.stamp(latest.observedAt)
        if let since, latest.observedAt <= since {
            return (copy.core("No later home bid display. Latest %@.", stamp), nil)
        }
        guard let earlier = displays.dropLast().last(where: { display in
            since.map { display.observedAt <= $0 } ?? true
        }) else {
            let text = since.map { copy.core("No saved home bid display at or before %@. Latest %@.", copy.stamp($0), stamp) }
                ?? copy.core("Save two home bid displays to compare. Latest %@.", stamp)
            return (text, nil)
        }
        let next = latest.observedAt > now ? latest.observedAt : latest.endsAt.flatMap { $0 > now ? $0 : nil }
        var lines = [copy.core("%@ → %@ · Dough per unit", copy.stamp(earlier.observedAt), stamp)]
        if let end = latest.endsAt, latest.observedAt <= now {
            lines.append(now < end ? copy.core("Latest bid period ends %@.", copy.stamp(end)) : copy.core("Latest bid period ended %@.", copy.stamp(end)))
        } else {
            lines.append(copy.core("Latest bid period unknown."))
        }
        var seen = Set<String>()
        var matched = false
        var changes: [String] = []
        for bid in latest.bids {
            guard let id = bid.itemID, !id.isEmpty, seen.insert(id).inserted,
                  let previous = earlier.quote(for: id).value, let current = latest.quote(for: id).value else { continue }
            matched = true
            if previous != current {
                let name = copy == .tool ? "\(names.bid(bid)) [\(id)]" : names.bid(bid)
                changes.append("\(name) · \(copy.number(previous)) → \(copy.number(current))")
            }
        }
        if changes.isEmpty {
            lines.append(matched ? copy.core("Confirmed bids for matching grades stayed the same.") : copy.core("No matching grades with confirmed bids in both displays."))
        } else { lines += changes }
        lines.append(copy.core("Missing or conflicting bids remain unknown."))
        return (lines.joined(separator: "\n"), next)
    }

    /// Only adjacent observations of the same grade earn a change.
    public func priceHistory(itemID: String, language: AdviceLanguage = .tool) -> [CropPricePoint] {
        var previous: Int?
        return pricesByDate.map { display in
            let quote = display.quote(for: itemID, language: language)
            let change = previous.flatMap { old in quote.value.map { $0 - old } }
            previous = quote.value
            return CropPricePoint(id: display.observedAt, endsAt: display.endsAt, price: quote.label,
                                  unitBid: quote.value, change: change)
        }
    }

    public func priceHistoryReport(crop: String, limit: Int, before: Date?, minimumUnitBid: Int? = nil,
                                   names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        let matches = Self.matchingGrades(crop, in: pricesByDate.flatMap(\.bids), names: names)
        guard let id = matches.first else { return copy.core("No saved home bid matches that crop name or grade ID.") }
        guard matches.count == 1 else { return copy.core("Choose one grade ID: %@", copy.names(copy.isTool ? matches.sorted() : matches.sorted().map { names.playerMarket($0, fallback: nil) })) }
        let points = priceHistory(itemID: id, language: copy).filter { point in before.map { point.id < $0 } ?? true }
        guard !points.isEmpty else { return copy.core("No earlier home readings.") }
        var lines = [copy.isTool
            ? "Starmigo · home bids [\(id)] on this device. No planet ID. Changes between readings are unknown."
            : copy.core("Starmigo · Home bids for %@ on this device. No planet ID. Changes between readings are unknown.",
                        names.playerMarket(id, fallback: crop))]
        let page = Array(points.suffix(limit))
        lines.append(CropPricePoint.summary(page, language: copy))
        if let minimumUnitBid {
            lines.append(CropPricePoint.targetHistory(page, minimum: minimumUnitBid, language: copy, formatDate: copy.stamp))
        }
        for (index, point) in page.enumerated() {
            var line = (copy.isTool ? point.timestamp : copy.stamp(point.id)) + " · " + point.price
            if index > 0, let delta = point.comparison(language: copy) { line += " · " + delta }
            if let end = point.endsAt { line += copy.core(" · period end %@", copy.stamp(end)) }
            lines.append(line)
        }
        if points.count > limit {
            lines.append(copy.isTool ? "Use the first timestamp as before for earlier bids." : copy.core("Ask Sprout for earlier bids."))
        }
        return lines.joined(separator: "\n")
    }

    /// Quote the current saved display only. An old price cannot fill a gap in that display.
    public func savedPrice(crop: String, names: GameNames = .init(), language: AdviceLanguage = .tool) -> String {
        let matches = Self.matchingGrades(crop, in: bids, names: names)
        guard let id = matches.first else { return language.core("No matching crop in the saved home bids.") }
        guard matches.count == 1 else { return language.core("Several grades match. Open Market to choose the exact grade.") }
        guard let bid = bids.first(where: { $0.itemID == id }) else { return language.core("No matching crop in the saved home bids.") }
        let name = language == .player ? names.playerBid(bid) : names.bid(bid)
        return language.core("%@. %@.", name, HomePrices(self).quote(for: id, language: language).label)
    }

    private static func matchingGrades(_ crop: String, in bids: [Bid], names: GameNames? = nil) -> Set<String> {
        let key = crop.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return [] }
        return Set(bids.compactMap { bid -> String? in
            guard let id = bid.itemID, !id.isEmpty,
                  id == key || bid.name?.caseInsensitiveCompare(key) == .orderedSame ||
                  names?.bid(bid).caseInsensitiveCompare(key) == .orderedSame else { return nil }
            return id
        })
    }
}
