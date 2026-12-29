import Foundation

/// A catch list ranked by the gift evidence available on this device.
public struct CatchGiftOuting: Sendable {
    struct Suggestion: Sendable {
        let catchRow: CatchGuide.Row
        let residents: [GiftFinder.Line]
        let otherNeighbors: [GiftFinder.Line]

        var priority: (Int, Int, Int, Int, Int) {
            let uncertain = catchRow.fit == .unconfirmed ? 1 : 0
            let ranks = [residents, otherNeighbors].enumerated().compactMap { group, lines in
                lines.first.map { (uncertain, CatchGiftOuting.giftPriority($0), group, $0.order.0, $0.order.1) }
            }
            return ranks.min { $0 < $1 } ?? (uncertain, 3, 0, 0, 0)
        }

        func recipientLines(copy: AdviceLanguage, excerpt: Bool = false) -> [String] {
            [("On your planet", residents), ("Public matches · residence unconfirmed", otherNeighbors)].flatMap { title, group -> [String] in
                let shown = excerpt ? group.prefix(1) : group[...]
                return shown.map { line -> String in
                    let reaction = copy.isTool ? line.reaction.rawValue : copy.core("gift reaction: " + line.reaction.rawValue)
                    return ([copy.core(title), line.name, reaction] + line.details(copy: copy) + line.reasons.map { $0.text(copy: copy) })
                        .joined(separator: " · ")
                }
            }
        }
    }

    let catches: CatchGuide.Answer
    let suggestions: [Suggestion]
    let neighborTableAvailable: Bool
    let neighborReference: Date?
    let rosterDate: Date?
    let unmatchedResidents: [String]
    let hasCutoff: Bool
    let sample: Bool
    public let nextOffset: Int?

    /// Fetch whole public tables and join them with private records locally.
    public static func load(_ question: CatchGuide.Question, using reader: CatalogueReader, sample: Bool,
                            planet: GiftFinder.Planet?, limit: Int, offset: Int) async throws -> Self {
        let table = if sample { (rows: try CatchGuide.sampleTable(), notice: "Sample creatures" as String?, date: nil as Date?) }
            else { try await CatchGuide.loadTable(using: reader, language: question.language) }
        var catches = CatchGuide.answer(question, table: table.rows, plan: nil, skipOnesIHave: false,
                                        limit: table.rows.count, offset: 0, notice: table.notice)
        catches.savedReference = table.date
        let card = planet?.card.flatMap { $0.observedAt <= (planet?.now ?? .now) ? $0 : nil }
        var neighbors: [GiftFinder.Neighbor] = []
        var savedAt: Date?
        if !sample && !catches.rows.isEmpty {
            do {
                (neighbors, savedAt) = try await GiftFinder.neighborTable(using: reader, language: question.language)
            } catch {
                try Task.checkCancellation()
            }
        }

        var idsByName: [String: Set<String>] = [:]
        for neighbor in neighbors {
            for name in neighbor.keys { idsByName[name, default: []].insert(neighbor.id) }
        }
        func uniqueID(_ name: String) -> String? {
            let ids = idsByName[ReportedVisit.nameKey(name)]
            return ids?.count == 1 ? ids?.first : nil
        }
        var residents: [String: String] = [:]
        var unmatched: [String] = []
        for name in card?.roster?.names ?? [] {
            if let id = uniqueID(name) { residents[id] = name }
            else { unmatched.append(name) }
        }
        var gifts: [String: GiftRoundTiming] = [:]
        if let planet, let cutoff = planet.giftCutoff {
            for name in Set(planet.plan.giftReports.map(\.name)) {
                guard let id = uniqueID(name) else { continue }
                let timing = planet.plan.giftTiming(for: name, since: cutoff, through: planet.now)
                if gifts[id] != .recorded && timing != .unreported { gifts[id] = timing }
            }
        }
        var seen = Set<String>()
        let named = neighbors.filter { !$0.id.isEmpty && $0.row["name"]?.localized(question.language) != nil && seen.insert($0.id).inserted }
        let publicRows = Dictionary(table.rows.compactMap { row in row["id"]?.string.map { ($0, row) } },
                                    uniquingKeysWith: { first, _ in first })
        let ranked = catches.rows.map { row -> Suggestion in
            let tags = publicRows[row.id].map { GiftFinder.itemTags($0, language: question.language) } ?? []
            var local: [GiftFinder.Line] = []
            var other: [GiftFinder.Line] = []
            for neighbor in named {
                let (reaction, reasons) = neighbor.reaction(to: row.id, tags: tags)
                guard reaction == .loved || reaction == .liked else { continue }
                let resident = residents[neighbor.id]
                let favor = resident.flatMap { card?.roster?.favorLevel(for: $0) }
                let timing = gifts[neighbor.id] ?? (planet?.giftCutoff == nil ? nil : .unreported)
                let line = GiftFinder.Line(name: neighbor.name, reaction: reaction, reasons: reasons,
                                           preferencesPublished: nil, favorLevel: favor, giftToday: timing)
                if resident != nil { local.append(line) } else { other.append(line) }
            }
            return Suggestion(catchRow: row, residents: local.sorted(by: recipientOrder), otherNeighbors: other.sorted(by: recipientOrder))
        }.enumerated().sorted { left, right in
            left.element.priority == right.element.priority ? left.offset < right.offset : left.element.priority < right.element.priority
        }
        let page = Array(ranked.dropFirst(offset).prefix(limit).map(\.element))
        let end = offset + page.count
        return Self(catches: catches, suggestions: page, neighborTableAvailable: !neighbors.isEmpty,
                    neighborReference: savedAt, rosterDate: card?.roster == nil ? nil : card?.observedAt,
                    unmatchedResidents: unmatched, hasCutoff: planet?.giftCutoff != nil, sample: sample,
                    nextOffset: end < ranked.count ? end : nil)
    }

    private static func giftPriority(_ line: GiftFinder.Line) -> Int {
        switch line.giftToday {
        case .recorded?: 2
        case .checkGift?: 1
        case .unreported?, nil: 0
        }
    }

    private static func recipientOrder(_ left: GiftFinder.Line, _ right: GiftFinder.Line) -> Bool {
        (giftPriority(left), left.order.0, left.order.1, left.name) < (giftPriority(right), right.order.0, right.order.1, right.name)
    }

    private func notes(copy: AdviceLanguage) -> [String] {
        var lines = [copy.core("Listed windows are possibilities. Check conditions and access in game.")]
        if !suggestions.isEmpty && !neighborTableAvailable {
            lines.append(copy.core(sample ? "Gift preferences are unavailable for these sample catches." : "Couldn’t open public gift preferences. You can still use the catch windows."))
        } else if neighborTableAvailable {
            if let rosterDate {
                lines.append(copy.core("Residents from the roster saved %@. Other matches are public.", copy.stamp(rosterDate)))
                if !unmatchedResidents.isEmpty {
                    lines.append(copy.core("Roster names the catalogue could not match · %@", copy.names(unmatchedResidents)))
                }
            } else {
                lines.append(copy.core("No saved roster to check. These are public matches, and their residence is unknown."))
            }
            lines.append(copy.core(hasCutoff ? "An unreported gift may already have been given. Check in game before gifting." : "Today’s gifts couldn’t be checked without a game day for this planet."))
            if let neighborReference {
                lines.append(copy.core("Gift guide · Saved reference from %@. Check preferences in game.", copy.stamp(neighborReference)))
            }
        }
        if let season = catches.question.seasonNotice(copy: copy) { lines.append(season) }
        if let notice = catches.notice(copy: copy) { lines.append(notice) }
        if !sample { lines.append("Miracle Parade") }
        return lines
    }

    public func text(copy: AdviceLanguage) -> String {
        let question = catches.question
        var lines = [copy.core("What can I catch and give?"), question.labels(copy: copy).joined(separator: " · "), question.home.note(copy: copy)]
        if suggestions.isEmpty { lines.append(copy.core("No catches on this page")) }
        for suggestion in suggestions {
            let row = suggestion.catchRow
            if copy.isTool {
                lines.append(row.line(currency: GameMoney.name("Dough", language: question.language), copy: copy, names: nil))
            } else {
                let display = catchCardRow(row)
                lines.append(([display.title] + display.details.map(\.text)).joined(separator: " · "))
            }
            let recipients = suggestion.recipientLines(copy: copy)
            lines += recipients.isEmpty && neighborTableAvailable ? [copy.core("No positive gift match is published for this catch.")] : recipients
        }
        if let nextOffset, copy.isTool { lines.append(copy.core("Next offset · %@", nextOffset)) }
        lines += notes(copy: copy)
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    public func card() -> AnswerCard {
        let copy = AdviceLanguage.player
        let rows = suggestions.prefix(3).map { suggestion -> AnswerCard.Row in
            var row = catchCardRow(suggestion.catchRow)
            row.value = nil
            row.mark = suggestion.catchRow.fit == .unconfirmed ? .check : .plain
            row.details += suggestion.recipientLines(copy: copy, excerpt: true).map { .init($0) }
            return row
        }
        var cautions = notes(copy: copy)
        if !rows.isEmpty { cautions.append(copy.core("Excerpt · See the written answer or guide for more.")) }
        return AnswerCard(kind: .catchNow, eyebrow: copy.core("What can I catch and give?"),
                          headline: copy.core(rows.isEmpty ? "No catches on this page" : "Catches for these conditions"),
                          summary: catches.cardConditions, sections: [.init(rows: rows)], cautions: cautions,
                          evidence: [], actions: [.openCatchGuide])
    }

    private func catchCardRow(_ row: CatchGuide.Row) -> AnswerCard.Row {
        var display = catches.catchCardRow(row, names: nil)
        if display.title == row.id { display.title = AdviceLanguage.player.core("Unnamed catch") }
        return display
    }
}
