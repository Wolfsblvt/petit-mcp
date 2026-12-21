import Foundation

/// A named entry reported by the player. Never infer one from a Planet Card counter.
public struct CollectionNote: Codable, Equatable, Identifiable, Sendable {
    public enum Category: String, Codable, CaseIterable, Sendable {
        case creatures, plants, dishes, furniture, clothing, miscellaneous
    }
    public enum State: String, Codable, CaseIterable, Sendable { case wanted, discovered }

    public let category: Category
    public let name: String
    public let state: State
    public let note: String
    public let reportedAt: Date
    public let screenshotCapturedAt: Date?
    public var id: String { category.rawValue + "/" + name.lowercased() }

    public init(category: Category, name: String, state: State, note: String, reportedAt: Date,
                screenshotCapturedAt: Date? = nil) {
        self.category = category
        self.name = name
        self.state = state
        self.note = note
        self.reportedAt = reportedAt
        self.screenshotCapturedAt = screenshotCapturedAt
    }

    /// Use the same literal text search for the notes screen and the local assistant.
    public func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) ||
            note.localizedCaseInsensitiveContains(query) || category.rawValue.localizedCaseInsensitiveContains(query)
    }

    public var description: String {
        let detail = note.isEmpty ? "" : "\n" + note
        let capture = screenshotCapturedAt.map { " · Screenshot captured " + $0.ISO8601Format() } ?? ""
        return "\(name) · \(category.rawValue.capitalized) · \(state.rawValue) · \(reportedAt.ISO8601Format())" + capture + detail
    }

    public var wantedAdvice: String {
        let hint = note.isEmpty ? "" : "\nYour note: " + note
        return "Look for \(name) · \(category.rawValue.capitalized). From your wanted list. Time needed is unknown." + hint
    }
}

/// Filters shared by a journal answer and its editable list. Paging belongs only to the answer.
public struct CollectionSearch: Hashable, Sendable {
    public var query: String
    public var state: CollectionNote.State?
    public var category: CollectionNote.Category?
    public var after: Date?

    public init(query: String = "", state: CollectionNote.State? = nil,
                category: CollectionNote.Category? = nil, after: Date? = nil) {
        self.query = query
        self.state = state
        self.category = category
        self.after = after
    }

    public func matches(in notes: [CollectionNote]) -> [CollectionNote] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.reported(after: after).filter {
            (state == nil || state == $0.state) && (category == nil || category == $0.category) && $0.matches(phrase)
        }
    }
}

/// A player's reviewed lines for one category. Preserve the first spelling and the player's order.
public struct CollectionPage: Sendable {
    public let category: CollectionNote.Category
    public let names: [String]
    public let existing: [CollectionNote]

    public init(text: String, category: CollectionNote.Category, entries: [CollectionNote]) {
        self.category = category
        var seen = Set<String>()
        var additions: [String] = []
        var kept: [CollectionNote] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.lowercased()
            guard !name.isEmpty, seen.insert(key).inserted else { continue }
            if let entry = entries.first(where: { $0.category == category && $0.name.lowercased() == key }) {
                kept.append(entry)
            } else {
                additions.append(name)
            }
        }
        names = additions
        existing = kept
    }
}

extension Array where Element == CollectionNote {
    /// Each row is the player's latest report, including changes to the written clue.
    public func reported(after date: Date?) -> [CollectionNote] {
        guard let date else { return self }
        return filter { $0.reportedAt > date }
    }
}

extension PlayGoals {
    /// Keep the player's clue on the phone and apply it before ranking stops and later catch windows.
    public func wantedCreatures(matching phrase: String) -> [CollectionNote] {
        let query = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return collectionNotes.filter { $0.category == .creatures && $0.state == .wanted && $0.matches(query) }
    }

    public func collectionEntry(named name: String, category: CollectionNote.Category) -> CollectionNote? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return collectionNotes.first { $0.category == category && $0.name.lowercased() == key }
    }

    /// Prefer a named target in the suggested category, then the player's most recent other want.
    public func nextWanted(for focus: CollectionVisit?) -> CollectionNote? {
        let wanted = collectionNotes.filter { $0.state == .wanted }
        return wanted.first(where: { $0.category.rawValue == focus?.category }) ?? wanted.first
    }
}
