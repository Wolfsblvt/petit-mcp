import Foundation

/// One row of the public name list. Every item the game knows appears in it, whoever holds it.
extension CatalogueReader {
    static let unnamedNote = "The public name list could not be read. Stacks without a name keep their catalogue ID."

    /// Display names are separate from the original observations used to detect a possible gift.
    public func backpackReport(_ plan: PlayGoals, language: String) async throws -> String {
        plan.backpackReport(names: try await backpackNames(for: plan, language: language))
    }

    public func backpackNames(for plan: PlayGoals, language: String) async throws -> GameNames {
        guard let code = GameLanguage(rawValue: language) else { throw Failure.invalidQuery }
        guard !plan.recordedIngredients.isEmpty || !plan.cropBag.isEmpty else { return GameNames() }
        if let saved = savedNames(code) { return saved }
        return try await gameNames(code)
    }

    /// Name the stacks a plan holds only by catalogue ID, such as counts brought in from a portable file.
    ///
    /// The phone reads the whole public list and picks names locally, so the catalogue never learns which items the
    /// player holds. When the list is down, the answer continues with IDs and the note says so. The returned plan is a
    /// copy for answers. It is never saved.
    public func naming(_ plan: PlayGoals, language: String = "eng", copy: AdviceLanguage = .tool) async -> (plan: PlayGoals, note: String?) {
        let unnamed = plan.unnamedStackIDs
        guard !unnamed.isEmpty else { return (plan, nil) }
        do {
            let index = try await nameIndex(language: language, publicGuide: true)
            var names: [String: String] = [:]
            for (row, english) in index where unnamed.contains(row.id) {
                names[row.id] = row.displayName ?? english?.displayName
            }
            return (plan.naming(names), nil)
        } catch {
            return (plan, Task.isCancelled ? nil : copy.core(Self.unnamedNote))
        }
    }
}

extension RecipeGuide {
    /// Resolve labels through this guide’s public reader.
    public func displayNames() async -> GameNames { await reader.displayNames() }

    /// Name a plan's ID-only stacks from the public list before an answer shows them.
    public func naming(_ plan: PlayGoals, language: String = "eng", copy: AdviceLanguage = .tool) async -> (plan: PlayGoals, note: String?) {
        await reader.naming(plan, language: language, copy: copy)
    }
}
