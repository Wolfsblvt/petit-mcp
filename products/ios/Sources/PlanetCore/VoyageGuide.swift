import Foundation

/// Check a reported departure against public islets and companion talents.
public struct VoyageGuide: Sendable {
    public static let preparation = URL(string: "https://tooltip.gg/petit-planet/guides/starsea-travel/")!
    public static let anchorGuide = URL(string: "https://allthings.how/petit-planet-star-anchors/")!
    private static let anchorCapacity = 10
    public static let map = URL(string: "https://miracleparade.com/starsea")!
    public static let skillsSource = URL(string: "https://api.miracleparade.com/v1/datasets/voyage-companions?langs=eng")!
    private static let snowfallZone = "season-of-snowfall-h84"
    private static let starter = "From the start"
    private static let later = "After landing on 8 different Islets"
    private static let kindSkills: [String: Skill] = [
        "Ore": .mining, "Crop": .harvesting, "Insect": .bugCatching, "Shore-Dweller": .beachcombing,
        "Freshwater Fish": .fishing, "Saltwater Fish": .fishing, "Freshwater and Saltwater Fish": .fishing,
    ]

    public enum Skill: String, CaseIterable, Decodable, Sendable {
        case mining, woodcutting, fishing, bugCatching = "bug-catching", beachcombing, harvesting
        public var label: String { rawValue.capitalized }
    }

    public struct Report: Decodable, Sendable {
        public let voyageUnlocked: Bool?
        public let anchors, plannedLandings, distinctLandings: Int?
        public let zone, destination, observedAt: String?
        public let dockableIslets, companions: [String]?
        public let skill: Skill?

        public init(voyageUnlocked: Bool? = nil, anchors: Int? = nil, plannedLandings: Int? = nil,
                    zone: String? = nil, destination: String? = nil, dockableIslets: [String]? = nil,
                    distinctLandings: Int? = nil, companions: [String]? = nil, skill: Skill? = nil,
                    observedAt: String? = nil) {
            self.voyageUnlocked = voyageUnlocked
            self.anchors = anchors
            self.plannedLandings = plannedLandings
            self.zone = zone
            self.destination = destination
            self.dockableIslets = dockableIslets
            self.distinctLandings = distinctLandings
            self.companions = companions
            self.skill = skill
            self.observedAt = observedAt
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case voyageUnlocked = "voyage_unlocked", anchors, plannedLandings = "planned_landings"
            case zone, destination, dockableIslets = "dockable_islets", distinctLandings = "distinct_landings"
            case companions, skill, observedAt = "observed_at"
        }

        public static var fields: Set<String> { Set(CodingKeys.allCases.map(\.rawValue)) }
    }

    public struct Zone: Identifiable, Hashable, Sendable {
        public let id, title: String
    }

    public struct Islet: Identifiable, Sendable {
        public let id, name: String
        public let zone: Zone
        public let kind, unlock, tiers: String?
        public let specialties, creatures, encounters: [ReferenceTable.ItemReference]
        var seasonal: Bool { zone.id == VoyageGuide.snowfallZone }
    }

    public enum Access: Int, Sendable {
        case reportedDockable, checkChart, checkEncounter, moreDistinctLandings, seasonUpcoming, seasonEnded

        public var label: String {
            switch self {
            case .reportedDockable: "Reported dockable"
            case .checkChart: "Check the current chart"
            case .checkEncounter: "Check for this encounter"
            case .moreDistinctLandings: "More first-time landings needed"
            case .seasonUpcoming: "Season has not opened"
            case .seasonEnded: "Season has ended"
            }
        }
    }

    public struct Destination: Identifiable, Sendable {
        public let islet: Islet
        public let access: Access
        public var id: String { islet.id }
        public var seasonEnd: Date? { islet.seasonal ? Snowfall.end : nil }
    }

    public struct Companion: Identifiable, Sendable {
        public let id, name: String
        public let rating: String?
        public var canHelp: Bool { rating == "Expert" || rating == "Enthusiast" }
    }

    public struct Plan: Sendable {
        public let checkedAt: Date
        public let observedAt: String?
        public let anchors, shortage, remaining: Int?
        public let needed: Int
        public let actions: [String]
        public let destinations: [Destination]
        public let skill: Skill?
        public let crewFor: String?
        public let crewIsReported: Bool
        public let companions: [Companion]
        public let unmatchedCompanions: [String]
        public var crew: [Companion] { Array(companions.filter(\.canHelp).prefix(2)) }

        public var anchorSummary: String {
            let cost = needed == 1 ? "One Star Anchor for one docking" : "\(needed) Star Anchors for \(needed) dockings"
            guard let anchors else { return cost + " · Your count is unknown." }
            if let shortage, shortage > 0 { return cost + " · \(anchors) reported · \(shortage) more needed." }
            guard let remaining else { return cost + " · \(anchors) reported · Check this count." }
            return cost + " · \(anchors) reported · \(remaining) left if you make every landing."
        }
    }

    private struct CrewMember: Sendable {
        let id, name: String
        let ratings: [Skill: String]
    }

    public let zones: [Zone]
    public let islets: [Islet]
    public let isletsAvailable, skillsAvailable: Bool
    private let people: [CrewMember]

    /// Fetch fixed public tables independently so a missing reference leaves other advice usable.
    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        async let routes = try? reader.referenceTable("islets")
        async let companions = try? reader.referenceTable("voyage-companions")
        let guide = await Self(islets: routes, skills: companions)
        try Task.checkCancellation()
        return guide
    }

    public init(islets: ReferenceTable?, skills: ReferenceTable?) {
        isletsAvailable = islets != nil
        skillsAvailable = skills != nil
        let rows = islets?.matches() ?? []
        let zoneNames = rows.filter { $0.section != "encounters" }.map { Zone(id: $0.section, title: $0.sectionTitle) }
        var seen = Set<String>()
        let zones = zoneNames.filter { seen.insert($0.id).inserted }
        self.zones = zones
        self.islets = rows.compactMap { row -> Islet? in
            guard let name = Self.text("islet", in: row) else { return nil }
            let listedZone = Self.text("zone", in: row)
            let zone = zones.first { $0.id == row.section || $0.title == listedZone }
                ?? Zone(id: listedZone ?? row.section, title: listedZone ?? row.sectionTitle)
            return Islet(id: row.id, name: name, zone: zone, kind: Self.text("kind", in: row),
                         unlock: Self.text("unlock", in: row), tiers: Self.text("tiers", in: row),
                         specialties: Self.items("specialties", in: row), creatures: Self.items("creatures", in: row),
                         encounters: Self.items("neighbor", in: row))
        }
        people = (skills?.matches(section: "skills") ?? []).compactMap { row in
            let neighbors = Self.items("neighbor", in: row)
            guard neighbors.count == 1, let entry = neighbors.first, let id = entry.ref else { return nil }
            let ratings = Skill.allCases.compactMap { skill in Self.text(skill.rawValue, in: row).map { (skill, $0) } }
            return CrewMember(id: id, name: entry.title, ratings: Dictionary(uniqueKeysWithValues: ratings))
        }
    }

    /// The plan is conditional on the supplied chart and counts and does not change player data.
    public func plan(_ report: Report, at now: Date = .now) throws -> Plan {
        let needed = report.plannedLandings ?? 1
        let names = [report.zone, report.destination].compactMap { $0 } + (report.dockableIslets ?? []) + (report.companions ?? [])
        guard needed > 0, (report.anchors ?? 0) >= 0, (report.distinctLandings ?? 0) >= 0,
              names.allSatisfy({ (1...120).contains(Self.key($0).count) }) else { throw InvalidReport.inputs }
        if let observed = report.observedAt {
            guard let date = PlanetReading.instant(observed), date <= now else { throw InvalidReport.time }
        }
        let zone = report.zone.map(Self.key)
        let query = report.destination.map(Self.key)
        let dockable = Set((report.dockableIslets ?? []).map(Self.key))
        let options = islets.compactMap { islet -> Destination? in
            if let zone, zone != Self.key(islet.zone.id), zone != Self.key(islet.zone.title) { return nil }
            if islet.seasonal, !(Snowfall.start..<Snowfall.end).contains(now), zone == nil, query == nil { return nil }
            let access: Access
            if islet.seasonal, now >= Snowfall.end { access = .seasonEnded }
            else if islet.seasonal, now < Snowfall.start { access = .seasonUpcoming }
            else if dockable.contains(Self.key(islet.name)) { access = .reportedDockable }
            else if !islet.encounters.isEmpty { access = .checkEncounter }
            else if let seen = report.distinctLandings, zone != nil, islet.unlock == Self.later, seen < 8 {
                access = .moreDistinctLandings
            } else { access = .checkChart }
            return Destination(islet: islet, access: access)
        }
        let filtered: [Destination]
        if let query {
            let exact = options.filter { Self.key($0.islet.name) == query }
            filtered = exact.isEmpty ? options.filter { Self.matches($0.islet, query: query) } : exact
        } else { filtered = options }
        let destinations = filtered.sorted {
            sortKey($0, skill: report.skill) < sortKey($1, skill: report.skill)
        }
        let top = destinations.first
        let target = query != nil || top?.access == .reportedDockable ? top : nil
        let skill = report.skill ?? target?.islet.kind.flatMap { Self.kindSkills[$0] }
        let (crew, unmatched) = crew(for: skill, reported: report.companions)
        let validCount = report.anchors.flatMap { $0 <= Self.anchorCapacity ? $0 : nil }
        let shortage = validCount.map { max(0, needed - $0) }
        let remaining = validCount.flatMap { $0 >= needed ? $0 - needed : nil }
        return Plan(checkedAt: now, observedAt: report.observedAt, anchors: report.anchors, shortage: shortage,
                    remaining: remaining, needed: needed, actions: actions(report, shortage: shortage, target: target),
                    destinations: destinations, skill: skill, crewFor: report.skill == nil ? target?.islet.name : nil,
                    crewIsReported: report.companions != nil, companions: crew, unmatchedCompanions: unmatched)
    }

    public enum InvalidReport: LocalizedError {
        case inputs, time

        public var errorDescription: String? {
            switch self {
            case .inputs: "Enter whole anchor and landing counts and named chart or crew entries."
            case .time: "Use a past voyage observation time with a UTC offset or leave it unknown."
            }
        }
    }

    private func actions(_ report: Report, shortage: Int?, target: Destination?) -> [String] {
        var lines: [String] = []
        if report.voyageUnlocked == false {
            lines.append("Follow Travel Preparations with Elsasani and check the Starboat at the Planet Station. Check for the two free introductory anchors before buying any.")
        } else if report.voyageUnlocked == nil {
            lines.append("Open the Starboat with Elsasani and check whether you can depart.")
        }
        if let anchors = report.anchors, anchors > Self.anchorCapacity {
            lines.append("Recount your Star Anchors. The guide lists a bag limit of ten.")
        } else if (report.plannedLandings ?? 1) > Self.anchorCapacity {
            lines.append("A bag holds ten Star Anchors. Plan another departure for the remaining landings and check the shop before sailing again.")
        } else if let shortage, shortage > 0 {
            let unit = shortage == 1 ? "Star Anchor" : "Star Anchors"
            var action = "Find \(shortage) more \(unit) or plan fewer landings. Check today’s remaining stock at Loomix Mart."
            if shortage > 3 {
                action += " If you’ve claimed the introductory anchors, this takes more than one day of purchases."
            }
            action += " The shop sells up to three per day. The first costs 100 Footprints and each of the next two costs 200."
            lines.append(action)
        } else if shortage == nil {
            lines.append("Count your Star Anchors before setting out.")
        }
        if let target {
            let name = target.islet.name
            switch target.access {
            case .seasonEnded: lines.append("The published Snowfall voyage window has ended. Choose another zone.")
            case .seasonUpcoming: lines.append("Wait for the published Snowfall window or choose another zone.")
            case .moreDistinctLandings:
                lines.append("Land on eight different islets for the published unlock, then recheck the chart.")
            case .checkEncounter:
                lines.append("Look for \(name) on this voyage’s chart. Encounters can change between trips.")
            case .checkChart:
                lines.append("Check whether you can dock at \(name) on the current voyage chart.")
            case .reportedDockable:
                if lines.isEmpty { lines.append("Prepare to dock at \(name). Recheck the chart before spending an anchor.") }
            }
        } else {
            lines.append("Choose an islet from the current chart or enter a destination or resource to find in the catalogue.")
        }
        if (report.plannedLandings ?? 1) > 1 {
            lines.append("Check the remaining stops on the chart before spending their anchors.")
        }
        return lines
    }

    private func crew(for skill: Skill?, reported: [String]?) -> ([Companion], [String]) {
        guard let skill, skillsAvailable else { return ([], []) }
        var confirmed = Set<String>()
        var unmatched: [String] = []
        for name in reported ?? [] {
            let key = Self.key(name)
            let matches = people.filter { Self.key($0.name) == key || $0.id == key }
            if matches.count == 1, let match = matches.first { confirmed.insert(match.id) }
            else { unmatched.append(name) }
        }
        let rank = ["Expert": 0, "Enthusiast": 1, "Weak": 3]
        let matches = people.map { Companion(id: $0.id, name: $0.name, rating: $0.ratings[skill]) }
            .filter { confirmed.contains($0.id) || reported == nil && $0.canHelp }
            .sorted { (rank[$0.rating ?? ""] ?? 2, $0.name) < (rank[$1.rating ?? ""] ?? 2, $1.name) }
        return (matches, unmatched)
    }

    private func sortKey(_ target: Destination, skill: Skill?) -> (Int, Int, Int, String, String) {
        let mismatch = skill.map { $0 != Self.kindSkills[target.islet.kind ?? ""] } ?? false
        let order = min(target.access.rawValue, Access.seasonUpcoming.rawValue)
        return (order, mismatch ? 1 : 0, target.islet.unlock == Self.starter ? 0 : 1,
                target.islet.zone.title, target.islet.name)
    }

    private static func key(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func matches(_ islet: Islet, query: String) -> Bool {
        let items = islet.specialties + islet.creatures + islet.encounters
        let haystack = key(([islet.name, islet.kind ?? ""] + items.flatMap { [$0.title, $0.ref ?? ""] }).joined(separator: " "))
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { haystack.contains($0) }
    }

    private static func text(_ key: String, in row: ReferenceTable.Match) -> String? {
        row.fields.first { $0.id == key }?.value
    }

    private static func items(_ key: String, in row: ReferenceTable.Match) -> [ReferenceTable.ItemReference] {
        row.fields.first { $0.id == key }?.items ?? []
    }
}
