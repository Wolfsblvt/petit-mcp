import Foundation

extension CatalogueReader {
    /// Read the same public pages for every visit. The comparison dates never enter a request.
    public func gameCatchUp(since: String?, today: String, language: String, at now: Date) async throws -> String {
        try await gameCatchUpAnswer(since: since, today: today, language: language, at: now).text
    }

    /// Build both versions from the same public tables and visit boundaries.
    public func gameCatchUpAnswer(since: String?, today: String, language: String, at now: Date,
                                  passage: PlayerPassage? = nil) async throws -> (text: String, display: String?) {
        guard let day = NeighborGuide.BirthdayCalendar.gameDate(today),
              let week = Calendar(identifier: .gregorian).date(byAdding: .day, value: 7, to: day),
              since.map({ $0 <= today }) ?? true else { throw Failure.invalidQuery }

        async let announcements = recentNews(limit: Self.searchLimit, language: language)
        async let events = eventWindows(language: language)
        async let codes = RedeemCodes.load(using: self)

        typealias Line = (AdviceLanguage) -> String
        var sections: [Line] = [{ copy in
            copy.core("Game · Miracle Parade · %@ to %@", since ?? copy.core("Recent"), today)
        }]
        var first: Line?
        var notice: Line?
        var codeToTry: Line?
        do {
            let table = try await codes
            let entries = table.entries(at: now)
            if let entry = entries.first { codeToTry = { $0.core("Try %@ in game if unused.", entry.code) } }
            if let urgent = entries.filter({ $0.expiry != nil }).min(by: {
                ($0.expiry ?? .distantFuture) < ($1.expiry ?? .distantFuture)
            }), let expiry = urgent.expiry, expiry.timeIntervalSince(now) <= 86400 {
                first = { $0.core("Check %@ before %@.", urgent.code, $0.stamp(expiry)) }
            }
            sections.append { copy in
                let cache = table.cachedAt.map { copy.core(" · cached %@", copy.stamp($0)) } ?? ""
                let lines = entries.map { entry in
                    let deadline = entry.expiry.map { copy.stamp($0) } ?? entry.deadlineLabel(copy: copy)
                    return "\(entry.code) · \(entry.status.title(copy: copy)) · \(deadline)"
                }
                return copy.core("Codes to try") + cache + " · " + (lines.isEmpty ? copy.core("None listed") : lines.joined(separator: "\n"))
            }
        } catch {
            try Task.checkCancellation()
            sections.append { $0.core("Codes unavailable.") }
        }

        do {
            let rows = try await events
            var ended: [EventWindow] = []
            var ending: [EventWindow] = []
            var running: [EventWindow] = []
            var open: [EventWindow] = []
            for (event, _, last) in rows {
                let start = String(event.start.prefix(10))
                guard start <= today else { continue }
                if start == today, let time = PlanetReading.instant(event.start), time > now { continue }
                guard let end = event.end else {
                    open.append(event)
                    continue
                }
                let date = String(end.prefix(10))
                if date < today || (date == today && PlanetReading.instant(end).map { $0 <= now } == true) {
                    if let since, date >= since { ended.append(event) }
                } else if let last, last < week {
                    ending.append(event)
                } else {
                    running.append(event)
                }
            }
            ended.sort { ($0.end ?? "") > ($1.end ?? "") }
            ending.sort { ($0.end ?? "") < ($1.end ?? "") }
            running.sort { ($0.end ?? "") < ($1.end ?? "") }
            if first == nil, let event = ending.first ?? running.first ?? open.first {
                first = { $0.core("Check %@ in the Event Center for remaining rewards.", event.title(in: language)) }
            }
            let groups = [("Ending within seven game days", ending), ("Running", running),
                          ("Check in game", open), ("Ended since your visit", ended)]
            for (label, group) in groups where !group.isEmpty {
                sections.append { copy in
                    let lines = group.map { event in
                        "\(event.title(in: language)) · \(event.end ?? copy.core(event.endingLabel))"
                    }
                    return copy.core(label) + "\n" + lines.joined(separator: "\n")
                }
            }
            if groups.allSatisfy({ $0.1.isEmpty }) { sections.append { $0.core("No matching events listed.") } }
        } catch {
            try Task.checkCancellation()
            sections.append { $0.core("Events unavailable.") }
        }

        do {
            let page = try await announcements
            let rows = page.filter { $0.date <= today && $0.date >= (since ?? "") }
            if let latest = rows.first { notice = { $0.core("Read %@.", latest.headline(in: language)) } }
            let lines = rows.map { "\($0.date) · \($0.headline(in: language)) · \($0.officialURL?.absoluteString ?? "")" }
            sections.append { copy in
                let coverage = page.count == Self.searchLimit ? copy.core(" · latest 20 only, older notices may be missing") : ""
                return copy.core("Official notices") + coverage + "\n" +
                    (lines.isEmpty ? copy.core("None listed") : lines.joined(separator: "\n"))
            }
        } catch {
            try Task.checkCancellation()
            sections.append { $0.core("Notices unavailable.") }
        }
        let action = first ?? codeToTry ?? notice ?? { $0.core("Check the Event Center and mail for deadlines and rewards.") }
        sections.insert({ $0.core("First check · %@", action($0)) }, at: 0)
        sections.append { $0.core("Check today’s cutoffs, eligibility and prior claims in game.") }
        func render(_ copy: AdviceLanguage) -> String { sections.map { $0(copy) }.joined(separator: "\n") }
        return (render(.tool), passage.map { render(.passage($0)) })
    }
}
