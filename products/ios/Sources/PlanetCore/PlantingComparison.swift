import Foundation

extension CatalogueReader {
    /// Fetch whole tables. Only the game language selects a public response. Join the player's
    /// reports to the results here, without changing their journal or treating an omission as zero.
    public func compareCropsToPlant(language: String = "eng", server: BeforeResetGuide.Server? = nil,
                                    seedCounts: [String: Int] = [:], planted: [String] = [], at now: Date = .now) async throws -> String {
        let comparison = try await plantingComparison(language: language, server: server, at: now)
        return comparison.reporting(seedCounts: seedCounts, planted: planted).text
    }

    /// Keep the public comparison on the device while the player checks more stacks or plots.
    public func plantingComparison(language: String = "eng", server: BeforeResetGuide.Server? = nil,
                                   at now: Date = .now) async throws -> PlantingComparison {
        let (table, schedule) = try await plantingTables(language: language, server: server, at: now)
        return try table.plantingComparison(schedule: schedule)
    }

    public func plantingReport(language: String, server: BeforeResetGuide.Server?, seedCounts: [String: Int],
                               planted: [String], at now: Date = .now, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        let (table, schedule) = try await plantingTables(language: language, server: server, at: now)
        let original = try table.plantingComparison(schedule: schedule).reporting(seedCounts: seedCounts, planted: planted)
        let passage = showPlayer ? PlayerPassage.begin() : nil
        let display = try passage.flatMap { passage in
            let copy = AdviceLanguage.passage(passage)
            let report = try table.plantingComparison(schedule: schedule, copy: copy)
                .reporting(seedCounts: seedCounts, planted: planted, copy: copy)
            return passage.finish(report.text(copy: copy))
        }
        return (original.text, display)
    }

    private func plantingTables(language: String, server: BeforeResetGuide.Server?, at now: Date) async throws
        -> (CropTable, GreenmarketSchedule?) {
        let table = try await CropTable.load(using: self, language: language)
        let schedule: GreenmarketSchedule?
        do {
            let calendar = try await marketSchedule(server: server, language: language, at: now)
            schedule = calendar.allCrops.isEmpty ? nil : calendar
        } catch {
            try Task.checkCancellation()
            schedule = nil
        }
        return (table, schedule)
    }
}

/// The same ordered crop facts feed the page and Sprout. Reports can change without another table request.
public struct PlantingComparison: Sendable {
    public struct Row: Sendable {
        public let name, english: String
        public let facts: [String]
        let feature: GreenmarketSchedule.Feature?
        public var featuredThrough: String? { feature?.currentEnd }
        public var nextWeek: CatalogueReader.GameCalendar.Window? { feature?.next }
        public var hasCalendar: Bool { feature != nil }
        func featured(copy: AdviceLanguage) -> [String] {
            guard let feature else { return [] }
            return feature.lines(copy: copy) + (feature.next == nil ? [copy.core("No next featured week listed")] : [])
        }
        public fileprivate(set) var reports: [String] = []
        public fileprivate(set) var savedFields: [String] = []

        public var title: String { name == english ? name : "\(name) (\(english))" }

        fileprivate func matches(_ word: String) -> Bool {
            let key = RecipeGuide.catalogueNameKey(word)
            return [name, english].map(RecipeGuide.catalogueNameKey).contains(key)
        }

        func text(copy: AdviceLanguage) -> String { ([title] + facts + featured(copy: copy) + reports).joined(separator: " · ") }
    }

    public let table: CropTable
    public let guidance: [String]
    public let notice: String?
    public fileprivate(set) var rows: [Row]
    fileprivate let sources: [String]
    public fileprivate(set) var unmatched: [String] = []

    public var text: String { text(copy: .tool) }

    func text(copy: AdviceLanguage) -> String {
        (guidance + unmatched + rows.map { $0.text(copy: copy) } + sources).joined(separator: "\n")
    }

    /// Only a unique crop name can carry a report. A checked zero and a missing count stay distinct.
    public func reporting(seedCounts: [String: Int], planted: [String], fields: [CropFieldReport.Saved] = [], copy: AdviceLanguage = .tool) -> Self {
        var result = self
        result.unmatched = []
        for index in result.rows.indices {
            result.rows[index].reports = []
            result.rows[index].savedFields = []
        }
        func include(_ word: String, as report: String, saved: Bool = false) {
            let matches = rows.indices.filter { rows[$0].matches(word) }
            if matches.count == 1, let index = matches.first {
                if saved { result.rows[index].savedFields.append(report) }
                else { result.rows[index].reports.append(report) }
            } else {
                result.unmatched.append(copy.core("Check the crop name for %@ · %@ · %@", word, report, matches.isEmpty ? copy.core("no match") : copy.core("ambiguous")))
            }
        }
        for (word, count) in seedCounts.sorted(by: { $0.key < $1.key }) {
            include(word, as: copy.core("You counted %@ seeds", copy.number(count)))
        }
        for word in planted { include(word, as: copy.core("You reported planting this")) }
        // A bed's target is not evidence that the crop was planted. Only named, occupied tiles count.
        for bed in fields {
            let source = "\(bed.name) · \(bed.field.provenance)"
            if let count = bed.field.seedsOnHand {
                include(bed.crop, as: "\(count) seeds counted · \(source)", saved: true)
            }
            let crops = Set(bed.field.tiles.compactMap { tile -> String? in
                tile.state == .growing || tile.state == .ripe ? tile.crop : nil
            })
            for crop in crops.sorted() {
                include(crop, as: "Planted · \(source)", saved: true)
            }
        }
        return result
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

        func row(currency: String, copy: AdviceLanguage) -> PlantingComparison.Row {
            func price(_ value: Int?) -> String { value.map { copy.core("%@ %@", copy.number($0), currency) } ?? copy.core("unlisted") }
            var facts = [copy.core("Seed %@", price(seed.seed_price?.value))]
            if let limit = seed.limit?.value { facts.append(copy.core("listed limit %@", copy.number(limit))) }
            facts.append(copy.core("Seedling stages %@", seed.stages?.value.map(copy.number) ?? copy.core("unknown")))
            facts.append(copy.core("Days to first harvest · %@", seed.days_to_harvest?.value.flatMap { $0 >= 0 ? copy.number($0) : nil } ?? copy.core("not listed")))
            facts.append(copy.core("Listed harvests · %@", seed.harvests?.value.flatMap { $0 >= 0 ? copy.number($0) : nil } ?? copy.core("not listed")))
            facts.append(copy.core("Regular %@", price(regular?.sell?.value)))
            if let low = regular?.market_low?.value, let high = regular?.market_high?.value, low <= high {
                facts.append(copy.core("Greenmarket %@–%@ %@", copy.number(low), copy.number(high), currency))
            } else {
                if let low = regular?.market_low?.value { facts.append(copy.core("Greenmarket low %@", price(low))) }
                if let high = regular?.market_high?.value { facts.append(copy.core("Greenmarket high %@", price(high))) }
            }
            facts.append(copy.core("Dreamcrown %@", price(dreamcrown?.sell?.value)))
            return .init(name: name, english: english, facts: facts, feature: feature)
        }
    }

    /// The practice plot uses its bundled seed table and has no calendar.
    public func samplePlantingComparison() throws -> PlantingComparison {
        try plantingComparison(schedule: nil, sample: true)
    }

    func plantingComparison(schedule: GreenmarketSchedule?, sample: Bool = false, copy: AdviceLanguage = .tool) throws -> PlantingComparison {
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
            copy.core("What to plant · %@ crops · %@", copy.number(choices.count), sample ? copy.core("Sample plot") : "Miracle Parade"),
            copy.core("Water each seedling stage or the crop comes out Stunted. Fewer stages mean fewer waterings. The catalogue lists days to first harvest and total harvest count, not a live plot timer or exact growing hours. The harvest count gives neither an amount per picking nor guaranteed proceeds. A ripe crop stays in the field until it is harvested, so being away costs nothing after the last watering. You can’t calculate profit per day. Check the planted plot in game before counting on a featured week."),
            copy.core("Published prices per seed and per harvested crop. Highest regular price first, then soonest next featured day. Greenmarket ranges are for Regular crops.")
        ]
        if sample {
            lines.append(copy.core("The sample plot has no Greenmarket calendar."))
        } else if let schedule {
            lines.append(copy.core("Greenmarket · %@. A featured week is a chance to compare bids. Prices vary by planet and may be lower than normal. Glenn’s shop won’t buy a crop the Greenmarket is buying today. Check other grades on the board.", schedule.basis(copy: copy)))
        } else {
            lines.append(copy.core("Greenmarket calendar unavailable. Check featured weeks in game."))
        }
        var sources = sample ? [] : ["Miracle Parade · https://miracleparade.com/data/crop-grades"]
        if schedule != nil { sources.append(GreenmarketSchedule.source) }
        let notice = CatalogueReader.savedNotice("Crops and Greenmarket", dates: [savedAt, schedule?.savedAt],
                                                 check: "Check prices and featured weeks in game.")
        return PlantingComparison(table: self, guidance: lines, notice: notice,
                                  rows: choices.map { $0.row(currency: currency, copy: copy) }, sources: sources)
    }
}
