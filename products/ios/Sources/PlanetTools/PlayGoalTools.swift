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
                              description: "When asked, add one confirmed open task to this plan’s saved checklist. For a screenshot, include its capture time if known and confirm the task is still open before saving. Works offline. Never infer rewards or completion.",
                              inputSchema: DailyLookup.taskSchema(additional: ["screenshot": DailyLookup.screenshotSchema]),
                              annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static let setTask = Tool(name: "set_saved_task_done", title: "Check or reopen a saved task",
                              description: "When asked, set one local checkmark by task_id from list_saved_tasks. Use done=false to confirm an open counter. Include confirmed_at with the player's actual time and UTC offset when known, especially when rechecking the same status after a game reset. Ask which board if unclear. Shared objectives can have separate counters. Never changes the game or claims rewards.",
                              inputSchema: ["type": "object", "additionalProperties": false, "required": ["task_id", "done"],
                                            "properties": ["task_id": ["type": "string"], "done": ["type": "boolean"],
                                                           "confirmed_at": ["type": "string", "format": "date-time"]]],
                              annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static let list = Tool(name: "list_play_goals", title: "Which goals have I saved?",
                           description: "Recall where the player left off. Find saved goals with IDs, notes and estimates, including screenshot setup requirements and confirmed item choices. Read one setup goal by ID to compare its requirements with dated backpack counts. Check which open recipes and gifts can use a crop grade. Use plan_play_session for visit order.",
                           inputSchema: ["type": "object", "additionalProperties": false, "properties": [
                               "query": ["type": "string", "description": "Words from a title, bookmark, sighting, story entry, note, recipe, ingredient, gift, Neighbor or setup requirement, or an exact catalogue item ID."],
                               "market_id": ["type": "string", "minLength": 1, "description": "On a planet, use the exact market grade ID from get_crop_bag, including leading zeros. Omit query and goal_id."],
                               "goal_id": ["type": "string", "format": "uuid", "description": "Read one saved goal by ID instead of searching. Omit all fields to list all goals, newest bookmarks first."]
                           ]],
                           annotations: .init(readOnlyHint: true, openWorldHint: false))
    static let change = Tool(name: "change_play_goal", title: "Change a play goal",
                             description: "Save, pause, finish or reopen a goal when requested. After finish, use the returned goal ID if asked to save a linked page with remember_journal_page. Pause puts the goal away. For a one-time skip, use plan_play_session. Use record_sighting for a separate encounter, or save to correct the original. Use record_story to keep a player's attempt or guess in their own words. When the player identifies a creature, link_discovery connects the story to a discovery already recorded on this planet. clear_identification removes the link while keeping the story. For a rename or duplicate titles, use its ID from list_play_goals.",
                             inputSchema: ["type": "object", "additionalProperties": false, "required": ["action", "title"], "properties": [
                                "action": ["type": "string", "enum": ["save", "pause", "finish", "reopen", "record_sighting", "record_story", "link_discovery", "clear_identification"]],
                                "title": ["type": "string", "minLength": 1],
                                "goal_id": ["type": "string", "format": "uuid"],
                                "note": ["type": "string", "description": "On save, set the player's note. Omit to preserve it or use empty text to clear. On record_story, supply the player's words for the new entry."],
                                "story_kind": ["type": "string", "enum": ["attempt", "guess"], "description": "On record_story only, an attempt or a guess reported by the player."],
                                "bookmark": ["type": "string", "description": "On save, remember where the player left off in their own words. Omit to preserve. Empty clears only the bookmark."],
                                "sighting": CreatureOutingTool.savedClues,
                                "discovery_name": ["type": "string", "minLength": 1, "description": "On link_discovery only, the name of the creature already marked discovered by the player on this planet."],
                                "recipe_slug": ["type": "string", "description": "On save, keep this Miracle Parade recipe offline. To attach it to a saved idea, pass that goal_id and title."],
                                "crafts": ["type": "integer", "minimum": 1, "maximum": .int(PlayGoal.batchLimit), "description": "On save of a recipe goal, how many crafts the player plans each time. Visit packing and bag checks use it. Omit to keep it; 1 returns to a single craft."],
                                "priority": ["type": "integer", "minimum": 1, "maximum": 5],
                                "estimated_minutes": ["type": "integer", "minimum": 1, "maximum": 1440]]],
                             annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static let delete = Tool(name: "delete_play_goal", title: "Delete a saved goal",
        description: "Only when the player asks to delete one named goal, remove it from this play plan. Give its goal_id from list_play_goals and its exact title so the right goal goes. Keep the undo_id for undo_goal_deletion. To keep a goal but stop planning it, use change_play_goal with action pause. Journal pages, bag counts and other goals stay.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["goal_id", "title"], "properties": [
            "goal_id": ["type": "string", "format": "uuid"], "title": ["type": "string", "minLength": 1]]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let undoSchema: Value = ["type": "object", "additionalProperties": false, "required": ["undo_id"],
                                    "properties": ["undo_id": ["type": "string", "format": "uuid"]]]
    static let undoDelete = Tool(name: "undo_goal_deletion", title: "Bring back a deleted goal",
        description: "When asked to bring back a deleted goal, use the undo_id from delete_play_goal in this plan. Restore its original details and available page links once. A later save wins. Say if any pages were skipped.",
        inputSchema: undoSchema, annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static func undoID(_ arguments: [String: Value]) throws -> UUID {
        guard arguments.count == 1, case .string(let raw) = arguments["undo_id"], let id = UUID(uuidString: raw) else {
            throw MCPError.invalidParams("Give the undo_id from the deletion reply.")
        }
        return id
    }

    static func undo(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                     memories: MemoryBook?, showTranslation: Bool, names: GameNames = .init()) async throws
        -> (text: String, display: String?) {
        func receipt(copy: AdviceLanguage, restored: (goal: PlayGoal, skipped: Int)?) -> String {
            guard let restored else { return copy.tools("This deletion can’t be undone in this plan. Nothing changed.") }
            let links: String
            if restored.skipped == 0 { links = "" }
            else { links = copy.toolsCount(" Skipped %1$lld unavailable journal page links.", restored.skipped) }
            let title = copy == .player ? names.playerGoal(restored.goal) : restored.goal.title
            return copy.tools("Brought back “%@” with its original details.", title) + links
        }
        let restored = try await journal.undoGoalDeletion(undoID(arguments), in: scope, memories: memories)
        return (receipt(copy: .tool, restored: restored), showTranslation ? receipt(copy: .player, restored: restored) : nil)
    }

    static func remove(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                       memories: MemoryBook?, names: GameNames = .init(), showTranslation: Bool) async throws
        -> (text: String, display: String?) {
        guard Set(arguments.keys) == ["goal_id", "title"], case .string(let raw) = arguments["goal_id"],
              let id = UUID(uuidString: raw), case .string(let typed) = arguments["title"] else {
            throw MCPError.invalidParams("Give the goal's ID from list_play_goals and its exact title.")
        }
        guard let goal = try await journal.read(scope).goals.first(where: { $0.id == id }) else {
            func missing(copy: AdviceLanguage) -> String {
                copy.tools("No goal with that ID is in this plan, so nothing was deleted. It may already be gone.")
            }
            return (missing(copy: .tool), showTranslation ? missing(copy: .player) : nil)
        }
        let named = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard goal.title.caseInsensitiveCompare(named) == .orderedSame ||
              names.goal(goal).caseInsensitiveCompare(named) == .orderedSame else {
            throw MCPError.invalidParams("That ID belongs to “\(goal.title)”, not “\(named)”. Nothing was deleted. Confirm which goal the player means.")
        }
        let receipt = try await journal.deleteForUndo(goal, in: scope, memories: memories)
        func confirmation(copy: AdviceLanguage) -> String {
            let title = copy == .player ? names.playerGoal(goal) : names.goal(goal)
            let undo = copy == .player ? copy.tools("While the app is open, ask Sprout to undo this deletion.")
                : "To bring it back while the app is running, use undo_goal_deletion with undo_id \(receipt.uuidString)."
            return [copy.tools("Deleted “%@” from this play plan.", title),
                undo,
                copy.tools("It held:"), describe(goal, names: names, copy: copy),
                copy.tools("Journal pages, bag counts and other goals are unchanged.")]
                .joined(separator: "\n")
        }
        return (confirmation(copy: .tool), showTranslation ? confirmation(copy: .player) : nil)
    }

    static func addCounter(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                         catalogue: DailyGuide? = nil, gameLanguage: GameLanguage = .selected) async throws
        -> (text: String, display: String) {
        var fields = arguments
        let screenshot = fields.removeValue(forKey: "screenshot")
        let (board, title, number) = try DailyLookup.parseTask(.object(fields))
        let plan = try await journal.read(scope)
        do {
            let next = try DailyGuide.Checklist(adding: title, on: board, setNumber: number, to: plan.checklist,
                                                observation: DailyLookup.screenshotObservation(screenshot))
            try await journal.saveChecklist(next, replacing: plan.checklist, in: scope)
            let copy = AdviceLanguage.player
            let entry = next.entries.last { $0.board == board && $0.title == title }
            let shown = entry.flatMap { catalogue?.playerTitle($0, gameLanguage: gameLanguage) }
                ?? DailyGuide.unconfirmedTaskLabel(title, gameLanguage: gameLanguage)
            return ("Added to this plan. Nothing changed in game.\n" + next.report,
                    copy.tools("Added %@ to this plan. You can remove it from the checklist in Daily tasks.", shown)
                        + "\n" + next.playerReport(catalogue: catalogue, gameLanguage: gameLanguage))
        } catch DailyGuide.Checklist.ReportError.duplicate {
            return ("A matching task is already on this checklist. Check its set number. Checkmarks unchanged.\n" + (plan.checklist?.report ?? ""),
                    AdviceLanguage.player.tools("A matching task is already on your checklist. Check its set number. Your checkmarks are unchanged.")
                        + "\n" + (plan.checklist?.playerReport(catalogue: catalogue, gameLanguage: gameLanguage) ?? ""))
        } catch PlayGoalJournal.InputError.changedChecklist {
            throw MCPError.invalidParams("The checklist changed. Read list_saved_tasks again before updating it.")
        }
    }

    static func setCheckmark(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                         catalogue: DailyGuide? = nil, gameLanguage: GameLanguage = .selected) async throws
        -> (text: String, display: String) {
        guard arguments.keys.allSatisfy({ ["task_id", "done", "confirmed_at"].contains($0) }),
              case .string(let id) = arguments["task_id"],
              case .bool(let done) = arguments["done"] else {
            throw MCPError.invalidParams("Supply a task_id from list_saved_tasks and true to check it off or false to reopen it.")
        }
        let plan = try await journal.read(scope)
        guard let board = plan.checklist,
              let entry = board.entries.first(where: { board.taskID(for: $0) == id }) else {
            throw MCPError.invalidParams("This plan has no matching task. Read list_saved_tasks again before choosing a counter.")
        }
        let next: DailyGuide.Checklist
        if let date = try BeforeResetLookup.time(arguments["confirmed_at"], label: "task confirmation") {
            guard date <= Date.now, let confirmed = board.confirming(entry.id, done: done, at: date) else {
                throw MCPError.invalidParams("Use a newer confirmation time that has already occurred. Check the saved counter first.")
            }
            next = confirmed
        } else {
            next = board.changing(entry.id, done: done)
        }
        if next != board {
            do {
                try await journal.saveChecklist(next, replacing: board, in: scope)
            } catch PlayGoalJournal.InputError.changedChecklist {
                throw MCPError.invalidParams("The checklist changed. Read list_saved_tasks again before updating it.")
            }
        }
        let state = done ? "checked off" : "open"
        let copy = AdviceLanguage.player
        let title = catalogue?.playerTitle(entry, gameLanguage: gameLanguage)
            ?? DailyGuide.unconfirmedTaskLabel(entry.title, gameLanguage: gameLanguage)
        let display = copy.tools(done
            ? "%@ is checked off in your plan. Ask me to reopen it."
            : "%@ is open in your plan. Ask me to check it off.", entry.label(copy: copy, title: title))
        return ("\(entry.label) is \(state) in your plan. Nothing changed in game.\n" + next.report,
                display + "\n" + next.playerReport(catalogue: catalogue, gameLanguage: gameLanguage))
    }

    static func listGoals(_ arguments: [String: Value], plan: PlayGoals, onPlanet: Bool,
                          includeMoveIn: Bool = false, names: GameNames = .init(), copy: AdviceLanguage = .tool,
                          vignetteNames: [String: String] = [:]) throws -> (text: String, links: [PlayGoal]) {
        func summary(_ goal: PlayGoal) -> String {
            let title = goal.setup?.referenceName == goal.title ? vignetteNames[goal.title] : nil
            let description = describe(goal, names: names, copy: copy, displayTitle: title)
            guard includeMoveIn, goal.moveIn != nil, let detail = goal.savedPlanDetail(names: names, copy: copy) else { return description }
            let check = if !goal.isOpen { "" }
                else if copy == .player { copy.tools(" · Ask me to check your move-in progress.") }
                else { " · Check progress with plan_neighbor_invitation, goal_id " + goal.id.uuidString }
            return description + "\n" + detail + check
        }
        if let value = arguments["goal_id"] {
            guard arguments.count == 1, case .string(let raw) = value, let id = UUID(uuidString: raw) else {
                throw MCPError.invalidParams("Use one saved goal ID without a search query.")
            }
            guard let goal = plan.goals.first(where: { $0.id == id }) else {
                return (copy.tools("That goal is no longer in this plan. Search your current goals."), [])
            }
            return (summary(goal) + packingNote(goal, plan: plan, onPlanet: onPlanet, names: names, copy: copy), [goal])
        }
        if let value = arguments["market_id"] {
            guard onPlanet, arguments.count == 1, case .string(let id) = value,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Choose a planet and supply one exact market ID without other search fields.")
            }
            let check = plan.checkCropGrade(id, names: names, copy: copy)
            var text = check.report
            for goal in check.goals {
                text += "\n" + describe(goal, names: names, copy: copy)
                if let detail = goal.ingredientMatch(marketID: id, names: names, copy: copy) { text += "\n" + detail }
            }
            return (text, check.goals)
        }
        guard arguments.keys.allSatisfy({ $0 == "query" }), case .string(let query) = arguments["query"] ?? .string("") else {
            throw MCPError.invalidParams("Search this play plan with words from a saved goal.")
        }
        guard !plan.goals.isEmpty else { return (copy.tools("This play plan has no saved goals."), []) }
        let matches = plan.findGoals(query, includeMoveIn: includeMoveIn, names: names)
        guard !matches.isEmpty else { return (noMatch(in: plan, names: names, copy: copy), []) }
        let searched = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var text = matches.map { goal in
            summary(goal) + (goal.ingredientMatch(query, names: names, copy: copy).map { "\n" + $0 } ?? "")
        }.joined(separator: "\n")
        let open = matches.filter { $0.isOpen }
        if matches.count == 1, let single = matches.first {
            return (text + packingNote(single, plan: plan, onPlanet: onPlanet, names: names, copy: copy), [single])
        } else if onPlanet, open.count == 1, let goal = open.first, let step = plan.packingStep(for: goal.id, names: names, copy: copy) {
            text += copy.tools("\nOnly open match · “%@”\n", copy == .player ? names.playerGoal(goal) : names.goal(goal)) + step
        } else if onPlanet, searched, let check = plan.packingForMatches(matches, names: names, copy: copy) {
            let titles = copy.names(check.goals.map { copy == .player ? names.playerGoal($0) : names.goal($0) })
            text += copy.tools("\nOne bag for %@ matching goals · %@", check.goals.count, titles)
            text += copy.tools("\nEach recipe at its saved batch and one item per gift. ") + check.step
            return (text, check.goals)
        }
        return (text, [])
    }

    /// A goal keeps the words and language it was saved in, so a miss names the open ones.
    private static func noMatch(in plan: PlayGoals, names: GameNames, copy: AdviceLanguage) -> String {
        let open = plan.goals.filter { $0.isOpen }
        guard !open.isEmpty else { return copy.tools("No matching goals in this plan. Try fewer words.") }
        let shown = open.prefix(12).map { goal in
            copy.isTool ? "\(names.goal(goal)) · ID \(goal.id.uuidString)" : names.playerGoal(goal)
        }.joined(separator: "\n")
        let rest = open.count > 12 ? copy.tools("\n%@ more are open.", open.count - 12) : ""
        let found = copy.tools("No matching goals in this plan. Open under other words:\n%@%@\n", shown, rest)
        guard copy.isTool else { return found.trimmingCharacters(in: .newlines) }
        return found + "Use one only when it plainly means the same in another language or as a nickname, and say which. Otherwise ask."
    }

    private static func packingNote(_ goal: PlayGoal, plan: PlayGoals, onPlanet: Bool, names: GameNames, copy: AdviceLanguage) -> String {
        guard onPlanet, goal.isOpen else { return "" }
        let setup = goal.setup.map { "\n" + $0.comparisonReport(in: plan, copy: copy, names: names) } ?? ""
        let packing = plan.packingStep(for: goal.id, names: names, copy: copy).map { copy.tools("\nFor this goal alone: %@", $0) } ?? ""
        return setup + packing
    }

    static func playerNotes(_ goal: PlayGoal, interactive: Bool = false, language: AdviceLanguage = .tool) -> String {
        let bookmark = goal.bookmark.map { mark in
            let date = interactive ? mark.savedAt.formatted(date: .abbreviated, time: .omitted) : mark.savedAt.ISO8601Format()
            return "\n" + language.tools("Where you left it (%@): %@", date, mark.text)
        } ?? ""
        let sighting = goal.sighting.map {
            $0.clues == goal.bookmark?.text ? "" : "\n" + language.tools("Saved sighting: %@", $0.clues)
        } ?? ""
        let request = goal.neighborRequest.map { "\n" + $0.summary } ?? ""
        let note = goal.note.map { text -> String in
            if !language.isTool, let published = goal.setup?.publishedVignetteNote(text, copy: language) {
                return "\n" + published
            }
            return "\n" + language.tools("Your note: %@", text)
        } ?? ""
        return bookmark + note + sighting + request
    }

    static func changeGuidance(_ arguments: [String: Value]) -> String {
        guard case .string(let verb) = arguments["action"], let action = PlayGoalChange(rawValue: verb) else { return "" }
        let copy = AdviceLanguage.player
        return switch action {
        case .save: copy.tools("Ask me to edit this goal or remove it from the plan.")
        case .finish, .pause: copy.tools("Ask me to reopen this goal to put it back in the plan.")
        case .reopen: copy.tools("Ask me to pause or finish this goal again.")
        case .recordSighting, .recordStory: copy.tools("Tell me what needs correcting if you want to change the saved details.")
        case .linkDiscovery: copy.tools("Ask me to remove the identification to keep the story on its own.")
        case .clearIdentification: copy.tools("Ask me to link the discovery again to restore the identification.")
        }
    }

    static func describe(_ goal: PlayGoal, names: GameNames = .init(), copy: AdviceLanguage = .tool,
                         displayTitle: String? = nil) -> String {
        let estimate = goal.minutes.map { "\($0) min" } ?? copy.tools("no estimate")
        let status = goal.isPutAway ? copy.tools("put away · excluded from visits and packing") : (goal.completed ? copy.tools("completed") : copy.tools("open"))
        let batch = goal.batchSize > 1 ? copy.toolsCount(" × %1$lld crafts", goal.batchSize) : ""
        let dish = goal.recipe.map { recipe in
            let title = copy == .player ? names.playerRecipe(recipe) : names.recipe(recipe)
            return copy.tools(" · saved recipe: %@%@", title, batch)
        } ?? ""
        let gift = goal.giftVisit.map { copy == .player ? "\n" + names.playerPackingNote($0) : "\n\(names.packingNote($0)) Gift item ID \($0.giftID). Saved \($0.savedAt.ISO8601Format()) from \($0.source?.absoluteString ?? "Sample planet")" } ?? ""
        let reports = goal.sightingReports.map { copy.tools("\nSeparate sighting (saved %@): %@", copy.stamp($0.savedAt), $0.sighting.clues) }
        let identification = goal.identifiedCreature.map { copy.tools("\nPlayer's identification: %@", $0) } ?? ""
        let story = goal.storyEntries.map { entry in
            let date = copy.stamp(entry.savedAt)
            return switch entry.kind {
            case .attempt: copy.tools("\nPlayer's attempt (saved %@): %@", date, entry.text)
            case .guess: copy.tools("\nPlayer's guess (saved %@): %@", date, entry.text)
            }
        }
        let title = copy.isTool ? names.goal(goal) : displayTitle ?? names.playerGoal(goal)
        let summary = copy.isTool
            ? "\(title) · \(status) · priority \(goal.priority)/5 · \(estimate) · ID \(goal.id.uuidString)"
            : copy.tools("%@ · %@ · priority %@/5 · %@", title, status, goal.priority, estimate)
        let setup = goal.setup.map { "\n" + $0.report(copy: copy, names: names) } ?? ""
        return [summary, dish, gift, setup, playerNotes(goal, interactive: copy.usesLocalizedProse, language: copy), reports.joined(), story.joined(), identification].joined()
    }

    static func apply(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope, recipes: RecipeGuide,
                      names: GameNames = .init()) async throws -> PlayGoal {
        let fields = ["action", "title", "goal_id", "priority", "estimated_minutes", "recipe_slug", "crafts", "note", "bookmark", "sighting", "discovery_name", "story_kind"]
        guard arguments.keys.allSatisfy(fields.contains),
              case .string(let verb) = arguments["action"], let action = PlayGoalChange(rawValue: verb),
              case .string(let title) = arguments["title"] else {
            throw MCPError.invalidParams("Supply a goal title and a supported action.")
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
            func savedText(_ field: String) throws -> String? {
                guard let value = arguments[field] else { return nil }
                guard action == .save || (action == .recordStory && field == "note"),
                      case .string(let text) = value else {
                    throw MCPError.invalidParams("Supply bookmark text on save and note text on save or record_story.")
                }
                return text
            }
            let note = try savedText("note")
            let bookmark = try savedText("bookmark")
            let storyKind = try arguments["story_kind"].map { value -> PlayGoal.StoryEntry.Kind in
                guard action == .recordStory, case .string(let name) = value,
                      let kind = PlayGoal.StoryEntry.Kind(rawValue: name) else {
                    throw MCPError.invalidParams("For record_story, choose attempt or guess.")
                }
                return kind
            }
            let sighting = try arguments["sighting"].map(CreatureOutingTool.savedSighting)
            let discovery = try arguments["discovery_name"].map { value -> String in
                guard action == .linkDiscovery, case .string(let name) = value else {
                    throw MCPError.invalidParams("Supply a creature name only when linking a discovery.")
                }
                return name
            }
            var recipe: SavedRecipe?
            if let value = arguments["recipe_slug"] {
                guard action == .save, case .string(let slug) = value else { throw MCPError.invalidParams("Use a recipe slug only when saving a goal.") }
                let detail = try await recipes.recipe(slug)
                recipe = SavedRecipe(detail)
            }
            return try await journal.change(action, title: title, id: id, priority: integer("priority"),
                                                minutes: integer("estimated_minutes"), recipe: recipe, note: note,
                                                bookmark: bookmark, sighting: sighting, discoveryName: discovery,
                                                storyKind: storyKind, crafts: integer("crafts"), in: scope, names: names)
        } catch PlayGoalJournal.InputError.ambiguousGoal {
            throw MCPError.invalidParams("Several goals match that title or recipe. List this plan’s goals and use the matching goal ID.")
        } catch PlayGoalJournal.InputError.missingGoal {
            throw MCPError.invalidParams("This plan has no matching goal. List its goals to choose one.")
        } catch PlayGoalJournal.InputError.invalidCollectionNote {
            throw MCPError.invalidParams("Use a creature already marked discovered on this planet.")
        } catch PlayGoalJournal.InputError.invalidGoal {
            if action == .recordStory {
                throw MCPError.invalidParams("To add to the story, supply the existing goal, attempt or guess, and the player's words.")
            }
            if action == .recordSighting {
                throw MCPError.invalidParams("For a separate sighting, supply the existing goal and reported clues only.")
            }
            if action == .linkDiscovery || action == .clearIdentification {
                throw MCPError.invalidParams("Identify or reconsider a story on a saved planet. Supply the existing goal and, when linking, the discovered creature name.")
            }
            throw MCPError.invalidParams("Save needs a title, optional priority 1–5, optional estimate 1–1440 and, for a goal with a recipe, optional crafts 1–\(PlayGoal.batchLimit). Pause an unfinished goal to put it away. Pause, finish and reopen only need the matching goal.")
        }
    }
}
