import Foundation
import MCP
import PlanetCore

enum PantryLookup {
    private static let ingredientSchema: Value = [
        "type": "string", "minLength": 1,
        "description": "Use a game ingredient name such as strawberries or an exact crop, forage or critter ID. Check the recipe card for the exact option."
    ]
    private static let types = ["Main Dish", "Drink", "Dessert", "Grilled Dish", "Stew", "Soup", "Stir-Fry", "Fried Food"]
    private static let typeSchema: Value = ["type": "string", "enum": .array(types.map { .string($0) })]

    private static func dishType(_ value: Value?) throws -> String? {
        guard let value else { return nil }
        if case .string(let label) = value {
            let word = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let aliases = ["main": "Main Dish", "juice": "Drink", "sweet": "Dessert", "something sweet": "Dessert",
                           "cake": "Dessert", "grilled": "Grilled Dish", "stir fry": "Stir-Fry", "stir fries": "Stir-Fry",
                           "stir-fries": "Stir-Fry", "fried": "Fried Food"]
            if let type = aliases[word] { return type }
            if let type = types.first(where: { $0.lowercased() == word || $0.lowercased() + "s" == word }) { return type }
        }
        throw MCPError.invalidParams("Choose a dish type such as Dessert, Drink or Soup.")
    }

    static let tool = Tool(name: "find_dishes_from_my_bag", title: "What can I cook from this bag?",
        description: "For dishes one ingredient away or the one thing to get for the most dishes, set one_ingredient_away true. For what to eat before fishing, pass the activity in meal_effect and language. If offered choices, use the matching effect and ask again. Compare saved dishes offline by default. For desserts or dishes using fish set browse true with dish_type or ingredient. Use best_paid_first for sale prices. Each dish uses the dated bag separately. Pass new counts as said_counts.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["browse": ["type": "boolean"], "learned_only": ["type": "boolean"], "chef_level": ["type": "integer", "minimum": 1],
                                     "language": CatalogueLanguage.schema, "ingredient": ingredientSchema, "dish_type": typeSchema,
                                     "best_paid_first": ["type": "boolean"],
                                     "one_ingredient_away": ["type": "boolean", "description": "Check the whole menu once and group dishes by the missing ingredient."],
                                     "meal_effect": ["type": "string", "minLength": 1],
                                     "cookware": ["type": "string", "minLength": 1],
                                     "offset": ["type": "integer", "minimum": 0],
                                     "said_counts": saidCountsSchema,
                                     "only_said_counts": ["type": "boolean",
                                                          "description": "Leave the saved bag out, for “I only have wheat and eggs”. An item without an amount uses its saved count, or an assumed 4. Say so."]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let saidCountsSchema: Value = [
        "type": "array", "maxItems": 100,
        "description": "Items the player named in this chat, by in-game name, with the amounts they gave. Leave quantity out for “my wheat”: the saved count is used. 0 means they said none is left. Nothing is saved.",
        "items": ["type": "object", "additionalProperties": false, "required": ["name"],
                  "properties": ["name": ["type": "string", "minLength": 1], "quantity": ["type": "integer", "minimum": 0]]]]

    static func saidStacks(_ value: Value) throws -> SaidStacks {
        guard case .array(let rows) = value, rows.count <= 100 else {
            throw MCPError.invalidParams("Give up to 100 said counts, each with a name and a whole quantity.")
        }
        var said = SaidStacks(counted: [])
        for row in rows {
            guard case .object(let fields) = row, fields.keys.allSatisfy(["name", "quantity"].contains),
                  case .string(let given)? = fields["name"] else {
                throw MCPError.invalidParams("Each said count needs a name and, if they gave one, a whole quantity.")
            }
            let name = given.trimmingCharacters(in: .whitespacesAndNewlines)
            switch fields["quantity"] {
            case nil, .null?: said.named.append(name)
            case .int(let quantity)? where quantity >= 0: said.counted.append(HarvestStack(crop: name, quantity: quantity))
            default: throw MCPError.invalidParams("Each said count needs a name and, if they gave one, a whole quantity.")
            }
            guard !name.isEmpty else { throw MCPError.invalidParams("Give each item’s in-game name.") }
        }
        return said
    }

    static let discover = Tool(name: "plan_dish_discoveries", title: "Which new dish should I try?",
        description: "Suggest dishes without bag counts. Filter by dish_type (Dessert, Drink, Soup…), a food group such as fish, or a specific ingredient name with language. Set best_paid_first to see higher listed prices first. Filter by an activity or effect with meal_effect. Leave out discoveries from this planet’s Dishes notes. Eight per page. Use a returned slug with lookup_cooking_recipe.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["chef_level": ["type": "integer", "minimum": 1],
                                     "language": CatalogueLanguage.schema, "ingredient": ingredientSchema, "dish_type": typeSchema,
                                     "best_paid_first": ["type": "boolean"],
                                     "meal_effect": ["type": "string", "minLength": 1],
                                     "cookware": ["type": "string", "minLength": 1],
                                     "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], guide: RecipeGuide, plan saved: PlayGoals,
                       discoveries: Bool, sample: Bool, copy: AdviceLanguage = .tool,
                       names: GameNames = .init()) async throws -> String {
        var filters = arguments
        let requestedLanguage = try CatalogueLanguage.read(filters.removeValue(forKey: "language"))
        let language = copy == .player ? names.code : requestedLanguage
        let saidValue = filters.removeValue(forKey: "said_counts")
        guard saidValue == nil || !discoveries else { throw MCPError.invalidParams("Said counts belong to the bag check.") }
        let said = try saidValue.map(saidStacks).flatMap { $0.isEmpty ? nil : $0 }
        guard case .bool(let onlySaid) = filters.removeValue(forKey: "only_said_counts") ?? .bool(false),
              !onlySaid || said != nil else {
            throw MCPError.invalidParams("Pass what the player has as said_counts with only_said_counts.")
        }
        guard case .bool(let learnedOnly) = filters.removeValue(forKey: "learned_only") ?? .bool(false),
              !discoveries || !learnedOnly else { throw MCPError.invalidParams("Use learned_only with the cooking bag check.") }
        guard case .bool(let paid) = filters.removeValue(forKey: "best_paid_first") ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for best_paid_first.")
        }
        guard case .bool(let oneAway) = filters.removeValue(forKey: "one_ingredient_away") ?? .bool(false),
              !discoveries || !oneAway else { throw MCPError.invalidParams("Use one_ingredient_away with the cooking bag check.") }
        let type = try dishType(filters.removeValue(forKey: "dish_type"))
        // These comparisons need the public menu, even when browse was omitted.
        let browsing: Value
        if discoveries { browsing = .bool(true) }
        else {
            let given = filters.removeValue(forKey: "browse") ?? .bool(false)
            guard case .bool(let requested) = given else { throw MCPError.invalidParams("Use true or false for browse.") }
            browsing = .bool(requested || oneAway || said != nil || paid || type != nil || filters["meal_effect"] != nil || filters["ingredient"] != nil)
        }
        guard case .bool(let browse) = browsing,
              filters.keys.allSatisfy({ ["chef_level", "cookware", "ingredient", "meal_effect", "offset"].contains($0) }),
              case .int(let offset) = filters["offset"] ?? .int(0), offset >= 0,
              browse || filters.isEmpty else {
            throw MCPError.invalidParams(discoveries ? "Give chef_level, cookware, ingredient, meal_effect or a nonnegative offset."
                                                    : "Set browse to true for menu filters or a nonnegative offset.")
        }
        var level: Int?
        if let value = arguments["chef_level"] {
            guard case .int(let number) = value, number > 0 else {
                throw MCPError.invalidParams("Give a positive Chef Level.")
            }
            level = number
        }
        var station: String?
        if let value = arguments["cookware"] {
            guard case .string(let name) = value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give the cookware name.")
            }
            station = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var mealEffect: String?
        if let value = arguments["meal_effect"] {
            guard case .string(let name) = value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give an activity or a meal effect name.")
            }
            mealEffect = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var ingredient: CookingIngredient?
        var group: (ids: Set<String>, notes: [String])?
        if let value = arguments["ingredient"] {
            guard case .string(let query) = value, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give a food group, an ingredient name or a crop, forage or critter ID.")
            }
            if !sample && query.range(of: #"^(crop|forage|critter)\.[0-9]+$"#, options: .regularExpression) == nil {
                group = try? await guide.ingredientGroup(query, language: language, copy: copy)
                try Task.checkCancellation()
            }
            if group == nil {
                let options = sample && discoveries ? CookingIngredient.sample : try await guide.menuIngredients(language: language)
                guard let match = CookingIngredient.resolve(query, among: options) else {
                    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    let exact = options.filter { $0.matchesName(term) }
                    let candidates = (exact.isEmpty ? options.filter { $0.name.localizedCaseInsensitiveContains(term) } : exact).prefix(8)
                    guard !candidates.isEmpty else { return copy.tools("No exact ingredient or food group match.") }
                    let choices = copy.names(candidates.map { "\($0.name) [\($0.id)]" })
                    return copy.tools("Which ingredient did you mean? %@", choices)
                }
                ingredient = match
            }
        }
        let now = Date.now
        var saidCounts: SaidCounts?
        if let said {
            do { saidCounts = try await guide.saidCounts(said, language: language).enoughForADish(in: saved) }
            catch {
                try Task.checkCancellation()
                return copy.tools("The public catalogue is unavailable. Try again shortly, or name a dish to check by hand.")
            }
        }
        if oneAway {
            let plan = saidCounts.map { saved.saying($0, only: onlySaid, at: now) } ?? saved
            let result = try await guide.oneIngredientAway(in: plan, chefLevel: level, cookware: station,
                ingredient: ingredient, mealEffect: mealEffect, dishType: type, learnedOnly: learnedOnly,
                language: language, at: now, groupRecipes: group?.ids, copy: copy)
            let report = oneAwayReport(result, names: names, copy: copy)
            guard let saidCounts else { return report }
            var notes = [copy.tools("Counts from this chat apply to this answer only. Nothing was saved.")]
            if !saidCounts.assumed.isEmpty { notes.append(copy.tools("For a named item without a count, %@ was assumed.", SaidCounts.enoughForOneDish)) }
            if !saidCounts.unresolved.isEmpty { notes.append(copy.tools("Some items didn’t match. Ask for their exact game names before relying on the result.")) }
            return ([report] + notes).joined(separator: "\n")
        }
        let (named, nameNote) = await guide.naming(saved, language: language, copy: copy)
        let plan = saidCounts.map { named.saying($0, only: onlySaid, at: now) } ?? named
        let evidence = plan.chefLevelEvidence(stated: level, at: now)
        if discoveries {
            let table: DishGuide
            if sample { table = .sample }
            else { table = try await guide.dishGuide(language: language) }
            if let choices = table.effectChoices(for: mealEffect, copy: copy) { return choices }
            let ideas = table.ideas(in: plan, chefLevel: level, cookware: station, ingredient: ingredient,
                                    mealEffect: mealEffect, dishType: type, bestPaidFirst: paid, at: now, groupRecipes: group?.ids)
            let page = ideas.dropFirst(offset).prefix(8)
            let source = sample ? copy.tools("Sample menu") : "Miracle Parade"
            var lines = [copy.tools("%@ · %@ dish ideas across all pages.", source, ideas.count),
                         copy.tools("Matched to dated recipe-book observations and legacy Dishes notes. Unrecorded dishes may already be known. Check conditions and stock in game.")]
            if let group { lines += group.notes }
            if let evidence { lines.append(evidence.line(copy: copy)) }
            if let warning = plan.recipeTimeWarning(at: now, copy: copy) { lines.append(warning) }
            if page.isEmpty { lines.append(copy.tools("No dish ideas on this page.")) }
            for idea in page {
                let key = idea.dish.slug.map { "slug: " + $0 } ?? idea.id
                let title = copy == .player ? names.playerName(idea.id, fallback: idea.title) : idea.title
                var line = [title, idea.status(copy: copy), idea.dish.conditions(copy: copy), key].joined(separator: " · ")
                if let kind = idea.dish.displayType { line += " · " + kind }
                let currency = GameMoney.name("Dough", language: language)
                if let price = idea.dish.fixedSellPrice {
                    line += copy.tools(" · Fixed %@ %@ if a Miracle Feast appears", price.formatted(), currency)
                } else if let price = idea.dish.listedMinSellPrice {
                    let range = idea.dish.listedMaxSellPrice.map { $0 == price ? price.formatted() : "\(price.formatted())–\($0.formatted())" }
                        ?? "from \(price.formatted())"
                    line += copy.tools(" · Catalogue base %@ %@", range, currency)
                }
                if let lead = idea.ingredientLead { line += copy.tools(" · %@. Check the listed options before cooking.", lead) }
                if idea.conditionsUnknown { line += copy.tools(" · filter unconfirmed") }
                if let check = evidence?.mark(required: idea.dish.level, copy: copy) { line += " · " + check }
                if let entry = idea.entry { line += copy.tools("\nYour collection report: %@", entry.description) }
                lines.append(line)
                lines += idea.dish.mealEffects.map { $0.report(copy: copy) }
            }
            let end = offset + page.count
            if end < ideas.count { lines.append(copy.tools("Next offset: %@. Keep the same filters.", end)) }
            return lines.joined(separator: "\n")
        }
        let menu: PantryMenu
        if browse {
            menu = try await guide.menu(chefLevel: level, cookware: station, offset: offset, ingredient: ingredient,
                                        mealEffect: mealEffect, dishType: type, bestPaidFirst: paid,
                                        plan: plan, learnedOnly: learnedOnly, language: language, groupRecipes: group?.ids, copy: copy)
        }
        else { menu = .saved(in: plan) }
        if let choices = menu.effectChoices { return choices }
        var lines = [browse ? copy.tools("Miracle Parade · %@ possible dishes across all pages.", menu.total)
                            : copy.tools("Offline · %@ saved cooking goals, including completed ones.", menu.total)]
        lines.append(copy.tools("Compare these alternatives separately. Confirm your unlocks, Chef Level and cookware in game. Missing conditions are unconfirmed."))
        if let group { lines += group.notes }
        if paid {
            lines.append(copy.tools("Short ingredient lists guide paging. Card estimates use the allocated stacks at normal prices and assume a successful cook. Check grades and today’s price."))
        }
        if let nameNote { lines.append(nameNote) }
        if browse, let evidence { lines.append(evidence.line(copy: copy)) }
        if let saidCounts { lines += Self.saidLines(saidCounts, copy: copy) }
        if let warning = plan.recipeTimeWarning(at: now, copy: copy) { lines.append(warning) }
        if menu.dishes.isEmpty {
            lines.append(browse ? copy.tools("No dishes checked on this page.") : copy.tools("Save a cooking goal or use browse to check the public menu."))
        }
        var shown = 0
        for choice in menu.choices(in: plan, bestPaidFirst: paid, names: names, chefLevel: level, copy: copy) {
            let dish = choice.dish
            let observation = plan.recipeBookEntries.first { $0.recipeID == (dish.recipe.recipeID ?? dish.id) }
            let legacy = plan.recipeCollectionEntry(named: dish.recipe.title, recipeID: dish.recipe.recipeID,
                                                    uniqueName: dish.displayNameIsUnique)
                ?? plan.recipeCollectionEntry(named: dish.legacyTitle ?? dish.recipe.title, recipeID: dish.recipe.recipeID,
                                              uniqueName: dish.legacyNameIsUnique)
            let knowledge = PlayGoals.recipeKnowledge(observation, legacy: legacy, at: now)
            if learnedOnly && knowledge != .learned { continue }
            shown += 1
            let key = dish.goalID.map { "saved_goal_id: " + $0.uuidString } ?? "slug: " + dish.recipe.slug
            if browse && dish.detail == nil { lines.append(copy.tools("Saved recipe · %@. Check current ingredients in game.", copy.stamp(dish.recipe.savedAt))) }
            let title = copy == .player ? names.playerRecipe(dish.recipe) : dish.recipe.title
            let parts = [title, key, dish.conditions(copy: copy), dish.ingredientEvidence(copy: copy) ?? "", choice.packing.nextAction]
            var line = parts.filter { !$0.isEmpty }.joined(separator: " · ")
            if let check = evidence?.mark(required: dish.level, copy: copy) { line += " · " + check }
            lines.append(line)
            if paid { lines.append(choice.saleComparison(language: language, copy: copy)) }
            if knowledge == .conflicting { lines.append(copy.tools("Conflicting recipe book and collection reports. Check the recipe in game.")) }
            if let observation { lines.append(copy.tools("Recipe book: %@ · %@", copy.tools(observation.mark.rawValue), observation.observedAt)) }
            if let legacy { lines.append(copy.tools("Collection report: %@", legacy.description)) }
            lines += dish.mealEffects.map { $0.report(copy: copy) }
            if mealEffect != nil && !choice.packing.covered { lines.append(copy.tools("Check missing counts before cooking.")) }
        }
        if learnedOnly && shown == 0 { lines.append(copy.tools("No dishes on this page have uncontradicted learned evidence.")) }
        if !menu.unavailable.isEmpty {
            lines.append(copy.tools("Missing recipe details: %@", copy.names(menu.unavailable)))
            if mealEffect != nil { lines.append(copy.tools("Use plan_dish_discoveries with the activity for menu effects and Chef Levels. Check ingredients in game.")) }
        }
        if let next = menu.nextOffset { lines.append(copy.tools("Next offset: %@. Keep the same filters and browse enabled.", next)) }
        if saidCounts != nil { lines.append(copy.tools("Nothing was saved. To keep these counts, record them in the bag.")) }
        return lines.joined(separator: "\n")
    }

    private static func oneAwayReport(_ answer: OneIngredientAway, names: GameNames, copy: AdviceLanguage) -> String {
        switch answer {
        case .guidance(let message): return message
        case .matches(let groups, let level):
            let total = groups.reduce(0) { $0 + $1.dishes.count + $1.aboveChefLevel.count }
            var lines = [copy.tools("Miracle Parade · %@ dishes one ingredient away across the whole menu.", total), OneIngredientAway.coverage(copy: copy)]
            if let level { lines.append(level.line(copy: copy)) }
            if groups.isEmpty { lines.append(copy.tools("No dishes are exactly one ingredient away with these counts.")) }
            var dishes: [String] = []
            for group in groups {
                var summary = group.dishes.count == 1 ? copy.tools("%@ · Opens 1 dish", group.ingredient)
                    : copy.tools("%@ · Opens %@ dishes", group.ingredient, group.dishes.count)
                if !group.aboveChefLevel.isEmpty { summary += copy.tools(" · %@ above your saved Chef Level", group.aboveChefLevel.count) }
                lines.append(summary)
                let dishesShown = group.dishes.prefix(8).map { dish in
                    let fallback = dish.name ?? dish.slug ?? dish.id
                    return copy == .player ? names.playerName(dish.id, fallback: fallback) : fallback
                }
                if dishesShown.isEmpty { continue }
                let more = group.dishes.count - dishesShown.count
                let ending = more > 0 ? copy.tools(" and %@ more", more) : ""
                dishes.append("\(group.ingredient) · " + copy.names(dishesShown) + ending)
            }
            // Give the model the whole ranking first when the on-device context can only keep leading lines.
            if !dishes.isEmpty { lines += [copy.tools("Dishes by ingredient")] + dishes }
            return lines.joined(separator: "\n")
        }
    }

    private static func saidLines(_ said: SaidCounts, copy: AdviceLanguage) -> [String] {
        let counts = said.counts.sorted { $0.key < $1.key }.map { "\($0.value) × \(said.names[$0.key] ?? $0.key) [\($0.key)]" }
        var lines = [copy.tools("Counts you said, used for this answer only · %@", counts.isEmpty ? copy.tools("none matched") : copy.names(counts))]
        if !said.assumed.isEmpty {
            let labels = copy.names(said.assumed.map { said.names[$0] ?? $0 }.sorted())
            lines.append(copy.tools("No amount given or saved, so %@ each is assumed · %@. Say so and ask.", SaidCounts.enoughForOneDish, labels))
        }
        let kept = said.named.subtracting(said.assumed)
        if !kept.isEmpty { lines.append(copy.tools("Saved count used · %@", copy.names(kept.map { said.names[$0] ?? $0 }.sorted()))) }
        if !said.unresolved.isEmpty {
            lines.append(copy.tools("Not matched · %@. Ask which item each means, or use its exact in-game name.", said.unresolved.joined(separator: "; ")))
        }
        return lines
    }
}
