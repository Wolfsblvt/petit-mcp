import Foundation

extension MarketAdvice {
    /// Where to sell, as a card. Nil when no comparison was made, so the words alone carry the reason.
    public func card(samplePrices: Bool = false, language: AdviceLanguage = .tool) -> AnswerCard? {
        guard let sale = pricedSale else { return nil }
        let rows = sale.lines.map { line -> AnswerCard.Row in
            var details: [AnswerCard.Detail] = []
            if let price = line.unitPrice, let destination = line.destination {
                // The comparison names the player's own shop "home" and every other destination by its Star Code.
                details.append(.init(destination == "home" ? language.core("At home · %@ Dough each", price) : language.core("Buyer %@ · %@ Dough each", destination, price)))
            }
            let count = line.marketID.flatMap { counts[$0] }
            if let count {
                let kept = count.kept > 0 ? language.core(" · keeping %@", count.kept) : ""
                details.append(.init(language.core("%@ in the bag%@", count.counted, kept), counted: count.observedAt))
                if count.needsRecount { details.append(.init(language.core("Recount before selling. A recipe or gift may have used some."))) }
            }
            // A priced stack is covered only while its count still stands.
            return .init(line.stack, mark: line.proceeds == nil || count?.needsRecount == true ? .check : .ready,
                         value: line.proceeds.map { language.core("%@ Dough", $0) } ?? language.core("No confirmed bid"), details: details)
        }
        let recounts = sale.lines.filter { line in line.marketID.flatMap { counts[$0] }?.needsRecount == true }.count
        let choice = sale.routes.map { $0.choice(boardRead: sale.boardTime != nil, recounts: recounts, language: language) }
        var compared: [AnswerCard.Row] = []
        // Without a target this sentence is the home total and the gain, which the two destinations already show.
        if let comparison = sale.comparison, choice == nil || sale.routes?.target != nil { compared.append(.init(comparison)) }
        for option in [sale.backupBuyer, sale.homeAlternative].compactMap({ $0 }) {
            compared.append(AnswerCard.Row(option.summary,
                                           details: option.details.split(separator: "\n").map { AnswerCard.Detail(String($0)) }))
        }
        var evidence = [AnswerCard.Evidence(language.core("Home shop read"), sale.homeTime)]
        if let board = sale.boardTime {
            let label = sale.listings == 1 ? language.core("Crop board read · 1 listing")
                : language.core("Crop board read · %@ listings", String(sale.listings))
            evidence.append(.init(label, board))
        }
        if let oldest = counts.values.map(\.observedAt).min() { evidence.append(.init(language.core(copy.core("Oldest bag count")), oldest)) }
        var actions: [AnswerCard.Action] = []
        if let code = sale.buyer { actions.append(.copyBuyerCode(code)) }
        if let code = sale.backupBuyer?.buyer { actions.append(.copyBackupCode(code)) }
        actions.append(.openMarket)
        let warnings = sale.warning.map { $0.split(separator: "\n").map(String.init) } ?? []
        return AnswerCard(
            kind: .sale, eyebrow: language.core("Where to sell"), headline: sale.headline, figure: sale.total,
            picture: choice.map { AnswerCard.Picture.choice($0) },
            summary: samplePrices ? [language.core("Sample prices at the time of the reading.")] : [],
            sections: [AnswerCard.Section(language.core("What to sell"), rows: rows), AnswerCard.Section(language.core("Compared with"), rows: compared)],
            cautions: cautions + warnings, evidence: evidence,
            // A sample reading is a fixed moment. Its prices neither run out nor stay current.
            expires: samplePrices ? nil : AnswerCard.Expiry(sale.boardTime == nil ? language.core("Home bid ends") : language.core("Buyer comparison ends"), sale.endsAt),
            actions: actions)
    }
}

extension HarvestBreakdown.Routes {
    /// Where the stacks can go, for the card to put side by side.
    ///
    /// The chosen route comes first. Beside it stands selling at home, or what a trip would add when home was chosen.
    /// With no buyer compared there is one destination and nothing beside it.
    ///
    /// - Parameters:
    ///   - boardRead: Whether a crop board took part in the comparison.
    ///   - recounts: Priced stacks whose count a later recipe or gift may have changed.
    func choice(boardRead: Bool, recounts: Int, language: AdviceLanguage = .tool) -> AnswerCard.Choice {
        func stacks(_ count: Int) -> String { count == 1 ? language.core("1 stack") : language.core("%@ stacks", count) }
        func units(_ count: Int) -> String { count == 1 ? language.core("1 unit") : language.core("%@ units", count) }
        // Toward a target only enough is sold, and a stack without a home bid stays unsold. Neither is "everything".
        func homeTitle(_ route: HarvestBreakdown.Route) -> String {
            target == nil && route.unpriced == 0 ? language.core("Everything at home") : language.core("At home")
        }
        func progress(_ route: HarvestBreakdown.Route) -> String? {
            guard let target else { return nil }
            return route.dough >= target ? units(route.units) + language.core(" sold") : language.core("%@ Dough short of %@", target - route.dough, target)
        }

        var notes: [String] = []
        let title: String
        if let buyer = chosen.buyer {
            title = chosen.atHome > 0 ? language.core("Split · home and %@", buyer) : language.core("Buyer %@", buyer)
            notes.append(stacks(chosen.away) + language.core(" with the buyer"))
            if chosen.atHome > 0 { notes.append(stacks(chosen.atHome) + language.core(" at home")) }
        } else {
            title = homeTitle(chosen)
            notes.append(language.core("No trip"))
        }
        if let progress = progress(chosen) { notes.append(progress) }
        if chosen.unpriced > 0 { notes.append(language.core("Known subtotal · ") + stacks(chosen.unpriced) + language.core(" without a bid")) }
        var first = AnswerCard.Choice.Option(title, amount: language.core("%@ Dough", chosen.dough), notes: notes)
        let doubts = if recounts == 0 { [String]() }
            else if recounts == 1 { [language.core("1 stack needs a recount. These totals assume the old count.")] }
            else { [language.core("%@ stacks need a recount. These totals assume the old count.", String(recounts))] }

        if let home {
            var other = AnswerCard.Choice.Option(homeTitle(home))
            if home.atHome == 0 {
                other.amount = language.core("No home bid")
            } else {
                other.amount = language.core("%@ Dough", home.dough)
                if let target {
                    if home.dough < target {
                        other.notes.append(language.core("%@ Dough short of %@", target - home.dough, target))
                    } else {
                        let more = home.units - chosen.units
                        other.notes.append(units(home.units) + language.core(" sold") + (more > 0 && chosen.dough >= target ? language.core(" · %@ more", more) : ""))
                    }
                } else if home.unpriced == chosen.unpriced {
                    // With the same stacks priced on both sides, the difference is the whole comparison.
                    other.notes.append(chosen.dough > home.dough ? language.core("%@ Dough less", chosen.dough - home.dough) : language.core("Same Dough"))
                }
                if home.unpriced > 0 { other.notes.append(stacks(home.unpriced) + language.core(" without a home bid")) }
            }
            other.notes.append(language.core("No trip"))
            if let target, chosen.dough >= target {
                first.badge = home.dough >= target ? language.core("Fewest units") : language.core("Reaches %@ Dough", target)
            } else {
                first.badge = language.core("Most Dough")
            }
            return .init([first, other], doubts: doubts)
        }
        guard buyers > 0 else {
            first.notes.append(boardRead ? language.core("No buyer on the crop board bids on these stacks") : language.core("Home bids only · no buyers compared"))
            return .init([first], doubts: doubts)
        }
        // Home was chosen over every buyer, so a trip adds nothing. Say that instead of repeating the amount.
        let reason: String
        if let target {
            reason = chosen.dough >= target ? language.core("No buyer compared reaches %@ Dough with fewer units", target)
                : language.core("No buyer compared raises more toward %@ Dough", target)
        } else {
            reason = buyers == 1 ? language.core("The 1 buyer compared pays no more for these stacks")
                : language.core("None of the %@ buyers compared pays more for these stacks", buyers)
        }
        first.badge = language.core("No trip needed")
        return .init([first, .init(language.core("With a buyer"), amount: language.core("No gain"), notes: [reason])], doubts: doubts)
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
                              notes: [String] = [], savedGoal: UUID? = nil, names: GameNames = .init(),
                              copy: AdviceLanguage = .tool) -> AnswerCard {
        var summary = [recipe.station.map { copy.core("Cooked in: %@", $0) }, recipe.quality.map { copy.core("Quality: %@", $0) }].compactMap { $0 }
        summary += notes
        var evidence: [Evidence] = []
        if savedGoal != nil { evidence.append(.init(copy.core("Recipe saved on this device"), recipe.savedAt)) }
        else if recipe.source != nil { evidence.append(.init(copy.core("Miracle Parade recipe catalogue"), nil)) }
        var actions = [Action.openRecipes]
        if let savedGoal { actions.insert(.checkGoalBag(savedGoal), at: 0) }
        // The recipe guide searches cooked dishes. A material craft has no entry there.
        let dish = recipe.isMaterialCraft ? nil : recipe.title
        guard let packing, let checklist = packing.checklist else {
            var cautions = recipe.ingredients.isEmpty ? [copy.core("No ingredient list was supplied.")] : []
            // A check that could not run says why. The list above it is still the recipe.
            if let packing { cautions.append(packing.nextAction) }
            var card = AnswerCard(kind: .recipe, eyebrow: recipe.isMaterialCraft ? copy.core("Crafting recipe") : copy.core("Recipe"), headline: copy == .player ? names.playerRecipe(recipe) : recipe.title,
                              summary: summary, sections: [Section(copy.core("Ingredients"), rows: (copy == .player ? names.playerIngredients(recipe, copy: copy) : recipe.ingredients).map { Row($0) })],
                              cautions: cautions, evidence: evidence, actions: actions)
            card.recipeName = dish
            return card
        }
        let sections = checklist.groups.map { group -> Section in
            Section(checklist.groups.count > 1 ? group.label : copy.core("Ingredients"), rows: group.slots.map { slot -> Row in
                guard let needed = slot.needed else { return Row(slot.label, mark: .check, value: copy.core("Check in game")) }
                var details = slot.stacks.map { stack -> Detail in
                    Detail(copy.core("Keep %@ × %@ · %@ counted · %@", stack.kept, stack.title, stack.counted, stack.source), counted: stack.observedAt)
                }
                if slot.missing > 0 {
                    details.append(.init(checklist.hasUncheckedOptions
                        ? copy.core("Look for %@ more. Some alternatives are uncounted or unlisted.", slot.missing)
                        : copy.core("Still need %@.", slot.missing)))
                }
                let mark: Mark = slot.missing == 0 ? .ready : checklist.hasUncheckedOptions ? .check : .short
                return Row(slot.label, mark: mark, value: copy.core("%@ of %@", slot.allocated, needed), details: details)
            })
        }
        if let oldest = checklist.oldestCount { evidence.insert(.init(copy.core("Oldest count used"), oldest), at: 0) }
        var card = AnswerCard(kind: .recipe, eyebrow: copy.core("Bag check"), headline: checklist.headline,
                          figure: largestBatch.flatMap { $0 > 0 ? copy.core("Enough for %@", $0) : nil }, summary: summary, sections: sections,
                          cautions: checklist.cautions, evidence: evidence, actions: actions)
        card.recipeName = dish
        return card
    }
}

extension NeighborGuide.GiftRoundPlan {
    /// Who gets what and what to pack. Nil until at least one stop is named.
    public var card: AnswerCard? { card(copy: .tool) }

    public func card(copy: AdviceLanguage) -> AnswerCard? {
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
        case 0: copy.core("No gift is confirmed yet")
        case 1: copy.core("1 gift is ready to bring")
        default: copy.core("%@ gifts are ready to bring", ready)
        }
        let tally = [packed > 0 ? copy.core("%@ from the bag", packed) : nil, cooked > 0 ? copy.core("%@ to cook", cooked) : nil,
                     open > 0 ? copy.core("%@ to check", open) : nil].compactMap { $0 }.joined(separator: " · ")
        var evidence = [AnswerCard.Evidence(standing.rosterSource.map { copy.core("Roster · %@", $0) } ?? copy.core("Roster"), standing.rosterReadAt)]
        if let since = standing.giftsCheckedSince { evidence.append(.init(copy.core("Gift reports checked since"), since)) }
        if let oldest = standing.oldestCount { evidence.append(.init(copy.core("Oldest bag count"), oldest)) }
        return AnswerCard(
            kind: .giftRound, eyebrow: copy.core("Gift round"), headline: headline, summary: [tally],
            sections: [AnswerCard.Section(copy.core("Pack from the bag"), rows: standing.pack.map { AnswerCard.Row($0) }),
                       AnswerCard.Section(copy.core("Stops"), rows: stops.map(row)),
                       AnswerCard.Section(copy.core("Check these reports first"), rows: needsGiftCheck.map(row)),
                       AnswerCard.Section(copy.core("Already given this round"), rows: standing.alreadyGiven.map { AnswerCard.Row($0) })],
            cautions: standing.cautions, evidence: evidence, actions: [.openGifts, .countBag])
    }
}
