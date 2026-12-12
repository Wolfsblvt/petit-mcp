import Foundation

/// One dated Planet Card or Chronicle reading. Missing counters stay absent.
public struct PlanetReading: Decodable, Sendable {
    public struct Role: Decodable, Equatable, Sendable {
        public let uid: String
        public let server: String
    }

    public let role: Role
    public let source: String
    public let observedAt: Date
    public let counters: [String: Int]

    private enum CodingKeys: String, CodingKey {
        case role, source, facts
        case observedAt = "observed_at"
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        role = try fields.decode(Role.self, forKey: .role)
        source = try fields.decode(String.self, forKey: .source)
        let timestamp = try fields.decode(String.self, forKey: .observedAt)
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractional = clock.date(from: timestamp)
        clock.formatOptions = [.withInternetDateTime]
        guard let instant = fractional ?? clock.date(from: timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: .observedAt, in: fields, debugDescription: "Expected a dated observation with a time zone.")
        }
        observedAt = instant
        counters = try fields.decode(CardFacts.self, forKey: .facts).counters
    }
}

private struct ObservedCount: Decodable {
    let value: Int?

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let integer = try? field.decode(Int.self), integer >= 0 {
            value = integer
        } else if let text = try? field.decode(String.self), !text.isEmpty,
                  text.utf8.allSatisfy({ (48...57).contains($0) }) {
            value = Int(text)
        } else {
            value = nil
        }
    }
}

private struct CardFacts: Decodable {
    let counters: [String: Int]
    private enum Sections: String, CodingKey { case profile, record_card, omnidex }
    private enum Omnidex: String, CodingKey { case categories }
    private struct Category: Decodable {
        let type_id: ObservedCount?
        let type: String?
        let collected: ObservedCount?
        let total: ObservedCount?
    }

    init(from decoder: Decoder) throws {
        let sections = try decoder.container(keyedBy: Sections.self)
        var result: [String: Int] = [:]
        let fields: [(Sections, [String])] = [
            (.profile, ["level", "tree_level", "active_days"]),
            (.record_card, ["level", "active_days", "residents", "acquaintances", "home_rating"]),
            (.omnidex, ["collected", "total", "score", "recent_score", "recent_achievement_score"])
        ]
        for (section, keys) in fields {
            let values = try sections.decodeIfPresent([String: ObservedCount].self, forKey: section)
            for key in keys {
                result["\(section.rawValue).\(key)"] = values?[key]?.value
            }
        }
        if sections.contains(.omnidex), try !sections.decodeNil(forKey: .omnidex) {
            let omnidex = try sections.nestedContainer(keyedBy: Omnidex.self, forKey: .omnidex)
            let categories = try omnidex.decodeIfPresent([Category].self, forKey: .categories) ?? []
            let labels = [1: "creatures", 2: "plants", 3: "dishes", 4: "furniture", 5: "clothing", 6: "miscellaneous"]
            for category in categories {
                guard let name = category.type_id?.value.flatMap({ labels[$0] }) ?? category.type,
                      !name.isEmpty, name != "unknown" else { continue }
                let prefix = "omnidex.categories.\(name)"
                if let have = category.collected?.value { result["\(prefix).collected"] = have }
                if let total = category.total?.value { result["\(prefix).total"] = total }
            }
        }
        counters = result
    }
}
