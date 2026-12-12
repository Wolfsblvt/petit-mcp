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

    /// Compare only the surplus the player chose to sell, using their selected shop display.
    public func bagSale(using shop: HomeShopReading?, keep: [String: Int] = [:], at now: Date = .now) -> String {
        bagSaleAdvice(using: shop, keep: keep, at: now).text
    }

    public func bagSaleAdvice(using shop: HomeShopReading?, keep: [String: Int] = [:], at now: Date = .now) -> MarketAdvice {
        let bag = cropBag
        guard !bag.isEmpty else { return MarketAdvice(bagReport) }
        let ids = Set(bag.map(\.itemID))
        guard keep.allSatisfy({ ids.contains($0.key) && $0.value >= 0 }) else {
            return MarketAdvice("Use recorded crop IDs and nonnegative whole quantities to keep.")
        }
        var stacks: [HarvestStack] = []
        var lines: [String] = []
        for crop in bag {
            let reserve = min(crop.quantity, keep[crop.itemID] ?? 0)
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
