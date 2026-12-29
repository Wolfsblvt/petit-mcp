import Foundation

/// One dated stack, keyed by its market ID in the crop bag or its catalogue ID in the ingredient bag.
public struct BagCrop: Codable, Equatable, Sendable, Identifiable {
    public let itemID: String
    public let name: String?
    public let quantity: Int
    public let observedAt: Date
    /// `thisCheck` exists only in a projected plan for one answer. The journal never stores it.
    public enum Origin: String, Codable, Sendable { case screenshot, automaticScreenshot, thisCheck = "this_check" }
    public internal(set) var origin: Origin? = nil
    /// Only a player-labelled backpack slot has a local visual reference. The source picture stays separate.
    public internal(set) var iconSample: Data? = nil
    /// The public catalogue ID of a confirmed harvest grade, separate from its market ID.
    public internal(set) var catalogueItemID: String? = nil
    public var isPersonalItem: Bool { itemID.hasPrefix("personal.") }
    public var sourceLabel: String { sourceLabel(copy: .tool) }

    /// Describe the evidence behind the displayed count.
    public func sourceLabel(copy: AdviceLanguage) -> String {
        switch origin {
        case .screenshot: copy.core("confirmed screenshot")
        case .automaticScreenshot: copy.core("automatically read from screenshot")
        case .thisCheck: copy.core("your count for this check, not saved")
        case nil: copy.core("player count")
        }
    }
    public var id: String { itemID }
    public var label: String { name ?? itemID }
}

extension PlayGoals {
    public var namedStacks: [BagCrop] { ingredientBag.filter(\.isPersonalItem) }

    /// Recorded ingredients and gifts keyed by catalogue ID, independent of the market crop bag.
    public var recordedIngredients: [BagCrop] { ingredientBag.filter { !$0.isPersonalItem } }

    /// Everything with a saved count, including a reported zero.
    var countedItemIDs: Set<String> { Set((ingredientBag + cropBag).map { $0.catalogueItemID ?? $0.itemID }) }

    /// A later count of a linked market grade replaces its ingredient count, including a reported zero.
    var latestCatalogueStacks: [String: BagCrop] {
        var latest: [String: BagCrop] = [:]
        for stack in recordedIngredients + cropBag {
            let id = stack.catalogueItemID ?? stack.itemID
            guard RecipeGuide.isGatheringItemID(id), !id.hasPrefix("currency.") else { continue }
            if let previous = latest[id], previous.observedAt > stack.observedAt { continue }
            latest[id] = stack
        }
        return latest
    }

    public var backpackReport: String { backpackReport(names: .init()) }

    public func backpackReport(names: GameNames) -> String {
        let crops = cropBag.map { crop in
            stackReport(crop, displayName: names.stack(crop))
        }
        var lines = [crops.isEmpty ? "No crop counts recorded for this planet." :
                     (["Player-reported crop bag"] + crops).joined(separator: "\n")]
        let ingredients = recordedIngredients
        if !ingredients.isEmpty {
            lines.append("Recorded ingredients and gifts · catalogue IDs")
            lines += ingredients.map { stackReport($0, ingredientID: $0.itemID, displayName: names.stack($0)) }
        }
        let named = namedStacks
        if !named.isEmpty {
            lines.append("Other backpack items · personal labels only, no confirmed catalogue match")
            lines += named.map { "\($0.label) × \($0.quantity) · \($0.observedAt.ISO8601Format()) · \($0.sourceLabel)" }
        }
        return lines.joined(separator: "\n")
    }

    /// Word a saved Bag read with the same dated counts and recount warnings as the tool.
    public func playerBackpackReport(names: GameNames) -> String {
        let copy = AdviceLanguage.player
        var lines = [copy.core(cropBag.isEmpty ? "No crop counts recorded for this planet." : "Player-reported crop bag")]
        lines += cropBag.map { cropReport($0, names: names, copy: copy) }
        if !recordedIngredients.isEmpty {
            lines.append(copy.core("Recorded ingredients and gifts"))
            lines += recordedIngredients.map { stackReport($0, ingredientID: $0.itemID, displayName: names.playerStack($0), copy: copy) }
        }
        if !namedStacks.isEmpty {
            lines.append(copy.core("Other Bag items · Your own labels, with no confirmed catalogue match"))
            lines += namedStacks.map { stackReport($0, copy: copy) }
        }
        return lines.joined(separator: "\n")
    }

    /// A completed activity may have spent a stack. Its completion alone cannot tell us how much.
    public func needsRecount(_ stack: BagCrop, ingredientID: String? = nil, ingredientName: String? = nil) -> Bool {
        // A count given for this answer is already the player's current figure.
        guard stack.quantity > 0, stack.origin != .thisCheck else { return false }
        if possibleGiftUse(of: stack, ingredientID: ingredientID, ingredientName: ingredientName) != nil { return true }
        return goals.contains { goal in
            guard goal.completed, let finished = goal.packingFinishedAt, finished > stack.observedAt else { return false }
            return goal.packingItems.contains { item in
                if item.id == ingredientID { return true }
                return stack.itemID != ingredientID && goal.marketIDs?[item.id] == stack.itemID
            }
        }
    }

    func possibleGiftUse(of stack: BagCrop, ingredientID: String?, ingredientName: String? = nil,
                         at now: Date = .now) -> ReportedGift? {
        guard stack.origin != .thisCheck else { return nil }
        let labels = [stack.itemID, stack.label] + [ingredientID, ingredientName, stack.catalogueItemID].compactMap { $0 }
        return giftReports.first { $0.timing.hasBegun(by: now) && $0.timing.mayFollow(stack.observedAt) && $0.matches(items: labels) }
    }

    /// Keep observations visible while excluding uncertain stacks from a current comparison.
    public func countWarning(_ stack: BagCrop, ingredientID: String, ingredientName: String?,
                             at date: Date = .now, copy: AdviceLanguage = .tool) -> String? {
        if stack.observedAt > date { return copy.core("Check the count dated after this plan.") }
        if needsRecount(stack, ingredientID: ingredientID, ingredientName: ingredientName) {
            return copy.core("Recount after finishing a recipe or gift.")
        }
        return nil
    }

    public var bagReport: String {
        guard !cropBag.isEmpty else { return "No crop counts recorded for this planet." }
        return (["Player-reported crop bag"] + cropBag.map { cropReport($0) }).joined(separator: "\n")
    }

    /// Keep a stack's date and recount warning with the quantity in a focused answer.
    func cropReport(_ crop: BagCrop, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        stackReport(crop, displayName: copy == .player ? names.playerStack(crop) : names.stack(crop), copy: copy)
    }

    private func stackReport(_ stack: BagCrop, ingredientID: String? = nil, displayName: String? = nil, copy: AdviceLanguage = .tool) -> String {
        let item = ingredientID ?? stack.catalogueItemID
        let check: String
        if stack.quantity > 0, let gift = possibleGiftUse(of: stack, ingredientID: item) {
            check = copy.core(" · Recount after the reported gift for %@. The remaining quantity is unknown.", gift.timing.description)
        } else {
            check = needsRecount(stack, ingredientID: item)
                ? copy.core(" · Recount after finishing a recipe or gift. The remaining quantity is unknown.") : ""
        }
        if copy == .player {
            return copy.core("%@ · %@ counted · %@ · %@%@", displayName ?? stack.label, stack.quantity,
                             copy.stamp(stack.observedAt), stack.sourceLabel(copy: copy), check)
        }
        let reference = stack.catalogueItemID.map { " · catalogue \($0)" } ?? ""
        return copy.core("%@ [%@] · %@ counted · %@ · %@%@%@", displayName ?? stack.label, stack.itemID, stack.quantity, copy.stamp(stack.observedAt), stack.sourceLabel(copy: copy), reference, check)
    }

    public var openPackingGoals: [PlayGoal] {
        goals.filter { $0.packingTarget != nil }
    }

    /// Lead an earning guide with saved evidence, including stacks that have no confirmed market grade.
    public func earningReport(shop: HomeShopReading?, at now: Date) -> String {
        let (plan, warning) = planningBag(at: now)
        let linked = Set(plan.cropBag.compactMap(\.catalogueItemID))
        let other = plan.recordedIngredients.filter { !$0.itemID.hasPrefix("currency.") && $0.quantity > 0 &&
            !linked.contains($0.itemID) }
        guard !plan.cropBag.isEmpty || !other.isEmpty || warning != nil else { return "" }
        var lines = ["Your counted bag · check current stock before selling."]
        if let warning { lines.append(warning) }
        if !plan.cropBag.isEmpty {
            if shop != nil { lines.append("Saved Starmigo display on this device · no planet ID.") }
            let sale = plan.bagSale(using: shop, reserveGoalIDs: Set(plan.openPackingGoals.map(\.id)), at: now)
            lines.append(sale)
            if !plan.openPackingGoals.isEmpty { lines.append("Check open recipes and gifts before selling any surplus.") }
        }
        if !other.isEmpty {
            let held = plan.giftReserves(keeping: [:], otherGifts: plan.openPackingGoals.compactMap(\.giftVisit), at: now)
            lines += held.checks
            for stack in other {
                let keep = held.reserves[stack.itemID] ?? 0
                let count = plan.stackReport(stack, ingredientID: stack.itemID)
                lines.append(count + (keep > 0 ? " · keep \(keep) for open plans" : ""))
            }
            lines.append("Check grades and normal sell prices for these stacks before choosing what to sell.")
        }
        return lines.joined(separator: "\n")
    }

    /// Protect selected later goals without changing the visit or packing a scheduled goal twice.
    public func bagSaleAdvice(using shop: HomeShopReading?, keep: [String: Int] = [:],
                              reserveVisit: Bool = true, availableMinutes: Int? = nil,
                              skipping ids: Set<UUID> = [], firstGoalID: UUID? = nil,
                              reserveGoalIDs: Set<UUID> = [],
                              at now: Date = .now, targetDough: Int? = nil, travel: SaleTravel = .init(),
                              confirmedBy stockDate: Date? = nil, names: GameNames = .init(),
                              language: AdviceLanguage = .tool) -> MarketAdvice {
        let visit = agenda(availableMinutes: availableMinutes, skipping: ids, firstGoalID: firstGoalID,
                           reserveGoalIDs: reserveGoalIDs)
        let open = openPackingGoals
        guard reserveGoalIDs.isSubset(of: Set(open.map(\.id))) else {
            return MarketAdvice(language.core("Choose open recipe or gift goals from this planet before pricing."))
        }
        let extra = reserveVisit ? visit.keptForLater : open.filter { reserveGoalIDs.contains($0.id) }
        let orders = reserveVisit ? visit.recipeOrders : extra.filter { $0.recipe != nil }.map { ($0.id, $0.batchSize) }
        let gifts = reserveVisit ? visit.giftGoals : extra.filter { $0.giftVisit != nil }.map(\.id)
        let advice: MarketAdvice
        if !orders.isEmpty || !gifts.isEmpty {
            let packing = packRecipes(orders, giftGoals: gifts, confirmedBy: stockDate, at: now, names: names)
            advice = packing.saleAdvice(in: self, using: shop, keep: keep, at: now, targetDough: targetDough, travel: travel,
                                       confirmedBy: stockDate, names: names, language: language)
        } else {
            advice = priceSurplus(using: shop, keep: keep, at: now, targetDough: targetDough, travel: travel,
                                  confirmedBy: stockDate, names: names, language: language)
        }
        var notes: [String] = []
        var cautions: [String] = []
        let unpriced = harvestCountsWithoutMarketGrade.filter { $0.quantity > 0 }.map(\.itemID)
        if !unpriced.isEmpty {
            let check = language.core("Check the market grade before pricing these catalogue counts: ") + unpriced.joined(separator: ", ") + "."
            notes.append(check)
            cautions.append(check)
        }
        if reserveVisit, let notice = visit.firstChoiceNotice(firstGoalID, names: names) { notes.append(notice) }
        if !extra.isEmpty { notes.append(language.core("Also packing for: ") + extra.map(names.goal).joined(separator: ", ")) }
        let packed = Set(orders.map { $0.0 } + gifts)
        let omitted = open.filter { !packed.contains($0.id) }
        if !omitted.isEmpty {
            let excluded = language.core("Open recipe or gift goals excluded from this estimate: %@.", omitted.count)
            notes.append(excluded)
            cautions.append(excluded)
            for goal in omitted {
                let crops = cropBag.filter { goal.canUseCrop($0.itemID) }.map { "\(names.stack($0)) [\($0.itemID)]" }
                let options = crops.isEmpty ? "" : language.core(" · Can use ") + crops.joined(separator: ", ")
                notes.append(language.core("Not packed · ") + names.goal(goal) + options)
            }
        }
        guard !notes.isEmpty else { return advice }
        return MarketAdvice(report: (notes + [advice.text]).joined(separator: "\n"), including: advice, cautions: cautions)
    }

    public func bagSale(using shop: HomeShopReading?, keep: [String: Int] = [:],
                        reserveVisit: Bool = true, availableMinutes: Int? = nil,
                        skipping ids: Set<UUID> = [], firstGoalID: UUID? = nil,
                        reserveGoalIDs: Set<UUID> = [],
                        at now: Date = .now, targetDough: Int? = nil, travel: SaleTravel = .init(), names: GameNames = .init()) -> String {
        bagSaleAdvice(using: shop, keep: keep, reserveVisit: reserveVisit, availableMinutes: availableMinutes,
                      skipping: ids, firstGoalID: firstGoalID, reserveGoalIDs: reserveGoalIDs,
                      at: now, targetDough: targetDough, travel: travel, names: names).text
    }

    static func packingReasons(_ uses: [String: Int], copy: AdviceLanguage = .tool) -> [String] {
        uses.sorted { $0.key < $1.key }.map { copy.core("%@ for %@", $0.value, $0.key) }
    }

    func priceSurplus(using shop: HomeShopReading?, keep: [String: Int], packed: [String: [String: Int]] = [:],
                      at now: Date, targetDough: Int? = nil, travel: SaleTravel = .init(),
                      confirmedBy stockDate: Date? = nil, names: GameNames = .init(),
                      language: AdviceLanguage = .tool) -> MarketAdvice {
        let bag = cropBag
        guard !bag.isEmpty else {
            return MarketAdvice(harvestCountsWithoutMarketGrade.isEmpty ? bagReport
                                : language.core("No recorded crop count has a confirmed market grade for this estimate."))
        }
        let ids = Set(bag.map(\.itemID))
        guard keep.allSatisfy({ ids.contains($0.key) && $0.value >= 0 }) else {
            return MarketAdvice(language.core("Use recorded crop IDs and nonnegative whole quantities to keep."))
        }
        var stacks: [HarvestStack] = []
        var recheck: [String] = []
        var lines: [String] = []
        var cautions: [String] = []
        var counts: [String: MarketAdvice.CountedStack] = [:]
        for crop in bag {
            let label = language == .player ? names.playerStack(crop) : names.stack(crop)
            let countedLabel = language == .player ? label : "\(label) [\(crop.itemID)]"
            // A confirmed grade link lets a later desktop import supersede the market count without losing its grade ID.
            let observation = crop.catalogueItemID.flatMap { id in
                count(for: RecipeIngredient(id: id, name: crop.label), marketID: crop.itemID)
            } ?? crop
            let uses = packed[crop.itemID] ?? [:]
            let allocated = uses.values.reduce(0, +)
            let minimum = keep[crop.itemID] ?? 0
            let reserve = min(observation.quantity, max(minimum, allocated))
            let surplus = observation.quantity - reserve
            let recount = needsRecount(observation, ingredientID: crop.catalogueItemID, ingredientName: crop.label)
            // Practice prices keep their recorded time. A count the player has already made still applies.
            let later = observation.observedAt > (stockDate ?? max(now, .now))
            if later || (stockDate != nil && recount) {
                let reason = later ? language.core("the count is newer than the comparison") : language.core("a later recipe or gift may have used this stack")
                lines.append(language.core("%@ · %@ counted · %@ · recheck because %@.", countedLabel, observation.quantity, observation.observedAt.ISO8601Format(), reason)
                             + (reserve > 0 ? language.core(" You set aside %@ from this count.", reserve) : ""))
                cautions.append(language.core("%@ is left out. Recheck it because %@.", label, reason))
                continue
            }
            if surplus > 0 {
                stacks.append(HarvestStack(crop: crop.itemID, quantity: surplus))
                counts[crop.itemID] = .init(counted: observation.quantity, kept: reserve, observedAt: observation.observedAt,
                                            needsRecount: recount)
                if recount { recheck.append(label) }
            }
            lines.append(language.core("%@ · %@ counted · keep %@ · %@ available · %@", countedLabel, observation.quantity, reserve, surplus, observation.observedAt.ISO8601Format()))
            var reasons = Self.packingReasons(uses)
            if recount && surplus == 0 { reasons.append(language.core("Recount before relying on this reserve")) }
            if minimum > observation.quantity {
                if reserve > allocated && allocated > 0 { reasons.append(language.core("%@ extra kept", reserve - allocated)) }
                reasons.append(language.core("%@ short of your minimum of %@", minimum - reserve, minimum))
            } else if minimum > 0 {
                if allocated == 0 {
                    reasons.append(language.core("Your minimum of %@", minimum))
                } else if allocated < minimum {
                    reasons.append(language.core("%@ extra to reach your minimum of %@", reserve - allocated, minimum))
                } else {
                    reasons.append(language.core("Already covers your minimum of %@", minimum))
                }
            }
            if !reasons.isEmpty { lines.append("  " + reasons.joined(separator: " · ")) }
        }
        var summary: [String] = []
        if !recheck.isEmpty {
            summary.append(language.core("Recheck before selling: ") + recheck.joined(separator: ", ")
                           + language.core(". You may have used some for a recipe or gift. This estimate assumes the counts still match."))
        }
        let advice: MarketAdvice
        if stacks.isEmpty { advice = MarketAdvice(language.core("No recorded surplus to sell.")) }
        else if var shop {
            var quoteTravel = travel
            let boardIsCurrent = shop.board.map { $0.observedAt <= now && now < (shop.comparisonEnd ?? now) } ?? false
            if !travel.homeOnly, !boardIsCurrent, shop.observedAt <= now, let end = shop.endsAt, now < end {
                shop.board = nil
                quoteTravel.homeOnly = true
                summary.append(language.core("Only home bids are included. Refresh the shop and crop board together to compare buyers."))
            }
            advice = shop.harvestAdvice(stacks, at: now, exactItemIDs: true, targetDough: targetDough,
                                        travel: quoteTravel, names: names, language: language)
        }
        else { advice = MarketAdvice(language.core("Open a dated shop in Home crop bids to price your surplus. Include the board to compare buyers.")) }
        let text = (summary + [advice.text, language.core("Player-reported counts for the selected planet")] + lines).joined(separator: "\n")
        return MarketAdvice(report: text, including: advice, cautions: summary + cautions, counts: counts)
    }
}
