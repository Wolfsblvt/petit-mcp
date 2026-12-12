import Foundation
import MCP
import PlanetCore

/// Personal entries are available only in the selected planet's session.
enum CollectionTools {
    static let list = Tool(name: "list_collection_entries", title: "What am I looking for?",
        description: "List wanted and discovered entries reported by the player on this planet, including dates and notes. Missing records are unknown.",
        inputSchema: ["type": "object", "properties": .object([:]), "additionalProperties": false],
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
            guard arguments.isEmpty else { throw MCPError.invalidParams("This list takes no arguments.") }
            let notes = try await journal.read(scope).collectionNotes
            if notes.isEmpty { return "No collection notes on this planet. Name something you want to find." }
            return "Your reports only. Unlisted entries are unknown.\n" + notes.map(\.description).joined(separator: "\n")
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
