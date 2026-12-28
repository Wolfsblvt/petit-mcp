import Foundation
import MCP
import PlanetCore

enum CropGradeLookup {
    static let tool = Tool(name: "lookup_crop_grade", title: "What is this crop worth, and which grade is it?",
        description: "Find matching English harvest grades from Miracle Parade. Results give each grade's normal price and published Greenmarket range, to judge a bid the player heard about, and distinguish the exact market item ID from its catalogue reference. Search stays on this device.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["query"],
                      "properties": ["query": ["type": "string", "minLength": 1]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, at now: Date = .now) async throws -> String {
        guard arguments.count == 1, case .string(let query) = arguments["query"],
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Supply the displayed crop name or exact grade ID.")
        }
        let grades = try await reader.cropGrades()
        guard !grades.isEmpty else { return "The public table has no identifiable harvest grades." }
        let matches = CropGrade.matches(grades, query: query)
        guard !matches.isEmpty else { return "No matching English harvest grade in the public table." }
        let prices = try await reader.cropGradePrices()
        let entries = matches.prefix(20).map { grade in
            (["\(grade.name) · market item \(grade.itemID) · catalogue \(grade.id)"] + [prices[grade.id]].compactMap { $0 })
                .joined(separator: " · ")
        }
        return (["Miracle Parade · \(matches.count) matching grades"] + entries
            + (matches.count > entries.count ? ["Narrow your search for the remaining grades."] : [])
            + [BeforeResetGuide.priceChanges(server: nil, at: now)]).joined(separator: "\n")
    }
}
