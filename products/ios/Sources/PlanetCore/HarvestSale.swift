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

/// A choice for this estimate only. A later comparison starts with all buyers available.
public struct SaleTravel: Equatable, Sendable {
    public var homeOnly: Bool
    public var skipped: Set<String>

    public init(homeOnly: Bool = false, skipped: Set<String> = []) {
        self.homeOnly = homeOnly
        self.skipped = skipped
    }

    public var note: String? {
        if homeOnly { return "Use home bids only for this comparison." }
        guard !skipped.isEmpty else { return nil }
        return "Skip these buyers for this comparison: " + skipped.sorted().joined(separator: ", ") + "."
    }
}

/// A market recommendation and the exact visit code associated with its suggested trip.
public struct MarketAdvice: Equatable, Sendable {
    /// Scheduling facts survive the report wrapper that keeps packing notes as text in the native views.
    public struct TimedQuote: Equatable, Sendable {
        public let headline: String
        public let endsAt: Date
    }

    /// A dated bag count behind a priced stack, by market ID.
    public struct CountedStack: Equatable, Sendable {
        public let counted: Int
        public let kept: Int
        public let observedAt: Date
        /// A recipe or gift finished after this count may have used some. The estimate still uses the count.
        public var needsRecount = false
    }

    public let text: String
    public let visitCode: String?
    public let backupVisitCode: String?
    public let harvest: HarvestBreakdown?
    public let timedQuote: TimedQuote?
    /// The comparison behind this advice, kept through packing and recount wrappers for the answer card.
    public let pricedSale: HarvestBreakdown?
    /// Notices a wrapper put ahead of the sale: stacks to recount and prices that were left out.
    public let cautions: [String]
    public let counts: [String: CountedStack]

    init(_ text: String, visitCode: String? = nil, backupVisitCode: String? = nil) {
        self.text = text
        self.visitCode = visitCode
        self.backupVisitCode = backupVisitCode
        harvest = nil
        timedQuote = nil
        pricedSale = nil
        cautions = []
        counts = [:]
    }

    /// Packing and recount notices travel with the sale as one report. Keep both copy actions.
    init(report: String, including sale: MarketAdvice, cautions: [String] = [], counts: [String: CountedStack] = [:]) {
        text = report
        visitCode = sale.visitCode
        backupVisitCode = sale.backupVisitCode
        harvest = nil
        timedQuote = sale.timedQuote
        pricedSale = sale.pricedSale
        self.cautions = cautions + sale.cautions
        self.counts = sale.counts.merging(counts) { _, later in later }
    }

    init(_ breakdown: HarvestBreakdown, evidence: String, recommendedExpiry: Date) {
        harvest = breakdown
        pricedSale = breakdown
        cautions = []
        counts = [:]
        timedQuote = breakdown.total.map { _ in TimedQuote(headline: breakdown.headline, endsAt: recommendedExpiry) }
        visitCode = breakdown.buyer
        backupVisitCode = breakdown.backupBuyer?.buyer
        text = breakdown.report(evidence: evidence)
    }
}

/// One comparison shared by the assistant's report and the editable harvest view.
public struct HarvestBreakdown: Equatable, Sendable {
    /// Another way to fund the same target from the same stacks if the buyer is unavailable.
    public struct Alternative: Equatable, Sendable {
        public let buyer: String?
        public let summary: String
        public let details: String
    }

    public struct Line: Equatable, Sendable {
        public let stack: String
        public let bid: String?
        public let proceeds: Int?
        let marketID: String?
        let unitPrice: Int?
        let destination: String?

        var report: String {
            guard let bid, let proceeds else { return "\(stack) · no confirmed bid" }
            return "\(stack) · \(bid) · \(proceeds) Dough"
        }
    }

    /// One way to sell these stacks, in numbers.
    public struct Route: Equatable, Sendable {
        /// The buyer to visit. Nil sells at home only.
        public let buyer: String?
        public let dough: Int
        /// Priced stacks that go to the buyer, and priced stacks that sell at home.
        public let away, atHome: Int
        /// Stacks without a confirmed bid on this route.
        public let unpriced: Int
        /// Units sold toward a target. Zero when the sale has none.
        public let units: Int
    }

    /// The routes behind the headline, so a card can draw them side by side instead of reading a sentence.
    public struct Routes: Equatable, Sendable {
        public let chosen: Route
        /// Selling at home only, when the chosen route travels.
        public let home: Route?
        /// Buyers compared: those with a confirmed bid on at least one of these stacks.
        public let buyers: Int
        public let target: Int?
    }

    public let headline: String
    public let buyer: String?
    public let total: String?
    public let lines: [Line]
    /// Nil when no stack has a confirmed bid, so there is nothing to compare.
    public let routes: Routes?
    public let comparison: String?
    public let backupBuyer: Alternative?
    public let homeAlternative: Alternative?
    public let warning: String?
    public let homeTime, endsAt: Date
    public let boardTime: Date?
    public let listings: Int

    func report(evidence: String) -> String {
        var result = [headline, total].compactMap { $0 }
        result += lines.map(\.report)
        result += [comparison, backupBuyer?.summary, backupBuyer?.details,
                   homeAlternative?.summary, homeAlternative?.details, warning].compactMap { $0 }
        let expiryLabel = boardTime == nil ? "Home bid expires: " : "Buyer comparison expires: "
        result += [evidence, expiryLabel + endsAt.ISO8601Format()]
        return result.joined(separator: "\n")
    }
}

private struct PricedStack {
    let id: String?
    let label: String
    let units: Int
    let home: Int?
    let buyers: [String: Int]
}

private struct SaleOption {
    let buyer: String?
    var units = 0
    var subtotal = 0
    var missing = 0
    var lines: [HarvestBreakdown.Line] = []

    var route: HarvestBreakdown.Route {
        let atHome = lines.filter { $0.destination == "home" }.count
        return .init(buyer: buyer, dough: subtotal, away: lines.count - missing - atHome, atHome: atHome,
                     unpriced: missing, units: units)
    }

    func alternative(target: Int, insteadOf visitUnits: Int, stacks: [PricedStack]) -> HarvestBreakdown.Alternative {
        let destination = buyer.map { "Try \($0) instead" } ?? "Stay home"
        let amount: String
        if subtotal < target { amount = "\(target - subtotal) Dough short on confirmed bids" }
        else if buyer == nil { amount = "\(units) units instead of \(visitUnits)" }
        else { amount = units == 1 ? "1 unit" : "\(units) units" }
        var details: [String]
        if buyer != nil {
            details = lines.map(\.report)
            details.append("From this sale · \(subtotal) Dough")
        } else {
            details = lines.filter { $0.proceeds != nil }.map(\.report)
            details.append(subtotal > 0 ? "Home proceeds · \(subtotal) Dough" : "No confirmed positive home bids for these stacks.")
            let missing = stacks.filter { $0.home == nil }.map(\.label)
            if !missing.isEmpty { details.append("Check missing home bids for " + missing.joined(separator: ", ") + ".") }
        }
        return .init(buyer: buyer, summary: "\(destination) · \(amount)", details: details.joined(separator: "\n"))
    }

    func improves(on other: Self, target: Int?) -> Bool {
        if let target {
            if subtotal < target || other.subtotal < target { return subtotal > other.subtotal }
            return units < other.units
        }
        return missing < other.missing || (missing == other.missing && subtotal > other.subtotal)
    }
}

/// A price is usable only when every row for this item at this destination agrees.
private func confirmed(_ prices: [Int?]) -> Int? {
    guard let first = prices.first, let value = first, prices.allSatisfy({ $0 == value }) else { return nil }
    return value
}

extension HomeShopReading {
    /// Find a sale plan using home and at most one buyer on the paired crop board.
    public func harvestReport(_ harvest: [HarvestStack], at now: Date = .now, exactItemIDs: Bool = false,
                              targetDough: Int? = nil, travel: SaleTravel = .init(), names: GameNames = .init()) -> String {
        harvestAdvice(harvest, at: now, exactItemIDs: exactItemIDs, targetDough: targetDough, travel: travel, names: names).text
    }

    public func harvestAdvice(_ harvest: [HarvestStack], at now: Date = .now, exactItemIDs: Bool = false,
                              targetDough: Int? = nil, travel: SaleTravel = .init(), names: GameNames = .init()) -> MarketAdvice {
        let source = "Starmigo home shop · \(observedAt.ISO8601Format())"
        let market = travel.homeOnly ? nil : board
        let evidence = [travel.note, source, market?.coverage].compactMap { $0 }.joined(separator: "\n")
        guard let homeEndsAt = self.endsAt, let endsAt = travel.homeOnly ? homeEndsAt : comparisonEnd,
              now < endsAt, observedAt <= now, (market?.observedAt ?? observedAt) <= now else {
            let refresh = travel.homeOnly ? "Refresh the shop before selling." : "Refresh the shop and board before choosing where to sell."
            return MarketAdvice("\(evidence)\n\(refresh)")
        }
        if market == nil && !travel.homeOnly {
            return MarketAdvice("\(source)\nOpen a shop and crop board from the same visit or choose to stay home.")
        }
        if let targetDough, targetDough <= 0 { return MarketAdvice("Enter a positive whole Dough target.") }
        guard !harvest.isEmpty && (exactItemIDs || harvest.count <= 100) else { return MarketAdvice("Enter between 1 and 100 crop stacks.") }
        var stacks: [PricedStack] = []
        var used = Set<String>()
        var uncertain = false
        var outsideFilter: [String] = []
        let listed = market?.offers ?? []
        for stack in harvest {
            let query = stack.crop.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, stack.quantity > 0 else { return MarketAdvice("Enter a crop and a positive whole number of units for each stack.") }
            let named: (String?) -> Bool = { $0?.caseInsensitiveCompare(query) == .orderedSame }
            // Skipping a buyer must not silently resolve an ambiguous crop to another grade.
            let exact = exactItemIDs || bids.contains { $0.itemID == query } || listed.contains { $0.itemID == query }
            let matches = Set(bids.filter { named($0.name) || named(names.bid($0)) }.compactMap(\.itemID)
                + listed.filter { named($0.name) || named(names.market($0.itemID, fallback: "")) }.map(\.itemID))
            if !exact && matches.count > 1 {
                return MarketAdvice("Choose the grade of \(query) by item ID: \(matches.sorted().joined(separator: ", ")).")
            }
            let id = exact ? query : matches.first
            let key = id.map { "id:" + $0 } ?? "name:" + query.lowercased()
            guard used.insert(key).inserted else { return MarketAdvice("Combine the quantities for \(query) into one stack.") }
            let home = bids.filter { id == nil ? ($0.itemID == nil && named($0.name)) : $0.itemID == id }
            let offers = listed.filter { $0.itemID == id }
            let price = confirmed(home.map(\.unitPrice))
            let eligible = offers.filter { !travel.skipped.contains($0.code) }
            let groups = Dictionary(grouping: eligible, by: \.code)
            let buyers = groups.compactMapValues { confirmed($0.map(\.unitPrice)) }
            uncertain = uncertain || buyers.count < groups.count || (home.count > 1 && price == nil)
            let name = names.market(id, fallback: home.compactMap(\.name).first ?? offers.compactMap(\.name).first ?? query)
            let label = id.map { "\(name) [\($0)]" } ?? name
            if let id, market?.leavesAwayBidsUnchecked(for: id) == true { outsideFilter.append(label) }
            stacks.append(PricedStack(id: id, label: label, units: stack.quantity, home: price, buyers: buyers))
        }
        guard let home = saleOption(stacks, buyer: nil, target: targetDough) else { return MarketAdvice("The harvest total is too large. Compare fewer units.") }
        var best = home
        var backup = home
        let buyers = Set(stacks.flatMap { $0.buyers.keys })
        for buyer in buyers.sorted() {
            guard let option = saleOption(stacks, buyer: buyer, target: targetDough) else { return MarketAdvice("The harvest total is too large. Compare fewer units.") }
            if option.improves(on: best, target: targetDough) {
                backup = best
                best = option
            } else if targetDough != nil && option.improves(on: backup, target: targetDough) {
                backup = option
            }
        }
        let headline: String
        if best.missing == stacks.count { headline = "Check the missing bids before selling." }
        else if targetDough != nil && best.subtotal == 0 { headline = "No positive bids for this target." }
        else { headline = best.buyer.map { "Check buyer \($0) before traveling." } ?? "Sell the priced stacks at home." }
        let total = best.missing == stacks.count ? nil :
            "\(best.missing == 0 ? "Total" : "Known subtotal"): \(best.subtotal) Dough"
        var comparison: String?
        var homeAlternative: HarvestBreakdown.Alternative?
        var backupBuyer: HarvestBreakdown.Alternative?
        if let targetDough {
            if best.buyer != nil {
                homeAlternative = home.alternative(target: targetDough, insteadOf: best.units, stacks: stacks)
                if backup.buyer != nil {
                    backupBuyer = backup.alternative(target: targetDough, insteadOf: best.units, stacks: stacks)
                }
            }
            if best.subtotal >= targetDough {
                let quantity = best.units == 1 ? "1 unit" : "\(best.units) units"
                let difference = best.subtotal == targetDough ? "exact amount" : "\(best.subtotal - targetDough) Dough over"
                comparison = "Target \(targetDough) Dough · \(quantity) · \(difference)."
            } else {
                comparison = "Target \(targetDough) Dough · still short by \(targetDough - best.subtotal) on confirmed bids."
            }
        } else if best.buyer != nil {
            comparison = home.missing == 0 ? "All at home: \(home.subtotal) Dough · gain: \(best.subtotal - home.subtotal) Dough." :
                "At home: \(home.subtotal) Dough priced · \(home.missing) unpriced \(home.missing == 1 ? "stack" : "stacks")."
        }
        var warnings: [String] = []
        if uncertain { warnings.append("Conflicting or incomplete bids were excluded.") }
        if !outsideFilter.isEmpty {
            warnings.append("The saved board filter leaves away bids unchecked for " + outsideFilter.joined(separator: ", ") + ".")
        }
        let routes = best.lines.contains { $0.proceeds != nil }
            ? HarvestBreakdown.Routes(chosen: best.route, home: best.buyer == nil ? nil : home.route,
                                      buyers: buyers.count, target: targetDough)
            : nil
        return MarketAdvice(HarvestBreakdown(headline: headline, buyer: best.buyer, total: total, lines: best.lines,
            routes: routes, comparison: comparison, backupBuyer: backupBuyer, homeAlternative: homeAlternative,
            warning: warnings.isEmpty ? nil : warnings.joined(separator: "\n"),
            homeTime: observedAt, endsAt: endsAt, boardTime: market?.observedAt, listings: market?.rowsSeen ?? 0),
            evidence: evidence, recommendedExpiry: best.buyer == nil ? homeEndsAt : endsAt)
    }

    private func saleOption(_ stacks: [PricedStack], buyer: String?, target: Int?) -> SaleOption? {
        var result = SaleOption(buyer: buyer)
        var bids = stacks.map { stack -> (stack: PricedStack, price: Int?, location: String) in
            if let buyer, let away = stack.buyers[buyer], stack.home.map({ away > $0 }) ?? true {
                return (stack, away, buyer)
            }
            return (stack, stack.home, "home")
        }
        // For a fixed route, the most valuable n units give the upper bound for any n-unit sale.
        if target != nil { bids.sort { ($0.price ?? -1) > ($1.price ?? -1) } }
        for (stack, price, location) in bids {
            if let target, result.subtotal >= target { break }
            guard let price else {
                result.lines.append(.init(stack: "\(stack.units) × \(stack.label)", bid: nil, proceeds: nil, marketID: stack.id, unitPrice: nil, destination: nil))
                result.missing += 1
                continue
            }
            var units = stack.units
            if let target {
                guard price > 0 else { continue }
                units = min(units, 1 + (target - result.subtotal - 1) / price)
                result.units += units
            }
            let (proceeds, overflow) = price.multipliedReportingOverflow(by: units)
            let (subtotal, sumOverflow) = result.subtotal.addingReportingOverflow(proceeds)
            guard !overflow, !sumOverflow else { return nil }
            result.subtotal = subtotal
            result.lines.append(.init(stack: "\(units) × \(stack.label)", bid: "\(location) at \(price) each", proceeds: proceeds,
                                      marketID: stack.id, unitPrice: price, destination: location))
        }
        return result
    }
}
