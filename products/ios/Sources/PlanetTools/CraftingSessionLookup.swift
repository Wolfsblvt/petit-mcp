import Foundation
import MCP
import PlanetCore

/// Check several recipes against one planet's dated bag, counting each stack once.
enum CraftingSessionLookup {
    static let maxRecipes = 20

    static let tool = Tool(name: "plan_crafting_session", title: "Can one bag cover these crafts?",
        description: "Check this planet’s dated bag counts for several recipes at once. Use crafts_by_recipe for public recipe slugs from lookup_cooking_recipe or plan_furniture with their craft counts, goal_ids for open saved recipe goals from list_play_goals, or both. Each saved goal uses its saved batch size, one craft unless the player set one. Each stack is shared once across all recipes. To retry a smaller batch, change only the suggested slug. Set find_stops to look up places for unfilled slots. Nothing is saved.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "anyOf": [["required": ["crafts_by_recipe"]], ["required": ["goal_ids"]]],
                      "properties": [
                        "crafts_by_recipe": ["type": "object", "minProperties": 1, "maxProperties": .int(maxRecipes),
                                             "additionalProperties": ["type": "integer", "minimum": 1]],
                        "goal_ids": ["type": "array", "minItems": 1, "maxItems": .int(maxRecipes),
                                     "items": ["type": "string", "format": "uuid"]],
                        "find_stops": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], guide: RecipeGuide, goals: PlayGoalJournal, scope: PlayGoalScope,
                    sample: Bool, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the planet whose bag you want to check.") }
        guard args.keys.allSatisfy({ ["crafts_by_recipe", "goal_ids", "find_stops"].contains($0) }) else {
            throw MCPError.invalidParams("Use crafts_by_recipe, goal_ids and an optional find_stops.")
        }
        var extras: [(slug: String, crafts: Int)] = []
        if let value = args["crafts_by_recipe"] {
            guard case .object(let rows) = value, (1...maxRecipes).contains(rows.count) else {
                throw MCPError.invalidParams("Give one to \(maxRecipes) recipe slugs with craft counts in crafts_by_recipe.")
            }
            for (slug, count) in rows.sorted(by: { $0.key < $1.key }) {
                guard case .int(let crafts) = count, crafts > 0 else {
                    throw MCPError.invalidParams("Use a positive whole number of crafts for \(slug).")
                }
                extras.append((slug, crafts))
            }
        }
        var goalIDs: [UUID] = []
        if let value = args["goal_ids"] {
            guard case .array(let rows) = value, !rows.isEmpty else {
                throw MCPError.invalidParams("List open recipe goal IDs from list_play_goals in goal_ids.")
            }
            for row in rows {
                guard case .string(let text) = row, let id = UUID(uuidString: text) else {
                    throw MCPError.invalidParams("Use recipe goal IDs from list_play_goals.")
                }
                // Each goal counts once, even when it is listed twice.
                if !goalIDs.contains(id) { goalIDs.append(id) }
            }
        }
        guard !extras.isEmpty || !goalIDs.isEmpty else {
            throw MCPError.invalidParams("Choose open goal_ids, crafts_by_recipe or both for this comparison.")
        }
        var findStops = false
        if let value = args["find_stops"] {
            guard case .bool(let flag) = value else { throw MCPError.invalidParams("Use true or false for find_stops.") }
            findStops = flag
        }

        let (plan, nameNote) = await guide.naming(try await goals.read(scope))
        var savedRecipes: [SavedRecipe] = []
        var savedOrders: [(UUID, Int)] = []
        for id in goalIDs {
            guard let goal = plan.goals.first(where: { $0.id == id }), goal.isOpen, let recipe = goal.recipe else {
                throw MCPError.invalidParams("Choose open goals with saved recipes. Check the current goal list and try again.")
            }
            savedRecipes.append(recipe)
            savedOrders.append((id, goal.batchSize))
        }
        guard Set(savedRecipes.map(\.slug) + extras.map(\.slug)).count <= maxRecipes else {
            throw MCPError.invalidParams("Choose up to \(maxRecipes) different recipes across the goals and extra crafts for one bag check.")
        }
        var previews: [(recipe: SavedRecipe, crafts: Int)] = []
        for extra in extras {
            do {
                previews.append((SavedRecipe(try await guide.recipe(extra.slug)), extra.crafts))
            } catch {
                try Task.checkCancellation()
                return PlayerPassage.answer(showPlayer: showPlayer) { copy in
                    copy.isTool
                        ? "Couldn’t read the recipe \(extra.slug). \(error.localizedDescription) Retry the crafting list once this recipe is available."
                        : copy.tools("Couldn’t read the recipe %@. Try this crafting list again when the recipe is available.", extra.slug)
                }
            }
        }

        let player = showPlayer ? PlayerPassage.begin() : nil
        let now = Date.now
        let packing = plan.packRecipes(savedOrders, previews: previews, at: now)
        let playerPacking = player.map { plan.packRecipes(savedOrders, previews: previews, at: now, copy: .passage($0)) }
        let recipes = savedRecipes + previews.map(\.recipe)
        let batch = recipes.count == 1 ? recipes.first?.largestCountedBatch(in: plan) : nil
        var gathering: (text: String, display: String?)?
        if findStops && packing.canLookUpStops {
            do {
                gathering = try await guide.gatheringReports(for: packing, playerPacking: playerPacking, sample: sample, player: player)
            } catch {
                try Task.checkCancellation()
                let message = "Gathering locations unavailable. Try Miracle Parade again later."
                gathering = (message, player.map { AdviceLanguage.passage($0).tools(message) })
            }
        }
        func render(_ packing: RecipePacking, copy: AdviceLanguage, stops: String?) -> String {
            var lines = [copy.tools(sample ? "Sample planet · crafting check" : "Crafting check · this planet’s dated counts"),
                         copy.tools("Preview only. Goals and counts stay unchanged.")]
            if !goalIDs.isEmpty {
                let orders = zip(savedRecipes, savedOrders).map { recipe, order in "\(recipe.title) × \(order.1)" }
                lines.append(copy.tools("Each saved goal uses its saved batch: %@.", copy.names(orders)))
            }
            if let nameNote {
                lines.append(copy.isTool ? nameNote : copy.tools("The catalogue names were unavailable. Items without a name are listed by ID."))
            }
            lines.append(packing.report)
            if !packing.smallerPreviews.isEmpty || !packing.smallerBatches.isEmpty {
                lines.append(copy.tools("Try one change at a time. Keep the other recipes."))
                for option in packing.smallerPreviews {
                    lines.append(copy.isTool ? "\(option.title) [\(option.slug)]: try \(option.crafts) instead."
                        : copy.tools("Try making %@ × %@.", copy.number(option.crafts), option.title))
                }
                for option in packing.smallerBatches {
                    lines.append(copy.isTool ? "\(option.title) [\(option.goalID)]: try \(option.crafts) instead."
                        : copy.tools("Try making %@ × %@.", copy.number(option.crafts), option.title))
                }
            }
            if let batch {
                lines.append(copy.tools("Largest batch from the recorded counts: %@. Uncounted stacks may cover more.", copy.number(batch)))
            }
            if let stops { lines.append(stops) }
            return lines.joined(separator: "\n")
        }
        return (render(packing, copy: .tool, stops: gathering?.text), player.flatMap { passage in
            playerPacking.flatMap { passage.finish(render($0, copy: .passage(passage), stops: gathering?.display)) }
        })
    }
}
