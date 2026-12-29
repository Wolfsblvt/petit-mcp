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
    public internal(set) var endsAt: Date?
    public internal(set) var filterItemID: String? = nil

    public var coverage: String { coverage(language: .tool) }

    func coverage(language: AdviceLanguage) -> String {
        language.coreCount("Displayed crop board · %1$lld listings · ", rowsSeen) + observedAt.ISO8601Format()
            + (endsAt.map { language.core(" · Board ends ") + $0.ISO8601Format() } ?? "")
            + (filterItemID.map { language.core(" · Requested item filter %@", $0) } ?? "")
    }

    func leavesAwayBidsUnchecked(for itemID: String) -> Bool {
        guard let filterItemID, filterItemID != itemID else { return false }
        return !offers.contains { $0.itemID == itemID }
    }

    /// A target match and a travel suggestion must agree on conflicting prices and tied buyers.
    func rankedOffers(itemID: String) -> (ranked: [(code: String, unitPrice: Int)], conflicts: Int) {
        let buyers = Dictionary(grouping: offers.filter { $0.itemID == itemID }, by: \.code)
        var ranked: [(code: String, unitPrice: Int)] = []
        for offers in buyers.values {
            guard let first = offers.first, let price = first.unitPrice,
                  offers.allSatisfy({ $0.unitPrice == price }) else { continue }
            ranked.append((first.code, price))
        }
        ranked.sort { $0.unitPrice == $1.unitPrice ? $0.code < $1.code : $0.unitPrice > $1.unitPrice }
        return (ranked, buyers.count - ranked.count)
    }
}

extension HomeShopReading {
    /// Old displays without a board timer retain the home price period as their limit.
    public var comparisonEnd: Date? {
        guard let endsAt else { return nil }
        return min(endsAt, board?.endsAt ?? endsAt)
    }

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

    public func boardAdvice(for bid: Bid, units: Int?, at now: Date, language: AdviceLanguage = .tool) -> MarketAdvice? {
        guard let board else { return nil }
        guard observedAt <= now, board.observedAt <= now, let comparisonEnd, now < comparisonEnd else {
            return MarketAdvice(language.core("Refresh the shop and board before choosing where to sell."))
        }
        guard let itemID = bid.itemID, !itemID.isEmpty else { return MarketAdvice(language.core("Crop ID unknown. Cannot match a buyer.")) }
        if board.leavesAwayBidsUnchecked(for: itemID) {
            return MarketAdvice(language.core("The saved board filter leaves away bids unchecked for this grade."))
        }
        let (ranked, conflicts) = board.rankedOffers(itemID: itemID)
        let caution = conflicts == 0 ? "" : language.core(" Buyers with conflicting or incomplete bids: %@.", conflicts)
        guard let best = ranked.first else { return MarketAdvice(language.core("No confirmed visit bid for this crop on the displayed board.") + caution) }
        let home = bids.filter { $0.itemID == itemID }.allSatisfy { $0.unitPrice == bid.unitPrice } ? bid.unitPrice : nil
        if let home, home >= best.unitPrice {
            return MarketAdvice(language.core("Sell at home. The highest confirmed visit bid was %@ Dough per unit.", best.unitPrice) + caution)
        }
        var result = language.core("Check buyer %@ · %@ Dough per unit", best.code, best.unitPrice)
        if let units, units > 0 {
            let (total, overflow) = best.unitPrice.multipliedReportingOverflow(by: units)
            if !overflow { result += language.core(" · %@ Dough for %@", total, units) }
            if let home {
                let (gain, overflow) = (best.unitPrice - home).multipliedReportingOverflow(by: units)
                if !overflow { result += language.core(" · %@ more than home", gain) }
            }
        }
        if home == nil { result += language.core(" · home comparison unavailable") }
        return MarketAdvice(result + "." + caution, visitCode: best.code)
    }
}
