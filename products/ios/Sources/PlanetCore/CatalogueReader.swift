import Foundation

/// Public Miracle Parade catalogue requests, with a separate retry window per API route.
public actor CatalogueReader {
    public static let shared = CatalogueReader(session: .shared)
    private let session: URLSession
    private var resumeAt: [String: Date] = [:]
    private var pendingGuides: [URL: Task<Data, Error>] = [:]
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

    /// A named entry in the public catalogue. Keep its kind and ID so similar names can be disambiguated.
    public struct SearchMatch: Decodable, Sendable {
        public let id: String
        public let kind: String
        public let slug: String
        public let name: String
        private let icon: String?

        public var canLinkBackpack: Bool { RecipeGuide.isGatheringItemID(id) && !name.isEmpty }

        /// A public item thumbnail supplied by the catalogue, never a URL copied from a player screenshot.
        public var iconURL: URL? {
            guard let icon, let address = URLComponents(string: icon), address.scheme == "https",
                  address.host == "cdn.miracleparade.com", address.user == nil, address.password == nil,
                  address.port == nil, address.path.hasPrefix("/icons/") else { return nil }
            return address.url
        }
    }

    /// An exact public item selected for a screenshot, including its market grade when confirmed.
    public struct BackpackItem: Sendable {
        public let name: String
        public let id: String
        let marketGrade: CropGrade?

        fileprivate init(_ match: SearchMatch, marketGrade: CropGrade?) {
            name = match.name
            id = match.id
            self.marketGrade = marketGrade
        }
    }

    /// Use the same grade table as recipes when a public crop or forage item can also be priced.
    public func backpackItem(_ match: SearchMatch) async throws -> BackpackItem {
        guard match.canLinkBackpack else { throw Failure.missing }
        guard match.id.hasPrefix("crop.") || match.id.hasPrefix("forage.") else {
            return BackpackItem(match, marketGrade: nil)
        }
        let grades = try await cropGrades()
        guard !grades.isEmpty else { throw Failure.unavailable }
        return BackpackItem(match, marketGrade: grades.first { $0.id == match.id })
    }

    private struct SearchResponse: Decodable, Sendable {
        struct Group: Decodable, Sendable { let results: [SearchMatch] }
        let groups: [Group]
    }

    /// Look up a public name without including a planet or its saved data in the request.
    public func searchEntries(_ query: String, limit: Int = 8) async throws -> [SearchMatch] {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(name.count), (1...25).contains(limit) else { throw Failure.invalidQuery }
        let reply = try await read(SearchResponse.self, path: "search", route: "search", params: [
            .init(name: "q", value: name), .init(name: "limit", value: String(limit)), .init(name: "lang", value: "eng")
        ])
        var seen = Set<String>()
        var exact: [SearchMatch] = []
        var related: [SearchMatch] = []
        for match in reply.groups.flatMap(\.results) where seen.insert(match.id).inserted {
            if match.name.caseInsensitiveCompare(name) == .orderedSame { exact.append(match) }
            else { related.append(match) }
        }
        return Array((exact + related).prefix(limit))
    }

    func read<T: Decodable & Sendable>(_ type: T.Type, path: String, route: String, params: [URLQueryItem]) async throws -> T {
        var url = URLComponents(string: "https://api.miracleparade.com")!
        url.path = "/v1/" + path
        url.queryItems = params + [URLQueryItem(name: "langs", value: "eng")]
        guard let address = url.url else { throw Failure.invalidQuery }
        let data = try await fetch(Self.request(address), route: route)
        return try JSONDecoder().decode(type, from: data)
    }

    /// Only fixed public guides can fall back to an older response. Never replay a search or a player reading.
    func guide<T: Decodable & Sendable>(_ type: T.Type, from address: URL, route: String = "datasets") async throws -> (T, Date?) {
        let request = Self.request(address)
        do {
            let data = try await guideData(request, address: address, route: route)
            try Task.checkCancellation()
            return (try JSONDecoder().decode(type, from: data), nil)
        } catch {
            try Task.checkCancellation()
            switch error {
            case Failure.rateLimited:
                break
            case let issue as URLError where [.notConnectedToInternet, .timedOut, .networkConnectionLost,
                                              .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(issue.code):
                break
            default: throw error
            }
            guard let cached = session.configuration.urlCache?.cachedResponse(for: request),
                  let http = cached.response as? HTTPURLResponse, http.statusCode == 200,
                  let header = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased(),
                  header.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "public" }),
                  !header.contains("no-cache"), !header.contains("no-store"),
                  !header.contains("must-revalidate"),
                  let stamp = http.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate),
                  stamp <= Date(),
                  let table = try? JSONDecoder().decode(type, from: cached.data) else { throw error }
            return (table, stamp)
        }
    }

    private func guideData(_ request: URLRequest, address: URL, route: String) async throws -> Data {
        if let pending = pendingGuides[address] { return try await pending.value }
        let task = Task { try await fetch(request, route: route) }
        pendingGuides[address] = task
        defer { pendingGuides[address] = nil }
        return try await task.value
    }

    private static func httpDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value)
    }

    private static func request(_ address: URL) -> URLRequest {
        var request = URLRequest(url: address, timeoutInterval: 15)
        request.setValue("PetitPlanetMCP/0.1 (+https://github.com/Wolfsblvt/petit-mcp)", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        return request
    }

    private func fetch(_ request: URLRequest, route: String) async throws -> Data {
        if let date = resumeAt[route], date > Date() { throw Failure.rateLimited(date) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After")
            let date = retry.flatMap { value in Int(value).map { Date().addingTimeInterval(TimeInterval($0)) } ?? Self.httpDate(value) }
            resumeAt[route] = date
            throw Failure.rateLimited(date)
        }
        if http.statusCode == 404 { throw Failure.missing }
        guard http.statusCode == 200 else { throw Failure.unavailable }
        return data
    }
}
