import PlanetCore
import SwiftUI

struct RecipeGuideView: View {
    var journal: PlayGoalJournal = .device
    var scope: PlayGoalScope = .personal
    var sample = false
    @State private var draft = ""
    @State private var searchID: UUID?
    @State private var query = ""
    @State private var recipes: [RecipeGuide.Recipe] = []
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        List {
            if sample {
                Section {
                    NavigationLink("Try a sample cooking goal") { SampleCookingView(journal: journal, scope: scope) }
                    NavigationLink("Try two recipes together") {
                        SampleCookingView(journal: journal, scope: scope, includeCrackers: true)
                    }
                } footer: { Text("Use the sample planet’s bag offline. The second example adds goals for a loaf and crackers that share the same Wheat.") }
            }
            Section {
                TextField("Recipe name", text: $draft).submitLabel(.search).onSubmit(search)
                Button("Search recipes", action: search).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: { Text("Search terms go to Miracle Parade, a community catalogue. Results are in English.") }
            if busy { ProgressView("Looking up recipes…") }
            if let message { Text(message).foregroundStyle(.secondary) }
            if !recipes.isEmpty {
                Section("Recipes matching “\(query)”") {
                    ForEach(recipes) { recipe in
                        NavigationLink { RecipeDetailView(summary: recipe, journal: journal, scope: scope, sample: sample) } label: {
                            VStack(alignment: .leading) {
                                Text(recipe.title)
                                if let ingredients = recipe.ingredients { Text(ingredients).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Recipe guide")
        .task(id: searchID) {
            guard searchID != nil else { return }
            do {
                let result = try await RecipeGuide.shared.search(query)
                try Task.checkCancellation()
                recipes = result
                if result.isEmpty { message = "No matching recipes. Try another name." }
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            busy = false
        }
    }

    private func search() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        query = text
        recipes = []
        message = nil
        busy = true
        searchID = UUID()
    }
}

private struct RecipeDetailView: View {
    let summary: RecipeGuide.Recipe
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var full: RecipeGuide.Recipe?
    @State private var message: String?
    @State private var attempt = 0
    @State private var addingGoal = false
    @State private var goalNotice: String?

    var body: some View {
        let recipe = full ?? summary
        let planName = scope.role == nil ? "My play plan" : "This planet’s plan"
        List {
            Section {
                if let station = recipe.station { LabeledContent("Cooked in", value: station) }
                if let quality = recipe.quality { LabeledContent("Quality", value: quality) }
            }
            if !recipe.isMaterialCraft {
                Section("Ingredients") {
                    if let slots = recipe.dish?.slots, !slots.isEmpty {
                        ForEach(Array(slots.enumerated()), id: \.offset) { _, slot in
                            VStack(alignment: .leading) {
                                Text((slot.qty.map { "\($0) × " } ?? "") + slot.title)
                                if !slot.examples.isEmpty { Text("Options: " + slot.examples.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    } else if let ingredients = recipe.ingredients { Text(ingredients) }
                    else if full != nil { Text("The catalogue gives no ingredients for this entry.") }
                }
            }
            if !recipe.materialRequirements.isEmpty {
                Section("Crafting materials") {
                    ForEach(Array(recipe.materialRequirements.enumerated()), id: \.offset) { _, row in
                        LabeledContent(row.label, value: row.quantity.map { "\($0) required" } ?? "Check quantity in game")
                    }
                }
            }
            if let message {
                Text(message)
                Button("Try again") { attempt += 1 }
            } else if full == nil { ProgressView("Loading ingredient options…") }
            Section(planName) {
                Button(recipe.isMaterialCraft ? "Add crafting goal" : "Add cooking goal") {
                    addingGoal = true
                    Task { @MainActor in
                        defer { addingGoal = false }
                        do {
                            let saved = SavedRecipe(recipe)
                            let goal = try await journal.change(.save, title: saved.defaultGoalTitle, recipe: saved, in: scope)
                            if goal.completed { goalNotice = "Already completed in this plan." }
                            else if full == nil { goalNotice = "Saved the available recipe details in this plan." }
                            else { goalNotice = "Recipe saved in this plan for offline use." }
                        } catch PlayGoalJournal.InputError.ambiguousGoal {
                            goalNotice = "Several goals have this name. Open the plan to choose one."
                        } catch { goalNotice = "Couldn’t save the recipe goal. Try again." }
                    }
                }.disabled(addingGoal || (full == nil && message == nil))
                if let goalNotice { Text(goalNotice).font(.footnote).foregroundStyle(.secondary) }
                NavigationLink(scope.role == nil ? "Open My play plan" : "Open this planet’s plan") {
                    PlayPlanView(journal: journal, scope: scope, sample: sample)
                }
                if sample { Text("Goals in the sample last while the sample planet is open.").font(.footnote) }
            }
            Link("View on Miracle Parade", destination: recipe.source)
        }
        .navigationTitle(summary.title)
        .task(id: attempt) {
            message = nil
            do { full = try await RecipeGuide.shared.recipe(summary.slug) }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}
