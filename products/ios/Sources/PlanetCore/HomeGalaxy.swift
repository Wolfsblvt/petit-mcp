import Foundation

/// Resolve only from the readings visible to this session. Cloud chats receive redacted copies,
/// including after refresh. A saved player report belongs to the selected plan.
public struct HomeGalaxy: Equatable, Sendable {
    public let region: CatchGuide.Region?
    public let note: String

    // Miracle Parade /datasets/galaxy-comparison, planet-choice column labels.
    private static let names: [String: CatchGuide.Region] = [
        "Hexia": .hexia, "Хэся": .hexia, "เหอเซี่ย": .hexia, "ヘシャ": .hexia, "헤샤": .hexia, "禾夏": .hexia,
        "Taffeh": .tafa, "Тафис": .tafa, "ทัฟเฟ่": .tafa, "タファ": .tafa, "타파": .tafa, "塔法": .tafa,
    ]

    public init(asked: String? = nil, plan: PlayGoals? = nil, readings: [PlanetReading] = [], at now: Date = .now) {
        if let asked, let choice = Self.names[asked] {
            region = choice
            note = choice.title + " · this question"
        } else if let saved = plan?.moveInGalaxy, saved.observedAt <= now, let choice = Self.names[saved.name] {
            region = choice
            note = choice.title + " · saved from you · " + saved.observedAt.ISO8601Format()
        } else if let latest = readings.filter({ $0.observedAt <= now }).max(by: { $0.observedAt < $1.observedAt }),
                  let label = latest.galaxyName, let choice = Self.names[label] {
            region = choice
            note = choice.title + " · latest reading · " + latest.observedAt.ISO8601Format()
        } else {
            region = nil
            note = "Galaxy unknown. Choose Hexia or Taffeh to narrow this to your planet."
        }
    }

    public var other: CatchGuide.Region? {
        switch region {
        case .hexia: return .tafa
        case .tafa: return .hexia
        default: return nil
        }
    }

    static let travel = "Visit friends’ planets or look in the Starsea."

    public func elsewhere(_ names: [String]) -> String? {
        guard let other, !names.isEmpty else { return nil }
        let sample = names.sorted().prefix(5).joined(separator: ", ")
        let more = names.count > 5 ? " and \(names.count - 5) more" : ""
        return "Only in \(other.title) among the two galaxies: \(sample)\(more). " + Self.travel
    }

    static func treeNames(_ clue: String) -> Set<String> {
        Set(clue.split(separator: ",").map {
            RecipeGuide.catalogueNameKey($0.replacingOccurrences(of: #"\s*[\d.]+%\s*$"#, with: "", options: .regularExpression))
        })
    }

    static func places(_ row: CatalogueValue) -> Set<CatchGuide.Region> {
        Set((row["locations"]?.array ?? []).compactMap { item in
            guard let id = item["id"]?.string, id.hasPrefix("planetoid.") else { return nil }
            return CatchGuide.Region(rawValue: String(id.dropFirst("planetoid.".count)))
        })
    }

    static func treePlaces(_ goods: [CatalogueValue], sources: Set<String>) -> [String: Set<CatchGuide.Region>] {
        var found: [String: Set<CatchGuide.Region>] = [:]
        for row in goods {
            guard let name = row["name"]?.label, sources.contains(RecipeGuide.catalogueNameKey(name)) else { continue }
            let places = Self.places(row)
            guard !places.isEmpty else { return [:] }
            found[name] = places
        }
        return found.count == sources.count ? found : [:]
    }
}
