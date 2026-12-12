import Foundation

/// Cooking reference from Miracle Parade. No journal or account identifiers enter these requests.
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
        public var title: String { name.eng ?? slug }
        public var ingredients: String? { fact("Ingredients") }
        public var station: String? { fact("Cooked in") }
        public var quality: String? { fact("Quality") }
        public var source: URL { URL(string: "https://miracleparade.com/recipes/")!.appendingPathComponent(slug) }

        private func fact(_ label: String) -> String? { extra?.first { $0.label.eng == label }?.value.eng }
        fileprivate struct LocalText: Decodable, Sendable { let eng: String? }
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
                private struct Option: Decodable, Sendable {
                    let fits: [Item]?
                    struct Item: Decodable, Sendable { let name: LocalText }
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
        return try await reader.read(Recipe.self, path: "recipe/" + slug, route: "recipe-detail", params: [])
    }
}
