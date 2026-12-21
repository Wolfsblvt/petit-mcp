import Foundation
import MCP
import PlanetCore

/// Personal entries are available only in the selected planet's session.
enum CollectionTools {
    private static let categorySchema: Value = [
        "type": "string", "enum": .array(CollectionNote.Category.allCases.map { .string($0.rawValue) })
    ]
    private static let stateSchema: Value = ["type": "string", "enum": ["wanted", "discovered"]]

    static let list = Tool(name: "list_collection_entries", title: "What am I looking for?",
        description: "Find reports on this planet by name, category or written clue. For recipes the player marked learned, use category dishes and state discovered before checking the bag. Use query for a literal phrase. Filter by state, category and reports strictly after since. Edits count as reports. For more matches, keep filters and pass the last report number as offset.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "since": ["type": "string", "format": "date-time"],
            "query": ["type": "string", "minLength": 1],
            "offset": ["type": "integer", "minimum": 0],
            "limit": ["type": "integer", "minimum": 1, "default": 10],
            "state": stateSchema, "category": categorySchema]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let record = Tool(name: "record_collection_entry", title: "Update a collection note",
        description: "Only when the player names a wanted or discovered item. Use category and name to update that entry. Omit note to keep it, or use empty text to clear. Never infer a discovery from totals.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["category", "name", "state"],
                      "properties": ["category": categorySchema,
                                     "name": ["type": "string", "minLength": 1],
                                     "state": stateSchema,
                                     "note": ["type": "string"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static let addNames = Tool(name: "add_collection_names", title: "Add several collection names",
        description: "Add new names the player explicitly reports together in one category and state. One name per array item. Keep existing entries unchanged. Never infer names or discoveries from counts or an image.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["category", "names", "state"],
                      "properties": ["category": categorySchema,
                                     "names": ["type": "array", "minItems": 1, "items": ["type": "string", "minLength": 1]],
                                     "state": stateSchema]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static func add(_ arguments: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope) async throws -> (text: String, collection: CollectionNote.Category) {
        guard arguments.count == 3, case .array(let names) = arguments["names"], !names.isEmpty,
              case .string(let group) = arguments["category"], let category = CollectionNote.Category(rawValue: group),
              case .string(let status) = arguments["state"], let state = CollectionNote.State(rawValue: status) else {
            throw MCPError.invalidParams("Supply names, one Omnidex category and wanted or discovered state.")
        }
        let titles = try names.map { value -> String in
            guard case .string(let name) = value, !name.contains(where: \.isNewline),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give one nonempty name in each list item. Nothing saved.")
            }
            return name
        }
        let plan = try await journal.read(scope)
        let page = CollectionPage(text: titles.joined(separator: "\n"), category: category, entries: plan.collectionNotes)
        var lines = ["Your \(group) notes · Official counts are unchanged."]
        if !page.names.isEmpty {
            do {
                try await journal.addCollectionPage(page, state: state, in: scope)
            } catch PlayGoalJournal.InputError.invalidCollectionNote {
                throw MCPError.invalidParams("A name was added elsewhere. Nothing saved. Check the latest notes first.")
            }
            lines.append("Added as \(status) · " + page.names.joined(separator: ", "))
        }
        for entry in page.existing {
            lines.append("Kept \(entry.state.rawValue) · \(entry.name)")
        }
        return (lines.joined(separator: "\n"), category)
    }

    static func selection(_ arguments: [String: Value]) throws
        -> (search: CollectionSearch, stamp: String?, offset: Int, limit: Int) {
        var options = arguments
        guard case .int(let offset) = options.removeValue(forKey: "offset") ?? .int(0), offset >= 0,
              case .int(let limit) = options.removeValue(forKey: "limit") ?? .int(10), limit > 0 else {
            throw MCPError.invalidParams("Use a nonnegative offset and a positive limit.")
        }
        var state: CollectionNote.State?
        var category: CollectionNote.Category?
        var query = ""
        if let value = options.removeValue(forKey: "query") {
            guard case .string(let text) = value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give part of a name, category or clue, or leave out query.")
            }
            query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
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
        let search = CollectionSearch(query: query, state: state, category: category, after: since?.instant)
        return (search, since?.stamp, offset, limit)
    }

    static func report(_ operation: String, arguments: [String: Value], journal: PlayGoalJournal,
                       scope: PlayGoalScope) async throws -> (text: String, nextOffset: Int?, outingQuery: String?) {
        if operation == list.name {
            let (search, stamp, offset, limit) = try selection(arguments)
            let notes = try await journal.read(scope).collectionNotes
            if notes.isEmpty { return ("No collection notes on this planet. Name something you want to find.", nil, nil) }
            let matches = search.matches(in: notes)
            let timing = stamp.map { " After \($0). Edits count as reports." } ?? ""
            if matches.isEmpty { return ("No matching reports on this planet." + timing, nil, nil) }
            guard offset < matches.count else { return ("No further matches." + timing, nil, nil) }
            let end = offset + min(limit, matches.count - offset)
            let page = matches[offset..<end]
            let next = end < matches.count ? end : nil
            let range = page.count == 1 ? "Report \(end)" : "Reports \(offset + 1)–\(end)"
            var lines = ["Your reports only. Unlisted entries are unknown." + timing,
                         "\(range) of \(matches.count)"]
            lines += page.map(\.description)
            let hasTarget = page.contains { $0.state == .wanted && $0.category == .creatures }
            return (lines.joined(separator: "\n"), next, hasTarget ? search.query : nil)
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
        return ("Your report · \(saved.description)\nOfficial counts are unchanged.", nil, nil)
    }
}
