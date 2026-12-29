import Foundation

/// Resolve only from the readings visible to this session. Cloud chats receive redacted copies,
/// including after refresh. A saved player report belongs to the selected plan.
public struct HomeGalaxy: Equatable, Sendable {
    public let region: CatchGuide.Region?
    private enum Basis: Equatable, Sendable {
        case requested, playerReport(Date), reading(Date), unknown
    }

    private let basis: Basis

    public var note: String { note(copy: .tool) }

    public func note(copy: AdviceLanguage) -> String {
        guard let region else {
            return copy.core("Galaxy unknown. Choose Hexia or Taffeh to narrow this to your planet.")
        }
        switch basis {
        case .requested: return copy.core("%@ · this question", region.title(copy: copy))
        case .playerReport(let date): return copy.core("%@ · saved from you · %@", region.title(copy: copy), copy.stamp(date))
        case .reading(let date): return copy.core("%@ · latest reading · %@", region.title(copy: copy), copy.stamp(date))
        case .unknown: return region.title(copy: copy)
        }
    }

    // Miracle Parade /datasets/galaxy-comparison, planet-choice column labels.
    private static let names: [String: CatchGuide.Region] = [
        "Hexia": .hexia, "Хэся": .hexia, "เหอเซี่ย": .hexia, "ヘシャ": .hexia, "헤샤": .hexia, "禾夏": .hexia,
        "Taffeh": .tafa, "Тафис": .tafa, "ทัฟเฟ่": .tafa, "タファ": .tafa, "타파": .tafa, "塔法": .tafa,
    ]

    public init(asked: String? = nil, plan: PlayGoals? = nil, readings: [PlanetReading] = [], at now: Date = .now) {
        if let asked, let choice = Self.names[asked] {
            region = choice
            basis = .requested
        } else if let saved = plan?.moveInGalaxy, saved.observedAt <= now, let choice = Self.names[saved.name] {
            region = choice
            basis = .playerReport(saved.observedAt)
        } else if let latest = readings.filter({ $0.observedAt <= now }).max(by: { $0.observedAt < $1.observedAt }),
                  let label = latest.galaxyName, let choice = Self.names[label] {
            region = choice
            basis = .reading(latest.observedAt)
        } else {
            region = nil
            basis = .unknown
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

    public func elsewhere(_ names: [String], copy: AdviceLanguage = .tool) -> String? {
        guard let other, !names.isEmpty else { return nil }
        if copy.usesLocalizedProse {
            let sample = copy.names(Array(names.sorted().prefix(5)))
            return names.count > 5
                ? copy.core("Only in %@ among the two galaxies: %@ and %@ more. Visit friends’ planets or look in the Starsea.", other.title, sample, names.count - 5)
                : copy.core("Only in %@ among the two galaxies: %@. Visit friends’ planets or look in the Starsea.", other.title, sample)
        }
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
