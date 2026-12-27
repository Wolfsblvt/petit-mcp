import PlanetCore
import SwiftUI

struct SnowfallView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var footprints: Snowfall.Footprints?
    @State private var guide: SnowfallGuide?
    @State private var query = ""
    @State private var neighbor: String?
    @State private var hasTravelPass: Bool?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        List {
            Section {
                Text(Snowfall.period(at: Date()))
                DisclosureGroup("Travel Pass timing") {
                    Text(Snowfall.passSales(at: Date()))
                    Text(Snowfall.passRequirement)
                }
                if let footprints {
                    Text(footprints.summary)
                    Text(footprints.details).font(.footnote)
                }
                Link("Official event rules", destination: Snowfall.notice)
            }
            Section("Move-in invitations") {
                ForEach(Snowfall.neighbors, id: \.self) { name in
                    NavigationLink(name) {
                        SnowfallPlan(journal: journal, scope: scope, sample: sample, neighbor: name,
                                     hasTravelPass: $hasTravelPass)
                    }
                }
            }
            Section {
                if let guide {
                    if let notice = guide.offlineNotice { Text(notice).font(.footnote) }
                    Picker("Neighbor", selection: $neighbor) {
                        Text("All").tag(String?.none)
                        ForEach(Snowfall.neighbors, id: \.self) { name in Text(name).tag(Optional(name)) }
                    }
                    TextField("Find a reward", text: $query)
                    let matches = guide.search(query, neighbor: neighbor)
                    if matches.isEmpty { Text("Try a shorter English name or choose All.") }
                    ForEach(matches) { reward in
                        NavigationLink {
                            SnowfallPlan(journal: journal, scope: scope, sample: sample,
                                         neighbor: reward.neighbor, target: (guide, reward), footprints: footprints,
                                         hasTravelPass: $hasTravelPass)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(reward.title).font(.headline)
                                Text(reward.label).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !sample { Link("Miracle Parade · Keepsakes", destination: SnowfallGuide.source) }
                } else if let failure {
                    Text(failure)
                    Button("Try again") { attempt += 1 }
                } else { ProgressView("Opening Keepsakes…") }
            } header: {
                Text(sample ? "Sample Keepsakes" : "Neighbor Keepsakes · Miracle Parade")
            }
        }
        .navigationTitle("Season of Snowfall")
        .scrollDismissesKeyboard(.immediately)
        .task(id: attempt) {
            failure = nil
            do {
                if sample {
                    guard let file = Bundle.main.url(forResource: "sample-snowfall", withExtension: "json") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    guide = try JSONDecoder().decode(SnowfallGuide.self, from: Data(contentsOf: file))
                } else { guide = try await SnowfallGuide.load() }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct SnowfallPlan: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let neighbor: String
    var target: (SnowfallGuide, SnowfallGuide.Reward)?
    var footprints: Snowfall.Footprints?
    @Binding var hasTravelPass: Bool?
    @State private var completed = ""
    @State private var remaining = ""
    @State private var balance = ""
    @State private var encounters: Int?
    @State private var bond: Int?
    @State private var usingDatedReport = false
    @State private var observedAt = Date()
    @State private var draft: PlayGoal?
    @State private var saved = false

    var body: some View {
        let now = Date()
        Form {
            if let (guide, reward) = target {
                let access = reward.access(hasTravelPass: hasTravelPass, at: now)
                Section {
                    Text(reward.title).font(.headline)
                    Text(reward.details)
                    if let notice = guide.offlineNotice { Text(notice).font(.footnote) }
                    if reward.track == "Travel Pass", (Snowfall.start..<Snowfall.end).contains(now) {
                        Picker("Travel Pass access", selection: $hasTravelPass) {
                            Text("Unknown").tag(Bool?.none)
                            Text("Travel or Wonder pass").tag(Optional(true))
                            Text("No pass").tag(Optional(false))
                        }
                    }
                    Text(access)
                    if reward.track == "Travel Pass" {
                        Text(Snowfall.passSales(at: now)).font(.footnote)
                        if hasTravelPass == false, (Snowfall.start..<Snowfall.end).contains(now) {
                            let free = guide.freeAlternatives(for: reward).map(\.title)
                            if !free.isEmpty { Text("Free rewards at this stage · " + free.joined(separator: ", ")) }
                        }
                    }
                }
                Section {
                    TextField("Last completed stage", text: $completed)
                    TextField("Still needed for next stage", text: $remaining)
                    TextField("Archiboos on hand", text: $balance)
                } header: {
                    Text("Your progress with \(neighbor)")
                } footer: {
                    Text("Leave unknown amounts blank. Use 0 before completing stage one. Both reward tracks share one stage cost.")
                }
                .keyboardType(.numberPad)
                if [completed, remaining, balance].contains(where: { !$0.isEmpty && (Int($0) ?? -1) < 0 }) {
                    Text("Enter whole numbers starting at zero.")
                } else if !remaining.isEmpty && completed.isEmpty {
                    Text("Include the last completed stage.")
                } else {
                    let result = guide.budget(for: reward, completed: Int(completed), remaining: Int(remaining),
                                              balance: Int(balance), footprints: footprints, at: now)
                    let source = sample ? "Sample Keepsakes" : "Miracle Parade"
                    let context = [reward.details, source, access, guide.offlineNotice, footprints?.summary,
                                   footprints?.details].compactMap { $0 }
                    resultSection(result, title: "Check \(reward.title) with \(neighbor)", context: context.joined(separator: "\n"), at: now)
                    if let footprints {
                        Section("Selected Footprints") {
                            Text(footprints.summary)
                            Text(footprints.details)
                        }
                    }
                }
            } else {
                Section {
                    progress("Starsea encounters", value: $encounters)
                    progress("Bond level", value: $bond)
                    Toggle("Use a dated report", isOn: $usingDatedReport)
                    if usingDatedReport {
                        DatePicker("Observed on", selection: $observedAt, in: ...now)
                    }
                } footer: { Text(Snowfall.requirements) }
                let reading = usingDatedReport ? observedAt : nil
                let context = [Snowfall.requirements, reading.map { "Player report from \($0.ISO8601Format())." }]
                    .compactMap { $0 }.joined(separator: "\n")
                resultSection(Snowfall.invitation(neighbor, encounters: encounters, bond: bond, observedAt: reading, at: now),
                              title: "Check \(neighbor)’s move-in invitation", context: context, at: now)
            }
        }
        .navigationTitle(neighbor)
        .scrollDismissesKeyboard(.immediately)
        .sheet(item: $draft) { item in
            PlayGoalEditor(goal: item, existing: false, journal: journal, scope: scope, sample: sample,
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved = true
                           }, delete: {})
        }
    }

    private func progress(_ title: String, value: Binding<Int?>) -> some View {
        Picker(title, selection: value) {
            Text("Unknown").tag(Int?.none)
            Text("0").tag(Optional(0))
            Text("1").tag(Optional(1))
            Text("2 or more").tag(Optional(2))
        }
    }

    private func resultSection(_ result: String, title: String, context: String, at now: Date) -> some View {
        Section {
            Text(result).font(.headline)
            Text(Snowfall.period(at: now))
            if saved {
                Text("Added to your play plan")
            } else {
                Button("Add to play plan") {
                    var goal = PlayGoal(title: title)
                    goal.setNote([context, result, Snowfall.period(at: now), Snowfall.notice.absoluteString].joined(separator: "\n"))
                    draft = goal
                }
            }
        } header: {
            Text(target == nil ? "Next step" : "Your estimate")
        } footer: {
            Text("Check your progress in game. Only the goal and its note are saved.")
        }
    }
}
