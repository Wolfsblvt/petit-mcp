import SwiftUI
import UniformTypeIdentifiers
import PlanetCore

struct PlanetJournalView: View {
    @State private var journal = ImportedJournal()
    @State private var roles: [PlanetReading.Role] = []
    @State private var loading = true
    @State private var pickingFile = false
    @State private var importing = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Your planets") {
                    if loading {
                        ProgressView()
                    } else if roles.isEmpty {
                        Text("No readings saved on this device.").foregroundStyle(.secondary)
                    }
                    ForEach(roles, id: \.self) { role in
                        NavigationLink(value: role) {
                            VStack(alignment: .leading) {
                                Text("Planet \(role.uid)").font(.headline)
                                Text(role.server).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    Button(importing ? "Importing…" : "Import progress readings") { pickingFile = true }
                        .disabled(importing)
                } footer: {
                    Text("Choose a Petit Planet readings export from Files. This journal saves progress counters on this device.")
                }
                Section {
                    NavigationLink("Explore a sample planet") { SamplePlanetView() }
                }
            }
            .navigationTitle("Planet journal")
            .navigationDestination(for: PlanetReading.Role.self) { role in
                SavedPlanetView(role: role, journal: journal)
            }
            .task {
                do { roles = try await journal.roles() }
                catch { errorMessage = "Couldn’t open the saved journal." }
                loading = false
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    importing = true
                    Task {
                        defer { importing = false }
                        do { roles = try await journal.importProgress(from: url) }
                        catch { errorMessage = "Couldn’t import progress. Choose a Petit Planet readings export containing at least one Planet Card or Chronicle reading." }
                    }
                case .failure(let failure):
                    if (failure as NSError).code != NSUserCancelledError { errorMessage = "Couldn’t open the selected file." }
                }
            }
            .alert("Planet journal", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
    }
}

private struct SavedPlanetView: View {
    let role: PlanetReading.Role
    let journal: ImportedJournal
    @State private var cards: [PlanetReading]?
    @State private var failed = false

    var body: some View {
        Group {
            if let cards { PlanetTimeline(cards: cards) }
            else if failed { Text("Couldn’t read this planet’s history.") }
            else { ProgressView() }
        }
        .navigationTitle("Planet \(role.uid)")
        .task(id: role) {
            do { cards = try await journal.readings(for: role) }
            catch { failed = true }
        }
    }
}

private struct SamplePlanetView: View {
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "progress", withExtension: "json"),
               let bytes = try? Data(contentsOf: url), let cards = try? JSONDecoder().decode([PlanetReading].self, from: bytes) {
                PlanetTimeline(cards: cards.sorted { $0.observedAt > $1.observedAt })
            } else { Text("Sample readings are unavailable.") }
        }
        .navigationTitle("Sample planet")
    }
}

private struct PlanetTimeline: View {
    let cards: [PlanetReading]

    var body: some View {
        List {
            if let role = cards.first?.role, let visit = CollectionVisit.next(for: role, in: cards) {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Open \(visit.category.capitalized) in your Omnidex").font(.headline)
                        Text("\(visit.collected) of \(visit.total) recorded. This category has the fewest discoveries left among those with comparable counts.")
                        Text("\(visit.source) · \(visit.observedAt.formatted())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: { Text("What to do next") }
            }
            if cards.count >= 2, let progress = try? PlanetProgress(earlier: cards[1], latest: cards[0]) {
                Section {
                    if progress.changes.isEmpty {
                        Text(progress.comparable.isEmpty ? "No counters appeared in both readings." : "The comparable counters stayed the same.")
                    }
                    ForEach(progress.changes, id: \.field) { change in
                        LabeledContent(counterLabel(change.field), value: "\(change.before) → \(change.after)")
                    }
                } header: {
                    Text("Since the previous reading")
                } footer: {
                    Text("\(cards[1].observedAt.formatted()) to \(cards[0].observedAt.formatted())")
                }
            }
            Section("Saved readings") {
                ForEach(cards.indices, id: \.self) { index in
                    let card = cards[index]
                    NavigationLink {
                        List {
                            Text(card.observedAt.formatted())
                            ForEach(card.counters.keys.sorted(), id: \.self) { key in
                                LabeledContent(counterLabel(key), value: String(card.counters[key, default: 0]))
                            }
                        }.navigationTitle(card.source)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(card.source)
                            Text(card.observedAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func counterLabel(_ key: String) -> String {
        key.replacingOccurrences(of: "omnidex.categories.", with: "Omnidex · ")
            .replacingOccurrences(of: ".", with: " · ").replacingOccurrences(of: "_", with: " ").capitalized
    }
}
