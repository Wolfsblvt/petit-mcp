import Foundation

/// One dated reading of a track in the player's own Omnidex.
public struct OmnidexCount: Codable, Equatable, Sendable {
    public let track: String
    public let collected, total: Int
    public let observedAt: Date

    public init(track: String, collected: Int, total: Int, observedAt: Date) {
        self.track = track
        self.collected = collected
        self.total = total
        self.observedAt = observedAt
    }

    var valid: Bool {
        OmnidexRewards.tracks.contains(track) && total > 0 && (0...total).contains(collected) && observedAt <= .now
    }

    public var line: String {
        "\(track.capitalized) · \(collected) of \(total) · Your report · \(observedAt.ISO8601Format())"
    }

    public func line(copy: AdviceLanguage) -> String {
        guard !copy.isTool else { return line }
        return copy.core("%@ · %@ of %@ · Your report · %@", CollectionVisit.playerCategory(track, copy: copy),
                         collected, total, copy.stamp(observedAt))
    }
}

/// Public discovery milestones and Archivist ranks. Progress stays on the selected planet.
public struct OmnidexRewards: Decodable, Sendable {
    private struct Section: Decodable {
        let id: String
        let rows: [Row]
    }

    private struct Row: Decodable {
        let category, title: [String: String]?
        let count, score, rank: Int?
        let reward: [Item]?

        func prizes(language: String) -> String {
            (reward ?? []).compactMap { item -> String? in
                guard let name = item.name?.gameName(language) else { return nil }
                return name + (item.qty.map { " × \($0)" } ?? "")
            }.joined(separator: ", ")
        }
    }

    private struct Item: Decodable {
        let name: [String: String]?
        let qty: Int?
    }

    public struct Track: Identifiable, Sendable {
        public let id: String
        public let current: Int
        public let source: String
        public let displaySource: String
        public let next: Int?
        public let prizes: String
        public var gap: Int? { next.map { $0 - current } }

        public var summary: String {
            guard let next, let gap else { return "\(id.capitalized) · \(current) · Last listed milestone reached" }
            return "\(id.capitalized) · \(current) of \(next) · \(gap) to go"
        }

        func summary(copy: AdviceLanguage) -> String {
            guard !copy.isTool else { return summary }
            let name = CollectionVisit.playerCategory(id, copy: copy)
            guard let next, let gap else { return copy.core("%@ · %@ · Last listed milestone reached", name, current) }
            return copy.core("%@ · %@ of %@ · %@ to go", name, current, next, gap)
        }

        public func goal(sample: Bool, reference: String? = nil) -> PlayGoal {
            let copy = AdviceLanguage.player
            var goal = PlayGoal(title: copy.core("Check %@ in the Omnidex", CollectionVisit.playerCategory(id, copy: copy)))
            let table = sample ? copy.core("Sample rewards") : "Miracle Parade"
            goal.setNote([summary(copy: copy), prizes, displaySource, table, reference ?? "",
                          copy.core("Check discoveries and claims in game.")]
                .filter { !$0.isEmpty }.joined(separator: "\n"))
            return goal
        }
    }

    public struct Plan: Sendable {
        public let tracks: [Track]
        public let rank: String?
        public let unknown: [String]
        /// Every listed milestone of the tracks in `unknown`, one line for each track.
        let withoutCount: [String]

        public var nearest: [Track] {
            guard let gap = tracks.first?.gap else { return [] }
            return tracks.filter { $0.gap == gap }
        }

        public var advice: String {
            let names = nearest.map { $0.id.capitalized }.joined(separator: " or ")
            if !names.isEmpty { return "Check \(names) for your closest known reward." }
            if tracks.isEmpty { return "Enter a subgroup count to find a reward." }
            return "No higher milestone is listed for the known counts."
        }

        public var report: String { report(copy: .tool) }

        public func report(copy: AdviceLanguage) -> String {
            let heading: String
            if copy.isTool { heading = advice }
            else if !nearest.isEmpty {
                let names = nearest.map { CollectionVisit.playerCategory($0.id, copy: copy) }
                heading = copy.core("Check %@ for your closest known reward.", copy.names(names))
            } else {
                heading = tracks.isEmpty ? copy.core("Enter a subgroup count to find a reward.")
                    : copy.core("No higher milestone is listed for the known counts.")
            }
            var lines = [heading]
            for track in tracks {
                lines.append([track.summary(copy: copy), track.prizes, copy.isTool ? track.source : track.displaySource]
                    .filter { !$0.isEmpty }.joined(separator: "\n"))
            }
            if let rank { lines.append(rank) }
            if !withoutCount.isEmpty { lines.append(([copy.core("No count yet. All listed milestones:")] + withoutCount).joined(separator: "\n")) }
            lines.append("Miracle Parade · \(OmnidexRewards.source.absoluteString)\n" + copy.core("Check discoveries and claims in game."))
            return lines.joined(separator: "\n\n")
        }
    }

    public static let subgroups = ["fish", "insects", "shore-dwellers", "crops", "flowers"]
    public static let tracks = subgroups + ["dishes", "furniture", "clothing"]
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/omnidex?langs=eng")!
    private let milestones: [String: [Row]]
    private let ranks: [Row]

    private var referenceDate: Date?
    public var offlineNotice: String? { offlineNotice(copy: .tool) }

    public func offlineNotice(copy: AdviceLanguage) -> String? {
        referenceDate.map { copy.core("Omnidex rewards · Saved reference from %@. Check milestones in game.", copy.stamp($0)) }
    }

    private var language = "eng"

    public static func load(using reader: CatalogueReader = .shared, language: String = "eng") async throws -> Self {
        let (table, date) = try await reader.rewardGuide(Self.self, from: source, language: language)
        var guide = table
        guide.language = language
        guide.referenceDate = date
        return guide
    }

    private enum CodingKeys: CodingKey { case sections }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let sections = try data.decode([Section].self, forKey: .sections)
        var tracks: [String: [Row]] = [:]
        for row in sections.first(where: { $0.id == "collection-milestones" })?.rows ?? [] {
            guard let category = row.category?["eng"], let count = row.count, count >= 0 else {
                throw CatalogueReader.Failure.unavailable
            }
            tracks[category.lowercased(), default: []].append(row)
        }
        guard !tracks.isEmpty else { throw CatalogueReader.Failure.unavailable }
        milestones = tracks
        ranks = sections.first { $0.id == "archivist-ranks" }?.rows ?? []
    }

    /// The latest score may come from a different observation than the category breakdown.
    public func plan(role: PlanetReading.Role?, readings: [PlanetReading], counts: [String: Int],
                     saved: PlayGoals? = nil, prose: AdviceLanguage = .tool) -> Plan {
        let progress = role.flatMap { OmnidexProgress(for: $0, in: readings) }
        var known: [Track] = []
        var unknown: [String] = []
        for (key, rows) in milestones {
            let current: Int
            let source: String
            let displaySource: String
            if Self.tracks.contains(key), let progress,
                      let category = progress.categories.first(where: { $0.id == key }),
                      let count = category.collected, count >= 0, count <= (category.total ?? .max) {
                current = count
                source = "\(progress.source) · \(progress.observedAt.ISO8601Format())"
                displaySource = prose.core("%@ · %@", progress.source, prose.stamp(progress.observedAt))
            } else if Self.subgroups.contains(key), let count = counts[key], count >= 0 {
                current = count
                source = "Your count for this visit"
                displaySource = prose.core("Your count for this visit")
            } else if let report = saved?.omnidexCounts.first(where: { $0.track == key }) {
                current = report.collected
                source = report.line
                displaySource = prose.usesLocalizedProse
                    ? prose.core("%@ · %@ of %@ · Your report · %@", CollectionVisit.playerCategory(report.track, copy: prose),
                                 report.collected, report.total, prose.stamp(report.observedAt))
                    : source
            } else {
                unknown.append(key)
                continue
            }
            let next = rows.filter { ($0.count ?? 0) > current }.min { ($0.count ?? 0) < ($1.count ?? 0) }
            known.append(Track(id: key, current: current, source: source, displaySource: displaySource,
                               next: next?.count, prizes: next?.prizes(language: language) ?? ""))
        }
        known.sort { lhs, rhs in
            if lhs.gap != rhs.gap { return (lhs.gap ?? .max) < (rhs.gap ?? .max) }
            return lhs.id < rhs.id
        }
        let scoreCard = readings.filter { $0.role == role && $0.counters["omnidex.score"] != nil }
            .sorted { $0.observedAt == $1.observedAt ? $0.source < $1.source : $0.observedAt > $1.observedAt }.first
        return Plan(tracks: known, rank: nextRank(scoreCard, prose: prose), unknown: unknown.sorted(),
                    withoutCount: unknown.sorted().map { allMilestones($0, copy: prose) })
    }

    private func allMilestones(_ track: String, copy: AdviceLanguage) -> String {
        let rows = (milestones[track] ?? []).sorted { ($0.count ?? 0) < ($1.count ?? 0) }
        let steps = rows.map { row in [String(row.count ?? 0), row.prizes(language: language)].filter { !$0.isEmpty }.joined(separator: ": ") }
        return ([copy.isTool ? track.capitalized : CollectionVisit.playerCategory(track, copy: copy)] + steps).joined(separator: " · ")
    }

    private func nextRank(_ reading: PlanetReading?, prose: AdviceLanguage) -> String? {
        guard let reading, let score = reading.counters["omnidex.score"], score >= 0, !ranks.isEmpty else { return nil }
        let source = prose.core("%@ · %@", reading.source, prose.stamp(reading.observedAt))
        let next = ranks.filter { ($0.score ?? 0) > score }.min { ($0.score ?? 0) < ($1.score ?? 0) }
        guard let next, let threshold = next.score else {
            return prose.core("Archivist · %@ points · Last listed rank reached\n%@", score, source)
        }
        let label = next.title?.gameName(language) ?? next.rank.map { prose.core("Rank %@", $0) } ?? prose.core("Next rank")
        return [prose.core("%@ · %@ points to go", label, threshold - score), prose.core("%@ of %@ points", score, threshold),
                next.prizes(language: language), source]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
