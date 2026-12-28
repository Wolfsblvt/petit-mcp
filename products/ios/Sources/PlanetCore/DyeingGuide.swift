import Foundation

/// Whether furniture can be dyed, how, and which sets can. The whole table is read, so the request names no piece.
public struct DyeingGuide: Sendable {
    public static let source = URL(string: "https://miracleparade.com/data/furniture-dyeing")!
    private let names: [String: String]
    private let sets, rules: [String]
    /// Each set with its dyeable pieces.
    private let pieces: [String]

    init(_ table: CatalogueValue, language: String) throws {
        func rows(_ id: String) -> [CatalogueValue] {
            table["sections"]?.array?.first { $0["id"]?.string == id }?["rows"]?.array ?? []
        }
        var names: [String: String] = [:], sets: [String] = [], listed: [String] = []
        for row in rows("dyeable") {
            let pieces = row["pieces"]?.array ?? []
            for piece in pieces {
                guard let id = piece["ref"]?.string else { continue }
                names[id] = piece["name"]?.localized(language) ?? id
            }
            guard let title = row["set"]?.localized(language) else { continue }
            sets.append("\(title) (\(pieces.count))")
            let titles = pieces.compactMap { piece -> String? in
                guard let id = piece["ref"]?.string else { return nil }
                return names[id]
            }
            listed.append(title + ": " + titles.joined(separator: ", "))
        }
        guard !names.isEmpty else { throw CatalogueReader.Failure.unavailable }
        self.names = names
        self.sets = sets
        self.pieces = listed
        rules = rows("how-it-works").compactMap { $0["rule"]?.localized(language) }
    }

    /// A guide question about dyeing furniture. Hair dye has its own tool.
    public static func asked(_ query: String) -> Bool {
        let words = query.lowercased()
        func found(_ pattern: String) -> Bool { words.range(of: pattern, options: .regularExpression) != nil }
        return found(#"\bdy(e|es|ed|eing|ing|eable|able)\b|\brecolou?r|färb|\btein(d|t)|\bteñi|\btingi|перекрас|\bboya|nhuộm|ย้อม|染|염색"#)
            && !found(#"\bhair|haar|salon|cheveu|cabell?o|\bpelo|capell|волос|\bsaç|\btóc\b|ผม|髪|头发|染发|髮|머리"#)
    }

    public var whole: String {
        (["Only these \(names.count) pieces can be dyed. A piece missing here can’t."] + pieces + rules
            + ["Source: " + Self.source.absoluteString]).joined(separator: "\n")
    }

    public func report(for pieces: [String]) -> String {
        let can = pieces.compactMap { names[$0] }
        let answer = can.isEmpty ? "Dyeing: not possible. None of the furniture named here is among the \(names.count) pieces that can be dyed. Look for one in the wanted color with plan_decorating."
            : "Dyeing: possible for " + can.joined(separator: ", ") + "."
        return ([answer] + (can.isEmpty ? Array(rules.prefix(1)) : rules)
                + ["Sets that can be dyed: " + sets.joined(separator: ", ") + ".", "Source: " + Self.source.absoluteString])
            .joined(separator: "\n")
    }

    fileprivate func report(for pieces: [String], in copy: PlayerPassage) -> String {
        let can = pieces.compactMap { names[$0] }
        let answer = can.isEmpty ? copy.core("The guide lists none of these pieces as dyeable. Look for one already in the color you want.")
            : copy.core("You can dye: %@.", can.joined(separator: ", "))
        let relevant = can.isEmpty ? Array(rules.prefix(1)) : rules
        let details = relevant.map { copy.core("Published dyeing rule (original wording): %@", $0) }
        return ([answer] + details + [copy.core("Sets you can dye: %@", sets.joined(separator: ", ")), Self.source.absoluteString])
            .joined(separator: "\n")
    }
}

extension CatalogueReader {
    func dyeingGuide(language: String) async throws -> DyeingGuide {
        try DyeingGuide(await read(CatalogueValue.self, path: "datasets/furniture-dyeing", route: "datasets", params: [],
                                   language: language, publicGuide: true), language: language)
    }

    /// Nil when the question is about something else or the table can't be read, so the guide search still answers.
    public func dyeingAnswer(_ query: String, language: String) async throws -> String? {
        guard DyeingGuide.asked(query) else { return nil }
        do { return try await dyeingGuide(language: language).whole }
        catch {
            try Task.checkCancellation()
            return nil
        }
    }
}

extension RecipeGuide {
    /// The furniture answer stays complete when only the dyeing table can't be read.
    public func dyeing(_ pieces: [String], language: String = "eng") async throws -> String {
        guard !pieces.isEmpty else { return "" }
        do { return "\n" + (try await reader.dyeingGuide(language: language)).report(for: pieces) }
        catch {
            try Task.checkCancellation()
            return "\nDyeing: couldn’t read the guide."
        }
    }

    /// Append the dyeing result from the same public read to the canonical and native furniture answers.
    public func furnitureReport(_ found: FurniturePlan.Resolution, language: String, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        let pieces = found.pieceIDs
        var guide: DyeingGuide?
        if !pieces.isEmpty {
            do { guide = try await reader.dyeingGuide(language: language) }
            catch { try Task.checkCancellation() }
        }
        let dyeing = pieces.isEmpty ? "" : "\n" + (guide?.report(for: pieces) ?? "Dyeing: couldn’t read the guide.")
        let display = showPlayer ? PlayerPassage.render { copy in
            let main = found.report(in: copy)
            guard !pieces.isEmpty else { return main }
            return main + "\n\n" + (guide?.report(for: pieces, in: copy) ?? copy.core("The dyeing guide couldn’t be read."))
        } : nil
        return (found.report + dyeing, display)
    }
}
