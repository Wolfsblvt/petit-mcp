import Foundation

extension CatalogueReader {
    /// Fetch whole tables. Only the game language selects a public response. Join the player's
    /// reports to the results here, without changing their journal or treating an omission as zero.
    public func compareCropsToPlant(language: String = "eng", server: BeforeResetGuide.Server? = nil,
                                    seedCounts: [String: Int] = [:], planted: [String] = [], at now: Date = .now) async throws -> String {
        let table = try await CropTable.load(using: self, language: language)
        let schedule: GreenmarketSchedule?
        do {
            let calendar = try await marketSchedule(server: server, language: language, at: now)
            schedule = calendar.allCrops.isEmpty ? nil : calendar
        } catch {
            try Task.checkCancellation()
            schedule = nil
        }
        return try table.plantingComparison(language: language, schedule: schedule, seedCounts: seedCounts, planted: planted)
    }
}

extension CropTable {
    private struct Choice {
        let name, english: String
        let seed: Section.Row
        let regular, dreamcrown: Section.Row?
        let feature: GreenmarketSchedule.Feature?

        var sortKey: (Int, String, String) {
            // The server breaks price ties by days away, so two starts on the same day tie.
            let day = feature?.next.map { String($0.start.prefix(10)) } ?? "~"
            return (regular?.sell?.value ?? 0, day, name)
        }

        func matches(_ word: String) -> Bool {
            let key = RecipeGuide.catalogueNameKey(word)
            return [name, english].map(RecipeGuide.catalogueNameKey).contains(key)
        }

        func line(currency: String, reports: [String]) -> String {
            func price(_ value: Int?) -> String { value.map { "\($0) \(currency)" } ?? "unlisted" }
            let label = name == english ? name : "\(name) (\(english))"
            var facts = [label, "Seed \(price(seed.seed_price?.value))"]
            if let limit = seed.limit?.value { facts.append("listed limit \(limit)") }
            facts.append("Seedling stages " + (seed.stages?.value.map(String.init) ?? "unknown"))
            facts.append("Regular \(price(regular?.sell?.value))")
            if let low = regular?.market_low?.value, let high = regular?.market_high?.value, low <= high {
                facts.append("Greenmarket \(low)–\(high) \(currency)")
            } else {
                if let low = regular?.market_low?.value { facts.append("Greenmarket low \(price(low))") }
                if let high = regular?.market_high?.value { facts.append("Greenmarket high \(price(high))") }
            }
            facts.append("Dreamcrown \(price(dreamcrown?.sell?.value))")
            if let feature {
                facts += feature.lines
                if feature.next == nil { facts.append("No next featured week listed") }
            }
            return (facts + reports).joined(separator: " · ")
        }
    }

    func plantingComparison(language: String, schedule: GreenmarketSchedule?, seedCounts: [String: Int],
                            planted: [String]) throws -> String {
        let choices: [Choice] = seeds.compactMap { seed in
            guard let names = seed.crop, let english = names["eng"], !english.isEmpty else { return nil }
            let name = names[language].flatMap { $0.isEmpty ? nil : $0 } ?? english
            let grades = sections.first { $0.id != "crops" && $0.title?["eng"] == english }?.rows ?? []
            let keys = GreenmarketSchedule.keys(for: english)
            let feature = schedule?.feature { row in
                row.values.contains { keys.contains(RecipeGuide.catalogueNameKey($0)) }
            }
            return Choice(name: name, english: english, seed: seed,
                          regular: grades.first { $0.grade?["eng"]?.lowercased() == "regular" },
                          dreamcrown: grades.first { $0.grade?["eng"]?.lowercased() == "dreamcrown" }, feature: feature)
        }.sorted { left, right in
            let a = left.sortKey, b = right.sortKey
            return a.0 != b.0 ? a.0 > b.0 : (a.1, a.2) < (b.1, b.2)
        }
        guard !choices.isEmpty else { throw CatalogueReader.Failure.unavailable }
        let currency = GameMoney.name("Dough", language: language)
        var lines = [
            "What to plant · \(choices.count) crops · Miracle Parade",
            "Water each seedling stage or the crop comes out Stunted. Fewer stages mean fewer waterings. No public source gives growing hours, so a daily visit may miss a stage. A ripe crop stays in the field until it is harvested, so being away costs nothing after the last watering. You can’t calculate profit per day. Check the plot timer in game before counting on a featured week.",
            "Published prices per seed and per harvested crop. Highest regular price first, then soonest next featured day. Greenmarket ranges are for Regular crops."
        ]
        if let schedule {
            lines.append("Greenmarket · \(schedule.basis). A featured week is a chance to compare bids. Prices vary by planet and may be lower than normal. Glenn’s shop won’t buy a crop the Greenmarket is buying today. Check other grades on the board.")
        } else {
            lines.append("Greenmarket calendar unavailable. Check featured weeks in game.")
        }
        var reports: [Int: [String]] = [:]
        func include(_ word: String, as report: String) {
            let matches = choices.indices.filter { choices[$0].matches(word) }
            if matches.count == 1, let index = matches.first {
                reports[index, default: []].append(report)
            } else {
                lines.append("Check the crop name for \(word) · \(report) · \(matches.isEmpty ? "no match" : "ambiguous")")
            }
        }
        for (word, count) in seedCounts.sorted(by: { $0.key < $1.key }) {
            include(word, as: "You counted \(count) seeds")
        }
        for word in planted { include(word, as: "You reported planting this") }
        for (index, choice) in choices.enumerated() {
            lines.append(choice.line(currency: currency, reports: reports[index] ?? []))
        }
        lines.append("Miracle Parade · https://miracleparade.com/data/crop-grades")
        if schedule != nil { lines.append(GreenmarketSchedule.source) }
        return lines.joined(separator: "\n")
    }
}
