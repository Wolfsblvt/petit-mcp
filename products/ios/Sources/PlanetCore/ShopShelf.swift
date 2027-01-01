import Foundation

/// The pricing table identifies a seed by its listing, not the harvested crop's ID.
struct SeedRequest {
    let name: String
    let labels, ids: [String]

    init(name: String, labels: [String], references: [String]) {
        self.name = name
        self.labels = labels
        // Starmigo uses the final ID of a catalogue reference, including any leading zeroes.
        ids = references.compactMap { $0.split(separator: ".").last.map(String.init) }
    }

    func matches(id: String?, label: String?) -> Bool {
        if let id, !ids.isEmpty { return ids.contains(id) }
        guard let label else { return false }
        let key = RecipeGuide.catalogueNameKey(label)
        return labels.contains { RecipeGuide.catalogueNameKey($0) == key }
    }
}

extension HomeShopReading {
    /// Only a live period on the saved display can supply a stop. A historical shelf is still useful evidence.
    func seedRoute(_ requests: [SeedRequest], at now: Date, copy: AdviceLanguage = .tool) -> [String] {
        let shelf = shelves?.last { $0.section == .seeds }
        guard !requests.isEmpty, shelf != nil || seedBoard != nil else { return [] }
        var lines = [copy.core("Saved Starmigo sightings · No planet ID. Check stock in game.")]
        let current = shelf.map { $0.observedAt <= now && now < ($0.endsAt ?? .distantPast) } ?? false
        if let shelf {
            let period = ShopShelfComparison.period(observedAt: shelf.observedAt, endsAt: shelf.endsAt, at: now, copy: copy)
            lines.append(copy.core("Home seeds · %@ · %@", copy.stamp(shelf.observedAt), period))
        }
        if let board = seedBoard {
            let period = board.inPeriod(at: now) ? copy.core("current period") : copy.core("refresh before travel")
            lines.append(copy.core("Seed board · %@ · %@", copy.stamp(board.observedAt), period))
            if let filter = board.filterItemID { lines.append(copy.core("Board filtered to %@", filter)) }
        }
        var home: [String] = []
        var remaining: [String] = []
        var stops: [String: [String]] = [:]
        for request in requests {
            let here = shelf?.items.filter { request.matches(id: $0.id, label: $0.name) } ?? []
            let there = seedBoard?.offers.filter { request.matches(id: $0.itemID, label: $0.name) } ?? []
            let ids = Set(here.compactMap(\.id) + there.map(\.itemID))
            if !here.isEmpty { lines.append(copy.core("Seen at home · %@", request.name)) }
            if !there.isEmpty { lines.append(copy.core("Seen on board · %@", request.name)) }
            if ids.count > 1 {
                lines.append(copy.core("Check the item ID for %@ before buying.", request.name))
            } else if current && !here.isEmpty {
                home.append(request.name)
                continue
            } else if seedBoard?.inPeriod(at: now) == true {
                for code in Set(there.map(\.code)) where !code.isEmpty {
                    stops[code, default: []].append(request.name)
                }
            }
            remaining.append(request.name)
        }
        if !home.isEmpty { lines.append(copy.core("Check home first · %@", copy.names(home))) }
        while !remaining.isEmpty {
            let options = stops.map { code, names in (code, names.filter(remaining.contains)) }
            guard let best = options.min(by: { (-$0.1.count, $0.0) < (-$1.1.count, $1.0) }), !best.1.isEmpty else { break }
            lines.append(copy.core("Visit %@ · %@", best.0, copy.names(best.1)))
            remaining.removeAll { best.1.contains($0) }
        }
        if !remaining.isEmpty { lines.append(copy.core("No confirmed stop · %@", copy.names(remaining))) }
        return lines
    }
}

/// One Starmigo seed display paired with the selected shop. Codes are absent from shelf history.
public struct SeedBoard: Codable, Equatable, Sendable {
    public struct Listing: Codable, Equatable, Sendable {
        public let itemID: String
        public let code: String
        public let name: String?

        public var label: String {
            guard let name, !name.isEmpty else { return "Item \(itemID)" }
            return "\(name) [\(itemID)]"
        }

        public func label(names: GameNames) -> String {
            let title = names.name(itemID, fallback: names.market(itemID, fallback: name ?? ""))
            return title.isEmpty ? label : "\(title) [\(itemID)]"
        }

        public func matches(_ query: String, names: GameNames = .init()) -> Bool {
            query.isEmpty || itemID == query || GameNames.finds(query, in: [name])
                || names.matches(itemID, query: query) || names.matchesMarket(itemID, query: query)
        }
    }

    public let observedAt: Date
    public let rowsSeen: Int
    public let offers: [Listing]
    public let endsAt: Date?
    public internal(set) var filterItemID: String? = nil

    public func inPeriod(at now: Date) -> Bool {
        guard let endsAt else { return false }
        return observedAt <= now && now < endsAt
    }

    public func report(query: String, at now: Date, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        var lines = [copy.core("Starmigo seed board · %@ · %@ rows in one display.", copy.stamp(observedAt), rowsSeen)]
        if let filterItemID { lines.append(copy.core("Requested item filter %@.", filterItemID)) }
        if let endsAt { lines.append(copy.core("Board refresh · %@", copy.stamp(endsAt))) }
        let current = inPeriod(at: now)
        if !current { lines.append(copy.core("Read the seed board again before traveling. No confirmed current period.")) }
        let rows = offers.filter { $0.matches(query, names: names) }
        if rows.isEmpty { lines.append(copy.core("No matching reachable listing in this display.")) }
        for row in rows {
            let label = row.label(names: names)
            lines.append(current ? copy.core("%@ · listed code %@", label, row.code) : label)
        }
        lines.append(copy.core("Check availability in game. Prices and quantities are unknown."))
        return lines.joined(separator: "\n")
    }
}

/// One observed shelf. A missing section is not a reading of an empty shelf.
struct ShopShelf: Codable, Equatable, Sendable {
    enum Section: String, Codable, CaseIterable, Sendable { case seeds, goods }

    struct Item: Codable, Equatable, Sendable {
        let id: String?
        let name: String?

        private enum CodingKeys: String, CodingKey { case id, name }

        init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: CodingKeys.self)
            let key = (try? row.decode(String.self, forKey: .id)) ?? (try? row.decode(Int.self, forKey: .id)).map(String.init)
            id = key?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? key : nil
            name = try? row.decode(String.self, forKey: .name)
        }

        func label(names: GameNames) -> String {
            let display = names.name(id, fallback: name ?? "")
            let title = display.isEmpty ? nil : display
            guard let id else { return (title ?? "Unnamed item") + " · ID unknown" }
            return title.map { "\($0) [\(id)]" } ?? "Item \(id)"
        }
    }

    let section: Section
    let observedAt: Date
    let items: [Item]
    var endsAt: Date?

    static func readings(at date: Date, seeds: [Item]?, goods: [Item]?,
                         seedEnd: Date?, goodsEnd: Date?) -> [Self] {
        var shelves: [Self] = []
        if let seeds { shelves.append(Self(section: .seeds, observedAt: date, items: seeds, endsAt: seedEnd)) }
        if let goods { shelves.append(Self(section: .goods, observedAt: date, items: goods, endsAt: goodsEnd)) }
        return shelves
    }

    static func merged(_ readings: [Self]) throws -> [Self]? {
        if readings.isEmpty { return nil }
        var result: [Self] = []
        for section in Section.allCases {
            var byDate: [Date: Self] = [:]
            for reading in readings where reading.section == section {
                // Stock history and the current shop can describe the same shelf. Only the shop carries timers.
                if let saved = byDate[reading.observedAt] {
                    guard saved.items == reading.items else { throw HomeShopJournal.ImportError.conflictingReadings }
                    if reading.endsAt == nil { continue }
                    if let end = saved.endsAt, end != reading.endsAt { throw HomeShopJournal.ImportError.conflictingReadings }
                }
                byDate[reading.observedAt] = reading
            }
            result += byDate.values.sorted { $0.observedAt < $1.observedAt }
        }
        return result
    }
}

/// Membership changes compare two displays of the same shelf, independently of crop price periods.
public struct ShopShelfComparison: Identifiable, Sendable {
    public let id: String
    public let observedAt: Date?
    public let endsAt: Date?
    public let previousDate: Date?
    public let listed: [String]
    public let changes: [String]

    public func title(copy: AdviceLanguage) -> String { copy.core(id) }

    init(_ section: ShopShelf.Section, readings: [ShopShelf], since: Date? = nil, names: GameNames = .init(),
         copy: AdviceLanguage = .tool) {
        id = section.rawValue.capitalized
        let displays = readings.filter { $0.section == section }
        let latest = displays.last
        observedAt = latest?.observedAt
        endsAt = latest?.endsAt
        listed = latest?.items.map { $0.label(names: names) } ?? []
        guard let latest else {
            previousDate = nil
            changes = [copy.core("No saved reading of this shelf.")]
            return
        }
        if let since, latest.observedAt <= since {
            previousDate = nil
            changes = [copy.core("No saved display of this shelf after %@.", copy.stamp(since))]
            return
        }
        guard let before = displays.dropLast().last(where: { reading in
            since.map { reading.observedAt <= $0 } ?? true
        }) else {
            previousDate = nil
            changes = [since.map { copy.core("No saved display of this shelf at or before %@.", copy.stamp($0)) }
                       ?? copy.core("Save another display of this shelf to compare.")]
            return
        }
        previousDate = before.observedAt
        var lines = Self.difference(latest, from: before, confirmed: copy.core("Newly listed"), uncertain: copy.core("Possibly new"), names: names)
        lines += Self.difference(before, from: latest, confirmed: copy.core("No longer listed"), uncertain: copy.core("Possibly gone"), names: names)
        if before.items.contains(where: { $0.id == nil }) || latest.items.contains(where: { $0.id == nil }) {
            lines.append(copy.core("Some items have no ID. Only changes between identifiable items are certain."))
        } else if lines.isEmpty {
            lines.append(copy.core("The same items were listed both times."))
        }
        changes = lines
    }

    private static func difference(_ display: ShopShelf, from other: ShopShelf, confirmed: String, uncertain: String, names: GameNames) -> [String] {
        var seen = Set(other.items.compactMap(\.id))
        let status = other.items.contains { $0.id == nil } ? uncertain : confirmed
        return display.items.compactMap { item in
            guard let id = item.id, seen.insert(id).inserted else { return nil }
            return "\(status) · \(item.label(names: names))"
        }
    }

    public func period(at now: Date, copy: AdviceLanguage = .tool) -> String {
        Self.period(observedAt: observedAt, endsAt: endsAt, at: now, copy: copy)
    }

    fileprivate static func period(observedAt: Date?, endsAt: Date?, at now: Date, copy: AdviceLanguage = .tool) -> String {
        guard let observedAt, observedAt <= now, let endsAt else { return copy.core("Shelf period unknown") }
        return now < endsAt ? copy.core("Within recorded shelf period") : copy.core("Shelf period ended")
    }

    public func report(at now: Date, copy: AdviceLanguage = .tool) -> String {
        var lines = [copy.core(id)]
        if let observedAt {
            lines.append(copy.core("Latest display · %@", copy.stamp(observedAt)))
            lines.append(period(at: now, copy: copy))
            if let endsAt { lines.append(copy.core("Shelf refresh · %@", copy.stamp(endsAt))) }
        }
        if let previousDate { lines.append(copy.core("Compared with %@", copy.stamp(previousDate))) }
        lines += changes
        if observedAt != nil {
            lines.append(listed.isEmpty ? copy.core("No items listed.") : copy.core("Listed: %@", copy.names(listed)))
        }
        return lines.joined(separator: "\n")
    }
}

extension HomeShopReading {
    /// Keep a missing board separate from a display with no matching seeds.
    public func seedReport(query: String, at now: Date, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        [shelfReport(.seeds, query: query, at: now, names: names, copy: copy),
         seedBoardReport(query: query, at: now, names: names, copy: copy)].joined(separator: "\n")
    }

    /// Search independent home shelves and the last paired seed board with their original dates.
    public func stockReport(query: String, at now: Date, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        [shelfReport(.seeds, query: query, at: now, names: names, copy: copy),
         shelfReport(.goods, query: query, at: now, names: names, copy: copy),
         seedBoardReport(query: query, at: now, names: names, copy: copy), Self.stockCoverage(copy: copy)].joined(separator: "\n\n")
    }

    /// Browsing the public price table and looking at a dated shelf answer different parts of a shopping question.
    public func stockCard(query: String, at now: Date, names: GameNames, includesGoods: Bool, sample: Bool) -> AnswerCard {
        var sections: [AnswerCard.Section] = []
        var evidence: [AnswerCard.Evidence] = []
        for section in includesGoods ? ShopShelf.Section.allCases : [.seeds] {
            let heading = section == .seeds ? String(localized: "Home seed shelf", bundle: .module)
                : String(localized: "Home goods shelf", bundle: .module)
            if let shelf = shelves?.last(where: { $0.section == section }) {
                let items = shelfMatches(shelf, query: query, names: names).map { $0.label(names: names) }
                sections.append(.init(heading, rows: stockRows(items, seen: shelf.observedAt, ends: shelf.endsAt, at: now)))
                evidence.append(.init(heading, shelf.observedAt))
            } else {
                sections.append(.init(heading, rows: [.init(String(localized: "No saved reading", bundle: .module), mark: .check)]))
            }
        }
        let board = String(localized: "Visiting seed board", bundle: .module)
        if let seedBoard {
            let items = seedBoard.offers.filter { $0.matches(query, names: names) }.map { $0.label(names: names) }
            sections.append(.init(board, rows: stockRows(items, seen: seedBoard.observedAt, ends: seedBoard.endsAt, at: now)))
            evidence.append(.init(board, seedBoard.observedAt))
        } else {
            sections.append(.init(board, rows: [.init(String(localized: "No saved reading", bundle: .module), mark: .check)]))
        }
        let summary = sample ? [String(localized: "Sample shop stock", bundle: .module)] : []
        return AnswerCard(kind: .shopping, eyebrow: String(localized: "Where do I buy it?", bundle: .module),
                          headline: String(localized: "Saved shop sightings", bundle: .module), summary: summary,
                          sections: sections, cautions: [
                            String(localized: "Saved device display · Planet unverified", bundle: .module),
                            String(localized: "Prices and quantities are unknown on these displays. Check stock in game.", bundle: .module),
                            String(localized: "Excerpt · See the written answer or guide for more.", bundle: .module),
                          ], evidence: evidence, actions: [.openShopGuide])
    }

    private func stockRows(_ names: [String], seen: Date, ends: Date?, at now: Date) -> [AnswerCard.Row] {
        let periodEnd = seen <= now ? ends : nil
        let status = AnswerCard.Row(
            periodEnd == nil ? String(localized: "Shelf period unknown", bundle: .module)
                : String(localized: "Recorded shelf period", bundle: .module),
            mark: periodEnd == nil ? .check : .plain, deadline: periodEnd
        )
        if names.isEmpty {
            return [status, .init(String(localized: "No match in this display", bundle: .module))]
        }
        return [status] + Array(names.prefix(3)).map { .init($0) }
    }

    private func shelfMatches(_ shelf: ShopShelf, query: String, names: GameNames) -> [ShopShelf.Item] {
        shelf.items.filter {
            query.isEmpty || $0.id == query || GameNames.finds(query, in: [$0.name]) || names.matches($0.id, query: query)
        }
    }

    private func shelfReport(_ section: ShopShelf.Section, query: String, at now: Date, names: GameNames, copy: AdviceLanguage) -> String {
        guard let shelf = shelves?.last(where: { $0.section == section }) else {
            return section == .seeds ? copy.core("No saved home seed shelf.") : copy.core("No saved home goods shelf.")
        }
        let period = ShopShelfComparison.period(observedAt: shelf.observedAt, endsAt: shelf.endsAt, at: now, copy: copy)
        var lines = [section == .seeds ? copy.core("Starmigo home seeds") : copy.core("Starmigo home goods"),
                     copy.stamp(shelf.observedAt) + " · " + period]
        if let end = shelf.endsAt { lines.append(copy.core("Shelf refresh · %@", copy.stamp(end))) }
        if shelf.observedAt < observedAt {
            lines.append(copy.core("This shelf was last seen before the latest shop display. Check stock before traveling."))
        }
        let matches = shelfMatches(shelf, query: query, names: names)
        if matches.isEmpty {
            lines.append(shelf.items.isEmpty ? copy.core("No items listed.") : copy.core("No match on this shelf."))
        } else {
            lines.append(copy.names(matches.map { $0.label(names: names) }))
        }
        return lines.joined(separator: "\n")
    }

    private func seedBoardReport(query: String, at now: Date, names: GameNames, copy: AdviceLanguage) -> String {
        if let seedBoard {
            return seedBoard.report(query: query, at: now, names: names, copy: copy)
        }
        if unavailableBoards?.contains(.seeds) == true {
            return copy.core("The requested seed board was unavailable. Read the shop and seed board again before traveling.")
        }
        return copy.core("No seed board from this shop visit. Include the seed board when reviewing the shop.")
    }

    public var shopShelves: [ShopShelfComparison] {
        shelfChanges(since: nil)
    }

    /// Use each shelf's own saved baseline. The shop and the two shelves may have different dates.
    public func shelfChanges(since: Date?, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> [ShopShelfComparison] {
        ShopShelf.Section.allCases.map { ShopShelfComparison($0, readings: shelves ?? [], since: since, names: names, copy: copy) }
    }

    public var hasOtherShelves: Bool {
        shelves?.contains { $0.observedAt != observedAt } == true
    }

    public static let stockCoverage = "Starmigo home shop. These displays have no planet ID. Quantities, prices and current availability are unknown."

    public static func stockCoverage(copy: AdviceLanguage) -> String { copy.core(stockCoverage) }
}
