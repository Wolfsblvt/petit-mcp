import PlanetCore
import SwiftUI

struct DailyGuideView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: DailyGuide?
    @State private var query = ""
    @State private var board: DailyGuide.Board?
    @State private var openIDs: [Int] = []
    @State private var completed = ""
    @State private var draft: DailyGuide.Activity?
    @State private var saved = Set<String>()
    @State private var attempt = 0
    @State private var failure: String?

    var body: some View {
        ScrollViewReader { proxy in
            boards.toolbar {
                if !openIDs.isEmpty {
                    Button("Selected (\(openIDs.count))") {
                        proxy.scrollTo("selection", anchor: .top)
                    }
                }
            }
        }
    }

    private var boards: some View {
        List {
            if let guide {
                if !openIDs.isEmpty { activities(guide).id("selection") }
                Section {
                    Picker("Board", selection: $board) {
                        Text("All boards").tag(DailyGuide.Board?.none)
                        ForEach(DailyGuide.Board.allCases, id: \.self) { item in
                            Text(item.label).tag(Optional(item))
                        }
                    }
                    if board == .bazaar {
                        TextField("First tasks completed", text: $completed).keyboardType(.numberPad)
                        if let count = Int(completed), count >= 0 {
                            Text(guide.bazaarProgress(completed: count))
                        } else if !completed.isEmpty {
                            Text("Enter a whole number, starting at zero.")
                        }
                    }
                } footer: {
                    Text("Pick only tasks you still have open. Your selection lasts until you leave this screen. Saved goals stay in the plan.")
                }
                let matches = guide.entries.filter { item in
                    (board == nil || board == item.board) &&
                    (query.isEmpty || item.label.localizedCaseInsensitiveContains(query) || item.action.localizedCaseInsensitiveContains(query))
                }
                Section {
                    if matches.isEmpty { Text("No matching tasks. Try a shorter title or choose All boards.") }
                    ForEach(matches) { item in
                        let selected = openIDs.contains(item.id)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.action).font(.headline)
                            Text(item.details).foregroundStyle(.secondary)
                            Button(selected ? "Remove from this visit" : "Add to this visit") {
                                if selected { openIDs.removeAll { $0 == item.id } }
                                else { openIDs.append(item.id) }
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel((selected ? "Remove " : "Add ") + item.label)
                        }
                    }
                } header: {
                    Text(sample ? "Sample tasks" : "Miracle Parade · English")
                } footer: {
                    Text("Check the active season and rewards in game. First Bazaar milestones are one-time rewards.")
                }
                if !sample { Link("Miracle Parade · Tasks", destination: DailyGuide.source) }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Opening task boards…") }
        }
        .navigationTitle("Daily tasks")
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $query, prompt: "Task or objective")
        .task(id: attempt) {
            // Selection IDs belong to this particular copy of the task table.
            guard guide == nil else { return }
            failure = nil
            do {
                if sample {
                    guard let file = Bundle.main.url(forResource: "sample-daily", withExtension: "json") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    guide = try JSONDecoder().decode(DailyGuide.self, from: Data(contentsOf: file))
                } else { guide = try await DailyGuide.load() }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .sheet(item: $draft) { item in
            PlayGoalEditor(goal: item.goal(sample: sample), existing: false, journal: journal, scope: scope, sample: sample,
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved.insert(item.id)
                           }, delete: {})
        }
    }

    private func activities(_ guide: DailyGuide) -> some View {
        let activities = guide.activities(openIDs: openIDs)
        return Section {
            ForEach(activities) { activity in
                VStack(alignment: .leading, spacing: 5) {
                    Text(activity.action).font(.headline)
                    ForEach(activity.tasks) { item in
                        Text(item.label).font(.subheadline)
                    }
                    if saved.contains(activity.id) {
                        Text("Added to your play plan").foregroundStyle(.secondary)
                    } else {
                        Button("Plan “\(activity.action)”") { draft = activity }
                            .buttonStyle(.borderless)
                    }
                }
            }
            if let footprints = Snowfall.Footprints(activities) {
                NavigationLink("Compare Snowfall Keepsakes") {
                    SnowfallView(journal: journal, scope: scope, sample: sample, footprints: footprints)
                }
            }
        } header: {
            Text("This visit · \(openIDs.count) selected")
        } footer: {
            Text("Shared objectives come first. Check each counter after you play.")
        }
    }
}
