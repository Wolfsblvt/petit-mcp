import Foundation

extension MarketAdvice {
    /// Where to sell, as a card. Nil when no comparison was made, so the words alone carry the reason.
    public func card(samplePrices: Bool = false) -> AnswerCard? {
        guard let sale = pricedSale else { return nil }
        let rows = sale.lines.map { line -> AnswerCard.Row in
            var details: [AnswerCard.Detail] = []
            if let price = line.unitPrice, let destination = line.destination {
                // The comparison names the player's own shop "home" and every other destination by its Star Code.
                details.append(.init(destination == "home" ? "At home · \(price) Dough each" : "Buyer \(destination) · \(price) Dough each"))
            }
            if let id = line.marketID, let count = counts[id] {
                let kept = count.kept > 0 ? " · keeping \(count.kept)" : ""
                details.append(.init("\(count.counted) in the bag\(kept)", counted: count.observedAt))
            }
            return .init(line.stack, mark: line.proceeds == nil ? .check : .ready,
                         value: line.proceeds.map { "\($0) Dough" } ?? "No confirmed bid", details: details)
        }
        var compared: [AnswerCard.Row] = []
        if let comparison = sale.comparison { compared.append(.init(comparison)) }
        for option in [sale.backupBuyer, sale.homeAlternative].compactMap({ $0 }) {
            compared.append(AnswerCard.Row(option.summary,
                                           details: option.details.split(separator: "\n").map { AnswerCard.Detail(String($0)) }))
        }
        var evidence = [AnswerCard.Evidence("Home shop read", sale.homeTime)]
        if let board = sale.boardTime {
            evidence.append(.init("Crop board read · \(sale.listings) \(sale.listings == 1 ? "listing" : "listings")", board))
        }
        if let oldest = counts.values.map(\.observedAt).min() { evidence.append(.init("Oldest bag count", oldest)) }
        var actions: [AnswerCard.Action] = []
        if let code = sale.buyer { actions.append(.copyBuyerCode(code)) }
        if let code = sale.backupBuyer?.buyer { actions.append(.copyBackupCode(code)) }
        actions.append(.openMarket)
        if !counts.isEmpty { actions.append(.countBag) }
        let warnings = sale.warning.map { $0.split(separator: "\n").map(String.init) } ?? []
        return AnswerCard(
            kind: .sale, eyebrow: "Where to sell", headline: sale.headline, figure: sale.total,
            summary: samplePrices ? ["Sample prices at the time of the reading."] : [],
            sections: [AnswerCard.Section("What to sell", rows: rows), AnswerCard.Section("Compared with", rows: compared)],
            cautions: cautions + warnings, evidence: evidence,
            // A sample reading is a fixed moment. Its prices neither run out nor stay current.
            expires: samplePrices ? nil : AnswerCard.Expiry(sale.boardTime == nil ? "Home bid ends" : "Buyer comparison ends", sale.endsAt),
            actions: actions)
    }
}

extension AnswerCard {
    /// A recipe with its ingredient list. After a bag check, each slot shows what the dated counts cover.
    ///
    /// - Parameters:
    ///   - packing: The bag check for this answer. Nil when only the recipe was read.
    ///   - largestBatch: Full crafts the counts cover, when the operation worked it out.
    ///   - notes: What the operation said about this check, such as a preview that saves nothing.
    ///   - savedGoal: The saved goal this recipe was read from, for the goal's own bag page.
    public static func recipe(_ recipe: SavedRecipe, packing: RecipePacking? = nil, largestBatch: Int? = nil,
                              notes: [String] = [], savedGoal: UUID? = nil) -> AnswerCard {
        var summary = [recipe.station.map { "Cooked in: " + $0 }, recipe.quality.map { "Quality: " + $0 }].compactMap { $0 }
        summary += notes
        var evidence: [Evidence] = []
        if savedGoal != nil { evidence.append(.init("Recipe saved on this device", recipe.savedAt)) }
        else if recipe.source != nil { evidence.append(.init("Miracle Parade recipe catalogue", nil)) }
        var actions = [Action.openRecipes]
        if let savedGoal { actions.insert(.checkGoalBag(savedGoal), at: 0) }
        guard let packing, let checklist = packing.checklist else {
            var cautions = recipe.ingredients.isEmpty ? ["No ingredient list was supplied."] : []
            // A check that could not run says why. The list above it is still the recipe.
            if let packing { cautions.append(packing.nextAction) }
            return AnswerCard(kind: .recipe, eyebrow: recipe.isMaterialCraft ? "Crafting recipe" : "Recipe", headline: recipe.title,
                              summary: summary, sections: [Section("Ingredients", rows: recipe.ingredients.map { Row($0) })],
                              cautions: cautions, evidence: evidence, actions: actions)
        }
        let sections = checklist.groups.map { group -> Section in
            Section(checklist.groups.count > 1 ? group.label : "Ingredients", rows: group.slots.map { slot -> Row in
                guard let needed = slot.needed else { return Row(slot.label, mark: .check, value: "Check in game") }
                var details = slot.stacks.map { stack -> Detail in
                    Detail("Keep \(stack.kept) × \(stack.title) · \(stack.counted) counted · \(stack.source)", counted: stack.observedAt)
                }
                if slot.missing > 0 {
                    details.append(.init(checklist.hasUncheckedOptions
                        ? "Look for \(slot.missing) more. Some alternatives are uncounted or unlisted."
                        : "Still need \(slot.missing)."))
                }
                let mark: Mark = slot.missing == 0 ? .ready : checklist.hasUncheckedOptions ? .check : .short
                return Row(slot.label, mark: mark, value: "\(slot.allocated) of \(needed)", details: details)
            })
        }
        if let oldest = checklist.oldestCount { evidence.insert(.init("Oldest count used", oldest), at: 0) }
        return AnswerCard(kind: .recipe, eyebrow: "Bag check", headline: checklist.headline,
                          figure: largestBatch.map { "Enough for \($0)" }, summary: summary, sections: sections,
                          cautions: checklist.cautions, evidence: evidence, actions: actions)
    }
}

extension NeighborGuide.GiftRoundPlan {
    /// Who gets what and what to pack. Nil until at least one stop is named.
    public var card: AnswerCard? {
        guard !stops.isEmpty || !needsGiftCheck.isEmpty else { return nil }
        func row(_ stop: Stop) -> AnswerCard.Row {
            var details = [AnswerCard.Detail(stop.step.line, counted: stop.step.countedAt)]
            if let swap = stop.step.swap { details.append(.init(swap)) }
            let ready = stop.step.readiness == .packed || stop.step.readiness == .cook
            return .init(stop.heading, mark: ready ? .ready : .check, details: details)
        }
        let packed = stops.filter { $0.step.readiness == .packed }.count
        let cooked = stops.filter { $0.step.readiness == .cook }.count
        let open = stops.count + needsGiftCheck.count - packed - cooked
        let ready = packed + cooked
        let headline = switch ready {
        case 0: "No gift is confirmed yet"
        case 1: "1 gift is ready to bring"
        default: "\(ready) gifts are ready to bring"
        }
        let tally = [packed > 0 ? "\(packed) from the bag" : nil, cooked > 0 ? "\(cooked) to cook" : nil,
                     open > 0 ? "\(open) to check" : nil].compactMap { $0 }.joined(separator: " · ")
        var evidence = [AnswerCard.Evidence(standing.rosterSource.map { "Roster · " + $0 } ?? "Roster", standing.rosterReadAt)]
        if let since = standing.giftsCheckedSince { evidence.append(.init("Gift reports checked since", since)) }
        if let oldest = standing.oldestCount { evidence.append(.init("Oldest bag count", oldest)) }
        return AnswerCard(
            kind: .giftRound, eyebrow: "Gift round", headline: headline, summary: [tally],
            sections: [AnswerCard.Section("Pack from the bag", rows: standing.pack.map { AnswerCard.Row($0) }),
                       AnswerCard.Section("Stops", rows: stops.map(row)),
                       AnswerCard.Section("Check these reports first", rows: needsGiftCheck.map(row)),
                       AnswerCard.Section("Already given this round", rows: standing.alreadyGiven.map { AnswerCard.Row($0) })],
            cautions: standing.cautions, evidence: evidence, actions: [.openGifts, .countBag])
    }
}
