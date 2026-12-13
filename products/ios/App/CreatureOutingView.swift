import PlanetCore
import SwiftUI

/// Changing the hour or weather recalculates the route locally against the loaded catalogue.
struct CreatureOutingView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: CreatureGuide?
    @State private var plan: PlayGoals?
    @State private var lastCatch: CollectionNote?
    @FocusState private var searching: Bool
    @FocusState private var filtering: Bool
    @State private var conditions: CreatureGuide.Conditions
    @State private var query = ""
    @State private var wantedQuery: String
    @State private var error: String?
    @State private var attempt = 0
    @State private var saving = false

    init(journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, clue: String = "",
         conditions: CreatureGuide.Conditions = .init()) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        _wantedQuery = State(initialValue: clue)
        _conditions = State(initialValue: conditions)
    }

    var body: some View {
        List {
            if let error {
                Section {
                    Text(error)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let guide, let plan {
                let wanted = plan.wantedCreatures(matching: wantedQuery)
                let outing = guide.outing(for: wanted, conditions: conditions)
                Section {
                    TextField("Find a creature by name", text: $query)
                        .focused($searching)
                    if !query.isEmpty {
                        let found = guide.creatures.filter { $0.title.localizedCaseInsensitiveContains(query) }
                        if found.isEmpty { Text("No matching English names.") }
                        ForEach(found) { creature in
                            VStack(alignment: .leading) {
                                Text(creature.title).font(.headline)
                                Text(creature.clues).font(.subheadline)
                                if let note = plan.collectionEntry(named: creature.title, category: .creatures) {
                                    Text(note.state.rawValue.capitalized).foregroundStyle(.secondary)
                                } else {
                                    Button("Look for \(creature.title)") {
                                        record(creature.title, as: .wanted, replacing: nil)
                                    }.disabled(saving)
                                }
                            }
                        }
                    }
                } header: {
                    Text(sample ? "Sample creatures" : "Find a target")
                } footer: {
                    Text("Add a creature to this planet’s wanted list. Search and matching happen on this device.")
                }
                if !wanted.isEmpty || !wantedQuery.isEmpty {
                    Section("On your wanted list") {
                        TextField("Wanted creature or clue", text: $wantedQuery)
                            .focused($filtering)
                        if !wantedQuery.isEmpty {
                            if wanted.isEmpty { Text("No wanted creatures match this search.") }
                            Button("Show all wanted creatures") {
                                filtering = false
                                wantedQuery = ""
                            }
                        }
                    }
                }
                if !outing.targets.isEmpty {
                    filters
                    Section {
                        if outing.stops.isEmpty { Text("No matching stops listed. Check the habitats below.") }
                        ForEach(outing.stops) { stop in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(stop.title).font(.headline)
                                Text(stop.summary(for: conditions))
                                if let unlock = stop.unlock { Text(unlock).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    } header: { Text(conditions.includesIslets ? "Possible islet stops" : "Possible catches here") } footer: {
                        if conditions.includesIslets {
                            Text("Stops with more matches come first. Other possible catches break ties. Check access in game.")
                        }
                        Text("Check conditions in game. Missing rules and exact changeover hours stay on the list.")
                    }
                    if let later = outing.later {
                        Section {
                            Text(later.suggestion)
                            if let unlock = later.stop.unlock {
                                Text(unlock).font(.footnote).foregroundStyle(.secondary)
                            }
                        } header: {
                            Text(conditions.includesIslets ? "Later on the islets" : "Later here")
                        } footer: {
                            Text("This hour is inside a listed window. Check the weather and season again before you go.")
                        }
                    }
                    Section("Your targets") {
                        ForEach(outing.targets) { creature in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(creature.title).font(.headline)
                                Text(creature.fit(conditions).rawValue)
                                Text(creature.clues).font(.subheadline).foregroundStyle(.secondary)
                                if let entry = plan.collectionEntry(named: creature.title, category: .creatures) {
                                    if !entry.note.isEmpty { Text("Your note: " + entry.note) }
                                    Button("Caught \(entry.name)") {
                                        record(entry.name, as: .discovered, replacing: entry)
                                    }.buttonStyle(.bordered).disabled(saving)
                                }
                            }
                        }
                    }
                }
                if !outing.unmatched.isEmpty {
                    Section("No unique English match") { Text(outing.unmatched.joined(separator: ", ")) }
                }
                if !sample {
                    Link("Community data from Miracle Parade", destination: URL(string: "https://miracleparade.com")!)
                }
            } else if error == nil { ProgressView("Checking creatures and islets…") }
        }
        .navigationTitle("Creature outing")
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if let lastCatch {
                VStack(spacing: 6) {
                    Text("Recorded \(lastCatch.name) as discovered in your notes.").font(.subheadline)
                    Button("Undo catch") { record(lastCatch.name, as: .wanted, replacing: lastCatch) }
                        .disabled(saving)
                }
                .frame(maxWidth: .infinity).padding().background(.bar)
            }
        }
        .task(id: attempt) {
            error = nil
            do {
                plan = try await journal.read(scope)
                lastCatch = nil
                if sample {
                    guard let file = Bundle.main.url(forResource: "sample-outing", withExtension: "json") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    guide = try JSONDecoder().decode(CreatureGuide.self, from: Data(contentsOf: file))
                } else { guide = try await CreatureGuide.load() }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var filters: some View {
        Section("On your planet") {
            Picker("Location", selection: $conditions.biome) {
                Text("Any").tag(CreatureGuide.Biome?.none)
                ForEach(CreatureGuide.Biome.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .accessibilityIdentifier("outing-location")
            Picker("Season", selection: $conditions.season) {
                Text("Any").tag(CreatureGuide.Season?.none)
                ForEach(CreatureGuide.Season.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
            }
            Picker("Weather", selection: $conditions.weather) {
                Text("Any").tag(CreatureGuide.Weather?.none)
                ForEach(CreatureGuide.Weather.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
            }
            Picker("In-game hour", selection: $conditions.hour) {
                Text("Any").tag(Int?.none)
                ForEach(0..<24, id: \.self) { hour in Text("\(hour):00").tag(Optional(hour)) }
            }
        }
    }

    private func record(_ name: String, as state: CollectionNote.State, replacing previous: CollectionNote?) {
        saving = true
        searching = false
        Task { @MainActor in
            defer { saving = false }
            do {
                let saved = try await journal.recordCollection(name, category: .creatures, state: state,
                                                                replacing: previous, in: scope)
                plan = try await journal.read(scope)
                lastCatch = state == .discovered ? saved : nil
                query = ""
                error = nil
            } catch { self.error = "Couldn’t confirm the change. Reload your notes to check \(name)." }
        }
    }
}
