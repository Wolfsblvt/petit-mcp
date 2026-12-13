import Foundation

/// One dated stack, keyed by its market ID in the crop bag or its catalogue ID in the ingredient bag.
public struct BagCrop: Codable, Equatable, Sendable, Identifiable {
    public let itemID: String
    public let name: String?
    public let quantity: Int
    public let observedAt: Date
    public enum Origin: String, Codable, Sendable { case screenshot }
    public internal(set) var origin: Origin? = nil
    public var sourceLabel: String { origin == .screenshot ? "confirmed screenshot" : "player count" }
    public var id: String { itemID }
    public var label: String { name ?? itemID }
}

extension PlayGoals {
    public var bagReport: String {
        guard !cropBag.isEmpty else { return "No crop counts recorded for this planet." }
        return (["Player-reported crop bag"] + cropBag.map {
            "\($0.label) [\($0.itemID)] · \($0.quantity) counted · \($0.observedAt.ISO8601Format()) · \($0.sourceLabel)"
        }).joined(separator: "\n")
    }

    /// Reserve one craft or gift per selected goal before comparing the remaining stacks.
    public func bagSaleAdvice(using shop: HomeShopReading?, keep: [String: Int] = [:],
                              reserveVisit: Bool = true, availableMinutes: Int? = nil,
                              skipping ids: Set<UUID> = [], at now: Date = .now) -> MarketAdvice {
        let visit = agenda(availableMinutes: availableMinutes, skipping: ids)
        let orders = visit.recipeOrders
        let gifts = visit.giftGoals
        let open = goals.filter { !$0.completed && ($0.recipe != nil || $0.giftVisit != nil) }
        let advice: MarketAdvice
        let omitted: Int
        if reserveVisit && (!orders.isEmpty || !gifts.isEmpty) {
            let packing = packRecipes(orders, giftGoals: gifts)
            advice = packing.saleAdvice(in: self, using: shop, keep: keep, at: now)
            omitted = open.count - orders.count - gifts.count
        } else {
            advice = priceSurplus(using: shop, keep: keep, at: now)
            omitted = open.count
        }
        guard omitted > 0 else { return advice }
        let note = "Open recipe or gift goals excluded from this estimate: \(omitted)."
        return MarketAdvice(note + "\n" + advice.text, visitCode: advice.visitCode)
    }

    public func bagSale(using shop: HomeShopReading?, keep: [String: Int] = [:],
                        reserveVisit: Bool = true, availableMinutes: Int? = nil,
                        skipping ids: Set<UUID> = [], at now: Date = .now) -> String {
        bagSaleAdvice(using: shop, keep: keep, reserveVisit: reserveVisit, availableMinutes: availableMinutes,
                      skipping: ids, at: now).text
    }

    func priceSurplus(using shop: HomeShopReading?, keep: [String: Int], packed: [String: Int] = [:], at now: Date) -> MarketAdvice {
        let bag = cropBag
        guard !bag.isEmpty else { return MarketAdvice(bagReport) }
        let ids = Set(bag.map(\.itemID))
        guard keep.allSatisfy({ ids.contains($0.key) && $0.value >= 0 }) else {
            return MarketAdvice("Use recorded crop IDs and nonnegative whole quantities to keep.")
        }
        var stacks: [HarvestStack] = []
        var lines: [String] = []
        for crop in bag {
            let minimum = max(keep[crop.itemID] ?? 0, packed[crop.itemID] ?? 0)
            let reserve = min(crop.quantity, minimum)
            let surplus = crop.quantity - reserve
            if surplus > 0 { stacks.append(HarvestStack(crop: crop.itemID, quantity: surplus)) }
            lines.append("\(crop.label) [\(crop.itemID)] · \(crop.quantity) counted · keep \(reserve) · \(surplus) available · \(crop.observedAt.ISO8601Format())")
        }
        let advice: MarketAdvice
        if stacks.isEmpty { advice = MarketAdvice("No recorded surplus to sell.") }
        else if let shop { advice = shop.harvestAdvice(stacks, at: now, exactItemIDs: true) }
        else { advice = MarketAdvice("Open a dated shop and board in Home crop bids to price your surplus.") }
        let text = ([advice.text, "Player-reported counts for the selected planet"] + lines).joined(separator: "\n")
        return MarketAdvice(text, visitCode: advice.visitCode)
    }
}
