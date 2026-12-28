import Foundation

/// Published Chef Level milestones around a level the player reports. Nothing here belongs to a planet.
public struct ChefProgress: Sendable {
    struct Tier: Sendable, Equatable {
        let level: Int?
        let name: String?
        let fromPercent: Int?
        let batch: String?

        var line: String {
            let range = fromPercent.map { "from \($0)%" }
            return (["Proficiency" + (level.map { " tier \($0)" } ?? "")] + [name, range, batch].compactMap { $0 })
                .joined(separator: " · ")
        }
    }

    let reportedLevel: Int
    let current: CookingMilestone?
    let next: CookingMilestone?
    let highestListedLevel: Int
    let later: [CookingMilestone]
    let tiers: [Tier]

    public static let coverage = "The level is player-reported. Requirements describe reaching the listed level. A missing row or requirement is unknown. Check your actual progress in game."

    public var report: String {
        var lines = ["Chef Level \(reportedLevel) · reported by the player"]
        lines.append("Current: " + (current?.line ?? "not listed"))
        // A level the table skips stays unlisted rather than borrowing the next listed one.
        lines.append("Next: " + (next?.line ?? "Chef Level \(reportedLevel + 1) is not listed"))
        lines.append("Highest listed level: \(highestListedLevel)")
        if !later.isEmpty { lines += ["Listed milestones above Chef Level \(reportedLevel)"] + later.map(\.line) }
        lines += tiers.map(\.line)
        return (lines + [Self.coverage, ReferenceTable.source("cooking").absoluteString]).joined(separator: "\n")
    }
}

/// A table row read leniently, because other sections of the cooking dataset reuse these names with other shapes.
private struct ChefTable: Decodable, Sendable {
    struct Section: Decodable, Sendable {
        let id: String?
        let rows: [Row]
        private enum CodingKeys: String, CodingKey { case id, rows }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try? fields.decodeIfPresent(String.self, forKey: .id)
            rows = (try? fields.decodeIfPresent([Row].self, forKey: .rows)) ?? []
        }
    }

    struct Row: Decodable, Sendable {
        let level, from: Int?
        let title, requirement, unlocks, name, batch: String?
        private enum CodingKeys: String, CodingKey { case level, from, title, requirement, unlocks, name, batch }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            level = try? fields.decodeIfPresent(Int.self, forKey: .level)
            from = try? fields.decodeIfPresent(Int.self, forKey: .from)
            func text(_ key: CodingKeys) -> String? {
                guard let value = try? fields.decodeIfPresent(Text.self, forKey: key) else { return nil }
                return value.english
            }
            title = text(.title)
            requirement = text(.requirement)
            unlocks = text(.unlocks)
            name = text(.name)
            batch = text(.batch)
        }
    }

    /// The catalogue gives a plain string or a language map. Only English is read here.
    struct Text: Decodable, Sendable {
        let english: String?
        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let plain = try? single.decode(String.self) {
                english = plain
            } else {
                english = (try? single.decode([String: String].self))?["eng"]
            }
        }
    }

    let sections: [Section]
}

extension CatalogueReader {
    /// The published Chef Level rows, joined with the proficiency tiers. Same table and result as `get_chef_level_requirements`.
    public func chefProgress(level: Int) async throws -> ChefProgress {
        guard level > 0 else { throw Failure.invalidQuery }
        let table = try await read(ChefTable.self, path: "datasets/cooking", route: "cooking", params: [])
        guard let rows = table.sections.first(where: { $0.id == "chef-levels" })?.rows else { throw Failure.unavailable }
        var milestones: [Int: CookingMilestone] = [:]
        for row in rows {
            guard let rank = row.level, rank >= 1 else { continue }
            milestones[rank] = CookingMilestone(level: rank, title: row.title, requirement: row.requirement,
                                                unlocks: row.unlocks)
        }
        guard let highest = milestones.keys.max() else { throw Failure.unavailable }
        let tiers = (table.sections.first { $0.id == "proficiency" }?.rows ?? []).map {
            ChefProgress.Tier(level: $0.level, name: $0.name, fromPercent: $0.from, batch: $0.batch)
        }
        return ChefProgress(reportedLevel: level, current: milestones[level], next: milestones[level + 1],
                            highestListedLevel: highest,
                            later: milestones.keys.sorted().filter { $0 > level }.compactMap { milestones[$0] },
                            tiers: tiers)
    }
}
