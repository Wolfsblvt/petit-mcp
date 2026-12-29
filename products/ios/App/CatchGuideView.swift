import PlanetCore
import SwiftUI

/// “What can I catch?” as a page of its own. The planner that answers Sprout fills it, so the two never disagree.
struct CatchGuideView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var question: CatchGuide.Question
    /// The season this page filled in itself, and whether it is still looking that up.
    @State private var calendarSeason: CreatureGuide.Season?
    @State private var readingSeason: Bool
    @State private var hourChoice: HourChoice?
    @State private var server: BeforeResetGuide.Server?
    @State private var answered: Asked?
    @State private var hideMine = false
    @State private var head: CatchGuide.Answer?
    @State private var rows: [CatchGuide.Row] = []
    @State private var nextOffset: Int?
    @State private var loadingMore = false
    @State private var saving = false
    @State private var failure: String?
    @State private var attempt = 0

    /// Everything that changes the answer. A new value starts the list again from its first page.
    private struct Asked: Equatable {
        let question: CatchGuide.Question
        let needsServer: Bool
        let hideMine: Bool
        let attempt: Int
    }

    private enum HourChoice: Hashable {
        case now, hour(Int)
    }

    private var planetServer: BeforeResetGuide.Server? {
        scope.role.flatMap { BeforeResetGuide.Server(region: $0.server) }
    }

    private func asked(at date: Date) -> Asked {
        var question = question
        question.language = gameNames.code
        switch hourChoice {
        case .now?:
            // All supported servers are whole hours from UTC. Keep the question stable within the hour.
            let hourStart = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 3600) * 3600)
            question.clock = (planetServer ?? server).map { BeforeResetGuide.Clock($0, at: hourStart) }
            question.hour = question.clock?.hour
        case .hour(let hour)?: question.hour = hour
        case nil: question.hour = nil
        }
        return Asked(question: question, needsServer: hourChoice == .now && question.clock == nil,
                     hideMine: hideMine, attempt: attempt)
    }

    init(journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, question: CatchGuide.Question = .init()) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        _question = State(initialValue: question)
        _readingSeason = State(initialValue: !sample && question.season == nil)
        _hourChoice = State(initialValue: question.hour.map(HourChoice.hour) ?? (sample || question.season != nil ? nil : .now))
        _server = State(initialValue: sample ? nil : GameServerChoice.saved(for: scope))
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            page(for: asked(at: context.date))
        }
    }

    private func page(for asked: Asked) -> some View {
        let needsServer = asked.needsServer
        return GuidePage(.catching, title: "What can I catch?") {
            Section {
                GuideConditions {
                    GuideCondition("In-game hour", selection: $hourChoice, unset: "Any",
                                   choices: (sample ? [] : [.now]) + (0..<24).map(HourChoice.hour)) { choice in
                        switch choice {
                        case .now: Text("Now")
                        case .hour(let hour): Text("\(hour):00")
                        }
                    }
                    .accessibilityIdentifier("catch-hour")
                    if hourChoice == .now, planetServer == nil {
                        GuideCondition("Game server", selection: $server, unset: "Choose your server",
                                       choices: BeforeResetGuide.Server.allCases) { server in
                            Text(server.title())
                        }
                        .accessibilityIdentifier("catch-server")
                        .onChange(of: server) { GameServerChoice.save($0, for: scope) }
                    }
                    // The practice creatures name no kind.
                    if !sample {
                        GuideCondition("Kind", selection: $question.kind, unset: "Any",
                                       choices: CatchGuide.Kind.allCases) { Text($0.displayTitle) }
                            .accessibilityIdentifier("catch-kind")
                    }
                    GuideCondition("Place", selection: $question.habitat, unset: "Anywhere",
                                   choices: CreatureGuide.knownHabitats) { Text(CreatureGuide.habitatTitle($0, copy: .player)) }
                    GuideCondition("Region", selection: $question.region, unset: "Any",
                                   choices: CatchGuide.Region.allCases) { Text($0.title(copy: .player)) }
                    GuideCondition("Season", selection: $question.season, unset: "Any",
                                   choices: CreatureGuide.Season.allCases) { Text($0.displayTitle) }
                        .accessibilityIdentifier("catch-season")
                    GuideCondition("Weather", selection: $question.weather, unset: "Any",
                                   choices: CreatureGuide.Weather.allCases) { Text($0.displayTitle) }
                }
            } header: {
                GuideHeading(sample ? String(localized: "Sample conditions") : String(localized: "Catch conditions"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let calendarSeason, question.season == calendarSeason {
                        Text("The season comes from the public calendar. Change it if your game shows another.")
                            .accessibilityIdentifier("catch-calendar-season")
                    }
                    Text("Leave a choice on Any when you are not sure. Your choices are compared on this device.")
                }
            }
            if needsServer {
                Text("Choose your game server to see what’s listed for now.")
                    .accessibilityIdentifier("catch-choose-server")
            } else if let failure, answered == asked {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if !needsServer, answered == asked, let head {
                if !sample, let notice = head.notice(copy: .player) { Text(notice.withPlainDates).font(.footnote) }
                Section {
                    GuideAnswer(summary(head)) {
                        if let clock = head.question.clock {
                            let time = "\(clock.hour):00"
                            Text("\(time) in game · \(clock.server.title())")
                                .accessibilityIdentifier("catch-clock-hour")
                        } else if let hour = head.question.hour {
                            let time = "\(hour):00"
                            Text("\(time) in game").accessibilityIdentifier("catch-clock-hour")
                        }
                        if !sample, head.question.season == nil {
                            Text("Choose your season and weather to narrow this down.")
                        } else if !sample, head.question.weather == nil {
                            Text("Choose your weather to narrow this down.")
                        }
                        if let planet = planetCounts(head) { Text(planet) }
                    }
                    // “What leaves?” asks about the whole season, and the page still looks at one hour.
                    if head.question.goneNextSeason, head.question.season != nil, let hour = head.question.hour {
                        let time = "\(hour):00"
                        Text("This is only what’s out at \(time). More may leave that come at other hours.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Show every hour") { hourChoice = nil }
                            .accessibilityIdentifier("catch-every-hour")
                    }
                    if head.unmatchedNotes > 0 {
                        Text("\(head.unmatchedNotes) creature notes on this planet have a name the catalogue cannot place.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if rows.isEmpty { Text("Nothing listed matches. Set a choice back to Any to see more.") }
                } footer: {
                    if head.youHave == nil {
                        Text("Open a planet to tell what it still needs apart from what it has.")
                    }
                }
                // How the list is sorted and cut follows the answer, so the answer stays on the first screen.
                Section {
                    Toggle("Highest sell price first", isOn: $question.bestPaidFirst)
                    if question.season != nil {
                        Toggle("Only what leaves after this season", isOn: $question.goneNextSeason)
                            .accessibilityIdentifier("catch-leaving")
                    }
                    if scope.role != nil {
                        Toggle("Hide what this planet already has", isOn: $hideMine)
                            .accessibilityIdentifier("catch-hide-mine")
                    }
                }
                if head.youHave == nil {
                    if !rows.isEmpty { GuideSection("Listed catches") { ForEach(rows) { creature($0) } } }
                } else {
                    ForEach(Standing.allCases, id: \.self) { standing in
                        let group = rows.filter { Standing($0.status) == standing }
                        if !group.isEmpty {
                            Section {
                                ForEach(group) { row in
                                    GuideStampedRow(standing.mark, spoken: standing.heading) { creature(row) }
                                }
                            } header: {
                                GuideHeading(standing.heading)
                            } footer: {
                                if standing == .unmarked {
                                    Text("No collection note or gallery mark names these yet. An Omnidex total cannot tell which ones you have.")
                                }
                            }
                        }
                    }
                }
                if nextOffset != nil {
                    Button(loadingMore ? String(localized: "Reading more…") : String(localized: "Show more creatures")) { more(asked) }
                        .disabled(loadingMore)
                        .accessibilityIdentifier("catch-more")
                }
                Section {
                    NavigationLink {
                        CreatureSightingView(journal: journal, scope: scope, sample: sample)
                    } label: { GuideLinkLabel("What did I see?", symbol: "eye") }
                    if scope.role != nil {
                        NavigationLink {
                            CreatureOutingView(journal: journal, scope: scope, sample: sample)
                        } label: { GuideLinkLabel("Plan a creature outing", symbol: "map") }
                    }
                } footer: {
                    Text("Listings say where and when each creature can appear. A condition a listing leaves out has no listed limit, and the hour a window changes stays uncertain. Check conditions and access in game.")
                }
                if !sample {
                    Link("Community data from Miracle Parade", destination: URL(string: "https://miracleparade.com")!)
                }
            } else if !needsServer && (answered != asked || failure == nil) {
                ProgressView("Reading the creature list…")
            }
        }
        // What’s out now depends on the season too. Fill it in where the player can see and change it.
        .task {
            guard readingSeason else { return }
            let current = await CatchGuide.Question().resolvingSeason(using: .shared).season
            guard !Task.isCancelled else { return }
            if question.season == nil, let current {
                calendarSeason = current
                question.season = current
            }
            readingSeason = false
        }
        .task(id: readingSeason ? nil : asked) {
            guard !needsServer, !readingSeason else { return }
            failure = nil
            do {
                let answer = try await read(asked, offset: 0)
                try Task.checkCancellation()
                answered = asked
                head = answer
                rows = answer.rows
                nextOffset = answer.nextOffset
            } catch {
                guard !Task.isCancelled else { return }
                answered = asked
                head = nil
                failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
            }
        }
    }

    /// The three groups a planet's list is told apart by.
    private enum Standing: CaseIterable {
        case needed, unmarked, yours

        init?(_ status: CatchGuide.Status?) {
            switch status {
            case .newToYou?: self = .needed
            case .unknown?: self = .unmarked
            case .discovered?, .donated?: self = .yours
            case nil: return nil
            }
        }

        var heading: String {
            switch self {
            case .needed: return String(localized: "Still needed on this planet")
            case .unmarked: return String(localized: "No mark yet")
            case .yours: return String(localized: "Already on this planet")
            }
        }

        var mark: GuideMark {
            switch self {
            case .needed: return .needed
            case .unmarked: return .unmarked
            case .yours: return .yours
            }
        }
    }

    private func read(_ asked: Asked, offset: Int) async throws -> CatchGuide.Answer {
        // A planet's marks are joined on this device. Only the whole public creature table is requested.
        let plan = scope.role == nil ? nil : try await journal.read(scope)
        return try await CatchGuide.answer(asked.question, using: .shared, sample: sample, plan: plan,
                                           skipOnesIHave: asked.hideMine && plan != nil, offset: offset)
    }

    private func more(_ asking: Asked) {
        guard let offset = nextOffset, !loadingMore else { return }
        loadingMore = true
        Task { @MainActor in
            defer { loadingMore = false }
            do {
                let answer = try await read(asking, offset: offset)
                guard asking == answered, asking == asked(at: .now) else { return }
                rows += answer.rows
                nextOffset = answer.nextOffset
            } catch {
                guard asking == answered, asking == asked(at: .now) else { return }
                failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
            }
        }
    }

    private func summary(_ answer: CatchGuide.Answer) -> String {
        var parts = [String(localized: "\(answer.matching) creatures match", locale: PlayerLanguage.locale)]
        parts += CatchGuide.Kind.allCases.compactMap { kind in
            answer.byKind[kind].map { kind.displayCount($0) }
        }
        return parts.joined(separator: " · ")
    }

    private func planetCounts(_ answer: CatchGuide.Answer) -> String? {
        guard let counts = answer.youHave else { return nil }
        let yours = (counts[.discovered] ?? 0) + (counts[.donated] ?? 0)
        var parts = [String(localized: "Still needed \(counts[.newToYou] ?? 0)", locale: PlayerLanguage.locale), String(localized: "No mark yet \(counts[.unknown] ?? 0)", locale: PlayerLanguage.locale), String(localized: "Already yours \(yours)", locale: PlayerLanguage.locale)]
        if let left = answer.shownWithoutOnesYouHave { parts.append(String(localized: "\(left) shown", locale: PlayerLanguage.locale)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func creature(_ row: CatchGuide.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.name).font(.headline)
            let facts = [row.kind?.displayTitle, row.habitat.map { CreatureGuide.habitatTitle($0, copy: .player) }].compactMap { $0 }
            if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.subheadline) }
            if let fit = fit(row) { Text(fit).font(.subheadline) }
            if row.status == .donated { Text("Donated").font(.subheadline).foregroundStyle(.secondary) }
            else if row.status == .discovered { Text("Discovered").font(.subheadline).foregroundStyle(.secondary) }
            if let stars = row.sellPriceByStars {
                Text("Sell price by stars · \(stars)").font(.subheadline)
            } else if let price = row.sellPrice {
                Text("Sells for \(price.formatted()) \(GameMoney.name("Dough", language: gameNames.code)) at one star").font(.subheadline)
            }
            ForEach(row.windows(copy: .player), id: \.self) { window in
                Text("Listed · \(window)").font(.footnote).foregroundStyle(.secondary)
            }
            let clues = row.clues(copy: .player)
            if !clues.isEmpty {
                Text(clues.map { "\($0.label) · \($0.value)" }.joined(separator: "\n"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if scope.role != nil, row.status == .unknown {
                Button("Look for \(row.name)") { want(row) }
                    .buttonStyle(.bordered).disabled(saving)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// How the creature's best listed window compares with the chosen conditions.
    private func fit(_ row: CatchGuide.Row) -> String? {
        guard let fit = row.fit else { return nil }
        var notes: [String] = []
        if !row.unconfirmed.isEmpty {
            let unclear = row.unconfirmed.map { dimension in
                switch dimension {
                case "spawn_conditions": String(localized: "listing")
                case "season": String(localized: "season")
                case "hour": String(localized: "hour")
                case "weather": String(localized: "weather")
                default: dimension
                }
            }
            let list = PlayerLanguage.identifier.hasPrefix("en")
                ? unclear.joined(separator: ", ") : unclear.formatted(.list(type: .and).locale(PlayerLanguage.locale))
            notes.append(String(localized: "Could not compare the \(list)"))
        } else {
            switch fit {
            case .listed: notes.append(String(localized: "Listed for your choices"))
            case .open: notes.append(String(localized: "No limit listed"))
            case .unconfirmed: notes.append(String(localized: "Could not compare the listing"))
            }
        }
        if row.onlyInAskedSeason { notes.append(String(localized: "only this season")) }
        if row.onlyAtAskedTime { notes.append(String(localized: "only at certain hours")) }
        if row.onlyInAskedWeather { notes.append(String(localized: "only in this weather")) }
        return notes.joined(separator: " · ")
    }

    private func want(_ row: CatchGuide.Row) {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                _ = try await journal.recordCollection(row.name, category: .creatures, state: .wanted,
                                                       replacing: nil, in: scope, catalogueID: row.id)
                attempt += 1
            } catch {
                failure = String(localized: "Couldn’t confirm the change. Reload to check \(row.name).", locale: PlayerLanguage.locale)
            }
        }
    }
}

extension CreatureGuide.Season {
    var displayTitle: String {
        switch self {
        case .spring: String(localized: "Spring")
        case .summer: String(localized: "Summer")
        case .autumn: String(localized: "Autumn")
        case .winter: String(localized: "Winter")
        }
    }
}

extension CreatureGuide.Weather {
    var displayTitle: String {
        switch self {
        case .rain: String(localized: "Rain")
        case .snow: String(localized: "Snow")
        case .dry: String(localized: "Dry")
        }
    }
}

private extension CatchGuide.Kind {
    var displayTitle: String {
        switch self {
        case .fish: String(localized: "Fish")
        case .bug: String(localized: "Bugs")
        case .shore: String(localized: "Shore creatures")
        }
    }

    func displayCount(_ count: Int) -> String {
        let locale = PlayerLanguage.locale
        switch self {
        case .fish: return String(localized: "\(count) fish", locale: locale)
        case .bug: return String(localized: "\(count) bugs", locale: locale)
        case .shore: return String(localized: "\(count) shore creatures", locale: locale)
        }
    }
}
