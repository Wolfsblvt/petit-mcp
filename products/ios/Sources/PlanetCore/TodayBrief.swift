import Foundation

/// A date-ordered reading of the event table, shared with the returning-player answer.
struct GameEventVisit: Sendable {
    typealias Event = CatalogueReader.EventWindow

    var ended: [Event] = []
    var ending: [Event] = []
    var running: [Event] = []
    var open: [Event] = []
    var starting: [Event] = []

    init(_ windows: [(event: Event, start: Date, end: Date?)], today: String, week: Date, now: Date,
         useExactClock: Bool = true) {
        for (event, start, end) in windows {
            if let end = event.end, Self.hasEnded(end, today: today, now: now, useExactClock: useExactClock) {
                ended.append(event)
            } else if event.upcoming(on: today, at: useExactClock ? now : nil) {
                if start < week { starting.append(event) }
            } else {
                addOpen(event, end: end, week: week)
            }
        }
        func endOrder(_ left: Event, _ right: Event) -> Bool {
            func cutoff(_ event: Event) -> Date {
                guard let end = event.end else { return .distantFuture }
                return PlanetReading.instant(end) ?? NeighborGuide.BirthdayCalendar.gameDate(end) ?? .distantFuture
            }
            return (cutoff(left), left.id) < (cutoff(right), right.id)
        }
        ended.sort { endOrder($1, $0) }
        ending.sort(by: endOrder)
        running.sort(by: endOrder)
        starting.sort { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    private static func hasEnded(_ published: String, today: String, now: Date, useExactClock: Bool) -> Bool {
        if useExactClock, let instant = PlanetReading.instant(published) { return instant <= now }
        // A date-only ending may still be open on the printed day.
        return String(published.prefix(10)) < today
    }

    private mutating func addOpen(_ event: Event, end: Date?, week: Date) {
        if let end {
            if end < week { ending.append(event) }
            else { running.append(event) }
        } else {
            open.append(event)
        }
    }

    func ended(since day: String) -> [Event] {
        ended.filter { $0.end.map { String($0.prefix(10)) >= day } == true }
    }
}

/// A small public brief for Today and the local plan answer. Its inputs contain no journal or account data.
public struct TodayBrief: Sendable {
    public struct Row: Identifiable, Sendable {
        public enum Destination: Sendable {
            case events(day: String, eventID: String?)
            case birthdays(name: String)
            case catches(season: CreatureGuide.Season)
        }

        public let id: String
        public let title: String
        public let detail: String?
        public let destination: Destination

        public var line: String { [title, detail].compactMap { $0 }.joined(separator: " · ") }
        /// The same words for a card, which shows the detail below its title.
        public var lines: String { [title, detail].compactMap { $0 }.joined(separator: "\n") }
    }

    private enum EventState { case ending, starting, ended, open }
    private typealias EventDates = (event: CatalogueReader.EventWindow, start: Date, end: Date?)

    private let events: GameEventVisit?
    private let windows: [EventDates]
    private let week: Date
    private let birthdays: [ReminderOccasion]
    private let leaving: (season: CreatureGuide.Season, end: String, name: String)?
    private let today: String
    private let language: GameLanguage
    private let partial: Bool
    private let offline: Bool

    /// Fetch fixed public tables concurrently. Dates and the comparison with the player's visit stay here.
    public static func load(using reader: CatalogueReader = .shared, language: GameLanguage = .selected,
                            at now: Date = .now, eventsReady: (@MainActor @Sendable (TodayBrief) -> Void)? = nil) async -> Self {
        let today = ReminderOccasion.dayText(now)
        let week = Calendar(identifier: .gregorian).date(byAdding: .day, value: 7, to: now) ?? now
        let weekDay = ReminderOccasion.dayText(week)
        async let eventReading = reading { try await reader.eventReading(language: language.rawValue) }
        async let birthdayReading = reading { try await NeighborGuide(reader: reader).birthdayReading(language: language.rawValue) }
        async let catches = reading { try await leavingThisSeason(using: reader, at: now, language: language) }
        let eventSource = await eventReading
        let event = eventSource.value
        let eventWeek = NeighborGuide.BirthdayCalendar.gameDate(weekDay) ?? week
        let events = event.map { GameEventVisit($0.windows, today: today, week: eventWeek, now: now) }
        // A dated event already leads the final brief. Let it arrive before the longer creature read.
        if let eventsReady, let events, !events.ending.isEmpty || !events.starting.isEmpty {
            await eventsReady(Self(events: events, windows: event?.windows ?? [], week: eventWeek, birthdays: [], leaving: nil,
                                   today: today, language: language, partial: event?.savedAt != nil, offline: false))
        }
        let (birthdaySource, catchSource) = await (birthdayReading, catches)
        let (birthday, catchReading) = (birthdaySource.value, catchSource.value)
        let upcomingBirthdays = birthday?.calendar.reminderOccasions(from: now).filter { $0.publishedDay < weekDay } ?? []
        let partial = event == nil || birthday == nil || catchReading == nil
            || event?.savedAt != nil || birthday?.savedAt != nil || catchReading?.saved == true
        return Self(events: events, windows: event?.windows ?? [], week: eventWeek, birthdays: upcomingBirthdays,
                    leaving: catchReading?.catchToTry, today: today, language: language, partial: partial,
                    offline: eventSource.offline || birthdaySource.offline || catchSource.offline)
    }

    /// The next published time at which an event opens or closes. Endings without a clock wait for the new day.
    public func nextEventChange(after now: Date) -> Date? {
        let times: [String] = windows.map { $0.event.start } + windows.compactMap { $0.event.end }
        return times.compactMap { PlanetReading.instant($0) }.filter { $0 > now }.min()
    }

    /// Sort the same published events again for a later moment of this day, without another request.
    public func reading(at now: Date) -> Self {
        Self(events: events.map { _ in GameEventVisit(windows, today: today, week: week, now: now) }, windows: windows, week: week,
             birthdays: birthdays, leaving: leaving, today: today, language: language, partial: partial, offline: offline)
    }

    private static func reading<Value: Sendable>(_ read: @Sendable () async throws -> Value) async
        -> (value: Value?, offline: Bool) {
        do {
            return (try await read(), false)
        } catch {
            return (nil, (error as? URLError)?.code == .notConnectedToInternet)
        }
    }

    private static func leavingThisSeason(using reader: CatalogueReader, at now: Date, language: GameLanguage) async throws
        -> (catchToTry: (season: CreatureGuide.Season, end: String, name: String)?, saved: Bool) {
        let today = ReminderOccasion.dayText(now, timeZone: .gmt)
        let reading = try await reader.calendarReading(starting: today, windows: 8)
        guard let window = reading.calendar.seasonWindow(at: now),
              let word = window.season?.lowercased(),
              let season = CreatureGuide.Season(rawValue: word == "fall" ? "autumn" : word) else {
            return (nil, reading.savedAt != nil)
        }
        let table = try await CatchGuide.loadTable(using: reader, language: language.rawValue)
        let leaving = CatchGuide.leaving(after: season, rows: table.rows, language: language).values.flatMap { $0 }.sorted()
        return (leaving.first.map { (season, window.end, $0) }, reading.savedAt != nil || table.date != nil)
    }

    /// Keep a usable first step even when no public table is readable.
    public func rows(copy: AdviceLanguage = .player) -> [Row] {
        var rows: [Row] = []
        if let event = events?.ending.first { rows.append(eventRow(event, state: .ending, copy: copy)) }
        if let event = events?.starting.first { rows.append(eventRow(event, state: .starting, copy: copy)) }
        if let birthday = birthdays.first {
            let title = birthday.publishedDay == today ? copy.core("Today is %@’s birthday", birthday.title)
                : copy.core("%@’s birthday is %@", birthday.title, date(birthday.publishedDay, copy: copy))
            rows.append(Row(id: "birthday", title: title, detail: nil, destination: .birthdays(name: birthday.title)))
        }
        if let leaving {
            rows.append(Row(id: "catch", title: copy.core("Try for %@ before the season changes", leaving.name),
                            detail: copy.core("The season ends %@. Check catch conditions in game.", date(leaving.end, copy: copy)),
                            destination: .catches(season: leaving.season)))
        }
        if rows.isEmpty {
            if let event = events?.running.first ?? events?.open.first {
                rows.append(eventRow(event, state: .open, copy: copy))
            } else {
                rows.append(Row(id: "event-center", title: copy.core("Check the Event Center in game"),
                                detail: copy.core("See which events and rewards are open to you."),
                                destination: .events(day: today, eventID: nil)))
            }
        }
        return rows
    }

    /// A dated recap keeps the first in-game step alongside what ended and what can still be checked.
    public func returning(since: Date, copy: AdviceLanguage = .player) -> (first: Row, ended: [Row], open: [Row], readEvents: Bool) {
        let running = events.map { $0.ending + $0.running + $0.open } ?? []
        let ended = events?.ended(since: ReminderOccasion.dayText(since)) ?? []
        let first = running.first.map { event -> Row in
            let destination = Row.Destination.events(day: today, eventID: event.id)
            return Row(id: "return-first",
                       title: copy.core("Check %@ in the Event Center first", eventName(event, copy: copy)),
                       detail: copy.core("Look for rewards you can still claim."), destination: destination)
        } ?? Row(id: "return-first", title: copy.core("Check the Event Center in game"),
                 detail: copy.core("See which events and rewards are open to you."), destination: .events(day: today, eventID: nil))
        return (first, ended.map { eventRow($0, state: .ended, copy: copy) },
                running.map { eventRow($0, state: .open, copy: copy) }, events != nil)
    }

    /// Word the same dated rows for the local journal answer.
    public func returningText(since: Date, copy: AdviceLanguage = .player) -> String {
        let recap = returning(since: since, copy: copy)
        var sections = [recap.first.line]
        if recap.readEvents {
            sections.append(([copy.core("Ended while you were away")] + (recap.ended.isEmpty
                ? [copy.core("No endings listed since that day.")] : recap.ended.map(\.line))).joined(separator: "\n"))
            sections.append(([copy.core("Still open")] + (recap.open.isEmpty
                ? [copy.core("No open events listed.")] : recap.open.map(\.line))).joined(separator: "\n"))
        }
        if let status = status(copy: copy) { sections.append(status) }
        return sections.joined(separator: "\n\n")
    }

    /// One status line covers missing and saved public readings; the available rows remain usable.
    public func status(copy: AdviceLanguage = .player) -> String? {
        if offline { return copy.core("You’re offline. You can still use what’s saved on this phone.") }
        return partial ? copy.core("Some game updates are unavailable. Check dates in game.") : nil
    }

    private func eventName(_ event: CatalogueReader.EventWindow, copy: AdviceLanguage) -> String {
        copy.isTool ? event.title(in: language.rawValue) : event.playerTitle(in: language)
    }

    private func eventRow(_ event: CatalogueReader.EventWindow, state: EventState, copy: AdviceLanguage) -> Row {
        let title = eventName(event, copy: copy)
        let detail: String
        switch state {
        case .starting: detail = copy.core("Starts %@.", date(event.start, copy: copy))
        case .ended: detail = copy.core("Ended %@.", date(event.end ?? event.start, copy: copy))
        case .ending, .open:
            detail = event.end.map { copy.core("Ends %@.", date($0, copy: copy)) }
                ?? copy.core("Check in game to see if you can still take part.")
        }
        let day = state == .ended ? String((event.end ?? event.start).prefix(10)) : today
        return Row(id: event.id, title: title, detail: detail, destination: .events(day: day, eventID: event.id))
    }

    private func date(_ published: String, copy: AdviceLanguage) -> String {
        if copy.isTool { return published }
        return PlayerLanguage.ownClock(published)
            ?? PlayerLanguage.publishedTime(published, showsYear: published.prefix(4) != today.prefix(4))
    }
}
