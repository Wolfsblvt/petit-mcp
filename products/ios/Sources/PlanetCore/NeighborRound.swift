import Foundation

/// A report the player made in a particular planet journal.
public struct ReportedVisit: Codable, Equatable, Sendable {
    public let name: String
    public let reportedAt: Date
    /// The player's own words about this visit. Absent in older plans.
    public internal(set) var note: String? = nil

    /// A day-only report uses the start of its local day for ordering, never as an observed time.
    public internal(set) var day: NeighborReportTime? = nil
    public var dateLabel: String { day?.description ?? reportedAt.ISO8601Format() }
    public func dateLabel(copy: AdviceLanguage) -> String { day?.label(copy: copy) ?? copy.stamp(reportedAt) }
    /// The same report for a screen, in the player's own date format.
    public var displayDate: String {
        reportedAt.formatted(date: .abbreviated, time: day == nil ? .shortened : .omitted)
    }

    public static let noteLimit = 1500

    public static func nameKey(_ name: String) -> String {
        name.folding(options: .caseInsensitive, locale: nil)
    }

    /// Trim the player's words. Empty text means no note; nil means the text is too long to keep.
    static func normalizedNote(_ text: String) -> String?? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= noteLimit else { return nil }
        return .some(trimmed.isEmpty ? nil : trimmed)
    }

    var validNote: Bool {
        guard day == nil || day?.dayBounds?.start == reportedAt else { return false }
        return note.map { !$0.isEmpty && $0.count <= Self.noteLimit && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? true
    }
}

/// Plans from the latest observed roster, even when a newer reading contains only counters.
public struct NeighborRound: Sendable {
    public struct Stop: Identifiable, Sendable {
        public let name: String
        public let lastReport: Date?
        public let lastVisit: ReportedVisit?
        public let visitedToday: Bool
        /// The latest visit report that carries the player's note, which may be older than the last visit.
        public let lastNote: ReportedVisit?
        public let requestGoals: [PlayGoal]
        public var id: String { name }
        fileprivate let gifts: [PlayGoal]
        fileprivate var giftGoal: PlayGoal? { gifts.count == 1 ? gifts.first : nil }

        /// Community gift clues are useful for an unvisited stop with no gift plan yet.
        public var giftClues: NeighborGuide.Hints? {
            guard !visitedToday, gifts.isEmpty else { return nil }
            return NeighborGuide.giftHints(for: name)
        }

        public var giftNote: String? { giftNote(names: .init()) }

        public func giftNote(names: GameNames, copy: AdviceLanguage = .tool) -> String? {
            if gifts.count > 1 { return copy.core("Several open gift goals match this name. Check your plan before packing.") }
            guard let gift = giftGoal?.giftVisit else { return nil }
            let item = copy.usesLocalizedProse ? names.playerName(gift.giftID, fallback: gift.giftName)
                : names.name(gift.giftID, fallback: gift.giftName)
            return visitedToday ? copy.core("Open gift goal · %@. A visit doesn’t confirm delivery.", item)
                : copy.core("Planned gift · %@ · %@", item, gift.reaction.label(copy: copy))
        }
    }

    public let card: PlanetReading
    public let stops: [Stop]
    public var next: Stop? { stops.first { !$0.visitedToday } }
    /// One unambiguous gift per remaining stop, in the order of the round.
    public var remainingGiftIDs: [UUID] {
        stops.compactMap { $0.visitedToday ? nil : $0.giftGoal?.id }
    }

    /// A gift round uses actual gifts. The ordinary visit round still uses visit marks.
    public func remainingGiftIDs(in plan: PlayGoals, since cutoff: Date) -> [UUID] {
        stops.compactMap { plan.giftTiming(for: $0.name, since: cutoff) == .recorded ? nil : $0.giftGoal?.id }
    }

    public var advice: String { advice(names: .init()) }

    public func advice(names: GameNames, copy: AdviceLanguage = .tool) -> String {
        guard let next else {
            return stops.isEmpty ? copy.core("This roster had no displayed Neighbor names.") :
                copy.core("You’ve recorded a visit today for every named Neighbor on this card.")
        }
        return advice(for: next, names: names, copy: copy)
    }

    /// Gift visits already follow the plan’s time budget and skips. Don’t suggest them again as extras.
    public var additionalStop: Stop? {
        stops.first { !$0.visitedToday && $0.gifts.isEmpty && $0.requestGoals.isEmpty }
    }

    public var additionalVisit: String? { additionalVisit(names: .init()) }

    public func additionalVisit(names: GameNames, copy: AdviceLanguage = .tool) -> String? {
        additionalStop.map { advice(for: $0, names: names, copy: copy) }
    }

    /// Only tie a report to the goal when one open gift matches the displayed name.
    public func visitedToday(forGiftGoal id: UUID) -> Bool {
        stops.contains { $0.visitedToday && $0.giftGoal?.id == id }
    }

    private func advice(for next: Stop, names: GameNames, copy: AdviceLanguage) -> String {
        let reason = next.lastVisit.map { copy.core("Your last recorded visit was %@.", $0.dateLabel(copy: copy)) }
            ?? copy.core("Your journal has no visit recorded for them.")
        let favor = card.roster?.favorLevel(for: next.name).map { copy.core(" Card favor level: %@.", $0) } ?? ""
        let requests = next.requestGoals.isEmpty ? "" : copy.core(" Open requests in your play plan: %@.", copy.names(next.requestGoals.map(names.goal)))
        return copy.core("Look for %@ for a Neighbor visit.%@ %@%@ Source: %@, %@.", (copy.usesLocalizedProse ? names.playerNeighbor(named: next.name) : names.neighbor(named: next.name)), favor, reason, requests, card.source, copy.stamp(card.observedAt))
    }

    public init?(card: PlanetReading?, reports: [ReportedVisit], goals: [PlayGoal] = [],
                 now: Date = .now, calendar: Calendar = .current, lowestFavorFirst: Bool = false) {
        guard let card, let roster = card.roster else { return nil }
        self.card = card
        stops = Self.orderedStops(roster, reports: reports, goals: goals, now: now, calendar: calendar,
                                  lowestFavorFirst: lowestFavorFirst)
    }

    static func orderedStops(_ roster: ResidentRoster, reports: [ReportedVisit], goals: [PlayGoal] = [],
                             now: Date, calendar: Calendar, lowestFavorFirst: Bool = false) -> [Stop] {
        var gifts: [String: [PlayGoal]] = [:]
        var requests: [String: [PlayGoal]] = [:]
        for goal in goals where goal.isOpen {
            if let gift = goal.giftVisit { gifts[ReportedVisit.nameKey(gift.neighborName), default: []].append(goal) }
            if let request = goal.neighborRequest, request.status == .open {
                requests[ReportedVisit.nameKey(request.neighbor), default: []].append(goal)
            }
        }
        var latest: [String: ReportedVisit] = [:]
        var notes: [String: ReportedVisit] = [:]
        for report in reports {
            let key = ReportedVisit.nameKey(report.name)
            if report.reportedAt >= latest[key]?.reportedAt ?? .distantPast { latest[key] = report }
            if report.note != nil, report.reportedAt >= notes[key]?.reportedAt ?? .distantPast { notes[key] = report }
        }
        return roster.names.map { name in
            let key = ReportedVisit.nameKey(name)
            let date = latest[key]?.reportedAt
            return Stop(name: name, lastReport: date, lastVisit: latest[key], visitedToday: date.map { calendar.isDate($0, inSameDayAs: now) } ?? false,
                        lastNote: notes[key], requestGoals: requests[key] ?? [], gifts: gifts[key] ?? [])
        }.sorted { lhs, rhs in
            if lhs.visitedToday != rhs.visitedToday { return !lhs.visitedToday }
            if lowestFavorFirst && !lhs.visitedToday {
                switch (roster.favorLevel(for: lhs.name), roster.favorLevel(for: rhs.name)) {
                case let (.some(a), .some(b)) where a != b: return a < b
                case (.some, nil): return true
                case (nil, .some): return false
                default: break
                }
            }
            if lhs.lastReport != rhs.lastReport { return (lhs.lastReport ?? .distantPast) < (rhs.lastReport ?? .distantPast) }
            return lhs.name.caseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
