import Foundation

/// The game day, local clock, and several independent opportunities in one visit.
public struct BeforeResetGuide: Sendable {
    public enum Server: String, CaseIterable, Sendable {
        case america, europe, asia, twHKMO = "tw_hk_mo", heartOfLuca = "heart_of_luca"

        /// Translate the provider's region code wherever a comparison uses the planet's game clock.
        public init?(region: String) {
            switch region {
            case "os_usa": self = .america
            case "os_euro": self = .europe
            case "os_asia": self = .asia
            case "os_cht": self = .twHKMO
            default: self.init(rawValue: region)
            }
        }

        public var displayName: String {
            switch self {
            case .america: "America"
            case .europe: "Europe"
            case .asia: "Asia"
            case .twHKMO: "TW / HK / MO"
            case .heartOfLuca: "Heart of Luca"
            }
        }

        /// The server as the game writes it, in the player's language.
        public func title(copy: AdviceLanguage = .player) -> String {
            if copy.isTool { return displayName }
            return switch self {
            case .america: copy.core("America")
            case .europe: copy.core("Europe")
            case .asia: copy.core("Asia")
            case .twHKMO: copy.core("TW, HK, MO")
            case .heartOfLuca: displayName
            }
        }

        var zone: TimeZone {
            let hours = switch self {
            case .america: -5
            case .europe: 1
            case .asia, .twHKMO, .heartOfLuca: 8
            }
            return TimeZone(secondsFromGMT: hours * 3600)!
        }
    }

    /// The hour on one game server, and until when the creatures listed for it stay.
    ///
    /// Creatures change at 06:00 and 18:00. The public listing doesn't say which side those two hours belong to.
    public struct Clock: Hashable, Sendable {
        private static let changes = [6, 18]
        public let server: Server
        public let hour: Int
        public let now: Date
        public let holdsUntil: Date

        public init(_ server: Server, at now: Date = .now) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = server.zone
            let hour = calendar.component(.hour, from: now)
            let next = Self.changes.contains(hour) ? hour + 1 : Self.changes.first { hour < $0 } ?? Self.changes[0] + 24
            self.server = server
            self.hour = hour
            self.now = now
            holdsUntil = calendar.startOfDay(for: now).addingTimeInterval(TimeInterval(next * 3600))
        }

        public func line(copy: AdviceLanguage) -> String {
            let time = BeforeResetGuide.formatter("HH:mm", zone: server.zone)
            let (current, end) = (time.string(from: now), time.string(from: holdsUntil))
            return Self.changes.contains(hour)
                ? copy.core("It’s %@ on the %@ server. Creatures change during this hour, so check in game.", current, server.title(copy: copy))
                : copy.core("It’s %@ on the %@ server. The creatures change at %@.", current, server.title(copy: copy), end)
        }
    }

    public struct Action: Sendable {
        public let text: String
        public let deadline: Date?
        fileprivate let needsCheck: Bool
        fileprivate let explainsDailyReset: Bool
        fileprivate let cardTitle: String?

        public init(_ text: String, by deadline: Date?, needsCheck: Bool = false, explainsDailyReset: Bool = false,
                    cardTitle: String? = nil) {
            self.text = text
            self.deadline = deadline
            self.needsCheck = needsCheck
            self.explainsDailyReset = explainsDailyReset
            self.cardTitle = cardTitle
        }
    }

    private static let day: TimeInterval = 86_400
    private static let priceHours = [12, 20]
    public static let resetSource = "https://miracleparade.com/guides/daily-reset-time"
    public static let snowSource = "https://tooltip.gg/petit-planet/guides/snowman/"
    public static let cleanupSource = "https://allthings.how/petit-planet-snowman/"
    public let now: Date
    public let server: Server?
    public let localZone: TimeZone
    public let reset: Date?
    public let nextListedPriceUpdate: Date?
    public let usedReportedReset: Bool
    public let language: AdviceLanguage

    public init(now: Date, server: Server?, localZone: TimeZone, reportedReset: Date?, language: AdviceLanguage = .tool) {
        self.now = now
        self.server = server
        self.localZone = localZone
        self.language = language
        let reported = reportedReset.flatMap { now < $0 && $0 <= now.addingTimeInterval(Self.day) ? $0 : nil }
        usedReportedReset = reported != nil
        reset = reported ?? server.map { Self.nextWallTime(after: now, hours: [6], zone: $0.zone) }
        nextListedPriceUpdate = server.map { Self.nextWallTime(after: now, hours: Self.priceHours, zone: $0.zone) }
    }

    /// When today's crop prices give way to new ones, in the player's own time. Servers sharing a clock share an entry.
    public static func priceChanges(server: Server?, at now: Date, localZone: TimeZone = .current) -> String {
        let stamp = formatter("EEE HH:mm", zone: localZone)
        let times = priceSchedule(server: server, at: now)
            .map { "\($0.servers.joined(separator: ", ")) \(stamp.string(from: $0.date))" }.joined(separator: " · ")
        return "Crop prices change at 12:00 and 20:00 server time. Next change in your time: \(times). "
            + "To keep a price, sell before then."
    }

    public static func priceChanges(server: Server?, at now: Date, in copy: PlayerPassage) -> String {
        priceChanges(server: server, at: now, copy: .passage(copy))
    }

    public static func priceChanges(server: Server?, at now: Date, copy: AdviceLanguage) -> String {
        if copy.isTool { return priceChanges(server: server, at: now) }
        let times = priceSchedule(server: server, at: now, copy: copy)
            .map { $0.servers.joined(separator: ", ") + " · " + copy.stamp($0.date) }
        return ([copy.core("Crop prices refresh at 12:00 and 20:00 server time."),
                 copy.core("Next refresh in your local time:")] + times
                + [copy.core("Check the current bid and sell before it refreshes.")]).joined(separator: "\n")
    }

    private static func priceSchedule(server: Server?, at now: Date, copy: AdviceLanguage = .tool) -> [(date: Date, servers: [String])] {
        var next: [(date: Date, servers: [String])] = []
        for choice in server.map({ [$0] }) ?? Server.allCases {
            let date = nextWallTime(after: now, hours: priceHours, zone: choice.zone)
            if let shared = next.firstIndex(where: { $0.date == date }) { next[shared].servers.append(choice.title(copy: copy)) }
            else { next.append((date, [choice.title(copy: copy)])) }
        }
        return next
    }

    public var gameDayStart: Date? { reset?.addingTimeInterval(-Self.day) }

    /// Say where this moment falls in the game day, so an answer never guesses whether today's reset has passed.
    /// The servers word it the same way. Without a known reset there is nothing to say.
    public var inWords: String? {
        guard let reset, let start = gameDayStart else { return nil }
        if language.usesLocalizedProse {
            let minutes = max(0, Int(reset.timeIntervalSince(now)) / 60)
            return language.core("It is %@ (%@). The game day began %@. Reset: %@, in %@ h %@ min. Gifts, cooks and daily caps reported since then still count for today.",
                local(now), localZone.identifier, local(start), local(reset), String(minutes / 60), String(minutes % 60))
        }
        let stamp = Self.formatter("EEE dd MMM HH:mm", zone: localZone)
        let minutesLeft = max(0, Int(reset.timeIntervalSince(now)) / 60)
        return "It is \(stamp.string(from: now)) (\(localZone.identifier)). This game day began \(stamp.string(from: start)) "
            + "and the next reset is \(stamp.string(from: reset)), in \(minutesLeft / 60) h \(minutesLeft % 60) min. "
            + "Gifts, cooks and daily caps reported since it began still count for today."
    }

    public func isCurrentReport(_ stamp: Date) -> Bool {
        gameDayStart.map { $0 <= stamp && stamp <= now } ?? false
    }

    public var gameDate: String? {
        server.map { Self.formatter("yyyy-MM-dd", zone: $0.zone).string(from: now) }
    }

    public func dateFromServerClock(_ value: String) -> Date? {
        guard let server else { return nil }
        let parser = Self.formatter("yyyy-MM-dd'T'HH:mm:ss", zone: server.zone)
        guard let instant = parser.date(from: value), parser.string(from: instant) == value else { return nil }
        return instant
    }

    public func local(_ instant: Date) -> String {
        if language.usesLocalizedProse {
            return Date.FormatStyle(date: .abbreviated, time: .shortened, locale: PlayerLanguage.locale,
                                    timeZone: localZone).format(instant)
        }
        return Self.formatter("yyyy-MM-dd HH:mm:ss XXXXX", zone: localZone).string(from: instant)
    }

    public func ordered(_ actions: [Action], minutes: Int?, returnAt: Date? = nil) -> [String] {
        let visitEnd = minutes.map { now.addingTimeInterval(Double($0) * 60) }
        return orderedActions(actions).map { action in
            guard let deadline = action.deadline else { return action.text }
            let within = visitEnd.map { deadline <= $0 } == true ? " · " + language.core("during this visit") : ""
            let returnStatus: String
            if let returnAt {
                returnStatus = deadline <= returnAt
                    ? language.core("Deadline at or before your return · %@", local(returnAt))
                    : language.core("Deadline after your return · %@", local(returnAt))
            } else {
                returnStatus = ""
            }
            return action.text + "\n" + language.core("Before %@", local(deadline)) + within
                + (returnStatus.isEmpty ? "" : "\n" + returnStatus)
        }
    }

    /// A known reset still needs its own row when a timed non-daily activity would otherwise hide it.
    public func hasConfirmedDailyAction(atResetAmong actions: [Action]) -> Bool {
        guard let reset else { return false }
        return actions.contains { $0.deadline == reset && $0.explainsDailyReset && !$0.needsCheck }
    }

    private func orderedActions(_ actions: [Action]) -> [Action] {
        actions.enumerated().sorted {
            ($0.element.deadline ?? .distantFuture, $0.element.needsCheck ? 1 : 0, $0.offset)
                < ($1.element.deadline ?? .distantFuture, $1.element.needsCheck ? 1 : 0, $1.offset)
        }.map(\.element)
    }

    /// Keep a price or seasonal deadline on its own step even if it falls before reset.
    public func card(_ actions: [Action], minutes: Int?, returnAt: Date? = nil,
                     sample: Bool = false, shopUnavailable: Bool = false) -> AnswerCard {
        let visitEnd = minutes.map { now.addingTimeInterval(Double($0) * 60) }
        let rows: [AnswerCard.Row] = orderedActions(actions).enumerated().map { index, action in
            var details: [AnswerCard.Detail] = []
            if let deadline = action.deadline, visitEnd.map({ deadline <= $0 }) == true {
                details.append(.init(String(localized: "Deadline falls during this visit", bundle: .module)))
            }
            if let deadline = action.deadline, let returnAt {
                let status = deadline <= returnAt
                    ? String(localized: "Deadline at or before your return · \(local(returnAt))", bundle: .module)
                    : String(localized: "Deadline after your return · \(local(returnAt))", bundle: .module)
                details.append(.init(status))
            }
            if action.deadline == nil {
                details.append(.init(String(localized: "Deadline unknown", bundle: .module)))
            }
            let check = action.needsCheck ? String(localized: "Check in game", bundle: .module) : nil
            return .init(action.cardTitle ?? action.text, step: index + 1, value: check,
                         details: details, deadline: action.deadline)
        }
        let basis = usedReportedReset ? String(localized: "Reset from your report", bundle: .module)
            : String(localized: "Reset from the published server schedule", bundle: .module)
        let expiry = reset.map { AnswerCard.Expiry(String(localized: "Game day ends", bundle: .module), $0) }
        let headline = reset == nil ? String(localized: "Reset time unconfirmed", bundle: .module)
            : String(localized: "What’s left today", bundle: .module)
        var cautions = [String(localized: "Excerpt · See the written answer for report dates and other details.", bundle: .module)]
        if sample { cautions.append(String(localized: "Sample visit at the time of the reading.", bundle: .module)) }
        if shopUnavailable { cautions.append(String(localized: "Saved shop reading unavailable. Check current bids in game.", bundle: .module)) }
        return AnswerCard(kind: .beforeReset, eyebrow: String(localized: "Before reset", bundle: .module),
                          headline: headline, summary: reset == nil ? [] : [basis], sections: [.init(rows: rows)],
                          cautions: cautions, expires: expiry, actions: [.openDailyGuide])
    }

    /// Upcoming windows are information for a later visit, outside the action order.
    public func eventActivityPlan(returnAt: Date? = nil) -> (actions: [Action], details: [String]) {
        guard let table = CatalogueReader.curatedEventActivities else { return ([], []) }
        let horizon = max(now.addingTimeInterval(Self.day), returnAt ?? now)
        func windows(in server: Server) -> [(CatalogueReader.EventActivity, Date, Date)] {
            let parser = Self.formatter("yyyy-MM-dd'T'HH:mm:ss", zone: server.zone)
            guard let announced = parser.date(from: table.announcedOn + "T00:00:00"), announced <= now else { return [] }
            return table.activities.compactMap { activity in
                guard let start = parser.date(from: activity.startsAt),
                      let end = parser.date(from: activity.endsAtExclusive),
                      now < end, start <= horizon else { return nil }
                return (activity, start, end)
            }.sorted { $0.2 < $1.2 }
        }
        guard let server else {
            return ([], Server.allCases.contains { !windows(in: $0).isEmpty }
                    ? [language.core("Choose your game server to check when event activities are open.")] : [])
        }
        let gameLanguage = language.isTool ? GameLanguage.eng : .selected
        let proseLanguage = language.usesLocalizedProse &&
            Locale.Language(identifier: PlayerLanguage.identifier).languageCode?.identifier == "de" ? "deu" : "eng"
        var actions: [Action] = []
        var details: [String] = []
        for (activity, start, end) in windows(in: server) {
            let name = activity.localizedName(gameLanguage)
            let timing = activity.publishedTime.value(proseLanguage)
            if start <= now {
                let title = language.core("Open on your game server · %@", name)
                actions.append(.init([title, timing, activity.action.value(proseLanguage)].joined(separator: " · "),
                                     by: end, cardTitle: title))
            } else {
                if let returnAt, end <= returnAt {
                    details.append(language.core("%@ will be over when you return · %@–%@ · Return %@",
                                                 name, local(start), local(end), local(returnAt)))
                } else {
                    details.append(language.core("Later · %@ opens %@ · %@", name, local(start), timing))
                }
            }
        }
        if !actions.isEmpty || !details.isEmpty {
            details.append(language.core("Check your eligibility and progress in game."))
            details.append(table.source)
        }
        return (actions, details)
    }

    private static func nextWallTime(after now: Date, hours: [Int], zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let dayStart = calendar.startOfDay(for: now)
        let hoursToday = hours.map { dayStart.addingTimeInterval(TimeInterval($0) * 3600) }
        return hoursToday.first { now < $0 } ?? hoursToday[0].addingTimeInterval(day)
    }

    fileprivate static func formatter(_ format: String, zone: TimeZone) -> DateFormatter {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = zone
        parser.dateFormat = format
        return parser
    }

    /// One reported snapshot of snow, daily builds and places that can hold another snowman.
    public struct SnowReport: Decodable, Sendable {
        public let observedAt: String?
        public let source: Source?
        public enum Source: String, Decodable, Sendable { case playerReport = "player_report", screenshot }
        let snowOnGround, buildingUnlocked: Bool?
        let builtThisGameDay, snowmenPlaced, freePlacements: Int?

        enum CodingKeys: String, CodingKey {
            case observedAt = "observed_at", source
            case snowOnGround = "snow_on_ground", buildingUnlocked = "building_unlocked"
            case builtThisGameDay = "built_this_game_day", snowmenPlaced = "snowmen_placed", freePlacements = "free_placements"
        }

        public var countsAreNonnegative: Bool {
            [builtThisGameDay, snowmenPlaced, freePlacements].compactMap { $0 }.allSatisfy { $0 >= 0 }
        }
    }

    public func snow(_ report: SnowReport, observedAt: Date?) -> (detail: String, action: Action?) {
        let current = observedAt.map(isCurrentReport) ?? (report.source != .screenshot)
        if !current {
            let step = language.core("Check your planet’s snow, builds today and free placement space.")
            return (language.core("Snowman report needs a current game-day check."), .init(step, by: reset, needsCheck: true,
                cardTitle: String(localized: "Recheck the snowman report for this game day", bundle: .module)))
        }
        let remaining = report.builtThisGameDay.map { max(0, 3 - $0) }
        let free: Int?
        if let placed = report.snowmenPlaced {
            let capacity = 8 - placed
            free = capacity < 0 ? nil : min(capacity, report.freePlacements ?? capacity)
        } else {
            free = report.freePlacements
        }
        let unknown = language.core("unknown")
        let detail = language.core("Snowman builds left today · %@. Free placement space · %@.",
                                   remaining.map(String.init) ?? unknown, free.map(String.init) ?? unknown)
        if remaining == 0 {
            return (detail + " " + language.core("Cleaning up a snowman does not restore a used build."), nil)
        }
        if report.snowOnGround == false {
            return (detail + " " + language.core("No snow on the ground was reported."), nil)
        }
        if report.buildingUnlocked == false {
            return (detail, .init(language.core("Talk to Mobai about the snow before trying to build."), by: reset, needsCheck: true,
                cardTitle: String(localized: "Talk to Mobai about the snow", bundle: .module)))
        }
        guard let remaining, report.snowOnGround == true,
              report.buildingUnlocked == true || (report.builtThisGameDay ?? 0) > 0 else {
            return (detail, .init(language.core("Check the snow, Mobai’s unlock and builds already used today."), by: reset, needsCheck: true,
                cardTitle: String(localized: "Check snow, the building unlock and today’s builds", bundle: .module)))
        }
        guard let free else {
            if let placed = report.snowmenPlaced, placed > 8 {
                return (detail, .init(language.core("Recount the snowmen on your planet. The guide lists a limit of eight at once."), by: reset, needsCheck: true,
                    cardTitle: String(localized: "Recount your snowmen", bundle: .module)))
            }
            return (detail, .init(language.core("Check the open snowy space and available placements."), by: reset, needsCheck: true,
                cardTitle: String(localized: "Check for open snowy space", bundle: .module)))
        }
        if free == 0 {
            return (detail, .init(language.core("There are builds left today. If you want another Pure Snowflake, clear a place only if you’re willing to lose an old snowman."), by: reset, needsCheck: true,
                cardTitle: String(localized: "No space for another snowman. Clearing a place loses an old one.", bundle: .module)))
        }
        let possible = min(remaining, free)
        let count = possible.formatted(.number.locale(PlayerLanguage.locale))
        let step = language.coreCount("Try building up to %1$lld small snowmen for Pure Snowflakes if the open ground is snowy.", possible, one: "Try building up to %1$lld small snowman for Pure Snowflakes if the open ground is snowy.")
        return (detail, .init(step, by: reset, explainsDailyReset: true,
            cardTitle: String(localized: "Build on open snowy ground · Up to \(count)", bundle: .module)))
    }
}
