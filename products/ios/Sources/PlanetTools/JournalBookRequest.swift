import Foundation
import MCP
import PlanetCore

/// A proposed cover and selection, never a file, a journal snapshot or permission to share.
public struct JournalBookRequest: Codable, Hashable, Sendable {
    public let title: String
    public let voice: MemoryPage.Voice
    public let since: Date?
    public let before: Date?
    private let order: [UUID]
    private let omitted: Set<UUID>

    static let tool = Tool(
        name: "make_journal_book", title: "Make a journal book",
        description: "Offer a printable book for review on this phone. Give a title and, for example, period winter or year. Use year for the starting year of a named season. Otherwise the most recent start is used. Alternatively give since (inclusive) and/or before (exclusive) as timestamps with zones. For specific pages use pages_in_order with IDs from search_journal_pages. The player reviews the selection and makes the file.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["title"], "properties": [
            "title": ["type": "string", "minLength": 1, "maxLength": 120],
            "voice": ["type": "string", "enum": ["all", "player", "agent"]],
            "period": ["type": "string", "enum": ["winter", "spring", "summer", "autumn", "year"]],
            "year": ["type": "integer", "minimum": 1, "maximum": 9998],
            "since": ["type": "string", "format": "date-time"],
            "before": ["type": "string", "format": "date-time"],
            "pages_in_order": ["type": "array", "items": ["type": "string", "format": "uuid"]],
            "leave_out": ["type": "array", "items": ["type": "string", "format": "uuid"]]
        ]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    init(_ arguments: [String: Value], now: Date = .now, zone: TimeZone = .current) throws {
        let invalid = MCPError.invalidParams("Give a book title, a voice and either a period or dated boundaries.")
        guard arguments.keys.allSatisfy(["title", "voice", "period", "year", "since", "before", "pages_in_order", "leave_out"].contains),
              case .string(let name) = arguments["title"],
              case .string(let choice) = arguments["voice"] ?? .string("all"),
              let voice = ["all": MemoryPage.Voice.all, "player": .player, "agent": .agent][choice] else {
            throw invalid
        }
        title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 120 else { throw invalid }
        self.voice = voice

        func ids(_ key: String) throws -> [UUID] {
            guard case .array(let values) = arguments[key] ?? .array([]) else { throw invalid }
            return try values.map { value in
                guard case .string(let raw) = value, let id = UUID(uuidString: raw) else { throw invalid }
                return id
            }
        }
        order = try ids("pages_in_order")
        omitted = Set(try ids("leave_out"))
        guard arguments["pages_in_order"] == nil || !order.isEmpty else { throw invalid }
        guard order.isEmpty || (arguments["period"] == nil && arguments["year"] == nil
                                && arguments["since"] == nil && arguments["before"] == nil) else { throw invalid }

        func boundary(_ key: String) throws -> Date? {
            guard let value = arguments[key] else { return nil }
            guard case .string(let stamp) = value, let date = PlanetReading.instant(stamp) else { throw invalid }
            return date
        }
        if arguments["period"] != nil || arguments["year"] != nil {
            guard arguments["since"] == nil, arguments["before"] == nil,
                  case .string(let period) = arguments["period"] ?? .string("year"),
                  let month = ["year": 1, "spring": 3, "summer": 6, "autumn": 9, "winter": 12][period] else {
                throw invalid
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            var year = calendar.component(.year, from: now)
            if let value = arguments["year"] {
                guard case .int(let specified) = value, (1...9998).contains(specified) else { throw invalid }
                year = specified
            } else if calendar.component(.month, from: now) < month {
                year -= 1
            }
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let end = calendar.date(byAdding: .month, value: period == "year" ? 12 : 3, to: start) else {
                throw invalid
            }
            since = start
            before = end
        } else {
            since = try boundary("since")
            before = try boundary("before")
            if let since, let before, since >= before { throw invalid }
        }
    }

    /// Resolve against current pages when the player opens the link. Unknown and withdrawn IDs are indistinguishable.
    public func pages(from journal: [MemoryPage]) -> [MemoryPage] {
        let visible = journal.filter { $0.allowsRecall && !omitted.contains($0.id) }
        if !order.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
            var seen = Set<UUID>()
            return order.compactMap { seen.insert($0).inserted ? byID[$0] : nil }
        }
        return visible.filter { page in
            (since.map { page.date >= $0 } ?? true) && (before.map { page.date < $0 } ?? true)
        }.sorted { ($0.date, $0.recordedAt, $0.id.uuidString) < ($1.date, $1.recordedAt, $1.id.uuidString) }
    }
}
