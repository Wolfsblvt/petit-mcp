import Foundation
import MCP
import PlanetCore

enum MemoLookup {
    static let tool = Tool(name: "plan_memo", title: "What unlocks this feature or Memo?",
        description: "For a mixer, juicer, blender or oven, ask by its game name or in English. Search the Miracle Parade guide in the phone’s game language or English by feature or Memo title and optionally by Neighbor name or ID. Omit both to list features. Story clues can describe multiple stages.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["query": ["type": "string"], "neighbor": ["type": "string"], "language": CatalogueLanguage.schema,
                                     "offset": ["type": "integer", "minimum": 0],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 50]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], reader: CatalogueReader,
                    showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ ["query", "neighbor", "offset", "limit", "language"].contains($0) }),
              case .string(let query) = args["query"] ?? .string(""),
              case .string(let neighbor) = args["neighbor"] ?? .string(""),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0,
              case .int(let limit) = args["limit"] ?? .int(5), (1...50).contains(limit) else {
            throw MCPError.invalidParams("Use a title or Neighbor, a nonnegative offset and a limit from 1 to 50.")
        }
        let language = GameLanguage(rawValue: try CatalogueLanguage.read(args["language"])) ?? .eng
        let guide: MemoGuide
        do {
            guide = try await MemoGuide.load(using: reader, language: language.rawValue)
        } catch {
            try Task.checkCancellation()
            let clues = neighbor.isEmpty && offset == 0 ? MemoGuide.applianceClues(in: query, language: language) : []
            if clues.isEmpty { throw error }
            return ((clues + ["Couldn’t check the full Memo table."]).joined(separator: "\n"),
                    showPlayer ? PlayerPassage.render { copy in
                        ([copy.tools("The full Memo guide didn’t load. Here are the clues that were available.")]
                            + MemoGuide.applianceClues(in: query, language: language, passage: copy)).joined(separator: "\n\n")
                    } : nil)
        }
        let clues = neighbor.isEmpty && offset == 0 ? guide.applianceClues(in: query) : []
        let matches = guide.search(query, neighbor: neighbor)
        let page = matches.dropFirst(offset).prefix(limit)
        var lines = clues + page.map { "\($0.category) · \($0.title)\n\($0.details)" }
        if !matches.isEmpty || clues.isEmpty {
            if matches.isEmpty { lines.append("No matching Memo or feature was listed.") }
            else if page.isEmpty { lines.append("No further matches.") }
            else if offset + page.count < matches.count { lines.append("More matches at offset \(offset + page.count).") }
            lines.append("Miracle Parade · \(MemoGuide.source.absoluteString)\nCheck your current stage in game. Story clues may cover several stages.")
        }
        let display = showPlayer ? PlayerPassage.render { copy in
            var shown = [copy.tools("Memos and unlocks · Miracle Parade")]
            if neighbor.isEmpty && offset == 0 { shown += guide.applianceClues(in: query, passage: copy) }
            let page = guide.search(query, neighbor: neighbor, copy: .passage(copy)).dropFirst(offset).prefix(limit)
            shown += page.map { $0.title + "\n" + copy.tools("Original wording:\n%@", $0.details) }
            if matches.isEmpty && clues.isEmpty { shown.append(copy.tools("No matching Memo or unlock was listed.")) }
            else if !matches.isEmpty && page.isEmpty { shown.append(copy.tools("There are no more matches.")) }
            else if offset + page.count < matches.count { shown.append(copy.tools("Ask Sprout for more matches or narrow the search.")) }
            shown += [copy.tools("Check your current stage in game. A story clue can cover several stages."), MemoGuide.source.absoluteString]
            return shown.joined(separator: "\n\n")
        } : nil
        return (lines.joined(separator: "\n\n"), display)
    }
}
