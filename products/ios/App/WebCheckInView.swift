import PlanetCore
import SwiftUI

/// The check-in sequence belongs to the web event, independently of any saved planet.
struct WebCheckInView: View {
    @State private var calendar: WebCheckIn?
    @State private var count = ""
    @State private var reward = ""
    @State private var loading = false
    @State private var failed = false
    @State private var sample = false

    var body: some View {
        List {
            Section {
                Button(loading ? "Reading rewards…" : "Read this month’s rewards") {
                    loading = true
                }
                Button("Explore sample rewards") {
                    sample = true
                    calendar = .sample
                    failed = false
                    count = ""
                    reward = ""
                }
                if failed { Text("Couldn’t load the public calendar. Try again or check HoYoLAB directly.") }
            } footer: {
                Text("The calendar uses HoYoLAB’s public reward list. It can’t check your sign-in or claim rewards. Daily tasks in the game are separate.")
            }
            .disabled(loading)
            if let calendar {
                Section {
                    TextField("Rewards claimed this month", text: $count)
                        .keyboardType(.numberPad)
                    Picker("Find a reward", selection: $reward) {
                        Text("Next in sequence").tag("")
                        ForEach(calendar.rewardNames, id: \.self) { name in Text(name).tag(name) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("web-reward")
                    if !count.isEmpty || !reward.isEmpty {
                        Text(calendar.next(after: count.isEmpty ? nil : (Int(count) ?? -1),
                                           reward: reward.isEmpty ? nil : reward))
                            .font(.headline)
                    }
                } header: {
                    Text(sample ? "Sample rewards" : calendar.monthName + " rewards")
                } footer: {
                    Text("Use the number of rewards already claimed, not the day of the month. Your count stays on this screen.")
                }
                Section("In claim order") {
                    ForEach(calendar.rewardLines, id: \.self) { Text($0) }
                    if !sample { Text("Read " + calendar.observedAt.formatted()).font(.footnote) }
                }
            }
            Link("Open official web check-in", destination: WebCheckIn.page)
        }
        .navigationTitle("Web check-in")
        .scrollDismissesKeyboard(.immediately)
        .task(id: loading) {
            guard loading else { return }
            defer { loading = false }
            failed = false
            do {
                let latest = try await WebCheckIn.load()
                try Task.checkCancellation()
                if sample || calendar?.month != latest.month {
                    count = ""
                    reward = ""
                } else if !latest.rewardNames.contains(reward) {
                    reward = ""
                }
                sample = false
                calendar = latest
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
