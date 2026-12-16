import Foundation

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

        public func matches(_ query: String) -> Bool {
            query.isEmpty || itemID == query || name?.localizedCaseInsensitiveContains(query) == true
        }
    }

    public let observedAt: Date
    public let rowsSeen: Int
    public let offers: [Listing]
    public let endsAt: Date?

    public func inPeriod(at now: Date) -> Bool {
        guard let endsAt else { return false }
        return observedAt <= now && now < endsAt
    }

    public func report(query: String, at now: Date) -> String {
        var lines = ["Starmigo seed board · \(observedAt.ISO8601Format()) · \(rowsSeen) rows in one display."]
        if let endsAt { lines.append("Board refresh · " + endsAt.ISO8601Format()) }
        let current = inPeriod(at: now)
        if !current { lines.append("Read the seed board again before traveling. No confirmed current period.") }
        let rows = offers.filter { $0.matches(query) }
        if rows.isEmpty { lines.append("No matching reachable listing in this display.") }
        for row in rows {
            lines.append(current ? "\(row.label) · listed code \(row.code)" : row.label)
        }
        lines.append("Check availability in game. Prices and quantities are unknown.")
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

        var label: String {
            let title = name?.isEmpty == false ? name : nil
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

    init(_ section: ShopShelf.Section, readings: [ShopShelf], since: Date? = nil) {
        id = section.rawValue.capitalized
        let displays = readings.filter { $0.section == section }
        let latest = displays.last
        observedAt = latest?.observedAt
        endsAt = latest?.endsAt
        listed = latest?.items.map(\.label) ?? []
        guard let latest else {
            previousDate = nil
            changes = ["No saved reading of this shelf."]
            return
        }
        if let since, latest.observedAt <= since {
            previousDate = nil
            changes = ["No saved display of this shelf after " + since.ISO8601Format() + "."]
            return
        }
        guard let before = displays.dropLast().last(where: { reading in
            since.map { reading.observedAt <= $0 } ?? true
        }) else {
            previousDate = nil
            changes = [since.map { "No saved display of this shelf at or before " + $0.ISO8601Format() + "." }
                       ?? "Save another display of this shelf to compare."]
            return
        }
        previousDate = before.observedAt
        var lines = Self.difference(latest, from: before, confirmed: "Newly listed", uncertain: "Possibly new")
        lines += Self.difference(before, from: latest, confirmed: "No longer listed", uncertain: "Possibly gone")
        if before.items.contains(where: { $0.id == nil }) || latest.items.contains(where: { $0.id == nil }) {
            lines.append("Some items have no ID. Only changes between identifiable items are certain.")
        } else if lines.isEmpty {
            lines.append("The same items were listed both times.")
        }
        changes = lines
    }

    private static func difference(_ display: ShopShelf, from other: ShopShelf, confirmed: String, uncertain: String) -> [String] {
        var seen = Set(other.items.compactMap(\.id))
        let status = other.items.contains { $0.id == nil } ? uncertain : confirmed
        return display.items.compactMap { item in
            guard let id = item.id, seen.insert(id).inserted else { return nil }
            return "\(status) · \(item.label)"
        }
    }

    public func period(at now: Date) -> String {
        guard let observedAt, observedAt <= now, let endsAt else { return "Shelf period unknown" }
        return now < endsAt ? "Within recorded shelf period" : "Shelf period ended"
    }

    public func report(at now: Date) -> String {
        var lines = [id]
        if let observedAt {
            lines.append("Latest display · " + observedAt.ISO8601Format())
            lines.append(period(at: now))
            if let endsAt { lines.append("Shelf refresh · " + endsAt.ISO8601Format()) }
        }
        if let previousDate { lines.append("Compared with " + previousDate.ISO8601Format()) }
        lines += changes
        if observedAt != nil {
            lines.append(listed.isEmpty ? "No items listed." : "Listed: " + listed.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

extension HomeShopReading {
    /// Keep a missing board separate from a display with no matching seeds.
    public func seedReport(query: String, at now: Date) -> String {
        var lines = ["Starmigo home seeds"]
        if let shelf = shelves?.last(where: { $0.section == .seeds }), let summary = shopShelves.first {
            lines.append(shelf.observedAt.ISO8601Format() + " · " + summary.period(at: now))
            if let end = shelf.endsAt { lines.append("Shelf refresh · " + end.ISO8601Format()) }
            let matches = shelf.items.filter {
                query.isEmpty || $0.id == query || $0.name?.localizedCaseInsensitiveContains(query) == true
            }
            lines.append(matches.isEmpty ? "No match on this shelf." : matches.map(\.label).joined(separator: ", "))
        } else {
            lines.append("No saved home seed shelf.")
        }
        if let seedBoard {
            lines.append(seedBoard.report(query: query, at: now))
        } else if unavailableBoards?.contains(.seeds) == true {
            lines.append("The requested seed board was unavailable. Read the shop and seed board again before traveling.")
        } else {
            lines.append("No seed board from this shop visit. Include the seed board when reviewing the shop.")
        }
        return lines.joined(separator: "\n")
    }

    public var shopShelves: [ShopShelfComparison] {
        shelfChanges(since: nil)
    }

    /// Use each shelf's own saved baseline. The shop and the two shelves may have different dates.
    public func shelfChanges(since: Date?) -> [ShopShelfComparison] {
        ShopShelf.Section.allCases.map { ShopShelfComparison($0, readings: shelves ?? [], since: since) }
    }

    public var hasOtherShelves: Bool {
        shelves?.contains { $0.observedAt != observedAt } == true
    }

    public static let stockCoverage = "Starmigo home shop. These displays have no planet ID. Quantities, prices and current availability are unknown."
}
