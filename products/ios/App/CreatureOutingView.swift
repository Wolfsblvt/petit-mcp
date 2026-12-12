import PlanetCore
import SwiftUI

/// Changing the hour or weather recalculates the route locally against the loaded catalogue.
struct CreatureOutingView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: CreatureGuide?
    @State private var notes: [CollectionNote] = []
    @State private var conditions = CreatureGuide.Conditions()
    @State private var query = ""
    @State private var error: String?
    @State private var attempt = 0
    @State private var saving = false

    var body: some View {
        List {
            if let error {
                Section {
                    Text(error)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let guide {
                let outing = guide.outing(for: notes, conditions: conditions)
                Section {
                    TextField("Find a creature by name", text: $query)
                    if !query.isEmpty {
                        let found = guide.creatures.filter { $0.title.localizedCaseInsensitiveContains(query) }
                        if found.isEmpty { Text("No matching English names.") }
                        ForEach(found) { creature in
                            VStack(alignment: .leading) {
                                Text(creature.title).font(.headline)
                                Text(creature.clues).font(.subheadline)
                                if let note = notes.first(where: { $0.category == .creatures && $0.name.lowercased() == creature.title.lowercased() }) {
                                    Text(note.state.rawValue.capitalized).foregroundStyle(.secondary)
                                } else {
                                    Button("Look for \(creature.title)") { add(creature) }.disabled(saving)
                                }
                            }
                        }
                    }
                } header: {
                    Text(sample ? "Sample creatures" : "Find a target")
                } footer: {
                    Text("Add a creature to this planet’s wanted list. Search and matching happen on this device.")
                }
                if !outing.targets.isEmpty {
                    filters
                    Section {
                        if outing.stops.isEmpty { Text("No matching islets listed. Check the habitats below.") }
                        ForEach(outing.stops) { stop in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(stop.title).font(.headline)
                                Text(stop.names.joined(separator: ", "))
                                if let unlock = stop.unlock { Text(unlock).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    } header: { Text("Possible islet stops") } footer: {
                        Text("Stops with more targets come first. Check access and conditions in game. Missing rules and exact changeover hours stay on the list.")
                    }
                    Section("Your targets") {
                        ForEach(outing.targets) { creature in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(creature.title).font(.headline)
                                Text(creature.fit(conditions).rawValue)
                                Text(creature.clues).font(.subheadline).foregroundStyle(.secondary)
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
        .task(id: attempt) {
            error = nil
            do {
                notes = try await journal.read(scope).collectionNotes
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

    private func add(_ creature: CreatureGuide.Creature) {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await journal.recordCollection(creature.title, category: .creatures, state: .wanted,
                                                   replacing: nil, in: scope)
                notes = try await journal.read(scope).collectionNotes
                query = ""
                error = nil
            } catch { self.error = "Couldn’t add this name. Reload your notes and try again." }
        }
    }
}
