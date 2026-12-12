import SwiftUI
import UniformTypeIdentifiers
import PlanetCore
import PlanetTools
import WebKit

struct PlanetJournalView: View {
    @State private var journal = DeviceJournal(.files)
    @State private var cardJournal = DeviceJournal(.planetCard)
    @State private var savedCards: [PlanetReading.Role] = []
    @State private var showingCard = false
    @State private var confirmingSignOut = false
    @State private var clearingSignIn = false
    @State private var roles: [PlanetReading.Role] = []
    @State private var loading = true
    @State private var pickingFile = false
    @State private var importing = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Open HoYoLAB Planet Card") { showingCard = true }.disabled(clearingSignIn)
                    ForEach(savedCards, id: \.self) { role in
                        NavigationLink {
                            SavedPlanetView(role: role, journal: cardJournal)
                        } label: { roleLabel(role) }
                    }
                } header: { Text("Planet Cards") } footer: {
                    Text("Sign in on HoYoLAB, open a planet and review its progress before saving it here.")
                }
                Section("Imported planets") {
                    if loading {
                        ProgressView()
                    } else if roles.isEmpty {
                        Text(savedCards.isEmpty ? "No readings saved on this device." : "No readings imported from Files.").foregroundStyle(.secondary)
                    }
                    ForEach(roles, id: \.self) { role in
                        NavigationLink(value: role) {
                            roleLabel(role)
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
            .toolbar {
                Menu("Connection") {
                    Button("Clear HoYoLAB sign-in", role: .destructive) { confirmingSignOut = true }
                        .disabled(clearingSignIn)
                }
            }
            .confirmationDialog("Clear this app’s HoYoLAB sign-in?", isPresented: $confirmingSignOut) {
                Button("Clear sign-in", role: .destructive) {
                    clearingSignIn = true
                    Task { @MainActor in
                        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                        clearingSignIn = false
                    }
                }
            } message: { Text("Your saved planet readings stay on this device.") }
            .sheet(isPresented: $showingCard) {
                PlanetCardSheet { card in savedCards = try await cardJournal.save(card) }
            }
            .navigationDestination(for: PlanetReading.Role.self) { role in
                SavedPlanetView(role: role, journal: journal)
            }
            .task {
                do {
                    savedCards = try await cardJournal.roles()
                    roles = try await journal.roles()
                }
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

    private func roleLabel(_ role: PlanetReading.Role) -> some View {
        VStack(alignment: .leading) {
            Text("Planet \(role.uid)").font(.headline)
            Text(role.server).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private struct SavedPlanetView: View {
    let role: PlanetReading.Role
    let journal: DeviceJournal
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
                        LabeledContent(PlanetReading.counterLabel(change.field), value: "\(change.before) → \(change.after)")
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
                                LabeledContent(PlanetReading.counterLabel(key), value: String(card.counters[key, default: 0]))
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
            if let role = cards.first?.role {
                NavigationLink("Ask about this planet") { PlanetQuestions(role: role, cards: cards) }
                NavigationLink("Chat on this device") { PlanetChat(role: role, cards: cards) }
            }
        }
    }

}

private struct PlanetQuestions: View {
    let role: PlanetReading.Role
    let cards: [PlanetReading]
    @State private var session: LocalPlanetSession?
    @State private var choices: [LocalPlanetSession.Question] = []
    @State private var selected: String?
    @State private var answer: String?
    @State private var failure: String?

    var body: some View {
        List {
            if session == nil && failure == nil { ProgressView("Opening planet questions…") }
            ForEach(choices) { question in
                Button(question.title) { selected = question.id }
            }
            if let answer {
                Section("From your saved readings") { Text(answer).textSelection(.enabled) }
            } else if selected != nil && failure == nil { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.secondary) }
        }
        .navigationTitle("Planet questions")
        .task {
            do {
                let opened = try await LocalPlanetSession.open(for: role, readings: cards)
                do {
                    let available = try await opened.questions()
                    try Task.checkCancellation()
                    choices = available
                    session = opened
                } catch { await opened.close(); throw error }
            } catch {
                if !Task.isCancelled { failure = "Couldn’t open this planet’s local tools." }
            }
        }
        .task(id: selected) {
            guard let selected, let session else { return }
            answer = nil
            failure = nil
            do {
                let result = try await session.answer(selected)
                if !Task.isCancelled { answer = result }
            } catch {
                if !Task.isCancelled { failure = "Couldn’t read this answer. Try opening the questions again." }
            }
        }
        .onDisappear {
            if let opened = session { Task { await opened.close() } }
            session = nil
        }
    }
}
