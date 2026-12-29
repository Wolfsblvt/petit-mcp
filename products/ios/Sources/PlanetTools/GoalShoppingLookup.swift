import Foundation
import MCP
import PlanetCore

enum GoalShoppingLookup {
    static let tool = Tool(name: "plan_goal_shopping", title: "What do I still need for all my goals?",
        description: "Make one shopping and gathering list for all open goals in this journal, using one dated bag. Show purchases with prices, what to gather, catch, grow or craft, totals by currency, uncounted items to check and goals with no saved materials. Omit goal_ids for all goals or pass exact IDs from list_play_goals. Was fehlt mir noch für meine Ziele? Einkaufsliste für alle meine Vorhaben.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "goal_ids": ["type": "array", "minItems": 1, "uniqueItems": true,
                         "items": ["type": "string", "format": "uuid"]]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], guide: RecipeGuide, reader: CatalogueReader,
                    journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, showPlayer: Bool)
        async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ $0 == "goal_ids" }) else {
            throw MCPError.invalidParams("Use goal_ids or leave it out for all open goals.")
        }
        let plan = try await journal.read(scope)
        var goalIDs: Set<UUID>?
        if let field = args["goal_ids"] {
            guard case .array(let entries) = field, !entries.isEmpty else {
                throw MCPError.invalidParams("Give at least one open goal ID, or leave out goal_ids.")
            }
            let requested = try LocalPlanetSession.openGoalIDs(field, in: plan)
            guard requested.count == entries.count else {
                throw MCPError.invalidParams("Choose each open goal once from this plan.")
            }
            goalIDs = requested
        }
        let language = showPlayer ? GameLanguage.selected.rawValue : "eng"
        let list = try await guide.goalShopping(plan, goalIDs: goalIDs, sample: sample, language: language)
        let names = showPlayer && !sample ? await reader.displayNames() :
            GameNames(language: showPlayer ? .selected : .eng)
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            list.report(names: copy.isTool ? .init() : names, copy: copy)
        }
    }
}
