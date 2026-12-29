import Foundation

/// One public calendar, evaluated at the same game time for every crop in a comparison.
struct GreenmarketSchedule: Sendable {
    typealias Week = CatalogueReader.GameCalendar.Window
    let allCrops: [[String: String]]
    let weeks: [Week]
    let wallTime, basis: String
    let savedAt: Date?

    struct Feature {
        let currentEnd: String?
        let next: Week?

        var lines: [String] {
            var result: [String] = []
            if let currentEnd { result.append("Featured now · through \(currentEnd)") }
            if let next { result.append("Next featured · \(next.start) to \(next.end)") }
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
        let basis = server.map { "\($0.displayName) game time" } ?? "Compared with UTC, so check the game clock near a changeover"
        return GreenmarketSchedule(allCrops: calendar.market.flatMap(\.crops), weeks: weeks, wallTime: wallTime, basis: basis, savedAt: savedAt)
    }

    /// Compare the full calendar to the game clock. A featured crop gives a reason to compare bids.
    public func greenmarketWeeks(for crops: [String], server: BeforeResetGuide.Server?, language: String = "eng", at now: Date = .now) async throws -> String {
        let schedule = try await marketSchedule(server: server, language: language, at: now)
        var lines = ["Greenmarket · Featured weeks · \(schedule.basis)"]
        var grades: [CropGrade] = []
        if crops.contains(where: { $0.allSatisfy(\.isNumber) || $0.hasPrefix("crop.") || $0.hasPrefix("forage.") }) {
            grades = (try? await cropGrades()) ?? []
            try Task.checkCancellation()
        }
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
                lines.append("Which crop do you mean? " + identities.sorted().joined(separator: ", "))
                continue
            }
            let display = matching.first?[language] ?? matching.first?["eng"] ?? crop
            let feature = schedule.feature { row in
                identities.contains(row["eng"] ?? row[language] ?? "")
            }
            guard !feature.lines.isEmpty else {
                lines.append("\(crop) · No current or upcoming featured week found. Check the crop name and calendar.")
                continue
            }
            lines.append(display)
            lines += feature.lines
        }
        lines.append("A featured week is a good time to compare bids. Prices vary by planet and may be lower than normal. Check the board for your grade.")
        lines.append(BeforeResetGuide.priceChanges(server: server, at: now))
        lines.append(GreenmarketSchedule.source)
        return lines.joined(separator: "\n")
    }
}
