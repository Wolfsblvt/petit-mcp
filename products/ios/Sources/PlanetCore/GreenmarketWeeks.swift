import Foundation

/// One public calendar, evaluated at the same game time for every crop in a comparison.
struct GreenmarketSchedule: Sendable {
    typealias Week = CatalogueReader.GameCalendar.Window
    let allCrops: [[String: String]]
    let weeks: [Week]
    let wallTime: String
    let server: BeforeResetGuide.Server?
    let savedAt: Date?

    func basis(copy: AdviceLanguage) -> String {
        server.map { copy.core("%@ game time", $0.title(copy: copy)) }
            ?? copy.core("Compared with UTC, so check the game clock near a changeover")
    }

    struct Feature {
        let currentEnd: String?
        let next: Week?

        func lines(copy: AdviceLanguage) -> [String] {
            var result: [String] = []
            if let currentEnd { result.append(copy.core("Featured now · through %@", copy.publishedTime(currentEnd))) }
            if let next { result.append(copy.core("Next featured · %@ to %@", copy.publishedTime(next.start), copy.publishedTime(next.end))) }
            return result
        }
    }

    static func keys(for crop: String) -> Set<String> {
        let key = RecipeGuide.catalogueNameKey(crop).replacingOccurrences(of: "-", with: " ")
        let base = key.replacingOccurrences(of: #"^(plump|strange|stunted|dreamcrown|[a-z]+ crown) "#,
                                            with: "", options: .regularExpression)
        return Set([key, base] + GiftFinder.singularForms(base))
    }

    func feature(for matches: ([String: String]) -> Bool) -> Feature {
        let listed = weeks.filter { $0.crops.contains(where: matches) }
        let current = listed.first.flatMap { $0.start <= wallTime ? $0 : nil }
        return Feature(currentEnd: current?.end, next: listed.dropFirst(current == nil ? 0 : 1).first)
    }

    static let source = "Miracle Parade · https://miracleparade.com/calendar · https://miracleparade.com/guides/how-to-grow-dreamcrown-crops"
}

extension CatalogueReader {
    private struct MarketCalendar: Decodable, Sendable {
        let market: [GameCalendar.Window]
    }

    func marketSchedule(server: BeforeResetGuide.Server?, language: String, at now: Date) async throws -> GreenmarketSchedule {
        let (calendar, savedAt) = try await wholeTable(MarketCalendar.self, path: "datasets/calendar", route: "datasets", language: language)
        let zone = server?.zone ?? TimeZone(secondsFromGMT: 0)!
        let clock = BeforeResetGuide(now: now, server: server, localZone: zone, reportedReset: nil)
        let wallTime = String(clock.local(now).prefix(19)).replacingOccurrences(of: " ", with: "T")
        let weeks = try upcoming(calendar.market, starting: String(wallTime.prefix(10))).filter { $0.end >= wallTime }
        return GreenmarketSchedule(allCrops: calendar.market.flatMap(\.crops), weeks: weeks, wallTime: wallTime, server: server, savedAt: savedAt)
    }

    /// Compare the full calendar to the game clock. A featured crop gives a reason to compare bids.
    public func greenmarketWeeks(for crops: [String], server: BeforeResetGuide.Server?, language: String = "eng", at now: Date = .now) async throws -> String {
        try await greenmarketWeekReport(for: crops, server: server, language: language, at: now, showPlayer: false).text
    }

    public func greenmarketWeekReport(for crops: [String], server: BeforeResetGuide.Server?,
                                      language: String, at now: Date = .now, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        let schedule = try await marketSchedule(server: server, language: language, at: now)
        var grades: [CropGrade] = []
        if crops.contains(where: { $0.allSatisfy(\.isNumber) || $0.hasPrefix("crop.") || $0.hasPrefix("forage.") }) {
            grades = (try? await cropGrades()) ?? []
            try Task.checkCancellation()
        }
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            var lines = [copy.core("Greenmarket · Featured weeks · %@", schedule.basis(copy: copy))]
            var seen = Set<String>()
            for request in crops {
                let crop = grades.first { $0.itemID == request || $0.id == request }?.name ?? request
                guard seen.insert(RecipeGuide.catalogueNameKey(crop)).inserted else { continue }
                let names = GreenmarketSchedule.keys(for: crop)
                let matching = schedule.allCrops.filter { row in
                    [row[language], row["eng"]].compactMap { $0 }.contains { names.contains(RecipeGuide.catalogueNameKey($0)) }
                }
                let identities = Set(matching.compactMap { $0["eng"] ?? $0[language] })
                if identities.count > 1 {
                    lines.append(copy.core("Which crop do you mean? %@", copy.names(identities.sorted())))
                    continue
                }
                let display = matching.first?[language] ?? matching.first?["eng"] ?? crop
                let feature = schedule.feature { row in
                    identities.contains(row["eng"] ?? row[language] ?? "")
                }
                let featured = feature.lines(copy: copy)
                guard !featured.isEmpty else {
                    lines.append(copy.core("%@ · No current or upcoming featured week found. Check the crop name and calendar.", crop))
                    continue
                }
                lines.append(display)
                lines += featured
            }
            lines.append(copy.core("A featured week is a good time to compare bids. Prices vary by planet and may be lower than normal. Check the board for your grade."))
            lines.append(BeforeResetGuide.priceChanges(server: server, at: now, copy: copy))
            lines.append(GreenmarketSchedule.source)
            return lines.joined(separator: "\n")
        }
    }
}
