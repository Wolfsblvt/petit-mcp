import Foundation

extension CodingUserInfoKey {
    static let gameLanguage = CodingUserInfoKey(rawValue: "gameLanguage")!
}

/// Public Miracle Parade catalogue requests, with a separate retry window per API route.
public actor CatalogueReader {
    public static let languageCodes = GameLanguage.allCases.map(\.rawValue)
    public static let shared = CatalogueReader(session: .shared, nameDirectory: deviceNameDirectory)
    /// Read the same public responses as the in-app guides without initiating a request.
    public static let saved = CatalogueReader(session: .shared, savedOnly: true)

    private static var deviceNameDirectory: URL? {
        #if targetEnvironment(simulator)
        if let id = ProcessInfo.processInfo.environment["JOURNAL_TEST_PLAY_PLAN"], let fixture = UUID(uuidString: id) {
            return FileManager.default.temporaryDirectory.appendingPathComponent("PlanetJournalUITests")
                .appendingPathComponent(fixture.uuidString).appendingPathComponent("GameNames")
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("GameNames", isDirectory: true)
    }
    /// The source refuses a larger page, which would look like an outage to the player.
    public static let searchLimit = 20
    private let session: URLSession
    private let savedOnly: Bool
    private let sampleTables: [String: Data]?
    var displayIndexes: [GameLanguage: GameNames] = [:]
    let nameDirectory: URL?
    private var resumeAt: [String: Date] = [:]
    private var pendingGuides: [URL: Task<Data, Error>] = [:]
    public init(session: URLSession, nameDirectory: URL? = nil, savedOnly: Bool = false) {
        self.session = session
        self.nameDirectory = nameDirectory
        self.savedOnly = savedOnly
        self.sampleTables = nil
    }

    /// Practice pages use bundled whole tables. Even a missing table must stay offline.
    public init(sampleTables: [String: Data]) {
        self.session = .shared
        self.nameDirectory = nil
        self.savedOnly = false
        self.sampleTables = sampleTables
    }

    /// The example pages read their bundled tables the way a real page reads the public ones, language included.
    public static func examples(in bundle: Bundle = .main) throws -> CatalogueReader {
        let files = ["datasets/daily-tasks": "sample-daily", "datasets/quests": "sample-memos",
                     "datasets/omnidex": "sample-omnidex", "datasets/season-of-snowfall": "sample-snowfall",
                     "datasets/farming": "sample-farming", "datasets/crop-grades": "sample-seeds"]
        return CatalogueReader(sampleTables: try files.mapValues { name in
            guard let file = bundle.url(forResource: name, withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
            return try Data(contentsOf: file)
        })
    }

    public enum Failure: LocalizedError {
        case invalidQuery, invalidSlug, unavailable, missing, rateLimited(Date?)

        public var errorDescription: String? { message(copy: .tool) }

        public func message(copy: AdviceLanguage) -> String {
            switch self {
            case .invalidQuery: return copy.core("Enter a name to search.")
            case .invalidSlug: return copy.core("Choose an entry from the search results.")
            case .missing: return copy.core("Miracle Parade no longer lists this entry.")
            case .unavailable: return copy.core("Couldn’t read the Miracle Parade catalogue. Try again when you’re online.")
            case .rateLimited(let date):
                if let date {
                    let time = Date.FormatStyle(date: .omitted, time: .standard)
                    let shown = copy.usesLocalizedProse ? date.formatted(time.locale(PlayerLanguage.locale)) : date.formatted(time)
                    return copy.core("Miracle Parade is busy. Try again after %@.", shown)
                }
                return copy.core("Miracle Parade is busy. Try again later.")
            }
        }

        /// Display catalogue failures in the app language and let the system describe other errors.
        public static func display(_ error: any Error) -> String {
            (error as? Self)?.message(copy: .player) ?? error.localizedDescription
        }
    }

    /// A named entry in the public catalogue. Keep its kind and ID so similar names can be disambiguated.
    public struct SearchMatch: Decodable, Sendable {
        public let id: String
        public let kind: String
        public let slug: String
        public let name: String
        fileprivate let icon: String?

        fileprivate init(id: String, kind: String, slug: String, name: String, icon: String?) {
            self.id = id
            self.kind = kind
            self.slug = slug
            self.name = name
            self.icon = icon
        }

        public var canLinkBackpack: Bool { RecipeGuide.isGatheringItemID(id) && !name.isEmpty }

        /// A public item thumbnail supplied by the catalogue, never a URL copied from a player screenshot.
        public var iconURL: URL? {
            guard let icon, let address = URLComponents(string: icon), address.scheme == "https",
                  address.host == "cdn.miracleparade.com", address.user == nil, address.password == nil,
                  address.port == nil, address.path.hasPrefix("/icons/") else { return nil }
            return address.url
        }
    }

    /// An exact public item selected for a screenshot, including its market grade when confirmed.
    public struct BackpackItem: Sendable {
        public let name: String
        public let id: String
        let marketGrade: CropGrade?

        fileprivate init(id: String, name: String, marketGrade: CropGrade?) {
            self.name = name
            self.id = id
            self.marketGrade = marketGrade
        }
    }

    /// Use the same grade table as recipes when a public crop or forage item can also be priced.
    public func backpackItem(_ match: SearchMatch) async throws -> BackpackItem {
        guard match.canLinkBackpack else { throw Failure.missing }
        let items = try await backpackItems([(match.id, match.name)])
        guard let first = items.first, let item = first else { throw Failure.missing }
        return item
    }

    /// Exact public items, whether chosen from a search or matched by displayed name on this device.
    /// The harvest table is read once for the whole batch. An item the bag cannot keep resolves to nil.
    func backpackItems(_ picks: [(id: String, name: String)]) async throws -> [BackpackItem?] {
        var grades: [CropGrade]?
        var items: [BackpackItem?] = []
        for (id, name) in picks {
            guard RecipeGuide.isGatheringItemID(id), !name.isEmpty else {
                items.append(nil)
                continue
            }
            guard id.hasPrefix("crop.") || id.hasPrefix("forage.") else {
                items.append(BackpackItem(id: id, name: name, marketGrade: nil))
                continue
            }
            if grades == nil { grades = try await cropGrades() }
            guard let table = grades, !table.isEmpty else { throw Failure.unavailable }
            items.append(BackpackItem(id: id, name: name, marketGrade: table.first { $0.id == id }))
        }
        return items
    }

    /// A passage returned by the public guide search, with its source page.
    public struct GuidePassage: Decodable, Sendable {
        public let title, text: String
        fileprivate let path: String
        private let kind: String?

        public var sourceURL: URL? {
            // A passage may point at a section of its page or a gallery filter.
            guard path.range(of: #"^/[a-zA-Z0-9_-][a-zA-Z0-9_/-]*(\?class=[a-z0-9-]+)?(#[a-zA-Z0-9_-]+)?$"#, options: .regularExpression) != nil else { return nil }
            return URL(string: "https://miracleparade.com" + path)
        }

        /// A written guide. The search also returns single fish, furniture and table rows.
        public var isGuide: Bool { path.hasPrefix("/guides/") }

        /// One row of a published table, which reads as bare fields.
        public var isTableRow: Bool { kind == "table" || kind == "list" }

        /// The sentences of an entry, without the catalogue fields that follow them, such as "category: fish; rarity: 2".
        public var sentences: String {
            guard !isGuide, let fields = text.range(of: #"(^|(?<=[.!?"”…])\s+)[a-z][A-Za-z]*: "#, options: .regularExpression) else { return text }
            let kept = text[..<fields.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            // The source adds a full stop even where the sentence already ended.
            return kept.range(of: #"[.!?"”…]\.$"#, options: .regularExpression) == nil ? kept : String(kept.dropLast())
        }

        /// Whether a chapter shares a word with the question: "fishing" finds "How do I fish?".
        /// In other guides only the page name counts. A building guide has a chapter on its water mode, which says nothing on watering.
        func answers(_ asked: Set<String>) -> Bool {
            let name = path == "/guides/life-guide" ? title : String(title.prefix { $0 != ":" })
            return isGuide && asked.contains { one in
                Self.words(name).contains { ($0.hasPrefix(one) || one.hasPrefix($0)) && abs($0.count - one.count) <= "ing".count }
            }
        }

        static func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !($0.isASCII && $0.isLetter) }.map(String.init).filter { $0.count > 2 }).subtracting(questionWords)
        }

        private static let questionWords: Set<String> = ["and", "are", "can", "does", "for", "get", "guide", "how", "life", "petit", "planet",
                                                         "the", "what", "when", "where", "which", "who", "why", "with", "you", "your"]
    }

    private struct GuideResponse: Decodable, Sendable { let chunks: [GuidePassage] }

    /// Search community gameplay guides using public terms only.
    public func searchGuides(_ query: String, limit: Int = 4) async throws -> [GuidePassage] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...200).contains(text.count), (1...8).contains(limit) else { throw Failure.invalidQuery }
        let passages = try await guidePassages(text, limit: limit)
        // Everyday words like "chop trees" don't occur in the title of the chapter that explains them.
        if let topic = GameGuideSearch.toolTopic(text),
           let chapter = try? await searchGuides(topic, limit: limit).passages, !chapter.isEmpty {
            let others = passages.filter { row in !chapter.contains { $0.path == row.path && $0.title == row.title } }
            return Array((chapter + others).prefix(limit))
        }
        guard !passages.contains(where: \.isGuide) else { return passages }
        return Array((await howToChapters(text) + passages).prefix(limit))
    }

    /// Look up the fixed public topic selected by the native guide page.
    public func searchGuides(_ search: GameGuideSearch, limit: Int = 4) async throws -> GameGuideSearch.Result {
        guard (1...8).contains(limit) else { throw Failure.invalidQuery }
        let chapter = search.topic.chapter == true
        if let query = search.topic.query {
            let passages = try await localizedGuideMatches(query, limit: limit, language: search.language, chapter: chapter)
            if !passages.isEmpty {
                return .init(passages: await continued(passages, search.topic.then?.query, limit: limit, language: search.language),
                             language: search.language)
            }
        }
        let passages = try await localizedGuideMatches(search.topic.english, limit: limit, language: .eng, chapter: chapter)
        return .init(passages: await continued(passages, search.topic.then?.english, limit: limit, language: .eng), language: .eng)
    }

    /// Add the chapter that continues an answer. The first one still helps without it.
    private func continued(_ passages: [GuidePassage], _ title: String?, limit: Int, language: GameLanguage) async -> [GuidePassage] {
        guard let first = passages.first, let title,
              let next = try? await localizedGuideMatches(title, limit: limit, language: language, chapter: true) else { return passages }
        let known = Set(passages.map(\.title))
        return Array(([first] + next.filter { !known.contains($0.title) } + passages.dropFirst()).prefix(limit))
    }

    private func localizedGuideMatches(_ query: String, limit: Int, language: GameLanguage,
                                       chapter: Bool) async throws -> [GuidePassage] {
        let matches = try await guidePassages(query, limit: limit, language: language)
        let readable = matches.filter { !$0.sentences.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if chapter {
            // A Life Guide introduction or a similarly named chapter does not answer a how-to.
            guard let exact = readable.firstIndex(where: { $0.isGuide && $0.title == query }) else { return [] }
            return [readable[exact]] + readable.enumerated().compactMap { index, passage in
                guard index != exact, passage.isGuide, passage.sourceURL?.path == readable[exact].sourceURL?.path,
                      passage.title == query || query.hasPrefix(passage.title + ": ") else { return nil }
                return passage
            }
        }
        let kinds = [readable.filter(\.isGuide), readable.filter { !$0.isTableRow }, readable]
        return kinds.first { !$0.isEmpty } ?? []
    }

    private func guidePassages(_ text: String, limit: Int, language: GameLanguage = .eng) async throws -> [GuidePassage] {
        let reply = try await read(GuideResponse.self, path: "retrieve", route: "retrieve", params: [
            .init(name: "q", value: text), .init(name: "limit", value: String(limit)), .init(name: "lang", value: language.rawValue)
        ])
        // One passage without a usable link must not hide the others.
        let passages = reply.chunks.prefix(limit).filter { $0.sourceURL != nil }
        guard reply.chunks.isEmpty || !passages.isEmpty else { throw Failure.unavailable }
        return Array(passages)
    }

    /// The community Life Guide's own chapters. The plain search answers "fishing" with single fish.
    private func howToChapters(_ text: String) async -> [GuidePassage] {
        let asked = GuidePassage.words(text)
        guard !asked.isEmpty, let found = try? await guidePassages(String("life guide \(text)".prefix(200)), limit: 8) else { return [] }
        return found.filter { $0.answers(asked) }
    }

    /// Published rotations use game-server wall times independent of the player's local clock.
    public struct GameCalendar: Decodable, Sendable {
        public struct Window: Decodable, Sendable {
            public let start, end: String
            public let season: String?
            private let groups: [CropGroup]?
            private struct CropGroup: Decodable, Sendable { let crops: [[String: String]] }

            var crops: [[String: String]] {
                (groups ?? []).flatMap(\.crops)
            }

            public var seasonReminder: ReminderOccasion? {
                guard let season, !season.isEmpty else { return nil }
                return ReminderOccasion(kind: .season, sourceID: season.lowercased() + "/" + String(start.prefix(10)),
                                        title: season.capitalized, published: end)
            }

            public var featuredCrops: [String] {
                var seen = Set<String>()
                return (groups ?? []).flatMap(\.crops).compactMap { $0["eng"] }.filter { seen.insert($0).inserted }
            }

        }
        public let seasons, market: [Window]

        /// Match the game's published wall time using the same UTC assumption as the catch guide.
        func seasonWindow(at now: Date) -> Window? {
            let clock = String(now.ISO8601Format().prefix(19))
            return seasons.first { $0.start <= clock && clock <= $0.end }
        }

        public static func seasonsCoveringDay(in occasions: [ReminderOccasion],
                                              on day: String = ReminderOccasion.dayText(.now)) -> [ReminderOccasion] {
            occasions.filter { occasion in
                guard occasion.key.kind == .season,
                      let start = occasion.key.sourceID.split(separator: "/").last else { return false }
                return String(start) <= day && day <= occasion.publishedDay
            }
        }
    }

    /// Return windows overlapping or following an explicit game date, no device timezone conversion.
    public func gameCalendar(starting: String, windows: Int = 3) async throws -> GameCalendar {
        try await calendarReading(starting: starting, windows: windows).calendar
    }

    func calendarReading(starting: String, windows: Int) async throws -> (calendar: GameCalendar, savedAt: Date?) {
        guard NeighborGuide.BirthdayCalendar.gameDate(starting) != nil, (1...8).contains(windows) else {
            throw Failure.invalidQuery
        }
        let (response, savedAt) = try await wholeTable(GameCalendar.self, path: "datasets/calendar", route: "datasets")
        let seasons = try upcoming(response.seasons, starting: starting)
        let market = try upcoming(response.market, starting: starting)
        return (GameCalendar(seasons: Array(seasons.prefix(windows)), market: Array(market.prefix(windows))), savedAt)
    }

    /// Filter the whole rotation before limiting a crop-specific answer to its next appearance.
    func upcoming(_ rows: [GameCalendar.Window], starting: String) throws -> [GameCalendar.Window] {
        guard rows.allSatisfy({ row in
            row.start.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$"#, options: .regularExpression) != nil &&
            row.end.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$"#, options: .regularExpression) != nil && row.start <= row.end
        }) else { throw Failure.unavailable }
        return rows.filter { String($0.end.prefix(10)) >= starting }.sorted { $0.start < $1.start }
    }

    public struct EventWindow: Decodable, Identifiable, Sendable {
        public let id, start: String
        public let end: String?
        private let name, when, rewards: LocalText?
        private let href, untilClaimed: String?
        public let parentEvent: String?
        private let activityAction: LocalText?
        fileprivate init(id: String, start: String, end: String?, name: LocalText?, when: LocalText?, rewards: LocalText?,
                         href: String?, untilClaimed: String?, parentEvent: String?, activityAction: LocalText?) {
            self.id = id
            self.start = start
            self.end = end
            self.name = name
            self.when = when
            self.rewards = rewards
            self.href = href
            self.untilClaimed = untilClaimed
            self.parentEvent = parentEvent
            self.activityAction = activityAction
        }
        fileprivate static func curated(_ activity: EventActivity) -> EventWindow {
            EventWindow(id: activity.id, start: activity.start, end: activity.end,
                        name: LocalText(names: ["eng": activity.title, "deu": activity.localizedName(.deu)]),
                        when: LocalText(names: ["eng": activity.serverTime]),
                        rewards: nil, href: activity.announcementURL?.absoluteString, untilClaimed: nil,
                        parentEvent: activity.parentTitle,
                        activityAction: LocalText(names: ["eng": activity.action, "deu": activity.germanInstructions]))
        }
        public var title: String { name?.eng ?? "" }
        func title(in language: String) -> String { name?.localized(language) ?? title }
        public func playerTitle(in language: GameLanguage) -> String {
            if language == .eng { return title }
            return name?.names[language.rawValue] ?? AdviceLanguage.player.core("%@ (game name unconfirmed)", title)
        }
        public var timing: String? { when?.eng }
        /// The structured start and end already communicate a plain published date range.
        public var supplementalTiming: String? {
            guard let timing, !timing.isEmpty else { return nil }
            if let end, timing == "From \(start.prefix(10)) to \(end.prefix(10))" { return nil }
            return timing
        }
        public var rewardSummary: String? { rewards?.eng }
        public func playerAction(copy: AdviceLanguage) -> String? {
            guard let activityAction else { return nil }
            let playerUsesGerman = !copy.isTool &&
                Locale.Language(identifier: PlayerLanguage.identifier).languageCode?.identifier == "de"
            return playerUsesGerman ? activityAction.names["deu"] ?? activityAction.eng : activityAction.eng
        }
        public var continuesUntilClaimed: Bool { untilClaimed == "yes" }
        public var announcementURL: URL? {
            guard let href, let url = URL(string: href), url.scheme == "https", url.user == nil, url.password == nil,
                  url.port == nil, ["planet.hoyoverse.com", "www.instagram.com", "www.hoyolab.com"].contains(url.host ?? "") else { return nil }
            return url
        }
        public func upcoming(on day: String, at now: Date? = nil) -> Bool {
            if let now, let instant = PlanetReading.instant(start) { return instant > now }
            return String(start.prefix(10)) > day
        }
        public var reminder: ReminderOccasion? {
            guard parentEvent == nil, let end else { return nil }
            return ReminderOccasion(kind: .event, sourceID: id, title: title, published: end)
        }
        public var endingLabel: String {
            if let end { return end.replacingOccurrences(of: "T", with: " ") }
            return continuesUntilClaimed ? "Until claimed · check eligibility" : "End date unknown"
        }
        public func endingLabel(copy: AdviceLanguage) -> String {
            end.map(copy.publishedTime) ?? copy.core(endingLabel)
        }
    }

    public struct EventCalendar: Sendable {
        public let events: [EventWindow]
        public let totalMatching: Int
        public let weekDeadlineCount: Int
    }

    /// One official activity may close before its parent event. These dates are game dates; the notice's server-time
    /// wording stays separate because it does not publish an offset or identify a device timezone.
    public struct EventActivity: Sendable, Identifiable {
        public let id, parentTitle, title, start, end, announcedOn: String
        public let serverTime, action: String
        private let germanTitle, germanAction: String
        fileprivate var germanInstructions: String { germanAction }
        public var announcementURL: URL? { URL(string: "https://www.hoyolab.com/article/47991532") }
        fileprivate init(id: String, parentTitle: String = "New Year Fireworks", title: String, start: String, end: String,
                        announcedOn: String = "2026-12-31", serverTime: String, action: String,
                        germanTitle: String, germanAction: String) {
            self.id = id
            self.parentTitle = parentTitle
            self.title = title
            self.start = start
            self.end = end
            self.announcedOn = announcedOn
            self.serverTime = serverTime
            self.action = action
            self.germanTitle = germanTitle
            self.germanAction = germanAction
        }
        public func localizedName(_ language: GameLanguage) -> String {
            language == .deu ? germanTitle : title
        }
    }

    private static let curatedEventActivities: [EventActivity] = [
        .init(id: "new-year-2027/dear-future-me", title: "Dear Future Me", start: "2026-12-31", end: "2027-01-04",
              serverTime: "2026/12/31 06:00 – 2027/01/04 05:59 (Server Time)",
              action: "Send one Star Note to your future self from an Epistolarian's Desk placed in your home. It cannot be edited after sending.",
              germanTitle: "Liebes zukünftiges Ich",
              germanAction: "Sende einmalig eine Sternennotiz von einem in deinem Zuhause platzierten Epistolarier-Schreibtisch an dein zukünftiges Ich. Nach dem Senden kann sie nicht bearbeitet werden."),
        .init(id: "new-year-2027/fireworks-with-neighbors", title: "Fireworks with Neighbors", start: "2026-12-31", end: "2027-01-01",
              serverTime: "2026/12/31 18:00 – 2027/01/01 05:59 (Server Time)",
              action: "Talk to Mobai and invite your Neighbors to watch fireworks by the sea. Participation earns the exclusive title Hello, 2027.",
              germanTitle: "Feuerwerk mit Nachbarn",
              germanAction: "Sprich mit Mobai und lade deine Nachbarn ein, am Meer das Feuerwerk anzusehen. Für die Teilnahme gibt es den exklusiven Titel Hello, 2027."),
        .init(id: "new-year-2027/bazaar-fireworks-show", title: "Bazaar Fireworks Show", start: "2026-12-31", end: "2027-01-01",
              serverTime: "2026/12/31 23:58 – 2027/01/01 01:00 (Server Time)",
              action: "Invite your Friends to the Galactic Bazaar early and watch the New Year's Eve countdown fireworks.",
              germanTitle: "Feuerwerk auf dem Basar",
              germanAction: "Lade deine Freunde früh zum Galaktischen Basar ein und sieh dir das Feuerwerk zum Jahreswechsel an."),
        .init(id: "new-year-2027/jumpstart-the-new-year", title: "Jumpstart the New Year", start: "2027-01-01", end: "2027-01-02",
              serverTime: "2027/01/01 06:00 – 2027/01/02 05:59 (Server Time)",
              action: "Talk to Elsasani, join your Neighbors for a group workout, and complete the related quests to earn Lucasprout ×80.",
              germanTitle: "Mit Schwung ins neue Jahr",
              germanAction: "Sprich mit Elsasani, mach mit deinen Nachbarn beim Gruppentraining mit und schließe die zugehörigen Quests ab, um 80 Lucasprout zu erhalten.")
    ]

    private struct EventTable: Decodable {
        struct Section: Decodable { let rows: [EventWindow] }
        let sections: [Section]
    }

    /// Keep the source's date and timezone. Count the week's deadlines before limiting the list.
    public func eventCalendar(starting: String, limit: Int = 20, language: String = "eng",
                              focusedEventID: String? = nil) async throws -> EventCalendar {
        guard let startDay = NeighborGuide.BirthdayCalendar.gameDate(starting), (1...30).contains(limit),
              let nextWeek = Calendar(identifier: .gregorian).date(byAdding: .day, value: 7, to: startDay)
        else { throw Failure.invalidQuery }
        let rows = try await eventWindows(language: language)
        var ranked: [(priority: Int, day: Date, event: EventWindow)] = []
        var weekDeadlineCount = 0
        for (row, start, end) in rows {
            if let end, end < startDay {
                if row.id == focusedEventID { ranked.append((3, end, row)) }
                continue
            }
            if let end, end < nextWeek {
                ranked.append((0, end, row))
                weekDeadlineCount += 1
            } else if start <= startDay {
                if let end { ranked.append((1, end, row)) }
                else { ranked.append((2, start, row)) }
            } else {
                ranked.append((3, start, row))
            }
        }
        let ordered = ranked.sorted {
            let first = $0.event.id == focusedEventID ? -1 : $0.priority
            let second = $1.event.id == focusedEventID ? -1 : $1.priority
            return (first, $0.day) < (second, $1.day)
        }
        let activities = Self.curatedEventActivities.filter { $0.announcedOn <= starting && $0.end >= starting }
        weekDeadlineCount += activities.filter { activity in
            guard let end = NeighborGuide.BirthdayCalendar.gameDate(activity.end) else { return false }
            return end < nextWeek
        }.count
        // Activities follow the same page limit and ordering as source events. Their published clock wording
        // remains attached as supplemental timing because the source gives no timezone offset.
        let activityRows = activities.map { activity in
            EventWindow.curated(activity)
        }
        let activityRanked = activityRows.compactMap { event -> (priority: Int, day: Date, event: EventWindow)? in
            guard let start = NeighborGuide.BirthdayCalendar.gameDate(event.start),
                  let end = event.end.flatMap(NeighborGuide.BirthdayCalendar.gameDate) else { return nil }
            let priority = end < nextWeek ? 0 : (start <= startDay ? 1 : 3)
            return (priority, priority == 0 || priority == 1 ? end : start, event)
        }
        let combined = (ordered + activityRanked.sorted { ($0.priority, $0.day) < ($1.priority, $1.day) })
            .enumerated().sorted { left, right in
                if left.element.priority != right.element.priority { return left.element.priority < right.element.priority }
                if left.element.day != right.element.day { return left.element.day < right.element.day }
                return left.offset < right.offset
            }.map(\.element)
        return EventCalendar(events: Array(combined.prefix(limit).map(\.event)),
                             totalMatching: combined.count, weekDeadlineCount: weekDeadlineCount)
    }

    /// Look up the saved source ID even when its deadline moved outside the visible calendar page.
    public func publishedEventReminders() async throws -> [ReminderOccasion] {
        let rows = try await eventWindows(language: "eng")
        return rows.compactMap { $0.event.reminder }
    }

    /// Keep a translated event name beside the original, stable calendar identity.
    public func publishedEventReminders(language: GameLanguage) async throws -> [(occasion: ReminderOccasion, name: String)] {
        let rows = try await eventWindows(language: language.rawValue)
        return rows.compactMap { row in
            row.event.reminder.map { ($0, row.event.title(in: language.rawValue)) }
        }
    }

    public func publishedSeasonReminders() async throws -> [ReminderOccasion] {
        let response = try await read(GameCalendar.self, path: "datasets/calendar", route: "datasets", params: [])
        return try upcoming(response.seasons, starting: "1900-01-01").compactMap(\.seasonReminder)
    }

    /// Validate the whole table before either calendar selects a window.
    func eventWindows(language: String) async throws -> [(event: EventWindow, start: Date, end: Date?)] {
        try await eventReading(language: language).windows
    }

    func eventReading(language: String) async throws -> (windows: [(event: EventWindow, start: Date, end: Date?)], savedAt: Date?) {
        let (raw, savedAt) = try await wholeTable(EventTable.self, path: "datasets/events", route: "datasets", language: language)
        let rows = raw.sections.flatMap(\.rows)
        func eventDate(_ value: String) -> Date? {
            let day = String(value.prefix(10))
            guard let date = NeighborGuide.BirthdayCalendar.gameDate(day) else { return nil }
            if value.count != 10, ISO8601DateFormatter().date(from: value) == nil { return nil }
            return date
        }
        let windows = try rows.map { row -> (event: EventWindow, start: Date, end: Date?) in
            guard !row.title.isEmpty, let start = eventDate(row.start) else { throw Failure.unavailable }
            guard let rawEnd = row.end else { return (row, start, nil) }
            guard let end = eventDate(rawEnd), end >= start else { throw Failure.unavailable }
            return (row, start, end)
        }
        return (windows, savedAt)
    }

    /// Official notice identity and community-provided index text are kept together with their source.
    public struct Announcement: Decodable, Sendable, Identifiable {
        public let date: String
        private let officialId: String
        private let officialTitles, title, summary: LocalText?
        public let category: String?
        public var id: String { officialId }
        public var headline: String { officialTitles?.eng ?? title?.eng ?? "" }
        public func headline(in language: String) -> String {
            officialTitles?.names[language] ?? title?.names[language] ?? headline
        }
        public var communitySummary: String? { summary?.eng }
        public var officialURL: URL? {
            guard officialId.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil else { return nil }
            return URL(string: "https://planet.hoyoverse.com/en-us/news?detail=" + officialId)
        }
    }

    public func recentNews(since: String? = nil, limit: Int = 8, language: String = "eng") async throws -> [Announcement] {
        guard (1...20).contains(limit), since.map({ NeighborGuide.BirthdayCalendar.gameDate($0) != nil }) ?? true else {
            throw Failure.invalidQuery
        }
        var params = [URLQueryItem(name: "limit", value: String(limit))]
        if let since { params.append(.init(name: "since", value: since)) }
        let rows = try await read([Announcement].self, path: "news", route: "news", params: params, language: language)
        guard rows.allSatisfy({ $0.officialURL != nil && !$0.headline.isEmpty && NeighborGuide.BirthdayCalendar.gameDate($0.date) != nil }) else {
            throw Failure.unavailable
        }
        return Array(rows.filter { row in since.map { row.date >= $0 } ?? true }.sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Look up a name locally. Only the fixed public indexes and their published icons use the network.
    public func searchEntries(_ query: String, limit: Int = 8, language: String = "eng") async throws -> [SearchMatch] {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(name.count), (1...Self.searchLimit).contains(limit) else { throw Failure.invalidQuery }
        let rows = try await nameIndex(language: language, publicGuide: true)
        let key = RecipeGuide.catalogueNameKey(name)
        var seen = Set<String>()
        var exact: [SearchMatch] = []
        var related: [SearchMatch] = []
        for (row, english) in rows {
            guard let title = row.displayName ?? english?.displayName,
                  let kind = row.kind ?? english?.kind, let slug = row.slug ?? english?.slug else { continue }
            let names = [title, row.alt, english?.displayName, english?.alt].compactMap { $0 }
            guard GameNames.finds(name, in: [title, row.alt], aliases: [english?.displayName, english?.alt]), seen.insert(row.id).inserted else { continue }
            let match = SearchMatch(id: row.id, kind: kind, slug: slug, name: title, icon: row.icon ?? english?.icon)
            if names.contains(where: { RecipeGuide.catalogueNameKey($0) == key }) { exact.append(match) }
            else { related.append(match) }
        }
        let matches = Array((exact + related).prefix(limit))
        let missingIcons = matches.filter { $0.canLinkBackpack && $0.iconURL == nil }.map(\.id)
        guard !missingIcons.isEmpty else { return matches }
        struct Icon: Decodable, Sendable { let id: String; let icon: String? }
        let icons = try? await read([Icon].self, path: "entities", route: "entities",
                                    params: [.init(name: "ids", value: missingIcons.joined(separator: ","))],
                                    language: language, publicGuide: true)
        try Task.checkCancellation()
        return matches.map { match in
            guard match.iconURL == nil, let icon = icons?.first(where: { $0.id == match.id })?.icon else { return match }
            return SearchMatch(id: match.id, kind: match.kind, slug: match.slug, name: match.name, icon: icon)
        }
    }

    /// Reverse catalogue links describe possible uses, independently of a player's unlocks or bag.
    public struct ItemUses: Sendable {
        public struct Entry: Decodable, Sendable {
            public let id: String
            public let slug: String?
            private let name: LocalText?
            private let extra: [Fact]?
            private struct Fact: Decodable, Sendable { let label, value: LocalText? }
            public var title: String { name?.eng ?? slug ?? id }
            fileprivate var ingredients: Set<String> {
                let text = extra?.first { $0.label?.eng == "Ingredients" }?.value?.eng ?? ""
                return Set(text.split(separator: "+").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            }
        }

        public struct Group: Decodable, Sendable {
            public let relation: String
            public let entities: [Entry]
        }

        public let groups: [Group]
        public let cookingLabels: Set<String>
        public let unavailable: [String]
    }

    private typealias LocalText = IngredientTables.LocalText

    private struct IngredientEntry: Decodable, Sendable {
        struct Reference: Decodable, Sendable { let name: LocalText? }
        let id: String
        let name: LocalText?
        let countsAs: [Reference]?
        let cooksInto: [ItemUses.Entry]?
    }

    public func itemUses(_ id: String, relation: String? = nil) async throws -> ItemUses {
        guard RecipeGuide.isGatheringItemID(id), let kind = id.split(separator: ".").first else { throw Failure.invalidQuery }
        let cooking = kind == "forage" && (relation == nil || relation == "cooksInto")
        var groups: [ItemUses.Group] = []
        var unavailable: [String] = []
        var cookingLabels = Set<String>()
        if !cooking || relation == nil {
            do {
                let links = try await read([ItemUses.Group].self, path: "\(kind)/\(id)/backlinks", route: "backlinks", params: [])
                groups = links.filter { group in
                    (!cooking || group.relation != "cooksInto") && (relation == nil || group.relation == relation)
                }
            } catch {
                try Task.checkCancellation()
                guard cooking else { throw error }
                unavailable.append("Catalogue backlinks: \(error.localizedDescription)")
            }
        }
        if cooking {
            do {
                let entries = try await read([IngredientEntry].self, path: "entities", route: "entities", params: [.init(name: "ids", value: id)])
                guard let ingredient = entries.first(where: { $0.id == id }) else { throw Failure.missing }
                var known = Set<String>()
                var recipes = (ingredient.cooksInto ?? []).filter {
                    $0.id.hasPrefix("recipe.") && known.insert($0.id).inserted
                }
                let names = [ingredient.name?.eng] + (ingredient.countsAs ?? []).map { $0.name?.eng }
                let labels = Set(names.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
                do {
                    let index = try await read([ItemUses.Entry].self, path: "recipe", route: "recipe-list", params: [])
                    guard !index.isEmpty else { throw Failure.unavailable }
                    let detailed = Dictionary(grouping: index, by: \.id)
                    recipes = recipes.map { detailed[$0.id]?.first ?? $0 }
                    for row in index where row.id.hasPrefix("recipe.") && !labels.isDisjoint(with: row.ingredients) {
                        guard known.insert(row.id).inserted else { continue }
                        recipes.append(row)
                        cookingLabels.insert(row.id)
                    }
                } catch {
                    try Task.checkCancellation()
                    guard !recipes.isEmpty else { throw error }
                    unavailable.append("Recipe index: \(error.localizedDescription)")
                }
                groups.append(.init(relation: "cooksInto", entities: recipes))
            } catch {
                try Task.checkCancellation()
                guard !groups.isEmpty else { throw error }
                unavailable.append("Cooking links: \(error.localizedDescription)")
            }
        }
        return ItemUses(groups: groups, cookingLabels: cookingLabels, unavailable: unavailable)
    }

    func read<T: Decodable & Sendable>(_ type: T.Type, path: String, route: String, params: [URLQueryItem],
                                      language: String = "eng", publicGuide: Bool = false) async throws -> T {
        guard Self.languageCodes.contains(language) else { throw Failure.invalidQuery }
        #if targetEnvironment(simulator)
        if sampleTables == nil, let table = Self.fixtureTables?[path] {
            return try JSONDecoder().decode(type, from: JSONEncoder().encode(table))
        }
        #endif
        var url = URLComponents(string: "https://api.miracleparade.com")!
        url.path = "/v1/" + path
        url.queryItems = params + [URLQueryItem(name: "langs", value: language == "eng" ? "eng" : language + ",eng")]
        guard let address = url.url else { throw Failure.invalidQuery }
        if publicGuide {
            do {
                return try await guide(type, from: address, route: route).0
            } catch {
                try Task.checkCancellation()
                // An older English reading may be the only public table on this device.
                guard language != "eng", path != "search-index" else { throw error }
                if case Failure.rateLimited = error { throw error }
                url.queryItems = params + [URLQueryItem(name: "langs", value: "eng")]
                guard let english = url.url else { throw error }
                return try await guide(type, from: english, route: route).0
            }
        }
        let data = try await fetch(Self.request(address), route: route)
        return try JSONDecoder().decode(type, from: data)
    }

    /// Read one fixed whole public table. When the source cannot be reached, use the copy this device
    /// already holds and return its date so the answer can say how old it is.
    ///
    /// The address carries the table and the game language only. Never route a search, a typed name
    /// or anything from a bag or wardrobe through here.
    func wholeTable<T: Decodable & Sendable>(_ type: T.Type, path: String, route: String,
                                            language: String = "eng") async throws -> (table: T, savedAt: Date?) {
        guard Self.languageCodes.contains(language) else { throw Failure.invalidQuery }
        #if targetEnvironment(simulator)
        if sampleTables == nil, let tables = Self.fixtureTables {
            guard let table = tables[path] else { throw Failure.unavailable }
            return (try JSONDecoder().decode(type, from: JSONEncoder().encode(table)), nil)
        }
        #endif
        var url = URLComponents(string: "https://api.miracleparade.com")!
        url.path = "/v1/" + path
        url.queryItems = [URLQueryItem(name: "langs", value: language == "eng" ? "eng" : language + ",eng")]
        // The name index has one display language per table. Its English companion is read separately.
        if path == "search-index" { url.queryItems?.insert(.init(name: "lang", value: language), at: 0) }
        guard let address = url.url else { throw Failure.invalidQuery }
        do {
            let (table, date) = try await guide(type, from: address, route: route)
            return (table, date)
        } catch {
            try Task.checkCancellation()
            // An older English copy may be the only one on this device.
            guard language != "eng", path != "search-index" else { throw error }
            if case Failure.rateLimited = error { throw error }
            url.queryItems = [URLQueryItem(name: "langs", value: "eng")]
            guard let english = url.url else { throw error }
            let (table, date) = try await guide(type, from: english, route: route)
            return (table, date)
        }
    }

    /// Name the oldest saved copy an answer used, or nothing when every table was read just now.
    static func savedNotice(_ subject: String, dates: [Date?], check: String) -> String? {
        guard let oldest = dates.compactMap({ $0 }).min() else { return nil }
        return "\(subject) · Saved reference from \(oldest.ISO8601Format()). \(check)"
    }

    #if targetEnvironment(simulator)
    /// Synthetic whole tables by path for an isolated simulator journey, so the screens can be exercised
    /// and photographed without the public source. The value is decoded once per process.
    private static let fixtureTables: [String: FixtureValue]? = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["JOURNAL_TEST_PLAY_PLAN"] != nil, let fixture = environment["JOURNAL_TEST_GUIDE_TABLES"] else { return nil }
        return try? JSONDecoder().decode([String: FixtureValue].self, from: Data(fixture.utf8))
    }()

    /// Any JSON value, kept only to hand a fixture table back to the decoder that would have read the source.
    private enum FixtureValue: Codable, Sendable {
        case null, flag(Bool), integer(Int), number(Double), text(String), list([FixtureValue]), fields([String: FixtureValue])

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() { self = .null }
            else if let value = try? single.decode(Bool.self) { self = .flag(value) }
            else if let value = try? single.decode(Int.self) { self = .integer(value) }
            else if let value = try? single.decode(Double.self) { self = .number(value) }
            else if let value = try? single.decode(String.self) { self = .text(value) }
            else if let value = try? single.decode([FixtureValue].self) { self = .list(value) }
            else { self = .fields(try single.decode([String: FixtureValue].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var single = encoder.singleValueContainer()
            switch self {
            case .null: try single.encodeNil()
            case .flag(let value): try single.encode(value)
            case .integer(let value): try single.encode(value)
            case .number(let value): try single.encode(value)
            case .text(let value): try single.encode(value)
            case .list(let value): try single.encode(value)
            case .fields(let value): try single.encode(value)
            }
        }
    }
    #endif

    /// A table that flattens localized reward names while decoding needs the language
    /// alongside its original English fields for matching and saved task identities.
    func rewardGuide<T: Decodable & Sendable>(_ type: T.Type, from source: URL, language: String) async throws -> (T, Date?) {
        guard Self.languageCodes.contains(language) else { throw Failure.invalidQuery }
        if language == "eng" { return try await guide(type, from: source) }
        var address = URLComponents(url: source, resolvingAgainstBaseURL: false)!
        address.queryItems = [.init(name: "langs", value: language + ",eng")]
        guard let url = address.url else { throw Failure.invalidQuery }
        do {
            return try await guide(type, from: url, language: language)
        } catch {
            try Task.checkCancellation()
            return try await guide(type, from: source)
        }
    }

    /// Only fixed public guides can fall back to an older response. Never replay a search or a player reading.
    func guide<T: Decodable & Sendable>(_ type: T.Type, from address: URL, route: String = "datasets", language: String = "eng") async throws -> (T, Date?) {
        let request = Self.request(address)
        let decoder = JSONDecoder()
        decoder.userInfo[.gameLanguage] = language
        if savedOnly {
            let (data, date) = try savedResponse(for: request)
            return (try decoder.decode(type, from: data), date)
        }
        do {
            let data = try await guideData(request, address: address, route: route)
            try Task.checkCancellation()
            return (try decoder.decode(type, from: data), nil)
        } catch {
            try Task.checkCancellation()
            switch error {
            case Failure.rateLimited, Failure.unavailable:
                break
            case let issue as URLError where [.notConnectedToInternet, .timedOut, .networkConnectionLost,
                                              .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(issue.code):
                break
            default: throw error
            }
            guard let (data, stamp) = try? savedResponse(for: request),
                  let table = try? decoder.decode(type, from: data) else { throw error }
            return (table, stamp)
        }
    }

    private func savedResponse(for request: URLRequest) throws -> (Data, Date) {
        try Task.checkCancellation()
        guard let cached = session.configuration.urlCache?.cachedResponse(for: request),
              let http = cached.response as? HTTPURLResponse, http.statusCode == 200,
              let header = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased(),
              header.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "public" }),
              !header.contains("no-cache"), !header.contains("no-store"),
              !header.contains("must-revalidate"),
              let stamp = http.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate),
              stamp <= Date() else { throw Failure.unavailable }
        return (cached.data, stamp)
    }

    private func guideData(_ request: URLRequest, address: URL, route: String) async throws -> Data {
        if let sampleTables {
            guard let data = sampleTables[String(address.path.dropFirst(4))] else { throw Failure.missing }
            return data
        }
        #if targetEnvironment(simulator)
        if let tables = Self.fixtureTables {
            guard let table = tables[String(address.path.dropFirst(4))] else { throw Failure.unavailable }
            return try JSONEncoder().encode(table)
        }
        let environment = ProcessInfo.processInfo.environment
        if let roster = environment["JOURNAL_TEST_MOVE_IN"], environment["JOURNAL_TEST_PLAY_PLAN"] != nil {
            // The move-in guide reads four public tables. Keep the fixture offline even for missing tables.
            if address.path == "/v1/neighbor" { return Data(roster.utf8) }
            if address.path.hasPrefix("/v1/datasets/") { return Data(#"{"sections":[]}"#.utf8) }
            throw Failure.unavailable
        }
        #endif
        if let pending = pendingGuides[address] { return try await pending.value }
        let task = Task { try await fetch(request, route: route) }
        pendingGuides[address] = task
        defer { pendingGuides[address] = nil }
        return try await task.value
    }

    private static func httpDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value)
    }

    private static func request(_ address: URL) -> URLRequest {
        var request = URLRequest(url: address, timeoutInterval: 15)
        request.setValue("PetitPlanetMCP/0.1 (+https://github.com/Wolfsblvt/petit-mcp)", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        return request
    }

    private func fetch(_ request: URLRequest, route: String) async throws -> Data {
        if savedOnly { return try savedResponse(for: request).0 }
        if let sampleTables {
            guard let path = request.url?.path, let data = sampleTables[String(path.dropFirst(4))] else {
                throw Failure.missing
            }
            return data
        }
        // All catalogue reads are GETs. Retry a transient failure once, never a missing entry or a requested pause.
        for attempt in 0...1 {
            try Task.checkCancellation()
            if let date = resumeAt[route], date > Date() { throw Failure.rateLimited(date) }
            let response: (Data, URLResponse)
            do {
                response = try await session.data(for: request)
            } catch let error as URLError where attempt == 0 && [.timedOut, .networkConnectionLost].contains(error.code) {
                continue
            }
            guard let http = response.1 as? HTTPURLResponse else { throw Failure.unavailable }
            if http.statusCode == 200 { return response.0 }
            if http.statusCode == 404 { throw Failure.missing }
            let busy = [408, 429, 500, 502, 503, 504].contains(http.statusCode)
            if busy, let header = http.value(forHTTPHeaderField: "Retry-After") {
                let value = header.trimmingCharacters(in: .whitespaces)
                let date = Int(value).map { Date().addingTimeInterval(TimeInterval($0)) } ?? Self.httpDate(value)
                if let date, date > Date() {
                    resumeAt[route] = max(resumeAt[route] ?? date, date)
                    throw Failure.rateLimited(date)
                }
            }
            guard busy, attempt == 0 else {
                if http.statusCode == 429 { throw Failure.rateLimited(nil) }
                throw Failure.unavailable
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        throw Failure.unavailable
    }
}
