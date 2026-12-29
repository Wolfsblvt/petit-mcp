import PlanetCore
import SwiftUI

struct ArborView: View {
    let readings: [PlanetReading]
    let role: PlanetReading.Role?
    @State private var guide: ArborGuide?
    @State private var selected = ""
    @State private var level = ""
    @State private var budget = ""
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.growing, title: "Luca Arbor") {
            GuideSection("Your tree") {
                TextField("Current tree level (optional)", text: $level).keyboardType(.numberPad)
                TextField("Luca available (optional)", text: $budget).keyboardType(.numberPad)
            }
            if let guide {
                if !guide.nodes.isEmpty {
                    Picker("Node", selection: $selected) {
                        ForEach(guide.nodes, id: \.self) { Text($0).tag($0) }
                    }
                }
                GuideSection("Rewards and costs") {
                    if !level.isEmpty && (Int(level) ?? 0) < 1 {
                        Text("Enter a positive whole tree level.")
                    } else if !budget.isEmpty && (Int(budget) ?? -1) < 0 {
                        Text("Enter a nonnegative whole Luca amount.")
                    } else {
                        Text(guide.report(readings: readings, role: role, level: Int(level),
                                          node: selected, availableLuca: Int(budget), copy: .player)).textSelection(.enabled)
                    }
                }
            } else if let error {
                Text(error)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Opening the public Arbor table…") }
        }
        .task(id: attempt) {
            error = nil
            do {
                let table = try await ArborGuide.load()
                selected = table.nodes.first ?? ""
                guide = table
            } catch {
                if !Task.isCancelled { self.error = PlayerError.message(error, fallback: "Couldn’t open the Luca Arbor guide. Try again when you’re online.") }
            }
        }
    }
}
