import Foundation
import MCP
import PlanetCore

enum MemoLookup {
    static let tool = Tool(name: "plan_memo", title: "What unlocks this feature or Memo?",
        description: "For a blender or oven, ask by appliance name. Search the Miracle Parade guide in the phone’s game language or English by feature or Memo title and optionally by Neighbor name or ID. Omit both to list features. Story clues can describe multiple stages.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["query": ["type": "string"], "neighbor": ["type": "string"],
                                     "offset": ["type": "integer", "minimum": 0],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 50]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], reader: CatalogueReader) async throws -> String {
        guard args.keys.allSatisfy({ ["query", "neighbor", "offset", "limit"].contains($0) }),
              case .string(let query) = args["query"] ?? .string(""),
              case .string(let neighbor) = args["neighbor"] ?? .string(""),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0,
              case .int(let limit) = args["limit"] ?? .int(5), (1...50).contains(limit) else {
            throw MCPError.invalidParams("Use a title or Neighbor, a nonnegative offset and a limit from 1 to 50.")
        }
        let clues = neighbor.isEmpty && offset == 0 ? MemoGuide.applianceClues(in: query) : []
        let guide: MemoGuide
        do {
            guide = try await MemoGuide.load(using: reader, language: GameLanguage.selected.rawValue)
        } catch {
            try Task.checkCancellation()
            if clues.isEmpty { throw error }
            return (clues + ["Couldn’t check the full Memo table."]).joined(separator: "\n")
        }
        let matches = guide.search(query, neighbor: neighbor)
        let page = matches.dropFirst(offset).prefix(limit)
        var lines = clues + page.map { "\($0.category) · \($0.title)\n\($0.details)" }
        if matches.isEmpty && !clues.isEmpty { return clues.joined(separator: "\n\n") }
        if matches.isEmpty { lines.append("No matching Memo or feature was listed.") }
        else if page.isEmpty { lines.append("No further matches.") }
        else if offset + page.count < matches.count { lines.append("More matches at offset \(offset + page.count).") }
        lines.append("Miracle Parade · \(MemoGuide.source.absoluteString)\nCheck your current stage in game. Story clues may cover several stages.")
        return lines.joined(separator: "\n\n")
    }
}
