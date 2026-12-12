import PlanetCore
import SwiftUI

struct MemoGuideView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: MemoGuide?
    @State private var query = ""
    @State private var neighbor = ""
    @State private var failure: String?
    @State private var attempt = 0
    @State private var draft: MemoGuide.Entry?
    @State private var saved = Set<String>()

    var body: some View {
        List {
            Section {
                TextField("Memo or feature title", text: $query)
                TextField("Neighbor name or ID", text: $neighbor)
            } footer: {
                Text(sample ? "Sample stories and unlocks for practice." :
                     "Search the English guide on your device. Story clues may include later stages. Check your current objective in game.")
            }
            if let guide {
                let matches = guide.search(query, neighbor: neighbor)
                if matches.isEmpty { Text("No match. Try part of the title or the full Neighbor name.") }
                ForEach(matches) { item in
                    Section(item.category) {
                        Text(item.title).font(.headline)
                        Text(item.details).textSelection(.enabled)
                        if saved.contains(item.id) {
                            Text("Added to your play plan").foregroundStyle(.secondary)
                        } else {
                            Button("Plan “\(item.title)”") { draft = item }
                        }
                    }
                }
                if !sample { Link("Miracle Parade · Memo guide", destination: MemoGuide.source) }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Opening Memo guide…") }
        }
        .navigationTitle("Memos and unlocks")
        .task(id: attempt) {
            failure = nil
            do {
                if sample {
                    guard let file = Bundle.main.url(forResource: "sample-memos", withExtension: "json") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    guide = try JSONDecoder().decode(MemoGuide.self, from: Data(contentsOf: file))
                } else { guide = try await MemoGuide.load() }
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
}
