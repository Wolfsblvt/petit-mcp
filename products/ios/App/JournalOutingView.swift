import PlanetCore
import SwiftUI

struct JournalOutingView: View {
    let files: DeviceJournal
    let cards: DeviceJournal
    let planets: [FirstMoveView.Planet]
    @State private var planet: FirstMoveView.Planet?
    @State private var mood: JournalOuting.Mood = .unwind
    @State private var minutes = 15
    @State private var customMinutes = ""
    @State private var editingMinutes = false
    @State private var context: Context?
    @State private var failed = false
    @State private var retry = 0
    @State private var round = 0
    @State private var offered = false
    @State private var revealed = false
    @State private var started = false
    @State private var keeping = false
    @State private var saved = false

    private struct Context {
        let scope: PlayGoalScope
        let pages: [MemoryPage]
        let plan: PlayGoals?
        let incomplete: Bool
    }

    private var name: String { planet?.title ?? "My journal" }

    init(files: DeviceJournal, cards: DeviceJournal, planets: [FirstMoveView.Planet], planet: FirstMoveView.Planet?) {
        self.files = files
        self.cards = cards
        self.planets = planets
        _planet = State(initialValue: planet)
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
                            Text(choice.title).frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.bordered)
                        .tint(mood == choice ? .accentColor : .secondary)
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
                if let context {
                    if context.incomplete {
                        Text("Some saved details couldn’t be read. You can still take an outing.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Try loading again") { retry += 1 }
                    }
                    if offered {
                        invitation(context)
                    } else {
                        Button("Give me a hint") {
                            offered = true
                            saved = false
                        }
                        .buttonStyle(.borderedProminent)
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
            reset()
        }
        .onChange(of: mood) { _ in reset() }
        .onChange(of: minutes) { _ in reset() }
        .task(id: LoadingKey(planet: planet, retry: retry)) { await load() }
        .sheet(isPresented: $keeping) {
            if let context {
                let outing = suggestion(context)
                let place = context.pages.first { $0.id == outing.pageID }?.place
                WriteMemoryPage(scope: context.scope, name: name, startingPlace: revealed ? place : nil,
                                onSave: { _ in saved = true })
            }
        }
    }

    private struct LoadingKey: Hashable {
        let planet: FirstMoveView.Planet?
        let retry: Int
    }

    private func suggestion(_ context: Context) -> JournalOuting {
        .suggest(mood: mood, minutes: minutes, pages: context.pages, plan: context.plan, reroll: round)
    }

    private func invitation(_ context: Context) -> some View {
        let outing = suggestion(context)
        return VStack(alignment: .leading, spacing: 13) {
            Text(started ? "Outing started · \(minutes) min" : "A hint for \(minutes) minutes")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(outing.hint).font(.title3)
            if revealed {
                Text(outing.opening).fontWeight(.medium)
                if let step = outing.optionalStep { Text(step) }
                if let reason = outing.reason { Text(reason).font(.footnote).foregroundStyle(.secondary) }
                if let sighting = outing.sighting {
                    SavedSightingLink(sighting: sighting, scope: context.scope, sample: false)
                }
                if let page = context.pages.first(where: { $0.id == outing.pageID }) {
                    NavigationLink("Open the journal page") {
                        ReviewMemoryPage(scope: context.scope, page: page)
                    }
                }
                NavigationLink("Make a traveling invitation") {
                    let general = outing.pageID == nil && outing.sighting == nil
                    TravelingInvitationView(scope: context.scope, seedTitle: "\(mood.title) · \(minutes) min",
                                             seedPrompt: general ? [outing.opening, outing.optionalStep].compactMap { $0 }.joined(separator: "\n") : "")
                }
            } else {
                Button("Show the outing") { revealed = true }
            }
            Button("Try another idea") {
                round += 1
                revealed = false
            }
            if started {
                Button(saved ? "Keep another memory" : "Keep a memory") { keeping = true }
                Button("End the outing") {
                    reset()
                }
            } else {
                Button("Start this outing") { started = true }.buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }

    private func reset() {
        round = 0
        offered = false
        revealed = false
        started = false
    }

    @MainActor private func load() async {
        failed = false
        do {
            let scope: PlayGoalScope
            if let planet {
                let source = planet.origin == .planetCard ? cards : files
                scope = PlayGoalScope(journalID: try await source.journalID(), role: planet.role)
            } else {
                scope = .personal
            }
            let pages = try? await MemoryBook.device.recall("", in: scope)
            let plan = try? await PlayGoalJournal.device.read(scope)
            guard !Task.isCancelled else { return }
            context = Context(scope: scope, pages: pages ?? [], plan: plan,
                              incomplete: pages == nil || plan == nil)
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}
