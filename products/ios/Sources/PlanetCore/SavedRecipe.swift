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

    /// A card lists an ingredient the dish needs twice as two equal lines. Say “2 ×” once instead.
    public static func combining(_ lines: [String]) -> [String] {
        var counts: [String: Int] = [:]
        var order: [(line: String, item: String?)] = []
        for line in lines {
            let parts = line.components(separatedBy: " × ")
            guard parts.count > 1, let quantity = Int(parts[0]) else { order.append((line, nil)); continue }
            let item = parts.dropFirst().joined(separator: " × ")
            if counts[item] == nil { order.append((line, item)) }
            counts[item, default: 0] += quantity
        }
        return order.map { entry in entry.item.map { "\(counts[$0] ?? 0) × \($0)" } ?? entry.line }
    }

    /// Recipes name only the cookware. In the game it is a choice at the counter and not a thing to look for.
    public static func cookingPlace(copy: AdviceLanguage) -> String {
        copy.core("Cook it at a Cooking Counter and choose the cookware there.")
    }

    public var instructions: [String] { instructions(copy: .tool) }

    /// Render a recipe with its reference and catalogue-labelled requirements.
    public func instructions(copy: AdviceLanguage, names: GameNames = .init()) -> [String] {
        let displayedIngredients = copy == .player ? names.playerIngredients(self, copy: copy) : ingredients
        var lines = [copy == .player ? names.playerRecipe(self) : title]
        if let station {
            lines.append(copy.core("Cooked in: %@", station))
            lines.append(Self.cookingPlace(copy: copy))
            if source != nil { lines += MemoGuide.applianceClues(in: station, language: names.language, copy: copy) }
        }
        if let quality { lines.append(copy.core("Quality: %@", quality)) }
        lines += displayedIngredients.isEmpty ? [copy.core("No ingredient list was supplied.")] : Self.combining(displayedIngredients)
        lines.append(source.map { copy.core("Community recipe reference: %@", $0.absoluteString) } ?? copy.core("Made-up recipe for the sample planet."))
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
