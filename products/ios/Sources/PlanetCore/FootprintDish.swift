import Foundation

extension RecipeGuide {
    /// A learned dish for an open "Cook a Dish" Footprint, or the one thing to check before choosing one.
    public struct FootprintDish: Sendable {
        public enum Status: String, Sendable {
            case dishNamed = "dish_named", dailyCapReported = "daily_cap_reported", recountFirst = "recount_first"
            case noCoveredDish = "no_covered_dish", needsLearnedRecipes = "needs_learned_recipes"
            case needsBagCounts = "needs_bag_counts", checkCookware = "check_cookware"
            case referenceUnavailable = "reference_unavailable"
        }

        public let status: Status
        public let dishName: String?
        public let action: String
    }

    /// Each group is a short list of the cheapest learned dishes, so one answer reads a handful of cards.
    private static let footprintCandidates = 12

    /// Name a learned dish for a cooking Footprint from the stock left after the saved plan's own holds.
    ///
    /// Open recipe goals, saved gifts and the player's minimums keep their stock first. A dish that a cooking report
    /// shows at its daily cap, a stack that needs a recount, a missing count or a locked appliance becomes the thing
    /// to check. Nothing is reserved or recorded.
    public func footprintDish(in stored: PlayGoals, clock: BeforeResetGuide, keeping minimums: [String: Int]) async throws -> FootprintDish {
        let now = clock.now
        let (plan, _) = stored.planningBag(at: now)
        guard let guide = try? await dishGuide() else {
            try Task.checkCancellation()
            return .init(status: .referenceUnavailable, dishName: nil,
                         action: "The recipe list could not be read. Cook any dish you know in game.")
        }
        let learned = guide.learned(in: plan, at: now)
        guard !learned.isEmpty else {
            return .init(status: .needsLearnedRecipes, dishName: nil,
                         action: "Cook any dish you know in game. Saving your recipe book lets the plan pick one from your bag.")
        }
        guard (plan.recordedIngredients + plan.cropBag).contains(where: { $0.quantity > 0 }) else {
            return .init(status: .needsBagCounts, dishName: nil,
                         action: "Cook any dish you know in game, or count your bag so the plan can pick one.")
        }
        let readings = CookingReadings(plan.cookingReports, clock: clock, at: now)
        let level = readings.fact { $0.chefLevel }?.value
        let reserves = plan.giftReserves(keeping: minimums, otherGifts: plan.openPackingGoals.compactMap(\.giftVisit), at: now).reserves
        let cappedIDs = Set(learned.filter { dish in
            if case .capped = readings.dailyLimit(dish.id) { return true }
            return false
        }.map(\.id))
        var fallback: FootprintDish?
        var sawCandidate = false
        for (group, isCapped) in [(learned.filter { !cappedIDs.contains($0.id) }, false),
                                  (learned.filter { cappedIDs.contains($0.id) }, true)] {
            let candidates = group.filter { dish in
                if let level, let needed = dish.level, needed > level { return false }
                return CookingReadings.cookwareCheck(for: dish.cookware, in: readings.cookware) == nil
            }.sorted { ($0.listedMinSellPrice ?? .infinity, $0.id) < ($1.listedMinSellPrice ?? .infinity, $1.id) }
            for dish in candidates.prefix(Self.footprintCandidates) {
                sawCandidate = true
                guard let slug = dish.slug, let detail = try? await recipe(slug), detail.id == dish.id, !detail.isMaterialCraft else {
                    try Task.checkCancellation()
                    continue
                }
                let card = SavedRecipe(detail)
                guard card.requirements?.isEmpty == false else { continue }
                let packed = RecipePacking.cooking([(card, 1)], in: plan, reserving: reserves)
                let name = dish.name ?? detail.title
                if packed.covered {
                    return Self.coveredFootprintDish(name: name, card: card, packed: packed, capped: isCapped, held: !reserves.isEmpty)
                }
                if fallback == nil, !packed.recheck.isEmpty {
                    fallback = .init(status: .recountFirst, dishName: name,
                                     action: "\(name) could work. Recount \(packed.recheck.joined(separator: ", ")) first. "
                                         + "A recipe or gift reported after the count may have used them.")
                }
            }
        }
        if let fallback { return fallback }
        if !sawCandidate {
            return .init(status: .checkCookware, dishName: nil,
                         action: "Every learned dish needs an appliance a report shows locked or uncertain, or a Chef Level you have not reached. Check your cookware and level.")
        }
        return .init(status: .noCoveredDish, dishName: nil,
                     action: "No learned dish is covered by your counted bag after the stock set aside for gifts, goals and minimums. "
                         + "Count the stacks you have, or cook any dish you know in game.")
    }

    private static func coveredFootprintDish(name: String, card: SavedRecipe, packed: RecipePacking, capped: Bool,
                                             held: Bool) -> FootprintDish {
        if capped {
            return .init(status: .dailyCapReported, dishName: name,
                         action: "\(name) is covered by your bag, but today's cooking report shows its daily cap. "
                             + "Check in game whether cooking it still counts, or cook a different dish you know.")
        }
        let names = Dictionary(card.ingredientChoices.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let used = packed.ingredientUses.sorted { (names[$0.key] ?? $0.key, $0.key) < (names[$1.key] ?? $1.key, $1.key) }
            .map { "\(names[$0.key] ?? $0.key) ×\($0.value)" }.joined(separator: ", ")
        var action = "Cook \(name). It is learned, and your counted bag covers it (\(used))"
        action += held ? " after the stock set aside for gifts, goals and minimums." : "."
        if card.requirements?.contains(where: { $0.requiresGradeCheck == true && $0.partial }) == true {
            action += " Check the ingredient grades first."
        }
        return .init(status: .dishNamed, dishName: name, action: action)
    }
}
