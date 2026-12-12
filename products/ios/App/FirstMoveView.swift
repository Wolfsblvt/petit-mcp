import PlanetCore
import PlanetTools
import SwiftUI

struct FirstMoveView: View {
    private struct Planet: Hashable {
        let origin: DeviceJournal.Origin
        let role: PlanetReading.Role
    }

    let files: DeviceJournal
    let cards: DeviceJournal
    private let planets: [Planet]
    @State private var planet: Planet?
    @State private var visitMinutes = ""
    @FocusState private var editingMinutes: Bool

    init(files: DeviceJournal, imported: [PlanetReading.Role], cards: DeviceJournal, saved: [PlanetReading.Role]) {
        self.files = files
        self.cards = cards
        let choices = saved.map { Planet(origin: .planetCard, role: $0) } + imported.map { Planet(origin: .files, role: $0) }
        planets = choices
        _planet = State(initialValue: choices.count == 1 ? choices[0] : nil)
    }

    var body: some View {
        List {
            Section {
                if !planets.isEmpty {
                    Picker("Plan", selection: $planet) {
                        Text("My device plan").tag(nil as Planet?)
                        ForEach(planets, id: \.self) { choice in
                            let source = choice.origin == .planetCard ? "Planet Card" : "Files"
                            Text("Planet \(choice.role.uid) · \(choice.role.server) · \(source)").tag(Optional(choice))
                        }
                    }
                }
                TextField("Minutes for this visit", text: $visitMinutes)
                    .keyboardType(.numberPad).focused($editingMinutes)
            } footer: {
                Text("Leave the time empty to use this plan’s saved budget.")
            }
            FirstMoveDetails(journal: planet?.origin == .planetCard ? cards : files, role: planet?.role, visitMinutes: visitMinutes)
                .id(planet)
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
    let journal: DeviceJournal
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
