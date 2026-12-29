import Foundation

/// A temporary report can qualify a saved mark without changing the player's journal.
public struct GalleryProgress: Sendable {
    public struct Observation: Sendable {
        public let label: String
        public let mark: MuseumDonation.Mark
        public let date: Date?

        public init(label: String, mark: MuseumDonation.Mark, date: Date?) {
            self.label = label
            self.mark = mark
            self.date = date
        }
    }

    private struct Counts {
        var donated = 0, missing = 0, conflicting = 0
        var unknown: [String] = []

        mutating func add(_ name: String, marks: Set<MuseumDonation.Mark>) {
            if marks.isEmpty { unknown.append(name) }
            else if marks.count > 1 { conflicting += 1 }
            else if marks.contains(.donated) { donated += 1 }
            else { missing += 1 }
        }

        func line(_ label: String, copy: AdviceLanguage) -> String {
            let total = donated + missing + conflicting + unknown.count
            return copy.core("%@ · %@ published · %@ donated · %@ not donated · %@ unmarked (unknown) · %@ conflicting", label, total, donated, missing, unknown.count, conflicting)
        }
    }

    public let lines: [String]
    public let targets: [CreatureGuide.Creature]

    public init(directory: CreatureGuide.Directory, saved: [MuseumDonation], reports: [Observation],
                language: String, nameUnmarked: Bool, copy: AdviceLanguage = .tool) {
        let creatures = Dictionary(directory.creatures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var observations: [String: [Observation]] = [:]
        for row in saved {
            observations[row.id, default: []].append(.init(label: row.name, mark: row.mark, date: row.instant))
        }
        var details: [String] = []
        for report in reports {
            let key = RecipeGuide.catalogueNameKey(report.label)
            let matches = creatures.values.filter {
                RecipeGuide.catalogueNameKey($0.galleryName(language)) == key || RecipeGuide.catalogueNameKey($0.english) == key
            }
            guard let creature = creatures[report.label] ?? (matches.count == 1 ? matches.first : nil) else {
                let choices = matches.map { "\($0.galleryName(language)) [\($0.id)]" }.sorted()
                details.append(choices.isEmpty ? copy.core("Unresolved mark · %@", report.label) :
                               copy.core("Which creature is “%@”? %@", report.label, copy.names(choices)))
                continue
            }
            observations[creature.id, default: []].append(report)
        }
        var halls: [String: Counts] = [:]
        var exhibits: [String: Counts] = [:]
        var pending: [CreatureGuide.Creature] = []
        var withoutExhibit = 0
        for creature in creatures.values.sorted(by: { $0.id < $1.id }) {
            let rows = observations[creature.id] ?? []
            let latest = rows.compactMap(\.date).max()
            let marks = Set(rows.filter { $0.date == nil || $0.date == latest }.map(\.mark))
            let name = creature.galleryName(language)
            if let exhibit = creature.exhibit(language), !exhibit.isEmpty {
                let hall = exhibit.components(separatedBy: " · ")[0]
                halls[hall, default: Counts()].add(name, marks: marks)
                exhibits[exhibit, default: Counts()].add(name, marks: marks)
            } else { withoutExhibit += 1 }
            if marks.count > 1 {
                details.append(copy.core("%@ · Conflicting marks. Check in game.", name))
            } else if marks.contains(.notDonated) {
                pending.append(creature)
                if !reports.isEmpty { details.append(copy.core("%@ · Marked not donated.", name)) }
            }
        }
        var summary = [copy.core("Gallery progress · Unmarked creatures are unknown. Only explicit not donated marks are targets.")]
        if !halls.isEmpty { summary.append(copy.core("Halls")) }
        for key in halls.keys.sorted() { summary.append(halls[key]!.line(key, copy: copy)) }
        if !exhibits.isEmpty { summary.append(copy.core("Exhibits")) }
        for key in exhibits.keys.sorted() {
            let counts = exhibits[key]!
            summary.append(counts.line(key, copy: copy))
            if nameUnmarked && !counts.unknown.isEmpty {
                summary.append(copy.core("Unmarked · %@", copy.names(counts.unknown.sorted())))
            }
        }
        if withoutExhibit > 0 { summary.append(copy.coreCount("%1$lld directory entries have no published exhibit.", withoutExhibit)) }
        lines = summary + details
        targets = pending
    }
}
