import PlanetCore
import PlanetTools
import SwiftUI

struct FirstMoveView: View {
    let journal: ImportedJournal
    let roles: [PlanetReading.Role]
    @State private var role: PlanetReading.Role?
    @State private var visitMinutes = ""
    @FocusState private var editingMinutes: Bool

    init(journal: ImportedJournal, roles: [PlanetReading.Role]) {
        self.journal = journal
        self.roles = roles
        _role = State(initialValue: roles.count == 1 ? roles[0] : nil)
    }

    var body: some View {
        List {
            Section {
                if !roles.isEmpty {
                    Picker("Plan", selection: $role) {
                        Text("My device plan").tag(nil as PlanetReading.Role?)
                        ForEach(roles, id: \.self) { role in
                            Text("Planet \(role.uid) · \(role.server)").tag(Optional(role))
                        }
                    }
                }
                TextField("Minutes for this visit", text: $visitMinutes)
                    .keyboardType(.numberPad).focused($editingMinutes)
            } footer: {
                Text("Leave the time empty to use this plan’s saved budget.")
            }
            FirstMoveDetails(journal: journal, role: role, visitMinutes: $visitMinutes)
                .id(role)
        }
        .navigationTitle("First move")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editingMinutes = false }
            }
        }
    }
}

private struct FirstMoveDetails: View {
    let journal: ImportedJournal
    let role: PlanetReading.Role?
    @Binding var visitMinutes: String
    @State private var saved: (scope: PlayGoalScope, plan: PlayGoals, progress: OmnidexProgress?, rosterCard: PlanetReading?)?
    @State private var finished: (goal: PlayGoal, before: String, after: String)?
    @State private var updating = false
    @State private var changeFailed = false
    @State private var shop: HomeShopReading?
    @State private var shopFailed = false
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Section("This visit") {
            if let saved {
                if visitMinutes == "0" {
                    Text("That’s all the time planned. Enter more minutes to keep playing.")
                } else if validMinutes(visitMinutes) {
                    let advice = LocalPlanetSession.firstMoves(plan: saved.plan, availableMinutes: Int(visitMinutes),
                                                               progress: saved.progress, rosterCard: saved.rosterCard)
                    let first = saved.plan.agenda(availableMinutes: Int(visitMinutes)).selected.first
                    ForEach(Array(advice.enumerated()), id: \.offset) { index, line in
                        Text(line).font(index == 0 ? .headline : .body).textSelection(.enabled)
                        if index == 0, let goal = first {
                            RecipeIngredientLink(goal: goal, journal: .device, scope: saved.scope, sample: false) { updated in
                                self.saved = (saved.scope, updated, saved.progress, saved.rosterCard)
                            }
                            let remaining = (Int(visitMinutes) ?? saved.plan.minutes).map { $0 - (goal.minutes ?? 0) }
                            Button(finishLabel(remaining)) {
                                change(goal, completed: true, minutes: remaining.map(String.init) ?? visitMinutes)
                            }
                            .accessibilityIdentifier("finish-first-goal")
                            .disabled(updating)
                        }
                    }
                } else {
                    Text("Enter a whole number from 1 to 1440 minutes.")
                }
                if let finished, saved.plan.goals.contains(where: { $0.id == finished.goal.id && $0.completed }) {
                    Button("Undo finish · \(finished.goal.title)") {
                        let restored = visitMinutes == finished.after ? finished.before : visitMinutes
                        change(finished.goal, completed: false, minutes: restored)
                    }
                    .accessibilityIdentifier("undo-first-goal")
                    .disabled(updating)
                }
                NavigationLink("Edit this plan") { PlayPlanView(journal: .device, scope: saved.scope) }
                if saved.scope == .personal, !saved.plan.watches.isEmpty {
                    if let shop {
                        let times = [Date.now, shop.observedAt, shop.endsAt, shop.board?.observedAt].compactMap { $0 }
                        TimelineView(.explicit(times.sorted())) { context in
                            ForEach(saved.plan.watches) { watch in
                                let result = watch.evaluate(shop, at: context.date)
                                if result.reached {
                                    VStack(alignment: .leading) {
                                        Text(watch.label).font(.headline)
                                        MarketAdviceView(advice: result.advice)
                                        Text("Shop observed " + shop.observedAt.formatted()).font(.footnote)
                                    }
                                }
                            }
                        }
                    } else if shopFailed {
                        Text("Couldn’t open the shop to check price targets.")
                    }
                    NavigationLink("Check price watches") { HomeShopView() }
                }
                if let card = saved.rosterCard {
                    NavigationLink("Plan Neighbor visits") {
                        NeighborRoundView(card: card, journal: .device, scope: saved.scope) { updated in
                            self.saved = (saved.scope, updated, saved.progress, card)
                        }
                    }
                }
            } else if failed {
                Text("Couldn’t open this plan.")
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Opening plan…")
            }
        }
        .alert("Couldn’t update this goal", isPresented: $changeFailed) {
            Button("Reload plan") { attempt += 1 }
        } message: { Text("Your visit time is unchanged. Check the saved plan and try again.") }
        .task(id: attempt) {
            failed = false
            do {
                var scope = PlayGoalScope.personal
                var progress: OmnidexProgress?
                var rosterCard: PlanetReading?
                if let role {
                    scope = PlayGoalScope(journalID: try await journal.journalID(), role: role)
                    let readings = try await journal.readings(for: role)
                    progress = OmnidexProgress(for: role, in: readings)
                    rosterCard = readings.first { $0.roster != nil }
                }
                let plan = try await PlayGoalJournal.device.read(scope)
                if scope == .personal, !plan.watches.isEmpty {
                    do { shop = try await HomeShopJournal.device.read(); shopFailed = false }
                    catch { shop = nil; shopFailed = true }
                }
                try Task.checkCancellation()
                saved = (scope, plan, progress, rosterCard)
            } catch {
                if !Task.isCancelled { saved = nil; failed = true }
            }
        }
    }

    private func finishLabel(_ remaining: Int?) -> String {
        guard let remaining else { return "Finish this goal" }
        if remaining == 0 { return "Finish this goal and end the visit" }
        return "Finish and plan for \(remaining) min"
    }

    private func change(_ goal: PlayGoal, completed: Bool, minutes: String) {
        guard let saved, !updating else { return }
        let before = visitMinutes
        updating = true
        Task {
            defer { updating = false }
            do {
                let plan = try await PlayGoalJournal.device.setCompleted(completed, id: goal.id, in: saved.scope)
                self.saved = (saved.scope, plan, saved.progress, saved.rosterCard)
                finished = completed ? (goal, before, minutes) : nil
                if visitMinutes == before { visitMinutes = minutes }
            } catch { changeFailed = true }
        }
    }
}
