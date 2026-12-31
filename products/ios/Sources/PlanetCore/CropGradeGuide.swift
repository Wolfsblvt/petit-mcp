import Foundation

/// One named harvest variant that can be joined to a Starmigo market item without guessing.
public struct CropGrade: Identifiable, Hashable, Sendable {
    public let id: String
    public let itemID: String
    public let name: String
    var english: String? = nil

    #if targetEnvironment(simulator)
    public static let screenshotFixture = [
        Self(id: "fixture.wheat", itemID: "fixture-wheat", name: "Wheat"),
        Self(id: "fixture.potato", itemID: "fixture-potato", name: "Potato")
    ]
    #endif

    /// Keep exact display names first when a search also matches variants of the same crop.
    public static func matches(_ grades: [Self], query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return grades }
        let matches = grades.filter {
            GameNames.finds(term, in: [$0.name], aliases: [$0.english]) || $0.itemID == term || $0.id == term
        }
        return matches.filter { $0.name.caseInsensitiveCompare(term) == .orderedSame }
            + matches.filter { $0.name.caseInsensitiveCompare(term) != .orderedSame }
    }
}

extension CatalogueReader {
    /// Read the public harvest table once per browsing session. Search and grade selection stay on the phone.
    public func cropGrades(language: String = "eng") async throws -> [CropGrade] {
        let table = try await CropTable.load(using: self, language: language)
        return table.harvestGrades(language: language)
    }
}

extension CropTable {
    public func harvestGrades(language: String) -> [CropGrade] {
        var candidates: [String: Set<CropGrade>] = [:]
        for section in sections {
            for row in section.rows {
                for item in row.item ?? [] {
                    guard let grade = item.harvestGrade(language: language) else { continue }
                    candidates[grade.itemID, default: []].insert(grade)
                }
            }
        }
        // A shared numeric suffix or conflicting label cannot safely identify one market grade.
        return candidates.values.compactMap { group -> CropGrade? in
            guard group.count == 1, let grade = group.first, !grade.name.isEmpty else { return nil }
            return grade
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}

extension CatalogueReader {
    /// Each grade's normal price and Greenmarket range by catalogue reference, so a bid the player heard about can be judged.
    public func cropGradePrices() async throws -> [String: String] {
        try await CropTable.load(using: self).gradePrices
    }

    /// Price imported counts when the public table can resolve them. A missing table leaves saved market grades usable.
    public func marketSalePlan(_ plan: PlayGoals) async throws -> PlayGoals {
        guard !plan.harvestCountsWithoutMarketGrade.isEmpty else { return plan }
        let grades = (try? await cropGrades()) ?? []
        try Task.checkCancellation()
        return plan.forSale(using: grades)
    }
}

/// A reference estimate and independent ways to bring a list within budget.
public struct SeedEstimate: Sendable {
    public struct Change: Sendable {
        /// The caller's own key. The title follows the chosen game language.
        public let crop: String
        let title: String
        public let quantity: Int
        public let total: Int
        public let remaining: Int

        public var label: String { label(currency: "Dough") }

        func label(currency: String, copy: AdviceLanguage = .tool) -> String {
            let action = quantity == 0 ? copy.core("Skip %@", title) : copy.core("Keep %@ × %@", copy.number(quantity), title)
            return copy.core("%@ · %@ %@ total · %@ left", action, copy.number(total), currency, copy.number(remaining))
        }
    }

    /// A replacement draft when editing just one crop cannot satisfy the order constraints.
    public struct Mix: Sendable {
        public let crops: [String: Int]
        let titles: [String: String]
        public let skipped: [String]
        public let total: Int
        public let remaining: Int

        public var summary: String { summary(currency: "Dough") }

        func summary(currency: String, copy: AdviceLanguage = .tool) -> String {
            let items = crops.sorted { $0.key < $1.key }.map { "\($0.value) × \(titles[$0.key] ?? $0.key)" }
            let omitted = skipped.isEmpty ? "" : "\n" + copy.core("Skip %@", copy.names(skipped))
            return copy.names(items) + omitted + "\n" + copy.core("%@ %@ total · %@ left", copy.number(total), currency, copy.number(remaining))
        }
    }

    public let lines: [String]
    public let options: [Change]
    public let mix: Mix?
    private let currency: String
    /// Only a completely priced order within listed limits can set a sale target.
    public let fundingGap: Int?

    public init(lines: [String], options: [Change] = [], mix: Mix? = nil, fundingGap: Int? = nil, currency: String = "Dough") {
        self.lines = lines
        self.currency = currency
        self.options = options
        self.mix = mix
        self.fundingGap = fundingGap
    }

    public func label(for change: Change, copy: AdviceLanguage) -> String { change.label(currency: currency, copy: copy) }

    public func summary(of mix: Mix, copy: AdviceLanguage) -> String { mix.summary(currency: currency, copy: copy) }

    public var report: [String] { report(copy: .tool) }

    public func report(copy: AdviceLanguage) -> [String] {
        if let mix { return lines + [copy.core("Smaller list keeping the most crop types:"), mix.summary(currency: currency, copy: copy)] }
        if options.isEmpty { return lines }
        return lines + [copy.core("Change one quantity to fit the budget and listed limits:")]
            + options.map { $0.label(currency: currency, copy: copy) }
    }
}

private struct SeedOrderLine {
    let crop: String
    let title: String
    let quantity: Int
    let price: Int
    let limit: Int?

    var exceedsLimit: Bool { limit.map { quantity > $0 } ?? false }
    var cap: Int { min(quantity, limit ?? quantity) }

    /// Buy one of as many crops as possible, then spend the rest on the cheapest extra units.
    static func smallerMix(_ lines: [Self], funds: Int) -> SeedEstimate.Mix? {
        let cheapest = lines.sorted { ($0.price, $0.crop) < ($1.price, $1.crop) }
        var counts: [String: Int] = [:]
        var remaining = funds
        for line in cheapest where line.cap > 0 && line.price <= remaining {
            counts[line.crop] = 1
            remaining -= line.price
        }
        guard !counts.isEmpty else { return nil }
        for line in cheapest where counts[line.crop] != nil {
            let extra = line.price == 0 ? line.cap - 1 : min(line.cap - 1, remaining / line.price)
            counts[line.crop] = 1 + extra
            remaining -= extra * line.price
        }
        let skipped = lines.filter { counts[$0.crop] == nil }.map(\.title)
        let titles = Dictionary(uniqueKeysWithValues: lines.map { ($0.crop, $0.title) })
        return .init(crops: counts, titles: titles, skipped: skipped, total: funds - remaining, remaining: remaining)
    }

    /// The caller has already checked each full line and the complete total for overflow.
    func smallerOrder(total: Int, funds: Int, onlyCrop: Bool) -> SeedEstimate.Change? {
        let otherCost = total - quantity * price
        guard otherCost <= funds else { return nil }
        let count = price == 0 ? cap : min(cap, (funds - otherCost) / price)
        guard count < quantity, count > 0 || !onlyCrop else { return nil }
        let cost = otherCost + count * price
        return .init(crop: crop, title: title, quantity: count, total: cost, remaining: funds - cost)
    }
}

/// One dated bid paired with the catalogue reference for an exact harvest grade.
public struct HomeBidReference: Sendable {
    public let name: String
    public let itemID: String?
    public let bid: Int?
    public let bidLabel: String
    public let base: Int?
    public let range: ClosedRange<Int>?
    public let comparison: String?

    public var title: String { itemID.map { "\(name) [\($0)]" } ?? name }

    func report(copy: AdviceLanguage) -> String {
        [title, bidLabel, base.map { copy.core("Base %@ Dough", copy.number($0)) },
         range.map { copy.core("Published range %@–%@", copy.number($0.lowerBound), copy.number($0.upperBound)) }, comparison]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// Seed and harvest details from the same public table used by the market picker.
public struct CropTable: Decodable, Sendable {
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/crop-grades?langs=eng")!

    public static func load(using reader: CatalogueReader = .shared, language: String = "eng") async throws -> Self {
        let result = try await reader.wholeTable(Self.self, path: "datasets/crop-grades", route: "crop-grades", language: language)
        var table = result.table
        table.savedAt = result.savedAt
        table.language = language
        return table
    }

    private enum CodingKeys: CodingKey { case sections }
    var savedAt: Date?
    var language = "eng"
    let sections: [Section]
    struct Section: Decodable {
        let id: String?
        let title: [String: String]?
        let rows: [Row]
        struct Row: Decodable {
            let crop, grade: [String: String]?
            let stages, seed_price, limit: MarketNumber?
            let item, seed: [Item]?
            let sell, market_low, market_high: MarketNumber?
            struct MarketNumber: Decodable {
                let value: Int?

                init(from decoder: Decoder) throws {
                    value = try? decoder.singleValueContainer().decode(Int.self)
                }
            }
            struct Item: Decodable {
                let ref: String?
                let name: [String: String]?

                func harvestGrade(language: String) -> CropGrade? {
                    guard let ref, let dot = ref.firstIndex(of: "."),
                          ["crop", "forage"].contains(String(ref[..<dot])) else { return nil }
                    let id = String(ref[ref.index(after: dot)...])
                    guard (1...24).contains(id.count), id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                    let title = name?.gameName(language)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return .init(id: ref, itemID: id, name: title, english: language == "eng" ? nil : name?["eng"])
                }
            }
        }
    }

    /// The public sell price and optional Greenmarket range for one market grade.
    public struct GradePrice: Hashable, Sendable {
        public let normal: Int
        public let market: ClosedRange<Int>?

        public var text: String {
            "normal price \(normal) Dough" + (market.map { ", Greenmarket range \($0.lowerBound)–\($0.upperBound)" } ?? "")
        }
    }

    var gradePrices: [String: String] { gradeQuotes.mapValues(\.text) }

    /// A grade listed with two different prices gets none.
    public var gradeQuotes: [String: GradePrice] {
        var found: [String: Set<GradePrice>] = [:]
        for row in sections.flatMap(\.rows) {
            guard let sell = row.sell?.value, sell >= 0 else { continue }
            var market: ClosedRange<Int>?
            if let low = row.market_low?.value, let high = row.market_high?.value, 0 <= low, low <= high {
                market = low...high
            }
            let price = GradePrice(normal: sell, market: market)
            for reference in (row.item ?? []).compactMap(\.ref) { found[reference, default: []].insert(price) }
        }
        return found.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    var seeds: [Section.Row] { sections.first { $0.id == "crops" }?.rows ?? [] }
    public func cropName(_ english: String) -> String {
        seeds.first(where: { $0.crop?["eng"] == english })?.crop?.gameName(language) ?? english
    }

    public var names: [String] { Array(Set(seeds.compactMap { $0.crop?["eng"] })).sorted() }

    /// The same English names in the order of the words a player sees.
    public var namesAsShown: [String] {
        names.sorted { cropName($0).localizedStandardCompare(cropName($1)) == .orderedAscending }
    }

    /// One exact seed item sold on a stable Dough shelf, including the terms published for that shelf.
    public struct SeedOffer: Hashable, Sendable {
        public let name, englishName, shelf: String
        public let itemID: String?
        public let price: Int
        public let limit: Int?

        public init(name: String, englishName: String, shelf: String, itemID: String?, price: Int, limit: Int?) {
            self.name = name
            self.englishName = englishName
            self.shelf = shelf
            self.itemID = itemID
            self.price = price
            self.limit = limit
        }
    }

    /// Keep flower seeds in the same visit planner as crop seeds. Temporary and non-Dough listings cannot price this order.
    public func seedOffers(using reader: CatalogueReader) async throws -> [SeedOffer] {
        let table = try await reader.read(CatalogueValue.self, path: "datasets/shops", route: "datasets",
                                          params: [], language: language)
        let cropNames = Set(seeds.flatMap { row in
            ([row.crop?["eng"], row.crop?[language]] + (row.seed ?? []).flatMap { [$0.name?["eng"], $0.name?[language]] })
                .compactMap { $0 }.map(RecipeGuide.catalogueNameKey)
        })
        let offers = ShopListing.read(table, language: language).filter {
            !$0.price.temporary && ShopListing.currencyKey($0.price.currency) == ShopListing.currencyKey("Dough")
                && $0.matchesKind("seeds")
        }
        return Dictionary(grouping: offers.filter { !cropNames.contains(RecipeGuide.catalogueNameKey($0.english)) },
                          by: { RecipeGuide.catalogueNameKey($0.english) })
            .compactMap { pair in
                let rows = pair.value
                guard let first = rows.first,
                      Set(rows.map { "\($0.price.amount)|\($0.price.limit.map(String.init) ?? "nil")" }).count == 1 else { return nil }
                return SeedOffer(name: first.name, englishName: first.english, shelf: first.price.shop,
                                 itemID: first.id, price: first.price.amount, limit: first.price.limit)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// How often one planting of this crop asks for water: once in each growth stage.
    public func growthStages(of english: String) -> Int? {
        seeds.first { $0.crop?["eng"] == english }?.stages?.value
    }

    /// Compare confirmed bids to the exact grade's catalogue range, independently of period validity.
    public func homeBidAssessment(_ shop: HomeShopReading, at now: Date, copy: AdviceLanguage = .tool) -> String {
        var lines = [copy.core("Starmigo home shop · %@", copy.stamp(shop.observedAt)), shop.period(at: now, language: copy)]
        lines += homeBidReferences(for: shop, copy: copy).map { $0.report(copy: copy) }
        if shop.bids.isEmpty { lines.append(copy.core("No crops were listed in this display.")) }
        lines += [copy.core("Published bounds describe the catalogue. Check the bid period before selling."), Self.source.absoluteString]
        return lines.joined(separator: "\n")
    }

    /// Keep range data and the missing-data reason together for the screen and assistant.
    public func homeBidReferences(for shop: HomeShopReading, copy: AdviceLanguage = .tool) -> [HomeBidReference] {
        var index: [String: [(row: Section.Row, name: String)]] = [:]
        for row in sections.flatMap(\.rows) {
            for item in row.item ?? [] {
                if let grade = item.harvestGrade(language: language) { index[grade.itemID, default: []].append((row, grade.name)) }
            }
        }
        let display = HomePrices(shop)
        var seen = Set<String>()
        return shop.bids.compactMap { bid in
            guard let id = bid.itemID, !id.isEmpty else {
                return .init(name: bid.label, itemID: nil, bid: nil, bidLabel: copy.core("Unknown item ID"),
                             base: nil, range: nil, comparison: copy.core("No grade comparison"))
            }
            guard seen.insert(id).inserted else { return nil }
            let matches = index[id] ?? []
            let name = matches.count == 1 && matches[0].name != "" ? matches[0].name : bid.label
            let quote = display.quote(for: id, language: copy)
            guard let value = quote.value, value >= 0 else {
                let label = quote.value == nil ? quote.label : copy.core("Price unknown")
                return .init(name: name, itemID: id, bid: nil, bidLabel: label, base: nil, range: nil, comparison: nil)
            }
            guard matches.count == 1, let row = matches.first?.row else {
                let reason = matches.isEmpty ? copy.core("No catalogue grade for this ID") : copy.core("Ambiguous catalogue grade")
                return .init(name: name, itemID: id, bid: value, bidLabel: quote.label, base: nil, range: nil, comparison: reason)
            }
            let base = (row.sell?.value).flatMap { $0 >= 0 ? $0 : nil }
            guard let low = row.market_low?.value, let high = row.market_high?.value, 0 <= low, low <= high else {
                return .init(name: name, itemID: id, bid: value, bidLabel: quote.label, base: base,
                             range: nil, comparison: copy.core("Published range unavailable"))
            }
            let range = low...high
            let comparison = range.contains(value) ? copy.core("%@ below the published maximum", copy.number(high - value))
                : copy.core("Outside the published range")
            return .init(name: name, itemID: id, bid: value, bidLabel: quote.label, base: base,
                         range: range, comparison: comparison)
        }
    }

    /// Price a shopping list at catalogue rates. Unknown prices cannot establish affordability.
    public func seedShopping(_ crops: [String: Int], availableDough: Int?) -> [String] {
        seedEstimate(crops, availableDough: availableDough).report
    }

    /// The native editor applies a chosen change by crop name without parsing the chat report.
    public func seedEstimate(_ crops: [String: Int], availableDough: Int?, currency: String = "Dough",
                             shop: HomeShopReading? = nil, at now: Date = .now, doughCounts: [BagCrop] = [],
                             dateLabel: (Date) -> String = { $0.ISO8601Format() }, copy: AdviceLanguage = .tool,
                             seedOffers: [SeedOffer] = [], suggestedSeedNames: [String: String] = [:]) -> SeedEstimate {
        var lines: [String] = []
        var priced: [SeedOrderLine] = []
        var requests: [SeedRequest] = []
        guard !crops.isEmpty else { return .init(lines: [copy.core("Choose a crop first.")]) }
        if let availableDough, availableDough < 0 { return .init(lines: [copy.core("Use a nonnegative %@ budget.", currency)]) }
        var used = Set<Int>()
        var usedOffers = Set<String>()
        var total = 0
        var complete = true
        for (request, count) in crops.sorted(by: { $0.key < $1.key }) {
            let term = request.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, count > 0 else { return .init(lines: [copy.core("Enter a crop and a positive seed count.")]) }
            let matches = seeds.enumerated().filter { _, row in
                let names = [row.crop?["eng"], row.crop?[language]] + (row.seed ?? []).flatMap { [$0.name?["eng"], $0.name?[language]] }
                return names.contains { $0?.caseInsensitiveCompare(term) == .orderedSame }
            }
            if matches.isEmpty {
                let listed = seedOffers.filter { [$0.name, $0.englishName].contains { $0.caseInsensitiveCompare(term) == .orderedSame } }
                guard listed.count == 1, let offer = listed.first else {
                    let name = suggestedSeedNames[request]
                    if listed.isEmpty, let name {
                        lines.append(copy.core("%@ × %@", copy.number(count), name) + copy.core(" · price unknown"))
                    } else {
                        lines.append(copy.core("%@ × %@ · %@", copy.number(count), name ?? term,
                                               listed.isEmpty ? copy.core("no match") : copy.core("ambiguous name")))
                    }
                    complete = false
                    continue
                }
                let identity = offer.itemID ?? RecipeGuide.catalogueNameKey(offer.englishName)
                guard usedOffers.insert(identity).inserted else {
                    return .init(lines: [copy.core("Combine the quantities for %@ into one entry.", offer.name)])
                }
                let price = offer.price
                let (cost, overflow) = price.multipliedReportingOverflow(by: count)
                guard !overflow, cost <= Int.max - total else { return .init(lines: [copy.core("The total is too large. Check the quantities.")]) }
                priced.append(SeedOrderLine(crop: request, title: offer.name, quantity: count, price: price, limit: offer.limit))
                total += cost
                lines.append("\(count) × \(offer.name)" + copy.core(" at %@ each · %@ %@", copy.number(price), copy.number(cost), currency)
                             + copy.core(" · %@", offer.shelf)
                             + (offer.limit.map { copy.core(" · listed limit %@", copy.number($0)) } ?? copy.core(" · limit unknown")))
                requests.append(SeedRequest(name: offer.name, labels: [offer.name, offer.englishName], ids: [offer.itemID].compactMap { $0 }))
                continue
            }
            guard matches.count == 1, let (index, row) = matches.first else {
                lines.append(copy.core("%@ × %@ · %@", copy.number(count), term, matches.isEmpty ? copy.core("no match") : copy.core("ambiguous name")))
                complete = false
                continue
            }
            let name = row.crop?.gameName(language) ?? term
            let labels = (row.seed ?? []).flatMap { [$0.name?["eng"], $0.name?[language]] }.compactMap { $0 }
            let ids = (row.seed ?? []).compactMap { seed -> String? in
                guard let ref = seed.ref, let suffix = ref.split(separator: ".").last else { return nil }
                return String(suffix)
            }
            requests.append(SeedRequest(name: name, labels: labels, ids: ids))
            guard used.insert(index).inserted else { return .init(lines: [copy.core("Combine the quantities for %@ into one entry.", name)]) }
            var line = "\(count) × \(name)"
            if let price = row.seed_price?.value, price >= 0 {
                let (cost, overflow) = price.multipliedReportingOverflow(by: count)
                guard !overflow, cost <= Int.max - total else { return .init(lines: [copy.core("The total is too large. Check the quantities.")]) }
                priced.append(SeedOrderLine(crop: request, title: name, quantity: count, price: price,
                                            limit: row.limit?.value.flatMap { $0 >= 0 ? $0 : nil }))
                total += cost
                line += copy.core(" at %@ each · %@ %@", copy.number(price), copy.number(cost), currency)
            } else {
                complete = false
                line += copy.core(" · price unknown")
            }
            if let limit = row.limit?.value, limit >= 0 {
                line += count > limit ? copy.core(" · exceeds listed limit of %@", copy.number(limit)) : copy.core(" · listed limit %@", copy.number(limit))
            } else { line += copy.core(" · limit unknown") }
            lines.append(line)
        }
        var summary = complete ? copy.core("Reference total · %@ %@", copy.number(total), currency) : copy.core("Known subtotal · %@ %@", copy.number(total), currency)
        if let availableDough {
            if total > availableDough {
                summary += complete ? copy.core(" · short by %@", copy.number(total - availableDough)) : copy.core(" · short by at least %@", copy.number(total - availableDough))
            } else if complete { summary += copy.core(" · %@ left", copy.number(availableDough - total)) }
        }
        var options: [SeedEstimate.Change] = []
        var mix: SeedEstimate.Mix?
        var fundingGap: Int?
        if complete, let availableDough {
            let overLimit = priced.filter(\.exceedsLimit)
            if overLimit.isEmpty && total > availableDough { fundingGap = total - availableDough }
            // Reducing one crop can only fix a single exceeded purchase limit.
            let candidates = overLimit.isEmpty ? priced : overLimit
            if overLimit.count <= 1 {
                options = candidates.compactMap {
                    $0.smallerOrder(total: total, funds: availableDough, onlyCrop: priced.count == 1)
                }
            }
            if options.isEmpty && (total > availableDough || !overLimit.isEmpty) {
                mix = SeedOrderLine.smallerMix(priced, funds: availableDough)
            }
        }
        let note = copy.core("Reference prices and shelves do not confirm today's stock or unlocks. Check availability, unlocks and purchase limits in game.")
        let route = shop?.seedRoute(requests, at: now, copy: copy) ?? []
        var outlook: [String] = []
        if let availableDough, total > availableDough, !doughCounts.isEmpty {
            let estimate = DoughOutlook(counts: doughCounts, target: total, at: now, currency: currency, dateLabel: dateLabel, copy: copy)
            outlook = [(complete ? "" : copy.core("For the known subtotal only. ")) + estimate.report]
        }
        return SeedEstimate(lines: [summary] + outlook + lines + [note] + route, options: options, mix: mix,
                            fundingGap: fundingGap, currency: currency)
    }

    /// Name the published shelves that sell these seeds. A listing is where to look, not today’s stock.
    public func shelves(for crops: [String], using reader: CatalogueReader) async throws -> [String] {
        try await seedShelves(for: crops, using: reader)(.tool)
    }

    /// Fetch shelf evidence once and preserve the published shop names and terms.
    public func seedShelves(for crops: [String], using reader: CatalogueReader) async throws -> @Sendable (AdviceLanguage) -> [String] {
        let wanted = seeds.compactMap { row -> (crop: String, seeds: Set<String>)? in
            let labels = (row.seed ?? []).flatMap { [$0.name?["eng"], $0.name?[language]] }.compactMap { $0 }
            let keys = Set(labels.map(RecipeGuide.catalogueNameKey))
            let aliases = keys.union([row.crop?["eng"], row.crop?[language]].compactMap { $0 }.map(RecipeGuide.catalogueNameKey))
            guard !keys.isEmpty, crops.contains(where: { aliases.contains(RecipeGuide.catalogueNameKey($0)) }) else { return nil }
            return (row.crop?.gameName(language) ?? labels[0], keys)
        }
        guard !wanted.isEmpty else { return { _ in [] } }
        let listings: [ShopListing]
        do {
            listings = ShopListing.read(try await reader.read(CatalogueValue.self, path: "datasets/shops", route: "datasets",
                                                              params: [], language: language), language: language)
        } catch {
            try Task.checkCancellation()
            return { _ in [] }
        }
        guard !listings.isEmpty else { return { _ in [] } }
        var order: [String] = []
        var sold: [String: (title: String, crops: [String])] = [:]
        var unlisted: [String] = []
        for (crop, keys) in wanted {
            let found = listings.filter { !keys.isDisjoint(with: [$0.name, $0.english].map(RecipeGuide.catalogueNameKey)) }
            if found.isEmpty { unlisted.append(crop) }
            for listing in found {
                if sold[listing.shelf] == nil {
                    order.append(listing.shelf)
                    let terms = listing.price.restocks.map { " · " + $0 } ?? ""
                    sold[listing.shelf] = (listing.price.shop + terms, [])
                }
                sold[listing.shelf]?.crops.append(crop)
            }
        }
        return { [order, sold, unlisted] copy in
            var lines = order.compactMap { shelf in
                sold[shelf].map { copy.core("Sold at · %@ · %@", $0.title, copy.names($0.crops)) }
            }
            if !unlisted.isEmpty { lines.append(copy.core("On no published shelf · %@", copy.names(unlisted))) }
            return lines
        }
    }

    public func details(for crop: String, grade: FarmingGuide.Grade, currency: String = "Dough",
                        prose: AdviceLanguage = .tool) -> [String] {
        let term = crop.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = seeds.filter { [$0.crop?["eng"], $0.crop?[language]].contains { $0?.caseInsensitiveCompare(term) == .orderedSame } }
        guard matches.count == 1, let row = matches.first, let name = row.crop?["eng"] else {
            return names.isEmpty ? [prose.core("No seed details listed.")]
                : [prose.core("Choose one crop: %@", names.joined(separator: ", "))]
        }
        var result = [cropName(name)]
        let seedNames = (row.seed ?? []).compactMap { $0.name?.gameName(language) }
        if !seedNames.isEmpty { result.append(seedNames.joined(separator: ", ")) }
        if let price = row.seed_price?.value { result.append(prose.core("Seed price · %@ %@", price, currency)) }
        if let stages = row.stages?.value { result.append(prose.core("Growth stages · %@", stages)) }
        let variants = sections.filter { $0.id != "crops" && $0.title?["eng"] == name }
            .flatMap(\.rows).filter { $0.grade?["eng"] == grade.label }
            .flatMap { $0.item ?? [] }.compactMap { $0.name?.gameName(language) }
        result.append(variants.isEmpty ? prose.core("No %@ variant listed.", grade.title(prose)) : variants.joined(separator: ", "))
        return result
    }
}
