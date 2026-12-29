import Foundation
import MCP
import PlanetCore

enum NeighborLookup {
    static let birthdays = Tool(name: "plan_resident_birthdays", title: "Who has a birthday this week?",
        description: "Match this planet’s dated roster to the public English birthday calendar for seven days from the in-game date. Check the week's open gifts together against recorded counts and show device-day visits for the starting date.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["starting"],
                      "properties": ["starting": ["type": "string", "format": "date", "description": "YYYY-MM-DD in game"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func birthdayReport(_ arguments: [String: Value], guide: NeighborGuide, card: PlanetReading?,
                               plan: PlayGoals, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard arguments.count == 1, case .string(let stamp) = arguments["starting"],
              let date = NeighborGuide.BirthdayCalendar.gameDate(stamp) else {
            throw MCPError.invalidParams("Give the in-game starting date as YYYY-MM-DD.")
        }
        guard let card, let roster = card.roster, !roster.names.isEmpty else {
            return PlayerPassage.answer(showPlayer: showPlayer) { $0.tools("Open a Planet Card with named residents to find their birthdays.") }
        }
        let calendar = try await guide.birthdays()
        let now = Date.now
        let week = calendar.week(starting: date, roster: roster, plan: plan, now: now)
        func render(_ copy: AdviceLanguage, gaps: [String]) -> String {
            var lines = [copy.tools("Seven days from %@ · Miracle Parade birthdays", copy.publishedTime(stamp)),
                         copy.tools("Residents from %@ · %@", card.source, copy.stamp(card.observedAt))]
            if let next = week.nextVisit {
                lines.append(copy.tools("Birthday stop for %@: %@. No visit recorded today on this device.",
                                        copy.publishedTime(stamp), next.neighbor.title))
            }
            if week.occasions.isEmpty { lines.append(copy.tools("No confirmed birthdays in this week.")) }
            for day in week.occasions {
                let id = copy.isTool ? " (slug: \(day.neighbor.slug))" : ""
                lines.append(copy.publishedTime(day.date) + " · " + day.neighbor.title + id)
                if day.visit?.visitedToday == true {
                    lines.append(copy.tools("Visited today by the device calendar. Gift delivery is unknown."))
                }
                if let gift = day.gift { lines.append(copy.tools("Saved plan: %@", gift.packingNote(copy: copy))) }
            }
            let gifts = week.giftGoalIDs
            if !gifts.isEmpty {
                lines.append(copy.tools("This week’s open birthday gifts only, in date order. No items deducted."))
                lines.append(plan.packRecipes([], giftGoals: gifts, at: now, copy: copy).report)
            }
            lines += gaps
            lines.append(copy.isTool ? "Check presence and gift availability in game. Use lookup_neighbor_gifts for gift ideas."
                : copy.tools("Check who is around and what you have for a gift. Ask Sprout for gift ideas."))
            return lines.joined(separator: "\n")
        }
        return (render(.tool, gaps: week.gaps), showPlayer ? PlayerPassage.render {
            render(.passage($0), gaps: week.gaps(in: $0))
        } : nil)
    }

    static let fromBag = Tool(name: "plan_neighbor_gift_from_journal", title: "Which favorites have I counted?",
        description: "Use a public slug from lookup_neighbor_gifts. Check dated counts, other gifts and open recipes before choosing a favorite. Use keep_in_bag for extra quantities to protect by catalogue ID. Without a free favorite it names spare stacks with a trait the Neighbor likes and dishes the counted ingredients can make. Set include_cooking for every matching dish, or learned_only for dishes the player's dated book or collection reports identify as learned. Use gift_effect for effects when gifted. Continue named and category dishes with cooking_offset and category_cooking_offset independently. Does not reserve or save anything.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["slug"],
                      "properties": ["slug": ["type": "string", "minLength": 1], "include_cooking": ["type": "boolean"],
                                     "learned_only": ["type": "boolean"], "gift_effect": ["type": "string", "minLength": 1],
                                     "cooking_offset": ["type": "integer", "minimum": 0],
                                     "category_cooking_offset": ["type": "integer", "minimum": 0],
                                     "keep_in_bag": NeighborGiftRoundLookup.reserveSchema]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func bagReport(_ arguments: [String: Value], guide: NeighborGuide, journal: PlayGoalJournal,
                          scope: PlayGoalScope, recipes: RecipeGuide = .shared) async throws -> String {
        guard arguments.keys.allSatisfy(["slug", "include_cooking", "learned_only", "gift_effect",
                                          "cooking_offset", "category_cooking_offset", "keep_in_bag"].contains),
              case .string(let slug) = arguments["slug"],
              case .bool(let includeCooking) = arguments["include_cooking"] ?? .bool(false),
              case .bool(let learnedOnly) = arguments["learned_only"] ?? .bool(false),
              case .int(let offset) = arguments["cooking_offset"] ?? .int(0), offset >= 0,
              case .int(let categoryOffset) = arguments["category_cooking_offset"] ?? .int(0), categoryOffset >= 0,
              case .string(let rawEffect) = arguments["gift_effect"] ?? .string("") else {
            throw MCPError.invalidParams("Use a returned Neighbor slug and nonnegative cooking offsets.")
        }
        let requested = try NeighborGiftRoundLookup.reserves(arguments["keep_in_bag"])
        let effect = rawEffect.trimmingCharacters(in: .whitespacesAndNewlines)
        let visit = try await guide.visit(slug, language: GameLanguage.selected.rawValue)
        // Name stacks the plan holds only by ID. The named copy is for this answer and is never saved.
        let (playerPlan, nameNote) = await recipes.naming(try await journal.read(scope))
        let (favorites, reserves, checks) = visit.giftComparison(in: playerPlan, keeping: requested)
        let tasteUnknown = favorites.isEmpty && visit.hints == nil
            && !visit.profileFacts.contains(NeighborGuide.Visit.noGiftTastes) && !visit.profileFacts.contains { fact in
            ["also likes: ", "also dislikes: "].contains { fact.lowercased().hasPrefix($0) }
        }
        var lines = [visit.neighbor.title(in: GameLanguage.selected.rawValue) + " · " + (visit.source?.absoluteString ?? "Sample planet")]
        if let bond = playerPlan.bondReading(for: visit.neighbor.bondNames) { lines.append(bond.report) }
        if let nameNote { lines.append(nameNote) }
        if !reserves.isEmpty {
            lines.append("Held outside this visit: " + reserves.sorted { $0.key < $1.key }
                .map { "\($0.value) × \(playerPlan.stackLabel($0.key))" }.joined(separator: ", "))
        }
        lines += checks
        let history = playerPlan.possibleLastGifts(for: visit.neighbor.title)
        if !history.isEmpty {
            lines.append(history.count == 1 ? "Last reported gift" : "Possible last gifts · order uncertain")
            lines += history.map(\.report)
        }
        if let options = visit.giftOptions(in: playerPlan, favorites: favorites) {
            lines.append("Variety-first · \(options.variety.gift.title) · \(options.variety.usableSurplus) spare. \(options.variety.detail())")
            lines.append("Surplus-first · \(options.surplus.gift.title) · \(options.surplus.usableSurplus) spare, possible repeat. \(options.surplus.detail())")
        } else if let match = favorites.first(where: \.canSuggest) {
            lines.append("Check \(match.gift.title) first. Confirm your bag and today’s gift eligibility in game.")
        } else {
            lines.append(favorites.isEmpty ? "No unambiguous loved or liked gifts listed."
                         : "Check your bag before choosing. The saved counts can’t confirm a favorite to bring.")
            if tasteUnknown {
                lines.append("No source lists anything \(visit.neighbor.title) likes, so any gift is a test. Name the dishes below if there are any, "
                             + "or ask for a bag count. Save the reaction with record_neighbor_gift.")
            }
        }
        for choice in favorites {
            lines.append("\(choice.gift.title) [\(choice.id)] · \(choice.gift.reaction.rawValue) · \(choice.detail())")
        }
        if !favorites.contains(where: \.canSuggest) {
            lines += try await guide.bagClues(for: visit, in: playerPlan, reserving: reserves, language: GameLanguage.selected.rawValue)
        }
        if let hints = visit.hints { lines.append(hints.report) }
        let showsCooking = includeCooking || learnedOnly || !effect.isEmpty || arguments["cooking_offset"] != nil
            || arguments["category_cooking_offset"] != nil
        if showsCooking {
            let now = Date.now
            if let warning = playerPlan.recipeTimeWarning(at: now) { lines.append(warning) }
            let book = try await recipes.dishGuide(language: GameLanguage.selected.rawValue)
            func effects(_ dish: DishGuide.Dish) -> [DishGuide.MealEffect] {
                dish.mealEffects.filter { $0.whenGifted && (effect.isEmpty || $0.name.localizedCaseInsensitiveContains(effect)) }
            }
            let named = namedDishes(favorites, in: book, plan: playerPlan, at: now).filter {
                (effect.isEmpty || !effects($0.dish).isEmpty) && (!learnedOnly || $0.knowledge == .learned)
            }
            let namedPage = named.dropFirst(offset).prefix(5)
            lines.append("Cooking options from listed favorites · \(named.count) matches")
            for entry in namedPage {
                lines.append("\(entry.favorite.gift.title) · \(entry.favorite.gift.reaction.rawValue) · recipe \(entry.dish.id) · "
                             + (entry.knowledge == .conflicting ? "conflicting reports; check in game" : entry.knowledge.rawValue))
                if let mark = entry.mark { lines.append("Recipe book: \(mark.mark.rawValue) · \(mark.observedAt)") }
                if let legacy = entry.legacy { lines.append("Collection report: " + legacy.description) }
                lines += effects(entry.dish).map(\.report)
                lines.append(try await cookingStock(entry.slug, id: entry.dish.id, station: entry.dish.cookware,
                                                    recipes: recipes, plan: playerPlan, reserves: reserves))
            }
            if namedPage.isEmpty { lines.append("No matching named favorites on this page.") }
            if offset < named.count - namedPage.count { lines.append("Next named favorites: cooking_offset=\(offset + namedPage.count).") }
            let alternatives = visit.cookingAlternatives(in: book, plan: playerPlan, learnedOnly: learnedOnly, at: now).filter { entry in
                effect.isEmpty || book.recipeBookDish(id: entry.id).map { !effects($0).isEmpty } == true
            }
            let categoryPage = alternatives.dropFirst(categoryOffset).prefix(5)
            lines.append("Category-based alternatives · \(alternatives.count) matches · individual reactions unknown. Check the gift in game.")
            for entry in categoryPage {
                lines.append(entry.report)
                let dish = book.recipeBookDish(id: entry.id)
                if let dish { lines += effects(dish).map(\.report) }
                lines.append(try await cookingStock(entry.slug, id: entry.id, station: dish?.cookware,
                                                    recipes: recipes, plan: playerPlan, reserves: reserves))
            }
            if categoryPage.isEmpty { lines.append("No matching category alternatives on this page.") }
            if categoryOffset < alternatives.count - categoryPage.count {
                lines.append("Next category alternatives: category_cooking_offset=\(categoryOffset + categoryPage.count).")
            }
        }
        if tasteUnknown {
            lines += try await dishesToTry(besides: Set(visit.gifts.map(\.id)), plan: playerPlan, reserves: reserves, recipes: recipes)
        } else if !showsCooking, !favorites.contains(where: \.canSuggest) {
            lines += try await dishesToCook(visit, favorites: favorites, plan: playerPlan, reserves: reserves, recipes: recipes)
        }
        if !visit.profileFacts.isEmpty { lines += visit.profileFacts }
        lines.append("Allow one per other open gift visit and each open recipe’s saved batch with known ingredients. Check grades in game. No counts changed.")
        return lines.joined(separator: "\n")
    }

    private struct NamedCookingGift {
        let favorite: NeighborGuide.Favorite
        let dish: DishGuide.Dish
        let slug: String
        let knowledge: PlayGoals.RecipeKnowledge
        let mark: RecipeBookEntry?
        let legacy: CollectionNote?
    }

    private static func namedDishes(_ favorites: [NeighborGuide.Favorite], in book: DishGuide, plan: PlayGoals,
                                    at now: Date) -> [NamedCookingGift] {
        favorites.compactMap { favorite in
            guard let dish = book.recipeBookDish(id: favorite.id) ?? book.recipeBookMatches([favorite.gift.title]).first,
                  let slug = dish.slug else { return nil }
            let mark = plan.recipeBookEntries.first { $0.recipeID == dish.id }
            let legacy = plan.recipeCollectionEntry(named: favorite.gift.title, recipeID: dish.id,
                                                    uniqueName: book.uniquelyIdentifies(favorite.gift.title, as: dish.id))
            return NamedCookingGift(favorite: favorite, dish: dish, slug: slug,
                                    knowledge: PlayGoals.recipeKnowledge(mark, legacy: legacy, at: now), mark: mark, legacy: legacy)
        }
    }

    /// When no counted favorite is free, name up to three dishes the counted ingredients can make.
    private static func dishesToCook(_ visit: NeighborGuide.Visit, favorites: [NeighborGuide.Favorite], plan: PlayGoals,
                                     reserves: [String: Int], recipes: RecipeGuide) async throws -> [String] {
        guard !plan.cropBag.isEmpty || !plan.recordedIngredients.isEmpty else { return [] }
        let language = GameLanguage.selected.rawValue
        guard let book = try? await recipes.dishGuide(language: language) else {
            try Task.checkCancellation()
            return []
        }
        let now = Date.now
        let named = namedDishes(favorites, in: book, plan: plan, at: now).filter { $0.knowledge != .locked }
        let similar = visit.cookingAlternatives(in: book, plan: plan, at: now).filter { $0.avoidClues.isEmpty && $0.knowledge != .locked }
        var candidates = named.map { (id: $0.dish.id, slug: $0.slug, title: $0.favorite.gift.title, known: $0.knowledge == .learned,
                                      why: $0.favorite.gift.reaction.rawValue) }
        candidates += similar.map { (id: $0.id, slug: $0.slug, title: $0.title, known: $0.knowledge == .learned,
                                     why: "may like \($0.clues.joined(separator: ", ")), reaction unknown") }
        // With a recorded recipe book, suggest only what it says the player can cook.
        if candidates.contains(where: \.known) { candidates.removeAll { !$0.known } }
        var ready: [String] = []
        for dish in candidates.prefix(8) where ready.count < 3 {
            guard let recipe = try? await recipes.recipe(dish.slug, language: language), recipe.id == dish.id else {
                try Task.checkCancellation()
                continue
            }
            let packing = RecipePacking.cooking([(SavedRecipe(recipe), 1)], in: plan, reserving: reserves)
            guard packing.covered, plan.cookwareCheck(for: recipe.station) == nil else { continue }
            ready.append("\(dish.title) [\(dish.id)] · \(dish.why)\(dish.known ? "" : " · check that you know the recipe") · \(packing.nextAction)")
        }
        guard !ready.isEmpty else { return [] }
        return ["You could cook one of these · your counted ingredients cover one of each, compared separately"] + ready
    }

    /// Nothing connects these dishes to the Neighbor. They give the player something to try with what the bag holds.
    private static func dishesToTry(besides disliked: Set<String>, plan: PlayGoals, reserves: [String: Int],
                                    recipes: RecipeGuide) async throws -> [String] {
        guard !plan.cropBag.isEmpty || !plan.recordedIngredients.isEmpty else { return [] }
        let language = GameLanguage.selected.rawValue
        guard let book = try? await recipes.dishGuide(language: language) else {
            try Task.checkCancellation()
            return []
        }
        let known = Set(book.learned(in: plan, at: .now).map(\.id))
        guard let menu = try? await recipes.menu(chefLevel: nil, cookware: nil, offset: 0, bestPaidFirst: true, plan: plan,
                                                 learnedOnly: !known.isEmpty, language: language) else {
            try Task.checkCancellation()
            return []
        }
        let skipped = disliked.union(plan.recipeBookEntries.filter { $0.mark == .locked }.map(\.recipeID))
        let ready = menu.dishes.filter { !skipped.contains($0.id) }.compactMap { dish -> String? in
            let packing = RecipePacking.cooking([(dish.recipe, 1)], in: plan, reserving: reserves)
            guard packing.covered, plan.cookwareCheck(for: dish.recipe.station ?? dish.cookware) == nil else { return nil }
            return "\(dish.recipe.title) [\(dish.id)] · reaction unknown\(known.contains(dish.id) ? "" : " · check that you know the recipe") · \(packing.nextAction)"
        }
        guard !ready.isEmpty else { return [] }
        return ["Dishes to try as a test gift · your counted ingredients cover one of each, compared separately"] + ready.prefix(3)
    }

    private static func cookingStock(_ slug: String, id: String, station: String?, recipes: RecipeGuide,
                                     plan: PlayGoals, reserves: [String: Int]) async throws -> String {
        if let recipe = try? await recipes.recipe(slug, language: GameLanguage.selected.rawValue), recipe.id == id {
            let stock = RecipePacking.cooking([(SavedRecipe(recipe), 1)], in: plan, reserving: reserves).nextAction
            if let check = plan.cookwareCheck(for: recipe.station ?? station) {
                return check + "\n" + stock
            }
            return stock
        }
        try Task.checkCancellation()
        return "Ingredient details unavailable. Check the recipe in game."
    }

    static let count = Tool(name: "record_neighbor_gift_count", title: "Count a favorite in my bag",
        description: "Record a current whole stack count reported by the player for a loved or liked item. Use a public slug and exact gift_id from the Neighbor guide. Zero means none. Does not create a visit.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["slug", "gift_id", "quantity"],
                      "properties": ["slug": ["type": "string", "minLength": 1],
                                     "gift_id": ["type": "string", "minLength": 1],
                                     "quantity": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: false, openWorldHint: true))

    static func recordCount(_ arguments: [String: Value], guide: NeighborGuide, journal: PlayGoalJournal,
                            scope: PlayGoalScope) async throws -> (text: String, display: String) {
        let copy = AdviceLanguage.player
        guard arguments.count == 3, case .string(let slug) = arguments["slug"], !slug.isEmpty,
              case .string(let id) = arguments["gift_id"], !id.isEmpty,
              case .int(let quantity) = arguments["quantity"], quantity >= 0 else {
            throw MCPError.invalidParams("Give the Neighbor slug, favorite ID and nonnegative whole count.")
        }
        let visit = try await guide.visit(slug, language: GameLanguage.selected.rawValue)
        let favorites = visit.favorites(in: try await journal.read(scope))
        guard let choice = favorites.first(where: { $0.id == id }) else {
            throw MCPError.invalidParams("Choose a loved or liked gift from this Neighbor’s guide.")
        }
        guard choice.canCount else {
            let message = "Couldn’t match the market grade. No count saved."
            return (message, copy.tools(message))
        }
        let updated = try await journal.countFavorite(choice, quantity: quantity, in: scope)
        let checked = visit.favorites(in: updated)
        let match = checked.first(where: \.canSuggest)
        let next = match.map { "Check \($0.gift.title) first." } ?? "No spare favorite confirmed."
        let recipe = checked.first { $0.id == id }?.neededForRecipe.map { " Keep this stack for \($0)." } ?? ""
        var display = [copy.tools("Saved %@ × %@ in your Bag.", copy.number(quantity), choice.gift.title)]
        if let recipe = checked.first(where: { $0.id == id })?.neededForRecipe {
            display.append(copy.tools("Keep this stack for %@.", recipe))
        }
        display.append(match.map { copy.tools("Check %@ first.", $0.gift.title) } ?? copy.tools("No spare favorite confirmed."))
        display.append(copy.tools("Gift visits are unchanged. Tell me the corrected count to change it."))
        return ("Recorded \(quantity) × \(choice.gift.title) [\(id)].\(recipe) \(next) Gift visits unchanged.",
                display.joined(separator: " "))
    }

    static let plan = Tool(name: "plan_neighbor_gift", title: "Plan a Neighbor gift visit",
        description: "When asked, save a selected catalogue gift for a Neighbor in this plan. Replaces the gift on an open visit to that Neighbor. Use lookup_neighbor_gifts for the slug and gift ID.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["slug", "gift_id"],
                      "properties": ["slug": ["type": "string"], "gift_id": ["type": "string"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static func save(_ arguments: [String: Value], guide: NeighborGuide, journal: PlayGoalJournal,
                     scope: PlayGoalScope) async throws -> PlayGoal {
        guard arguments.count == 2, case .string(let slug) = arguments["slug"], case .string(let id) = arguments["gift_id"],
              !id.isEmpty else { throw MCPError.invalidParams("Supply the Neighbor slug and listed gift ID.") }
        let visit = try await guide.visit(slug, language: GameLanguage.selected.rawValue)
        do { return try await journal.planGiftVisit(visit, giftID: id, in: scope) }
        catch PlayGoalJournal.InputError.invalidGoal { throw MCPError.invalidParams("Choose a gift listed for this Neighbor.") }
        catch PlayGoalJournal.InputError.ambiguousGoal { throw MCPError.invalidParams("Several visits to this Neighbor are open. Finish the earlier visit first.") }
    }

    static let tool = Tool(name: "lookup_neighbor_gifts", title: "What should I bring a Neighbor?",
        description: "Match a Neighbor name locally, then use the returned slug for loved gifts, other reactions, birthday, pastimes, saved Bond, dated bag counts and recent gift reports on this planet. Answer a question about loved gifts with the individual names first. Use category clues for gifts without an individual listing. If the player mentions a gift they just gave, pass gift_given and any gift_reaction with the slug. Use their reaction beside the public preferences even for unlisted gifts. Say nothing was saved by this lookup and offer to remember it. Use record_neighbor_gift only when asked, with their reaction in note. Pass only explicitly requested public candidate IDs to look up item traits and compare dated category clues. The saved bag, gift and reaction stay out of public requests. Bundled clues may be available offline.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "oneOf": [["required": ["query"]], ["required": ["slug"]]],
                      "properties": ["query": ["type": "string", "minLength": 1], "slug": ["type": "string", "minLength": 1],
                                     "gift_given": ["type": "string", "minLength": 1, "maxLength": 300],
                                     "gift_reaction": ["type": "string", "minLength": 1, "maxLength": 300],
                                     "candidate_ids": ["type": "array", "items": ["type": "string", "minLength": 1]]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ arguments: [String: Value], guide: NeighborGuide, plan: PlayGoals? = nil) async throws -> String {
        try await reply(arguments, guide: guide, plan: plan, showTranslation: false).text
    }

    static func reply(_ arguments: [String: Value], guide: NeighborGuide, plan: PlayGoals? = nil,
                      showTranslation: Bool, names: GameNames = .init()) async throws -> (text: String, display: String?) {
        let player = AdviceLanguage.player
        let isQuery = arguments["query"] != nil
        let allowed: Set<String> = isQuery ? ["query"] : ["slug", "candidate_ids", "gift_given", "gift_reaction"]
        guard Set(arguments.keys).isSubset(of: allowed),
              case .string(let name) = arguments[isQuery ? "query" : "slug"],
              case .array(let entries) = arguments["candidate_ids"] ?? .array([]) else {
            throw MCPError.invalidParams("Use a Neighbor name or returned slug.")
        }
        let candidateIDs = try entries.map { value in
            guard case .string(let id) = value, RecipeGuide.isGatheringItemID(id) else {
                throw MCPError.invalidParams("Use public catalogue item IDs for candidate gifts.")
            }
            return id
        }
        func reportText(_ key: String) throws -> String? {
            guard let value = arguments[key] else { return nil }
            guard case .string(let text) = value else { throw MCPError.invalidParams("Use text for the gift and reaction.") }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 300 else {
                throw MCPError.invalidParams("Give the gift or reaction in 1 to 300 characters.")
            }
            return trimmed
        }
        let gift = try reportText("gift_given")
        let reaction = try reportText("gift_reaction")
        guard gift != nil || reaction == nil else { throw MCPError.invalidParams("Name the gift that got this reaction.") }

        func journalReport(_ copy: AdviceLanguage, visit: NeighborGuide.Visit? = nil) -> String {
            var lines: [String] = []
            if let plan {
                let aliases = (visit?.neighbor.bondNames ?? []).union([name])
                let keys = Set(aliases.map { ReportedVisit.nameKey($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
                let now = Date.now
                let history = plan.giftReports.filter { keys.contains(ReportedVisit.nameKey($0.name)) && $0.timing.hasBegun(by: now) }
                    .sorted { ($0.timing.earliest ?? .distantPast) > ($1.timing.earliest ?? .distantPast) }
                if plan.ingredientBag.isEmpty && plan.cropBag.isEmpty {
                    lines.append(copy.tools("No bag counts saved for this planet."))
                } else if let visit {
                    let favorites = visit.favorites(in: plan).filter {
                        guard let count = $0.count else { return false }
                        return count.quantity > 0 && count.observedAt <= now
                    }
                    let latest = (plan.ingredientBag.map(\.observedAt) + plan.cropBag.map(\.observedAt)).max()
                    if !favorites.isEmpty {
                        lines.append(copy.tools("Listed favorites in the saved bag:"))
                    } else if copy == .player {
                        lines.append(copy.tools("None of the listed favorites are in your counted Bag."))
                    } else {
                        lines.append("The saved bag was checked. No positive dated counts match the listed favorites."
                                     + (latest.map { " Latest count: \($0.ISO8601Format())." } ?? ""))
                    }
                    lines += favorites.map { favorite in
                        let label = copy.usesLocalizedProse ? names.playerName(favorite.id, fallback: favorite.gift.title) : favorite.gift.title
                        return "\(label) · \(favorite.gift.reaction.label(copy: copy)) · \(favorite.detail(copy: copy))"
                    }
                } else {
                    lines.append(copy.tools("Couldn’t compare saved bag counts with the public gift list."))
                }
                lines.append(copy.tools(history.isEmpty ? "No gifts saved for this Neighbor." : "Recent saved gifts for this Neighbor:"))
                lines += history.prefix(5).map { $0.report(copy: copy) }
                if history.count > 5 {
                    lines.append(copy == .player ? copy.tools("Ask me for earlier gift reports.")
                                                 : "For more, use list_neighbor_gifts with the recorded Neighbor name.")
                }
            } else {
                lines.append(copy.tools("No planet selected for saved bag counts or gifts."))
            }
            if let gift {
                lines.append(copy.tools("Gift reported in this conversation: %@", gift))
                if let reaction {
                    lines.append(copy == .player ? copy.tools("The reaction you saw: %@", reaction) : "Player-reported reaction: \(reaction)")
                }
                lines.append(copy == .player ? copy.tools("I haven’t saved this gift.") : "This lookup saved nothing.")
                if plan != nil {
                    lines.append(copy == .player
                        ? copy.tools("Ask me to remember it and tell me when you gave it.")
                        : "Offer to remember it. On request, use record_neighbor_gift with the Neighbor, actual gift, and its reported time or date and time zone. Put the player's reaction in note.")
                }
            }
            return lines.joined(separator: "\n")
        }
        do {
            if isQuery {
                let matches = try await guide.search(name, language: GameLanguage.selected.rawValue)
                if matches.isEmpty {
                    let message = "Miracle Parade returned no Neighbors with that name."
                    let bond = plan?.bondReading(for: [name])
                    let clues = NeighborGuide.giftHints(for: name)
                    return ([message, clues?.report, bond?.report].compactMap { $0 }.joined(separator: "\n"),
                            showTranslation ? [player.tools(message), clues?.report(copy: player), bond?.report(copy: player)]
                                .compactMap { $0 }.joined(separator: "\n") : nil)
                }
                let canonical = matches.map { "\($0.title(in: GameLanguage.selected.rawValue)) (slug: \($0.slug))" }.joined(separator: "\n")
                let display = showTranslation ? matches.map { names.playerName($0.id, fallback: $0.title(in: names.code)) }.joined(separator: "\n") : nil
                return (canonical, display)
            }
            let language = GameLanguage.selected.rawValue
            let visit = try await guide.visit(name, candidateIDs: candidateIDs, language: language)
            let day: NeighborGuide.Pastimes?
            do { day = try await guide.pastimes(of: visit.neighbor, language: language) }
            catch {
                try Task.checkCancellation()
                day = nil
            }
            let unavailable = "What they do all day: couldn’t read the guide."
            let bond = plan?.bondReading(for: visit.neighbor.bondNames.union([name]))
            return ([visit.report, bond?.report, day?.report ?? unavailable, journalReport(.tool, visit: visit)].compactMap { $0 }.joined(separator: "\n"),
                    showTranslation ? [visit.playerReport(names: names), bond?.report(copy: player), day?.playerReport() ?? player.tools(unavailable),
                                       journalReport(player, visit: visit)]
                        .compactMap { $0 }.joined(separator: "\n") : nil)
        } catch CatalogueReader.Failure.invalidSlug {
            throw CatalogueReader.Failure.invalidSlug
        } catch {
            try Task.checkCancellation()
            let hints = NeighborGuide.giftHints(for: name)
            let bond = plan?.bondReading(for: [name])
            guard hints != nil || bond != nil || (!isQuery && (plan != nil || gift != nil)) else { throw error }
            func report(_ copy: AdviceLanguage) -> String {
                let clues = hints.map { copy.tools("Only the bundled gift clues are available.") + "\n" + $0.report(copy: copy) }
                return [copy.tools("Couldn’t read this Neighbor from Miracle Parade."), bond?.report(copy: copy), clues,
                        (!isQuery || hints != nil) ? journalReport(copy) : nil]
                    .compactMap { $0 }.joined(separator: "\n")
            }
            return (report(.tool), showTranslation ? report(player) : nil)
        }
    }
}
