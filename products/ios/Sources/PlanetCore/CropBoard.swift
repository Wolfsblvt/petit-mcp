import Foundation

/// One board shown during the shop visit. Only current, reachable listings are retained.
public struct CropBoard: Codable, Equatable, Sendable {
    /// One retained listing. Two rows for the same buyer can disagree.
    public struct Offer: Codable, Equatable, Sendable {
        public let itemID: String
        public let code: String
        public let unitPrice: Int?
        public let name: String?
    }

    public let observedAt: Date
    public let rowsSeen: Int
    public let offers: [Offer]

    public var coverage: String {
        "Displayed crop board · \(rowsSeen) listings · " + observedAt.ISO8601Format()
    }

    /// A target match and a travel suggestion must agree on conflicting prices and tied buyers.
    func bestOffer(itemID: String) -> (best: (code: String, unitPrice: Int)?, conflicts: Int) {
        let buyers = Dictionary(grouping: offers.filter { $0.itemID == itemID }, by: \.code)
        var best: (code: String, unitPrice: Int)?
        var conflicts = 0
        for offers in buyers.values {
            guard let first = offers.first else { continue }
            guard let price = first.unitPrice, offers.allSatisfy({ $0.unitPrice == price }) else { conflicts += 1; continue }
            if let current = best, current.unitPrice > price ||
                (current.unitPrice == price && current.code <= first.code) { continue }
            best = (first.code, price)
        }
        return (best, conflicts)
    }
}

extension HomeShopReading {
    /// Keep a listed crop available even when the home shop has no bid for its grade.
    public var boardOnlyCrops: [Bid] {
        guard let board else { return [] }
        let homeIDs = Set(bids.compactMap(\.itemID))
        let groups = Dictionary(grouping: board.offers.filter { !homeIDs.contains($0.itemID) }, by: \.itemID)
        return groups.map { id, offers in
            let names = Set(offers.compactMap(\.name).filter { !$0.isEmpty })
            return Bid(itemID: id, name: names.count == 1 ? names.first : nil, unitPrice: nil)
        }.sorted { ($0.label, $0.itemID ?? "") < ($1.label, $1.itemID ?? "") }
    }

    /// Compare one crop stack to the reachable bids in the paired display.
    public func boardComparison(for bid: Bid, units: Int?, at now: Date) -> String? {
        boardAdvice(for: bid, units: units, at: now)?.text
    }

    public func boardAdvice(for bid: Bid, units: Int?, at now: Date) -> MarketAdvice? {
        guard let board else { return nil }
        guard observedAt <= now, board.observedAt <= now, let endsAt, now < endsAt else {
            return MarketAdvice("Refresh the shop and board before choosing where to sell.")
        }
        guard let itemID = bid.itemID, !itemID.isEmpty else { return MarketAdvice("Crop ID unknown. Cannot match a buyer.") }
        let (best, conflicts) = board.bestOffer(itemID: itemID)
        let caution = conflicts == 0 ? "" : " Buyers with conflicting or incomplete bids: \(conflicts)."
        guard let best else { return MarketAdvice("No confirmed visit bid for this crop on the displayed board." + caution) }
        let home = bids.filter { $0.itemID == itemID }.allSatisfy { $0.unitPrice == bid.unitPrice } ? bid.unitPrice : nil
        if let home, home >= best.unitPrice {
            return MarketAdvice("Sell at home. The highest confirmed visit bid was \(best.unitPrice) Dough per unit." + caution)
        }
        var result = "Check buyer \(best.code) · \(best.unitPrice) Dough per unit"
        if let units, units > 0 {
            let (total, overflow) = best.unitPrice.multipliedReportingOverflow(by: units)
            if !overflow { result += " · \(total) Dough for \(units)" }
            if let home {
                let (gain, overflow) = (best.unitPrice - home).multipliedReportingOverflow(by: units)
                if !overflow { result += " · \(gain) more than home" }
            }
        }
        if home == nil { result += " · home comparison unavailable" }
        return MarketAdvice(result + "." + caution, visitCode: best.code)
    }
}
