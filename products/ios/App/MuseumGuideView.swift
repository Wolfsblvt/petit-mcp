import PlanetCore
import SwiftUI

/// A report is an explicit observation from the selected planet and can be revised or forgotten.
struct MuseumGuideView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: CreatureGuide?
    @State private var plan: PlayGoals?
    @State private var query = ""
    @State private var selected: CreatureGuide.Creature?
    @State private var mark = MuseumDonation.Mark.notDonated
    @State private var source = MuseumDonation.Source.playerReport
    @State private var observed = Date.now
    @State private var notice: String?
    @State private var attempt = 0
    @State private var visible = 30

    var body: some View {
        GuidePage(.gallery, title: "Omni-Gallery") {
            if sample { Text("Sample planet · practice reports").font(.footnote).foregroundStyle(.secondary) }
            if let plan {
                Section {
                    // What the planet has reported so far is this page's answer.
                    GuideAnswer("\(plan.museumDonations.filter { $0.mark == .donated }.count) marked donated · \(plan.museumDonations.filter { $0.mark == .notDonated }.count) marked not donated") {
                        Text("Other creatures remain unknown. Omnidex discoveries do not confirm donations.").font(.footnote)
                    }
                    ForEach(plan.museumDonations.filter { query.isEmpty || $0.name.localizedStandardContains(query) }) { entry in
                        VStack(alignment: .leading) {
                            Text(entry.name).font(.headline)
                            Text(entry.mark == .donated ? String(localized: "Donated") : String(localized: "Not donated")).font(.subheadline)
                            Text(entry.source == .screenshot ? String(localized: "Reviewed screenshot") : String(localized: "Player report")).font(.caption)
                            if let date = entry.instant {
                                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                            Button("Forget mark", role: .destructive) {
                                Task { await forget(entry) }
                            }
                        }
                    }
                } header: {
                    GuideHeading("My donation reports")
                }
            }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if let guide, let plan {
                NavigationLink {
                    MuseumCatchTripView(guide: guide, plan: plan)
                } label: { GuideLinkLabel("Plan a catch trip", symbol: "fish") }
                Section {
                    let matches = guide.creatures.filter { query.isEmpty || $0.title.localizedStandardContains(query) || $0.id == query }
                    if matches.isEmpty { Text("No matching public creatures.") }
                    ForEach(matches.prefix(visible)) { creature in
                        Button {
                            mark = plan.museumDonations.first { $0.id == creature.id }?.mark ?? .notDonated
                            observed = .now
                            source = .playerReport
                            selected = creature
                        } label: {
                            VStack(alignment: .leading) {
                                Text(gameNames.name(creature.id, fallback: creature.title)).font(.headline)
                                Text(plan.museumDonations.first { $0.id == creature.id }.map { $0.mark == .donated ? String(localized: "Donated") : String(localized: "Not donated") } ?? String(localized: "Unknown"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .tint(GuidePagePalette.ink)
                        .accessibilityIdentifier("museum-mark-" + creature.id)
                        .disabled(scope.role == nil)
                    }
                    if matches.count > visible { Button("Show more creatures") { visible += 30 } }
                } header: {
                    GuideHeading("Find a creature to mark")
                }
            } else if notice == nil { ProgressView("Opening creature directory…") }
            else { Button("Try again") { attempt += 1 } }
        }
        .searchable(text: $query, prompt: Text("Creature name or ID"))
        .onChange(of: query) { _ in visible = 30 }
        .task(id: [String(attempt), gameNames.code]) {
            notice = nil
            do {
                plan = try await journal.read(scope)
                let result = sample ? try CreatureGuide.sample() : try await CreatureGuide.load(language: gameNames.code, copy: .player)
                try Task.checkCancellation()
                guide = result
            } catch { if !Task.isCancelled { notice = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") } }
        }
        .sheet(item: $selected) { creature in
            NavigationStack {
                Form {
                    Text(gameNames.name(creature.id, fallback: creature.title)).font(.headline)
                    Text(creature.id).font(.caption)
                    Picker("Visible mark", selection: $mark) {
                        Text("Donated").tag(MuseumDonation.Mark.donated)
                        Text("Not donated").tag(MuseumDonation.Mark.notDonated)
                    }
                    Picker("Observation source", selection: $source) {
                        Text("Player report").tag(MuseumDonation.Source.playerReport)
                        Text("Reviewed screenshot").tag(MuseumDonation.Source.screenshot)
                    }
                    DatePicker("Observed at", selection: $observed, in: ...Date.now)
                    Button("Save confirmed mark") { Task { await save(creature) } }
                    if let notice { Text(notice).foregroundStyle(.secondary) }
                }
                .navigationTitle("Confirm donation mark")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { selected = nil } } }
            }
        }
    }

    private func save(_ creature: CreatureGuide.Creature) async {
        guard let role = scope.role else { return }
        do {
            let entry = MuseumDonation(role: role, creature: creature, mark: mark, source: source, at: observed)
            let saved = try await journal.recordMuseumDonations([entry], in: scope)
            plan = try await journal.read(scope)
            notice = saved == 0 ? String(localized: "Existing same or newer mark retained.") : String(localized: "Saved \(creature.title).")
            selected = nil
        } catch { notice = String(localized: "Couldn’t save this mark. Review its date and any existing observation.") }
    }

    private func forget(_ entry: MuseumDonation) async {
        do {
            try await journal.forgetMuseumDonation(entry, in: scope)
            plan = try await journal.read(scope)
            notice = String(localized: "Donation status is now unknown.")
        } catch { notice = String(localized: "Couldn’t forget this mark. Reload the current observation.") }
    }
}

private struct MuseumCatchTripView: View {
    @Environment(\.gameNames) private var gameNames
    let guide: CreatureGuide
    let plan: PlayGoals
    @State private var conditions = CreatureGuide.Conditions()

    var body: some View {
        let outing = guide.outing(for: plan.museumOutingNotes(in: guide.directory), conditions: conditions)
        GuidePage(.catching, title: "Catch trip") {
            Section {
                Picker("Location", selection: $conditions.biome) {
                    Text("All locations").tag(nil as CreatureGuide.Biome?)
                    ForEach(CreatureGuide.Biome.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Season", selection: $conditions.season) {
                    Text("Unknown").tag(nil as CreatureGuide.Season?)
                    ForEach(CreatureGuide.Season.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
                }
                Picker("Weather", selection: $conditions.weather) {
                    Text("Unknown").tag(nil as CreatureGuide.Weather?)
                    ForEach(CreatureGuide.Weather.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
                }
                Picker("Hour in game", selection: $conditions.hour) {
                    Text("Unknown").tag(nil as Int?)
                    ForEach(0..<24, id: \.self) { Text("\($0):00").tag(Optional($0)) }
                }
            } header: {
                GuideHeading("Game conditions")
            }
            Section {
                if outing.targets.isEmpty { Text("No confirmed undonated targets matched the directory.") }
                ForEach(outing.targets) { creature in
                    VStack(alignment: .leading) {
                        Text(gameNames.name(creature.id, fallback: creature.title)).font(.headline)
                        Text(creature.clues(copy: .player)).font(.footnote)
                        if let count = plan.recordedIngredients.first(where: { $0.itemID == creature.id }) {
                            Text("\(count.quantity) counted · \(count.observedAt.formatted()) · \(count.sourceLabel(copy: .player))").font(.caption)
                            if let warning = plan.countWarning(count, ingredientID: creature.id, ingredientName: creature.title, copy: .player) {
                                Text(warning).font(.footnote)
                            }
                        } else { Text("Bag count unknown").font(.caption) }
                    }
                }
            } header: {
                GuideHeading("Confirmed not donated")
            }
            Section {
                ForEach(outing.stops) { stop in
                    VStack(alignment: .leading) {
                        Text(stop.title(copy: .player)).font(.headline)
                        Text(stop.summary(for: conditions, copy: .player)).font(.footnote)
                        if let unlock = stop.unlock { Text(unlock).font(.caption) }
                    }
                }
                if let later = outing.later { Text(later.suggestion(copy: .player)) }
                if let offline = guide.directory.offlineNotice { Text(offline).font(.footnote) }
                if let offline = guide.isletNotice { Text(offline).font(.footnote) }
                Text("Check current bag, access and catch conditions in game. Donation requires a separate confirmation.").font(.footnote)
            } header: {
                GuideHeading("Possible stops")
            }
        }
    }
}
