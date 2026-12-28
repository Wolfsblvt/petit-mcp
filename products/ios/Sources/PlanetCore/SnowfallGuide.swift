import Foundation

/// The official event window and invitation conditions are independent of the reward catalogue.
public enum Snowfall {
    public static let notice = URL(string: "https://planet.hoyoverse.com/en-us/news/168255")!
    public static let start = try! Date("2026-12-10T22:00:00Z", strategy: .iso8601)
    public static let passSalesEnd = try! Date("2027-02-21T19:00:00Z", strategy: .iso8601)
    public static let end = try! Date("2027-02-21T22:00:00Z", strategy: .iso8601)
    public static let neighbors = ["Heyu", "Medowlyn", "Rebella"]
    public static let requirements = "Before the season ends, meet this Neighbor twice in the Starsea and reach Bond Level 2."
    public static let passRequirement = "The Travel Pass feature opens after completing First Starsea Voyage."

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

    public static func period(at now: Date, language: AdviceLanguage = .tool) -> String {
        if now < start { return language.core("Starts %@.", shownDate(start, language: language)) }
        let date = shownDate(end, language: language)
        if now >= end { return language.core("Ended %@. Keepsake redemption has closed.", date) }
        return language.core("Redeem before %@. Earn Archiboos through Daily Footprints.", date)
    }

    public static func passSales(at now: Date, language: AdviceLanguage = .tool) -> String {
        if now < start { return language.core("Travel Pass sales open %@.", shownDate(start, language: language)) }
        let date = shownDate(passSalesEnd, language: language)
        if now >= passSalesEnd { return language.core("Travel Pass sales closed %@.", date) }
        return language.core("Travel Pass sales close %@.", date)
    }

    private static func shownDate(_ date: Date, language: AdviceLanguage) -> String {
        language.usesLocalizedProse ? date.formatted(Date.FormatStyle().locale(PlayerLanguage.locale)) : date.formatted()
    }

    /// A report can establish when the requirements were met. Claim status remains in the game.
    public static func invitation(_ name: String, encounters: Int?, bond: Int?,
                                  observedAt: Date? = nil, at now: Date) -> String {
        let reading = observedAt ?? now
        if reading > now { return "Check the observation time. Use a past report or enter what you see now." }
        if now < start { return "Look for \(name) in the Starsea when the season starts." }
        if (encounters ?? 0) >= 2, (bond ?? 0) >= 2, (start..<end).contains(reading) {
            let check = "Check the move-in invitation for \(name) in game."
            if now >= end { return "Your dated report shows both requirements before the season ended. " + check }
            return check
        }
        if now >= end { return "Check whether you met both requirements with \(name) before the season ended." }
        if reading < start { return "Check your Starsea encounters and Bond with \(name) since the season began." }
        if let encounters, encounters == 0 || encounters == 1 {
            return "Look for \(name) in the Starsea · \(2 - encounters) more to reach two encounters."
        }
        if let bond, bond < 2 { return "Work toward Bond Level 2 with \(name)." }
        if (encounters ?? -1) < 0 { return "Check your Starsea encounter count for \(name)." }
        return "Check your Bond level for \(name)."
    }
}

/// Neighbor Keepsakes. Free and Travel Pass rewards advance together on one Neighbor's track.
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

        fileprivate var englishTitle: String? = nil
        fileprivate var displayNeighbor: String? = nil
        public var label: String { "\(displayNeighbor ?? neighbor) · Stage \(stage) · \(track)" }
        public var details: String {
            label + (extra.map { "\nExtra copy · \($0) Archiboos" } ?? "")
        }

        /// A funded stage and an accessible reward track are separate facts.
        public func access(hasTravelPass: Bool?, at now: Date) -> String {
            if now < Snowfall.start { return "Keepsake redemption opens when the season starts." }
            if now >= Snowfall.end { return "Keepsake redemption has closed." }
            switch track {
            case "Free": return "This reward is on the free track."
            case "Travel Pass":
                switch hasTravelPass {
                case true?: return "Your reported Travel Pass covers this reward track. Check the stage and claim in game."
                case false?: return "You reported no Travel Pass for this reward. You can compare free rewards."
                case nil: return "Check whether you have a Travel Pass or Wonder Travel Pass for this reward."
                }
            default: return "Check this reward track and its access requirements in game."
            }
        }
    }

    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/season-of-snowfall?langs=eng")!
    public private(set) var offlineNotice: String?

    public static func load(using reader: CatalogueReader = .shared, language: String = "eng") async throws -> Self {
        let (table, date) = try await reader.rewardGuide(Self.self, from: source, language: language)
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
        let language = decoder.userInfo[.gameLanguage] as? String ?? "eng"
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
                func title(_ code: String) -> String {
                    items.compactMap { item -> String? in
                        guard let name = item.name?.gameName(code), !name.isEmpty else { return nil }
                        return name + (item.qty.map { " × \($0)" } ?? "")
                    }.joined(separator: ", ")
                }
                let display = title(language)
                if display.isEmpty { continue }
                entries.append(Reward(id: entries.count, stage: stage, neighbor: name, track: track,
                                      title: display, extra: row.extra, englishTitle: title("eng"),
                                      displayNeighbor: people.first?.name?.gameName(language)))
            }
        }
        guard !entries.isEmpty else { throw CatalogueReader.Failure.unavailable }
        rewards = entries
        costs = prices
    }

    public func neighborName(_ name: String) -> String {
        rewards.first(where: { $0.neighbor == name })?.displayNeighbor ?? name
    }

    public func search(_ query: String, neighbor: String?) -> [Reward] {
        rewards.filter {
            (neighbor == nil || neighbor == $0.neighbor) &&
                (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.englishTitle?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    /// A free reward on the same stage uses the same Archiboo budget.
    public func freeAlternatives(for reward: Reward) -> [Reward] {
        rewards.filter { $0.neighbor == reward.neighbor && $0.stage == reward.stage && $0.track == "Free" }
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
        let open = (Snowfall.start..<Snowfall.end).contains(now)
        if maximum == 0 && balance != nil {
            return open ? "Your reported balance covers this stage. Check access and claim status in game."
                        : "Your reported balance covers the listed stage cost."
        }
        let count = minimum == maximum ? "\(maximum)" : "\(minimum)–\(maximum)"
        let result: String
        if balance == nil { result = "\(count) Archiboos to reach this stage." }
        else if open { result = "\(count) more Archiboos to earn." }
        else { result = "The reported balance leaves a gap of \(count) Archiboos against the listed stage cost." }
        let estimate = minimum == maximum ? result : result + " Enter the amount left on stage \(next) to narrow this down."
        guard let footprints, balance != nil, open else { return estimate }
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
