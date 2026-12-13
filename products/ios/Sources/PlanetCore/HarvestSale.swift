import Foundation

/// An amount the player wants to sell, identified by crop name or exact market grade ID.
public struct HarvestStack: Sendable {
    public let crop: String
    public let quantity: Int

    public init(crop: String, quantity: Int) {
        self.crop = crop
        self.quantity = quantity
    }
}

/// A market recommendation and the exact visit code associated with its suggested trip.
public struct MarketAdvice: Equatable, Sendable {
    public let text: String
    public let visitCode: String?
    public let harvest: HarvestBreakdown?

    init(_ text: String, visitCode: String? = nil) {
        self.text = text
        self.visitCode = visitCode
        harvest = nil
    }

    init(_ breakdown: HarvestBreakdown, evidence: String) {
        harvest = breakdown
        visitCode = breakdown.buyer
        text = breakdown.report(evidence: evidence)
    }
}

/// One comparison shared by the assistant's report and the editable harvest view.
public struct HarvestBreakdown: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public let stack: String
        public let bid: String?
        public let proceeds: Int?

        var report: String {
            guard let bid, let proceeds else { return "\(stack) · no confirmed bid" }
            return "\(stack) · \(bid) · \(proceeds) Dough"
        }
    }

    public let headline: String
    public let buyer: String?
    public let total: String?
    public let lines: [Line]
    public let comparison: String?
    public let warning: String?
    public let homeTime, boardTime, endsAt: Date
    public let listings: Int

    func report(evidence: String) -> String {
        var result = [headline, total].compactMap { $0 }
        result += lines.map(\.report)
        result += [comparison, warning].compactMap { $0 }
        result += [evidence, "Period ends: " + endsAt.ISO8601Format()]
        return result.joined(separator: "\n")
    }
}

private struct PricedStack {
    let label: String
    let units: Int
    let home: Int?
    let buyers: [String: Int]
}

private struct SaleOption {
    let buyer: String?
    var subtotal = 0
    var missing = 0
    var lines: [HarvestBreakdown.Line] = []

    func improves(on other: Self) -> Bool {
        missing < other.missing || (missing == other.missing && subtotal > other.subtotal)
    }
}

/// A price is usable only when every row for this item at this destination agrees.
private func confirmed(_ prices: [Int?]) -> Int? {
    guard let first = prices.first, let value = first, prices.allSatisfy({ $0 == value }) else { return nil }
    return value
}

extension HomeShopReading {
    /// Find a sale plan using home and at most one buyer on the paired crop board.
    public func harvestReport(_ harvest: [HarvestStack], at now: Date = .now, exactItemIDs: Bool = false) -> String {
        harvestAdvice(harvest, at: now, exactItemIDs: exactItemIDs).text
    }

    public func harvestAdvice(_ harvest: [HarvestStack], at now: Date = .now, exactItemIDs: Bool = false) -> MarketAdvice {
        let source = "Starmigo home shop · \(observedAt.ISO8601Format())"
        guard let board else { return MarketAdvice("\(source)\nOpen a shop and crop board from the same visit to compare a harvest.") }
        let evidence = "\(source)\n\(board.coverage)"
        guard let endsAt, now < endsAt, observedAt <= now, board.observedAt <= now else {
            return MarketAdvice("\(evidence)\nRefresh the shop and board before choosing where to sell.")
        }
        guard !harvest.isEmpty && (exactItemIDs || harvest.count <= 100) else { return MarketAdvice("Enter between 1 and 100 crop stacks.") }
        var stacks: [PricedStack] = []
        var used = Set<String>()
        var uncertain = false
        for stack in harvest {
            let query = stack.crop.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, stack.quantity > 0 else { return MarketAdvice("Enter a crop and a positive whole number of units for each stack.") }
            let named: (String?) -> Bool = { $0?.caseInsensitiveCompare(query) == .orderedSame }
            let exact = exactItemIDs || bids.contains { $0.itemID == query } || board.offers.contains { $0.itemID == query }
            let matches = Set(bids.filter { named($0.name) }.compactMap(\.itemID) + board.offers.filter { named($0.name) }.map(\.itemID))
            if !exact && matches.count > 1 {
                return MarketAdvice("Choose the grade of \(query) by item ID: \(matches.sorted().joined(separator: ", ")).")
            }
            let id = exact ? query : matches.first
            let key = id.map { "id:" + $0 } ?? "name:" + query.lowercased()
            guard used.insert(key).inserted else { return MarketAdvice("Combine the quantities for \(query) into one stack.") }
            let home = bids.filter { id == nil ? ($0.itemID == nil && named($0.name)) : $0.itemID == id }
            let offers = board.offers.filter { $0.itemID == id }
            let price = confirmed(home.map(\.unitPrice))
            let groups = Dictionary(grouping: offers, by: \.code)
            let buyers = groups.compactMapValues { confirmed($0.map(\.unitPrice)) }
            uncertain = uncertain || buyers.count < groups.count || (home.count > 1 && price == nil)
            let name = home.compactMap(\.name).first ?? offers.compactMap(\.name).first ?? query
            let label = id.map { "\(name) [\($0)]" } ?? name
            stacks.append(PricedStack(label: label, units: stack.quantity, home: price, buyers: buyers))
        }
        guard let home = saleOption(stacks, buyer: nil) else { return MarketAdvice("The harvest total is too large. Compare fewer units.") }
        var best = home
        for buyer in Set(stacks.flatMap { $0.buyers.keys }).sorted() {
            guard let option = saleOption(stacks, buyer: buyer) else { return MarketAdvice("The harvest total is too large. Compare fewer units.") }
            if option.improves(on: best) { best = option }
        }
        let headline: String
        if best.missing == stacks.count { headline = "Check the missing bids before selling." }
        else { headline = best.buyer.map { "Check buyer \($0) before traveling." } ?? "Sell the priced stacks at home." }
        let total = best.missing == stacks.count ? nil :
            "\(best.missing == 0 ? "Total" : "Known subtotal"): \(best.subtotal) Dough"
        var comparison: String?
        if best.buyer != nil {
            comparison = home.missing == 0 ? "All at home: \(home.subtotal) Dough · gain: \(best.subtotal - home.subtotal) Dough." :
                "At home: \(home.subtotal) Dough priced · \(home.missing) unpriced \(home.missing == 1 ? "stack" : "stacks")."
        }
        return MarketAdvice(HarvestBreakdown(headline: headline, buyer: best.buyer, total: total, lines: best.lines,
            comparison: comparison, warning: uncertain ? "Conflicting or incomplete bids were excluded." : nil,
            homeTime: observedAt, boardTime: board.observedAt, endsAt: endsAt, listings: board.rowsSeen), evidence: evidence)
    }

    private func saleOption(_ stacks: [PricedStack], buyer: String?) -> SaleOption? {
        var result = SaleOption(buyer: buyer)
        for stack in stacks {
            var price = stack.home
            var location = "home"
            if let buyer, let away = stack.buyers[buyer], price.map({ away > $0 }) ?? true {
                price = away
                location = buyer
            }
            let label = "\(stack.units) × \(stack.label)"
            guard let price else {
                result.lines.append(.init(stack: label, bid: nil, proceeds: nil))
                result.missing += 1
                continue
            }
            let (proceeds, overflow) = price.multipliedReportingOverflow(by: stack.units)
            let (subtotal, sumOverflow) = result.subtotal.addingReportingOverflow(proceeds)
            guard !overflow, !sumOverflow else { return nil }
            result.subtotal = subtotal
            result.lines.append(.init(stack: label, bid: "\(location) at \(price) each", proceeds: proceeds))
        }
        return result
    }
}
