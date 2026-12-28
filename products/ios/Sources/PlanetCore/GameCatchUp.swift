import Foundation

extension CatalogueReader {
    /// Read the same public pages for every visit. The comparison dates never enter a request.
    public func gameCatchUp(since: String?, today: String, language: String, at now: Date) async throws -> String {
        guard let day = NeighborGuide.BirthdayCalendar.gameDate(today),
              let week = Calendar(identifier: .gregorian).date(byAdding: .day, value: 7, to: day),
              since.map({ $0 <= today }) ?? true else { throw Failure.invalidQuery }

        async let announcements = recentNews(limit: Self.searchLimit, language: language)
        async let events = eventWindows(language: language)
        async let codes = RedeemCodes.load(using: self)

        var sections = ["Game · Miracle Parade · \(since ?? "Recent") to \(today)"]
        var first: String?
        var notice: String?
        var codeToTry: String?
        do {
            let table = try await codes
            let entries = table.entries(at: now)
            if let entry = entries.first { codeToTry = "Try \(entry.code) in game if unused." }
            if let urgent = entries.filter({ $0.expiry != nil }).min(by: {
                ($0.expiry ?? .distantFuture) < ($1.expiry ?? .distantFuture)
            }), let expiry = urgent.expiry, expiry.timeIntervalSince(now) <= 86400 {
                first = "Check \(urgent.code) before \(expiry.ISO8601Format())."
            }
            let cache = table.cachedAt.map { " · cached \($0.ISO8601Format())" } ?? ""
            let lines = entries.map { entry in
                let deadline = entry.expiry?.ISO8601Format() ?? entry.deadlineLabel
                return "\(entry.code) · \(entry.status.title) · \(deadline)"
            }
            sections.append("Codes to try" + cache + " · " + (lines.isEmpty ? "None listed" : lines.joined(separator: "\n")))
        } catch {
            try Task.checkCancellation()
            sections.append("Codes unavailable.")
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
                first = "Check \(event.title(in: language)) in the Event Center for remaining rewards."
            }
            let groups = [("Ending within seven game days", ending), ("Running", running),
                          ("Check in game", open), ("Ended since your visit", ended)]
            for (label, group) in groups where !group.isEmpty {
                let lines = group.map { event in
                    "\(event.title(in: language)) · \(event.end ?? event.endingLabel)"
                }
                sections.append(label + "\n" + lines.joined(separator: "\n"))
            }
            if groups.allSatisfy({ $0.1.isEmpty }) { sections.append("No matching events listed.") }
        } catch {
            try Task.checkCancellation()
            sections.append("Events unavailable.")
        }

        do {
            let page = try await announcements
            let rows = page.filter { $0.date <= today && $0.date >= (since ?? "") }
            if let latest = rows.first { notice = "Read \(latest.headline(in: language))." }
            let lines = rows.map { "\($0.date) · \($0.headline(in: language)) · \($0.officialURL?.absoluteString ?? "")" }
            let coverage = page.count == Self.searchLimit ? " · latest 20 only, older notices may be missing" : ""
            sections.append("Official notices" + coverage + "\n" + (lines.isEmpty ? "None listed" : lines.joined(separator: "\n")))
        } catch {
            try Task.checkCancellation()
            sections.append("Notices unavailable.")
        }
        let action = first ?? codeToTry ?? notice ?? "Check the Event Center and mail for deadlines and rewards."
        sections.insert("First check · " + action, at: 0)
        sections.append("Check today’s cutoffs, eligibility and prior claims in game.")
        return sections.joined(separator: "\n")
    }
}
