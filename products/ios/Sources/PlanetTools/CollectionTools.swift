import Foundation
import MCP
import PlanetCore

/// Personal entries are available only in the selected planet's session.
enum CollectionTools {
    static let list = Tool(name: "list_collection_entries", title: "What am I looking for?",
        description: "List the latest wanted and discovered reports with dates and notes on this planet. Optionally filter by state, category and reports strictly after since. An edit does not establish a first discovery.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "since": ["type": "string", "format": "date-time"],
            "state": ["type": "string", "enum": ["wanted", "discovered"]],
            "category": ["type": "string", "enum": .array(CollectionNote.Category.allCases.map { .string($0.rawValue) })]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let record = Tool(name: "record_collection_entry", title: "Update a collection note",
        description: "Only when the player names a wanted or discovered item. Use category and name to update that entry. Omit note to keep it, or use empty text to clear. Never infer a discovery from totals.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["category", "name", "state"],
                      "properties": ["category": ["type": "string", "enum": .array(CollectionNote.Category.allCases.map { .string($0.rawValue) })],
                                     "name": ["type": "string", "minLength": 1],
                                     "state": ["type": "string", "enum": ["wanted", "discovered"]],
                                     "note": ["type": "string"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static func report(_ operation: String, arguments: [String: Value], journal: PlayGoalJournal,
                       scope: PlayGoalScope) async throws -> String {
        if operation == list.name {
            var options = arguments
            var state: CollectionNote.State?
            var category: CollectionNote.Category?
            if let value = options.removeValue(forKey: "state") {
                guard case .string(let key) = value, let match = CollectionNote.State(rawValue: key) else {
                    throw MCPError.invalidParams("Choose wanted or discovered.")
                }
                state = match
            }
            if let value = options.removeValue(forKey: "category") {
                guard case .string(let key) = value, let match = CollectionNote.Category(rawValue: key) else {
                    throw MCPError.invalidParams("Choose an Omnidex category.")
                }
                category = match
            }
            let since = try LocalPlanetSession.comparisonStart(options)
            let notes = try await journal.read(scope).collectionNotes
            if notes.isEmpty { return "No collection notes on this planet. Name something you want to find." }
            let matches = notes.reported(after: since?.instant).filter {
                (state == nil || state == $0.state) && (category == nil || category == $0.category)
            }
            let timing = since.map { " After \($0.stamp). Edits count as reports." } ?? ""
            if matches.isEmpty { return "No matching reports on this planet." + timing }
            return "Your reports only. Unlisted entries are unknown." + timing + "\n" + matches.map(\.description).joined(separator: "\n")
        }
        guard arguments.keys.allSatisfy(["name", "category", "state", "note"].contains),
              case .string(let name) = arguments["name"], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              case .string(let group) = arguments["category"], let category = CollectionNote.Category(rawValue: group),
              case .string(let status) = arguments["state"], let state = CollectionNote.State(rawValue: status) else {
            throw MCPError.invalidParams("Give the name, Omnidex category and wanted or discovered state.")
        }
        var note: String?
        if let field = arguments["note"] {
            guard case .string(let text) = field else { throw MCPError.invalidParams("Supply note text or omit it.") }
            note = text
        }
        let previous = try await journal.read(scope).collectionEntry(named: name, category: category)
        let saved = try await journal.recordCollection(name, category: category, state: state, note: note,
                                                       replacing: previous, in: scope)
        return "Your report · \(saved.description)\nOfficial counts are unchanged."
    }
}
