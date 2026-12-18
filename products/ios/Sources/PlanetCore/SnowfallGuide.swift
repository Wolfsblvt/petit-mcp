import Foundation

/// The official event window and invitation conditions are independent of the reward catalogue.
public enum Snowfall {
    public static let notice = URL(string: "https://planet.hoyoverse.com/en-us/news/168255")!
    public static let start = try! Date("2026-12-10T22:00:00Z", strategy: .iso8601)
    public static let end = try! Date("2027-02-21T22:00:00Z", strategy: .iso8601)
    public static let neighbors = ["Heyu", "Medowlyn", "Rebella"]
    public static let requirements = "Before the season ends, meet this Neighbor twice in the Starsea and reach Bond Level 2."

    /// Only confirmed open Footprints contribute. A listed reward is never added to the player's balance.
    public struct Footprints: Sendable {
        public let potential: Int
        public let details: String
        private let savedAt: Date?

        public init?(_ activities: [DailyGuide.Activity], savedAt: Date? = nil) {
            var total = 0
            var lines: [String] = []
            var counted = Set<Int>()
            for entry in activities.flatMap(\.tasks) {
                guard let amount = entry.archiboos, amount > 0, counted.insert(entry.id).inserted else { continue }
                guard total <= Int.max - amount else { return nil }
                total += amount
                lines.append("\(entry.label) · \(entry.action) · \(amount)")
            }
            guard total > 0 else { return nil }
            potential = total
            self.savedAt = savedAt
            details = lines.joined(separator: "\n")
        }

        public var summary: String {
            if let savedAt {
                return "Unchecked Footprints list \(potential) Archiboos. Checklist saved \(savedAt.formatted()). Check each reward in game."
            }
            return "Open Footprints list \(potential) Archiboos. Check each reward in game."
        }
    }

    public static func period(at now: Date) -> String {
        if now < start { return "Starts \(start.formatted())." }
        if now >= end { return "Ended \(end.formatted()). Keepsake redemption has closed." }
        return "Redeem before \(end.formatted()). Earn Archiboos through Daily Footprints."
    }

    /// The inputs describe current readings. After the season, today's counts cannot prove eligibility.
    public static func invitation(_ name: String, encounters: Int?, bond: Int?, at now: Date) -> String {
        if now < start { return "Look for \(name) in the Starsea when the season starts." }
        if now >= end { return "Check whether you met both requirements with \(name) before the season ended." }
        if let encounters, encounters < 2 { return "Look for \(name) in the Starsea · \(2 - encounters) more to reach two encounters." }
        if let bond, bond < 2 { return "Work toward Bond Level 2 with \(name)." }
        if encounters == nil { return "Check your Starsea encounter count for \(name)." }
        if bond == nil { return "Check your Bond level with \(name)." }
        return "Check the move-in invitation for \(name) in game."
    }
}

/// English Neighbor Keepsakes. Free and Travel Pass rewards advance together on one Neighbor's track.
public struct SnowfallGuide: Decodable, Sendable {
    private struct Section: Decodable {
        let id: String
        let rows: [Row]
    }

    private struct Row: Decodable {
        let neighbor, reward: [Item]?
        let stage, cost: Int?
        let track: [String: String]?
        let extra: Int?
        enum CodingKeys: String, CodingKey { case neighbor, reward, stage, cost, track, extra = "repeat" }
    }

    private struct Item: Decodable {
        let name: [String: String]?
        let qty: Int?
    }

    public struct Reward: Identifiable, Sendable {
        public let id, stage: Int
        public let neighbor, track, title: String
        public let extra: Int?

        public var label: String { "\(neighbor) · Stage \(stage) · \(track)" }
        public var details: String {
            label + (extra.map { "\nExtra copy · \($0) Archiboos" } ?? "")
        }
    }

    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/season-of-snowfall?langs=eng")!
    public private(set) var offlineNotice: String?

    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        let (table, date) = try await reader.guide(Self.self, from: source)
        var guide = table
        guide.offlineNotice = date.map { "Snowfall Keepsakes · Saved reference from \($0.ISO8601Format()). Check rewards in game." }
        return guide
    }

    public let rewards: [Reward]
    private let costs: [String: [Int: Set<Int>]]

    private enum CodingKeys: CodingKey { case sections }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sections = try container.decode([Section].self, forKey: .sections)
        var prices: [String: [Int: Set<Int>]] = [:]
        var entries: [Reward] = []
        for section in sections where section.id == "neighbor-keepsakes" {
            for row in section.rows {
                guard let people = row.neighbor, people.count == 1, let name = people.first?.name?["eng"],
                      Snowfall.neighbors.contains(name), let stage = row.stage, stage > 0 else { continue }
                if let cost = row.cost, cost >= 0 {
                    prices[name, default: [:]][stage, default: []].insert(cost)
                }
                guard let track = row.track?["eng"], let items = row.reward else { continue }
                let names = items.compactMap { item -> String? in
                    guard let title = item.name?["eng"], !title.isEmpty else { return nil }
                    return title + (item.qty.map { " × \($0)" } ?? "")
                }
                if names.isEmpty { continue }
                entries.append(Reward(id: entries.count, stage: stage, neighbor: name, track: track,
                                      title: names.joined(separator: ", "), extra: row.extra))
            }
        }
        guard !entries.isEmpty else { throw CatalogueReader.Failure.unavailable }
        rewards = entries
        costs = prices
    }

    public func search(_ query: String, neighbor: String?) -> [Reward] {
        rewards.filter {
            (neighbor == nil || neighbor == $0.neighbor) &&
                (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
        }
    }

    /// Report a range when the next stage is partially filled by an unknown amount.
    public func budget(for reward: Reward, completed: Int?, remaining: Int?, balance: Int?,
                       footprints: Snowfall.Footprints? = nil, at now: Date = Date()) -> String {
        if remaining != nil && completed == nil { return "Include the last completed stage, using zero before stage one." }
        if let completed, completed >= reward.stage { return "Stage reached. Check the reward and claim status in game." }
        let next = (completed ?? 0) + 1
        var first = 0
        var total = 0
        for stage in next...reward.stage {
            guard let amounts = costs[reward.neighbor]?[stage], amounts.count == 1, let amount = amounts.first,
                  total <= Int.max - amount else { return "Check the cost of stage \(stage) in game." }
            if stage == next { first = amount }
            total += amount
        }
        guard completed != nil else { return "\(total) Archiboos from the start. Enter your progress for a personal estimate." }
        let later = total - first
        if let remaining, remaining > first { return "Check the next stage. Its full cost is \(first) Archiboos." }
        let low = later + (remaining ?? 0)
        let high = later + (remaining ?? first)
        let minimum = max(0, low - (balance ?? 0))
        let maximum = max(0, high - (balance ?? 0))
        if maximum == 0 && balance != nil { return "Your reported balance covers this stage. Check access and claim status in game." }
        let count = minimum == maximum ? "\(maximum)" : "\(minimum)–\(maximum)"
        let result = balance == nil ? "\(count) Archiboos to reach this stage." : "\(count) more Archiboos to earn."
        let estimate = minimum == maximum ? result : result + " Enter the amount left on stage \(next) to narrow this down."
        guard let footprints, balance != nil, (Snowfall.start..<Snowfall.end).contains(now) else { return estimate }
        let least = max(0, minimum - footprints.potential)
        let most = max(0, maximum - footprints.potential)
        let after = least == most ? "\(most)" : "\(least)–\(most)"
        let outlook: String
        if most == 0 { outlook = "they could cover the gap." }
        else if least == 0 { outlook = "you may need up to \(most) more Archiboos." }
        else { outlook = "you’d still need \(after) Archiboos." }
        return estimate + "\nIf you collect all \(footprints.potential) listed Archiboos, " + outlook
    }
}
