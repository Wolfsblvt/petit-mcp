import PlanetCore
import SwiftUI

extension CollectionVisit {
    /// The screen follows the app language. Keep the existing English spellings of source IDs.
    static func displayCategory(_ id: String) -> String {
        guard AdviceLanguage.player.usesLocalizedProse else { return id.capitalized }
        return playerCategory(id)
    }
}

/// The reading selects a category. The journal and guides supply actual names.
struct CollectionVisitLink: View {
    let categoryName: String
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool

    var body: some View {
        if let category = CollectionNote.Category(rawValue: categoryName) {
            switch category {
            case .dishes:
                NavigationLink("Discover a dish") {
                    DishDiscoveryView(journal: journal, scope: scope, sample: sample)
                }
            case .creatures:
                NavigationLink("Plan a creature outing") {
                    CreatureOutingView(journal: journal, scope: scope, sample: sample)
                }
            default:
                NavigationLink("My notes · \(category.displayTitle)") {
                    CollectionNotesView(journal: journal, scope: scope, sample: sample, category: category)
                }
            }
        }
    }
}

struct OmnidexView: View {
    let progress: OmnidexProgress
    @Binding var focus: CollectionFocus
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let readings: [PlanetReading]
    let sample: Bool
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        GuidePage(.collecting, title: "Omnidex progress") {
            NavigationLink {
                MuseumGuideView(journal: journal, scope: scope, sample: sample)
            } label: { GuideLinkLabel("Omni-Gallery donations", symbol: "building.columns") }
            Section {
                Picker("Collection focus", selection: Binding(get: { focus }, set: selectFocus)) {
                    ForEach(CollectionFocus.allCases, id: \.self) { Text($0.title).tag($0) }
                }.disabled(saving)
                if failed { Text("Couldn’t save the focus for this planet. Try again.") }
            } footer: {
                Text("Closest to finishing counts the discoveries left. Least explored compares the share collected in each category.")
            }
            NavigationLink("Find my next reward") {
                RewardVisit(readings: readings, journal: journal, scope: scope, sample: sample)
            }
            NavigationLink("My collection notes") { CollectionNotesView(journal: journal, scope: scope, sample: sample) }
            let unfinished = progress.unfinished(focus)
            if progress.categories.isEmpty { Text(String(localized: "This reading returned an empty category list. Check the Omnidex in game before choosing a collection.")) }
            if !unfinished.isEmpty {
                GuideSection("Unfinished") {
                    ForEach(unfinished, id: \.category) { visit in
                        VStack(alignment: .leading) {
                            LabeledContent(CollectionVisit.displayCategory(visit.category),
                                           value: String(localized: "\(visit.collected) of \(visit.total)", locale: PlayerLanguage.locale))
                            ProgressView(value: Double(visit.collected), total: Double(visit.total))
                                .accessibilityHidden(true)
                        }
                        CollectionVisitLink(categoryName: visit.category, journal: journal, scope: scope, sample: sample)
                    }
                }
            }
            categorySection(String(localized: "Complete"), progress.categories.filter { $0.remaining == 0 })
            categorySection(String(localized: "Counts to check"), progress.categories.filter { $0.remaining == nil })
            GuideSection("Reading") {
                Text(progress.source)
                Text(progress.observedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    @ViewBuilder private func categorySection(_ title: String, _ rows: [OmnidexProgress.Category]) -> some View {
        if !rows.isEmpty {
            GuideSection(title) {
                ForEach(rows) { row in LabeledContent(CollectionVisit.displayCategory(row.id), value: String(localized:
                        "\(row.collected.map(String.init) ?? String(localized: "Unknown")) of \(row.total.map(String.init) ?? String(localized: "unknown"))")) }
            }
        }
    }

    private func selectFocus(_ choice: CollectionFocus) {
        guard choice != focus, !saving else { return }
        saving = true
        failed = false
        Task { @MainActor in
            defer { saving = false }
            do {
                try await journal.setCollectionFocus(choice, in: scope)
                focus = choice
            } catch { failed = true }
        }
    }
}

struct RewardVisit: View {
    @Environment(\.gameNames) private var gameNames
    let readings: [PlanetReading]
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: OmnidexRewards?
    @State private var entered: [String: String] = [:]
    @State private var playerPlan: PlayGoals?
    @State private var draft: OmnidexRewards.Track?
    @State private var goalMoment: GoalMoment?
    @State private var saved = Set<String>()
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.collecting, title: "Omnidex rewards") {
            if let guide {
                let counts = entered.compactMapValues { Int($0) }.filter { $0.value >= 0 }
                let plan = guide.plan(role: scope.role, readings: readings, counts: counts, saved: playerPlan, prose: .player)
                Section {
                    if let notice = guide.offlineNotice(copy: .player) { Text(notice).font(.footnote) }
                    Text(advice(plan)).font(.headline)
                    ForEach(plan.nearest) { track in
                        trackRow(track)
                        if saved.contains(track.id) {
                            Text("Added to your play plan").foregroundStyle(.secondary)
                        } else {
                            Button("Plan a visit · \(CollectionVisit.displayCategory(track.id))") { draft = track }
                        }
                    }
                } header: {
                    GuideHeading(sample ? String(localized: "Sample rewards") : String(localized: "Closest known milestones"))
                } footer: {
                    Text("Choose one track. Your counts can’t confirm a specific discovery or a claimed reward.")
                }
                Section {
                    ForEach(OmnidexRewards.subgroups, id: \.self) { key in
                        LabeledContent(CollectionVisit.displayCategory(key)) {
                            TextField("", text: Binding(get: { entered[key] ?? "" }, set: { entered[key] = $0 }),
                                      prompt: Text("Unknown"))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        if entered[key]?.isEmpty == false && counts[key] == nil {
                            Text("Use a whole number starting at zero. This count is excluded.")
                        }
                    }
                } header: {
                    GuideHeading("Subgroup counts")
                } footer: {
                    Text("The Planet Card groups plants and creatures. Enter only the counts you know. These entries clear when you leave.")
                }
                let others = plan.tracks.dropFirst(plan.nearest.count)
                if !others.isEmpty {
                    GuideSection("Other known counts") {
                        ForEach(others) { track in trackRow(track) }
                    }
                }
                if let rank = plan.rank { GuideSection("Archivist") { Text(rank) } }
                if !plan.unknown.isEmpty {
                    Text("Missing counts · \(plan.unknown.map(CollectionVisit.displayCategory).formatted(.list(type: .and).locale(PlayerLanguage.locale)))").foregroundStyle(.secondary)
                }
                if !sample { Link("Miracle Parade · Omnidex", destination: OmnidexRewards.source) }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Opening reward table…") }
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                playerPlan = try await journal.read(scope)
                if sample {
                    guard let file = Bundle.main.url(forResource: "sample-omnidex", withExtension: "json") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    guide = try JSONDecoder().decode(OmnidexRewards.self, from: Data(contentsOf: file))
                } else {
                    let result = try await OmnidexRewards.load(language: gameNames.code)
                    try Task.checkCancellation()
                    guide = result
                }
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
        .goalMomentOffer($goalMoment, in: scope)
        .sheet(item: $draft) { track in
            PlayGoalEditor(goal: track.goal(sample: sample, reference: guide?.offlineNotice),
                           existing: false, journal: journal, scope: scope, sample: sample,
                           onFinish: { goalMoment = $0 },
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved.insert(track.id)
                           }, delete: {})
        }
    }

    private func advice(_ plan: OmnidexRewards.Plan) -> String {
        let categories = plan.nearest.map { CollectionVisit.displayCategory($0.id) }
        if !categories.isEmpty {
            let names = AdviceLanguage.player.usesLocalizedProse
                ? categories.formatted(.list(type: .or).locale(PlayerLanguage.locale))
                : categories.joined(separator: " or ")
            return String(localized: "Check \(names) for your closest known reward.")
        }
        if plan.tracks.isEmpty { return String(localized: "Enter a subgroup count to find a reward.") }
        return String(localized: "No higher milestone is listed for the known counts.")
    }

    private func trackRow(_ track: OmnidexRewards.Track) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let category = CollectionVisit.displayCategory(track.id)
            if let next = track.next, let gap = track.gap {
                Text("\(category) · \(track.current) of \(next) · \(gap) to go").font(.headline)
            } else {
                Text("\(category) · \(track.current) · Last listed milestone reached").font(.headline)
            }
            if !track.prizes.isEmpty { Text(track.prizes) }
            Text(track.displaySource).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
