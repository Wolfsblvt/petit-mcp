import Foundation

/// Cooking reference from Miracle Parade. No journal or account identifiers enter these requests.
public actor RecipeGuide {
    public static let shared = RecipeGuide()
    private let session: URLSession
    private var resumeAt: [String: Date] = [:]

    public init(session: URLSession = .shared) { self.session = session }

    public enum Failure: LocalizedError {
        case invalidQuery, invalidSlug, unavailable, missing, rateLimited(Date?)

        public var errorDescription: String? {
            switch self {
            case .invalidQuery: return "Enter the name of a recipe to search."
            case .invalidSlug: return "Choose a recipe from the search results."
            case .missing: return "Miracle Parade no longer lists this recipe."
            case .unavailable: return "Couldn’t read the Miracle Parade catalogue. Try again when you’re online."
            case .rateLimited(let date):
                if let date { return "Miracle Parade is busy. Try again after " + date.formatted(date: .omitted, time: .standard) + "." }
                return "Miracle Parade is busy. Try again later."
            }
        }
    }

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
        return try await read([Recipe].self, slug: nil, params: params)
    }

    public func recipe(_ slug: String) async throws -> Recipe {
        guard slug.range(of: #"^[a-z0-9][a-z0-9-]{0,119}$"#, options: .regularExpression) != nil else { throw Failure.invalidSlug }
        return try await read(Recipe.self, slug: slug, params: [])
    }

    private func read<T: Decodable & Sendable>(_ type: T.Type, slug: String?, params: [URLQueryItem]) async throws -> T {
        let route = slug == nil ? "list" : "detail"
        if let date = resumeAt[route], date > Date() { throw Failure.rateLimited(date) }
        var url = URLComponents(string: "https://api.miracleparade.com")!
        url.path = "/v1/recipe" + (slug.map { "/" + $0 } ?? "")
        url.queryItems = params + [URLQueryItem(name: "langs", value: "eng")]
        guard let address = url.url else { throw Failure.invalidQuery }
        var request = URLRequest(url: address, timeoutInterval: 15)
        request.setValue("PetitPlanetMCP/0.1 (+https://github.com/Wolfsblvt/petit-mcp)", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            let date = retry.flatMap { value in Int(value).map { Date().addingTimeInterval(TimeInterval($0)) } ?? formatter.date(from: value) }
            resumeAt[route] = date
            throw Failure.rateLimited(date)
        }
        if http.statusCode == 404 { throw Failure.missing }
        guard http.statusCode == 200 else { throw Failure.unavailable }
        return try JSONDecoder().decode(type, from: data)
    }
}
