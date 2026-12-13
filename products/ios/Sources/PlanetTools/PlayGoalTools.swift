import Foundation
import MCP
import PlanetCore

/// MCP input parsing and result text for the player-authored goal journal.
enum PlayGoalTools {
    static let tasks = Tool(name: "list_saved_tasks", title: "What’s left on my checklist?",
                            description: "Read this plan’s saved daily tasks, board names, shared objectives, checkmarks and possible Footprints rewards offline. These are player reports, not live game progress.",
                            inputSchema: ["type": "object", "properties": .object([:]), "additionalProperties": false],
                            annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let addTask = Tool(name: "add_saved_task", title: "Add a task by name",
                              description: "When asked, add one open task to this plan’s saved checklist using the player’s board, title and optional set. Works offline. Never infer rewards or completion.",
                              inputSchema: DailyLookup.taskSchema,
                              annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static let setTask = Tool(name: "set_saved_task_done", title: "Check or reopen a saved task",
                              description: "When asked, set one local checkmark by task_id from list_saved_tasks. Ask which board if unclear. Shared objectives can have separate counters. Never changes the game or claims rewards.",
                              inputSchema: ["type": "object", "additionalProperties": false, "required": ["task_id", "done"],
                                            "properties": ["task_id": ["type": "string"], "done": ["type": "boolean"]]],
                              annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static let list = Tool(name: "list_play_goals", title: "Which goals have I saved?",
                           description: "List open and completed goals in the current plan with IDs, priorities and estimates.",
                           inputSchema: ["type": "object", "properties": .object([:]), "additionalProperties": false],
                           annotations: .init(readOnlyHint: true, openWorldHint: false))
    static let change = Tool(name: "change_play_goal", title: "Change a play goal",
                             description: "Save, finish or reopen a goal in the current plan when the player asks. A unique title identifies an existing goal. For a rename or duplicate titles, specify its ID from list_play_goals. Omitted estimates and priorities are preserved.",
                             inputSchema: ["type": "object", "additionalProperties": false, "required": ["action", "title"], "properties": [
                                "action": ["type": "string", "enum": ["save", "finish", "reopen"]],
                                "title": ["type": "string", "minLength": 1],
                                "goal_id": ["type": "string", "format": "uuid"],
                                "note": ["type": "string", "description": "On save, set the player's note. Omit to keep the existing note. An empty string clears it."],
                                "recipe_slug": ["type": "string", "description": "On save only: keep the listed Miracle Parade recipe under this slug with the goal for offline use."],
                                "priority": ["type": "integer", "minimum": 1, "maximum": 5],
                                "estimated_minutes": ["type": "integer", "minimum": 1, "maximum": 1440]]],
                             annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static func addCounter(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> String {
        let (board, title, number) = try DailyLookup.parseTask(.object(arguments))
        let plan = try await journal.read(scope)
        do {
            let next = try DailyGuide.Checklist(adding: title, on: board, setNumber: number, to: plan.checklist)
            try await journal.saveChecklist(next, replacing: plan.checklist, in: scope)
            return "Added to this plan. Nothing changed in game.\n" + next.report
        } catch DailyGuide.Checklist.ReportError.duplicate {
            return "A matching task is already on this checklist. Check its set number. Checkmarks unchanged.\n" + (plan.checklist?.report ?? "")
        } catch PlayGoalJournal.InputError.changedChecklist {
            throw MCPError.invalidParams("The checklist changed. Read list_saved_tasks again before updating it.")
        }
    }

    static func setCheckmark(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> String {
        guard arguments.count == 2, case .string(let id) = arguments["task_id"],
              case .bool(let done) = arguments["done"] else {
            throw MCPError.invalidParams("Supply a task_id from list_saved_tasks and true to check it off or false to reopen it.")
        }
        let plan = try await journal.read(scope)
        guard let board = plan.checklist,
              let entry = board.entries.first(where: { board.taskID(for: $0) == id }) else {
            throw MCPError.invalidParams("This plan has no matching task. Read list_saved_tasks again before choosing a counter.")
        }
        let next = board.changing(entry.id, done: done)
        if next != board {
            do {
                try await journal.saveChecklist(next, replacing: board, in: scope)
            } catch PlayGoalJournal.InputError.changedChecklist {
                throw MCPError.invalidParams("The checklist changed. Read list_saved_tasks again before updating it.")
            }
        }
        let state = done ? "checked off" : "open"
        return "\(entry.label) is \(state) in your plan. Nothing changed in game.\n" + next.report
    }

    static func describe(_ goal: PlayGoal) -> String {
        let estimate = goal.minutes.map { "\($0) min" } ?? "no estimate"
        let status = goal.completed ? "completed" : "open"
        let dish = goal.recipe.map { " · saved recipe: " + $0.title } ?? ""
        let gift = goal.giftVisit.map { "\n\($0.packingNote) Gift item ID \($0.giftID). Saved \($0.savedAt.ISO8601Format()) from \($0.source?.absoluteString ?? "Sample planet")" } ?? ""
        let note = goal.note.map { "\nYour note: " + $0 } ?? ""
        return "\(goal.title) · \(status) · priority \(goal.priority)/5 · \(estimate) · ID \(goal.id.uuidString)" + dish + gift + note
    }

    static func apply(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope, recipes: RecipeGuide) async throws -> String {
        let fields = ["action", "title", "goal_id", "priority", "estimated_minutes", "recipe_slug", "note"]
        guard arguments.keys.allSatisfy(fields.contains),
              case .string(let verb) = arguments["action"], let action = PlayGoalChange(rawValue: verb),
              case .string(let title) = arguments["title"] else {
            throw MCPError.invalidParams("Supply a goal title and a save, finish or reopen action.")
        }
        var id: UUID?
        if let value = arguments["goal_id"] {
            guard case .string(let text) = value, let parsed = UUID(uuidString: text) else { throw MCPError.invalidParams("Use a goal ID from this plan.") }
            id = parsed
        }
        func integer(_ name: String) throws -> Int? {
            guard let value = arguments[name] else { return nil }
            guard case .int(let count) = value else { throw MCPError.invalidParams("Use a whole number for \(name).") }
            return count
        }
        do {
            var note: String?
            if let value = arguments["note"] {
                guard action == .save, case .string(let text) = value else { throw MCPError.invalidParams("Supply note text only when saving a goal.") }
                note = text
            }
            var recipe: SavedRecipe?
            if let value = arguments["recipe_slug"] {
                guard action == .save, case .string(let slug) = value else { throw MCPError.invalidParams("Use a recipe slug only when saving a goal.") }
                let detail = try await recipes.recipe(slug)
                recipe = SavedRecipe(detail)
            }
            let goal = try await journal.change(action, title: title, id: id, priority: integer("priority"),
                                                minutes: integer("estimated_minutes"), recipe: recipe, note: note, in: scope)
            return describe(goal)
        } catch PlayGoalJournal.InputError.ambiguousGoal {
            throw MCPError.invalidParams("Several goals have that title. List this plan’s goals and use the matching goal ID.")
        } catch PlayGoalJournal.InputError.missingGoal {
            throw MCPError.invalidParams("This plan has no matching goal. List its goals to choose one.")
        } catch PlayGoalJournal.InputError.invalidGoal {
            throw MCPError.invalidParams("Save needs a title, optional priority 1–5 and optional estimate 1–1440. Finish and reopen only need the matching goal.")
        }
    }
}
