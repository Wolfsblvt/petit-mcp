import Foundation

extension MoveIn {
    /// Public reads use only a fixed path and a validated language. Even a favorite or a saved
    /// choice is resolved after the whole tables arrive.
    public static func load(using reader: CatalogueReader = .shared, language: String = "eng",
                            readings: [PlanetReading], plan: PlayGoals, galaxy: MoveInGalaxy? = nil,
                            progress: [MoveInProgress] = [], at now: Date = .now) async throws -> MoveIn {
        guard CatalogueReader.languageCodes.contains(language), galaxy?.valid != false,
              progress.allSatisfy({ $0.valid(at: now) }) else { throw CatalogueReader.Failure.invalidQuery }
        let paths = ["neighbor", "datasets/friendship", "datasets/bond-levels", "datasets/shops"]
        let langs = language == "eng" ? "eng" : language + ",eng"
        let (tables, references) = try await NeighborTables.load(paths: paths, langs: langs, reader: reader)
        var sources = references
        let publicRows = tables["neighbor"]?.array ?? []
        let people = publicRows.filter { $0["role"]?.string == "neighbor" }
        let ids = people.compactMap { $0["id"]?.label }
        let complete = !people.isEmpty && ids.count == people.count && Set(ids).count == ids.count &&
            people.allSatisfy { $0["name"]?.label != nil } &&
            publicRows.allSatisfy { ["neighbor", "npc"].contains($0["role"]?.string ?? "") }
        if !complete && tables["neighbor"] != nil { sources.append("Move-in list incomplete. Check names in game.") }

        let roster = PlanetReading.rosterForPlanning(in: readings, at: now)
        let card = roster.card
        var shown = "No saved Card roster. Residency unknown."
        if let card, let list = card.roster {
            let names = list.names.map { list.label(for: $0) }.joined(separator: ", ")
            shown = "Card · \(card.observedAt.ISO8601Format()) · \(names) \(list.coverage)\nNot seen means missing from this display. Check Starcove."
        }
        if let pending = roster.pending { shown += "\nLater Card excluded · " + pending.ISO8601Format() }
        let home = HomeGalaxy(asked: galaxy?.name, plan: plan, readings: readings, at: now)

        let saved = plan.goals.filter { $0.isOpen && $0.moveIn != nil }
        let undated = plan.snowfallReports.filter { $0.hasInvitationFacts && $0.instant == nil }
        let recorded = plan.datedMoveInReports(at: now)
        let facts = NeighborTables(tables: tables, language: language)
        var candidates: [Candidate] = []
        var unmatched = undated.map { report in
            report.neighbor + " · " + report.evidence.joined(separator: " · ") +
                " · Observation time unknown. Check when you saw this before using it for Snowfall."
        }
        var reports = recorded + progress
        if complete {
            for row in people {
                guard let id = row["id"]?.label, let english = row["name"]?.label else { continue }
                let name = row["name"]?.localized(language) ?? english
                let aliases = NeighborBonds.aliases(row["name"])
                    .union([id, english, name, row["slug"]?.label].compactMap { $0 }.map(RecipeGuide.catalogueNameKey))
                let matches = progress.filter { aliases.contains(RecipeGuide.catalogueNameKey($0.neighbor)) }
                guard matches.count <= 1 else { throw CatalogueReader.Failure.invalidQuery }
                let history = recorded.filter { aliases.contains(RecipeGuide.catalogueNameKey($0.neighbor)) }
                let current = (history + matches).filter { $0.encounters != nil }.max { $0.observedAt < $1.observedAt }
                let bond = plan.bondReading(for: aliases, supplied: matches, now: now)
                reports.removeAll { aliases.contains(RecipeGuide.catalogueNameKey($0.neighbor)) }
                let visited = plan.visits.filter { aliases.contains(RecipeGuide.catalogueNameKey($0.name)) && $0.reportedAt <= now }
                    .map(\.reportedAt).max()
                let seen = card?.roster?.names.first { aliases.contains(RecipeGuide.catalogueNameKey($0)) }
                let residence = seen.map { "Seen on Card · " + (card?.roster?.label(for: $0) ?? $0) }
                    ?? (card == nil ? "Residency unknown" : "Not seen on this Card")
                let season = seasonalCheck(english, reports: history + matches, now: now)
                let starter = ["Yunguo": "Either galaxy", "Isaki": "Hexia", "Msafiri": "Taffeh"][english]
                candidates.append(Candidate(id: id, name: name, english: english, aliases: aliases,
                    galaxy: row.field("galaxy")?.label?.capitalized, starter: starter,
                    meeting: row.field("unlock")?.localized(language),
                    letter: row.field("unlock")?.label?.contains("PuffPost") == true,
                    benefits: facts.benefits(row, id: id), house: facts.house(row, id: id),
                    memos: facts.memos(id: id, level: bond?.level), seen: seen != nil, residence: residence,
                    visit: visited, progress: current, bond: bond, seasonal: season?.text, seasonalBlocked: season?.blocked ?? false,
                    goal: saved.first { $0.moveIn?.id == id }))
            }
        }
        for goal in saved where !candidates.contains(where: { $0.goal?.id == goal.id }) {
            guard let wish = goal.moveIn else { continue }
            let seen = card?.roster?.names.contains { RecipeGuide.catalogueNameKey($0) == RecipeGuide.catalogueNameKey(wish.name) } == true
            let status = seen ? "Seen on Card. Check residency in Starcove." :
                (card == nil ? "Residency unknown." : "Not seen on this Card.")
            unmatched.append("Saved goal · \(wish.name) · \(wish.savedAt.ISO8601Format()) · " + status)
            if !seen && !reports.contains(where: { RecipeGuide.catalogueNameKey($0.neighbor) == RecipeGuide.catalogueNameKey(wish.name) }) {
                unmatched.append("Check Bond in Starcove. The usual invitation needs Bond 3.")
            }
        }
        for report in reports {
            unmatched.append("\(report.neighbor) · \(report.evidence) · Check the name in game. " + report.next)
            if let seasonal = seasonalCheck(report.neighbor, reports: [report], now: now) {
                unmatched.append(seasonal.text)
            }
        }
        var bondNames = Set<String>()
        for report in plan.bondReports where !candidates.contains(where: { $0.matches(report.neighbor) }) {
            guard bondNames.insert(RecipeGuide.catalogueNameKey(report.neighbor)).inserted,
                  let bond = plan.bondReading(for: [report.neighbor], now: now) else { continue }
            unmatched.append("\(report.neighbor) · \(bond.report) · No matching move-in route in the public list.")
        }
        for visit in plan.visits where visit.reportedAt <= now && !candidates.contains(where: { $0.matches(visit.name) }) {
            unmatched.append("Visit · \(visit.name) · \(visit.reportedAt.ISO8601Format())")
        }
        var maps = [home.note]
        if let other = home.other {
            let away = candidates.filter { !$0.seen && $0.galaxy == other.title }.map(\.name)
            if let line = home.elsewhere(away) { maps.append(line) }
            candidates = candidates.filter { $0.galaxy != other.title } + candidates.filter { $0.galaxy == other.title }
        }
        return MoveIn(candidates: candidates, roster: shown, galaxy: maps.joined(separator: "\n"),
                      sources: sources.joined(separator: "\n"), unmatched: unmatched, map: home.region?.title)
    }

    private static func seasonalCheck(_ name: String, reports: [MoveInProgress], now: Date) -> (text: String, blocked: Bool)? {
        guard Snowfall.neighbors.contains(name) else { return nil }
        let season = reports.filter { (Snowfall.start..<Snowfall.end).contains($0.observedAt) && $0.observedAt <= now }
        let eligible = season.first { ($0.bond ?? 0) >= 2 && ($0.encounters ?? 0) >= 2 }
        let reading = eligible ?? season.max { $0.observedAt < $1.observedAt }
        let action = Snowfall.invitation(name, encounters: reading?.encounters, bond: reading?.bond,
                                         observedAt: reading?.observedAt, at: now)
        let evidence = reading.map { " · " + $0.evidence } ?? ""
        return ("Snowfall · Hexia H84 · \(Snowfall.requirements) Deadline \(Snowfall.end.ISO8601Format())\(evidence)\n" +
                action + "\n" + Snowfall.notice.absoluteString, eligible == nil)
    }
}

extension PlayGoals {
    /// Keep encounter-only readings available for invitations and dated Bond readings for both guides.
    func datedMoveInReports(at now: Date) -> [MoveInProgress] {
        let moveIn = (moveInReports ?? []).filter { $0.observedAt <= now }.map { report in
            guard report.bond == nil, report.encounters != nil else { return report }
            let key = RecipeGuide.catalogueNameKey(report.neighbor)
            let levels = Set(bondReports.filter {
                $0.instant == report.observedAt && RecipeGuide.catalogueNameKey($0.neighbor) == key
            }.map(\.bondLevel))
            return MoveInProgress(neighbor: report.neighbor, bond: levels.count == 1 ? levels.first : nil,
                                  encounters: report.encounters, observedAt: report.observedAt)
        }
        return moveIn + snowfallReports.compactMap { report -> MoveInProgress? in
            guard report.hasInvitationFacts, let instant = report.instant, instant <= now else { return nil }
            return MoveInProgress(neighbor: report.neighbor, bond: report.bondLevel,
                                  encounters: report.starseaEncounters, observedAt: instant)
        }
    }
}

/// Join by the catalogue's Neighbor reference, never by a gift, house or player name.
struct NeighborTables {
    static func load(paths: [String], langs: String, reader: CatalogueReader) async throws -> ([String: CatalogueValue], [String]) {
        var tables: [String: CatalogueValue] = [:]
        var sources: [String] = []
        for path in paths {
            let url = URL(string: "https://api.miracleparade.com/v1/\(path)?langs=\(langs)")!
            do {
                let (table, cached) = try await reader.guide(CatalogueValue.self, from: url,
                                                             route: path == "neighbor" ? "neighbor-list" : "datasets")
                guard path == "neighbor" ? table.array != nil : table["sections"]?.array != nil else {
                    throw CatalogueReader.Failure.unavailable
                }
                tables[path] = table
                let stamp = cached.map { "Saved reference · " + $0.ISO8601Format() } ?? "Public reference"
                sources.append("\(stamp) · \(url.absoluteString)")
            } catch {
                try Task.checkCancellation()
                sources.append("Unavailable · " + url.absoluteString)
            }
        }
        return (tables, sources)
    }

    let tables: [String: CatalogueValue]
    let language: String

    func section(_ table: String, _ name: String) -> [CatalogueValue] {
        let sections = tables["datasets/" + table]?["sections"]?.array ?? []
        return sections.first { $0["id"]?.label == name }?["rows"]?.array ?? []
    }

    func rows(_ table: String, _ section: String, id: String) -> [CatalogueValue] {
        self.section(table, section).filter { row in row["neighbor"]?.array?.contains { $0["ref"]?.label == id } == true }
    }

    func benefits(_ person: CatalogueValue, id: String) -> [String] {
        var lines = person.facts(["Voyage skills"], language: language).map { "Voyage · " + $0 }
        for row in rows("friendship", "perks", id: id) {
            let words = [row["perk"]?.localized(language), row["effect"]?.localized(language)].compactMap { $0 }
            guard !words.isEmpty else { continue }
            let level = row["level"]?.whole.map { "Bond \($0) · " } ?? ""
            lines.append(level + words.joined(separator: " · "))
        }
        for gift in rows("bond-levels", "bff-gifts", id: id) {
            for kind in ["outfit", "recipe"] {
                if let title = gift[kind]?.array?.first?["name"]?.localized(language) {
                    lines.append("BFF \(kind) · \(title)")
                }
            }
        }
        return lines
    }

    func memos(id: String, level: Int?) -> [String] {
        rows("bond-levels", "bond-memos", id: id).compactMap { row in
            guard let target = row["level"]?.whole, target > (level ?? 0), target <= 3,
                  let memo = row["memo"]?.localized(language) else { return nil }
            return "Bond \(target) Memo · \(memo)"
        }
    }

    func house(_ person: CatalogueValue, id: String) -> [String] {
        let request = person.field("houseRequest")
        var lines: [String] = []
        if let prepare = request?["category"]?["prepare"]?.localized(language) { lines.append("Prepare · " + prepare) }
        if let quest = request?["questName"]?.localized(language) { lines.append("House quest · " + quest) }
        if let note = request?["note"]?.localized(language) { lines.append(note) }
        if request?["confidence"]?.label == "conflict" { lines.append("Conflicting house reports. Check in game.") }
        if let item = request?["buy"]?["entity"]?["id"]?.label, let shops = tables["datasets/shops"],
           let offer = ShopListing.read(shops, language: language).first(where: {
               $0.id == item && $0.shelf.hasPrefix("glenn-") && !$0.price.temporary
           }) {
            lines.append("Decoration example · " + offer.line)
        }
        for row in rows("friendship", "co-build", id: id) {
            let cost = (row["cost"]?.array ?? []).compactMap { item -> String? in
                guard let qty = item["qty"]?.whole, qty > 0, let name = item["name"]?.localized(language) else { return nil }
                return "\(qty) × \(name)"
            }
            let step = row["step"]?.whole.map { "Step \($0)" }
            let action = [step, row["action"]?.localized(language)].compactMap { $0 }.joined(separator: " · ")
            lines.append("Co-build · \(action) · " + (cost.isEmpty ? "Cost unknown" : cost.joined(separator: ", ")))
        }
        return lines
    }
}
