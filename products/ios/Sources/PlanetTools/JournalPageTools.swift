import Foundation
import MCP
import PlanetCore

/// What this conversation did to journal pages. Undo applies only to an unchanged page saved here,
/// and a page taken back stays taken back if a retry reuses its ID.
actor JournalPageReceipts {
    private var saved: [UUID: Date] = [:]
    private var takenBack = Set<UUID>()

    func recordSave(_ id: UUID, at date: Date) { saved[id] = date }
    func savedAt(_ id: UUID) -> Date? { saved[id] }
    func isTakenBack(_ id: UUID) -> Bool { takenBack.contains(id) }
    func takeBack(_ id: UUID) {
        saved[id] = nil
        takenBack.insert(id)
    }
}

/// Save, correct, forget or undo a journal page from chat, only when the player asks.
/// Pages the player withdrew from assistant recall are invisible here, exactly as they are to search.
enum JournalPageTools {
    private static let entryID: Value = ["type": "string", "format": "uuid"]
    private static let savedAt: Value = ["type": "string", "format": "date-time"]

    static let remember = Tool(name: "remember_journal_page", title: "Remember a page in my journal",
        description: "On explicit request, save a memory here. For a finished goal, finish it first and pass its goal_id. Report what saved and linked. Reuse the page UUID on retry. Put exact words in player_text and interpretation in agent_note. Omit unknown event time. Players add pictures from the answer. Never request picture data. Do not retry a page taken back.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["entry_id"], "properties": [
            "entry_id": entryID, "title": ["type": "string", "maxLength": 200],
            "player_text": ["type": "string"], "agent_note": ["type": "string"], "happened_at": savedAt,
            "goal_id": ["type": "string", "format": "uuid", "description": "Optional finished goal ID from this plan."]]],
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false))

    static let correct = Tool(name: "correct_journal_page", title: "Correct a page in my journal",
        description: "On the player's request, replace the page's current correction with their exact words. The original page stays and the correction takes precedence when recalled. Use the page ID from search_journal_pages. Pages withdrawn from assistant recall cannot be changed here.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["entry_id", "player_correction"],
                      "properties": ["entry_id": entryID, "player_correction": ["type": "string", "minLength": 1]]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let forget = Tool(name: "forget_journal_page", title: "Forget a page in my journal",
        description: "Only when asked to forget this specific page, remove it and its pictures from this journal on this device. Name the page by the title and date the player recognizes before using it. This cannot be undone. Earlier conversations, other pages and exported copies are separate. Pages withdrawn from assistant recall cannot be removed here.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["entry_id"], "properties": ["entry_id": entryID]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let undo = Tool(name: "undo_journal_save", title: "Undo a page I just saved",
        description: "On the player's request, take back a page saved with remember_journal_page in this conversation, using its entry_id and the saved time that save reported. Refuses a page that is older, changed or saved elsewhere. Never substitute forget_journal_page unless the player asks to forget that page itself.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["entry_id", "expected_saved_at"],
                      "properties": ["entry_id": entryID, "expected_saved_at": savedAt]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let all = [remember, correct, forget, undo]

    private static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func pageID(_ arguments: [String: Value], allowing others: Set<String>) throws -> UUID {
        guard Set(arguments.keys).isSubset(of: others.union(["entry_id"])),
              case .string(let raw) = arguments["entry_id"], let id = UUID(uuidString: raw) else {
            throw MCPError.invalidParams("Use the page's UUID from search_journal_pages or the save receipt.")
        }
        return id
    }

    private static func text(_ arguments: [String: Value], _ field: String) throws -> String {
        guard let value = arguments[field] else { return "" }
        guard case .string(let words) = value else { throw MCPError.invalidParams("Give \(field) as text.") }
        return words
    }

    /// Only a page the player has left open to assistant recall can be found here.
    private static func visiblePage(_ id: UUID, in scope: PlayGoalScope, memories: MemoryBook) async throws -> MemoryPage? {
        try await memories.page(id, in: scope, forAssistant: true)
    }

    private static func label(_ page: MemoryPage) -> String {
        page.title.isEmpty ? "untitled page" : "“\(page.title)”"
    }

    private static func book(_ scope: PlayGoalScope) -> String {
        scope.role == nil ? "the personal journal" : "this planet’s journal"
    }

    typealias Receipt = (text: String, page: MemoryPage?, display: String)

    static func run(_ name: String, _ arguments: [String: Value], in scope: PlayGoalScope, memories: MemoryBook,
                    goals: PlayGoalJournal, receipts: JournalPageReceipts, canUndo: Bool) async throws -> Receipt {
        let reply: (String, String)
        switch name {
        case remember.name: return try await saveMoment(arguments, in: scope, memories: memories, goals: goals,
                                                        receipts: receipts, canUndo: canUndo)
        case correct.name: reply = try await amend(arguments, in: scope, memories: memories)
        case forget.name: reply = try await remove(arguments, in: scope, memories: memories, receipts: receipts)
        default: reply = try await takeBack(arguments, in: scope, memories: memories, receipts: receipts)
        }
        return (reply.0, nil, reply.1)
    }

    private static func saveMoment(_ arguments: [String: Value], in scope: PlayGoalScope, memories: MemoryBook,
                                   goals: PlayGoalJournal, receipts: JournalPageReceipts, canUndo: Bool) async throws
        -> Receipt {
        var pageArguments = arguments
        guard let raw = pageArguments.removeValue(forKey: "goal_id") else {
            return try await save(arguments, in: scope, memories: memories, receipts: receipts, canUndo: canUndo)
        }
        guard case .string(let value) = raw, let goalID = UUID(uuidString: value) else {
            throw MCPError.invalidParams("Use a finished goal ID from this plan.")
        }
        guard let goal = try await goals.read(scope).goals.first(where: { $0.id == goalID }),
              goal.completed else {
            let message = "Page not saved. That goal is not marked finished in this plan."
            return (message, nil, AdviceLanguage.player.tools(message))
        }
        let result: Receipt
        do {
            result = try await save(pageArguments, in: scope, memories: memories, receipts: receipts, canUndo: canUndo)
        } catch {
            let message = "The goal is marked finished. The journal page could not be saved. Check the journal before trying again."
            return (message, nil, AdviceLanguage.player.tools(message))
        }
        guard let page = result.page else {
            let message = "The goal is marked finished. No new goal page was linked."
            return (message + " " + result.text, nil, AdviceLanguage.player.tools(message) + " " + result.display)
        }
        let status: String
        do {
            try await goals.linkJournalPage(page.id, to: goalID, in: scope)
            status = "Page saved and linked to the finished goal."
        } catch {
            status = "The goal was finished and the page was saved, but the page could not be linked."
        }
        return (status + "\n" + result.text, page, AdviceLanguage.player.tools(status) + "\n" + result.display)
    }

    private static func save(_ arguments: [String: Value], in scope: PlayGoalScope, memories: MemoryBook,
                             receipts: JournalPageReceipts, canUndo: Bool) async throws -> Receipt {
        let id = try pageID(arguments, allowing: ["title", "player_text", "agent_note", "happened_at"])
        if await receipts.isTakenBack(id) {
            return ("This page was taken back in this conversation, so it was not saved again. Use a new UUID only if the player asks for a new page.",
                    nil, AdviceLanguage.player.tools("You took this page back earlier in this conversation. It hasn’t been saved again."))
        }
        let title = try text(arguments, "title")
        let words = try text(arguments, "player_text")
        let note = try text(arguments, "agent_note")
        var happened: Date?
        if let value = arguments["happened_at"] {
            guard case .string(let raw) = value, let date = PlanetReading.instant(raw) else {
                throw MCPError.invalidParams("Give happened_at as a date and time with a time zone, or leave it out.")
            }
            happened = date
        }
        // A provider with save-only access must never get a receipt for a pre-existing page.
        let priorSave = await receipts.savedAt(id)
        let existed = try await memories.page(id, in: scope, forAssistant: false) != nil
        let page: MemoryPage
        do {
            page = try await memories.save(id: id, in: scope, title: title, playerText: words, agentNote: note,
                                           happenedAt: happened, requireNew: !existed || (!canUndo && priorSave == nil))
        } catch MemoryBook.Problem.empty {
            throw MCPError.invalidParams("Include the player's words or your note. A title alone is not a page.")
        } catch MemoryBook.Problem.changed {
            throw MCPError.invalidParams("This page ID already holds a different or withdrawn page. Choose a new ID for a new page.")
        }
        if !existed { await receipts.recordSave(id, at: page.recordedAt) }
        var lines = [existed ? "Already saved in \(book(scope)) on this device." : "Saved in \(book(scope)) on this device.",
                     "Page \(page.id.uuidString) · \(label(page)) · saved at \(stamp(page.recordedAt))"]
        if !page.playerText.isEmpty { lines.append("Player: " + page.playerText) }
        if !page.agentNote.isEmpty { lines.append("Agent note: " + page.agentNote) }
        let savedHere = await receipts.savedAt(id) == page.recordedAt
        if canUndo && savedHere {
            lines.append("To take this back: undo_journal_save with entry_id \(id.uuidString) and expected_saved_at \(stamp(page.recordedAt)).")
        }
        let copy = AdviceLanguage.player
        let journal = copy.tools(scope.role == nil ? "the personal journal" : "this planet’s journal")
        var display = [copy.tools(existed ? "Already saved in %@ on this device." : "Saved in %@ on this device.", journal),
                       copy.tools("%@ · Saved on %@", playerLabel(page), copy.stamp(page.recordedAt))]
        if !page.playerText.isEmpty { display.append(copy.tools("Your words: %@", page.playerText)) }
        if !page.agentNote.isEmpty { display.append(copy.tools("Sprout’s note: %@", page.agentNote)) }
        if canUndo && savedHere {
            display.append(copy.tools("Ask me to take back this save in this conversation while the page is unchanged."))
        } else if canUndo {
            display.append(copy.tools("To remove this page, open it in your journal. Removing it is permanent."))
        }
        return (lines.joined(separator: "\n"), savedHere ? page : nil, display.joined(separator: "\n"))
    }

    private static func amend(_ arguments: [String: Value], in scope: PlayGoalScope, memories: MemoryBook) async throws -> (String, String) {
        let id = try pageID(arguments, allowing: ["player_correction"])
        let words = try text(arguments, "player_correction").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw MCPError.invalidParams("Give the player's correction in their own words.") }
        guard let page = try await visiblePage(id, in: scope, memories: memories) else {
            throw MCPError.invalidParams("No such page in this journal.")
        }
        let replaced = page.correction
        do {
            _ = try await memories.revise(page, in: scope, correction: words, allowsRecall: true)
        } catch MemoryBook.Problem.changed {
            throw MCPError.invalidParams("The page changed. Search again for the current page before correcting it.")
        }
        var lines = ["Corrected \(label(page)) in \(book(scope)). The original words stay; the correction takes precedence.",
                     "Correction: " + words]
        if let replaced, replaced != words { lines.append("Replaced the earlier correction: " + replaced) }
        let copy = AdviceLanguage.player
        var display = [copy.tools("Corrected %@. The original words stay. Your correction takes precedence.", playerLabel(page)),
                       copy.tools("Correction: %@", words)]
        if let replaced, replaced != words {
            display.append(copy.tools("To change it back, ask me to put back your earlier correction: %@", replaced))
        } else if replaced == nil {
            display.append(copy.tools("If it needs another correction, tell me what the page should say."))
        }
        return (lines.joined(separator: "\n"), display.joined(separator: "\n"))
    }

    private static func remove(_ arguments: [String: Value], in scope: PlayGoalScope, memories: MemoryBook,
                               receipts: JournalPageReceipts) async throws -> (String, String) {
        let id = try pageID(arguments, allowing: [])
        guard let page = try await visiblePage(id, in: scope, memories: memories) else {
            return ("No such page in this journal that I can change, so nothing was removed.",
                    AdviceLanguage.player.tools("I couldn’t find a page I can remove. Nothing was removed."))
        }
        do {
            try await memories.forget(page, in: scope)
        } catch MemoryBook.Problem.changed {
            throw MCPError.invalidParams("The page changed. Search again for the current page before forgetting it.")
        }
        await receipts.takeBack(id)
        let pictures = page.pictures.isEmpty ? "" : " and its \(page.pictures.count) picture\(page.pictures.count == 1 ? "" : "s")"
        let copy = AdviceLanguage.player
        let text = ["Removed \(label(page)) (\(page.date.ISO8601Format()))\(pictures) from \(book(scope)).",
                    "This cannot be undone. Earlier conversations, other pages and exported copies are separate."].joined(separator: "\n")
        var display = copy.tools("Removed %@ (%@) from your journal.", playerLabel(page), copy.stamp(page.date))
        if !page.pictures.isEmpty {
            display += " " + copy.tools("Pictures removed with the page: %@.", copy.number(page.pictures.count))
        }
        display += "\n" + copy.tools("Removal is permanent. Earlier conversations, other pages and exported copies are separate.")
        return (text, display)
    }

    private static func takeBack(_ arguments: [String: Value], in scope: PlayGoalScope, memories: MemoryBook,
                                 receipts: JournalPageReceipts) async throws -> (String, String) {
        let id = try pageID(arguments, allowing: ["expected_saved_at"])
        guard case .string(let raw) = arguments["expected_saved_at"], let expected = PlanetReading.instant(raw) else {
            throw MCPError.invalidParams("Give the saved time from the save receipt.")
        }
        let refusal = "This page can’t be taken back here. Only an unchanged page saved in this conversation can be. Do not use forget_journal_page unless the player asks to forget that page itself."
        let copy = AdviceLanguage.player
        let displayRefusal = copy.tools("I can only take back an unchanged page saved in this conversation. Check the journal for the current page.")
        guard let savedAt = await receipts.savedAt(id), abs(savedAt.timeIntervalSince(expected)) < 0.01,
              let page = try await visiblePage(id, in: scope, memories: memories),
              abs(page.recordedAt.timeIntervalSince(savedAt)) < 0.01, page.correction == nil,
              page.pictures.isEmpty else { return (refusal, displayRefusal) }
        do {
            try await memories.forget(page, in: scope)
        } catch MemoryBook.Problem.changed {
            return (refusal, displayRefusal)
        }
        await receipts.takeBack(id)
        return ("Took back \(label(page)) from \(book(scope)). It will not be saved again in this conversation.",
                copy.tools("Took back %@. To save it again, ask me for a new page.", playerLabel(page)))
    }

    private static func playerLabel(_ page: MemoryPage) -> String {
        page.title.isEmpty ? AdviceLanguage.player.tools("Untitled page") : "“\(page.title)”"
    }
}
