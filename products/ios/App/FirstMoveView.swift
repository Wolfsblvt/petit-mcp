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
            FirstMoveDetails(journal: journal, role: role, visitMinutes: visitMinutes)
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
    let visitMinutes: String
    @State private var saved: (scope: PlayGoalScope, plan: PlayGoals, progress: OmnidexProgress?, rosterCard: PlanetReading?)?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Section("This visit") {
            if let saved {
                if validMinutes(visitMinutes) {
                    let advice = LocalPlanetSession.firstMoves(plan: saved.plan, availableMinutes: Int(visitMinutes),
                                                               progress: saved.progress, rosterCard: saved.rosterCard)
                    ForEach(Array(advice.enumerated()), id: \.offset) { index, line in
                        Text(line).font(index == 0 ? .headline : .body).textSelection(.enabled)
                    }
                    if let goal = saved.plan.agenda(availableMinutes: Int(visitMinutes)).selected.first {
                        RecipeIngredientLink(goal: goal, journal: .device, scope: saved.scope, sample: false) { updated in
                            self.saved = (saved.scope, updated, saved.progress, saved.rosterCard)
                        }
                    }
                } else {
                    Text("Enter a whole number from 1 to 1440 minutes.")
                }
                NavigationLink("Edit this plan") { PlayPlanView(journal: .device, scope: saved.scope) }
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
                try Task.checkCancellation()
                saved = (scope, plan, progress, rosterCard)
            } catch {
                if !Task.isCancelled { saved = nil; failed = true }
            }
        }
    }
}
