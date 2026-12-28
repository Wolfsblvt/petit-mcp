import PlanetCore
import SwiftUI

/// “What can I catch?” as a page of its own. The planner that answers Sprout fills it, so the two never disagree.
struct CatchGuideView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var question: CatchGuide.Question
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
        let hideMine: Bool
        let language: String
        let attempt: Int
    }

    private var asked: Asked {
        var question = question
        question.language = gameNames.code
        return Asked(question: question, hideMine: hideMine, language: gameNames.code, attempt: attempt)
    }

    init(journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, question: CatchGuide.Question = .init()) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        _question = State(initialValue: question)
    }

    var body: some View {
        GuidePage(.catching, title: "What can I catch?") {
            Section {
                GuideConditions {
                    // The practice creatures name no kind.
                    if !sample {
                        GuideCondition("Kind", selection: $question.kind, unset: "Any",
                                       choices: CatchGuide.Kind.allCases) { Text($0.title) }
                            .accessibilityIdentifier("catch-kind")
                    }
                    GuideCondition("Place", selection: $question.habitat, unset: "Anywhere",
                                   choices: CreatureGuide.knownHabitats) { Text(CreatureGuide.habitatTitle($0)) }
                    GuideCondition("Region", selection: $question.region, unset: "Any",
                                   choices: CatchGuide.Region.allCases) { Text($0.title) }
                    GuideCondition("Season", selection: $question.season, unset: "Any",
                                   choices: CreatureGuide.Season.allCases) { Text($0.rawValue.capitalized) }
                        .accessibilityIdentifier("catch-season")
                    GuideCondition("Weather", selection: $question.weather, unset: "Any",
                                   choices: CreatureGuide.Weather.allCases) { Text($0.rawValue.capitalized) }
                    GuideCondition("In-game hour", selection: $question.hour, unset: "Any",
                                   choices: Array(0..<24)) { hour in Text("\(hour):00") }
                }
            } header: {
                GuideHeading(sample ? "Sample conditions" : "In your game right now")
            } footer: {
                Text("Leave a choice on Any when you are not sure. Your choices are compared on this device.")
            }
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let head {
                if !sample, let notice = head.notice { Text(notice.withPlainDates).font(.footnote) }
                Section {
                    GuideAnswer(summary(head)) {
                        if let planet = planetCounts(head) { Text(planet) }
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
                    Button(loadingMore ? "Reading more…" : "Show more creatures", action: more)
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
            } else if failure == nil {
                ProgressView("Reading the creature list…")
            }
        }
        .task(id: asked) {
            failure = nil
            do {
                let answer = try await read(asked, offset: 0)
                try Task.checkCancellation()
                head = answer
                rows = answer.rows
                nextOffset = answer.nextOffset
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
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
            case .needed: return "Still needed on this planet"
            case .unmarked: return "No mark yet"
            case .yours: return "Already on this planet"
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

    private func more() {
        guard let offset = nextOffset, !loadingMore else { return }
        let asking = asked
        loadingMore = true
        Task { @MainActor in
            defer { loadingMore = false }
            do {
                let answer = try await read(asking, offset: offset)
                guard asking == asked else { return }
                rows += answer.rows
                nextOffset = answer.nextOffset
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func summary(_ answer: CatchGuide.Answer) -> String {
        var parts = [answer.matching == 1 ? "1 creature matches" : "\(answer.matching) creatures match"]
        parts += CatchGuide.Kind.allCases.compactMap { kind in answer.byKind[kind].map { "\($0) \(kind.title.lowercased())" } }
        return parts.joined(separator: " · ")
    }

    private func planetCounts(_ answer: CatchGuide.Answer) -> String? {
        guard let counts = answer.youHave else { return nil }
        let yours = (counts[.discovered] ?? 0) + (counts[.donated] ?? 0)
        var parts = ["Still needed \(counts[.newToYou] ?? 0)", "No mark yet \(counts[.unknown] ?? 0)", "Already yours \(yours)"]
        if let left = answer.shownWithoutOnesYouHave { parts.append("\(left) shown") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func creature(_ row: CatchGuide.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.name).font(.headline)
            let facts = [row.kind?.title, row.habitat.map(CreatureGuide.habitatTitle)].compactMap { $0 }
            if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.subheadline) }
            if let fit = fit(row) { Text(fit).font(.subheadline) }
            if row.status == .donated { Text("Donated").font(.subheadline).foregroundStyle(.secondary) }
            else if row.status == .discovered { Text("Discovered").font(.subheadline).foregroundStyle(.secondary) }
            if let stars = row.sellPriceByStars {
                Text("Sell price by stars · " + stars).font(.subheadline)
            } else if let price = row.sellPrice {
                Text("Sells for \(price.formatted()) \(GameMoney.name("Dough", language: gameNames.code)) at one star").font(.subheadline)
            }
            ForEach(row.windows, id: \.self) { window in
                Text("Listed · " + window).font(.footnote).foregroundStyle(.secondary)
            }
            if !row.clues.isEmpty {
                Text(row.clues.map { "\($0.label) · \($0.value)" }.joined(separator: "\n"))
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
            let unclear = row.unconfirmed.map { $0 == "spawn_conditions" ? "listing" : $0 }
            notes.append("Could not compare the " + unclear.joined(separator: ", "))
        } else {
            switch fit {
            case .listed: notes.append("Listed for your choices")
            case .open: notes.append("No limit listed")
            case .unconfirmed: notes.append("Could not compare the listing")
            }
        }
        if row.onlyInAskedSeason { notes.append("only this season") }
        if row.onlyAtAskedTime { notes.append("only at this hour") }
        if row.onlyInAskedWeather { notes.append("only in this weather") }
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
                failure = "Couldn’t confirm the change. Reload to check \(row.name)."
            }
        }
    }
}
