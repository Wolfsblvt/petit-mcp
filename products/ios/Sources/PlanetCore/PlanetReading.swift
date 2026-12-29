import Foundation

/// One dated Planet Card or Chronicle reading. Missing counters stay absent.
public struct PlanetReading: Decodable, Hashable, Sendable {
    public struct Role: Codable, Hashable, Sendable {
        public let uid: String
        public let server: String

        public init(uid: String, server: String) {
            self.uid = uid
            self.server = server
        }

        /// The game's own name for the server. Show this to players instead of the provider's region code.
        public var serverTitle: String { BeforeResetGuide.Server(region: server)?.title() ?? server }
    }

    /// What the profile reported at this observation, never live presence.
    public struct Activity: Codable, Hashable, Sendable {
        public internal(set) var registeredAt: Date?
        public internal(set) var lastLoginAt: Date?
        public internal(set) var onlineAtObservation: Bool?

        public var isEmpty: Bool { registeredAt == nil && lastLoginAt == nil && onlineAtObservation == nil }
    }

    public let role: Role
    public private(set) var source: String
    public let observedAt: Date
    public let counters: [String: Int]
    /// An explicit empty list has no counters, but supersedes earlier category readings.
    public let emptyCategoryList: Bool
    public var hasCategoryList: Bool {
        emptyCategoryList || counters.keys.contains { $0.hasPrefix("omnidex.categories.") }
    }
    public let roster: ResidentRoster?

    /// Call with readings from one planet. Keep a later Card visible without using its roster for today's plans.
    public static func rosterForPlanning(in readings: [PlanetReading], at now: Date) -> (card: PlanetReading?, pending: Date?) {
        let rosters = readings.filter { $0.roster != nil }
        let card = rosters.filter { $0.observedAt <= now }.max { $0.observedAt < $1.observedAt }
        let pending = rosters.map(\.observedAt).filter { $0 > now }.max()
        return (card, pending)
    }

    public let activity: Activity
    /// The separate HoYoLAB record card's displayed Omnidex progress, when supplied.
    public let recordCardOmnidexProgress: String?
    public private(set) var planetName: String?
    public private(set) var galaxyName: String?

    /// Coverage describes the data present in an observation, including an explicitly empty collection list.
    public enum Section: String, CaseIterable, Hashable, Sendable {
        case profile = "Profile"
        case activity = "Account activity"
        case record = "Record card"
        case summary = "Omnidex summary"
        case categories = "Omnidex categories"
        case neighbors = "Neighbor list"

        public func isPresent(in reading: PlanetReading) -> Bool {
            switch self {
            case .profile:
                reading.planetName != nil || reading.galaxyName != nil ||
                    reading.counters.keys.contains { $0.hasPrefix("profile.") }
            case .activity: !reading.activity.isEmpty
            case .record: reading.recordCardOmnidexProgress != nil || reading.counters.keys.contains { $0.hasPrefix("record_card.") }
            case .summary:
                reading.counters.keys.contains { $0.hasPrefix("omnidex.") && !$0.hasPrefix("omnidex.categories.") }
            case .categories: reading.hasCategoryList
            case .neighbors: reading.roster != nil
            }
        }
    }

    /// Keep personal display names out of the tools offered to cloud conversations.
    public var withoutProfileNames: Self {
        var copy = self
        copy.planetName = nil
        copy.galaxyName = nil
        return copy
    }

    /// The same reading under another name for where it came from, so the sample can speak the player's language.
    public func named(source: String) -> Self {
        var copy = self
        copy.source = source
        return copy
    }

    /// Display a stored counter consistently in the journal and local tool answers.
    public static func counterLabel(_ key: String) -> String {
        key.replacingOccurrences(of: "omnidex.categories.", with: "Omnidex · ")
            .replacingOccurrences(of: ".", with: " · ").replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// Display an observation field without exposing the provider's internal key.
    public static func playerCounterLabel(_ key: String) -> String {
        let copy = AdviceLanguage.player
        let fields = key.split(separator: ".").map(String.init)
        if fields.count >= 4, fields.starts(with: ["omnidex", "categories"]),
           let last = fields.last {
            let category = CollectionVisit.playerCategory(fields.dropFirst(2).dropLast().joined(separator: "."))
            return copy.core(last == "collected" ? "Omnidex · %@ · Discovered" : "Omnidex · %@ · Total", category)
        }
        let labels: [String: String] = [
            "profile.level": "Profile · Planet level",
            "profile.tree_level": "Profile · Luca Arbor level",
            "profile.active_days": "Profile · Days played",
            "record_card.level": "Record card · Planet level",
            "record_card.active_days": "Record card · Days played",
            "record_card.residents": "Record card · Residents",
            "record_card.acquaintances": "Record card · Acquaintances",
            "record_card.home_rating": "Record card · Home Rating",
            "omnidex.collected": "Omnidex · Discovered",
            "omnidex.total": "Omnidex · Total",
            "omnidex.score": "Omnidex · Score",
            "omnidex.recent_score": "Omnidex · Recent score",
            "omnidex.recent_achievement_score": "Omnidex · Recent achievement score",
        ]
        return labels[key].map { copy.core($0) } ?? copy.core("Other reported count")
    }

    init(role: Role, source: String, observedAt: Date, counters: [String: Int], roster: ResidentRoster? = nil,
         activity: Activity = .init(), emptyCategoryList: Bool = false,
         planetName: String? = nil, galaxyName: String? = nil, recordCardOmnidexProgress: String? = nil) {
        self.role = role
        self.source = source
        self.observedAt = observedAt
        self.counters = counters
        self.emptyCategoryList = emptyCategoryList
        self.roster = roster
        self.activity = activity
        self.planetName = planetName
        self.galaxyName = galaxyName
        self.recordCardOmnidexProgress = recordCardOmnidexProgress
    }

    private enum CodingKeys: String, CodingKey {
        case role, source, facts
        case observedAt = "observed_at"
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        role = try fields.decode(Role.self, forKey: .role)
        source = try fields.decode(String.self, forKey: .source)
        let timestamp = try fields.decode(String.self, forKey: .observedAt)
        guard let instant = Self.instant(timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: .observedAt, in: fields, debugDescription: "Expected a dated observation with a time zone.")
        }
        observedAt = instant
        let facts = try fields.decode(CardFacts.self, forKey: .facts)
        counters = facts.counters
        emptyCategoryList = facts.emptyCategoryList
        roster = facts.roster
        activity = facts.activity
        planetName = facts.planetName
        galaxyName = facts.galaxyName
        recordCardOmnidexProgress = facts.recordCardOmnidexProgress
    }

    /// Parse a journal timestamp with its UTC offset, retaining fractional seconds.
    public static func instant(_ timestamp: String) -> Date? {
        let clock = ISO8601DateFormatter()
        guard let dot = timestamp.firstIndex(of: ".") else { return clock.date(from: timestamp) }
        // The formatter on older Apple OS versions truncates to milliseconds. A source may supply microseconds.
        let fraction = timestamp[timestamp.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
        guard !fraction.isEmpty, let seconds = Double("0." + fraction),
              let whole = clock.date(from: String(timestamp[..<dot]) + timestamp[fraction.endIndex...]) else { return nil }
        return whole.addingTimeInterval(seconds)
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
    let emptyCategoryList: Bool
    let roster: ResidentRoster?
    let activity: PlanetReading.Activity
    let planetName: String?
    let galaxyName: String?
    let recordCardOmnidexProgress: String?
    private enum Profile: String, CodingKey { case activity, planet, galaxy }
    private enum ActivityKey: String, CodingKey { case registered_at, last_login_at, online_at_observation }
    private enum Sections: String, CodingKey { case profile, record_card, omnidex, neighbors }
    private enum Omnidex: String, CodingKey { case categories }
    private enum RecordCard: String, CodingKey { case omnidex_progress }
    private struct Category: Decodable {
        let type_id: ObservedCount?
        let type: String?
        let collected: ObservedCount?
        let total: ObservedCount?
    }

    init(from decoder: Decoder) throws {
        let sections = try decoder.container(keyedBy: Sections.self)
        let profile = try? sections.nestedContainer(keyedBy: Profile.self, forKey: .profile)
        func displayText(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.unicodeScalars.count <= 200,
                  !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
            return text
        }
        planetName = displayText(try? profile?.decode(String.self, forKey: .planet))
        galaxyName = displayText(try? profile?.decode(String.self, forKey: .galaxy))
        let record = try? sections.nestedContainer(keyedBy: RecordCard.self, forKey: .record_card)
        if let progress = try? record?.decode(Int.self, forKey: .omnidex_progress), progress >= 0 {
            recordCardOmnidexProgress = String(progress)
        } else {
            recordCardOmnidexProgress = displayText(try? record?.decode(String.self, forKey: .omnidex_progress))
        }
        let details = try? profile?.nestedContainer(keyedBy: ActivityKey.self, forKey: .activity)
        func date(_ key: ActivityKey) -> Date? {
            guard let stamp = try? details?.decode(String.self, forKey: key),
                  let instant = PlanetReading.instant(stamp), instant.timeIntervalSince1970 > 0 else { return nil }
            return instant
        }
        activity = .init(registeredAt: date(.registered_at), lastLoginAt: date(.last_login_at),
                         onlineAtObservation: try? details?.decode(Bool.self, forKey: .online_at_observation))
        roster = (try? sections.decode(CardNeighbors.self, forKey: .neighbors))?.roster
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
            let categories = try omnidex.decodeIfPresent([Category].self, forKey: .categories)
            emptyCategoryList = categories?.isEmpty == true
            let labels = [1: "creatures", 2: "plants", 3: "dishes", 4: "furniture", 5: "clothing", 6: "miscellaneous"]
            var seen = Set<String>()
            for category in categories ?? [] {
                guard let name = category.type_id?.value.flatMap({ labels[$0] }) ?? category.type,
                      !name.isEmpty, name != "unknown" else { continue }
                let prefix = "omnidex.categories.\(name)"
                // Never combine a collected count from one row with a total from another.
                guard seen.insert(name).inserted else {
                    result["\(prefix).collected"] = nil
                    result["\(prefix).total"] = nil
                    continue
                }
                if let have = category.collected?.value { result["\(prefix).collected"] = have }
                if let total = category.total?.value { result["\(prefix).total"] = total }
            }
        } else {
            emptyCategoryList = false
        }
        counters = result
    }
}

private struct CardNeighbors: Decodable {
    let roster: ResidentRoster
    private enum Keys: String, CodingKey { case entries, returned_count }
    private struct Row: Decodable {
        let name: String?
        let favorLevel: Int?
        private enum Keys: String, CodingKey { case npc_name, name, favor_level }

        init(from decoder: Decoder) throws {
            let fields = try? decoder.container(keyedBy: Keys.self)
            favorLevel = try? fields?.decode(Int.self, forKey: .favor_level)
            for key in [Keys.npc_name, .name] {
                if let text = try? fields?.decode(String.self, forKey: key) {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { name = trimmed; return }
                }
            }
            name = nil
        }
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        let rows = try fields.decode([Row].self, forKey: .entries)
        let reported = try fields.decodeIfPresent(ObservedCount.self, forKey: .returned_count)?.value ?? 0
        var unnamed = max(0, reported - rows.count)
        var seen = Set<String>()
        var names: [String] = []
        var levels: [String: Int] = [:]
        for row in rows {
            guard let name = row.name else { unnamed += 1; continue }
            let key = ReportedVisit.nameKey(name)
            guard seen.insert(key).inserted else {
                levels.removeValue(forKey: key)
                continue
            }
            names.append(name)
            if let level = row.favorLevel, level >= 0 { levels[key] = level }
        }
        roster = ResidentRoster(names: names, unnamedCount: unnamed, favorLevels: levels)
    }
}

/// Displayed names and unidentified entries from one dated card.
public struct ResidentRoster: Codable, Hashable, Sendable {
    public let names: [String]
    public let unnamedCount: Int
    private let favorLevels: [String: Int]?

    init(names: [String], unnamedCount: Int, favorLevels: [String: Int] = [:]) {
        self.names = names
        self.unnamedCount = unnamedCount
        self.favorLevels = favorLevels.isEmpty ? nil : favorLevels
    }

    /// Only the level reported alongside this name on this dated card.
    public func favorLevel(for name: String) -> Int? {
        favorLevels?[ReportedVisit.nameKey(name)]
    }

    public func label(for name: String, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        let title = copy.usesLocalizedProse ? names.playerNeighbor(named: name) : names.neighbor(named: name)
        guard let level = favorLevel(for: name) else { return title }
        return copy.core("%@ · Favor %@", title, level)
    }

    public var coverage: String { coverage(copy: .tool) }

    public func coverage(copy: AdviceLanguage) -> String {
        if unnamedCount > 0 { return copy.coreCount("%1$lld entries had no name.", unnamedCount, one: "%1$lld entry had no name.") }
        return names.isEmpty ? copy.core("The card returned no resident entries.") : ""
    }
}
