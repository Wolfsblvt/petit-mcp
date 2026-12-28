import Foundation

extension CatalogueReader {
    /// Compare the full calendar to the game clock. A featured crop gives a reason to compare bids.
    public func greenmarketWeeks(for crops: [String], server: BeforeResetGuide.Server?, language: String = "eng", at now: Date = .now) async throws -> String {
        let calendar = try await read(GameCalendar.self, path: "datasets/calendar", route: "datasets", params: [], language: language)
        let zone = server?.zone ?? TimeZone(secondsFromGMT: 0)!
        let clock = BeforeResetGuide(now: now, server: server, localZone: zone, reportedReset: nil)
        let wallTime = String(clock.local(now).prefix(19)).replacingOccurrences(of: " ", with: "T")
        let weeks = try upcoming(calendar.market, starting: String(wallTime.prefix(10))).filter { $0.end >= wallTime }
        let basis = server.map { "\($0.displayName) game time" } ?? "Compared with UTC. Check the game clock near a changeover."
        var lines = ["Greenmarket · Featured weeks · \(basis)"]
        var grades: [CropGrade] = []
        if crops.contains(where: { $0.allSatisfy(\.isNumber) || $0.hasPrefix("crop.") || $0.hasPrefix("forage.") }) {
            grades = (try? await cropGrades()) ?? []
            try Task.checkCancellation()
        }
        var seen = Set<String>()
        for request in crops {
            let crop = grades.first { $0.itemID == request || $0.id == request }?.name ?? request
            guard seen.insert(RecipeGuide.catalogueNameKey(crop)).inserted else { continue }
            let key = RecipeGuide.catalogueNameKey(crop).replacingOccurrences(of: "-", with: " ")
            let base = key.replacingOccurrences(of: #"^(plump|strange|stunted|dreamcrown|[a-z]+ crown) "#,
                                                with: "", options: .regularExpression)
            let names = Set([key, base] + GiftFinder.singularForms(base))
            let matching = calendar.market.flatMap(\.crops).filter { row in
                [row[language], row["eng"]].compactMap { $0 }.contains { names.contains(RecipeGuide.catalogueNameKey($0)) }
            }
            let identities = Set(matching.compactMap { $0["eng"] ?? $0[language] })
            if identities.count > 1 {
                lines.append("Which crop do you mean? " + identities.sorted().joined(separator: ", "))
                continue
            }
            let display = matching.first?[language] ?? matching.first?["eng"] ?? crop
            let listed = weeks.filter { week in
                week.crops.contains { row in identities.contains(row["eng"] ?? row[language] ?? "") }
            }
            guard let first = listed.first else {
                lines.append("\(crop) · No current or upcoming featured week found. Check the crop name and calendar.")
                continue
            }
            lines.append(display)
            let current = first.start <= wallTime
            if current { lines.append("Featured now · through \(first.end)") }
            if let next = listed.dropFirst(current ? 1 : 0).first {
                lines.append("Next featured · \(next.start) to \(next.end)")
            }
        }
        lines.append("A featured week is a good time to compare bids. Prices vary by planet and may be lower than normal. Check the board for your grade.")
        lines.append("Miracle Parade · https://miracleparade.com/calendar · https://miracleparade.com/guides/how-to-grow-dreamcrown-crops")
        return lines.joined(separator: "\n")
    }
}
