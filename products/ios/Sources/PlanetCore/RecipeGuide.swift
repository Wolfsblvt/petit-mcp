import Foundation

/// Cooking and crafting references from Miracle Parade. Requests use only public catalogue data.
public actor RecipeGuide {
    public static let shared = RecipeGuide()
    let reader: CatalogueReader
    public init(session: URLSession = .shared) { reader = CatalogueReader(session: session) }
    public typealias Failure = CatalogueReader.Failure

    public struct Recipe: Decodable, Identifiable, Sendable {
        public let id: String
        public let slug: String
        private let name: LocalText
        private let extra: [Fact]?
        public let dish: Dish?
        fileprivate let materials: [Material]?
        fileprivate var materialNames: [String: String] = [:]
        fileprivate(set) var marketIDs: [String: String]?
        private enum CodingKeys: String, CodingKey { case id, slug, name, extra, dish, materials }
        public var title: String { name.eng ?? slug }
        public var ingredients: String? { fact("Ingredients") }
        public var station: String? { fact("Cooked in") }
        public var quality: String? { fact("Quality") }
        public var isMaterialCraft: Bool { dish == nil && materials?.isEmpty == false }
        public var materialRequirements: [RecipeRequirement] {
            (materials ?? []).map { row in
                guard let id = row.item?.id, !id.isEmpty else {
                    return RecipeRequirement(label: row.item?.name?.eng ?? "Material", quantity: row.qty, choices: [], partial: true)
                }
                let name = materialNames[id] ?? row.item?.name?.eng ?? id
                return RecipeRequirement(label: name, quantity: row.qty, choices: [.init(id: id, name: name)], partial: false)
            }
        }
        public var source: URL { URL(string: "https://miracleparade.com/recipes/")!.appendingPathComponent(slug) }

        private func fact(_ label: String) -> String? { extra?.first { $0.label.eng == label }?.value.eng }
        fileprivate struct LocalText: Decodable, Sendable { let eng: String? }
        fileprivate struct Material: Decodable, Sendable { let qty: Int?; let item: MaterialItem? }
        fileprivate struct MaterialItem: Decodable, Sendable { let id: String?; let name: LocalText? }
        private struct Fact: Decodable, Sendable { let label, value: LocalText }
        public struct Dish: Decodable, Sendable {
            public let slots: [Slot]?
            public struct Slot: Decodable, Sendable {
                private let label: LocalText
                public let qty: Int?
                private let options: [Option]?
                public var title: String { label.eng ?? "Ingredient" }
                public var examples: [String] {
                    var seen = Set<String>()
                    return (options ?? []).flatMap { $0.fits ?? [] }.compactMap { $0.name.eng }.filter { seen.insert($0).inserted }
                }
                var requirement: RecipeRequirement {
                    let items = (options ?? []).flatMap { $0.fits ?? [] }
                    var seen = Set<String>()
                    let choices: [RecipeIngredient] = items.compactMap { item in
                        guard let id = item.id, !id.isEmpty, seen.insert(id).inserted else { return nil }
                        return RecipeIngredient(id: id, name: item.name.eng ?? id)
                    }
                    return RecipeRequirement(label: title, quantity: qty, choices: choices,
                                             partial: options?.contains { $0.partial == true || $0.fits == nil } != false
                                                 || items.contains { $0.id?.isEmpty != false })
                }
                private struct Option: Decodable, Sendable {
                    let partial: Bool?
                    let fits: [Item]?
                    struct Item: Decodable, Sendable { let id: String?; let name: LocalText }
                }
            }
        }
    }

    public func search(_ query: String) async throws -> [Recipe] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw Failure.invalidQuery }
        let params = [URLQueryItem(name: "q", value: query), .init(name: "locale", value: "eng"), .init(name: "limit", value: "12")]
        return try await reader.read([Recipe].self, path: "recipe", route: "recipe-list", params: params)
    }

    public func recipe(_ slug: String) async throws -> Recipe {
        guard slug.range(of: #"^[a-z0-9][a-z0-9-]{0,119}$"#, options: .regularExpression) != nil else { throw Failure.invalidSlug }
        var recipe = try await reader.read(Recipe.self, path: "recipe/" + slug, route: "recipe-detail", params: [])
        let materialIDs = Set((recipe.materials ?? []).compactMap { $0.item?.id }.filter { !$0.isEmpty })
        if !materialIDs.isEmpty {
            do {
                let items = try await reader.read([Recipe.MaterialItem].self, path: "entities", route: "entity-names",
                    params: [.init(name: "ids", value: materialIDs.sorted().joined(separator: ","))])
                for item in items {
                    if let id = item.id, materialIDs.contains(id), let name = item.name?.eng, !name.isEmpty {
                        recipe.materialNames[id] = name
                    }
                }
            } catch {
                try Task.checkCancellation()
                // Material IDs and quantities still identify the required stacks when names are unavailable.
            }
        }
        let ids = materialIDs.union((recipe.dish?.slots ?? []).flatMap { $0.requirement.choices.map(\.id) })
        if ids.contains(where: { $0.hasPrefix("forage.") || $0.hasPrefix("crop.") }) {
            do {
                let grades = try await reader.cropGrades()
                if !grades.isEmpty {
                    recipe.marketIDs = Dictionary(uniqueKeysWithValues: grades.filter { ids.contains($0.id) }.map { ($0.id, $0.itemID) })
                }
            } catch {
                try Task.checkCancellation()
                // The recipe is still useful. A missing grade table leaves the market connection unknown.
            }
        } else { recipe.marketIDs = [:] }
        return recipe
    }
}
