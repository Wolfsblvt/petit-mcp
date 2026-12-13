import Foundation

/// Compare the player's own names with two public tables without sending any journal text.
public struct CreatureGuide: Decodable, Sendable {
    private struct Reference: Decodable, Sendable { let id: String }
    private struct Unlock: Decodable, Sendable { let game, value: [String: String]? }
    private struct Islet: Decodable, Sendable {
        let id: String
        let name: [String: String]
        let unlock: Unlock?
        let creatures: [Reference]
    }
    private struct Field: Decodable, Sendable { let label, value: [String: String] }

    public enum Season: String, Sendable, CaseIterable { case spring, summer, autumn, winter }
    public enum Weather: String, Sendable, CaseIterable { case rain, snow, dry }
    public enum Biome: String, Sendable, CaseIterable {
        case starsea = "planetoid.starsea"
        case hexia = "planetoid.hexia"
        case tafa = "planetoid.tafa"

        public var title: String {
            switch self {
            case .starsea: "Starsea islets"
            case .hexia: "Hexia"
            case .tafa: "Tafa"
            }
        }
    }
    public enum Fit: String, Sendable { case possible = "Check here", unknown = "Check conditions", outside = "Outside your conditions" }

    public struct Conditions: Hashable, Sendable {
        public var season: Season?
        public var weather: Weather?
        public var hour: Int?
        public var biome: Biome?
        public var includesIslets: Bool { biome == nil || biome == .starsea }
        public var hasWindowFilters: Bool { season != nil || weather != nil || hour != nil }
        public init(season: Season? = nil, weather: Weather? = nil, hour: Int? = nil, biome: Biome? = nil) {
            self.season = season
            self.weather = weather
            self.hour = hour
            self.biome = biome
        }
    }

    private struct Window: Decodable, Sendable {
        let biomes: [Reference]?
        let seasons, weather: [String]?
        let hours: [[Int]]?

        func fit(_ conditions: Conditions) -> Fit {
            var checks: [Bool?] = []
            if let location = conditions.biome {
                checks.append(biomes.flatMap { $0.isEmpty ? nil : $0.contains { $0.id == location.rawValue } })
            }
            if let season = conditions.season {
                checks.append(seasons.flatMap { $0.isEmpty ? nil : $0.contains(season.rawValue) })
            }
            if let sky = conditions.weather {
                checks.append(weather.flatMap { $0.isEmpty ? nil : $0.contains(sky.rawValue) })
            }
            if let hour = conditions.hour { checks.append(hourMatches(hour)) }
            if checks.contains(false) { return .outside }
            return checks.isEmpty || checks.contains(nil) ? .unknown : .possible
        }

        // Do not guess whether the game includes the exact hour a window changes.
        private func hourMatches(_ hour: Int) -> Bool? {
            guard let hours, !hours.isEmpty else { return nil }
            var uncertain = false
            for range in hours {
                guard range.count == 2, range.allSatisfy({ (0...24).contains($0) }) else { uncertain = true; continue }
                let start = range[0], end = range[1]
                if start == end || hour == start % 24 || hour == end % 24 { uncertain = true; continue }
                if start < end ? (hour > start && hour < end) : (hour > start || hour < end) { return true }
            }
            return uncertain ? nil : false
        }

        var label: String {
            var parts = (biomes ?? []).map { $0.id.replacingOccurrences(of: "planetoid.", with: "").capitalized }
            parts += (seasons ?? []).map { $0.capitalized }
            parts += (weather ?? []).map { $0.capitalized }
            for range in hours ?? [] where range.count == 2 { parts.append("\(range[0]):00–\(range[1]):00") }
            return parts.joined(separator: " · ")
        }
    }

    public struct Creature: Decodable, Identifiable, Sendable {
        public let id: String
        private let name: [String: String]
        private let habitat: String?
        private let spawn: [Window]?
        private let extra: [Field]?
        public var title: String { name["eng"] ?? id }

        public var clues: String {
            var parts: [String] = []
            if let habitat {
                switch habitat {
                case "InlandRiver": parts.append("Inland river")
                case "IntertidalZone": parts.append("Intertidal zone")
                default: parts.append(habitat)
                }
            }
            parts += (spawn ?? []).map(\.label).filter { !$0.isEmpty }
            for field in extra ?? [] {
                if let label = field.label["eng"], ["Distribution", "Shadow size", "Catch difficulty"].contains(label),
                   let text = field.value["eng"] { parts.append(label + " · " + text) }
            }
            return parts.joined(separator: "\n")
        }

        public func fit(_ conditions: Conditions) -> Fit {
            let results = (spawn ?? []).map { $0.fit(conditions) }
            if results.contains(.possible) { return .possible }
            if results.isEmpty || results.contains(.unknown) { return .unknown }
            return .outside
        }
    }

    public struct Stop: Identifiable, Sendable {
        public let id, title: String
        public let unlock: String?
        public let matching, uncertain: [String]
        public var names: [String] { matching + uncertain }

        /// A location alone says where a creature is listed, not when it appears.
        public func summary(for conditions: Conditions) -> String {
            var lines: [String] = []
            if !matching.isEmpty {
                let label = conditions.hasWindowFilters ? "Fits your report" : "Listed here"
                lines.append(label + " · " + matching.joined(separator: ", "))
            }
            if !uncertain.isEmpty {
                lines.append("Check conditions · " + uncertain.joined(separator: ", "))
            }
            return lines.joined(separator: "\n")
        }
    }

    /// A time to check on the planet clock, assuming the other reported conditions still hold.
    public struct LaterStop: Sendable {
        public let hour: Int
        public let nextDay: Bool
        public let stop: Stop

        public var suggestion: String {
            let day = nextDay ? "tomorrow" : "today"
            return "Try \(stop.title) at \(hour):00 \(day) in game for " + stop.names.joined(separator: ", ") + "."
        }
    }

    public struct Outing: Sendable {
        public let targets: [Creature]
        public let unmatched: [String]
        public let stops: [Stop]
        public let later: LaterStop?
    }

    public let creatures: [Creature]
    private let islets: [Islet]

    private init(creatures: [Creature], islets: [Islet]) {
        self.creatures = creatures
        self.islets = islets
    }

    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        let creatures = try await reader.read([Creature].self, path: "critter", route: "critter", params: [])
        let islets = try await reader.read([Islet].self, path: "islet", route: "islet", params: [])
        return Self(creatures: creatures, islets: islets)
    }

    /// Only unique English matches can join a route. Keep uncertain windows and unmatched names visible.
    public func outing(for notes: [CollectionNote], conditions: Conditions) -> Outing {
        let index = Dictionary(grouping: creatures) { $0.title.lowercased() }
        var matched: [Creature] = []
        var unmatched: [String] = []
        for note in notes where note.category == .creatures && note.state == .wanted {
            if let found = index[note.name.lowercased()], found.count == 1 { matched.append(found[0]) }
            else { unmatched.append(note.name) }
        }
        // With no location selected, the route still ranks islets. Each target's own clues cover all locations.
        var route = conditions
        let location = conditions.biome ?? .starsea
        route.biome = location
        let groups = Dictionary(grouping: matched) { $0.fit(route) }
        let ranked = stops(for: groups[.possible] ?? [], uncertain: groups[.unknown] ?? [], in: location)
        return Outing(targets: matched, unmatched: unmatched, stops: ranked,
                      later: laterStop(for: matched, conditions: route, in: location))
    }

    private func stops(for matching: [Creature], uncertain: [Creature] = [], in location: Biome) -> [Stop] {
        guard !matching.isEmpty || !uncertain.isEmpty else { return [] }
        if location != .starsea {
            return [Stop(id: location.rawValue, title: location.title, unlock: nil,
                         matching: matching.map(\.title), uncertain: uncertain.map(\.title))]
        }
        return islets.compactMap { place -> Stop? in
            let links = Set(place.creatures.map(\.id))
            let fits = matching.filter { links.contains($0.id) }.map(\.title)
            let possible = uncertain.filter { links.contains($0.id) }.map(\.title)
            guard !fits.isEmpty || !possible.isEmpty else { return nil }
            return Stop(id: place.id, title: place.name["eng"] ?? place.id,
                        unlock: place.unlock?.game?["eng"] ?? place.unlock?.value?["eng"],
                        matching: fits, uncertain: possible)
        }.sorted { a, b in
            if a.matching.count != b.matching.count { return a.matching.count > b.matching.count }
            if a.uncertain.count != b.uncertain.count { return a.uncertain.count > b.uncertain.count }
            return a.title < b.title
        }
    }

    private func laterStop(for targets: [Creature], conditions: Conditions, in location: Biome) -> LaterStop? {
        guard let hour = conditions.hour, (0..<24).contains(hour) else { return nil }
        let waiting = targets.filter { $0.fit(conditions) != .possible }
        guard !waiting.isEmpty else { return nil }
        var later = conditions
        for time in (hour + 1)..<(hour + 24) {
            later.hour = time % 24
            let matching = waiting.filter { $0.fit(later) == .possible }
            if let stop = stops(for: matching, in: location).first {
                return LaterStop(hour: time % 24, nextDay: time >= 24, stop: stop)
            }
        }
        return nil
    }
}
