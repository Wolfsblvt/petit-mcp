import Foundation

private func cookingConditions(level: Int?, cookware: String?, copy: AdviceLanguage) -> String {
    (level.map { copy.core("Chef Lv. %@", $0) } ?? copy.core("Check Chef Level")) + " · " + (cookware ?? copy.core("Check cookware"))
}

/// A public ingredient can have recipe links, broader ingredient classes, or both.
public struct CookingIngredient: Identifiable, Sendable {
    public let id: String
    public let name: String
    fileprivate var english: String? = nil
    fileprivate let links: Set<String>
    fileprivate let labels: Set<String>
    fileprivate var grade: Int? = nil
    fileprivate var normalPrice: Double? = nil
    /// Names and catalogue ingredient labels that may refer to this stack in a later gift report.
    public var possibleGiftNames: Set<String> { labels.union([name]) }

    public static let sample = [
        CookingIngredient(id: "sample.wheat", name: "Wheat", links: ["recipe.900001", "recipe.900002"], labels: ["wheat"])
    ]

    /// Keep a shared label open across grades and across the two languages.
    public func containsName(_ query: String) -> Bool {
        name.localizedStandardContains(query) || english?.localizedStandardContains(query) == true
    }

    public func matchesName(_ query: String) -> Bool {
        let key = RecipeGuide.catalogueNameKey(query)
        return [name, english].compactMap { $0 }.map(RecipeGuide.catalogueNameKey).contains(key)
    }

    public static func resolve(_ query: String, among items: [Self]) -> Self? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let item = items.first(where: { $0.id == term }) { return item }
        for form in [term, CatalogueReader.singular(term)].compactMap({ $0 }) {
            let matches = items.filter { $0.matchesName(form) }
            if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
        }
        return nil
    }

    fileprivate func lead(_ dish: DishGuide.Dish) -> String? {
        if links.contains(dish.id) { return name + " · Cooking link" }
        if !labels.isDisjoint(with: dish.ingredients) { return name + " · Ingredient label only" }
        return nil
    }
}

/// Alternative dishes are tried against the same counts. Combining orders belongs to packRecipes.
public struct PantryMenu: Sendable {
    public struct Dish: Identifiable, Sendable {
        public let id: String
        public let recipe: SavedRecipe
        public let goalID: UUID?
        public let detail: RecipeGuide.Recipe?
        public let level: Int?
        public let cookware: String?
        var ingredient: CookingIngredient?
        public internal(set) var legacyTitle: String? = nil
        public internal(set) var displayNameIsUnique = false
        var minimumPrice: Double? = nil
        var maximumPrice: Double? = nil
        var sale: DishSale? = nil
        var dishType: String? = nil
        public internal(set) var mealEffects: [DishGuide.MealEffect] = []
        /// A page of results or one saved goal cannot establish catalogue-wide uniqueness.
        public internal(set) var legacyNameIsUnique = false

        var ingredientListed: Bool {
            guard let ingredient else { return false }
            return recipe.ingredientChoices.contains { $0.id == ingredient.id }
        }

        public var ingredientEvidence: String? { ingredientEvidence(copy: .tool) }

        /// Keep a listed ingredient separate from a suggestion to verify it.
        public func ingredientEvidence(copy: AdviceLanguage) -> String? {
            guard let ingredient else { return nil }
            return ingredientListed ? copy.core("%@ · Listed ingredient option", ingredient.name) : copy.core("%@ · Check this ingredient in game", ingredient.name)
        }

        public var conditions: String { conditions(copy: .tool) }

        /// Present listed cooking requirements for this result.
        public func conditions(copy: AdviceLanguage) -> String {
            if goalID != nil { return recipe.station ?? "" }
            return [dishType, cookingConditions(level: level, cookware: cookware, copy: copy)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    public struct Choice: Identifiable, Sendable {
        public let dish: Dish
        public let packing: RecipePacking
        public var id: String { dish.id }

        /// Compare a successful cook from the allocated stacks with selling those same stacks normally.
        public var saleComparison: String { saleComparison(language: "eng") }

        public var showsSaleComparison: Bool { dish.sale != nil }

        public func saleComparison(language: String, copy: AdviceLanguage = .tool) -> String {
            let unit = GameMoney.name("Dough", language: language)
            let raw = normalRaw
            let sale = dish.sale ?? DishSale()
            let stacks = packing.ingredientUses.keys.sorted().map { id in
                let name = dish.recipe.ingredientChoices.first { $0.id == id }?.name ?? id
                return "\(packing.ingredientUses[id, default: 0]) × \(name)"
            }.joined(separator: ", ")
            let line = sale.line(normalRaw: raw, sellRaw: raw, currency: unit, stacks: stacks, language: copy)
            guard sale.fixed == nil, let low = dish.minimumPrice else { return line }
            let range = dish.maximumPrice.map { $0 == low ? low.formatted() : "\(low.formatted())–\($0.formatted())" }
                ?? "from \(low.formatted())"
            return line + copy.core(" · Catalogue base %@ %@", range, unit)
        }

        private var normalRaw: Double? { dish.detail?.rawValue(for: packing) }

        fileprivate var estimatedSale: ClosedRange<Double>? { dish.sale?.estimate(raw: normalRaw) }

        fileprivate var readiness: Int {
            if packing.covered {
                return dish.recipe.requirements?.contains { $0.requiresGradeCheck == true } == true ? 1 : 0
            }
            if !packing.recheck.isEmpty { return 2 }
            if packing.gaps.contains(where: { $0.slot.partial }) { return 2 }
            return packing.gaps.isEmpty ? 4 : 3
        }
    }

    public let dishes: [Dish]
    public let total: Int
    public let nextOffset: Int?
    public let unavailable: [String]
    public internal(set) var effectChoices: String? = nil

    public static func saved(in plan: PlayGoals) -> Self {
        let dishes = plan.goals.compactMap { goal -> Dish? in
            guard let recipe = goal.recipe, !recipe.isMaterialCraft else { return nil }
            return Dish(id: goal.id.uuidString, recipe: recipe, goalID: goal.id, detail: nil,
                        level: nil, cookware: recipe.station)
        }
        return Self(dishes: dishes, total: dishes.count, nextOffset: nil, unavailable: [])
    }

    public func choices(in plan: PlayGoals, bestPaidFirst: Bool = false, names: GameNames = .init(),
                        chefLevel: Int? = nil, copy: AdviceLanguage = .tool) -> [Choice] {
        let level = bestPaidFirst ? plan.chefLevelEvidence(stated: chefLevel)?.level : nil
        return dishes.map { dish in
            let packing = bestPaidFirst
                ? RecipePacking.cooking([(dish.recipe, 1)], in: plan, reserving: [:], names: copy == .player ? names : .init(), copy: copy)
                : dish.recipe.packing(in: plan, names: names, copy: copy)
            return Choice(dish: dish, packing: packing)
        }.sorted {
            if $0.dish.ingredientListed != $1.dish.ingredientListed { return $0.dish.ingredientListed }
            if bestPaidFirst {
                if $0.readiness != $1.readiness { return $0.readiness < $1.readiness }
                let aboveLeft = ($0.dish.level ?? 0) > (level ?? Int.max)
                let aboveRight = ($1.dish.level ?? 0) > (level ?? Int.max)
                if aboveLeft != aboveRight { return !aboveLeft }
                return DishSale.payOrder($0.estimatedSale, $1.estimatedSale) ?? false
            }
            if $0.packing.covered != $1.packing.covered { return $0.packing.covered }
            return $0.dish.recipe.title < $1.dish.recipe.title
        }
    }
}

private struct CookingTable: Decodable, Sendable {
    let sections: [Section]
    struct Section: Decodable, Sendable {
        let id: String
        let rows: [Row]
    }
    struct Row: Decodable, Sendable {
        let chef: Int?
        let level, from: Int?
        let title, requirement, unlocks, category, type: Text?
        let priceLow, priceHigh, price: Double?
        let cookware: Text?
        let dish, neighbor, feast: [Reference]?
        let effect, gift, what, length: Text?
        let chance, giftChance: Double?
        enum CodingKeys: String, CodingKey {
            case chef, level, from, title, requirement, unlocks, category, type, priceLow, priceHigh, price
            case cookware, dish, neighbor, feast, effect, gift, what, length, chance
            case giftChance = "gift_chance"
        }
    }
    struct Reference: Decodable, Sendable { let ref: String?; let name: Text? }
    typealias Text = IngredientTables.LocalText
}

/// One public cooking table. Filter and join the player's named reports on the device.
public struct DishGuide: Sendable {
    /// A cooking-table effect carries its own trigger and listed chance.
    public struct MealEffect: Sendable {
        public let name: String
        public let whenGifted: Bool
        public let chancePercent: Double?
        public let description: String?
        public let durationOrGain: String?
        var englishName: String?
        var englishDescription: String?

        /// A named effect may be a gift. An activity asks what the player can eat.
        func matches(_ query: String) -> Bool {
            if name.localizedCaseInsensitiveContains(query) || englishName?.localizedCaseInsensitiveContains(query) == true {
                return true
            }
            guard !whenGifted else { return false }
            if ["fishing", "angling", "angeln"].contains(query.lowercased()) {
                let english = [englishName, englishDescription].compactMap { $0 }.joined(separator: " ")
                if english.localizedCaseInsensitiveContains("angler") || english.localizedCaseInsensitiveContains("fish") {
                    return true
                }
            }
            return description?.localizedCaseInsensitiveContains(query) == true ||
                englishDescription?.localizedCaseInsensitiveContains(query) == true
        }

        public var label: String { label(copy: .tool) }

        /// Present reported meal-effect conditions along with their listed chance.
        public func label(copy: AdviceLanguage) -> String {
            let chance = chancePercent.map { percent in
                let shown = copy.usesLocalizedProse ? percent.formatted(.number.locale(PlayerLanguage.locale)) : percent.formatted()
                return copy.core("%@%% chance", shown)
            }
            return [name, whenGifted ? copy.core("When gifted") : copy.core("When eaten"), chance]
                .compactMap { $0 }.joined(separator: " · ")
        }

        public var report: String { report(copy: .tool) }

        public func report(copy: AdviceLanguage) -> String {
            [label(copy: copy), description, durationOrGain].compactMap { $0 }.joined(separator: " · ")
        }
    }

    public struct Dish: Identifiable, Sendable {
        public let id: String
        public let name: String?
        public let slug: String?
        public let level: Int?
        public let cookware: String?
        var english: String? = nil
        var localType: String? = nil
        public var displayType: String? { localType ?? dishType }
        var localStation: String? = nil
        var ingredients: Set<String> = []
        var ingredientLine: String? = nil
        var localIngredientLine: String? = nil
        public var displayIngredients: String? { localIngredientLine ?? ingredientLine }
        public internal(set) var dishType: String? = nil
        var cookingCategory: String? = nil
        public internal(set) var listedMinSellPrice: Double? = nil
        public internal(set) var listedMaxSellPrice: Double? = nil
        public internal(set) var fixedSellPrice: Double? = nil
        var secretTeachers: [String] = []
        public internal(set) var mealEffects: [MealEffect] = []

        public var conditions: String { conditions(copy: .tool) }

        /// Present the level and cookware requirements from the public menu.
        public func conditions(copy: AdviceLanguage) -> String {
            cookingConditions(level: level, cookware: localStation ?? cookware, copy: copy)
        }
    }

    public struct Idea: Identifiable, Sendable {
        public let dish: Dish
        public let title: String
        public let entry: CollectionNote?
        public let conditionsUnknown: Bool
        public let ambiguous: Bool
        public let ingredientLead: String?
        public var id: String { dish.id }
        public var observation: RecipeBookEntry? = nil
        public var status: String { status(copy: .tool) }

        public func status(copy: AdviceLanguage) -> String {
            let state = PlayGoals.recipeKnowledge(observation, legacy: entry)
            if state == .pending { return copy.core("Check the recipe observation time") }
            if let observation, state == .conflicting {
                return copy.core("Conflicting recipe book and collection reports · %@", observation.observedAt)
            }
            if let observation { return copy.core("Observed %@ · %@", copy.core(observation.mark.rawValue), observation.observedAt) }
            if ambiguous { return copy.core("Several recipes share this name") }
            return entry == nil ? copy.core("Unrecorded") : copy.core("Wanted")
        }
    }

    let dishes: [Dish]
    var milestones: [CookingMilestone] = []
    var tierThresholds: [Int: Int] = [:]
    var tierSaleBonuses: [Int: Double] = [:]

    func sale(for dish: Dish, readings: CookingReadings) -> DishSale {
        if let fixed = dish.fixedSellPrice { return DishSale(fixed: fixed) }
        let tier = readings.tier(dish.id, thresholds: tierThresholds.count == 4 ? tierThresholds : [:])
        if let bonus = tier.flatMap({ tierSaleBonuses[$0] }) { return DishSale(bonus: bonus) }
        if tierSaleBonuses.count == 4, let low = tierSaleBonuses.values.min(), let high = tierSaleBonuses.values.max() {
            return DishSale(possibleBonus: low...high)
        }
        return DishSale()
    }
    var savedAt: Date?

    public func recipeCandidates(_ label: String) -> [Dish] {
        let key = Self.recipeNameKey(label)
        var seen = Set<String>()
        return dishes.filter { dish in
            [dish.name, dish.english].compactMap { $0 }.map(Self.recipeNameKey).contains(key) && seen.insert(dish.id).inserted
        }
    }

    /// Return exact visible titles only when the public guide identifies one recipe.
    public func recipeBookMatches(_ lines: [String]) -> [Dish] {
        let visible = Set(lines.map(Self.recipeNameKey))
        var matches: [String: [String: Dish]] = [:]
        for dish in dishes {
            for name in [dish.name, dish.english].compactMap({ $0 }) where !name.isEmpty {
                let key = Self.recipeNameKey(name)
                if visible.contains(key) { matches[key, default: [:]][dish.id] = dish }
            }
        }
        var seen = Set<String>()
        return lines.compactMap { line in
            let key = Self.recipeNameKey(line)
            guard seen.insert(key).inserted, let matches = matches[key], matches.count == 1 else { return nil }
            return matches.values.first
        }
    }

    /// Dishes the recipe book or older Dishes notes show as learned at this time.
    public func learned(in plan: PlayGoals, at now: Date) -> [Dish] {
        dishes.filter { dish in
            let mark = plan.recipeBookEntries.first { $0.recipeID == dish.id }
            let legacy = [dish.name, dish.english].compactMap { $0 }.compactMap { name in
                plan.recipeCollectionEntry(named: name, recipeID: dish.id, uniqueName: uniquelyIdentifies(name, as: dish.id))
            }.first
            return PlayGoals.recipeKnowledge(mark, legacy: legacy, at: now) == .learned
        }
    }

    public func recipeBookDish(id: String) -> Dish? {
        dishes.first { $0.id == id }
    }

    public func uniquelyIdentifies(_ name: String, as recipeID: String) -> Bool {
        recipeBookMatches([name]).first?.id == recipeID
    }

    private static func recipeNameKey(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// When the player's words don't match a title or description literally, let Sprout choose by meaning.
    public func effectChoices(for query: String?, copy: AdviceLanguage = .tool) -> String? {
        guard let query, !query.isEmpty else { return nil }
        let effects = dishes.flatMap(\.mealEffects)
        guard !effects.contains(where: { $0.matches(query) }) else { return nil }
        var choices: [String: String] = [:]
        for effect in effects where !effect.whenGifted {
            let name = effect.name.replacingOccurrences(of: #"\s+[IVX]+$"#, with: "", options: .regularExpression)
            if let description = effect.description, !description.isEmpty, choices[name]?.isEmpty != false { choices[name] = description }
            else if choices[name] == nil { choices[name] = "" }
        }
        guard !choices.isEmpty else { return copy.core("No eating effects available in this menu. Check the cooking guide in game.") }
        let lines = choices.keys.sorted().map { name in
            guard let detail = choices[name], !detail.isEmpty else { return name + " · " + copy.core("Check in game") }
            return name + " · " + detail
        }
        return ([copy.core("Miracle Parade · When eaten. Match the activity to a description, then ask again with that effect name.")] + lines)
            .joined(separator: "\n")
    }

    func matching(chefLevel: Int?, cookware: String?, ingredient: CookingIngredient?,
                  mealEffect: String?, dishType: String? = nil, groupRecipes: Set<String>? = nil) -> [Dish] {
        var seen = Set<String>()
        let effectQuery = mealEffect?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return dishes.filter { dish in
            if let dishType, dish.dishType?.caseInsensitiveCompare(dishType) != .orderedSame,
               dish.localType?.caseInsensitiveCompare(dishType) != .orderedSame { return false }
            if let ingredient, ingredient.lead(dish) == nil { return false }
            if let groupRecipes, !groupRecipes.contains(dish.id) { return false }
            if !effectQuery.isEmpty && !dish.mealEffects.contains(where: { $0.matches(effectQuery) }) { return false }
            if let chefLevel, let level = dish.level, level > chefLevel { return false }
            if let cookware, let station = dish.cookware,
               station.caseInsensitiveCompare(cookware) != .orderedSame,
               dish.localStation?.caseInsensitiveCompare(cookware) != .orderedSame { return false }
            return seen.insert(dish.id).inserted
        }
    }

    /// The journal identifies dishes by name. A shared title cannot prove which recipe was found.
    public func ideas(in plan: PlayGoals, chefLevel: Int?, cookware: String?, ingredient: CookingIngredient? = nil,
                      mealEffect: String? = nil, dishType: String? = nil, bestPaidFirst: Bool = false,
                      at now: Date = .now, groupRecipes: Set<String>? = nil) -> [Idea] {
        var ids: [String: Set<String>] = [:]
        for dish in dishes {
            for name in [dish.name, dish.english].compactMap({ $0 }) { ids[Self.recipeNameKey(name), default: []].insert(dish.id) }
        }
        var result: [Idea] = []
        for dish in matching(chefLevel: chefLevel, cookware: cookware, ingredient: ingredient, mealEffect: mealEffect,
                             dishType: dishType, groupRecipes: groupRecipes) {
            guard let title = dish.name, !title.isEmpty else { continue }
            let matchingIDs = ids[Self.recipeNameKey(title)] ?? []
            let ambiguous = matchingIDs.count > 1
            let entry = [title, dish.english].compactMap { $0 }.compactMap { name in
                plan.recipeCollectionEntry(named: name, recipeID: dish.id, uniqueName: ids[Self.recipeNameKey(name)] == [dish.id])
            }.first
            let observation = plan.recipeBookEntries.first { $0.recipeID == dish.id }
            if PlayGoals.recipeKnowledge(observation, legacy: entry, at: now) == .learned { continue }
            let unknown = (chefLevel != nil && dish.level == nil) || (cookware != nil && dish.cookware == nil)
            result.append(Idea(dish: dish, title: title, entry: entry, conditionsUnknown: unknown, ambiguous: ambiguous,
                               ingredientLead: ingredient?.lead(dish), observation: observation))
        }
        let level = bestPaidFirst ? plan.chefLevelEvidence(stated: chefLevel, at: now)?.level : nil
        result.sort { a, b in
            if bestPaidFirst, let order = Self.payOrder(a.dish, b.dish, level: level) { return order }
            if a.conditionsUnknown != b.conditionsUnknown { return !a.conditionsUnknown }
            if (a.entry == nil) != (b.entry == nil) { return a.entry != nil }
            let left = a.dish.level ?? Int.max, right = b.dish.level ?? Int.max
            if left != right { return left < right }
            if a.title != b.title { return a.title < b.title }
            return a.id < b.id
        }
        return result
    }

    /// A saved level is a reason to put a dish later, never a reason to hide it.
    fileprivate static func payOrder(_ a: Dish, _ b: Dish, level: Int?) -> Bool? {
        let aboveA = (a.level ?? 0) > (level ?? Int.max)
        let aboveB = (b.level ?? 0) > (level ?? Int.max)
        if aboveA != aboveB { return !aboveA }
        if a.listedMinSellPrice != b.listedMinSellPrice {
            return (a.listedMinSellPrice ?? -1) > (b.listedMinSellPrice ?? -1)
        }
        return nil
    }

    public static let sample = DishGuide(dishes: [
        Dish(id: "recipe.900001", name: "Sample Garden Loaf", slug: nil, level: 1, cookware: "Oven"),
        Dish(id: "recipe.900002", name: "Sample Wheat Crackers", slug: nil, level: 2, cookware: "Oven")
    ])
}

private extension CookingTable {
    /// Secret recipes are linked by public recipe ID, including variants omitted from Neighbor profiles.
    var secretTeachers: [String: [String]] {
        var result: [String: [String]] = [:]
        for row in sections.first(where: { $0.id == "secret-recipes" })?.rows ?? [] {
            let names = (row.neighbor ?? []).compactMap { $0.name?.eng ?? $0.ref }
            for id in (row.dish ?? []).compactMap(\.ref) {
                for name in names where result[id]?.contains(name) != true {
                    result[id, default: []].append(name)
                }
            }
        }
        return result
    }

    /// Index effects by the exact published recipe ID, independently of names and ingredient grades.
    func effectsByDish(language: String) -> [String: [DishGuide.MealEffect]] {
        var details: [String: Row] = [:]
        for row in sections.first(where: { $0.id == "meal-effects" })?.rows ?? [] {
            if let name = row.effect?.eng { details[name] = row }
        }
        var result: [String: [DishGuide.MealEffect]] = [:]
        for row in sections.first(where: { $0.id == "dish-effects" })?.rows ?? [] {
            for (title, chance, gifted) in [(row.effect, row.chance, false), (row.gift, row.giftChance, true)] {
                guard let name = title?.localized(language), !name.isEmpty else { continue }
                let detail = details[title?.eng ?? name]
                let effect = DishGuide.MealEffect(name: name, whenGifted: gifted,
                    chancePercent: chance.flatMap { (0...100).contains($0) ? $0 : nil },
                    description: detail?.what?.localized(language), durationOrGain: detail?.length?.localized(language),
                    englishName: title?.eng, englishDescription: detail?.what?.eng)
                for id in (row.dish ?? []).compactMap(\.ref) {
                    result[id, default: []].append(effect)
                }
            }
        }
        return result
    }
}

extension RecipeGuide {
    private enum RewardStock: Int {
        case covered, checkGrades, checkCounts, short, incomplete, unavailable
    }

    /// Compare one discovery against the supplies left after this visit's recipes and gifts.
    /// Keep discovery order within each stock status, as in the private visit planner.
    public func rewardDish(from menu: DishGuide, in stored: PlayGoals, packing goals: [PlayGoal],
                           language: String, sample: Bool) async throws -> String {
        let now = Date.now
        let (plan, warning) = stored.planningBag(at: now)
        var lines = [warning].compactMap { $0 }
        let cooking = CookingReadings(plan.cookingReports, at: now)
        if !cooking.future.isEmpty { lines.append("Check cooking reports dated after this visit.") }
        let level = cooking.fact { $0.chefLevel }?.value
        let ideas = menu.ideas(in: plan, chefLevel: level, cookware: nil, at: now)
        let hasCounts = !plan.recordedIngredients.isEmpty || !plan.cropBag.isEmpty
        let hasLocks = plan.recipeBookEntries.contains { $0.mark == .locked } || plan.recipeTimeWarning(at: now) != nil
        let limit = hasCounts || !cooking.cookware.isEmpty || hasLocks ? 6 : 1
        var reserves: [String: Int] = [:]
        if !goals.isEmpty {
            let batches = goals.compactMap { goal in goal.recipe.map { (recipe: $0, crafts: goal.batchSize) } }
            let held = RecipePacking.cooking(batches, holding: goals.compactMap(\.giftVisit), in: plan, reserving: [:])
            if !held.covered {
                lines.append("Check supplies for your planned recipes and gifts before choosing another dish.")
                lines.append(held.report)
                return lines.joined(separator: "\n")
            }
            reserves = held.ingredientUses
            lines.append("Your visit’s recipes and gifts keep their reserved ingredients.")
        }

        var blocked: [String] = []
        var best: (stock: RewardStock, report: String)?
        for idea in ideas.prefix(limit) {
            let state = PlayGoals.recipeKnowledge(idea.observation, legacy: idea.entry, at: now)
            if idea.ambiguous || state == .locked || state == .conflicting || state == .pending {
                blocked.append("Check the recipe book for \(idea.title) · \(idea.status).")
                continue
            }
            if let check = CookingReadings.cookwareCheck(for: idea.dish.cookware, in: cooking.cookware) {
                blocked.append("\(idea.title) · " + check)
                continue
            }
            let heading = [idea.title, idea.dish.conditions, idea.status].joined(separator: " · ")
            var stock = RewardStock.unavailable
            var report = "The ingredient list couldn’t be checked. Confirm it in game."
            if !sample, let slug = idea.dish.slug,
               let detail = try? await recipe(slug, language: language), detail.id == idea.id, !detail.isMaterialCraft {
                let card = SavedRecipe(detail)
                let packed = RecipePacking.cooking([(card, 1)], in: plan, reserving: reserves)
                report = packed.report
                if packed.covered {
                    stock = card.requirements?.contains { $0.requiresGradeCheck == true } == true ? .checkGrades : .covered
                } else if card.requirements?.allSatisfy({ ($0.quantity ?? 0) > 0 && !$0.choices.isEmpty }) != true {
                    stock = .incomplete
                } else if !packed.recheck.isEmpty || packed.hasUncheckedOptions {
                    stock = .checkCounts
                } else if !packed.gaps.isEmpty {
                    stock = .short
                }
                for gap in packed.gaps {
                    let options = gap.slot.choices.prefix(3).map(\.name).joined(separator: " or ")
                    if options != gap.slot.label { report += "\n\(gap.slot.label) · Try \(options)." }
                }
            }
            try Task.checkCancellation()
            if stock.rawValue < (best?.stock.rawValue ?? Int.max) { best = (stock, heading + "\n" + report) }
            if stock == .covered { break }
        }
        if let best {
            lines.append(best.report)
            if best.stock != .covered && best.stock != .checkGrades { lines += blocked }
            lines.append("Check the discovery mark, Chef Level and cookware in game before cooking.")
        } else if blocked.isEmpty {
            lines.append("No distinct dish to suggest from this menu. Check your recipe book.")
        } else {
            lines += blocked
        }
        return lines.joined(separator: "\n")
    }

    /// Search this public list locally so typing and bag quantities stay on the phone.
    public func cookingIngredients(language: String = "eng") async throws -> [CookingIngredient] {
        try await cookingIngredients(list: "forage", language: language)
    }

    private func cookingIngredients(list: String, language: String = "eng") async throws -> [CookingIngredient] {
        let items = try await reader.read([CatalogueValue].self, path: list, route: list + "-list", params: [], language: language, publicGuide: true)
        var seen = Set<String>()
        let choices = items.compactMap { item -> CookingIngredient? in
            guard let id = item["id"]?.string, id.hasPrefix(list + "."),
                  let name = item["name"]?.localized(language)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, seen.insert(id).inserted else { return nil }
            let english = item["name"]?.english ?? name
            var names = [english] + (item["countsAs"]?.array ?? []).compactMap { $0["name"]?.english }
            if let group = item["creatureClass"]?.english {
                names.append(group)
                names.append(["Freshwater Fish", "Saltwater Fish"].contains(group) ? "Fish" : "Seafood")
            }
            let links = Set((item["cooksInto"]?.array ?? []).compactMap { $0["id"]?.string })
            let grade = list == "critter" ? item["rarity"] : item["cookingGrade"]
            let number = grade?["value"] ?? grade
            var food = CookingIngredient(id: id, name: name, english: english, links: links,
                                         labels: Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }))
            if case .integer(let value)? = number { food.grade = value }
            food.normalPrice = item["sellPrice"]?.listedPrice ?? item["sellPrice"]?["game"]?.listedPrice
            return food
        }
        guard !choices.isEmpty else { throw Failure.unavailable }
        return choices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Sprout reads whole food tables, never a request containing an ingredient or a bag ID.
    public func menuIngredients(language: String = "eng") async throws -> [CookingIngredient] {
        var ingredients: [CookingIngredient] = []
        for list in ["crop", "forage", "critter"] {
            do {
                ingredients += try await cookingIngredients(list: list, language: language)
            } catch {
                try Task.checkCancellation()
                // An unavailable table must not hide a different table's usable entries.
            }
        }
        guard !ingredients.isEmpty else { throw Failure.unavailable }
        return ingredients
    }

    /// Resolve a food group and acquisition examples locally from the same tables used for quest clues.
    public func ingredientGroup(_ words: String, language: String, copy: AdviceLanguage = .tool) async throws -> (ids: Set<String>, notes: [String])? {
        try await QuestPantry.read(using: reader, language: language).groupDishes(words, copy: copy)
    }

    /// Use public links to choose cards to check. Only the exact recipe slots can cover a cook.
    func pantryLeads(in plan: PlayGoals, reserving: [String: Int], dishes: [DishGuide.Dish]) async throws -> [String: Int] {
        let available = plan.latestCatalogueStacks.compactMap { id, stack -> (id: String, quantity: Int)? in
            guard id.hasPrefix("crop.") || id.hasPrefix("forage.") else { return nil }
            let reserved = reserving[id] ?? 0
            guard stack.quantity > reserved, !plan.needsRecount(stack, ingredientID: id) else { return nil }
            return (id, stack.quantity - reserved)
        }
        let plentiful = available.sorted { (-$0.quantity, $0.id) < (-$1.quantity, $1.id) }.prefix(3).map(\.id)
        var leads: [String: Int] = [:]
        for list in ["crop", "forage"] where plentiful.contains(where: { $0.hasPrefix(list + ".") }) {
            guard let items = try? await cookingIngredients(list: list) else {
                try Task.checkCancellation()
                continue
            }
            for item in items where plentiful.contains(item.id) {
                for dish in dishes where item.lead(dish) != nil {
                    leads[dish.id, default: 0] += 1
                }
            }
        }
        return leads
    }

    /// Read the catalogue once for the list. Only a selected recipe needs ingredient details.
    public func dishGuide(language: String = "eng") async throws -> DishGuide {
        try await dishGuide(language: language, requireRecipeIndex: false)
    }

    func dishGuide(language: String, requireRecipeIndex: Bool) async throws -> DishGuide {
        let result = try await reader.wholeTable(CookingTable.self, path: "datasets/cooking", route: "cooking", language: language)
        let table = result.table
        guard let rows = table.sections.first(where: { $0.id == "dishes" })?.rows else { throw Failure.unavailable }
        struct Listing: Decodable, Sendable {
            let id: String
            let slug: String
            let name: CookingTable.Text?
            let extra: [Fact]?
            struct Fact: Decodable, Sendable { let label, value: CookingTable.Text? }
            func ingredientLine(language: String) -> String? {
                guard let value = extra?.first(where: { $0.label?.eng == "Ingredients" })?.value else { return nil }
                return language == "eng" ? value.eng : value.localized(language)
            }
            var ingredients: Set<String> {
                Set(QuestPantry.slots(ingredientLine(language: "eng") ?? "").flatMap { $0 }.map { $0.lowercased() })
            }
            var dishType: String? { extra?.first { $0.label?.eng == "Dish type" }?.value?.eng }
        }
        let index: [Listing]
        do {
            index = try await reader.read([Listing].self, path: "recipe", route: "recipe-list", params: [],
                                          language: language, publicGuide: true)
        } catch {
            try Task.checkCancellation()
            // The cooking table itself gives dish names, levels and effects even without the recipe index.
            guard !requireRecipeIndex,
                  rows.contains(where: { $0.dish?.contains(where: { $0.name?.eng != nil }) == true }) else { throw error }
            index = []
        }
        let listings = Dictionary(grouping: index, by: \.id)
        let effects = table.effectsByDish(language: language)
        let teachers = table.secretTeachers
        var fixed: [String: Double] = [:]
        for row in table.sections.first(where: { $0.id == "miracle-feasts" })?.rows ?? [] {
            guard let price = row.price, price.isFinite, price >= 0 else { continue }
            for id in (row.feast ?? []).compactMap(\.ref) { fixed[id] = price }
        }
        var dishes: [DishGuide.Dish] = []
        for row in rows {
            for item in row.dish ?? [] {
                guard let id = item.ref, id.hasPrefix("recipe.") else { continue }
                let link = listings[id]?.count == 1 ? listings[id]?.first : nil
                let english = (item.name?.eng ?? link?.name?.eng)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = [item.name?.names[language], link?.name?.names[language], english]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
                let station = row.cookware?.eng?.trimmingCharacters(in: .whitespacesAndNewlines)
                let low = row.priceLow.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                let high = row.priceHigh.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                let feastPrice = row.category?.eng == "Miracle Feast" && low == high ? low : nil
                dishes.append(.init(id: id, name: name, slug: link?.slug,
                                    level: row.chef.flatMap { $0 > 0 ? $0 : nil },
                                    cookware: station?.isEmpty == true ? nil : station, english: english,
                                    localType: row.type?.localized(language), localStation: row.cookware?.localized(language),
                                    ingredients: link?.ingredients ?? [],
                                    ingredientLine: link?.ingredientLine(language: "eng"),
                                    localIngredientLine: link?.ingredientLine(language: language),
                                    dishType: row.type?.eng ?? link?.dishType,
                                    cookingCategory: row.category?.eng,
                                    listedMinSellPrice: low, listedMaxSellPrice: high, fixedSellPrice: fixed[id] ?? feastPrice,
                                    secretTeachers: teachers[id] ?? [], mealEffects: effects[id] ?? []))
            }
        }
        let milestones = (table.sections.first { $0.id == "chef-levels" }?.rows ?? []).compactMap { row -> CookingMilestone? in
            guard let level = row.level, level > 0 else { return nil }
            let displayFacts = [row.title, row.requirement, row.unlocks].compactMap { fact -> String? in
                if let name = fact?.names[language], !name.isEmpty { return name }
                guard let fallback = fact?.eng else { return nil }
                return language == "eng" ? fallback : AdviceLanguage.player.core("%@ (catalogue wording unconfirmed)", fallback)
            }
            return CookingMilestone(level: level, title: row.title?.eng, requirement: row.requirement?.eng,
                                    unlocks: row.unlocks?.eng, displayFacts: displayFacts)
        }.sorted { $0.level < $1.level }
        var thresholds: [Int: Int] = [:]
        var bonuses: [Int: Double] = [:]
        for row in table.sections.first(where: { $0.id == "proficiency" })?.rows ?? [] {
            if let level = row.level, let percent = row.from, (1...4).contains(level), (0...100).contains(percent) {
                thresholds[level] = percent
                if let bonus = row.price, (0...100).contains(bonus) { bonuses[level] = bonus }
            }
        }
        return DishGuide(dishes: dishes, milestones: milestones, tierThresholds: thresholds, tierSaleBonuses: bonuses,
                         savedAt: result.savedAt)
    }

    /// Count open ingredients on the short public lines before paging. The full card still decides stock coverage.
    private func menuFit(_ dishes: [DishGuide.Dish], in plan: PlayGoals) async throws
        -> (gaps: [String: Int], values: [String: Double]) {
        var counts: [String: Int] = [:]
        let dated = plan.planningBag(at: .now).plan
        for (id, stack) in dated.latestCatalogueStacks where stack.quantity > 0 && !plan.needsRecount(stack, ingredientID: id) {
            counts[id] = stack.quantity
        }
        guard !counts.isEmpty else { return ([:], [:]) }
        var foods: [CookingIngredient] = []
        for list in ["crop", "forage", "critter"] where counts.keys.contains(where: { $0.hasPrefix(list + ".") }) {
            if let items = try? await cookingIngredients(list: list) {
                foods += items.filter { counts[$0.id] != nil }
            }
            try Task.checkCancellation()
        }
        let prices = Dictionary(foods.compactMap { food in food.normalPrice.map { (food.id, $0) } },
                                uniquingKeysWith: { first, _ in first })
        var gaps: [String: Int] = [:]
        var values: [String: Double] = [:]
        for dish in dishes {
            let parts = dish.ingredientLine?.components(separatedBy: " + ") ?? []
            let linked = foods.contains { $0.links.contains(dish.id) }
            let slots = parts.map { part in
                let labels = Set(QuestPantry.slots(part).flatMap { $0 }.map { $0.lowercased() })
                let grade = IngredientTables.grades.first { part.lowercased().hasSuffix("(\($0.key))") }?.value
                let choices = foods.filter { (grade == nil || $0.grade == grade) && !$0.labels.isDisjoint(with: labels) }
                    .map { RecipeIngredient(id: $0.id, name: $0.name) }
                return RecipeRequirement(label: part, quantity: 1, choices: choices, partial: false)
            }
            let used = allocate(slots, needed: slots.map(\.quantity), counts: counts).used.flatMap { $0 }
            let missing = parts.count - used.reduce(0) { $0 + $1.value }
            if linked || missing < parts.count { gaps[dish.id] = missing }
            if missing == 0, !used.isEmpty, used.allSatisfy({ prices[$0.key] != nil }) {
                values[dish.id] = used.reduce(0) { $0 + prices[$1.key, default: 0] * Double($1.value) }
            }
        }
        // A link without an ingredient line establishes a lead, but cannot establish full coverage.
        let unknown = gaps.values.max() ?? 0
        for dish in dishes where dish.ingredientLine == nil && gaps[dish.id] != nil {
            gaps[dish.id] = unknown
        }
        return (gaps, values)
    }

    /// The public menu lacks ingredient slots. Request details only for the page the player is comparing.
    public func menu(chefLevel: Int?, cookware: String?, offset: Int, ingredient: CookingIngredient? = nil,
                     mealEffect: String? = nil, dishType: String? = nil, bestPaidFirst: Bool = false,
                     plan: PlayGoals? = nil, learnedOnly: Bool = false, language: String = "eng",
                     groupRecipes: Set<String>? = nil, copy: AdviceLanguage = .tool) async throws -> PantryMenu {
        guard offset >= 0, chefLevel.map({ $0 > 0 }) ?? true else { throw Failure.invalidQuery }
        let guide = try await dishGuide(language: language)
        if let choices = guide.effectChoices(for: mealEffect, copy: copy) {
            return PantryMenu(dishes: [], total: 0, nextOffset: nil, unavailable: [], effectChoices: choices)
        }
        var matches = guide.matching(chefLevel: chefLevel, cookware: cookware, ingredient: ingredient,
                                     mealEffect: mealEffect, dishType: dishType, groupRecipes: groupRecipes)
        let readings = CookingReadings(plan?.cookingReports ?? [])
        if let plan, learnedOnly {
            let known = Set(guide.learned(in: plan, at: .now).map(\.id))
            matches.removeAll { !known.contains($0.id) }
        }
        if let plan, bestPaidFirst {
            let (gaps, values) = try await menuFit(matches, in: plan)
            if !gaps.isEmpty && ingredient == nil && groupRecipes == nil { matches.removeAll { gaps[$0.id] == nil } }
            let level = plan.chefLevelEvidence(stated: chefLevel)?.level
            let estimates = Dictionary(uniqueKeysWithValues: matches.compactMap { dish in
                guide.sale(for: dish, readings: readings).estimate(raw: values[dish.id]).map { (dish.id, $0) }
            })
            matches.sort { a, b in
                if gaps[a.id] != gaps[b.id] { return gaps[a.id, default: Int.max] < gaps[b.id, default: Int.max] }
                let aboveA = (a.level ?? 0) > (level ?? Int.max)
                let aboveB = (b.level ?? 0) > (level ?? Int.max)
                if aboveA != aboveB { return !aboveA }
                return DishSale.payOrder(estimates[a.id], estimates[b.id]) ?? false
            }
        }
        if mealEffect != nil, let level = plan?.chefLevelEvidence(stated: chefLevel)?.level {
            matches.sort { ($0.level ?? Int.max) <= level && ($1.level ?? Int.max) > level }
        }
        let page = matches.dropFirst(offset).prefix(5)
        var dishes: [PantryMenu.Dish] = []
        var unavailable: [String] = []
        for row in page {
            let id = row.id
            try Task.checkCancellation()
            let saved = mealEffect == nil ? nil : plan?.goals.compactMap(\.recipe).first(where: { $0.recipeID == id })
            let sale = guide.sale(for: row, readings: readings)
            do {
                guard let slug = row.slug else { throw Failure.missing }
                let detail = try await recipe(slug, language: language)
                guard detail.id == id, !detail.isMaterialCraft else { throw Failure.missing }
                dishes.append(.init(id: id, recipe: SavedRecipe(detail), goalID: nil, detail: detail,
                                    level: row.level, cookware: row.localStation ?? row.cookware, ingredient: ingredient,
                                    legacyTitle: row.english, displayNameIsUnique: guide.uniquelyIdentifies(detail.title, as: id),
                                    minimumPrice: row.listedMinSellPrice, maximumPrice: row.listedMaxSellPrice,
                                    sale: sale, dishType: row.localType ?? row.dishType, mealEffects: row.mealEffects,
                                    legacyNameIsUnique: guide.uniquelyIdentifies(row.english ?? detail.title, as: id)))
            } catch {
                try Task.checkCancellation()
                if let saved {
                    dishes.append(.init(id: id, recipe: saved, goalID: nil, detail: nil, level: row.level,
                                        cookware: row.localStation ?? row.cookware, ingredient: ingredient,
                                        legacyTitle: row.english, displayNameIsUnique: guide.uniquelyIdentifies(saved.title, as: id),
                                        minimumPrice: row.listedMinSellPrice, maximumPrice: row.listedMaxSellPrice,
                                        sale: sale, dishType: row.localType ?? row.dishType, mealEffects: row.mealEffects))
                    continue
                }
                if mealEffect == nil && groupRecipes == nil {
                    guard case Failure.missing = error else { throw error }
                }
                unavailable.append(row.slug ?? row.name ?? id)
            }
        }
        let end = offset + page.count
        return PantryMenu(dishes: dishes, total: matches.count, nextOffset: end < matches.count ? end : nil,
                          unavailable: unavailable)
    }
}
