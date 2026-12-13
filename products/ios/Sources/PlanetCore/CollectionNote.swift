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
    public var id: String { category.rawValue + "/" + name.lowercased() }

    public var description: String {
        let detail = note.isEmpty ? "" : "\n" + note
        return "\(name) · \(category.rawValue.capitalized) · \(state.rawValue) · \(reportedAt.ISO8601Format())" + detail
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
    public func collectionEntry(named name: String, category: CollectionNote.Category) -> CollectionNote? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return collectionNotes.first { $0.category == category && $0.name.lowercased() == key }
    }

    /// Prefer a named target in the suggested category, then the player's most recent other want.
    public func collectionSuggestion(for focus: CollectionVisit?) -> String? {
        let wanted = collectionNotes.filter { $0.state == .wanted }
        guard let next = wanted.first(where: { $0.category.rawValue == focus?.category }) ?? wanted.first else { return nil }
        let hint = next.note.isEmpty ? "" : "\nYour note: " + next.note
        return "Look for \(next.name) · \(next.category.rawValue.capitalized). From your wanted list. Time needed is unknown." + hint
    }
}
