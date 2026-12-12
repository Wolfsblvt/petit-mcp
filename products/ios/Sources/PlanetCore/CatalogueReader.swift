import Foundation

/// Public Miracle Parade catalogue requests, with a separate retry window per API route.
public actor CatalogueReader {
    public static let shared = CatalogueReader(session: .shared)
    private let session: URLSession
    private var resumeAt: [String: Date] = [:]
    public init(session: URLSession) { self.session = session }

    public enum Failure: LocalizedError {
        case invalidQuery, invalidSlug, unavailable, missing, rateLimited(Date?)

        public var errorDescription: String? {
            switch self {
            case .invalidQuery: return "Enter a name to search."
            case .invalidSlug: return "Choose an entry from the search results."
            case .missing: return "Miracle Parade no longer lists this entry."
            case .unavailable: return "Couldn’t read the Miracle Parade catalogue. Try again when you’re online."
            case .rateLimited(let date):
                if let date { return "Miracle Parade is busy. Try again after " + date.formatted(date: .omitted, time: .standard) + "." }
                return "Miracle Parade is busy. Try again later."
            }
        }
    }

    func read<T: Decodable & Sendable>(_ type: T.Type, path: String, route: String, params: [URLQueryItem]) async throws -> T {
        if let date = resumeAt[route], date > Date() { throw Failure.rateLimited(date) }
        var url = URLComponents(string: "https://api.miracleparade.com")!
        url.path = "/v1/" + path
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
