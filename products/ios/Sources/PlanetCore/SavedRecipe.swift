import Foundation

/// The public recipe instructions a player deliberately kept with a goal.
public struct SavedRecipe: Codable, Equatable, Sendable {
    public let slug: String
    public private(set) var recipeID: String?
    public let title: String
    public let station: String?
    public let quality: String?
    public let ingredients: [String]
    public let hasIngredientSlots: Bool
    private var materialCraft: Bool?
    public var isMaterialCraft: Bool { materialCraft == true }
    public var defaultGoalTitle: String { (isMaterialCraft ? "Craft " : "Cook ") + title }
    public private(set) var requirements: [RecipeRequirement]?
    public private(set) var marketIDs: [String: String]?
    public private(set) var savedAt: Date
    private var syntheticExample: Bool?
    public var source: URL? {
        syntheticExample == true ? nil : URL(string: "https://miracleparade.com/recipes/")!.appendingPathComponent(slug)
    }

    public init(_ recipe: RecipeGuide.Recipe, at date: Date = Date()) {
        slug = recipe.slug
        recipeID = recipe.id
        title = recipe.title
        station = recipe.station
        quality = recipe.quality
        savedAt = date
        let slots = recipe.dish?.slots ?? []
        let materials = recipe.materialRequirements
        let all = slots.map(\.requirement) + materials
        hasIngredientSlots = !all.isEmpty
        requirements = all.isEmpty ? nil : all
        materialCraft = recipe.isMaterialCraft ? true : nil
        marketIDs = recipe.marketIDs
        if all.isEmpty { ingredients = recipe.ingredients.map { [$0] } ?? [] }
        else {
            ingredients = slots.map { slot in
                var line = (slot.qty.map { "\($0) × " } ?? "") + slot.title
                if !slot.examples.isEmpty { line += " — options: " + slot.examples.joined(separator: ", ") }
                return line
            } + materials.map { row in (row.quantity.map { "\($0) × " } ?? "") + row.label }
        }
    }

    public var instructions: [String] {
        var lines = [title]
        if let station {
            lines.append("Cooked in: " + station)
            if source != nil { lines += MemoGuide.applianceClues(in: station) }
        }
        if let quality { lines.append("Quality: " + quality) }
        lines += ingredients.isEmpty ? ["No ingredient list was supplied."] : ingredients
        lines.append(source.map { "Community recipe reference: " + $0.absoluteString } ?? "Synthetic recipe for the sample planet.")
        return lines
    }

    /// Adding the same dish again preserves richer detail and the date of an unchanged snapshot.
    func updating(_ previous: SavedRecipe?) -> Self {
        guard let previous, previous.slug == slug else { return self }
        if previous.hasIngredientSlots && !hasIngredientSlots { return previous }
        var refreshed = self
        if marketIDs == nil, requirements == previous.requirements { refreshed.marketIDs = previous.marketIDs }
        var comparable = refreshed
        comparable.savedAt = previous.savedAt
        return comparable == previous ? previous : refreshed
    }
}
