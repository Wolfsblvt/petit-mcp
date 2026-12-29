import Foundation

/// A whole-menu comparison. Each dish gets a fresh allocation of the same dated bag.
public enum OneIngredientAway: Sendable {
    public struct Group: Identifiable, Sendable {
        public let ingredient: String
        public fileprivate(set) var dishes: [DishGuide.Dish] = []
        public fileprivate(set) var aboveChefLevel: [DishGuide.Dish] = []
        public var id: String { ingredient }
    }

    case guidance(String)
    case matches([Group], ChefLevelEvidence?)

    /// Explain what the comparison can infer from dated counts.
    public static func coverage(copy: AdviceLanguage) -> String { copy.core(copy.core("A food you haven’t counted may already fill the gap. Check grades, cookware and unlocks in game. Each dish uses the bag separately.")) }

    public static let coverage = OneIngredientAway.coverage(copy: .tool)
}

extension RecipeGuide {
    /// Match the servers' short-list comparison against whole public tables. No bag IDs enter a request.
    public func oneIngredientAway(in plan: PlayGoals, chefLevel: Int? = nil, cookware: String? = nil,
                                  ingredient: CookingIngredient? = nil, mealEffect: String? = nil,
                                  dishType: String? = nil, learnedOnly: Bool = false,
                                  language: String = "eng", at now: Date = .now,
                                  groupRecipes: Set<String>? = nil, copy: AdviceLanguage = .tool) async throws -> OneIngredientAway {
        let counts = plan.planningBag(at: now).plan.latestCatalogueStacks.compactMapValues { stack in
            stack.quantity > 0 ? stack.quantity : nil
        }.filter { id, _ in
            IngredientTables.Table.allCases.contains { id.hasPrefix($0.rawValue + ".") }
        }
        guard !counts.isEmpty else {
            return .guidance(copy.core("Record a positive count for a cooking ingredient in your Bag, then compare dishes."))
        }

        async let publicMenu = dishGuide(language: language, requireRecipeIndex: true)
        async let publicFoods = oneAwayFoods(counts: counts, language: language)
        let (menu, foods) = try await (publicMenu, publicFoods)
        if let choices = menu.effectChoices(for: mealEffect, copy: copy) { return .guidance(choices) }
        let evidence = plan.chefLevelEvidence(stated: chefLevel, at: now)
        let wanted = Set(plan.collectionNotes.filter { $0.category == .dishes && $0.state == .wanted }.compactMap(\.catalogueID))
        var dishes = menu.matching(chefLevel: chefLevel, cookware: cookware, ingredient: ingredient,
                                   mealEffect: mealEffect, dishType: dishType, groupRecipes: groupRecipes)
        if learnedOnly {
            let learned = Set(menu.learned(in: plan, at: now).map(\.id))
            guard !learned.isEmpty else { return .guidance(copy.core("Save learned recipe-book marks for this planet, or compare all recipes.")) }
            dishes.removeAll { !learned.contains($0.id) }
        }
        func sortKey(_ dish: DishGuide.Dish) -> (Int, Int, Int, String, String) {
            let unconfirmed = (chefLevel != nil && dish.level == nil) || (cookware != nil && dish.cookware == nil)
            return (unconfirmed ? 1 : 0, wanted.contains(dish.id) ? 0 : 1, dish.level ?? Int.max, dish.name ?? "", dish.id)
        }
        dishes.sort { sortKey($0) < sortKey($1) }

        var groups: [String: OneIngredientAway.Group] = [:]
        for dish in dishes {
            try Task.checkCancellation()
            guard let line = dish.ingredientLine, !line.isEmpty,
                  let slot = Self.missingSlot(in: line, foods: foods, counts: counts) else { continue }
            let original = line.components(separatedBy: " + ")
            let shown = dish.displayIngredients?.components(separatedBy: " + ") ?? original
            let ingredient = shown.count == original.count ? shown[slot] : original[slot]
            if (dish.level ?? 0) > (evidence?.level ?? Int.max) {
                groups[ingredient, default: .init(ingredient: ingredient)].aboveChefLevel.append(dish)
            } else {
                groups[ingredient, default: .init(ingredient: ingredient)].dishes.append(dish)
            }
        }
        let ranked = groups.values.sorted {
            (-$0.dishes.count, -$0.aboveChefLevel.count, $0.ingredient)
                < (-$1.dishes.count, -$1.aboveChefLevel.count, $1.ingredient)
        }
        return .matches(ranked, evidence)
    }

    private struct HeldFood: Sendable {
        let id: String
        let labels: Set<String>
        let grade: Int?
    }

    private func oneAwayFoods(counts: [String: Int], language: String) async throws -> [HeldFood] {
        let fish: Set<String> = ["Freshwater Fish", "Saltwater Fish", "Freshwater and Saltwater Fish"]
        let seafood: Set<String> = ["Seafood", "Shellfish", "Crab", "Lobster", "Sea Urchin", "Shrimp"]
        var foods: [String: HeldFood] = [:]
        for table in IngredientTables.Table.allCases where counts.keys.contains(where: { $0.hasPrefix(table.rawValue + ".") }) {
            let rows = try await IngredientTables.rows(using: reader, table: table, language: language)
            for row in rows {
                guard let id = row.id, counts[id] != nil else { continue }
                var labels = Set((row.countsAs ?? []).compactMap { $0.name?.eng })
                if let kind = row.creatureClass?.eng {
                    labels.insert(kind)
                    if fish.contains(kind) { labels.insert("Fish") }
                    if seafood.contains(kind) { labels.insert("Seafood") }
                }
                foods[id] = HeldFood(id: id, labels: labels, grade: table == .critter ? row.rarity : row.cookingGrade)
            }
        }
        return foods.values.sorted { $0.id < $1.id }
    }

    private static func missingSlot(in line: String, foods: [HeldFood], counts: [String: Int]) -> Int? {
        let slots = line.components(separatedBy: " + ").map { part in
            let grade = IngredientTables.grades.first { part.lowercased().hasSuffix(" (\($0.key))") }
            let labels = grade.map { String(part.dropLast($0.key.count + 3)) } ?? part
            let alternatives = Set(labels.components(separatedBy: " / "))
            let choices = foods.filter { (grade == nil || $0.grade == grade?.value) && !$0.labels.isDisjoint(with: alternatives) }
                .map { RecipeIngredient(id: $0.id, name: $0.id) }
            return RecipeRequirement(label: part, quantity: 1, choices: choices, partial: false)
        }
        guard slots.lazy.filter({ $0.choices.isEmpty }).prefix(2).count < 2 else { return nil }
        // The servers add stacks in the order the ingredient line first offers them, with IDs sorted within a slot.
        var seen = Set<String>()
        let order = slots.flatMap(\.choices).map(\.id).filter { seen.insert($0).inserted }
        let used = allocate(slots, needed: slots.map(\.quantity), counts: counts, itemOrder: order).used
        let missing = used.indices.filter { used[$0].isEmpty }
        return missing.count == 1 ? missing.first : nil
    }
}
