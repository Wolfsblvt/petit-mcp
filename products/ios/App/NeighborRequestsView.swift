import PlanetCore
import SwiftUI

struct NeighborRequestsView: View {
    private struct Draft: Identifiable {
        let id = UUID()
        var goal: PlayGoal?
    }

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var plan: PlayGoals?
    @State private var draft: Draft?
    @State private var failure: String?
    @State private var goalMoment: GoalMoment?

    var body: some View {
        GuidePage(.neighbors, title: "Neighbor requests") {
            Section {
                Button("Report a Neighbor request") { draft = Draft() }.disabled(plan == nil)
                if !sample { Link("Published Neighbor request examples", destination: NeighborRequest.catalogue) }
            } footer: { Text("Record the objective and status you confirmed in game. Published examples are reference only.") }
            if let plan {
                let goals = plan.goals.filter { $0.neighborRequest != nil }
                if goals.isEmpty { Text("No request reports on this planet yet.").foregroundStyle(.secondary) }
                ForEach(goals.reversed()) { goal in
                    if let report = goal.neighborRequest { saved(report, on: goal) }
                }
            } else if failure == nil { ProgressView("Opening request reports…") }
            if let failure {
                Text(failure)
                Button("Reload requests") { Task { await load() } }
            }
        }
        .task(id: scope) { await load() }
        .sheet(item: $draft, onDismiss: { Task { await load() } }) { draft in
            NeighborRequestEditor(journal: journal, scope: scope, previous: draft.goal,
                                  onFinish: sample ? nil : { goalMoment = $0 })
        }
        .goalMomentOffer($goalMoment, in: scope)
    }

    private func saved(_ report: NeighborRequest, on goal: PlayGoal) -> some View {
        GuideSection(report.kind.label(copy: .player)) {
            Text(report.goalTitle).font(.headline)
            Text(report.objective)
            Text("\(report.status.label(copy: .player)) · \(report.provenance(copy: .player))").font(.footnote).foregroundStyle(.secondary)
            Text(goal.completed ? String(localized: "Finished in the play plan") : (goal.isPutAway ? String(localized: "Put away in the play plan") : String(localized: "Open in the play plan")))
                .font(.footnote).foregroundStyle(.secondary)
            Button("Update report") { draft = Draft(goal: goal) }
            NavigationLink("Open this play goal") {
                PlayPlanView(journal: journal, scope: scope, sample: sample, requestedGoalID: goal.id)
            }
            if report.kind == .bondMemo, let title = report.title {
                NavigationLink("Look up this Memo") {
                    MemoGuideView(journal: journal, scope: scope, sample: sample,
                                  initialQuery: title, initialNeighbor: report.neighbor)
                }
            }
        }
    }

    @MainActor private func load() async {
        do {
            plan = try await journal.read(scope)
            failure = nil
        } catch { failure = PlayerError.message(error, fallback: "Couldn’t complete this request entry. Check the details and try again.") }
    }
}

struct NeighborRequestEditor: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    private let previous: PlayGoal?
    private let onFinish: ((GoalMoment) -> Void)?
    @Environment(\.gameNames) private var gameNames
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID()
    @State private var neighbor: String
    @State private var title: String
    @State private var objective: String
    @State private var kind: NeighborRequest.Kind
    @State private var status: NeighborRequest.Status
    @State private var source: NeighborReportSource
    @State private var dated: Bool
    @State private var observedAt: Date
    @State private var saving = false
    @State private var failure: String?

    init(journal: PlayGoalJournal, scope: PlayGoalScope, previous: PlayGoal? = nil, memoTitle: String? = nil,
         neighbor: String = "", onFinish: ((GoalMoment) -> Void)? = nil) {
        self.journal = journal
        self.scope = scope
        self.previous = previous
        self.onFinish = onFinish
        let report = previous?.neighborRequest
        _neighbor = State(initialValue: report?.neighbor ?? neighbor)
        _title = State(initialValue: report?.title ?? memoTitle ?? "")
        _objective = State(initialValue: report?.objective ?? "")
        _kind = State(initialValue: report?.kind ?? (memoTitle == nil ? .request : .bondMemo))
        _status = State(initialValue: report?.status ?? .open)
        _source = State(initialValue: report?.source ?? .playerReport)
        _dated = State(initialValue: report?.observedAt != nil)
        _observedAt = State(initialValue: report?.instant ?? .now)
    }

    private var report: NeighborRequest {
        let original = previous?.neighborRequest
        let stamp = original?.instant == observedAt ? original?.observedAt : PlanetReading.exportTimestamp(observedAt)
        return NeighborRequest(neighbor: neighbor, title: title, objective: objective, kind: kind, status: status,
                               source: source, observedAt: dated ? stamp : nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("What you saw in game") {
                    TextField("Neighbor", text: $neighbor)
                    TextField("Title, if shown", text: $title)
                    TextField("Current objective", text: $objective, axis: .vertical)
                        .accessibilityLabel("Current objective").lineLimit(2...5)
                    Picker("Kind", selection: $kind) {
                        ForEach(NeighborRequest.Kind.allCases, id: \.self) { kind in Text(kind.label(copy: .player)).tag(kind) }
                    }
                    Picker("Status shown in game", selection: $status) {
                        Text("Open").tag(NeighborRequest.Status.open)
                        Text("Complete").tag(NeighborRequest.Status.completed)
                    }
                }
                Section("Observation") {
                    Picker("Source", selection: $source) {
                        Text("Player report").tag(NeighborReportSource.playerReport)
                        Text("Screenshot").tag(NeighborReportSource.screenshot)
                    }
                    Toggle("I know the observation time", isOn: $dated)
                    if dated { DatePicker("Observed on", selection: $observedAt, in: ...Date.now) }
                }
                if let failure { Text(failure) }
                if saving { ProgressView("Saving request…") }
            }
            .disabled(saving)
            .navigationTitle(previous == nil ? String(localized: "Report a Neighbor request") : String(localized: "Update request report"))
            .navigationBarTitleDisplayMode(.inline)
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(saving || !report.valid)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    @MainActor private func save() async {
        guard !saving else { return }
        let current = report
        saving = true
        defer { saving = false }
        do {
            let goal = try await journal.recordNeighborRequest(current, goalID: previous?.id ?? id,
                                                               replacing: previous?.neighborRequest, in: scope)
            if goal.completed && previous?.completed != true {
                onFinish?(GoalMoment(goal: goal, journal: journal, scope: scope, names: gameNames))
            }
            dismiss()
        } catch { failure = PlayerError.message(error, fallback: "Couldn’t complete this request entry. Check the details and try again.") }
    }
}
