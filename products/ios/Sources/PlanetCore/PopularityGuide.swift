import Foundation

/// How a planet's Popularity moves its Vibe Beacon through the published stages.
public enum PopularityGuide {
    public static let source = URL(string: "https://miracleparade.com/data/upgrades")!

    /// The words the game uses for Popularity and the Vibe Beacon, and the plain English way to ask for more guests.
    public static func asked(_ query: String) -> Bool {
        query.lowercased().range(of: #"popularit|popularid|beliebtheit|популярност|popülerlik|độ hot|ความนิยม|活気度|인기도|热度|熱度"#
            + #"|vibe beacon|leuchtturm der eindr|phare des impr|faro del?le? impr|faro de impr|farol das impr|маяк впеч"#
            + #"|izlenimler feneri|hải đăng ấn|ประภาคาร|印象灯塔|印象燈塔|印象灯台|메모리 등대"#
            + #"|\b(more|get|attract|receive) (\w+ )?visitors\b"#, options: .regularExpression) != nil
    }

    static func stages(_ table: CatalogueValue, language: String) -> [String] {
        let rows = table["sections"]?.array?.first { $0["id"]?.string == "vibe-beacon" }?["rows"]?.array ?? []
        let read = rows.compactMap { row -> (Int, String)? in
            guard case .integer(let stage)? = row["stage"] else { return nil }
            let shape = row["motif"]?.localized(language).map { " · " + $0 } ?? ""
            guard case .integer(let next)? = row["popularity"] else { return (stage, "Stage \(stage)\(shape) · the last one listed") }
            return (stage, "Stage \(stage)\(shape) · \(next) Popularity to the next stage")
        }
        return read.sorted { $0.0 < $1.0 }.map { $0.1 }
    }
}

extension CatalogueReader {
    /// Nil when the question is about something else. The general facts stay when only the table can't be read.
    public func popularityAnswer(_ query: String, language: String) async throws -> String? {
        guard PopularityGuide.asked(query) else { return nil }
        var stages: [String] = []
        do {
            stages = PopularityGuide.stages(try await read(CatalogueValue.self, path: "datasets/upgrades", route: "datasets", params: [],
                                                          language: language, publicGuide: true), language: language)
        } catch {
            try Task.checkCancellation()
        }
        if stages.isEmpty { stages = ["Couldn’t read the stages right now."] }
        return (["Vibe Beacon · Visitors raise your planet’s Popularity, which moves the beacon through these stages."] + stages + [
            "Nothing published says how much a visit or a message adds. Watch the number in game. Changes show at 06:00 the next day.",
            "For more visitors, turn on your Star Code in Multiplayer Settings and share it. Those visits don’t count toward the visiting limit.",
            "Source: " + PopularityGuide.source.absoluteString]).joined(separator: "\n")
    }
}
