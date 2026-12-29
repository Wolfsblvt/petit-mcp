import Foundation
import MCP
import PlanetCore

enum DailyLookup {
    static let launchRewards = Tool(name: "get_launch_reward_rules", title: "Where do I check the in-game launch rewards?",
        description: "Read the official rules for the launch letter, Seven Cups of Tea and Planet Growth Rewards. This is separate from HoYoLAB web check-in. Never infer player eligibility or claims.",
        inputSchema: ["type": "object", "additionalProperties": false],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func launchRewardReport(at now: Date) throws -> String {
        let guide = try LaunchRewardGuide.load()
        return launchRewardReport(guide, at: now)
    }

    static func launchRewardReport(_ guide: LaunchRewardGuide, at now: Date, copy: AdviceLanguage = .tool) -> String {
        let rules = guide.events.map { event in
            let deadline = event.endsExclusive.map { "\n" + copy.tools("Event Center deadline · %@", copy == .player ? copy.stamp($0) : $0.formatted()) } ?? ""
            return "\(event.title)\n\(event.nextStep(at: now, copy: copy))\n\(event.description(copy: copy))\(deadline)\n\(event.source.absoluteString)"
        }
        return ([copy.tools("Complete %@ to unlock the Event Center. Official rules checked %@.", guide.unlockMemo, guide.verified)]
                + rules + [LaunchRewardGuide.coverage(copy: copy)]).joined(separator: "\n\n")
    }

    private static let boardSchema: Value = ["type": "string", "enum": .array(DailyGuide.Board.allCases.map { .string($0.rawValue) })]
    static let search = Tool(name: "search_daily_tasks", title: "Find a task on the boards",
        description: "Give a partial English task name, objective, board or set. Or set shared_only to find activities on multiple boards. Optional query and board then include matching tasks and their counterparts. Confirm open tasks before plan_daily_tasks.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "query": ["type": "string", "minLength": 1], "board": boardSchema, "shared_only": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func find(_ args: [String: Value], reader: CatalogueReader,
                     showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ ["query", "board", "shared_only"].contains($0) }),
              case .bool(let shared) = args["shared_only"] ?? .bool(false),
              case .string(let query) = args["query"] ?? .string(""),
              shared || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Give a task search word or set shared_only to true.")
        }
        var board: DailyGuide.Board?
        if let value = args["board"] {
            guard case .string(let name) = value, let match = DailyGuide.Board(rawValue: name) else {
                throw MCPError.invalidParams("Choose a listed board.")
            }
            board = match
        }
        let guide = try await DailyGuide.load(using: reader, language: GameLanguage.selected.rawValue)
        let matches = guide.search(query, on: board, sharedOnly: shared)
        var lines = matches.map { item in
            let sets = item.sets.isEmpty ? "" : " · Set " + item.sets.map(String.init).joined(separator: ", ")
            return "\(item.board.rawValue) · \(item.title)\(sets)" + (item.title == item.action ? "" : " · \(item.action)")
        }
        if lines.isEmpty { lines.append("No matching task. Try a shorter word or another board.") }
        if let notice = guide.offlineNotice { lines.insert(notice, at: 0) }
        lines.append("Miracle Parade · \(DailyGuide.source.absoluteString)\nCheck which of these tasks are open in game.")
        let display = showPlayer ? PlayerPassage.render { copy in
            var shown = [guide.offlineNotice(in: copy)].compactMap { $0 }
            shown += matches.map { taskText($0, guide: guide, in: copy) }
            if matches.isEmpty { shown.append(copy.tools("No matching task. Try a shorter word or another board.")) }
            shown += [copy.tools("Check which of these tasks are open in game."), DailyGuide.source.absoluteString]
            return shown.joined(separator: "\n\n")
        } : nil
        return (lines.joined(separator: "\n"), display)
    }

    static func taskSchema(additional: [String: Value] = [:]) -> Value {
        let fields: [String: Value] = [
            "board": boardSchema,
            "title": ["type": "string", "minLength": 1], "set": ["type": "integer", "minimum": 1]]
        return ["type": "object", "additionalProperties": false, "required": ["board", "title"],
                "properties": .object(fields.merging(additional) { _, extra in extra })]
    }
    static let openTasks: Value = ["type": "array", "items": taskSchema()]

    static let screenshotSchema: Value = ["type": "object", "additionalProperties": false,
        "description": "The screenshot supplied by the player. Use an empty object if its capture time is unknown.",
        "properties": ["captured_at": ["type": "string", "format": "date-time"]]]

    static func screenshotObservation(_ screenshot: Value?) throws -> DailyGuide.Checklist.Observation? {
        guard let screenshot else { return nil }
        guard case .object(let fields) = screenshot, fields.keys.allSatisfy({ $0 == "captured_at" }) else {
            throw MCPError.invalidParams("Supply the screenshot capture time or an empty screenshot object.")
        }
        guard let capture = fields["captured_at"] else { return .screenshot(capturedAt: nil) }
        guard case .string(let timestamp) = capture, let date = PlanetReading.instant(timestamp) else {
            throw MCPError.invalidParams("Use an ISO date and time with a time zone for captured_at.")
        }
        return .screenshot(capturedAt: date)
    }

    static func parseTask(_ task: Value) throws -> (DailyGuide.Board, String, Int?) {
        guard case .object(let fields) = task, fields.keys.allSatisfy({ ["board", "title", "set"].contains($0) }),
              case .string(let name) = fields["board"], let board = DailyGuide.Board(rawValue: name),
              case .string(let title) = fields["title"], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Each open task needs its board and title.")
        }
        guard let value = fields["set"] else { return (board, title, nil) }
        guard case .int(let number) = value, number > 0 else { throw MCPError.invalidParams("Use a positive set number.") }
        return (board, title, number)
    }

    static let tool = Tool(name: "plan_daily_tasks", title: "Which open tasks share an objective?",
        description: "Supply only the player's open tasks. Match exact English titles or objectives on the indicated board. Give the set if known. Optionally supply the number of first Bazaar tasks already completed.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "open": openTasks,
            "bazaar_first_completed": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], reader: CatalogueReader,
                    showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ ["open", "bazaar_first_completed"].contains($0) }),
              case .array(let tasks) = args["open"] ?? .array([]) else {
            throw MCPError.invalidParams("Supply open tasks by board and title.")
        }
        var completed: Int?
        if let value = args["bazaar_first_completed"] {
            guard case .int(let count) = value, count >= 0 else {
                throw MCPError.invalidParams("Supply a nonnegative first Bazaar count.")
            }
            completed = count
        }
        guard !tasks.isEmpty || completed != nil else {
            throw MCPError.invalidParams("Which tasks are still open, or how many first Bazaar tasks have you completed?")
        }

        let guide = try await DailyGuide.load(using: reader, language: GameLanguage.selected.rawValue)
        let selection = try select(tasks, in: guide)
        let open = guide.activities(openIDs: selection.ids)
        let activities = open.map { activity in
            activity.action + "\n" + activity.tasks.map(\.details).joined(separator: "\n")
        }
        var lines = selection.questions
        if let completed { lines.append(guide.bazaarProgress(completed: completed)) }
        lines.append("Miracle Parade · \(DailyGuide.source.absoluteString)\nCheck each counter and seasonal reward in game. Durations are unknown.")
        let text = ([guide.offlineNotice].compactMap { $0 } + activities + lines).joined(separator: "\n\n")
        let display = showPlayer ? PlayerPassage.render { copy in
            var shown = [guide.offlineNotice(in: copy)].compactMap { $0 }
            shown += open.map { activity in
                let heading = activity.tasks.count > 1 ? copy.tools("These open tasks share an objective:") + "\n" : ""
                return heading + activity.tasks.map { task in
                    var details = [taskText(task, guide: guide, in: copy)]
                    if !task.note.isEmpty { details.append(copy.tools("Published note (original wording): %@", task.note)) }
                    if !task.prizes.isEmpty { details.append(copy.tools("Listed reward: %@", task.prizes)) }
                    return details.joined(separator: "\n")
                }.joined(separator: "\n")
            }
            shown += selection.unresolved.map { issue in
                if issue.matches.isEmpty {
                    return copy.tools("No match for %@ on %@.", issue.title, issue.board.label(in: copy))
                }
                let question = issue.chooseSet ? copy.tools("Which set of %@ is open?", issue.title)
                    : copy.tools("Which objective for %@ is open?", issue.title)
                return question + "\n" + issue.matches.map { taskText($0, guide: guide, in: copy) }.joined(separator: "\n")
            }
            if let completed { shown.append(guide.bazaarProgress(completed: completed, in: copy)) }
            shown += [copy.tools("Check each counter and seasonal reward in game. The guide doesn’t say how long the tasks take."),
                      DailyGuide.source.absoluteString]
            return shown.joined(separator: "\n\n")
        } : nil
        return (text, display)
    }

    private static func taskText(_ task: DailyGuide.Entry, guide: DailyGuide, in copy: PlayerPassage) -> String {
        let english = GameLanguage.selected == .eng
        let title = english ? task.title : guide.publishedTitle(task) ?? copy.tools("Original task name: %@", task.title)
        let action = english ? task.action : guide.publishedAction(task) ?? copy.tools("Original objective: %@", task.action)
        var heading = task.board.label(in: copy) + " · " + title
        if !task.sets.isEmpty {
            heading += copy.tools(" · Set %@", task.sets.map(copy.number).joined(separator: ", "))
        }
        return task.title == task.action && title == action ? heading : heading + "\n" + action
    }

    static let save = Tool(name: "save_daily_tasks", title: "Add guide tasks to this checklist",
        description: "When asked, save confirmed open tasks that match the daily guide. Give each board, exact English title or objective and set if known. For one screenshot use screenshot with its capture time when known. Confirm the tasks are still open and omit unreadable rows. Adds missing counters with listed rewards. Keeps earlier tasks and checkmarks. If any submitted match is unclear, nothing is saved. Never changes the game.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["open"],
                      "properties": ["open": ["type": "array", "minItems": 1, "items": taskSchema()],
                                     "screenshot": screenshotSchema]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static func saveTasks(_ args: [String: Value], reader: CatalogueReader, journal: PlayGoalJournal,
                          scope: PlayGoalScope) async throws -> (text: String, display: String) {
        guard args.keys.allSatisfy({ $0 == "open" || $0 == "screenshot" }),
              case .array(let tasks) = args["open"], !tasks.isEmpty else {
            throw MCPError.invalidParams("Give the open tasks to add by board and title.")
        }
        let observation = try screenshotObservation(args["screenshot"])
        let guide = try await DailyGuide.load(using: reader, language: GameLanguage.selected.rawValue)
        let selection = try select(tasks, in: guide)
        let source = "Miracle Parade · \(DailyGuide.source.absoluteString)"
        let copy = AdviceLanguage.player
        guard selection.questions.isEmpty else {
            return ((["Nothing saved. Check these tasks first."] + selection.questions +
                     [guide.offlineNotice, source].compactMap { $0 }).joined(separator: "\n"),
                    ([copy.tools("Nothing saved. Check these tasks first.")] + selection.unresolved.map(\.playerQuestion) + [source]).joined(separator: "\n"))
        }
        let previous = try await journal.read(scope).checklist
        let next = previous?.addingMissing(from: guide, openIDs: selection.ids, observation: observation)
            ?? DailyGuide.Checklist(guide: guide, openIDs: selection.ids, observation: observation)
        let added = next.entries.count - (previous?.entries.count ?? 0)
        if added > 0 {
            do {
                try await journal.saveChecklist(next, replacing: previous, in: scope)
            } catch PlayGoalJournal.InputError.changedChecklist {
                throw MCPError.invalidParams("The checklist changed. Read list_saved_tasks before trying again.")
            }
        }
        let text = "New counters added: \(added). Matching tasks and checkmarks kept. Nothing changed in game.\n\(next.report)\n\(source)"
        let display = copy.tools("New tasks saved: %@. Earlier tasks and checkmarks are unchanged.", copy.number(added))
            + (added > 0 ? "\n" + copy.tools("To take back a new task, remove it from the checklist in Daily tasks.") : "")
        return (text, display + "\n" + next.playerReport() + "\n" + source)
    }

    struct OpenTaskMatch {
        let board: DailyGuide.Board
        let title: String
        let matches: [DailyGuide.Entry]

        var chooseSet: Bool { Set(matches.map(\.action)).count == 1 && Set(matches.map(\.sets)).count > 1 }

        /// Ask about the same unresolved task in the player's words.
        var playerQuestion: String {
            let copy = AdviceLanguage.player
            guard !matches.isEmpty else { return copy.tools("No match for %@ on %@.", title, board.label(copy: copy)) }
            let question = copy.tools(chooseSet ? "Which set for %@?" : "Which objective for %@?", title)
            return question + "\n" + matches.map { $0.label(copy: copy) + " · " + $0.action }.joined(separator: "\n")
        }
    }

    static func select(_ tasks: [Value], in guide: DailyGuide) throws
        -> (ids: [Int], questions: [String], unresolved: [OpenTaskMatch]) {
        var openIDs: [Int] = []
        var lines: [String] = []
        var unresolved: [OpenTaskMatch] = []
        for task in tasks {
            let (board, title, number) = try parseTask(task)
            var matches = guide.entries.filter { item in
                item.board == board && [item.title, item.action].contains { $0.localizedCaseInsensitiveCompare(title) == .orderedSame }
            }
            if let number { matches.removeAll { !$0.sets.contains(number) } }
            if matches.count == 1, let match = matches.first {
                openIDs.append(match.id)
            } else {
                let issue = OpenTaskMatch(board: board, title: title, matches: matches)
                unresolved.append(issue)
                if matches.isEmpty {
                    lines.append("No match for \(title) on \(board.label).")
                } else {
                    let question = issue.chooseSet ? "Which set for \(title)?" : "Which objective for \(title)?"
                    lines.append(question + "\n" + matches.map { "\($0.label) · \($0.action)" }.joined(separator: "\n"))
                }
            }
        }
        return (openIDs, lines, unresolved)
    }
}
