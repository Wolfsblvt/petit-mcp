import Foundation
import MCP
import PlanetCore

/// Personal entries are available only in the selected planet's session.
enum CollectionTools {
    private static let bookMark: Value = ["type": "string", "enum": ["learned", "locked"]]
    private static let roleField: Value = ["type": "string", "minLength": 1]
    static let compareBook = Tool(name: "compare_recipe_book", title: "Match visible recipe marks",
        description: "Match readable recipe labels to unique canonical IDs. Give the screenshot capture time when known. Unknown marks are excluded from saveable observations. This preview does not save.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["marks"], "properties": [
            "language": CatalogueLanguage.schema, "marks": ["type": "object", "additionalProperties": ["type": "string", "enum": ["learned", "locked", "unknown"]]],
            "observed_at": ["type": "string", "format": "date-time"], "uid": roleField, "server": roleField]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func compareRecipeBook(_ arguments: [String: Value], guide: DishGuide, scope: PlayGoalScope, showPlayer: Bool) throws
        -> (text: String, display: String?) {
        guard let role = scope.role, arguments.keys.allSatisfy(["marks", "observed_at", "uid", "server", "language"].contains),
              case .object(let marks) = arguments["marks"], !marks.isEmpty else {
            throw MCPError.invalidParams("Supply visible recipe labels and marks for the selected planet.")
        }
        if arguments["uid"] != nil || arguments["server"] != nil {
            guard arguments["uid"] == .string(role.uid), arguments["server"] == .string(role.server) else {
                throw MCPError.invalidParams("Use the selected planet UID and server.")
            }
        }
        var date: String?
        if let value = arguments["observed_at"] {
            guard case .string(let stamp) = value, let instant = PlanetReading.instant(stamp) else {
                throw MCPError.invalidParams("Use an offset-bearing observation date.")
            }
            if instant > Date.now.addingTimeInterval(120) {
                return PlayerPassage.answer(showPlayer: showPlayer) {
                    $0.tools("Check your device clock. A reading cannot be more than two minutes in the future. No saveable marks.")
                }
            }
            date = stamp
        }
        let player = showPlayer ? PlayerPassage.begin() : nil
        var entries: [RecipeBookEntry] = []
        var lines: [String] = []
        var shown: [String] = []
        for label in marks.keys.sorted() {
            guard case .string(let raw) = marks[label], ["learned", "locked", "unknown"].contains(raw) else {
                throw MCPError.invalidParams("Choose learned, locked or unknown for each label.")
            }
            guard let dish = guide.recipeBookMatches([label]).first, let name = dish.name else {
                let choices = guide.recipeCandidates(label).map { "\($0.name ?? $0.id) [\($0.id)]" }
                lines.append(choices.isEmpty ? "\(label): no unique recipe match" :
                             "Which recipe is “\(label)”? " + choices.joined(separator: ", "))
                if let player {
                    let copy = AdviceLanguage.passage(player)
                    shown.append(choices.isEmpty ? copy.tools("%@ · No unique recipe match", label)
                        : copy.tools("Which recipe is “%@”? %@", label, copy.names(choices)))
                }
                continue
            }
            lines.append("\(name) [\(dish.id)] · \(raw) · \(dish.conditions)")
            if let player {
                let copy = AdviceLanguage.passage(player)
                shown.append(name + " · " + bookMark(raw, copy: copy) + " · " + dish.conditions(copy: copy))
            }
            if let date, let mark = RecipeBookEntry.Mark(rawValue: raw) {
                let entry = RecipeBookEntry(uid: role.uid, server: role.server, recipeID: dish.id, name: name, mark: mark, observedAt: date)
                if entry.valid(for: role) { entries.append(entry) }
            }
        }
        lines.append("recipe_book_entries: " + String(decoding: try JSONEncoder().encode(entries), as: UTF8.self))
        let display = player.flatMap { passage in
            let copy = AdviceLanguage.passage(passage)
            let status = date == nil
                ? copy.tools("The observation time is missing. Add it before saving these marks.")
                : copy.tools("Review these marks before saving them to your recipe book.")
            return passage.finish((shown + [status]).joined(separator: "\n"))
        }
        return (lines.joined(separator: "\n"), display)
    }

    private static func bookMark(_ mark: String, copy: AdviceLanguage) -> String {
        switch mark {
        case "learned": copy.tools("Learned")
        case "locked": copy.tools("Locked")
        default: copy.tools("Unknown")
        }
    }
    static let listBook = Tool(name: "list_recipe_book", title: "Read my recipe book",
        description: "Read dated learned or locked observations on the selected planet. Unlisted recipes are unknown. Collection notes remain separate.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["uid", "server"],
                      "properties": ["uid": roleField, "server": roleField, "mark": bookMark]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))
    static let recordBook = Tool(name: "record_recipe_book", title: "Save recipe book observations",
        description: "Only on explicit player save or confirmed screenshot marks. Use exact matched recipe IDs and capture dates. Confirm contradictory same-date marks before setting confirm_conflicts.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["entries"], "properties": [
            "entries": ["type": "array", "minItems": 1, "items": ["type": "object", "additionalProperties": false,
                "required": ["uid", "server", "recipe_id", "name", "mark", "observed_at"], "properties": [
                    "uid": ["type": "string"], "server": ["type": "string"], "recipe_id": ["type": "string"],
                    "name": ["type": "string"], "mark": bookMark, "observed_at": ["type": "string", "format": "date-time"]]]],
            "confirm_conflicts": ["type": "boolean", "default": false]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))
    static let forgetBook = Tool(name: "forget_recipe_book_entry", title: "Forget a recipe book observation",
        description: "Remove a recipe book observation only on explicit player request. Collection notes remain separate.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["uid", "server", "recipe_id"],
                      "properties": ["uid": roleField, "server": roleField, "recipe_id": roleField]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static func bookReport(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                           names: GameNames, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard let role = scope.role else { throw MCPError.invalidParams("Open the planet whose recipe book you want to use.") }
        guard arguments.keys.allSatisfy(["uid", "server", "mark"].contains),
              arguments["uid"] == .string(role.uid), arguments["server"] == .string(role.server) else {
            throw MCPError.invalidParams("Use the selected planet UID and server, with an optional mark filter.")
        }
        var mark: RecipeBookEntry.Mark?
        if let value = arguments["mark"] {
            guard case .string(let raw) = value, let selected = RecipeBookEntry.Mark(rawValue: raw) else {
                throw MCPError.invalidParams("Choose learned or locked.")
            }
            mark = selected
        }
        let rows = try await journal.read(scope).recipeBookEntries.filter { mark == nil || $0.mark == mark }.map {
            RecipeBookEntry(uid: $0.uid, server: $0.server, recipeID: $0.recipeID,
                            name: names.name($0.recipeID, fallback: $0.name), mark: $0.mark, observedAt: $0.observedAt)
        }
        let text = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        let display = showPlayer ? PlayerPassage.render { passage in
            let copy = AdviceLanguage.passage(passage)
            if rows.isEmpty { return copy.tools("No saved recipes match this filter. Other recipes are unknown.") }
            let lines = rows.map {
                copy.tools("%@ · %@ · %@", names.playerName($0.recipeID, fallback: $0.name), bookMark($0.mark.rawValue, copy: copy),
                           PlanetReading.instant($0.observedAt).map(copy.stamp) ?? $0.observedAt)
            }
            return (lines + [copy.tools("Other recipes are unknown.")]).joined(separator: "\n")
        } : nil
        return (text, display)
    }

    static func recipeBook(_ operation: String, arguments: [String: Value], journal: PlayGoalJournal,
                           scope: PlayGoalScope, names: GameNames = .init()) async throws -> (text: String, display: String) {
        guard let role = scope.role else { throw MCPError.invalidParams("Open the planet whose recipe book you want to use.") }
        let copy = AdviceLanguage.player
        func displayRow(_ row: RecipeBookEntry) -> String {
            copy.tools(row.mark == .learned ? "%@ · Learned · %@" : "%@ · Locked · %@",
                       names.playerName(row.recipeID, fallback: row.name),
                       PlanetReading.instant(row.observedAt).map(copy.stamp) ?? row.observedAt)
        }
        if operation == listBook.name {
            let report = try await bookReport(arguments, journal: journal, scope: scope, names: names, showPlayer: true)
            return (report.text, report.display ?? report.text)
        }
        if operation == forgetBook.name {
            guard arguments.count == 3, arguments["uid"] == .string(role.uid), arguments["server"] == .string(role.server),
                  case .string(let id) = arguments["recipe_id"] else { throw MCPError.invalidParams("Use the selected planet and exact recipe ID.") }
            if let entry = try await journal.read(scope).recipeBookEntries.first(where: { $0.recipeID == id }) {
                try await journal.removeRecipeBook(entry, in: scope)
                return ("Recipe book observation absent.",
                        copy.tools("Removed the saved mark for %@. To add it again, report the mark you see in the recipe book.",
                                   names.playerName(id, fallback: entry.name)))
            }
            return ("Recipe book observation absent.", copy.tools("There was no saved recipe mark to remove."))
        }
        guard arguments.keys.allSatisfy(["entries", "confirm_conflicts"].contains),
              case .array(let values) = arguments["entries"], !values.isEmpty,
              case .bool(let confirmed) = arguments["confirm_conflicts"] ?? .bool(false) else {
            throw MCPError.invalidParams("Supply dated recipe book entries and optional confirmation.")
        }
        let entries = try values.map { value -> RecipeBookEntry in
            guard case .object(let row) = value, row.count == 6,
                  case .string(let uid) = row["uid"], case .string(let server) = row["server"],
                  case .string(let id) = row["recipe_id"], case .string(let name) = row["name"],
                  case .string(let raw) = row["mark"], let mark = RecipeBookEntry.Mark(rawValue: raw),
                  case .string(let date) = row["observed_at"] else { throw MCPError.invalidParams("Use exact dated recipe rows.") }
            let entry = RecipeBookEntry(uid: uid, server: server, recipeID: id, name: name, mark: mark, observedAt: date)
            guard entry.valid(for: role) else { throw MCPError.invalidParams("Use the selected planet, canonical recipe ID and offset-bearing date.") }
            return entry
        }
        do {
            let saved = try await journal.recordRecipeBookMarks(entries, in: scope, confirmConflict: confirmed)
            let count = saved.count
            let text = "Saved \(count) recipe book observations. Newer observations were kept."
            let display = copy.tools("Recipe marks saved: %@ of %@. Newer observations were kept.", copy.number(count), copy.number(entries.count))
            let undo = count > 0 ? [copy.tools("Ask me to review the saved marks, then name the one you want to correct or remove.")] : []
            return (text, ([display] + saved.map(displayRow) + undo).joined(separator: "\n"))
        } catch PlayGoalJournal.InputError.conflictingRecipeBook {
            return ("Contradictory marks at the same observation time. Confirm the correction with the player before retrying. Nothing saved.",
                    copy.tools("Nothing saved. Two marks disagree for the same time. Which one should the journal keep?"))
        } catch PlayGoalJournal.InputError.futureRecipeBook {
            let message = "Check your device clock. A reading cannot be more than two minutes in the future. Nothing saved."
            return (message, copy.tools(message))
        }
    }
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

    private static let namesSchema: Value = ["type": "array", "minItems": 1, "maxItems": 50,
                                              "items": ["type": "string", "minLength": 1]]

    static let catchNames = Tool(name: "record_catch", title: "I caught it!",
        description: "Save named catches together when asked. Give names in the player's game language. Keep earlier clues. Ask about ambiguous names. Only include unlisted names in keep_as_said when the player asks. Use take_back_catch with the returned undo_id to reverse this batch.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["names"],
                      "properties": ["names": namesSchema, "language": CatalogueLanguage.schema, "keep_as_said": namesSchema]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static let page = Tool(name: "record_collection_page", title: "Save a page of named entries",
        description: "Save confirmed wanted or discovered names with catalogue IDs. Supply names in the game language or entries keyed by exact IDs from match_catalogue_names. Never infer names from totals.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["category", "state"],
                      "properties": ["category": categorySchema, "state": stateSchema, "language": CatalogueLanguage.schema,
                                     "names": namesSchema, "entries": ["type": "object", "minProperties": 1, "maxProperties": 50,
                                                                         "additionalProperties": ["type": "string", "minLength": 1]]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static let undoCatch = Tool(name: "take_back_catch", title: "Undo a batch of discoveries",
        description: "Use the undo_id from record_catch or record_collection_page to restore earlier entries or remove new ones. Later edits win.",
        inputSchema: PlayGoalTools.undoSchema, annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static func recordPage(_ operation: String, args: [String: Value], journal: PlayGoalJournal,
                           scope: PlayGoalScope, reader: CatalogueReader) async throws -> (text: String, display: String) {
        let copy = AdviceLanguage.player
        if operation == undoCatch.name {
            let restored = try await journal.undoCatch(PlayGoalTools.undoID(args), in: scope)
            if restored.isEmpty {
                let message = "Nothing to undo on this planet. Later edits stay."
                return (message, copy.tools(message))
            }
            return ("Restored · " + restored.joined(separator: ", "),
                    copy.tools("Took back the entries for %@. Later edits stay.", copy.names(restored)))
        }
        let catchReport = operation == catchNames.name
        let permitted = catchReport ? ["names", "language", "keep_as_said"] : ["names", "language", "entries", "state", "category"]
        guard args.keys.allSatisfy(permitted.contains) else { throw MCPError.invalidParams("Give one page of confirmed names.") }
        let category: CollectionNote.Category
        let state: CollectionNote.State
        if catchReport {
            category = .creatures
            state = .discovered
        } else {
            guard case .string(let group) = args["category"], let selected = CollectionNote.Category(rawValue: group),
                  case .string(let status) = args["state"], let chosen = CollectionNote.State(rawValue: status) else {
                throw MCPError.invalidParams("Choose a category and wanted or discovered.")
            }
            category = selected
            state = chosen
        }
        func names(_ value: Value) throws -> [String] {
            guard case .array(let rows) = value, (1...50).contains(rows.count) else {
                throw MCPError.invalidParams("Give one to fifty names.")
            }
            return try rows.map { row in
                guard case .string(let text) = row, !text.contains(where: \.isNewline),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MCPError.invalidParams("Give one nonempty name per entry.")
                }
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let language = try CatalogueLanguage.read(args["language"])
        let ids: [String: String]
        let titles: [String]
        if case .object(let rows) = args["entries"], args["names"] == nil {
            let ordered = rows.keys.sorted()
            titles = try names(.array(ordered.compactMap { rows[$0] }))
            guard Set(titles).count == titles.count else { throw MCPError.invalidParams("Choose one ID per name.") }
            ids = Dictionary(uniqueKeysWithValues: zip(titles, ordered))
        } else if let supplied = args["names"], args["entries"] == nil {
            titles = try names(supplied)
            ids = [:]
        } else {
            throw MCPError.invalidParams("Give names or a map of IDs to names.")
        }
        let keep = Set(try args["keep_as_said"].map(names) ?? [])
        guard keep.isSubset(of: titles) else { throw MCPError.invalidParams("Include each spelling to keep in names too.") }
        let kinds: [CollectionNote.Category: String] = [.creatures: "critter", .dishes: "recipe", .furniture: "furniture", .clothing: "clothing"]
        let result = try await reader.matchNames(titles, kind: kinds[category], language: language, close: 5)
        var entries: [(name: String, id: String?)] = []
        var lines: [String] = []
        var display: [String] = []
        for title in titles {
            if let exact = result.matched[title], ids[title] == nil || ids[title] == exact.id {
                entries.append((exact.name, exact.id))
            } else if let open = result.unresolved.first(where: { $0.name == title }) {
                if let id = ids[title], open.reason == .ambiguous, let exact = open.candidates.first(where: { $0.id == id }) {
                    entries.append((exact.name, id))
                } else if open.reason == .noExactMatch, keep.contains(title) {
                    entries.append((title, nil))
                } else {
                    lines.append("Choose a match for \(title) · " + open.candidates.map(\.line).joined(separator: ", "))
                    display.append(open.candidates.isEmpty ? copy.tools("What name is shown in the game for %@?", title)
                        : copy.tools("Which match for %@ did you mean? %@", title, copy.names(open.candidates.map(\.name))))
                }
            } else {
                lines.append("Check the ID for \(title). Nothing saved for this name.")
                display.append(copy.tools("I couldn’t match %@ to the chosen item. Nothing was saved for that name.", title))
            }
        }
        let receipt = try await journal.recordPageReceipt(entries, category: category, state: state, in: scope)
        return ((lines + receipt.lines).joined(separator: "\n"), (display + receipt.display).joined(separator: "\n"))
    }

    static let addNames = Tool(name: "add_collection_names", title: "Add several collection names",
        description: "Add new names the player explicitly reports together in one category and state. One name per array item. Keep existing entries unchanged. Never infer names or discoveries from counts or an image.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["category", "names", "state"],
                      "properties": ["category": categorySchema,
                                     "names": ["type": "array", "minItems": 1, "items": ["type": "string", "minLength": 1]],
                                     "state": stateSchema]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static let forget = Tool(name: "forget_collection_entry", title: "Forget a collection note",
        description: "Only when the player asks to forget one named entry, remove it from this planet's collection notes. Give its category and exact name from list_collection_entries. Official counts, other entries and recipe book marks stay. Keep the undo_id for undo_collection_forget.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["category", "name"],
                      "properties": ["category": categorySchema, "name": ["type": "string", "minLength": 1]]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let undoForget = Tool(name: "undo_collection_forget", title: "Bring back a forgotten collection note",
        description: "When asked to bring back a forgotten collection entry, use its undo_id from forget_collection_entry on this planet. Restore the original report once, including its date. A later save wins.",
        inputSchema: PlayGoalTools.undoSchema, annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static func undo(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                     showTranslation: Bool) async throws -> (text: String, display: String?) {
        let id = try PlayGoalTools.undoID(arguments)
        let player = AdviceLanguage.player
        guard let entry = try await journal.undoCollectionForget(id, in: scope) else {
            let message = "This note can’t be brought back on this planet. Nothing changed."
            return (message, showTranslation ? player.tools(message) : nil)
        }
        let display = showTranslation ? player.tools("Brought back your original note · %@", entry.description(names: .init(), copy: player)) : nil
        return ("Brought back your original note · " + entry.description, display)
    }

    static func remove(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                       showTranslation: Bool) async throws -> (text: String, display: String?) {
        guard Set(arguments.keys) == ["category", "name"], case .string(let group) = arguments["category"],
              let category = CollectionNote.Category(rawValue: group), case .string(let typed) = arguments["name"],
              !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Give the Omnidex category and the entry's name from list_collection_entries.")
        }
        let player = AdviceLanguage.player
        let title = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let entry = try await journal.read(scope).collectionEntry(named: typed, category: category) else {
            let text = "No \(group) note named “\(title)” is saved on this planet, so nothing was forgotten."
            let shown = showTranslation ? player.tools("No note named “%@” is saved under %@ on this planet. Nothing changed.",
                                                       title, CollectionVisit.playerCategory(group)) : nil
            return (text, shown)
        }
        let receipt: UUID
        do {
            receipt = try await journal.forgetForUndo(entry, in: scope)
        } catch PlayGoalJournal.InputError.invalidCollectionNote {
            throw MCPError.invalidParams("The note changed. Read list_collection_entries again before forgetting it.")
        }
        let restore: [String: Value] = ["category": .string(group), "name": .string(entry.name),
                                        "state": .string(entry.state.rawValue), "note": .string(entry.note)]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let call = String(decoding: try encoder.encode(Value.object(restore)), as: UTF8.self)
        let unchanged = "Official counts, other entries and recipe book marks are unchanged."
        let text = ["Forgot your note · \(entry.description)",
                "To bring it back while the app is running, use undo_collection_forget with undo_id \(receipt.uuidString).",
                unchanged,
                "For a new report, use record_collection_entry with \(call). It will carry a new report time."]
            .joined(separator: "\n")
        let display = showTranslation ? [
            player.tools("Removed your note · %@", entry.description(names: .init(), copy: player)),
            player.tools("While the app is open, ask Sprout to bring back your original note."),
            player.tools(unchanged),
            player.tools("You can also make a new report. It will have a new date.")
        ].joined(separator: "\n") : nil
        return (text, display)
    }

    static func add(_ arguments: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope) async throws -> (text: String, collection: CollectionNote.Category, display: String) {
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
        let copy = AdviceLanguage.player
        var display = [copy.tools("Your collection notes. Official counts are unchanged.")]
        if !page.names.isEmpty {
            do {
                try await journal.addCollectionPage(page, state: state, in: scope)
            } catch PlayGoalJournal.InputError.invalidCollectionNote {
                throw MCPError.invalidParams("A name was added elsewhere. Nothing saved. Check the latest notes first.")
            }
            lines.append("Added as \(status) · " + page.names.joined(separator: ", "))
            display.append(copy.tools(state == .wanted ? "Saved as wanted · %@" : "Saved as discovered · %@", copy.names(page.names)))
            display.append(copy.tools("To take an entry back, ask me to remove that named note."))
        }
        for entry in page.existing {
            lines.append("Kept \(entry.state.rawValue) · \(entry.name)")
            display.append(copy.tools("Kept · %@", entry.description(names: .init(), copy: copy)))
        }
        return (lines.joined(separator: "\n"), category, display.joined(separator: "\n"))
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

    static func savedReports(_ selection: (search: CollectionSearch, stamp: String?, offset: Int, limit: Int),
                             notes: [CollectionNote], names: GameNames,
                             copy: AdviceLanguage) -> (text: String, nextOffset: Int?, outingQuery: String?) {
        let (search, stamp, offset, limit) = selection
        if notes.isEmpty { return (copy.tools("No collection notes on this planet. Name something you want to find."), nil, nil) }
        let matches = search.matches(in: notes, names: names)
        let timing = stamp.map { copy.tools(" After %@. Edits count as reports.", $0) } ?? ""
        if matches.isEmpty { return (copy.tools("No matching reports on this planet.") + timing, nil, nil) }
        guard offset < matches.count else { return (copy.tools("No further matches.") + timing, nil, nil) }
        let end = offset + min(limit, matches.count - offset)
        let page = matches[offset..<end]
        let next = end < matches.count ? end : nil
        let range = page.count == 1 ? copy.tools("Report %@", end) : copy.tools("Reports %@–%@", offset + 1, end)
        var lines = [copy.tools("Your reports only. Unlisted entries are unknown.") + timing,
                     copy.tools("%@ of %@", range, matches.count)]
        lines += page.map { $0.description(names: names, copy: copy) }
        let hasTarget = page.contains { $0.state == .wanted && $0.category == .creatures }
        return (lines.joined(separator: "\n"), next, hasTarget ? search.query : nil)
    }

    static func report(_ operation: String, arguments: [String: Value], journal: PlayGoalJournal,
                       scope: PlayGoalScope, names: GameNames = .init(), copy: AdviceLanguage = .tool) async throws -> (text: String, nextOffset: Int?, outingQuery: String?, display: String?) {
        if operation == list.name {
            let options = try selection(arguments)
            let notes = try await journal.read(scope).collectionNotes
            let report = savedReports(options, notes: notes, names: names, copy: copy)
            return (report.text, report.nextOffset, report.outingQuery, nil)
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
        let player = AdviceLanguage.player
        let undo = if let previous {
            player.tools("To put the previous entry back, ask me to restore these details: %@", previous.description(names: names, copy: player))
        } else {
            player.tools("To take this entry back, ask me to remove this note.")
        }
        return ("Your report · \(saved.description)\nOfficial counts are unchanged.", nil, nil,
                [player.tools("Saved · %@", saved.description(names: names, copy: player)),
                 player.tools("Official counts are unchanged."), undo].joined(separator: "\n"))
    }
}
