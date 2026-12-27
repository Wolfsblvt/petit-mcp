import Foundation
import MCP
import PlanetCore

enum PantryLookup {
    private static let ingredientSchema: Value = [
        "type": "string", "minLength": 1,
        "description": "Use an English ingredient name or exact forage ID. Recipe links and label matches are leads, not proof of stock."
    ]
    static let tool = Tool(name: "find_dishes_from_my_bag", title: "What can I cook from this bag?",
        description: "Compare saved dishes offline by default, including completed goals. Set browse to true to check five public menu entries at a time with optional chef_level, cookware, ingredient, meal_effect and offset. Each dish independently uses this planet’s dated counts.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["browse": ["type": "boolean"], "learned_only": ["type": "boolean"], "chef_level": ["type": "integer", "minimum": 1],
                                     "ingredient": ingredientSchema,
                                     "meal_effect": ["type": "string", "minLength": 1],
                                     "cookware": ["type": "string", "minLength": 1],
                                     "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let discover = Tool(name: "plan_dish_discoveries", title: "Which new dish should I try?",
        description: "Suggest dishes without bag counts. Optionally filter by a listed meal effect name such as Power Spread. Rank wanted dishes within confirmed conditions and leave out discoveries from this planet’s Dishes notes. Eight per page. Use a returned slug with lookup_cooking_recipe.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["chef_level": ["type": "integer", "minimum": 1],
                                     "ingredient": ingredientSchema,
                                     "meal_effect": ["type": "string", "minLength": 1],
                                     "cookware": ["type": "string", "minLength": 1],
                                     "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], guide: RecipeGuide, plan: PlayGoals,
                       discoveries: Bool, sample: Bool) async throws -> String {
        var filters = arguments
        guard case .bool(let learnedOnly) = filters.removeValue(forKey: "learned_only") ?? .bool(false),
              !discoveries || !learnedOnly else { throw MCPError.invalidParams("Use learned_only with the cooking bag check.") }
        let browsing = discoveries ? Value.bool(true) : filters.removeValue(forKey: "browse") ?? .bool(false)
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
                throw MCPError.invalidParams("Give the listed meal effect name.")
            }
            mealEffect = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var ingredient: CookingIngredient?
        if let value = arguments["ingredient"] {
            guard case .string(let query) = value, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give an ingredient name or forage ID.")
            }
            let options: [CookingIngredient]
            if sample && discoveries { options = CookingIngredient.sample }
            else { options = try await guide.cookingIngredients() }
            guard let match = CookingIngredient.resolve(query, among: options) else {
                throw MCPError.invalidParams("Choose a unique English ingredient name or an exact forage ID.")
            }
            ingredient = match
        }
        let now = Date.now
        let (plan, nameNote) = await guide.naming(plan)
        let evidence = plan.chefLevelEvidence(stated: level, at: now)
        if discoveries {
            let table: DishGuide
            if sample { table = .sample }
            else { table = try await guide.dishGuide() }
            let ideas = table.ideas(in: plan, chefLevel: level, cookware: station, ingredient: ingredient, mealEffect: mealEffect, at: now)
            let page = ideas.dropFirst(offset).prefix(8)
            let source = sample ? "Sample menu" : "Miracle Parade"
            var lines = ["\(source) · \(ideas.count) dish ideas across all pages.",
                         "Matched to dated recipe-book observations and legacy Dishes notes. Unrecorded dishes may already be known. Check conditions and stock in game."]
            if let evidence { lines.append(evidence.line) }
            if let warning = plan.recipeTimeWarning(at: now) { lines.append(warning) }
            if page.isEmpty { lines.append("No dish ideas on this page.") }
            for idea in page {
                let key = idea.dish.slug.map { "slug: " + $0 } ?? idea.id
                var line = [idea.title, idea.status, idea.dish.conditions, key].joined(separator: " · ")
                if let lead = idea.ingredientLead { line += " · " + lead + ". Check the listed options before cooking." }
                if idea.conditionsUnknown { line += " · filter unconfirmed" }
                if let check = evidence?.mark(required: idea.dish.level) { line += " · " + check }
                if let entry = idea.entry { line += "\nYour collection report: " + entry.description }
                lines.append(line)
                lines += idea.dish.mealEffects.map(\.report)
            }
            let end = offset + page.count
            if end < ideas.count { lines.append("Next offset: \(end). Keep the same filters.") }
            return lines.joined(separator: "\n")
        }
        let menu: PantryMenu
        if browse {
            menu = try await guide.menu(chefLevel: level, cookware: station, offset: offset, ingredient: ingredient,
                                        mealEffect: mealEffect)
        }
        else { menu = .saved(in: plan) }
        var lines = [browse ? "Miracle Parade · \(menu.total) possible dishes across all pages."
                            : "Offline · \(menu.total) saved cooking goals, including completed ones."]
        lines.append("Compare these alternatives separately. Confirm your unlocks, Chef Level and cookware in game. Missing conditions are unconfirmed.")
        if let nameNote { lines.append(nameNote) }
        if browse, let evidence { lines.append(evidence.line) }
        if let warning = plan.recipeTimeWarning(at: now) { lines.append(warning) }
        if menu.dishes.isEmpty {
            lines.append(browse ? "No dishes checked on this page." : "Save a cooking goal or use browse to check the public menu.")
        }
        var shown = 0
        for choice in menu.choices(in: plan) {
            let dish = choice.dish
            let observation = plan.recipeBookEntries.first { $0.recipeID == (dish.recipe.recipeID ?? dish.id) }
            let legacy = plan.recipeCollectionEntry(named: dish.recipe.title, recipeID: dish.recipe.recipeID,
                                                    uniqueName: dish.legacyNameIsUnique)
            let knowledge = PlayGoals.recipeKnowledge(observation, legacy: legacy, at: now)
            if learnedOnly && knowledge != .learned { continue }
            shown += 1
            let key = dish.goalID.map { "saved_goal_id: " + $0.uuidString } ?? "slug: " + dish.recipe.slug
            let parts = [dish.recipe.title, key, dish.conditions, dish.ingredientEvidence ?? "", choice.packing.nextAction]
            var line = parts.filter { !$0.isEmpty }.joined(separator: " · ")
            if let check = evidence?.mark(required: dish.level) { line += " · " + check }
            lines.append(line)
            if knowledge == .conflicting { lines.append("Conflicting recipe book and collection reports. Check the recipe in game.") }
            if let observation { lines.append("Recipe book: \(observation.mark.rawValue) · \(observation.observedAt)") }
            if let legacy { lines.append("Collection report: " + legacy.description) }
            lines += dish.mealEffects.map(\.report)
        }
        if learnedOnly && shown == 0 { lines.append("No dishes on this page have uncontradicted learned evidence.") }
        if !menu.unavailable.isEmpty { lines.append("Missing details: " + menu.unavailable.joined(separator: ", ")) }
        if let next = menu.nextOffset { lines.append("Next offset: \(next). Keep the same filters and browse enabled.") }
        return lines.joined(separator: "\n")
    }
}
