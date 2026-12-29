import Foundation

/// Published Chef Level milestones around a level the player reports. Nothing here belongs to a planet.
public struct ChefProgress: Sendable {
    struct Tier: Sendable, Equatable {
        let level: Int?
        let name: String?
        let fromPercent: Int?
        let batch: String?
        let displayName, displayBatch: String?

        func line(copy: AdviceLanguage) -> String {
            let range = fromPercent.map { copy.core("from %@%%", $0) }
            let label = level.map { copy.core("Proficiency tier %@", $0) } ?? copy.core("Proficiency")
            let facts = copy.isTool ? [name, range, batch] : [displayName ?? name, range, displayBatch ?? batch]
            return ([label] + facts.compactMap { $0 }).joined(separator: " · ")
        }
    }

    let reportedLevel: Int
    let current: CookingMilestone?
    let next: CookingMilestone?
    let highestListedLevel: Int
    let later: [CookingMilestone]
    let tiers: [Tier]

    public static let coverage = "The level is player-reported. Requirements describe reaching the listed level. A missing row or requirement is unknown. Check your actual progress in game."

    public var report: String { report(copy: .tool) }

    public func report(copy: AdviceLanguage) -> String {
        var lines = [copy.core("Chef Level %@ · reported by the player", reportedLevel)]
        lines.append(copy.core("Current: %@", current?.line(copy: copy) ?? copy.core("not listed")))
        // A level the table skips stays unlisted rather than borrowing the next listed one.
        let nextLevel = reportedLevel == .max ? reportedLevel : reportedLevel + 1
        lines.append(copy.core("Next: %@", next?.line(copy: copy) ?? copy.core("Chef Level %@ is not listed", nextLevel)))
        lines.append(copy.core("Highest listed level: %@", highestListedLevel))
        if !later.isEmpty { lines += [copy.core("Listed milestones above Chef Level %@", reportedLevel)] + later.map { $0.line(copy: copy) } }
        lines += tiers.map { $0.line(copy: copy) }
        return (lines + [copy.core(Self.coverage), ReferenceTable.source("cooking").absoluteString]).joined(separator: "\n")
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
        let local: [String: [String: String]]
        private enum CodingKeys: String, CodingKey { case level, from, title, requirement, unlocks, name, batch }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            level = try? fields.decodeIfPresent(Int.self, forKey: .level)
            from = try? fields.decodeIfPresent(Int.self, forKey: .from)
            let facts = [CodingKeys.title, .requirement, .unlocks, .name, .batch].reduce(into: [String: [String: String]]()) {
                if let value = try? fields.decodeIfPresent(Text.self, forKey: $1) {
                    $0[$1.stringValue] = value.names
                }
            }
            local = facts
            title = facts["title"]?["eng"]
            requirement = facts["requirement"]?["eng"]
            unlocks = facts["unlocks"]?["eng"]
            name = facts["name"]?["eng"]
            batch = facts["batch"]?["eng"]
        }

        func text(_ key: String, language: String) -> String? {
            local[key]?.gameName(language)
        }
    }

    /// A plain source string still supplies the original English value.
    struct Text: Decodable, Sendable {
        let names: [String: String]
        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let plain = try? single.decode(String.self) {
                names = ["eng": plain]
            } else {
                names = (try? single.decode([String: String].self)) ?? [:]
            }
        }
    }

    let sections: [Section]
}

extension CatalogueReader {
    /// The published Chef Level rows, joined with the proficiency tiers. Same table and result as `get_chef_level_requirements`.
    public func chefProgress(level: Int, displayLanguage: String = "eng") async throws -> ChefProgress {
        guard level > 0 else { throw Failure.invalidQuery }
        let table = try await read(ChefTable.self, path: "datasets/cooking", route: "cooking", params: [], language: displayLanguage)
        guard let rows = table.sections.first(where: { $0.id == "chef-levels" })?.rows else { throw Failure.unavailable }
        var milestones: [Int: CookingMilestone] = [:]
        for row in rows {
            guard let rank = row.level, rank >= 1 else { continue }
            milestones[rank] = CookingMilestone(level: rank, title: row.title, requirement: row.requirement,
                                                unlocks: row.unlocks,
                                                displayFacts: ["title", "requirement", "unlocks"].compactMap { row.text($0, language: displayLanguage) })
        }
        guard let highest = milestones.keys.max() else { throw Failure.unavailable }
        let tiers = (table.sections.first { $0.id == "proficiency" }?.rows ?? []).map {
            ChefProgress.Tier(level: $0.level, name: $0.name, fromPercent: $0.from, batch: $0.batch,
                              displayName: $0.text("name", language: displayLanguage), displayBatch: $0.text("batch", language: displayLanguage))
        }
        return ChefProgress(reportedLevel: level, current: milestones[level], next: level < .max ? milestones[level + 1] : nil,
                            highestListedLevel: highest,
                            later: milestones.keys.sorted().filter { $0 > level }.compactMap { milestones[$0] },
                            tiers: tiers)
    }
}
