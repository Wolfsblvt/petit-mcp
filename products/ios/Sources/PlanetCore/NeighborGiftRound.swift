import Foundation

extension NeighborGuide {
    /// One shared stock allocation with separate provenance, delivery checks and actionable stops.
    public struct GiftRoundPlan: Sendable {
        /// A catalogue suggestion for a counted stack when residence has not been established.
        public struct BagIdea: Sendable {
            public let item: String
            public let neighbor: String
            public let countedAt: Date
        }

        /// The one thing the allocation settled for a stop.
        public struct Step: Sendable {
            public enum Readiness: Sendable {
                /// A counted stack is set aside for this stop.
                case packed
                /// The counted bag covers a learned dish.
                case cook
                /// A stack may have been spent since its count.
                case recount
                /// Nothing is confirmed. The line says what to look at.
                case check
            }

            public let readiness: Readiness
            public let line: String
            public let swap: String?
            /// The count this step relies on, when there is one.
            public let countedAt: Date?
        }

        public struct Stop: Identifiable, Sendable {
            public let name: String
            public let heading: String
            public let lines: [String]
            public let visit: Visit?
            public let suggestedGiftName: String?
            public let step: Step
            public var id: String { name }
        }

        /// Dated facts and warnings from `summary`, kept apart so a card need not read them back out of the text.
        public struct Standing: Sendable {
            public var rosterSource: String?
            public var rosterReadAt: Date?
            public var giftsCheckedSince: Date?
            public var oldestCount: Date?
            public var pack: [String] = []
            public var alreadyGiven: [String] = []
            public var cautions: [String] = []
        }

        public let summary: [String]
        public let alreadyReported: [String]
        public let stops: [Stop]
        public let needsGiftCheck: [Stop]
        public let notes: [String]
        public let firstBagIdea: BagIdea?
        public let standing: Standing
        public var text: String {
            let details = (stops + needsGiftCheck).flatMap { ["\n" + $0.heading] + $0.lines }
            return (summary + alreadyReported + details + notes).joined(separator: "\n")
        }
    }

    /// Preview a round from this planet's dated roster and reports. The catalogue receives only public slugs and IDs.
    public func giftRound(card: PlanetReading?, in plan: PlayGoals, recipes: RecipeGuide,
                          since cutoff: Date?, candidates: [String]? = nil, lowestFavorFirst: Bool = false,
                          limit: Int = 100, keeping requestedReserves: [String: Int] = [:], at now: Date = .now) async throws -> String {
        try await planGiftRound(card: card, in: plan, recipes: recipes, since: cutoff, candidates: candidates,
                                lowestFavorFirst: lowestFavorFirst, limit: limit, keeping: requestedReserves, at: now).text
    }

    /// Provide individual stops to the native guide while keeping the same allocation as the tool.
    public func planGiftRound(card: PlanetReading?, in plan: PlayGoals, recipes: RecipeGuide,
                              since cutoff: Date?, candidates: [String]? = nil, lowestFavorFirst: Bool = false,
                              limit: Int = 100, keeping requestedReserves: [String: Int] = [:], at now: Date = .now,
                              language: String = "eng", copy: AdviceLanguage = .tool) async throws -> GiftRoundPlan {
        let (dated, warning) = plan.planningBag(at: now, copy: copy)
        let roster = card.flatMap { $0.observedAt <= now ? $0.roster : nil }
        var seen = Set<String>()
        let names = (candidates ?? roster?.names ?? []).filter { seen.insert(ReportedVisit.nameKey($0)).inserted }
        var plan = dated
        if names.isEmpty && plan.cropBag.contains(where: { $0.catalogueItemID == nil && $0.quantity > 0 }) {
            let grades = (try? await reader.cropGrades(language: language)) ?? []
            try Task.checkCancellation()
            let byID = Dictionary(uniqueKeysWithValues: grades.map { ($0.itemID, $0.id) })
            plan.reportedCrops = dated.cropBag.map { crop in
                var linked = crop
                if linked.catalogueItemID == nil { linked.catalogueItemID = byID[crop.itemID] }
                return linked
            }
        }
        var lines = [copy.core("Neighbor gift round")]
        var standing = GiftRoundPlan.Standing(giftsCheckedSince: cutoff)
        // A warning goes to the report and to the card from one place.
        func caution(_ line: String, in lines: inout [String], _ standing: inout GiftRoundPlan.Standing) {
            lines.append(line)
            standing.cautions.append(line)
        }
        if let card, let roster {
            lines.append(copy.core("Saved roster · %@ · %@. Current presence and sign-in are unverified.", card.source, copy.stamp(card.observedAt)))
            standing.rosterSource = card.source
            standing.rosterReadAt = card.observedAt
            if let cutoff, card.observedAt < cutoff {
                caution(copy.core("The roster predates this gift round. Check who is present in game."), in: &lines, &standing)
            }
            let coverage = roster.coverage(copy: copy)
            if !coverage.isEmpty { lines.append(coverage) }
        } else if let card, card.observedAt > now {
            caution(copy.core("Check the roster observation time · %@. Use names confirmed in game.", copy.stamp(card.observedAt)), in: &lines, &standing)
        } else {
            caution(copy.core("No dated roster is available for this planet. Check the Planet Card and current presence."), in: &lines, &standing)
        }
        if candidates != nil { lines.append(copy.core("Using the supplied names, with favor from the saved Card where available.")) }
        if let cutoff {
            lines.append(copy.core("Gift reports checked since %@.", copy.stamp(cutoff)))
        } else {
            caution(copy.core("Game-day start unconfirmed. Verify gifts already given before using the plan."), in: &lines, &standing)
        }
        let ordered = candidates != nil && !lowestFavorFirst ? names :
            route(names, roster: roster, reports: plan.visits, lowestFavorFirst: lowestFavorFirst)
        if let warning = plan.laterGiftWarning(at: now, copy: copy) { caution(warning, in: &lines, &standing) }
        var eligible: [String] = []
        var pending: [String] = []
        var reported: [String] = []
        for name in ordered {
            switch cutoff.map({ plan.giftTiming(for: name, since: $0, through: now) }) ?? .unreported {
            case .unreported: eligible.append(name)
            case .checkGift: pending.append(name)
            case .recorded:
                reported.append(copy.core("%@ · Gift already reported this round.", name))
                standing.alreadyGiven.append(name)
            }
        }
        let named = Array(eligible.prefix(limit))
        if named.count < eligible.count { lines.append(copy.core("Showing %@ of %@ eligible named stops.", named.count, eligible.count)) }
        let selected = Set(named.map(ReportedVisit.nameKey))
        let countedStock = plan.recordedIngredients + plan.cropBag
        if let warning { caution(warning, in: &lines, &standing) }
        standing.oldestCount = countedStock.map(\.observedAt).min()
        if countedStock.isEmpty && warning == nil {
            caution(copy.core("No catalogue ingredient or crop counts are saved. Gift and recipe availability is unknown."), in: &lines, &standing)
        } else if let cutoff, let oldest = standing.oldestCount, oldest < cutoff {
            caution(copy.core("Some bag counts predate this round. Oldest saved count: %@. Recheck the stacks you plan to use.", copy.stamp(oldest)),
                    in: &lines, &standing)
        }
        let open = plan.openPackingGoals
        let byName = Dictionary(grouping: open.compactMap(\.giftVisit)) { ReportedVisit.nameKey($0.neighborName) }
        let otherGifts = byName.flatMap { key, gifts -> [SavedGiftVisit] in
            // A confirmed delivery may retire a hold for this preview, even while the visit goal remains open.
            if let cutoff, let name = gifts.first?.neighborName, plan.giftTiming(for: name, since: cutoff, through: now) == .recorded { return [] }
            return selected.contains(key) && gifts.count == 1 ? [] : gifts
        }
        let (reserves, stockChecks) = plan.giftReserves(keeping: requestedReserves, otherGifts: otherGifts, at: now, copy: copy)
        lines += stockChecks
        standing.cautions += stockChecks
        if !reserves.isEmpty { lines.append(copy.core("Held outside this round: %@", Self.countsLine(reserves, in: plan))) }
        guard !named.isEmpty || !pending.isEmpty else {
            var firstIdea: GiftRoundPlan.BagIdea?
            if names.isEmpty {
                let ideas = try await GiftFinder.bagIdeas(in: plan, reserving: reserves, using: reader, language: language, limit: limit, copy: copy)
                lines += ideas.lines
                firstIdea = ideas.first
                lines.append(copy.core("Who lives here? Refresh the Card or supply names for a partial round. Check gift eligibility in game."))
            } else if !reported.isEmpty {
                lines.append(copy.core("Everyone named already has a gift this round. Tomorrow’s gifts can be planned now."))
            }
            return GiftRoundPlan(summary: lines, alreadyReported: reported, stops: [], needsGiftCheck: [], notes: [],
                                 firstBagIdea: firstIdea, standing: standing)
        }

        let (matched, hasBondReference) = try await giftStops(named + pending, roster: roster, planned: byName, in: plan, language: language)
        let stops = Array(matched.prefix(named.count))
        let checks = Array(matched.dropFirst(named.count))
        let giftIDs = Set((stops + checks).flatMap { $0.favorites.map(\.id) })
        let normalPrices = (try? await reader.normalSellPrices(for: giftIDs, language: language)) ?? [:]
        let readings = CookingReadings(plan.cookingReports, at: now)
        if let warning = readings.timeWarning(copy: copy) { caution(warning, in: &lines, &standing) }
        if let warning = plan.recipeTimeWarning(at: now, copy: copy) { caution(warning, in: &lines, &standing) }
        var reference = GiftRecipeReference(now: now, cookware: readings.cookware, language: language)
        let planned = try await Self.allocateStops(stops, using: recipes, reference: &reference, in: plan,
                                                   reserving: reserves, normalPrices: normalPrices, copy: copy)
        let protected = reserves.merging(planned.direct, uniquingKeysWith: +).merging(planned.ingredients, uniquingKeysWith: +)
            .merging(planned.recountChoices, uniquingKeysWith: +)
        let conditional = try await Self.allocateStops(checks, using: recipes, reference: &reference, in: plan,
                                                      reserving: protected, normalPrices: normalPrices,
                                                      copy: copy, needsGiftCheck: true)
        let recounts = Set(planned.recounts + conditional.recounts).sorted()
        if !recounts.isEmpty {
            caution(copy.core("Recount before using: %@. A later gift or completed goal may have used these stacks.", copy.names(recounts)),
                    in: &lines, &standing)
        }
        if !planned.direct.isEmpty {
            standing.pack = planned.direct.sorted { $0.key < $1.key }.map { id, amount in
                let title = stops.lazy.flatMap(\.favorites).first { $0.id == id }?.gift.title ?? id
                return "\(amount) × \(title) [\(id)]"
            }
            lines.append(copy.core("Pack from the bag: %@", copy.names(standing.pack)))
        }
        if !conditional.stops.isEmpty {
            lines.append(copy.core("Gifts to check first are possible choices from the bag left after planning the other stops."))
        }
        var notes: [String] = []
        if hasBondReference { notes.append(copy.core("Bond reference: %@", ReferenceTable.source("bond-levels").absoluteString)) }
        notes.append(copy.core("Confirm eligibility and actual task credit in game. Alternate gifts are swaps. No gifts, visits or counts were changed."))
        return GiftRoundPlan(summary: lines, alreadyReported: reported, stops: planned.stops,
                             needsGiftCheck: conditional.stops, notes: notes, firstBagIdea: nil, standing: standing)
    }

    private static func allocateStops(_ stops: [GiftRoundStop], using recipes: RecipeGuide, reference: inout GiftRecipeReference,
                                      in plan: PlayGoals, reserving reserves: [String: Int], normalPrices: [String: Int],
                                      copy: AdviceLanguage, needsGiftCheck: Bool = false) async throws
        -> (stops: [GiftRoundPlan.Stop], direct: [String: Int], ingredients: [String: Int],
            recountChoices: [String: Int], recounts: [String]) {
        let packed = packCountedGifts(stops, reserving: reserves)
        let direct = giftQuantities(packed.assignments)
        let missing = stops.indices.filter { packed.assignments[$0] == nil && stops[$0].planned.count <= 1 && stops[$0].visit != nil }
        let cookingReserves = reserves.merging(direct, uniquingKeysWith: +).merging(packed.recountStock, uniquingKeysWith: +)
        let prepared = try await prepareGifts(for: missing, stops: stops, using: recipes, reference: &reference,
                                             in: plan, reserving: cookingReserves, copy: copy)
        // The last count can suggest a stack to check. It cannot cover a cooking ingredient or a second stop.
        let fallbackChoices = stops.indices.map { index -> [RecipeIngredient] in
            guard packed.assignments[index] == nil, stops[index].planned.count <= 1,
                  prepared.gifts[index].map({ $0.requiresCheck || !$0.competesWith.isEmpty }) != false else { return [] }
            return stops[index].availableFavorites(packed.recountStock).map { RecipeIngredient(id: $0.id, name: $0.gift.title) }
        }
        let recount = RecipePacking.giftAssignments(fallbackChoices, counts: packed.recountStock)
        var counts = packed.remaining
        for (id, used) in prepared.uses { counts[id] = max(0, (counts[id] ?? 0) - used) }
        let visits = stops.indices.map { index in
            stops[index].plan(assigned: packed.assignments[index], prepared: prepared.gifts[index],
                              language: reference.language,
                              recount: recount[index], remaining: counts, normalPrices: normalPrices,
                              needsGiftCheck: needsGiftCheck, copy: copy)
        }
        return (visits, direct, prepared.uses, giftQuantities(recount), packed.recounts)
    }

    private static func giftQuantities(_ assignments: [String?]) -> [String: Int] {
        Dictionary(grouping: assignments.compactMap { $0 }, by: { $0 }).mapValues(\.count)
    }

    private func giftStops(_ names: [String], roster: ResidentRoster?, planned: [String: [SavedGiftVisit]],
                           in plan: PlayGoals, language: String) async throws -> ([GiftRoundStop], Bool) {
        let visits = try? await rosterVisits(for: names, language: language)
        try Task.checkCancellation()
        let readings = names.map { name in
            let visit = visits?[ReportedVisit.nameKey(name)]
            return plan.bondReading(for: (visit?.neighbor.bondNames ?? []).union([name]))
        }
        let table = if readings.contains(where: { $0?.level != nil }) {
            try? await bondGuide()
        } else { nil as ReferenceTable? }
        try Task.checkCancellation()
        let openMemoReports = plan.goals.compactMap(\.neighborRequest).filter { $0.kind == .bondMemo && $0.status == .open }
        let reportedMemos = Dictionary(grouping: openMemoReports) { ReportedVisit.nameKey($0.neighbor) }
        var stops: [GiftRoundStop] = []
        for (name, bond) in zip(names, readings) {
            let key = ReportedVisit.nameKey(name)
            let saved = planned[key] ?? []
            let visit = visits?[key]
            let matching = visit?.favorites(in: plan, allocating: [], recipeHolds: [:]) ?? []
            let favorites = saved.count == 1 ? matching.filter { $0.id == saved[0].giftID } : matching
            let mark = roster?.favorLevel(for: name)
            let memos = (bond?.level).flatMap { level in
                visit.map { table?.nextBondMemos(neighborID: $0.neighbor.id, after: level) ?? [] }
            } ?? []
            stops.append(GiftRoundStop(name: name, favor: mark, bond: bond, visit: visit, planned: saved, favorites: favorites,
                                       memos: memos, reportedMemos: reportedMemos[key] ?? [], previous: plan.possibleLastGifts(for: name)))
        }
        return (stops, table != nil)
    }

    private static func packCountedGifts(_ stops: [GiftRoundStop], reserving reserves: [String: Int])
        -> (assignments: [String?], remaining: [String: Int], recountStock: [String: Int], recounts: [String]) {
        var counts: [String: Int] = [:]
        var recount: [String: String] = [:]
        for stop in stops where stop.planned.count <= 1 {
            for favorite in stop.favorites {
                guard let count = favorite.count, favorite.canCount else { continue }
                if favorite.needsRecount { recount[favorite.id] = favorite.gift.title }
                counts[favorite.id] = max(0, count.quantity - (reserves[favorite.id] ?? 0))
            }
        }
        let recountStock = counts.filter { recount[$0.key] != nil }
        for id in recountStock.keys { counts[id] = nil }
        let choices = stops.map { stop in
            stop.planned.count > 1 ? [] : stop.favorites.map { RecipeIngredient(id: $0.id, name: $0.gift.title) }
        }
        var direct = RecipePacking.giftAssignments(choices, counts: counts)
        for id in direct.compactMap({ $0 }) { counts[id, default: 0] -= 1 }
        // A swap uses only spare stock. It cannot take a later stop's only packed gift.
        for index in stops.indices {
            guard let assigned = direct[index] else { continue }
            counts[assigned, default: 0] += 1
            let stop = stops[index]
            let sorted = stop.availableFavorites(counts)
            let choice = sorted.first?.id ?? assigned
            direct[index] = choice
            counts[choice, default: 0] -= 1
        }
        return (direct, counts, recountStock, recount.values.sorted())
    }

    private static func prepareGifts(for missing: [Int], stops: [GiftRoundStop], using recipes: RecipeGuide,
                                     reference: inout GiftRecipeReference, in plan: PlayGoals, reserving reserves: [String: Int],
                                     copy: AdviceLanguage) async throws
        -> (gifts: [Int: PreparedGift], uses: [String: Int]) {
        guard !missing.isEmpty else { return ([:], [:]) }
        if reference.book == nil { reference.book = try? await recipes.dishGuide(language: reference.language) }
        try Task.checkCancellation()
        guard let book = reference.book else { return ([:], [:]) }
        var protected = reserves
        var uses: [String: Int] = [:]
        var prepared: [Int: PreparedGift] = [:]
        var cookingChecks: [Int: PreparedGift] = [:]
        // Confirmed favorites have first use of the pantry across the whole round.
        for allowClues in [false, true] {
            for index in missing where prepared[index] == nil {
                let stop = stops[index]
                let ordered = stop.dishes(in: book, plan: plan, categoryClues: allowClues, at: reference.now, copy: copy).sorted {
                    let a = stop.mayRepeat(id: $0.id, name: $0.name)
                    let b = stop.mayRepeat(id: $1.id, name: $1.name)
                    return a == b ? $0.id < $1.id : !a
                }
                for dish in ordered {
                    if reference.cards[dish.id] == nil, let detail = try? await recipes.recipe(dish.slug, language: reference.language), detail.id == dish.id {
                        reference.cards[dish.id] = SavedRecipe(detail)
                    }
                    try Task.checkCancellation()
                    guard let recipe = reference.cards[dish.id] else { continue }
                    let packed = RecipePacking.cooking([(recipe, 1)], in: plan, reserving: protected, copy: copy)
                    guard packed.covered else { continue }
                    let gift = PreparedGift(dish: dish, recipe: recipe, packing: packed, cookwareCheck:
                        CookingReadings.cookwareCheck(for: recipe.station, in: reference.cookware, copy: copy))
                    if gift.requiresCheck {
                        if cookingChecks[index] == nil { cookingChecks[index] = gift }
                        continue
                    }
                    for (id, amount) in packed.ingredientUses {
                        protected[id, default: 0] += amount
                        uses[id, default: 0] += amount
                    }
                    prepared[index] = gift
                    break
                }
            }
        }
        // When the only fitting dish needs stock an earlier stop's dish already uses, still name it and say which stop it
        // competes with. Nothing is set aside for it, so the earlier stop keeps its ingredients.
        for index in missing where prepared[index] == nil && cookingChecks[index] == nil {
            let stop = stops[index]
            let ordered = stop.dishes(in: book, plan: plan, categoryClues: false, at: reference.now, copy: copy)
                + stop.dishes(in: book, plan: plan, categoryClues: true, at: reference.now, copy: copy)
            for dish in ordered {
                guard let recipe = reference.cards[dish.id] else { continue }
                let packed = RecipePacking.cooking([(recipe, 1)], in: plan, reserving: reserves, copy: copy)
                guard packed.covered else { continue }
                let short = packed.ingredientUses.keys.filter { id in
                    guard let taken = uses[id], taken > 0 else { return false }
                    var held = reserves
                    held[id, default: 0] += taken
                    return !RecipePacking.cooking([(recipe, 1)], in: plan, reserving: held).covered
                }
                let rivals = prepared.keys.sorted().filter { other in
                    short.contains { prepared[other]?.packing.ingredientUses[$0] != nil }
                }.map { stops[$0].name }
                var gift = PreparedGift(dish: dish, recipe: recipe, packing: packed, cookwareCheck:
                    CookingReadings.cookwareCheck(for: recipe.station, in: reference.cookware, copy: copy))
                guard !rivals.isEmpty, !gift.requiresCheck else { continue }
                gift.competesWith = rivals
                prepared[index] = gift
                break
            }
        }
        return (prepared.merging(cookingChecks) { confirmed, _ in confirmed }, uses)
    }

    private func route(_ names: [String], roster: ResidentRoster?, reports: [ReportedVisit], lowestFavorFirst: Bool) -> [String] {
        let last = Dictionary(grouping: reports, by: { ReportedVisit.nameKey($0.name) })
            .compactMapValues { $0.map(\.reportedAt).max() }
        func priority(_ name: String) -> (Int, Date, String) {
            let key = ReportedVisit.nameKey(name)
            let favor = lowestFavorFirst ? roster?.favorLevel(for: name) ?? .max : 0
            return (favor, last[key] ?? .distantPast, key)
        }
        return names.sorted { priority($0) < priority($1) }
    }

    private static func countsLine(_ counts: [String: Int], in plan: PlayGoals) -> String {
        counts.sorted { $0.key < $1.key }.map { "\($0.value) × \(plan.stackLabel($0.key))" }.joined(separator: ", ")
    }
}

private struct GiftRoundStop {
    let name: String
    let favor: Int?
    let bond: NeighborBondReading?
    let visit: NeighborGuide.Visit?
    let planned: [SavedGiftVisit]
    let favorites: [NeighborGuide.Favorite]
    let memos: [String]
    let reportedMemos: [NeighborRequest]
    let previous: [ReportedGift]

    func heading(language: String, copy: AdviceLanguage) -> String {
        let title = visit?.neighbor.title(in: language) ?? name
        let shown = if copy.usesLocalizedProse, language != "eng",
                       visit?.neighbor.name?[language]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            copy.core("%@ (game name unconfirmed)", title)
        } else { title }
        return shown + (favor.map { copy.core(" · Card favor %@", $0) } ?? "")
    }

    func mayRepeat(id: String, name: String) -> Bool { previous.contains { $0.matches(items: [id, name]) } }

    func availableFavorites(_ counts: [String: Int]) -> [NeighborGuide.Favorite] {
        favorites.filter { (counts[$0.id] ?? 0) > 0 }.sorted {
            func rank(_ favorite: NeighborGuide.Favorite) -> (Int, Int, Int, String) {
                (mayRepeat(id: favorite.id, name: favorite.gift.title) ? 1 : 0,
                 -(counts[favorite.id] ?? 0), favorite.gift.reaction == .loved ? 0 : 1, favorite.id)
            }
            return rank($0) < rank($1)
        }
    }

    func dishes(in book: DishGuide, plan: PlayGoals, categoryClues: Bool, at now: Date, copy: AdviceLanguage) -> [GiftDish] {
        if categoryClues {
            guard planned.isEmpty, let visit else { return [] }
            return visit.cookingAlternatives(in: book, plan: plan, learnedOnly: true, at: now)
                .filter { $0.avoidClues.isEmpty }.prefix(4).map {
                    GiftDish(id: $0.id, slug: $0.slug, name: $0.title,
                             reason: copy.core("Category clue (%@) · individual reaction unknown", copy.names($0.clues)), conditional: true)
                }
        }
        return favorites.compactMap { favorite in
            guard let dish = book.recipeBookDish(id: favorite.id), let slug = dish.slug, let name = dish.name else { return nil }
            let mark = plan.recipeBookEntries.first { $0.recipeID == dish.id }
            let legacy = plan.recipeCollectionEntry(named: name, recipeID: dish.id, uniqueName: book.uniquelyIdentifies(name, as: dish.id))
            guard PlayGoals.recipeKnowledge(mark, legacy: legacy, at: now) == .learned else { return nil }
            let reaction = favorite.gift.reaction.label(copy: copy).lowercased()
            return GiftDish(id: dish.id, slug: slug, name: name, reason: copy.core("Listed %@ gift", reaction), conditional: false)
        }
    }

    func plan(assigned id: String?, prepared: PreparedGift?, language: String, recount: String?, remaining: [String: Int],
              normalPrices: [String: Int],
              needsGiftCheck: Bool, copy: AdviceLanguage) -> NeighborGuide.GiftRoundPlan.Stop {
        var lines: [String] = []
        if needsGiftCheck { lines.append(copy.core("A date-only report overlaps the start. Check whether it counts before packing.")) }
        func itemLabel(_ name: String, _ id: String) -> String {
            copy == .player ? GameNames().playerName(id, fallback: name) : "\(name) [\(id)]"
        }
        var suggestion: String?
        typealias Step = NeighborGuide.GiftRoundPlan.Step
        var step: Step?
        if !reportedMemos.isEmpty {
            lines += reportedMemos.map { copy.core("Your saved Bond Memo · %@ · %@\n%@", $0.displayTitle, $0.provenance(copy: copy), $0.objective) }
            lines.append(copy.core("If the Bond bar is full, check the open Memo before spending a gift to gain Bond. %@", NeighborRequest.bondGuide.absoluteString))
        }
        if !previous.isEmpty {
            lines.append(previous.count == 1 ? copy.core("Last reported gift:") : copy.core("Possible last gifts · order uncertain:"))
            lines += previous.map { $0.report(copy: copy) }
        }
        if let recount, let favorite = favorites.first(where: { $0.id == recount }), let count = favorite.count {
            let action = needsGiftCheck ? copy.core("If a gift is still needed, recount") : copy.core("Recount")
            lines.append(copy.core("%@ %@ before packing. Last count: %@ · %@ · %@.", action, itemLabel(favorite.gift.title, favorite.id), count.quantity, copy.stamp(count.observedAt), count.sourceLabel(copy: copy)))
            step = Step(readiness: .recount, line: copy.core("%@ %@ before packing · last count %@", action, favorite.gift.title, count.quantity),
                        swap: nil, countedAt: count.observedAt)
        }
        if let id, let chosen = favorites.first(where: { $0.id == id }) {
            suggestion = chosen.gift.title
            let action = needsGiftCheck ? copy.core("If a gift is still needed, bring") : copy.core("Bring")
            lines.append(copy.core("%@ %@ · listed %@. ", action, itemLabel(chosen.gift.title, id), chosen.gift.reaction.label(copy: copy).lowercased()) + chosen.detail(copy: copy))
            var substitutes = remaining
            substitutes[id, default: 0] += 1
            let options = availableFavorites(substitutes)
            let different = options.first { $0.id != id }
            if let different {
                lines.append(copy.core("Swap only this stop: %@.", itemLabel(different.gift.title, different.id)))
            }
            step = Step(readiness: needsGiftCheck ? .check : .packed,
                        line: copy.core("%@ %@ · listed %@", action, chosen.gift.title, chosen.gift.reaction.label(copy: copy).lowercased()),
                        swap: different.map { copy.core("Swap only this stop: %@", $0.gift.title) }, countedAt: chosen.count?.observedAt)
            if let plentiful = options.max(by: { (substitutes[$0.id] ?? 0) < (substitutes[$1.id] ?? 0) }),
               plentiful.id != id, mayRepeat(id: plentiful.id, name: plentiful.gift.title) {
                lines.append(copy.core("Surplus-first swap: %@ · %@ usable here · possible repeat.", plentiful.gift.title, substitutes[plentiful.id] ?? 0))
            }
            if let selectedPrice = normalPrices[id],
               let affordable = options.filter({ $0.id != id && normalPrices[$0.id].map { $0 < selectedPrice } == true })
                .min(by: { (normalPrices[$0.id]!, $0.gift.reaction == .loved ? 0 : 1, $0.id) <
                           (normalPrices[$1.id]!, $1.gift.reaction == .loved ? 0 : 1, $1.id) }),
               let price = normalPrices[affordable.id] {
                let left = max(0, (substitutes[affordable.id] ?? 0) - 1)
                lines.append(copy.core("Affordable spare favorite: %@ · listed %@ · normal sale value forgone %@ Dough · %@ left after this swap.",
                                       affordable.gift.title, affordable.gift.reaction.label(copy: copy).lowercased(),
                                       copy.number(price), copy.number(left)))
            }
        } else if let gift = prepared, let check = gift.cookwareCheck {
            lines.append(copy.core("%@ · learned recipe · %@. %@", itemLabel(gift.dish.name, gift.dish.id), gift.dish.reason, check))
            lines.append(copy.core("Check what is left in the bag after the other stops."))
            // A stack to recount stays the first thing to do at this stop.
            step = step ?? Step(readiness: .check, line: "\(gift.dish.name) · \(check)", swap: nil, countedAt: nil)
            lines += gift.recipe.instructions(copy: copy).dropFirst()
        } else if let gift = prepared, gift.requiresGradeCheck {
            let action = needsGiftCheck ? copy.core("If a gift is still needed, check the ingredient grades before cooking")
                : copy.core("Check the ingredient grades before cooking")
            lines.append(copy.core("%@ %@ · learned recipe · %@. Check what is left in the bag after the other stops.", action, itemLabel(gift.dish.name, gift.dish.id), gift.dish.reason))
            step = step ?? Step(readiness: .check, line: "\(action) \(gift.dish.name)", swap: nil, countedAt: nil)
            lines += gift.recipe.instructions(copy: copy).dropFirst()
        } else if let gift = prepared {
            let competing = !gift.competesWith.isEmpty
            if !competing { suggestion = gift.dish.name }
            // A category clue keeps its caution; the competition line below still names the other stop.
            let action = if needsGiftCheck { copy.core("If a gift is still needed, consider cooking") }
                else if gift.dish.conditional { copy.core("Possible cook after confirming the gift:") }
                else if competing { copy.core("Could cook") }
                else { copy.core("Cook") }
            lines.append(copy.core("%@ 1 × %@ · learned recipe · %@.", action, itemLabel(gift.dish.name, gift.dish.id), gift.dish.reason))
            let covered = !needsGiftCheck && !gift.dish.conditional && !competing
            step = step ?? Step(readiness: covered ? .cook : .check, line: copy.core("%@ 1 × %@ · %@", action, gift.dish.name, gift.dish.reason),
                        swap: competing ? copy.core("Competes for ingredients with the dish for %@", gift.competesWith.joined(separator: ", ")) : nil,
                        countedAt: gift.packing.checklist?.oldestCount)
            if competing {
                lines.append(copy.core("Competes for ingredients with the dish for %@. Your counted bag covers one of them, so choose which stop gets it. Nothing is set aside for this one.", copy.names(gift.competesWith)))
            }
            lines += gift.recipe.instructions(copy: copy).dropFirst()
            lines.append(gift.packing.report)
        } else if recount == nil {
            lines.append(noPackedGiftLine(copy: copy))
        }
        if let bond { lines.append(bond.report(copy: copy)) }
        let settled = step ?? Step(readiness: .check, line: noPackedGiftLine(copy: copy), swap: nil, countedAt: nil)
        if !memos.isEmpty { lines.append(copy.core("Next listed Bond Memo: %@", memos.joined(separator: " / "))) }
        else if bond?.level != nil { lines.append(copy.core("Next Bond Memo unavailable. Check the current stage in game.")) }
        if let source = visit?.source { lines.append(source.absoluteString) }
        return .init(name: name, heading: heading(language: language, copy: copy), lines: lines, visit: visit, suggestedGiftName: suggestion,
                     step: settled)
    }

    private func noPackedGiftLine(copy: AdviceLanguage) -> String {
        if planned.count > 1 {
            return copy.core("Several open gift goals match this name. Check the selected gift before packing.")
        }
        if let gift = planned.first { return copy.core("Existing gift plan: %@. Check the bag, recipe or current eligibility.", gift.giftName) }
        if visit == nil { return copy.core("An exact public Neighbor guide could not be matched. Check the name in game.") }
        if let visit, visit.profileFacts.contains(NeighborGuide.Visit.noGiftTastes) {
            return copy.core("Gift tastes: None in the game data. This character is not one of the residents with gift tastes.")
        }
        let names = favorites.prefix(5).map { $0.gift.title }
        return names.isEmpty ? copy.core("No individual favorites listed.") :
            copy.core("No gift confirmed from the remaining counted supplies. Check your bag for %@.", copy.names(names))
    }
}

private struct GiftDish {
    let id, slug, name, reason: String
    let conditional: Bool
}

private struct PreparedGift {
    let dish: GiftDish
    let recipe: SavedRecipe
    let packing: RecipePacking
    let cookwareCheck: String?
    /// Earlier stops whose planned dish needs the same counted stock. Empty when this dish is covered on its own.
    var competesWith: [String] = []
    var requiresGradeCheck: Bool { recipe.requirements?.contains { $0.requiresGradeCheck == true && $0.partial } == true }
    var requiresCheck: Bool { cookwareCheck != nil || requiresGradeCheck }
}

private struct GiftRecipeReference {
    let now: Date
    let cookware: [String: CookingReadings.Fact<CookingReadings.CookwareStatus>]
    let language: String
    var book: DishGuide?
    var cards: [String: SavedRecipe] = [:]
}
