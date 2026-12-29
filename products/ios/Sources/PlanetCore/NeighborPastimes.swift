import Foundation

extension NeighborGuide {
    /// What one resident tends to do outside. The table gives no places, and shopkeepers have no rows.
    public struct Pastimes: Sendable {
        public struct Pastime: Identifiable, Sendable {
            public let id: Int
            public let activity: String
            public let detail: String
            /// The hours and likings in the player's language.
            public let displayDetail: String
            let timed: Bool
        }

        public let entries: [Pastime]
        public let more: Int
        public static let note = "Tendencies in game time, not a timetable. The guide doesn’t say where on the planet it happens."
        public static func note(copy: AdviceLanguage) -> String { copy.core(note) }
        public static let source = URL(string: "https://miracleparade.com/data/neighbor-routines")!

        public var report: String {
            guard !entries.isEmpty else { return "What they do all day: not published. Shopkeepers have no listed pastimes." }
            let rest = more > 0 ? ["\(more) more in the guide."] : []
            return (["What they do all day:"] + entries.map { "\($0.activity) · \($0.detail)" } + rest
                    + [Self.note, "Source: " + Self.source.absoluteString]).joined(separator: "\n")
        }

        public func playerReport() -> String {
            let copy = AdviceLanguage.player
            guard !entries.isEmpty else { return copy.core("What they do all day: not published. Shopkeepers have no listed pastimes.") }
            let rest = more > 0 ? [copy.core("%@ more in the guide.", copy.number(more))] : []
            return ([copy.core("What they do all day:")] + entries.map { "\($0.activity) · \($0.displayDetail)" } + rest
                    + [Self.note(copy: copy), copy.core("Source: %@", Self.source.absoluteString)]).joined(separator: "\n")
        }

        init(_ table: CatalogueValue, neighborID: String, language: String) throws {
            guard let sections = table["sections"]?.array else { throw CatalogueReader.Failure.unavailable }
            let key = neighborID.replacingOccurrences(of: ".", with: "-")
            let rows = sections.first { $0["id"]?.string == key }?["rows"]?.array ?? []
            let all = rows.enumerated().compactMap { index, row -> Pastime? in
                guard let activity = row["activity"]?.localized(language) else { return nil }
                func detail(_ copy: AdviceLanguage) -> String {
                    var parts = [row["hours"]?.localized(language)].compactMap { $0 }
                    if let likes = row["likes"]?.localized(language) { parts.append(copy.core("likes %@", likes)) }
                    if let avoids = row["avoids"]?.localized(language) { parts.append(copy.core("avoids %@", avoids)) }
                    if let early = row["early"]?.localized(language) { parts.append(copy.core("new friend: %@", early)) }
                    if let close = row["close"]?.localized(language) { parts.append(copy.core("close friend: %@", close)) }
                    return parts.joined(separator: " · ")
                }
                return Pastime(id: index, activity: activity, detail: detail(.tool), displayDetail: detail(.player),
                               timed: row["hours"]?.english?.contains(where: \.isNumber) == true)
            }
            let timed = all.filter(\.timed), anytime = all.filter { !$0.timed }
            entries = Array(timed.prefix(6)) + Array(anytime.prefix(4))
            more = all.count - entries.count
        }
    }

    /// The same whole table is read for every resident, so the request doesn't name one.
    public func pastimes(of neighbor: Neighbor, language: String = "eng") async throws -> Pastimes {
        let table = try await reader.read(CatalogueValue.self, path: "datasets/neighbor-routines", route: "datasets",
                                          params: [], language: language, publicGuide: true)
        return try Pastimes(table, neighborID: neighbor.id, language: language)
    }
}
