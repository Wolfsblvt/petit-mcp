import Foundation

/// An exact catalogue identity that can satisfy one ingredient slot.
public struct RecipeIngredient: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
}

public struct RecipeRequirement: Codable, Equatable, Sendable {
    public let label: String
    public let quantity: Int?
    public let choices: [RecipeIngredient]
    public let partial: Bool
    public internal(set) var requiresGradeCheck: Bool?

    /// How many leading choices the recipe card named itself. A completed group appends the rest of the public table.
    public internal(set) var examples: Int?
    /// Where-to-find lines name the card's own examples, not every item that fits.
    var gatheringChoices: [RecipeIngredient] { examples.map { Array(choices.prefix($0)) } ?? choices }
}

public struct RecipePacking: Sendable {
    /// One change to the visit that keeps every other recipe and gift.
    public struct SmallerBatch: Sendable {
        public let goalID: UUID
        public let title: String
        public let crafts: Int
    }

    /// The largest quantity of one unsaved recipe that keeps everything else in the check.
    public struct SmallerPreview: Sendable {
        public let slug: String
        public let title: String
        public let crafts: Int
    }

    public let covered: Bool
    public let report: String
    public let nextAction: String
    /// Keep the chosen uses together so the sale and its explanation always add up.
    fileprivate let marketUses: [String: [String: Int]]
    public var marketReserves: [String: Int] { marketUses.mapValues { $0.values.reduce(0, +) } }
    public private(set) var smallerBatches: [SmallerBatch] = []
    /// Largest smaller quantities for unsaved recipes, each while keeping the rest of the visit.
    public private(set) var smallerPreviews: [SmallerPreview] = []
    /// The single unsaved recipe's smaller quantity, when the check has exactly one.
    public var smallerPreview: Int? { smallerPreviews.count == 1 ? smallerPreviews[0].crafts : nil }
    fileprivate var unresolvedMarketItems: [String] = []
    var ingredientUses: [String: Int] = [:]
    var gaps: [Gap] = []
    /// Stacks to count again before the allocation can be trusted. They may have been spent on a recipe or gift.
    var recheck: [String] = []
    /// An unchecked substitute can free up a stack even in a slot already filled.
    var hasUncheckedOptions = false
    /// The same allocation as `report`, as rows. Nil when no allocation could be made.
    public private(set) var checklist: Checklist? = nil

    /// What each slot needs, which dated stacks cover it and what is left to find.
    public struct Checklist: Sendable {
        public struct Stack: Sendable {
            public let title: String
            public let itemID: String
            public let kept: Int
            public let counted: Int
            public let observedAt: Date
            public let source: String
        }

        public struct Slot: Sendable {
            public let label: String
            /// Nil when the recipe card leaves the quantity or the eligible items to the game.
            public let needed: Int?
            public var stacks: [Stack] = []
            public var missing = 0
            public var allocated: Int { stacks.reduce(0) { $0 + $1.kept } }
        }

        public struct Group: Sendable {
            public let label: String
            public var slots: [Slot] = []
        }

        public let headline: String
        public let groups: [Group]
        /// Uncounted or unlisted alternatives mean a gap is a prompt to look, not a known shortage.
        public let hasUncheckedOptions: Bool
        public let cautions: [String]
        public let oldestCount: Date?
    }

    struct Gap: Sendable {
        let goal: String
        let slot: RecipeRequirement
        let remaining: Int
    }

    public var canLookUpStops: Bool { !gaps.isEmpty }

    /// A visit-sized summary of the existing packing result. Detailed recipe rows belong on the bag page.
    public var playerNextAction: String {
        let copy = AdviceLanguage.player
        if !copy.usesLocalizedProse { return nextAction }
        if !recheck.isEmpty {
            return copy.core("Recount these supplies before relying on your plan: %@.", copy.names(recheck.sorted()))
        }
        if hasUncheckedOptions {
            return copy.core("Check the ingredient options and grades in game before packing.")
        }
        if covered { return copy.core("Your recorded counts cover the planned recipes and gifts.") }
        return copy.core("Check the recipe and gift supplies that are still missing before setting out.")
    }

    public func sale(in plan: PlayGoals, using shop: HomeShopReading?, at now: Date = .now) -> String {
        saleAdvice(in: plan, using: shop, at: now).text
    }

    public func saleAdvice(in plan: PlayGoals, using shop: HomeShopReading?, keep: [String: Int] = [:],
                           at now: Date = .now, targetDough: Int? = nil, travel: SaleTravel = .init(),
                           confirmedBy stockDate: Date? = nil, names: GameNames = .init(),
                           language: AdviceLanguage = .tool) -> MarketAdvice {
        let summary = language.usesLocalizedProse ? playerNextAction : report
        guard covered else { return MarketAdvice(summary) }
        if !unresolvedMarketItems.isEmpty {
            return MarketAdvice(summary + "\n" + language.core("Confirm the market grade before pricing the surplus: %@",
                                                                    language.names(unresolvedMarketItems)))
        }
        let surplus = plan.priceSurplus(using: shop, keep: keep, packed: marketUses, at: now, targetDough: targetDough, travel: travel,
                                        confirmedBy: stockDate, names: names, language: language)
        return MarketAdvice(report: summary + "\n\n" + surplus.text, including: surplus)
    }
}

extension SavedRecipe {
    public var ingredientChoices: [RecipeIngredient] {
        var seen = Set<String>()
        return (requirements ?? []).flatMap(\.choices).filter { seen.insert($0.id).inserted }
    }

    /// Only a published grade-to-market match can connect a recipe item to a crop count.
    public func count(for ingredient: RecipeIngredient, in plan: PlayGoals) -> BagCrop? {
        plan.count(for: ingredient, marketID: marketIDs?[ingredient.id])
    }

    /// Full crafts supported by current counts that need no recheck.
    /// Missing recipe requirements leave the batch size unknown.
    public func largestCountedBatch(in plan: PlayGoals) -> Int? {
        guard let requirements, !requirements.isEmpty else { return nil }
        let now = Date.now
        var counts: [String: Int] = [:]
        for item in ingredientChoices {
            guard let row = count(for: item, in: plan), row.observedAt <= now,
                  !plan.needsRecount(row, ingredientID: item.id, ingredientName: item.name) else { continue }
            counts[item.id] = row.quantity
        }
        var upper = Int.max
        var amounts: [Int] = []
        for slot in requirements {
            guard let amount = slot.quantity, amount > 0, !slot.choices.isEmpty else { return nil }
            amounts.append(amount)
            let available = slot.choices.reduce(0) { total, item in
                let sum = total.addingReportingOverflow(counts[item.id] ?? 0)
                return sum.overflow ? Int.max : sum.partialValue
            }
            upper = min(upper, available / amount)
        }
        return largestCoveredBatch(requirements, counts: counts, upper: upper) { crafts in
            amounts.map { $0 * crafts }
        }
    }

    public func packing(in plan: PlayGoals, crafts: Int = 1, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> RecipePacking {
        RecipePacking.pack([(nil, self, crafts)], in: plan, gameNames: names, copy: copy)
    }
}

extension PlayAgenda {
    /// Pack in visit order, then add any supplies explicitly held for later.
    public var packingGoals: [PlayGoal] {
        selected.filter { $0.recipe != nil || $0.giftVisit != nil } + keptForLater
    }

    /// Until the player adjusts the quantities, plan each packed recipe at its saved batch size.
    public var recipeOrders: [(goalID: UUID, crafts: Int)] {
        packingGoals.filter { $0.recipe != nil }.map { ($0.id, $0.batchSize) }
    }

    public var giftGoals: [UUID] { packingGoals.filter { $0.giftVisit != nil }.map(\.id) }
}

extension SavedGoalMatch {
    /// Put each shared check beside its first result, even if a restored journal repeats the same goal IDs.
    public static func sharedBags(in results: [SavedGoalMatch]) -> [ID: [PlayGoal]] {
        let eligible = results.filter { $0.scope.role != nil && $0.goal.packingTarget != nil }
        var bags: [ID: [PlayGoal]] = [:]
        for group in Dictionary(grouping: eligible, by: \.scope).values {
            if group.count > 1, let first = group.first {
                bags[first.id] = group.map(\.goal)
            }
        }
        return bags
    }
}

extension PlayGoal {
    /// Capture only the packing choices, leaving quantities and counts live.
    public static func packingTargets(for goals: [PlayGoal]) -> [UUID: PackingTarget] {
        Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0.packingTarget) }).compactMapValues { $0 }
    }
}

extension PlayGoals {
    /// An uncounted or spent stack cannot establish how much of a promise is missing.
    func reserveChecks(_ requested: [String: Int], at now: Date, copy: AdviceLanguage = .tool) -> [String] {
        let bag = planningBag(at: now).plan
        return requested.keys.sorted().compactMap { id in
            guard let amount = requested[id], amount > 0 else { return nil }
            let grades = bag.cropBag.filter { $0.catalogueItemID == id }
            let ingredient = RecipeIngredient(id: id, name: id)
            guard grades.count <= 1, let stack = bag.count(for: ingredient, marketID: grades.first?.itemID),
                  !bag.needsRecount(stack, ingredientID: id) else {
                return copy.core("%@ · check the count for %@ reserved", bag.stackLabel(id), amount)
            }
            guard stack.quantity < amount else { return nil }
            return copy.core("%@ · %@ counted · %@ short of %@ reserved", bag.stackLabel(id), stack.quantity, amount - stack.quantity, amount)
        }
    }

    /// Keep the player's extra reserve first, then protect each competing recipe's batch and one gift per goal.
    func giftReserves(keeping requested: [String: Int], otherGifts: [SavedGiftVisit], at now: Date = .now,
                      copy: AdviceLanguage = .tool)
        -> (reserves: [String: Int], checks: [String]) {
        let batches = openPackingGoals.compactMap { goal in goal.recipe.map { (recipe: $0, crafts: goal.batchSize) } }
        let recipes = batches.map { $0.recipe }
        let known = batches.filter { $0.recipe.requirements?.isEmpty == false }
        var reserves = requested
        var checks = reserveChecks(requested, at: now, copy: copy)
        if !known.isEmpty || !otherGifts.isEmpty {
            let held = RecipePacking.cooking(known, holding: otherGifts, in: self, reserving: reserves)
            for (id, amount) in held.ingredientUses { reserves[id, default: 0] += amount }
            if !held.covered { checks.append(copy.core("Some open recipes or other gifts need a stock check. Their allocated recorded units are held.")) }
        }
        if known.count < recipes.count { checks.append(copy.core("Some open recipes have no exact ingredient list. Check their supplies before gifting.")) }
        return (reserves, checks)
    }

    /// A link can follow renames and fresh counts, but every original recipe or gift must still be open.
    public func matchesPackingTargets(_ expected: [UUID: PlayGoal.PackingTarget]) -> Bool {
        guard !expected.isEmpty else { return true }
        var remaining = expected
        for goal in goals {
            if let target = remaining.removeValue(forKey: goal.id), goal.packingTarget != target { return false }
        }
        return remaining.isEmpty
    }

    /// Share one bag across a search result without changing which goals are scheduled.
    public func packingForMatches(_ matches: [PlayGoal], names: GameNames = .init(), copy: AdviceLanguage = .tool) -> (goals: [PlayGoal], step: String)? {
        let open = matches.filter { $0.packingTarget != nil }
        guard open.count > 1 else { return nil }
        return (open, packOneEach(open, names: names, copy: copy).nextAction)
    }

    /// Compare a draft with the usual visit or individual goals, omitting the recipe being replaced.
    public func previewRecipe(_ recipe: SavedRecipe, crafts: Int, replacing: UUID? = nil,
                              includeVisit: Bool = false, extraIDs: Set<UUID> = [], names: GameNames = .init(),
                              copy: AdviceLanguage = .tool)
        -> (packing: RecipePacking, included: [PlayGoal], choices: [PlayGoal], hasVisit: Bool) {
        let usual = agenda().packingGoals.filter { $0.id != replacing }
        let scheduled = includeVisit ? usual : []
        let includedIDs = Set(scheduled.map(\.id))
        let choices = openPackingGoals.filter { $0.id != replacing && !includedIDs.contains($0.id) }
        let included = scheduled + choices.filter { extraIDs.contains($0.id) }
        return (packOneEach(included, preview: (recipe, crafts), names: names, copy: copy), included, choices, !usual.isEmpty)
    }

    private func packOneEach(_ open: [PlayGoal], preview: (recipe: SavedRecipe, crafts: Int)? = nil,
                             names: GameNames = .init(), copy: AdviceLanguage = .tool) -> RecipePacking {
        let orders = open.filter { $0.recipe != nil }.map { ($0.id, $0.batchSize) }
        let gifts = open.filter { $0.giftVisit != nil }.map(\.id)
        return packRecipes(orders, giftGoals: gifts, preview: preview, names: names, copy: copy)
    }

    /// Compare only open uses of this grade. A possible ingredient may be covered by another stack.
    public func checkCropGrade(_ id: String, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> (goals: [PlayGoal], report: String) {
        let matches = openPackingGoals.filter { $0.canUseCrop(id) }
        let crop = cropBag.first { $0.itemID == id }
        var lines = [crop.map { cropReport($0, names: names, copy: copy) } ?? copy.core("No count recorded for market grade [%@].", id)]
        guard !matches.isEmpty else {
            lines.append(copy.core("No open recipe or gift has a saved link to this grade. Check unlinked ingredients before selling."))
            return ([], lines.joined(separator: "\n"))
        }
        let packing = packOneEach(matches, names: names, copy: copy)
        lines.append(copy.coreCount("One bag for %1$lld matching goals", matches.count, one: "For this goal alone"))
        lines.append(copy.core("Each recipe at its saved batch and one item per gift. This check doesn’t reserve anything."))
        if let crop, packing.covered, packing.unresolvedMarketItems.isEmpty, !needsRecount(crop) {
            let uses = packing.marketUses[id] ?? [:]
            let total = uses.values.reduce(0, +)
            let why = uses.isEmpty ? copy.core("Other ingredients cover this plan") : Self.packingReasons(uses, copy: copy).joined(separator: " · ")
            lines.append(copy.core("%@ · %@ unallocated in this comparison.", why, crop.quantity - total))
        }
        lines.append(packing.nextAction)
        return (matches, lines.joined(separator: "\n"))
    }

    /// What to check for one open goal, independent of the order or budget of a visit.
    public func packingStep(for goalID: UUID, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String? {
        guard let goal = goals.first(where: { $0.id == goalID && $0.isOpen }) else { return nil }
        if goal.giftVisit != nil { return packRecipes([], giftGoals: [goalID], names: names, copy: copy).nextAction }
        guard goal.recipe != nil else { return nil }
        return packRecipes([(goalID, goal.batchSize)], names: names, copy: copy).nextAction
    }

    /// Which stacks can't give up one unit without losing an ingredient? Try each open recipe's saved batch.
    func recipeHolds(after visits: [SavedGiftVisit], keeping reserves: [String: Int] = [:]) -> [String: String] {
        let now = Date.now
        let batches = openPackingGoals.compactMap { goal in goal.recipe.map { ($0, goal.batchSize) } }
        let recipes = batches.map { $0.0 }
        let orders = batches.flatMap { recipe, crafts in (recipe.requirements ?? []).map { (recipe.title, $0, crafts) } }
        let slots = orders.map { $0.1 }
        let needed: [Int?] = orders.map { order in
            guard let quantity = order.1.quantity else { return nil }
            let total = quantity.multipliedReportingOverflow(by: order.2)
            return total.overflow ? nil : total.partialValue
        }
        guard !slots.isEmpty else { return [:] }
        var counts: [String: Int] = [:]
        for recipe in recipes {
            for item in recipe.ingredientChoices {
                guard let row = recipe.count(for: item, in: self),
                      row.observedAt <= now,
                      !needsRecount(row, ingredientID: item.id, ingredientName: item.name) else { continue }
                let market = recipe.marketIDs?[item.id]
                let promised = visits.filter { $0.uses(item.id, marketID: market) }.count
                counts[item.id] = max(0, row.quantity - promised - (reserves[item.id] ?? 0))
            }
        }
        let result = allocate(slots, needed: needed, counts: counts)
        var holds: [String: String] = [:]
        for (order, used) in zip(orders, result.used) {
            for id in used.keys where !result.spare.contains(id) {
                holds[id] = order.0
            }
        }
        return holds
    }

    /// One dated count wins even when a gift and a recipe have different labels for the same item.
    public func count(for ingredient: RecipeIngredient, marketID: String?) -> BagCrop? {
        let market = marketID.flatMap { id in cropBag.first { $0.itemID == id } }
        let other = ingredientBag.first { $0.itemID == ingredient.id }
        if let market, let other { return market.observedAt >= other.observedAt ? market : other }
        return market ?? other
    }

    /// Reserve one item per chosen visit and share the remaining stacks between the selected crafts.
    public func packRecipes(_ orders: [(goalID: UUID, crafts: Int)], giftGoals: [UUID] = [],
                            preview: (recipe: SavedRecipe, crafts: Int)? = nil,
                            previews: [(recipe: SavedRecipe, crafts: Int)] = [],
                            confirmedBy stockDate: Date? = nil, at now: Date = .now, names: GameNames = .init(),
                            copy: AdviceLanguage = .tool) -> RecipePacking {
        var selected: [(UUID?, SavedRecipe, Int)] = []
        var seen = Set<UUID>()
        for (id, crafts) in orders {
            guard seen.insert(id).inserted, let recipe = goals.first(where: { $0.id == id })?.recipe else {
                return .unavailable(copy.core("Choose each saved recipe goal once from this planet’s plan."))
            }
            selected.append((id, recipe, crafts))
        }
        // Extra crafts compete for the same stacks without acquiring a saved goal ID.
        if let preview { selected.append((nil, preview.recipe, preview.crafts)) }
        for extra in previews { selected.append((nil, extra.recipe, extra.crafts)) }
        var gifts: [SavedGiftVisit] = []
        for id in giftGoals {
            guard seen.insert(id).inserted, let gift = goals.first(where: { $0.id == id && $0.isOpen })?.giftVisit else {
                return .unavailable(copy.core("Choose each open gift visit once from this planet’s plan."))
            }
            gifts.append(gift)
        }
        return RecipePacking.pack(selected, gifts: gifts, in: self, confirmedBy: stockDate, at: now, gameNames: names, copy: copy)
    }
}

extension RecipePacking {
    /// Preview several unsaved dishes against one bag, protecting explicitly reserved stacks.
    public static func cooking(_ recipes: [(recipe: SavedRecipe, crafts: Int)], holding gifts: [SavedGiftVisit] = [],
                               in plan: PlayGoals, reserving: [String: Int], names: GameNames = .init(),
                               copy: AdviceLanguage = .tool) -> Self {
        pack(recipes.map { (nil, $0.recipe, $0.crafts) }, gifts: gifts, in: plan, cookingReserves: reserving, gameNames: names, copy: copy)
    }

    /// Allocate up to one known gift per stop, allowing another stack to free a shared favorite.
    static func giftAssignments(_ choices: [[RecipeIngredient]], counts: [String: Int]) -> [String?] {
        let slots = choices.map { RecipeRequirement(label: "Gift", quantity: 1, choices: $0, partial: false) }
        return allocate(slots, needed: slots.map(\.quantity), counts: counts, preferAbundant: true)
            .used.map { $0.keys.first }
    }

    fileprivate static func unavailable(_ message: String) -> Self {
        .init(covered: false, report: message, nextAction: message, marketUses: [:])
    }

    fileprivate static func pack(_ orders: [(goalID: UUID?, recipe: SavedRecipe, crafts: Int)], gifts: [SavedGiftVisit] = [],
                                 in plan: PlayGoals, cookingReserves: [String: Int]? = nil,
                                 confirmedBy stockDate: Date? = nil, at now: Date = .now, gameNames: GameNames = .init(),
                                 copy: AdviceLanguage = .tool) -> Self {
        guard !orders.isEmpty || !gifts.isEmpty, orders.allSatisfy({ $0.crafts > 0 }) else {
            return .unavailable(copy.core("Enter a positive number of crafts."))
        }
        func itemName(_ id: String, _ fallback: String) -> String {
            copy == .player ? gameNames.playerName(id, fallback: fallback) : gameNames.name(id, fallback: fallback)
        }
        func recipeName(_ recipe: SavedRecipe) -> String {
            copy == .player ? gameNames.playerRecipe(recipe) : gameNames.recipe(recipe)
        }
        var requirements: [RecipeRequirement] = []
        var needed: [Int?] = []
        var groupIndices: [Int] = []
        var counts: [String: BagCrop] = [:]
        var marketIDs: [String: String] = [:]
        var groups: [(label: String, purpose: String, units: Int, slots: [RecipeRequirement], grades: [String: String]?)] = []
        for gift in gifts {
            let name = itemName(gift.giftID, gift.giftName)
            let neighbor = gameNames.neighbor(gift)
            let item = RecipeRequirement(label: name, quantity: 1, choices: [gift.item], partial: false)
            groups.append((copy.core("1 × %@ for %@", name, neighbor), copy.core("%@’s gift", neighbor), 1, [item], gift.marketIDs))
        }
        for (id, recipe, crafts) in orders {
            guard let slots = recipe.requirements, !slots.isEmpty else {
                if id == nil {
                    return .unavailable(copy.core("%@ has no ingredient IDs. Check the requirements in game.", recipeName(recipe)))
                }
                return .unavailable(copy.core("%@ has no ingredient IDs. Open the Recipe guide and save the detailed recipe again to check its requirements.", recipeName(recipe)))
            }
            let title = recipeName(recipe)
            groups.append(("\(crafts) × \(title)", title, crafts, slots, recipe.marketIDs))
        }
        let linkedCrops = Dictionary(grouping: plan.cropBag, by: \.catalogueItemID)
        for (index, group) in groups.enumerated() {
            for slot in group.slots {
                requirements.append(slot)
                groupIndices.append(index)
                let total = (slot.quantity ?? 0).multipliedReportingOverflow(by: group.units)
                needed.append(total.overflow || total.partialValue <= 0 ? nil : total.partialValue)
                for item in slot.choices {
                    let linked = linkedCrops[item.id]
                    let bagMarket = linked?.count == 1 ? linked?.first?.itemID : nil
                    if let saved = group.grades?[item.id], let bagMarket, saved != bagMarket {
                        return .unavailable(copy.core("The saved goal and bag disagree on the market grade for %@. Check the grade before selling.", itemName(item.id, item.name)))
                    }
                    guard let market = group.grades?[item.id] ?? bagMarket else { continue }
                    if let prior = marketIDs[item.id], prior != market {
                        return .unavailable(copy.core("The saved goals disagree on the market grade for %@. Refresh them before selling.", itemName(item.id, item.name)))
                    }
                    marketIDs[item.id] = market
                }
            }
        }
        for item in requirements.flatMap(\.choices) {
            counts[item.id] = plan.count(for: item, marketID: marketIDs[item.id])
        }
        guard Set(marketIDs.values).count == marketIDs.count else {
            return .unavailable(copy.core("Two items point to the same market stack. Refresh the goals before selling."))
        }
        let cutoff = stockDate ?? max(now, .now)
        let future = counts.filter { $0.value.observedAt > cutoff }.keys.sorted()
        for id in future { counts[id] = nil }
        // A portable count can have only an ID. A gift can name the same item in the recipe.
        let names = Dictionary(grouping: requirements.flatMap(\.choices), by: \.id)
            .compactMapValues { choices in choices.first { $0.name != $0.id }?.name }
        let recountIDs = Set(counts.compactMap { id, row -> String? in
            plan.needsRecount(row, ingredientID: id, ingredientName: names[id]) ? id : nil
        })
        let available: [String: Int]
        var excludedRecounts = Set<String>()
        var usedRecounts = Set<String>()
        if cookingReserves != nil || stockDate != nil {
            let reserves = cookingReserves ?? [:]
            var usable: [String: Int] = [:]
            for (id, row) in counts {
                let unreserved = max(0, row.quantity - (reserves[id] ?? 0))
                if recountIDs.contains(id) {
                    // A stack held in full still needs its recount before the hold can be trusted.
                    excludedRecounts.insert(itemName(id, names[id] ?? row.label))
                } else {
                    usable[id] = unreserved
                }
            }
            available = usable
        } else {
            available = counts.mapValues(\.quantity)
        }
        let allocation = allocate(requirements, needed: needed, counts: available,
                                  preferAbundant: cookingReserves != nil).used
        // A missing alternative in a filled slot could release a shared stack for an unfilled one.
        let unchecked = requirements.contains { slot in slot.partial || slot.choices.contains { available[$0.id] == nil } }
        var gaps: [Gap] = []
        var lines: [String] = []
        var rows = groups.map { Checklist.Group(label: $0.label) }
        var firstCheck: String?
        var oldestCount: Date?
        var recheck = Set<String>()
        var uses: [String: [String: Int]] = [:]
        var ingredientUses: [String: Int] = [:]
        var unresolved = Set<String>()
        for (index, slot) in requirements.enumerated() {
            let group = groups[groupIndices[index]]
            let label = if let item = slot.choices.first, slot.label == item.name || slot.label == item.id {
                itemName(item.id, slot.label)
            } else {
                gameNames.requirement(slot)
            }
            if groups.count > 1 && (index == 0 || groupIndices[index] != groupIndices[index - 1]) {
                lines.append("\n" + group.label)
            }
            guard let target = needed[index], !slot.choices.isEmpty else {
                if firstCheck == nil { firstCheck = copy.core("Check the %@ requirement in the in-game recipe.", label) }
                lines.append(copy.core("%@: check the required quantity and eligible items in game.", label))
                rows[groupIndices[index]].slots.append(.init(label: label, needed: nil))
                continue
            }
            var slotRow = Checklist.Slot(label: label, needed: target)
            let used = allocation[index]
            let remaining = target - used.values.reduce(0, +)
            lines.append(copy.core("%@: %@ of %@ allocated.", label, target - remaining, target))
            for item in slot.choices {
                if let amount = used[item.id], let row = counts[item.id] {
                    let title = itemName(item.id, item.name)
                    if cookingReserves != nil { ingredientUses[item.id, default: 0] += amount }
                    if recountIDs.contains(item.id) {
                        recheck.insert(title)
                        usedRecounts.insert(item.id)
                    }
                    oldestCount = min(oldestCount ?? row.observedAt, row.observedAt)
                    let label = copy == .player ? title : "\(title) [\(item.id)]"
                    lines.append(copy.core("  Keep %@ × %@ · %@ counted %@ · %@", amount, label, row.quantity,
                                           copy.stamp(row.observedAt), row.sourceLabel(copy: copy)))
                    slotRow.stacks.append(.init(title: title, itemID: item.id, kept: amount, counted: row.quantity,
                                                observedAt: row.observedAt, source: row.sourceLabel(copy: copy)))
                    if let id = marketIDs[item.id], plan.cropBag.contains(where: { $0.itemID == id }) {
                        uses[id, default: [:]][group.purpose, default: 0] += amount
                    } else if (item.id.hasPrefix("forage.") || item.id.hasPrefix("crop.")),
                              let suffix = item.id.split(separator: ".").last,
                              plan.cropBag.contains(where: { $0.itemID == String(suffix) }) {
                        unresolved.insert(title)
                    }
                }
            }
            slotRow.missing = max(0, remaining)
            rows[groupIndices[index]].slots.append(slotRow)
            if remaining > 0 {
                gaps.append(Gap(goal: group.label, slot: slot, remaining: remaining))
                if firstCheck == nil {
                    let options = slot.choices.prefix(2).map { itemName($0.id, $0.name) }.joined(separator: copy.core(copy.core(" or ")))
                    var step = copy.core("Check your bag for %@. The recorded counts leave %@ unfilled for %@.", label, remaining, group.label)
                    if options != label { step += copy.core(" Eligible items include %@.", options) }
                    firstCheck = step
                }
                lines.append(unchecked ? copy.core("  Check your bag for %@ more. Some alternatives in this plan are uncounted or unlisted.", remaining)
                                       : copy.core("  Still need %@ after allocating the recorded stacks.", remaining))
            }
        }
        let covered = firstCheck == nil
        if !covered {
            recheck.formUnion(excludedRecounts)
            usedRecounts.formUnion(recountIDs)
        }
        let giftChecks = usedRecounts.sorted().compactMap { id -> String? in
            guard let stack = counts[id],
                  let gift = plan.possibleGiftUse(of: stack, ingredientID: id, ingredientName: names[id], at: now) else { return nil }
            let name = itemName(id, names[id] ?? stack.label)
            let label = copy == .player ? name : "\(name) [\(id)]"
            return copy.core("%@ · %@ counted %@. ", label, stack.quantity, copy.stamp(stack.observedAt))
                + copy.core("Your gift report for %@ · %@ · %@ may affect this count.", gift.name, gift.gift, gift.timing.description)
        }
        let bundle = gifts.isEmpty ? copy.core("these %@ recipes together", orders.count) : copy.core("all %@ goals together", groups.count)
        let target = groups.count == 1 ? groups[0].label : bundle
        let station = orders.count == 1 ? orders[0].recipe.station : nil
        let check = if orders.isEmpty { copy.core("Check your bag for %@ before setting out.", target) }
            else if cookingReserves != nil { copy.core("Check the ingredients for %@ before cooking.", target) }
            else { copy.core("Check the ingredients for %@ before selling.", target) }
        let headline = if !giftChecks.isEmpty {
            copy.core("Recount before relying on the ingredients for %@.", target)
        } else {
            covered ? copy.core("Recorded counts cover %@.", target) : check
        }
        let reminder = recheck.isEmpty ? nil : copy.core("Recheck %@. You may have used some for a recipe or gift.", copy.names(recheck.sorted()))
        let gradeCheck = requirements.contains { $0.requiresGradeCheck == true }
            ? copy.core("Check the required grades in game. Counts alone can’t confirm them.") : nil
        let nextAction = firstCheck ?? [groups.count > 1 ? copy.core("Recorded counts cover %@ together.", copy.names(groups.map(\.label))) : headline,
                                        gradeCheck,
                                        station.map { copy.core("Check the %@ for this dish.", $0) },
                                        oldestCount.map { copy.core("Oldest count used: %@.", copy.stamp($0)) }]
            .compactMap { $0 }.joined(separator: " ")
        lines.insert(contentsOf: giftChecks, at: 0)
        if let reminder { lines.insert(reminder, at: 0) }
        if let gradeCheck { lines.insert(gradeCheck, at: 0) }
        var alternatives: [SmallerBatch] = []
        var previewAlternatives: [SmallerPreview] = []
        let targets = needed.compactMap { $0 }
        if cookingReserves == nil, stockDate == nil, !covered, groups.count > 1, targets.count == requirements.count,
           orders.contains(where: { $0.crafts > 1 }) {
            let current = counts.filter { !recountIDs.contains($0.key) }.mapValues(\.quantity)
            // Each gift occupies one slot before the recipes. Vary only the chosen recipe’s slots.
            var start = gifts.count
            for order in orders {
                let end = start + (order.recipe.requirements?.count ?? 0)
                defer { start = end }
                guard order.crafts > 1 else { continue }
                let best = largestCoveredBatch(requirements, counts: current, upper: order.crafts - 1) { crafts in
                    var trial = targets
                    for index in start..<end { trial[index] = targets[index] / order.crafts * crafts }
                    return trial
                }
                guard best > 0 else { continue }
                guard let id = order.goalID else {
                    previewAlternatives.append(SmallerPreview(slug: order.recipe.slug, title: recipeName(order.recipe), crafts: best))
                    continue
                }
                let title = plan.goals.first { $0.id == id }.map(gameNames.goal) ?? recipeName(order.recipe)
                alternatives.append(SmallerBatch(goalID: id, title: title, crafts: best))
            }
        }
        let warning = future.isEmpty ? nil : copy.core("Check counts dated after this plan: %@.", copy.names(future))
        if let warning { lines.insert(warning, at: 0) }
        let checklist = Checklist(headline: headline, groups: rows, hasUncheckedOptions: unchecked,
                                  cautions: [warning, gradeCheck, reminder].compactMap { $0 } + giftChecks,
                                  oldestCount: oldestCount)
        return .init(covered: covered && giftChecks.isEmpty, report: ([headline] + lines).joined(separator: "\n"),
                     nextAction: warning ?? reminder ?? nextAction, marketUses: uses,
                     smallerBatches: alternatives, smallerPreviews: previewAlternatives,
                     unresolvedMarketItems: unresolved.sorted(), ingredientUses: ingredientUses, gaps: gaps,
                     recheck: recheck.sorted(), hasUncheckedOptions: unchecked, checklist: checklist)
    }
}

/// Reallocate all substitutes at each size. A smaller batch may free the only option for another recipe.
private func largestCoveredBatch(_ requirements: [RecipeRequirement], counts: [String: Int], upper: Int,
                                 quantities: (Int) -> [Int]) -> Int {
    var lower = 0
    var upper = upper
    while lower < upper {
        let gap = upper - lower
        let candidate = lower + gap / 2 + gap % 2
        let needed = quantities(candidate)
        let used = allocate(requirements, needed: needed, counts: counts).used
        let covered = zip(needed, used).allSatisfy { target, stacks in
            stacks.values.reduce(0, +) == target
        }
        if covered { lower = candidate }
        else { upper = candidate - 1 }
    }
    return lower
}

private enum PackingNode: Hashable { case bag, item(String), slot(Int), recipe }

/// Residual edges let a flexible slot give a stack back to a later slot that needs that exact item.
func allocate(_ slots: [RecipeRequirement], needed: [Int?], counts: [String: Int], preferAbundant: Bool = false,
              itemOrder: [String]? = nil, unchecked: Set<String> = [])
    -> (used: [[String: Int]], spare: Set<String>) {
    var edges: [PackingNode: [PackingNode]] = [:]
    var capacity: [PackingNode: [PackingNode: Int]] = [:]
    func connect(_ from: PackingNode, _ to: PackingNode, _ amount: Int) {
        edges[from, default: []].append(to)
        edges[to, default: []].append(from)
        capacity[from, default: [:]][to] = amount
    }
    let order = itemOrder ?? counts.sorted(by: {
        if preferAbundant, $0.value != $1.value { return $0.value > $1.value }
        return $0.key < $1.key
    }).map(\.key)
    for id in order { connect(.bag, .item(id), counts[id, default: 0]) }
    for (index, slot) in slots.enumerated() {
        guard let quantity = needed[index] else { continue }
        connect(.slot(index), .recipe, quantity)
        for option in slot.choices where counts[option.id] != nil || unchecked.contains(option.id) {
            connect(.item(option.id), .slot(index), quantity)
        }
    }
    var pending = unchecked
    var spare = Set<String>()
    while true {
        var parent: [PackingNode: PackingNode] = [.bag: .bag]
        var queue: [PackingNode] = [.bag]
        var index = 0
        while index < queue.count, parent[.recipe] == nil {
            let node = queue[index]
            index += 1
            for next in edges[node] ?? [] where parent[next] == nil && (capacity[node]?[next] ?? 0) > 0 {
                parent[next] = node
                queue.append(next)
            }
        }
        guard parent[.recipe] != nil else {
            // Exhaust recorded stock before testing what unchecked stacks could cover.
            if !pending.isEmpty {
                for id in pending.sorted() { connect(.bag, .item(id), Int.max) }
                pending.removeAll()
                continue
            }
            // The final search finds both unused units and stacks a chain of substitutions can free.
            for case let .item(id) in queue { spare.insert(id) }
            break
        }
        var path: [(PackingNode, PackingNode)] = []
        var node = PackingNode.recipe
        var amount = Int.max
        while let prior = parent[node], node != .bag {
            amount = min(amount, capacity[prior]?[node] ?? 0)
            path.append((prior, node))
            node = prior
        }
        for (from, to) in path {
            capacity[from, default: [:]][to, default: 0] -= amount
            capacity[to, default: [:]][from, default: 0] += amount
        }
    }
    let used = slots.enumerated().map { index, slot in
        Dictionary(uniqueKeysWithValues: slot.choices.compactMap { choice -> (String, Int)? in
            guard let used = capacity[.slot(index)]?[.item(choice.id)], used > 0 else { return nil }
            return (choice.id, used)
        })
    }
    return (used, spare)
}
