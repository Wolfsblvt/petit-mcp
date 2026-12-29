import Foundation

/// A dated, explicit Omni-Gallery mark. Discovery, possession and donation are independent.
public struct MuseumDonation: Codable, Equatable, Identifiable, Sendable {
    public enum Mark: String, Codable, CaseIterable, Sendable { case donated, notDonated = "not_donated" }
    public enum Source: String, Codable, CaseIterable, Sendable { case playerReport = "player_report", screenshot }
    public let uid, server, creatureID, name: String
    public let mark: Mark
    public let source: Source
    public let observedAt: String
    public var id: String { creatureID }
    public var instant: Date? { PlanetReading.instant(observedAt) }

    enum CodingKeys: String, CodingKey {
        case uid, server, name, mark, source
        case creatureID = "creature_id", observedAt = "observed_at"
    }

    public init(role: PlanetReading.Role, creature: CreatureGuide.Creature, mark: Mark, source: Source, at date: Date) {
        uid = role.uid
        server = role.server
        creatureID = creature.id
        name = creature.title
        self.mark = mark
        self.source = source
        observedAt = PlanetReading.exportTimestamp(date)
    }

    public func valid(for role: PlanetReading.Role) -> Bool {
        uid == role.uid && server == role.server &&
            creatureID.range(of: #"^critter\.[0-9]{1,20}$"#, options: .regularExpression) != nil &&
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && instant != nil
    }

    /// The name was saved in the game language of that day. Show today's, and find the entry by either.
    public func title(names: GameNames) -> String { names.playerName(creatureID, fallback: name) }

    public func matches(_ query: String, names: GameNames) -> Bool {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return phrase.isEmpty || creatureID == phrase || names.matches(creatureID, query: phrase)
            || GameNames.finds(phrase, in: [title(names: names), name])
    }

    public var report: String { report(names: .init()) }

    public func report(names: GameNames, copy: AdviceLanguage = .tool) -> String {
        if copy.usesLocalizedProse {
            let item = title(names: names)
            let status = mark == .donated ? copy.core("Donated") : copy.core("Not donated")
            let origin = source == .screenshot ? copy.core("Screenshot") : copy.core("Player report")
            return "\(item) [\(creatureID)] · \(status) · \(origin) · \(instant.map(copy.stamp) ?? observedAt)"
        }
        return "\(names.name(creatureID, fallback: name)) [\(creatureID)] · \(mark == .donated ? "Donated" : "Not donated") · \(source.rawValue) · \(observedAt)"
    }
}

/// Only unique public IDs (or unambiguous exact game names) can identify a donation row.
public extension CreatureGuide.Directory {
    func museumCandidates(_ query: String) -> [CreatureGuide.Creature] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = creatures.filter { $0.id == key }
        return exact.isEmpty ? creatures.filter { $0.matchesName(key) } : exact
    }

    func museumMatch(_ query: String) -> CreatureGuide.Creature? {
        let matches = museumCandidates(query)
        return matches.count == 1 ? matches.first : nil
    }
}

public extension PlayGoals {
    /// Catch targets are explicit undonated marks, and their catch conditions remain public clues.
    func museumOutingNotes(in directory: CreatureGuide.Directory) -> [CollectionNote] {
        museumDonations.compactMap { mark in
            guard mark.mark == .notDonated, let creature = directory.museumMatch(mark.creatureID),
                  let at = mark.instant else { return nil }
            return CollectionNote(category: .creatures, name: creature.title, state: .wanted,
                                  note: "Marked not donated · \(mark.observedAt)", reportedAt: at, portableEntryID: creature.id)
        }
    }
}
