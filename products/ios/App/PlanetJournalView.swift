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
                    NavigationLink("My play plan") { PlayPlanView(journal: .device, scope: .personal) }
                    NavigationLink("Recipe guide") { RecipeGuideView() }
                    NavigationLink("Neighbor gift guide") { NeighborGuideView() }
                    NavigationLink("Home crop bids") { HomeShopView() }.disabled(clearingSignIn)
                }
            }
            .navigationTitle("Planet journal")
            .toolbar {
                Menu("Connection") {
                    Button("Clear game website sign-ins", role: .destructive) { confirmingSignOut = true }
                        .disabled(clearingSignIn)
                }
            }
            .confirmationDialog("Clear Planet Card and Starmigo sign-ins on this device?", isPresented: $confirmingSignOut) {
                Button("Clear sign-in", role: .destructive) {
                    clearingSignIn = true
                    Task { @MainActor in
                        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                        clearingSignIn = false
                    }
                }
            } message: { Text("This clears website data used by both connections. Your saved planet readings, shop display and play plans stay on this device.") }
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
    @State private var saved: (id: UUID, cards: [PlanetReading])?
    @State private var failed = false

    var body: some View {
        Group {
            if let saved { PlanetTimeline(cards: saved.cards, goals: .device, journalID: saved.id) }
            else if failed { Text("Couldn’t read this planet’s history.") }
            else { ProgressView() }
        }
        .navigationTitle("Planet \(role.uid)")
        .task(id: role) {
            do {
                let id = try await journal.journalID()
                saved = (id, try await journal.readings(for: role))
            }
            catch { failed = true }
        }
    }
}

private struct SamplePlanetView: View {
    @State private var goals = PlayGoalJournal()
    @State private var journalID = UUID()
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "progress", withExtension: "json"),
               let bytes = try? Data(contentsOf: url), let cards = try? JSONDecoder().decode([PlanetReading].self, from: bytes) {
                PlanetTimeline(cards: cards.sorted { $0.observedAt > $1.observedAt }, goals: goals, journalID: journalID, sample: true)
            } else { Text("Sample readings are unavailable.") }
        }
        .navigationTitle("Sample planet")
    }
}

private struct PlanetTimeline: View {
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let journalID: UUID
    var sample = false
    @State private var nextGoal: PlayGoal?
    @State private var focus: CollectionFocus = .nearestFinish

    var body: some View {
        List {
            if let nextGoal {
                Section("Your next goal") {
                    Text(nextGoal.title).font(.headline)
                    Text("Your priority \(nextGoal.priority)/5" + (nextGoal.minutes.map { " · \($0) min" } ?? ""))
                }
            }
            if let role = cards.first?.role, let progress = OmnidexProgress(for: role, in: cards) {
                Section {
                    if let visit = progress.unfinished(focus).first {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Open \(visit.category.capitalized) in your Omnidex").font(.headline)
                            Text("\(visit.collected) of \(visit.total) recorded · \(focus.title)")
                            Text("\(visit.source) · \(visit.observedAt.formatted())")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink("View Omnidex progress") {
                        OmnidexView(progress: progress, focus: $focus, journal: goals, scope: .init(journalID: journalID, role: role))
                    }
                } header: { Text("Collection visit") }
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
                NavigationLink("Ask about this planet") { PlanetQuestions(role: role, cards: cards, goals: goals, journalID: journalID) }
                NavigationLink("Chat on this device") { PlanetChat(scope: .init(journalID: journalID, role: role), cards: cards, goals: goals) }
                NavigationLink("Plan this planet visit") {
                    PlayPlanView(journal: goals, scope: .init(journalID: journalID, role: role), sample: sample)
                }
                NavigationLink("Recipe guide for this planet") {
                    RecipeGuideView(journal: goals, scope: .init(journalID: journalID, role: role), sample: sample)
                }
                NavigationLink("Neighbor gift guide") { NeighborGuideView() }
            }
        }
        .task {
            guard let role = cards.first?.role else { return }
            let plan = try? await goals.read(.init(journalID: journalID, role: role))
            nextGoal = plan?.agenda().selected.first
            focus = plan?.collectionFocus ?? .nearestFinish
        }
    }

}

private struct PlanetQuestions: View {
    let role: PlanetReading.Role
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let journalID: UUID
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
                let opened = try await LocalPlanetSession.open(for: role, readings: cards, goals: goals, journalID: journalID)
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
