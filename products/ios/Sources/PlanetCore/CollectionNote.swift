import Foundation

/// A named entry reported by the player. Never infer one from a Planet Card counter.
public struct CollectionNote: Codable, Equatable, Identifiable, Sendable {
    public enum Category: String, Codable, CaseIterable, Sendable {
        case creatures, plants, dishes, furniture, clothing, miscellaneous

        func label(copy: AdviceLanguage) -> String {
            switch self {
            case .creatures: copy.core("Creatures")
            case .plants: copy.core("Plants")
            case .dishes: copy.core("Dishes")
            case .furniture: copy.core("Furniture")
            case .clothing: copy.core("Clothing")
            case .miscellaneous: copy.core("Miscellaneous")
            }
        }
    }
    public enum State: String, Codable, CaseIterable, Sendable { case wanted, discovered }

    public let category: Category
    public let name: String
    public let state: State
    public let note: String
    public let reportedAt: Date
    public let screenshotCapturedAt: Date?
    /// An imported collection row keeps its original portable identity.
    public let portableEntryID: String?
    /// A local clue can keep its portable identity even when a catalogue match is found later.
    public let matchedID: String?
    public var catalogueID: String? { matchedID ?? portableEntryID }
    /// A local identity only says the player used their own words. It never contradicts a later match.
    var linkedID: String? { catalogueID.flatMap { $0.hasPrefix("local.") ? nil : $0 } }
    public var id: String { category.rawValue + "/" + name.lowercased() }

    public init(category: Category, name: String, state: State, note: String, reportedAt: Date,
                screenshotCapturedAt: Date? = nil, portableEntryID: String? = nil, matchedID: String? = nil) {
        self.category = category
        self.name = name
        self.state = state
        self.note = note
        self.reportedAt = reportedAt
        self.screenshotCapturedAt = screenshotCapturedAt
        self.portableEntryID = portableEntryID
        self.matchedID = matchedID
    }

    /// Add a catalogue link while an entry that already has a portable identity keeps it.
    static func link(_ previous: CollectionNote?, to id: String?) -> (portable: String?, matched: String?) {
        guard let id else { return (previous?.portableEntryID, previous?.matchedID) }
        let portable = previous?.portableEntryID ?? id
        return (portable, portable == id ? nil : id)
    }

    /// Use the same literal text search for the notes screen and the local assistant.
    public func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) ||
            note.localizedCaseInsensitiveContains(query) || category.rawValue.localizedCaseInsensitiveContains(query)
    }

    public var description: String { description(names: .init()) }

    public func description(names: GameNames, copy: AdviceLanguage = .tool) -> String {
        let detail = note.isEmpty ? "" : "\n" + note
        let capture = screenshotCapturedAt.map { copy.core(" · Screenshot captured %@", copy.stamp($0)) } ?? ""
        let identity = catalogueID.map { " [\($0)]" } ?? ""
        let title = copy.usesLocalizedProse && linkedID != nil ? names.playerName(linkedID, fallback: name) : names.note(self)
        let group = copy.usesLocalizedProse ? category.label(copy: copy) : category.rawValue.capitalized
        let status = state == .wanted ? copy.core("wanted") : copy.core("discovered")
        return "\(title) · \(group) · \(status) · \(copy.stamp(reportedAt))" + identity + capture + detail
    }

    public var wantedAdvice: String { wantedAdvice(names: .init()) }

    public func wantedAdvice(names: GameNames, copy: AdviceLanguage = .tool) -> String {
        if copy == .player {
            let title = linkedID.map { names.playerName($0, fallback: name) } ?? name
            let hint = note.isEmpty ? "" : "\n" + copy.core("Your note: %@", note)
            return copy.core("Look for %@ · %@. From your wanted list. Time needed is unknown.",
                             title, CollectionVisit.playerCategory(category.rawValue)) + hint
        }
        let hint = note.isEmpty ? "" : "\nYour note: " + note
        return "Look for \(names.note(self)) · \(category.rawValue.capitalized). From your wanted list. Time needed is unknown." + hint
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

    public func matches(in notes: [CollectionNote], names: GameNames = .init()) -> [CollectionNote] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.reported(after: after).filter {
            (state == nil || state == $0.state) && (category == nil || category == $0.category)
                && ($0.matches(phrase) || names.matches($0.catalogueID, query: phrase)
                    // The category as the player reads it.
                    || $0.category.label(copy: .player).localizedStandardContains(phrase))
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
    /// Collection intentions do not override a learned mark. A lock and a discovery
    /// recorded at the same instant are contradictory evidence.
    public enum RecipeKnowledge: String, Sendable {
        case learned, locked, conflicting, wanted, unrecorded, pending

        func label(copy: AdviceLanguage) -> String { copy.core(rawValue) }
    }

    public static func recipeKnowledge(_ observation: RecipeBookEntry?, legacy: CollectionNote?, at now: Date = .now) -> RecipeKnowledge {
        let markedAt = observation?.instant
        let discoveredAt = legacy.map { $0.screenshotCapturedAt ?? $0.reportedAt }
        let laterMark = markedAt.map { $0 > now } == true
        let laterNote = discoveredAt.map { $0 > now } == true
        let discovered = legacy?.state == .discovered && !laterNote
        guard let observation, !laterMark else {
            if discovered { return .learned }
            if laterMark || laterNote { return .pending }
            return legacy == nil ? .unrecorded : .wanted
        }
        if observation.mark == .learned { return .learned }
        guard discovered, let markedAt, let discoveredAt else { return .locked }
        if markedAt == discoveredAt { return .conflicting }
        return markedAt < discoveredAt ? .learned : .locked
    }

    /// Keep a later mark visible even when the learned-only list omits the dish.
    public func recipeTimeWarning(at now: Date, copy: AdviceLanguage = .tool) -> String? {
        let marks = recipeBookEntries.compactMap { entry -> String? in
            guard let date = entry.instant, date > now else { return nil }
            return "\(entry.name) · \(entry.observedAt)"
        }
        let notes = collectionNotes.compactMap { note -> String? in
            let date = note.screenshotCapturedAt ?? note.reportedAt
            guard note.category == .dishes, date > now else { return nil }
            return "\(note.name) · \(PlanetReading.exportTimestamp(date))"
        }
        guard !marks.isEmpty || !notes.isEmpty else { return nil }
        return copy.core("Check recipe observations dated after this plan: %@.", copy.names(marks + notes))
    }

    /// Keep the player's clue on the phone and apply it before ranking stops and later catch windows.
    public func wantedCreatures(matching phrase: String, names: GameNames = .init()) -> [CollectionNote] {
        let query = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return recentWants.filter { $0.category == .creatures && ($0.matches(query) || names.matches($0.catalogueID, query: query)) }
    }

    private var recentWants: [CollectionNote] {
        // Swift's stable sort keeps the player's existing order when reports share an instant.
        collectionNotes.filter { $0.state == .wanted }.sorted { $0.reportedAt > $1.reportedAt }
    }

    public func collectionEntry(named name: String, category: CollectionNote.Category) -> CollectionNote? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return collectionNotes.first { $0.category == category && $0.name.lowercased() == key }
    }

    /// Portable canonical recipe IDs win over name-only legacy evidence.
    public func recipeCollectionEntry(named name: String, recipeID: String?, uniqueName: Bool = false) -> CollectionNote? {
        if let recipeID, let exact = collectionNotes.first(where: { $0.category == .dishes && $0.catalogueID == recipeID }) {
            return exact
        }
        guard uniqueName, let legacy = collectionEntry(named: name, category: .dishes),
              legacy.catalogueID?.hasPrefix("recipe.") != true else { return nil }
        return legacy
    }

    /// Prefer a named target in the suggested category, then the player's most recent other want.
    public func nextWanted(for focus: CollectionVisit?) -> CollectionNote? {
        let wanted = recentWants
        return wanted.first(where: { $0.category.rawValue == focus?.category }) ?? wanted.first
    }
}
