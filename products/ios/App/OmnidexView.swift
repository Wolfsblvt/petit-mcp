import PlanetCore
import SwiftUI

struct OmnidexView: View {
    let progress: OmnidexProgress
    @Binding var focus: CollectionFocus
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        List {
            Section {
                Picker("Collection focus", selection: Binding(get: { focus }, set: selectFocus)) {
                    ForEach(CollectionFocus.allCases, id: \.self) { Text($0.title).tag($0) }
                }.disabled(saving)
                if failed { Text("Couldn’t save the focus for this planet. Try again.") }
            } footer: {
                Text("Closest to finishing counts the discoveries left. Least explored compares the share collected in each category.")
            }
            let unfinished = progress.unfinished(focus)
            if !unfinished.isEmpty {
                Section("Unfinished") {
                    ForEach(unfinished, id: \.category) { visit in
                        VStack(alignment: .leading) {
                            LabeledContent(visit.category.capitalized, value: "\(visit.collected) of \(visit.total)")
                            ProgressView(value: Double(visit.collected), total: Double(visit.total))
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            categorySection("Complete", progress.categories.filter { $0.remaining == 0 })
            categorySection("Counts to check", progress.categories.filter { $0.remaining == nil })
            Section("Reading") {
                Text(progress.source)
                Text(progress.observedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }.navigationTitle("Omnidex progress")
    }

    @ViewBuilder private func categorySection(_ title: String, _ rows: [OmnidexProgress.Category]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { row in LabeledContent(row.id.capitalized, value: row.counts) }
            }
        }
    }

    private func selectFocus(_ choice: CollectionFocus) {
        guard choice != focus, !saving else { return }
        saving = true
        failed = false
        Task { @MainActor in
            defer { saving = false }
            do {
                try await journal.setCollectionFocus(choice, in: scope)
                focus = choice
            } catch { failed = true }
        }
    }
}
