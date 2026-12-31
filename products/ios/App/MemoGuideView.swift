import PlanetCore
import PlanetTools
import SwiftUI

struct MemoGuideView: View {
    @Environment(\.gameNames) private var gameNames
    private enum Draft: Identifiable {
        case goal(MemoGuide.Entry), request(MemoGuide.Entry)

        var id: String {
            switch self {
            case .goal(let entry): "goal-" + entry.id
            case .request(let entry): "request-" + entry.id
            }
        }
    }
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: MemoGuide?
    @State private var query: String
    @State private var neighbor: String
    @State private var failure: String?
    @State private var attempt = 0
    @State private var draft: Draft?
    @State private var saved = Set<String>()
    @State private var goalMoment: GoalMoment?

    init(journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, initialQuery: String = "", initialNeighbor: String = "") {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        _query = State(initialValue: initialQuery)
        _neighbor = State(initialValue: initialNeighbor)
    }

    var body: some View {
        GuidePage(.reference, title: "Memos and unlocks") {
            if scope.role != nil {
                NavigationLink("Neighbor requests") { NeighborRequestsView(journal: journal, scope: scope, sample: sample) }
            }
            Section {
                TextField("Memo or feature title", text: $query)
                TextField("Neighbor name", text: $neighbor)
            } footer: {
                Text(sample ? String(localized: "Sample stories and unlocks for practice.") :
                     String(localized: "Search by game name or English name on your device. Story clues may include later stages. Check your current objective in game."))
            }
            if let guide {
                let matches = guide.search(query, neighbor: neighbor, copy: .player)
                if matches.isEmpty { Text("No match. Try part of the title or the full Neighbor name.") }
                ForEach(matches) { item in
                    GuideSection(item.category(copy: .player)) {
                        Text(item.title).font(.headline)
                        Text(item.details).textSelection(.enabled)
                        if saved.contains(item.id) {
                            Text("Added to your play plan").foregroundStyle(.secondary)
                        } else {
                            Button("Plan “\(item.title)”") { draft = .goal(item) }
                        }
                        if scope.role != nil, item.category == "Neighbor Memo" {
                            Button("Report my current objective") { draft = .request(item) }
                        }
                    }
                }
                if !sample { Link("Miracle Parade · Memo guide", destination: MemoGuide.source) }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Opening Memo guide…") }
        }
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                let result = try await MemoGuide.load(using: sample ? .examples() : .shared, language: gameNames.code)
                try Task.checkCancellation()
                guide = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
        .sheet(item: $draft) { draft in
            switch draft {
            case .goal(let item):
                PlayGoalEditor(goal: item.goal(sample: sample), existing: false, journal: journal, scope: scope, sample: sample,
                               onFinish: { goalMoment = $0 },
                               save: { edited in
                                   _ = try await journal.save(edited, in: scope)
                                   saved.insert(item.id)
                               }, delete: {})
            case .request(let item):
                NeighborRequestEditor(journal: journal, scope: scope, memoTitle: item.title,
                                      neighbor: item.neighborNames.count == 1 ? item.neighborNames[0] : "",
                                      onFinish: sample ? nil : { goalMoment = $0 })
            }
        }
        .goalMomentOffer($goalMoment, in: scope)
    }
}

/// Browse public gameplay explanations without opening Sprout or connecting a planet.
struct GameGuidesView: View {
    private enum Topic: Equatable {
        case english(String)
        case localized(GameGuideSearch)
    }

    private struct Search: Equatable {
        let query: String
        let topic: Topic
        let id = UUID()
    }

    @State private var query = ""
    @State private var request: Search?
    @State private var completedQuery: String?
    @State private var passages: [CatalogueReader.GuidePassage] = []
    @State private var showsEnglish = false
    @State private var loading = false
    @State private var failure: String?

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool

    init(journal: PlayGoalJournal = .device, scope: PlayGoalScope = .personal, sample: Bool = false,
         openingOn: GameGuideSearch? = nil) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        if let openingOn {
            _request = State(initialValue: Search(query: "", topic: .localized(openingOn)))
            _loading = State(initialValue: true)
        }
    }

    private let englishSuggestions = ["Raise Neighbor Bond", "Unlock Vignettes", "How does the Luca Arbor work?"]
    private var language: GameLanguage { GameLanguage.preferred([PlayerLanguage.identifier]) }
    private var localizedSuggestions: [String]? { GameGuideSearch.examples(for: language) }
    private var suggestions: [String] { localizedSuggestions ?? englishSuggestions }

    private func suggestionTitle(_ suggestion: String) -> String {
        switch suggestion {
        case "Raise Neighbor Bond": String(localized: "Raise Neighbor Bond")
        case "Unlock Vignettes": String(localized: "Unlock Vignettes")
        case "How does the Luca Arbor work?": String(localized: "How does the Luca Arbor work?")
        default: suggestion
        }
    }

    var body: some View {
        GuideReadingPage(.reference, title: "Game guides") {
            VStack(alignment: .leading, spacing: 22) {
                if request == nil {
                    GuideHeading("What would you like to know?")
                    Text("Explore community explanations of the little things that make your planet tick.")
                        .foregroundStyle(.secondary)
                    GuidePaper {
                        ForEach(suggestions, id: \.self) { suggestion in
                            if suggestion != suggestions.first { Divider() }
                            Button {
                                query = suggestion
                                search(suggestion)
                            } label: {
                                GuidePaperRow(localizedSuggestions == nil ? suggestionTitle(suggestion) : suggestion,
                                              symbol: "magnifyingglass")
                            }
                        }
                    }
                    GuidePaper {
                        NavigationLink { GameCalendarView() } label: { GuidePaperRow("Seasons and crop calendar") }
                        Divider()
                        NavigationLink { GameEventCalendarView() } label: { GuidePaperRow("Event deadlines") }
                        Divider()
                        NavigationLink { GameNewsView() } label: { GuidePaperRow("Latest game announcements") }
                        Divider()
                        NavigationLink {
                            ReferenceTablesView(journal: journal, scope: scope, sample: sample)
                        } label: { GuidePaperRow("Gameplay reference tables") }
                    }
                }
                if loading { ProgressView("Finding guide passages…") }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try again") {
                        guard let request else { return }
                        self.failure = nil
                        loading = true
                        self.request = Search(query: request.query, topic: request.topic)
                    }
                }
                if let completedQuery {
                    if !completedQuery.isEmpty {
                        Text("Results for “\(completedQuery)”").font(.headline)
                    }
                    if passages.isEmpty {
                        Text("No matching passages. Try a different gameplay term.").foregroundStyle(.secondary)
                    } else if showsEnglish {
                        Text("These passages are in English.").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(passages.enumerated()), id: \.offset) { result in
                        let passage = result.element
                        GuidePaper {
                            Text(passage.title).font(.headline)
                            Text(passage.sentences).textSelection(.enabled)
                            if let source = passage.sourceURL {
                                Link(destination: source) { GuidePaperRow(passage.isGuide ? String(localized: "Read the full guide") : String(localized: "Open this page"), symbol: "arrow.up.right") }
                            }
                        }
                    }
                }
                Link("Community guides by Miracle Parade", destination: URL(string: "https://miracleparade.com/guides/life-guide")!)
                    .font(.footnote)
                Text("Miracle Parade receives only recognized gameplay terms. Your full search stays on this device.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .searchable(text: $query, prompt: Text("Ask about a game mechanic"))
        .onSubmit(of: .search) { search(query) }
        .task(id: request) {
            guard let request else { return }
            do {
                switch request.topic {
                case .english(let topic):
                    let matches = try await CatalogueReader.shared.searchGuides(topic)
                    try Task.checkCancellation()
                    let readable = matches.filter { !$0.sentences.isEmpty }
                    let kinds = [readable.filter(\.isGuide), readable.filter { !$0.isTableRow }, readable]
                    passages = kinds.first { !$0.isEmpty } ?? []
                case .localized(let topic):
                    let result = try await CatalogueReader.shared.searchGuides(topic)
                    try Task.checkCancellation()
                    passages = result.passages
                    showsEnglish = result.language == .eng && language != .eng
                }
                completedQuery = request.query
            } catch {
                guard !Task.isCancelled else { return }
                failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
            }
            loading = false
        }
    }

    private func search(_ text: String) {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        request = nil
        completedQuery = nil
        passages = []
        showsEnglish = false
        loading = false
        guard term.count <= 200 else {
            failure = String(localized: "Use at most 200 characters for a gameplay search.")
            return
        }
        let topic: Topic
        if let match = GameGuideSearch(term, language: language) {
            topic = .localized(match)
        } else if localizedSuggestions != nil {
            failure = String(localized: "Try a gameplay topic like fishing, cooking, or gifts.")
            return
        } else if let match = englishSuggestions.first(where: { $0 == term }) ?? CatalogueReader.publicGuideTopic(term) {
            topic = .english(match)
        } else {
            failure = String(localized: "Try a gameplay topic in English, such as Bond, cooking, or events.")
            return
        }
        failure = nil
        loading = true
        request = Search(query: term, topic: topic)
    }
}

private func calendarGameDate(_ date: Date) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.calendar = Calendar(identifier: .gregorian)
    format.dateFormat = "yyyy-MM-dd"
    return format.string(from: date)
}

/// Present the public schedule in game time with an explicit, editable game date.
struct GameCalendarView: View {
    var focusedReminder: ReminderOccasion?
    @Environment(\.gameNames) private var gameNames
    @State private var day = Date.now
    @State private var schedule: CatalogueReader.GameCalendar?
    @State private var leaving: [String] = []
    @State private var loadedDay: String?
    @State private var failure: String?
    @State private var attempt = 0

    private var gameDate: String { calendarGameDate(day) }

    var body: some View {
        GuideReadingPage(.season, title: "Game calendar") {
            VStack(alignment: .leading, spacing: 24) {
                GuidePaper {
                    DatePicker("In-game date", selection: $day, displayedComponents: .date)
                    Text("Use the date shown in your game. Rotation times are on the game server clock.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Divider()
                    NavigationLink { GameEventCalendarView(initialDate: day) } label: { GuidePaperRow("Event deadlines") }
                }
                if let focusedReminder { SavedOccasionSummary(occasion: focusedReminder) }
                if let schedule {
                    crops(schedule.market)
                    seasons(schedule.seasons)
                    if !leaving.isEmpty { GuidePaper { leavingSoon } }
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try again") { attempt += 1 }
                } else if loadedDay != gameDate {
                    ProgressView("Reading the calendar…")
                }
                Link("Miracle Parade · Public calendar", destination: URL(string: "https://miracleparade.com/calendar")!)
                Text("Featured crops are published rotation information. Check your market for actual bids before selling.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .task(id: [gameDate, String(attempt), gameNames.code]) {
            let requestedDay = gameDate
            failure = nil
            do {
                let result = try await CatalogueReader.shared.gameCalendar(starting: requestedDay)
                try Task.checkCancellation()
                schedule = result
                loadedDay = requestedDay
                // The rotations stay readable while the larger creature table loads.
                leaving = []
                if let running = result.seasons.first?.season {
                    leaving = try await CatchGuide.leavingReport(after: running, using: .shared, copy: .player, names: gameNames)
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
            }
        }
    }

    private func crops(_ market: [CatalogueReader.GameCalendar.Window]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GuideHeading("Featured Greenmarket crops")
            GuidePaper {
                if market.isEmpty { Text("No published crop windows from this date.") }
                ForEach(Array(market.enumerated()), id: \.offset) { entry in
                    if entry.offset > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.element.featuredCrops.map(gameNames.playerCropLabel).joined(separator: " · "))
                            .font(.headline)
                        dates(entry.element)
                    }
                }
            }
        }
    }

    private func seasons(_ seasons: [CatalogueReader.GameCalendar.Window]) -> some View {
        let running = CatalogueReader.GameCalendar.seasonsCoveringDay(in: seasons.compactMap(\.seasonReminder))
        return VStack(alignment: .leading, spacing: 10) {
            GuideHeading("Seasons")
            GuidePaper {
                if seasons.isEmpty { Text("No published season windows from this date.") }
                if running.count > 1 { Text("Two seasons touch this date. Choose the one shown in your game.").font(.footnote) }
                ForEach(Array(seasons.enumerated()), id: \.offset) { entry in
                    if entry.offset > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(seasonName(entry.element.season)).font(.headline)
                        dates(entry.element)
                        if let occasion = entry.element.seasonReminder,
                           running.contains(occasion), occasion.key != focusedReminder?.key {
                            CalendarReminderButton(occasion: occasion)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var leavingSoon: some View {
        if leaving.count > 1 {
            DisclosureGroup(leaving[0]) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(leaving.dropFirst(), id: \.self) { Text($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            }
        } else if let note = leaving.first {
            Text(note).foregroundStyle(.secondary)
        }
    }

    private func seasonName(_ season: String?) -> String {
        switch season?.lowercased() {
        case "spring": String(localized: "Spring")
        case "summer": String(localized: "Summer")
        case "autumn", "fall": String(localized: "Autumn")
        case "winter": String(localized: "Winter")
        case let other?: other.capitalized
        case nil: String(localized: "Unspecified season")
        }
    }

    private func dates(_ window: CatalogueReader.GameCalendar.Window) -> some View {
        let start = PlayerLanguage.publishedTime(window.start, showsYear: false)
        let end = PlayerLanguage.publishedTime(window.end, showsYear: false)
        return Text("\(start) to \(end)").font(.subheadline).foregroundStyle(.secondary)
    }
}

/// Published event dates are intentionally separate from the game-server crop clock and the player's claimed rewards.
struct GameEventCalendarView: View {
    @Environment(\.gameNames) private var gameNames
    let focusedReminder: ReminderOccasion?
    private let focusedEvent: (day: String, id: String)?
    @State private var day: Date
    @State private var calendar: CatalogueReader.EventCalendar?
    @State private var loadedDay: String?
    @State private var failure: String?
    @State private var attempt = 0

    init(initialDate: Date = .now, focusedReminder: ReminderOccasion? = nil) {
        _day = State(initialValue: initialDate)
        self.focusedReminder = focusedReminder
        focusedEvent = nil
    }

    /// Open the source day with the selected event ahead of the other windows.
    init(publishedDay: String, focusedEventID: String?) {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        _day = State(initialValue: format.date(from: publishedDay) ?? .now)
        focusedReminder = nil
        focusedEvent = focusedEventID.map { (publishedDay, $0) }
    }
    private var gameDate: String { calendarGameDate(day) }

    var body: some View {
        GuideReadingPage(.season, title: "Event deadlines") {
            VStack(alignment: .leading, spacing: 20) {
                GuidePaper { DatePicker("In-game date", selection: $day, displayedComponents: .date) }
                if let focusedReminder { SavedOccasionSummary(occasion: focusedReminder) }
                if let calendar, let loadedDay {
                    if calendar.weekDeadlineCount == 0 {
                        Text("No published deadlines in the next 7 game days.").font(.guideAnswerLead)
                    } else {
                        let count = calendar.weekDeadlineCount
                        Text(count == 1 ? String(localized: "1 published deadline in the next 7 game days.")
                             : String(localized: "\(count) published deadlines in the next 7 game days.", locale: PlayerLanguage.locale))
                            .font(.guideAnswerLead)
                    }
                    if calendar.events.isEmpty { Text("No published event windows from this date.") }
                    ForEach(calendar.events) { event in
                        GuidePaper { eventDetails(event, on: loadedDay) }
                    }
                    if !calendar.activities.isEmpty {
                        Text(calendar.activities[0].parentTitle).font(.guideAnswerLead)
                        Text("Event deadlines").font(.subheadline).foregroundStyle(.secondary)
                        ForEach(calendar.activities) { activity in
                            let facts = activity.localized(gameNames.language)
                            GuidePaper {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(facts.title).font(.headline)
                                    Text("\(activity.start)–\(activity.end) · \(facts.serverTime)")
                                        .font(.subheadline.weight(.semibold))
                                    Text(facts.action).font(.subheadline)
                                    if let link = activity.announcementURL {
                                        Link("Read announcement", destination: link).font(.subheadline)
                                    }
                                }
                            }
                        }
                    }
                    let shownEvents = calendar.events.count + calendar.activities.count
                    if calendar.totalMatching > shownEvents {
                        Text("Showing \(shownEvents) of \(calendar.totalMatching) published events.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try again") { attempt += 1 }
                } else if loadedDay != gameDate {
                    ProgressView("Reading event dates…")
                }
                Link("Miracle Parade · Published events", destination: ReferenceTable.source("events"))
                Text("Date-only endings have no exact cutoff time. Confirm the announcement for the correct server and time zone. Check the game for your eligibility and claims.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .task(id: [gameDate, String(attempt), gameNames.code]) {
            let requestedDay = gameDate
            let focusedID = focusedEvent?.day == requestedDay ? focusedEvent?.id : nil
            failure = nil
            do {
                let result = try await CatalogueReader.shared.eventCalendar(starting: requestedDay, language: gameNames.code,
                                                                           focusedEventID: focusedID)
                try Task.checkCancellation()
                calendar = result
                loadedDay = requestedDay
            } catch {
                guard !Task.isCancelled else { return }
                failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
            }
        }
    }

    private func eventDetails(_ event: CatalogueReader.EventWindow, on day: String) -> some View {
        let start = PlayerLanguage.publishedTime(event.start)
        let ending = event.end.map { PlayerLanguage.publishedTime($0) }
        let now = Date.now
        let upcoming = event.upcoming(on: day, at: day == calendarGameDate(now) ? now : nil)
        return VStack(alignment: .leading, spacing: 7) {
            Text(upcoming ? String(localized: "Upcoming · Starts \(start)") : String(localized: "Started \(start)"))
                .font(.caption).foregroundStyle(.secondary)
            Text(event.playerTitle(in: gameNames.language)).font(.headline)
            Text(ending.map { String(localized: "Ends \($0)", locale: PlayerLanguage.locale) } ?? event.endingLabel(copy: .player))
                .font(.subheadline.weight(.semibold))
            if let own = event.end.flatMap({ PlayerLanguage.ownClock($0) }) {
                Text("That’s \(own) where you are.").font(.subheadline)
                    .accessibilityIdentifier("event-own-clock")
            }
            if let timing = event.supplementalTiming { Text(timing).font(.subheadline) }
            if let reward = event.rewardSummary { Text(reward).font(.subheadline) }
            if let link = event.announcementURL { Link("Read announcement", destination: link).font(.subheadline) }
            if let occasion = event.reminder, occasion.key != focusedReminder?.key,
               occasion.publishedDay >= ReminderOccasion.dayText(.now) {
                CalendarReminderButton(occasion: occasion)
            }
        }
    }
}

/// Source-linked announcements are available without a game sign-in.
struct GameNewsView: View {
    @Environment(\.gameNames) private var gameNames
    @State private var announcements: [CatalogueReader.Announcement]?
    @State private var failure: String?

    var body: some View {
        GuideReadingPage(.reference, title: "Game news") {
            VStack(alignment: .leading, spacing: 22) {
                Text("From the Starsea").font(.largeTitle.bold())
                Text("Recent official notices, indexed by Miracle Parade.")
                    .foregroundStyle(.secondary)
                if let announcements {
                    if announcements.isEmpty { Text("No announcements available right now.") }
                    ForEach(announcements) { announcement in
                        GuidePaper {
                            Text(PlayerLanguage.publishedTime(announcement.date) + (kind(of: announcement).map { " · " + $0 } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                            if let url = announcement.officialURL {
                                Link(destination: url) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(announcement.headline(in: gameNames.code)).font(.title3.weight(.semibold))
                                        Spacer()
                                        Image(systemName: "arrow.up.right").font(.footnote)
                                    }
                                }
                            }
                            if let summary = announcement.communitySummary, !summary.isEmpty {
                                Text(summary).font(.subheadline)
                                Text("Community summary").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try again") { Task { await refresh() } }
                } else if announcements == nil {
                    ProgressView("Reading recent announcements…")
                }
                Link("Official Petit Planet news", destination: URL(string: "https://planet.hoyoverse.com/en-us/news")!)
                    .font(.footnote)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func kind(of announcement: CatalogueReader.Announcement) -> String? {
        switch announcement.category {
        case "notice": String(localized: "Notice")
        case "event": String(localized: "Event")
        case "guide": String(localized: "Guide")
        case let other: other?.capitalized
        }
    }

    private func refresh() async {
        failure = nil
        do {
            let latest = try await CatalogueReader.shared.recentNews(limit: 20)
            try Task.checkCancellation()
            announcements = latest
        } catch {
            guard !Task.isCancelled else { return }
            failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
        }
    }
}

/// The same public data index available to Sprout is browsable without a model.
/// Inspect dated public code reports, then open a code on the official site.
struct RedeemCodesView: View {
    @State private var table: RedeemCodes?
    @State private var query = ""
    @State private var includeClosed = false
    @State private var issue: String?

    var body: some View {
        GuidePage(.season, title: "Redeem codes") {
            Section {
                TextField("Find a code", text: $query)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Toggle("Show expired and fully claimed", isOn: $includeClosed)
            }
            if let table {
                let search = query.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let entries = table.entries(includeClosed: includeClosed || !search.isEmpty)
                    .filter { search.isEmpty || $0.code.contains(search) }
                if let cachedAt = table.cachedAt {
                    Text("Saved reference from \(cachedAt.formatted()).").foregroundStyle(.secondary)
                }
                if entries.isEmpty { Text("No matching codes in the catalogue.") }
                ForEach(RedeemCodes.Status.allCases, id: \.self) { status in
                    let group = entries.filter { $0.status == status }
                    if !group.isEmpty {
                        GuideSection(status.title(copy: .player)) {
                            ForEach(group) { entry in codeRow(entry) }
                        }
                    }
                }
            } else if let issue {
                Section {
                    Text(issue)
                    Button("Try again") { Task { await load() } }
                }
            } else {
                ProgressView("Opening redeem codes…")
            }
            Section {
                Text(RedeemCodes.coverage(copy: .player))
                Link("Miracle Parade · Code list", destination: RedeemCodes.guide)
                Link("Official redemption page", destination: RedeemCodes.official)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .task { if table == nil { await load() } }
        .refreshable { await load() }
    }

    private func codeRow(_ entry: RedeemCodes.Entry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(entry.code).font(.headline.monospaced()).textSelection(.enabled)
            if let reward = entry.reward { Text(reward) }
            Text(entry.deadlineLabel(copy: .player))
            if let checked = entry.checkedOn { Text("Last checked \(checked)") }
            if let verified = entry.verifiedOn { Text("Last worked \(verified)") }
            if let url = entry.redeemURL { Link("Open official redemption", destination: url) }
        }
    }

    private func load() async {
        issue = nil
        do {
            let result = try await RedeemCodes.load()
            guard !Task.isCancelled else { return }
            table = result
        } catch {
            if !Task.isCancelled {
                table = nil
                issue = String(localized: "Couldn’t load the code list. You can still open the official redemption page.")
            }
        }
    }
}

struct ReferenceTablesView: View {
    @Environment(\.gameNames) private var gameNames
    @State private var listings: [ReferenceTable.Listing]?
    @State private var query = ""
    @State private var failure: String?
    @State private var attempt = 0

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool

    init(journal: PlayGoalJournal = .device, scope: PlayGoalScope = .personal, sample: Bool = false) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
    }

    var body: some View {
        GuidePage(.reference, title: "Reference tables") {
            if scope.role != nil {
                NavigationLink("Omni-Gallery donation progress") {
                    MuseumGuideView(journal: journal, scope: scope, sample: sample)
                }
            }
            if let listings {
                let results = ReferenceTable.filter(listings, query: query)
                if results.isEmpty { Text("No matching reference tables.").foregroundStyle(.secondary) }
                ForEach(results) { listing in
                    NavigationLink {
                        ReferenceRowsView(listing: listing, journal: journal, scope: scope, sample: sample)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(listing.name(language: gameNames.code)).font(.headline)
                            let detail = listing.detail(language: gameNames.code)
                            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .padding(.vertical, 5)
                    }
                }
            } else if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Opening public reference tables…") }
        }
        .searchable(text: $query, prompt: Text("Find a table"))
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do { listings = try await CatalogueReader.shared.referenceTables(language: gameNames.code) }
            catch { if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") } }
        }
    }
}

private struct ReferenceRowsView: View {
    @Environment(\.gameNames) private var gameNames
    private struct SetupDraft: Identifiable {
        let goal: PlayGoal
        let matchID: String
        var id: UUID { goal.id }
    }
    let listing: ReferenceTable.Listing
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var table: ReferenceTable?
    @State private var query = ""
    @State private var section: String?
    @State private var visible = 12
    @State private var failure: String?
    @State private var attempt = 0
    @State private var readAt: Date?
    @State private var draft: SetupDraft?
    @State private var goalMoment: GoalMoment?
    @State private var saved: Set<String> = []
    @State private var playerPlan: PlayGoals?
    @State private var compareBag = true

    var body: some View {
        GuideReadingPage(.reference, title: listing.name(language: gameNames.code)) {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let table {
                    if !table.displayDetail.isEmpty { Text(table.displayDetail).foregroundStyle(.secondary) }
                    if table.sectionIDs.count > 1 {
                        Picker("Table section", selection: $section) {
                            Text("All sections").tag(nil as String?)
                            ForEach(table.sectionIDs, id: \.self) { id in Text(table.displaySection(id)).tag(Optional(id)) }
                        }
                    }
                    if listing.key == "vignettes" {
                        Toggle("Rank by my saved bag", isOn: $compareBag)
                        if playerPlan == nil { Text("Saved bag unavailable. Showing the public reference.").foregroundStyle(.secondary) }
                        else { Text("Counts are dated. Check flexible categories, placement and progress in game.").font(.footnote) }
                    }
                    let ranked = listing.key == "vignettes" && compareBag ? playerPlan.map { table.vignetteCandidates(in: $0, query: query, copy: .player) } : nil
                    let candidates = ranked?.filter { section == nil || $0.match.section == section }
                    let matches = candidates?.map(\.match) ?? table.matches(query: query, section: section)
                    Text("\(matches.count) matching entries").font(.footnote).foregroundStyle(.secondary)
                    ForEach(matches.prefix(visible)) { match in
                        GuidePaper {
                            Text(match.displaySection).font(.caption).foregroundStyle(.secondary)
                            if let candidate = candidates?.first(where: { $0.id == match.id }) {
                                Text(candidate.summary(copy: .player)).font(.headline)
                                ForEach(candidate.playerEvidence, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                            }
                            ForEach(match.displayFields) { field in
                                let value = field.displayValue(copy: .player)
                                if field.id == match.displayFields.first?.id {
                                    Text(value).font(.headline)
                                } else {
                                    Text("\(field.displayLabel): \(value)").font(.subheadline)
                                }
                            }
                            if listing.key == "vignettes", !sample, let readAt,
                               let goal = match.vignetteGoal(readAt: readAt, language: gameNames.code, copy: .player) {
                                if let setup = goal.setup, !setup.gatheringTargets.isEmpty {
                                    NavigationLink("Acquisition and crafting") {
                                        VignetteAcquisitionView(setup: setup, journal: journal, scope: scope)
                                    }
                                }
                                if saved.contains(match.id) {
                                    Text("Added to your play plan").font(.footnote).foregroundStyle(.secondary)
                                } else {
                                    Button("Plan this setup") { draft = SetupDraft(goal: goal, matchID: match.id) }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                        .textSelection(.enabled)
                    }
                    if matches.count > visible {
                        Button("Show more entries") { visible += 12 }
                    }
                    Link("Read the full table on Miracle Parade", destination: listing.source)
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try again") { attempt += 1 }
                } else { ProgressView("Reading \(listing.name(language: gameNames.code))…") }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .searchable(text: $query, prompt: Text("Search this table"))
        .onChange(of: query) { _ in visible = 12 }
        .onChange(of: section) { _ in visible = 12 }
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            if listing.key == "vignettes" { playerPlan = try? await journal.read(scope) }
            do {
                let result = try await CatalogueReader.shared.referenceTable(listing.key, language: gameNames.code)
                try Task.checkCancellation()
                table = result
                readAt = .now
            }
            catch { if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") } }
        }
        .sheet(item: $draft) { entry in
            PlayGoalEditor(goal: entry.goal, existing: false, journal: journal, scope: scope, sample: sample,
                           onFinish: { goalMoment = $0 },
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved.insert(entry.matchID)
                           }, delete: {})
        }
        .goalMomentOffer($goalMoment, in: scope)
    }
}

private struct VignetteAcquisitionView: View {
    let setup: SavedSetup
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @Environment(\.gameNames) private var gameNames
    @State private var comparison: String?
    @State private var crafts: [RecipeGuide.CraftLead]?
    @State private var comparisonError: String?
    @State private var craftError: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.reference, title: setup.referenceName ?? String(localized: "Acquisition")) {
            GuideSection("Gather or buy") {
                if let comparison { Text(comparison).textSelection(.enabled) }
                else if let comparisonError { Text(comparisonError) }
                else { ProgressView("Checking the recorded bag…") }
            }
            GuideSection("Published crafting recipes") {
                if let crafts {
                    if crafts.isEmpty { Text("No matching recipe outputs listed.") }
                    ForEach(crafts) { recipe in
                        NavigationLink(recipe.title) {
                            CatalogueRecipeView(recipeID: recipe.id, slug: recipe.slug, journal: journal, scope: scope)
                        }
                    }
                    Text("Open a recipe to compare its materials. Check unlocks and current bag before crafting.").font(.footnote)
                } else if let craftError { Text(craftError) }
                else { ProgressView("Finding public recipe outputs…") }
            }
            if comparisonError != nil || craftError != nil { Button("Try again") { attempt += 1 } }
            Text("Flexible categories need a player-confirmed choice. No counts or progress changed.").font(.footnote)
        }
        // A new language can start without names. Compare again once they have been downloaded.
        .task(id: [String(attempt), gameNames.code, String(gameNames.isEmpty)]) {
            comparisonError = nil
            craftError = nil
            do {
                let plan = try await journal.read(scope)
                if AdviceLanguage.player.usesLocalizedProse {
                    comparison = try await RecipeGuide.shared.gathering(targets: setup.gatheringTargets, in: plan,
                                                                        gameNames: gameNames, copy: .player)
                } else {
                    comparison = try await RecipeGuide.shared.gathering(targets: setup.gatheringTargets, in: plan)
                }
            } catch { if !Task.isCancelled { comparisonError = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") } }
            do {
                crafts = try await RecipeGuide.shared.craftingRecipes(for: Set(setup.gatheringTargets.keys))
            } catch { if !Task.isCancelled { craftError = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") } }
        }
    }
}
