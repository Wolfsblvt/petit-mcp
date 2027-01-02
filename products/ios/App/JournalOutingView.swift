import Combine
import PlanetCore
import SwiftUI

private struct NightSky: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        if shown {
            content
                .background { OrbitPalette.sky.ignoresSafeArea() }
                .environment(\.colorScheme, .dark)
                .tint(OrbitPalette.paper)
                .toolbarBackground(OrbitPalette.night, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
        } else {
            content
        }
    }
}

struct JournalOutingView: View {
    let files: DeviceJournal
    let cards: DeviceJournal
    let planets: [FirstMoveView.Planet]
    private let fixedScope: PlayGoalScope?
    private let goals: PlayGoalJournal
    private let sample: Bool
    private let fixedName: String?
    @State private var planet: FirstMoveView.Planet?
    @State private var mood: JournalOuting.Mood = .unwind
    @State private var minutes = 15
    @State private var customMinutes = ""
    @State private var editingMinutes = false
    @State private var context: Context?
    @State private var loadingScope: PlayGoalScope?
    @State private var pendingAction: OutingAction?
    @State private var failed = false
    @State private var retry = 0
    @State private var longAgo = false
    @State private var round = 0
    @State private var today = JournalOuting.today()
    @State private var offered = false
    @State private var revealed = false
    @State private var startedOuting: JournalOuting?
    @State private var memoryDestination: MemoryDestination?
    @State private var saved = false
    @State private var journalChanged = false

    private struct Context {
        let scope: PlayGoalScope
        let pages: [MemoryPage]
        let plan: PlayGoals?
        let incomplete: Bool
    }

    private struct MemoryDestination: Identifiable {
        let id = UUID()
        let scope: PlayGoalScope
        let name: String
        let place: String?
    }

    private enum OutingAction {
        case hint, reveal, reroll, start, keep
    }

    private var name: String { fixedName ?? planet?.title ?? String(localized: "My journal") }
    /// Today keeps its night sky here, also on a phone in light mode.
    private var underTheSky: Bool { fixedScope != nil }

    init(files: DeviceJournal, cards: DeviceJournal, planets: [FirstMoveView.Planet], planet: FirstMoveView.Planet?) {
        self.files = files
        self.cards = cards
        self.planets = planets
        fixedScope = nil
        goals = .device
        sample = false
        fixedName = nil
        _planet = State(initialValue: planet)
    }

    /// An outing opened inside Today keeps the visit's exact journal and current time.
    init(scope: PlayGoalScope, goals: PlayGoalJournal, sample: Bool, name: String,
         mood: JournalOuting.Mood, minutes: Int) {
        files = DeviceJournal(.files)
        cards = DeviceJournal.connectedCards
        planets = []
        fixedScope = scope
        self.goals = goals
        self.sample = sample
        fixedName = name
        _mood = State(initialValue: mood)
        _minutes = State(initialValue: minutes)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !planets.isEmpty {
                    Picker("Journal", selection: $planet) {
                        Text("My journal").tag(nil as FirstMoveView.Planet?)
                        ForEach(planets, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                    .accessibilityLabel("Journal")
                }
                Text("What kind of time do you want?")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
                    ForEach(JournalOuting.Mood.allCases, id: \.self) { choice in
                        Button {
                            mood = choice
                        } label: {
                            Text(choice.title(copy: .player)).frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.bordered)
                        .tint(mood == choice ? (underTheSky ? OrbitPalette.honey : .accentColor) : underTheSky ? .white : .secondary)
                        .accessibilityAddTraits(mood == choice ? .isSelected : [])
                    }
                }
                Picker("Time to spend", selection: $minutes) {
                    ForEach([5, 15, 30], id: \.self) { Text("\($0) min").tag($0) }
                    if ![5, 15, 30].contains(minutes) { Text("\(minutes) min").tag(minutes) }
                }
                .pickerStyle(.segmented)
                Button("Set a different time") {
                    customMinutes = String(minutes)
                    editingMinutes = true
                }
                if !sample {
                    Toggle("Somewhere I haven’t written about in a while", isOn: $longAgo)
                        .accessibilityIdentifier("outing-long-ago")
                }
                if let context {
                    if context.incomplete {
                        Text("Some saved details couldn’t be read. You can still take an outing.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Try loading again") { reload() }
                    }
                    if journalChanged {
                        Text("The journal changed. Choose whether to start the idea shown now.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if offered {
                        invitation(context)
                    } else {
                        mainButton("Give me a hint") { reload(for: .hint) }
                    }
                } else if failed {
                    Text("Couldn’t open this journal.")
                    Button("Try again") { retry += 1 }
                } else {
                    ProgressView("Opening journal…")
                }
            }
            .padding(20)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Take me somewhere")
        .barStays()
        // The sheet and the alert below stay outside and keep the phone's own appearance.
        .modifier(NightSky(shown: underTheSky))
        .alert("Minutes for this outing", isPresented: $editingMinutes) {
            TextField("Minutes", text: $customMinutes).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Use minutes") {
                if let value = Int(customMinutes), value > 0 { minutes = value }
            }
            .disabled(Int(customMinutes).map { $0 <= 0 } ?? true)
        }
        .onChange(of: planet) { _ in
            context = nil
            loadingScope = nil
            reset()
        }
        .onChange(of: mood) { _ in reset() }
        .onChange(of: minutes) { _ in reset() }
        .onChange(of: longAgo) { _ in reset() }
        .onReceive(NotificationCenter.default.publisher(for: MemoryBook.recallDidChange).receive(on: RunLoop.main)) { change in
            guard let scope = change.object as? PlayGoalScope, scope == loadingScope else { return }
            if offered {
                revealed = false
                pendingAction = nil
            }
            reload()
        }
        .task(id: LoadingKey(planet: planet, retry: retry)) { await load() }
        .onDisappear {
            // A linked page can change while this screen is behind it.
            context = nil
        }
        .sheet(item: $memoryDestination) { destination in
            WriteMemoryPage(scope: destination.scope, name: destination.name, startingPlace: destination.place,
                            onSave: { _ in saved = true })
        }
    }

    /// Cream fills this button under the sky, so its words are dark there.
    private func mainButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).foregroundColor(underTheSky ? OrbitPalette.honeyInk : nil) }
            .buttonStyle(.borderedProminent)
    }

    private struct LoadingKey: Hashable {
        let planet: FirstMoveView.Planet?
        let retry: Int
    }

    private func suggestion(_ context: Context, copy: AdviceLanguage = .player) -> JournalOuting {
        .suggest(mood: mood, minutes: minutes, pages: context.pages, plan: context.plan, reroll: round, day: today,
                 longAgo: longAgo, copy: copy)
    }

    private func invitation(_ context: Context) -> some View {
        let outing = suggestion(context)
        let started = startedOuting == outing
        return VStack(alignment: .leading, spacing: 13) {
            Text(started ? String(localized: "Outing started · \(minutes) min", locale: PlayerLanguage.locale) : String(localized: "A hint for \(minutes) minutes", locale: PlayerLanguage.locale))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(outing.hint).font(.title3)
            if longAgo && outing.pageID == nil {
                Text("This journal has no page to go back to yet, so this is a general idea.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if revealed {
                Text(outing.opening).fontWeight(.medium)
                if let step = outing.optionalStep { Text(step) }
                if let last = outing.lastInJournal {
                    Text("Last in your journal · \(last.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(PlayerLanguage.locale)))")
                        .font(.footnote)
                }
                if let reason = outing.reason { Text(reason).font(.footnote).foregroundStyle(.secondary) }
                if let sighting = outing.sighting {
                    SavedSightingLink(sighting: sighting, scope: context.scope, sample: sample)
                }
                if let page = context.pages.first(where: { $0.id == outing.pageID }) {
                    NavigationLink("Open the journal page") {
                        ReviewMemoryPage(scope: context.scope, page: page)
                    }
                }
                if !sample {
                    NavigationLink("Make a traveling invitation") {
                        let general = outing.pageID == nil && outing.sighting == nil
                        TravelingInvitationView(scope: context.scope, seedTitle: mood.title(copy: .player) + String(localized: " · \(minutes) min", locale: PlayerLanguage.locale),
                                                 seedPrompt: general ? [outing.opening, outing.optionalStep].compactMap { $0 }.joined(separator: "\n") : "")
                    }
                }
            } else {
                Button("Show the outing") { reload(for: .reveal) }
            }
            Button("Try another idea") { reload(for: .reroll) }
            if started {
                if !sample {
                    Button(saved ? String(localized: "Keep another memory") : String(localized: "Keep a memory")) { reload(for: .keep) }
                }
                Button("End the outing") {
                    reset()
                }
            } else {
                mainButton("Start this outing") { reload(for: .start) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }

    private func reset() {
        pendingAction = nil
        round = 0
        offered = false
        revealed = false
        startedOuting = nil
        journalChanged = false
    }

    private func reload(for action: OutingAction? = nil) {
        if let action { pendingAction = action }
        context = nil
        retry += 1
    }

    private func applyPendingAction(with context: Context) {
        guard let action = pendingAction else { return }
        pendingAction = nil
        journalChanged = false
        switch action {
        case .hint:
            offered = true
            saved = false
        case .reveal:
            revealed = true
        case .reroll:
            round += 1
            revealed = false
            startedOuting = nil
        case .start:
            startedOuting = suggestion(context)
            saved = false
        case .keep:
            let outing = suggestion(context)
            guard startedOuting == outing else { return }
            let place = revealed ? context.pages.first { $0.id == outing.pageID }?.place : nil
            memoryDestination = MemoryDestination(scope: context.scope, name: name, place: place)
        }
    }

    @MainActor private func load() async {
        failed = false
        do {
            let scope: PlayGoalScope
            if let fixedScope {
                scope = fixedScope
            } else if let planet {
                let source = planet.origin == .planetCard ? cards : files
                scope = PlayGoalScope(journalID: try await source.journalID(), role: planet.role)
            } else {
                scope = .personal
            }
            try Task.checkCancellation()
            loadingScope = scope
            let plan = try? await goals.read(scope)
            let pages: [MemoryPage]?
            if sample { pages = [] }
            else { pages = try? await MemoryBook.device.recall("", in: scope) }
            guard !Task.isCancelled else { return }
            let loaded = Context(scope: scope, pages: pages ?? [], plan: plan, incomplete: pages == nil || plan == nil)
            if let startedOuting, startedOuting != suggestion(loaded) {
                self.startedOuting = nil
                revealed = false
                journalChanged = true
                pendingAction = nil
            }
            context = loaded
            applyPendingAction(with: loaded)
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}
