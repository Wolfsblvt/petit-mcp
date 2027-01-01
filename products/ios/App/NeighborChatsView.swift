import PlanetCore
import SwiftUI

struct NeighborChatsView: View {
    private struct Selection: Identifiable {
        let id = UUID()
        let name: String
        var previous: NeighborChatReport?
    }

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let card: PlanetReading?
    @State private var server: BeforeResetGuide.Server?
    @State private var useReportedReset = false
    @State private var nextReset = Date.now.addingTimeInterval(3600)
    @State private var typedNames = ""
    @State private var plan: PlayGoals?
    @State private var selection: Selection?
    @State private var failure: String?

    private var names: [String] {
        typedNames.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private var namesValid: Bool { names.count <= 100 && names.allSatisfy { $0.count <= 300 } }

    var body: some View {
        TimelineView(.everyMinute) { tick in
            let clock = BeforeResetGuide(now: tick.date, server: server, localZone: .current,
                                         reportedReset: useReportedReset ? nextReset : nil)
            GuidePage(.neighbors, title: "Neighbor chats") {
                GuideSection("Game reset") {
                    if let reset = clock.reset {
                        LabeledContent("Next reset", value: reset.formatted(date: .abbreviated, time: .shortened))
                        Text(clock.usedReportedReset ? String(localized: "From your game clock") : String(localized: "Published \(server?.title() ?? "") server schedule", locale: PlayerLanguage.locale))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else { Text("Choose your server or enter the next reset shown in game.") }
                    Picker("Server", selection: $server) {
                        Text("Unknown").tag(BeforeResetGuide.Server?.none)
                        ForEach(BeforeResetGuide.Server.allCases, id: \.self) { server in
                            Text(server.title()).tag(Optional(server))
                        }
                    }
                    DisclosureGroup("Enter a reset time") {
                        Toggle("Use the reset shown in game", isOn: $useReportedReset)
                        if useReportedReset {
                            DatePicker("Next reset (local time)", selection: $nextReset)
                            if !clock.usedReportedReset { Text("Choose a time in the next 24 hours.").font(.footnote) }
                        }
                    }
                }
                GuideSection("Neighbors to check") {
                    if let card, card.role == scope.role, card.roster != nil, names.isEmpty {
                        Text("\(card.source) · \(card.observedAt.formatted())").font(.footnote).foregroundStyle(.secondary)
                        if let coverage = card.roster?.coverage(copy: .player), !coverage.isEmpty { Text(coverage).font(.footnote) }
                    }
                    DisclosureGroup(card?.roster == nil ? String(localized: "Enter Neighbor names") : String(localized: "Choose specific Neighbors")) {
                        TextField("One name per line", text: $typedNames, axis: .vertical)
                            .accessibilityLabel("One name per line").lineLimit(2...5)
                        if !namesValid { Text("Use up to 100 names, with up to 300 characters per name.").font(.footnote) }
                    }
                    Button("Record a chat", action: { selection = Selection(name: "") }).disabled(plan == nil)
                }
                if let failure {
                    Text(failure)
                    Button("Reload chat reports") { Task { await load() } }
                }
                if let plan {
                    if namesValid {
                        let round = NeighborChatRound(card: card?.role == scope.role ? card : nil,
                                                      names: names.isEmpty ? nil : names, chats: plan.neighborChats, clock: clock)
                        if !round.stops.isEmpty { stops(round.stops) }
                    }
                    if !plan.neighborChats.isEmpty {
                        GuideSection("Chat history") {
                            ForEach(plan.neighborChats.reversed()) { report in
                                Button(report.summary(copy: .player)) { selection = Selection(name: report.name, previous: report) }
                            }
                        }
                    }
                } else if failure == nil { ProgressView("Opening chat reports…") }
                Section {
                    Link("Daily chats and Bond", destination: NeighborChatRound.guide)
                } footer: { Text("Tap a Neighbor’s portrait on the in-game map to check today’s chat and gift. Check Bond and task credit separately.") }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .onAppear { server = server ?? GameServerChoice.saved(for: scope) }
        .onChange(of: server) { GameServerChoice.save($0, for: scope) }
        .task(id: scope) { await load() }
        .sheet(item: $selection) { selected in
            NeighborChatEditor(journal: journal, scope: scope, name: selected.name, previous: selected.previous) { plan in
                self.plan = plan
                failure = nil
            }
        }
    }

    private func stops(_ stops: [NeighborChatRound.Stop]) -> some View {
        GuideSection("Daily chats") {
            ForEach(stops) { stop in
                VStack(alignment: .leading, spacing: 4) {
                    Text(stop.name).font(.headline)
                    Text(stop.status.label(copy: .player))
                    if let latest = stop.latest {
                        Text("\(latest.timing.label(copy: .player)) · \(latest.sourceLabel(copy: .player))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if stop.status != .recorded {
                        Button("Record a chat") { selection = Selection(name: stop.name) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Record a chat with \(stop.name)")
                    }
                }
            }
        }
    }

    @MainActor private func load() async {
        do {
            plan = try await journal.read(scope)
            failure = nil
        } catch { failure = PlayerError.message(error, fallback: "Couldn’t open the conversation list. Try again.") }
    }
}

private struct NeighborChatEditor: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let previous: NeighborChatReport?
    let changed: (PlayGoals) -> Void
    private let zone: TimeZone
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID()
    @State private var name: String
    @State private var source: NeighborReportSource
    @State private var date: Date
    @State private var dateOnly: Bool
    @State private var saving = false
    @State private var confirmingForget = false
    @State private var problem: String?

    init(journal: PlayGoalJournal, scope: PlayGoalScope, name: String, previous: NeighborChatReport?,
         changed: @escaping (PlayGoals) -> Void) {
        self.journal = journal
        self.scope = scope
        self.previous = previous
        self.changed = changed
        _name = State(initialValue: name)
        _source = State(initialValue: previous?.source ?? .playerReport)
        _date = State(initialValue: previous?.timing.earliest ?? .now)
        if case .day(_, let zone) = previous?.timing {
            _dateOnly = State(initialValue: true)
            self.zone = TimeZone(identifier: zone) ?? .current
        } else {
            _dateOnly = State(initialValue: false)
            zone = .current
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Neighbor", text: $name)
                    Picker("Source", selection: $source) {
                        Text("Player report").tag(NeighborReportSource.playerReport)
                        Text("Screenshot").tag(NeighborReportSource.screenshot)
                    }
                    Toggle("I only know the date", isOn: $dateOnly)
                    DatePicker(dateOnly ? String(localized: "Date of chat") : String(localized: "Time of chat"), selection: $date, in: ...Date.now,
                               displayedComponents: dateOnly ? .date : [.date, .hourAndMinute])
                        .environment(\.timeZone, zone)
                    if dateOnly { Text("Calendar time zone · \(zone.identifier)").font(.footnote) }
                    Button(previous == nil ? String(localized: "Save chat report") : String(localized: "Update chat report")) {
                        Task { await save() }
                    }.disabled(!validName)
                }
                .disabled(saving)
                if previous != nil {
                    Button("Forget saved chat", role: .destructive) { confirmingForget = true }.disabled(saving)
                }
                if let problem { Text(problem) }
            }
            .navigationTitle("Confirmed Neighbor chat")
            .barStays()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) } }
            .interactiveDismissDisabled(saving)
            .confirmationDialog("Forget this chat?", isPresented: $confirmingForget, titleVisibility: .visible) {
                Button("Forget saved chat", role: .destructive) { Task { await forget() } }
            }
        }
    }

    private var validName: Bool { (1...300).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count) }

    @MainActor private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let timing: NeighborReportTime = dateOnly ? .day(containing: date, in: zone) : .instant(date)
        let report = NeighborChatReport(id: previous?.id ?? id, name: name, timing: timing, source: source)
        do {
            changed(try await journal.recordNeighborChat(report, replacing: previous, in: scope))
            dismiss()
        } catch { problem = PlayerError.message(error, fallback: "Couldn’t complete this conversation entry. Check the details and try again.") }
    }

    @MainActor private func forget() async {
        guard let previous, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            changed(try await journal.forgetNeighborChat(previous, in: scope))
            dismiss()
        } catch { problem = PlayerError.message(error, fallback: "Couldn’t remove the conversation entry. Check the list before trying again.") }
    }
}
