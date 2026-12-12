import Foundation

/// One board shown during the shop visit. Only current, reachable listings are retained.
public struct CropBoard: Codable, Equatable, Sendable {
    struct Offer: Codable, Equatable, Sendable {
        let itemID: String
        let code: String
        let unitPrice: Int?
    }

    public let observedAt: Date
    public let rowsSeen: Int
    let offers: [Offer]

    public var coverage: String {
        "Displayed crop board · \(rowsSeen) listings · " + observedAt.ISO8601Format()
    }
}

extension HomeShopReading {
    /// Compare one crop stack to the reachable bids in the paired display.
    public func boardComparison(for bid: Bid, units: Int?, at now: Date) -> String? {
        guard let board else { return nil }
        guard observedAt <= now, board.observedAt <= now, let endsAt, now < endsAt else {
            return "Refresh the shop and board before choosing where to sell."
        }
        guard let itemID = bid.itemID, !itemID.isEmpty else { return "Crop ID unknown. Cannot match a buyer." }
        let buyers = Dictionary(grouping: board.offers.filter { $0.itemID == itemID }, by: \.code)
        var best: (code: String, unitPrice: Int)?
        var conflicts = 0
        for offers in buyers.values {
            guard let first = offers.first else { continue }
            guard let price = first.unitPrice, offers.allSatisfy({ $0.unitPrice == price }) else { conflicts += 1; continue }
            if let current = best, current.unitPrice > price ||
                (current.unitPrice == price && current.code <= first.code) { continue }
            best = (first.code, price)
        }
        let caution = conflicts == 0 ? "" : " Buyers with conflicting or incomplete bids: \(conflicts)."
        guard let best else { return "No confirmed visit bid for this crop on the displayed board." + caution }
        let home = bids.filter { $0.itemID == itemID }.allSatisfy { $0.unitPrice == bid.unitPrice } ? bid.unitPrice : nil
        if let home, home >= best.unitPrice {
            return "Sell at home. The highest confirmed visit bid was \(best.unitPrice) Dough per unit." + caution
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
        return result + "." + caution
    }
}
