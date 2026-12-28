import PlanetCore
import SwiftUI

struct CropGradePicker: View {
    @Environment(\.gameNames) private var gameNames
    var excluding: Set<String> = []
    let choose: (CropGrade) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var grades: [CropGrade]?
    @State private var query = ""
    @State private var error: String?

    var body: some View {
        List {
            if let grades {
                let matches = CropGrade.matches(grades, query: query)
                if matches.isEmpty {
                    Text(grades.isEmpty ? String(localized: "The catalogue has no identifiable harvest grades.") : String(localized: "No crop matches this search."))
                }
                ForEach(matches) { grade in
                    Button {
                        choose(grade)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(grade.name)
                            Text("Market item \(grade.itemID)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(excluding.contains(grade.itemID))
                }
            } else if let error {
                Text(error)
                Button("Try again") { Task { await load() } }
            } else {
                ProgressView("Reading harvest grades…")
            }
        }
        .navigationTitle("Miracle Parade crops")
        .searchable(text: $query, prompt: Text("Crop name or grade ID"))
        .task(id: gameNames.code) { await load() }
    }

    private func load() async {
        error = nil
        do {
            let result = try await CatalogueReader.shared.cropGrades(language: gameNames.code)
            try Task.checkCancellation()
            grades = result
        }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
