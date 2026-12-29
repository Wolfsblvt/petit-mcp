import Foundation
import MCP
import PlanetCore

enum CropGradeLookup {
    static let tool = Tool(name: "lookup_crop_grade", title: "What is this crop worth, and which grade is it?",
        description: "Find matching English harvest grades from Miracle Parade. Results give each grade's normal price and published Greenmarket range, to judge a bid the player heard about, and distinguish the exact market item ID from its catalogue reference. Search stays on this device.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["query"],
                      "properties": ["query": ["type": "string", "minLength": 1]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, at now: Date = .now,
                       showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard arguments.count == 1, case .string(let query) = arguments["query"],
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Supply the displayed crop name or exact grade ID.")
        }
        let table = try await CropTable.load(using: reader)
        let grades = table.harvestGrades(language: "eng")
        guard !grades.isEmpty else {
            return ("The public table has no identifiable harvest grades.", showPlayer ? PlayerPassage.render {
                $0.tools("The crop guide doesn’t list any identifiable harvest grades.")
            } : nil)
        }
        let matches = CropGrade.matches(grades, query: query)
        guard !matches.isEmpty else {
            return ("No matching English harvest grade in the public table.", showPlayer ? PlayerPassage.render {
                $0.tools("No harvest grade matched. Try a shorter name or check the grade in game.")
            } : nil)
        }
        let prices = table.gradeQuotes
        let entries = matches.prefix(20).map { grade in
            (["\(grade.name) · market item \(grade.itemID) · catalogue \(grade.id)"] + [prices[grade.id]?.text].compactMap { $0 })
                .joined(separator: " · ")
        }
        let text = (["Miracle Parade · \(matches.count) matching grades"] + entries
            + (matches.count > entries.count ? ["Narrow your search for the remaining grades."] : [])
            + [BeforeResetGuide.priceChanges(server: nil, at: now)]).joined(separator: "\n")
        let names = showPlayer ? await reader.displayNames() : GameNames()
        let display = showPlayer ? PlayerPassage.render { copy in
            let unit = GameMoney.name("Dough", language: GameLanguage.selected.rawValue)
            var lines = [copy.tools("Harvest grades · Miracle Parade · matches: %@", copy.number(matches.count))]
            for grade in matches.prefix(20) {
                let name = names.playerName(grade.id, fallback: grade.name)
                guard let price = prices[grade.id] else {
                    lines.append(name + " · " + copy.tools("No confirmed reference price."))
                    continue
                }
                var line = name + " · " + copy.tools("Normal sell price: %@ %@", copy.number(price.normal), unit)
                if let range = price.market {
                    line += " · " + copy.tools("Greenmarket range: %@–%@ %@", copy.number(range.lowerBound), copy.number(range.upperBound), unit)
                }
                lines.append(line)
            }
            if matches.count > entries.count { lines.append(copy.tools("Give a more specific name to see the other grades.")) }
            lines += [BeforeResetGuide.priceChanges(server: nil, at: now, in: copy), CropTable.source.absoluteString]
            return lines.joined(separator: "\n")
        } : nil
        return (text, display)
    }
}
