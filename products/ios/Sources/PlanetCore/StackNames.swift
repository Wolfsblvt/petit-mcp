import Foundation

/// One row of the public name list. Every item the game knows appears in it, whoever holds it.
private struct PublicName: Decodable, Sendable {
    let id: String
    let name: String?
}

extension CatalogueReader {
    static let unnamedNote = "The public name list could not be read. Stacks without a name keep their catalogue ID."

    /// Name the stacks a plan holds only by catalogue ID, such as counts brought in from a portable file.
    ///
    /// The phone reads the whole public list and picks names locally, so the catalogue never learns which items the
    /// player holds. When the list is down, the answer continues with IDs and the note says so. The returned plan is a
    /// copy for answers. It is never saved.
    public func naming(_ plan: PlayGoals) async -> (plan: PlayGoals, note: String?) {
        let unnamed = plan.unnamedStackIDs
        guard !unnamed.isEmpty else { return (plan, nil) }
        do {
            let index = try await read([PublicName].self, path: "search-index", route: "search-index",
                                       params: [.init(name: "lang", value: "eng")])
            var names: [String: String] = [:]
            for row in index where unnamed.contains(row.id) {
                if let name = row.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { names[row.id] = name }
            }
            return (plan.naming(names), nil)
        } catch {
            return (plan, Task.isCancelled ? nil : Self.unnamedNote)
        }
    }
}

extension RecipeGuide {
    /// Name a plan's ID-only stacks from the public list before an answer shows them.
    public func naming(_ plan: PlayGoals) async -> (plan: PlayGoals, note: String?) {
        await reader.naming(plan)
    }
}
