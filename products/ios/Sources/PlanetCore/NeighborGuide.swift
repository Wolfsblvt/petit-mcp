import Foundation

/// Looks up public gift preferences independently of the player's roster or inventory.
public struct NeighborGuide: Sendable {
    public static let shared = NeighborGuide()
    private let reader: CatalogueReader
    public init(session: URLSession = .shared) { reader = CatalogueReader(session: session) }

    public struct Neighbor: Decodable, Identifiable, Sendable {
        public let id, slug: String
        let name: [String: String]?
        public var title: String { name?["eng"] ?? slug }
    }

    public enum Reaction: String, CaseIterable, Codable, Sendable {
        case loved = "Loved", liked = "Liked", disliked = "Disliked", conflicting = "Conflicting reports"
    }
    public struct Gift: Identifiable, Sendable {
        public let id, title: String
        public let reaction: Reaction
    }
    public struct Visit: Sendable {
        public let neighbor: Neighbor
        public let birthday: String?
        public let gifts: [Gift]
        public let namesUnavailable: Bool
        public var source: URL { URL(string: "https://miracleparade.com/neighbors/")!.appendingPathComponent(neighbor.slug) }
        public var report: String {
            var lines = [neighbor.title]
            if let birthday { lines.append("Birthday: " + birthday) }
            for reaction in Reaction.allCases {
                let choices = gifts.filter { $0.reaction == reaction }.map { gift in
                    gift.title == gift.id ? gift.id : "\(gift.title) [\(gift.id)]"
                }
                if !choices.isEmpty { lines.append(reaction.rawValue + ": " + choices.joined(separator: ", ")) }
            }
            if gifts.isEmpty { lines.append("No gift preferences are listed for this Neighbor.") }
            if namesUnavailable { lines.append("Some gift names are unavailable. Their catalogue IDs are shown.") }
            lines.append("Source: " + source.absoluteString)
            lines.append("An unlisted gift has an unknown reaction. Check your bag and today's gift availability.")
            return lines.joined(separator: "\n")
        }
    }

    private struct Detail: Decodable {
        struct Reference: Decodable { let id: String }
        struct Birthday: Decodable {
            struct Value: Decodable { let month, day: Int }
            let value: Value?
        }
        let id, kind, slug: String
        let name: [String: String]?
        let lovedGifts, likedGifts, dislikedGifts: [Reference]?
        let birthday: Birthday?
    }
    private struct Entity: Decodable { let id: String; let name: [String: String]? }

    public func search(_ query: String) async throws -> [Neighbor] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CatalogueReader.Failure.invalidQuery }
        let params = [URLQueryItem(name: "q", value: text), .init(name: "locale", value: "eng"), .init(name: "limit", value: "12")]
        return try await reader.read([Neighbor].self, path: "neighbor", route: "neighbor-list", params: params)
    }

    public func visit(_ slug: String) async throws -> Visit {
        guard slug.range(of: #"^[a-z0-9][a-z0-9-]{0,119}$"#, options: .regularExpression) != nil else {
            throw CatalogueReader.Failure.invalidSlug
        }
        let entry = try await reader.read(Detail.self, path: "neighbor/" + slug, route: "neighbor-detail", params: [])
        guard entry.kind == "neighbor", entry.slug == slug else { throw CatalogueReader.Failure.unavailable }
        let neighbor = Neighbor(id: entry.id, slug: entry.slug, name: entry.name)
        var reactions: [String: Reaction] = [:]
        var ids: [String] = []
        let groups: [(Reaction, [Detail.Reference]?)] = [(.loved, entry.lovedGifts), (.liked, entry.likedGifts), (.disliked, entry.dislikedGifts)]
        for (reaction, refs) in groups {
            for ref in refs ?? [] {
                if let previous = reactions[ref.id] {
                    if previous != reaction { reactions[ref.id] = .conflicting }
                } else {
                    reactions[ref.id] = reaction
                    ids.append(ref.id)
                }
            }
        }
        var names: [String: String] = [:]
        if !ids.isEmpty {
            let params = [URLQueryItem(name: "ids", value: ids.joined(separator: ","))]
            // The Neighbor record still establishes reactions if the separate name lookup fails.
            if let items = try? await reader.read([Entity].self, path: "entities", route: "entities", params: params) {
                for item in items { names[item.id] = item.name?["eng"] }
            }
            try Task.checkCancellation()
        }
        let gifts = ids.compactMap { id in reactions[id].map { Gift(id: id, title: names[id] ?? id, reaction: $0) } }
        let date = entry.birthday?.value
        return Visit(neighbor: neighbor, birthday: date.map { String(format: "%02d-%02d", $0.month, $0.day) },
                     gifts: gifts, namesUnavailable: ids.contains { names[$0] == nil })
    }
}
