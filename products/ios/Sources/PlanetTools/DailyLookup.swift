import Foundation
import MCP
import PlanetCore

enum DailyLookup {
    static let openTasks: Value = ["type": "array", "items": ["type": "object", "additionalProperties": false,
        "required": ["board", "title"], "properties": [
            "board": ["type": "string", "enum": ["footprints", "footprints-starter", "mingle", "bazaar-first-tasks"]],
            "title": ["type": "string", "minLength": 1], "set": ["type": "integer", "minimum": 1]]]]

    static let tool = Tool(name: "plan_daily_tasks", title: "Which open tasks share an objective?",
        description: "Supply only the player's open tasks. Match exact English titles or objectives on the indicated board. Give the set if known. Optionally supply the number of first Bazaar tasks already completed.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "open": openTasks,
            "bazaar_first_completed": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], reader: CatalogueReader) async throws -> String {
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

        let guide = try await DailyGuide.load(using: reader)
        let selection = try select(tasks, in: guide)
        let activities = selection.activities.map { activity in
            activity.action + "\n" + activity.tasks.map(\.details).joined(separator: "\n")
        }
        var lines = selection.questions
        if let completed { lines.append(guide.bazaarProgress(completed: completed)) }
        lines.append("Miracle Parade · \(DailyGuide.source.absoluteString)\nCheck each counter and seasonal reward in game. Durations are unknown.")
        return (activities + lines).joined(separator: "\n\n")
    }

    static func select(_ tasks: [Value], in guide: DailyGuide) throws -> (activities: [DailyGuide.Activity], questions: [String]) {
        var openIDs: [Int] = []
        var lines: [String] = []
        for task in tasks {
            guard case .object(let fields) = task, fields.keys.allSatisfy({ ["board", "title", "set"].contains($0) }),
                  case .string(let name) = fields["board"], let board = DailyGuide.Board(rawValue: name),
                  case .string(let title) = fields["title"], !title.isEmpty else {
                throw MCPError.invalidParams("Each open task needs its board and title.")
            }
            var matches = guide.entries.filter { item in
                item.board == board && [item.title, item.action].contains { $0.localizedCaseInsensitiveCompare(title) == .orderedSame }
            }
            if let value = fields["set"] {
                guard case .int(let number) = value, number > 0 else { throw MCPError.invalidParams("Use a positive set number.") }
                matches.removeAll { !$0.sets.contains(number) }
            }
            if matches.count == 1, let match = matches.first {
                openIDs.append(match.id)
            } else if matches.isEmpty {
                lines.append("No match for \(title) on \(board.label).")
            } else {
                lines.append("Which objective for \(title)?\n" + matches.map { "\($0.label) · \($0.action)" }.joined(separator: "\n"))
            }
        }
        return (guide.activities(openIDs: openIDs), lines)
    }
}
