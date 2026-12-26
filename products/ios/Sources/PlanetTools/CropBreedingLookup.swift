import Foundation
import MCP
import PlanetCore

enum CropBreedingLookup {
    private static let position: [String: Value] = [
        "row": ["type": "integer"], "column": ["type": "integer"],
        "state": ["type": "string", "enum": ["empty", "growing", "ripe", "untilled", "unknown"]],
        "crop": ["type": "string", "description": "Base crop name visible on this tile."],
        "grade": ["type": "string", "enum": .array(FarmingGuide.Grade.allCases.map { .string($0.rawValue) })],
    ]
    private static let wholeCount: Value = ["type": "integer", "minimum": 0]
    private static let stock: [String: Value] = ["plump": wholeCount, "strange": wholeCount]
    private static let field: [String: Value] = [
        "tiles": ["type": "array", "minItems": 1, "items": [
            "type": "object", "additionalProperties": false, "required": ["row", "column", "state"],
            "properties": .object(position)]],
        "source": ["type": "string", "enum": ["player_report", "screenshot"]],
        "observed_at": ["type": "string", "description": "Field observation time with an offset, when known."],
        "farming_skill": ["type": "integer", "minimum": 1],
        "watered_this_stage": ["type": "boolean"], "pests_present": ["type": "boolean"],
        "seeds_on_hand": wholeCount,
        "dug_up_plants": ["type": "object", "additionalProperties": false, "properties": .object(stock)],
        "harvested_produce": ["type": "object", "additionalProperties": false, "properties": .object(stock)],
    ]

    static let tool = Tool(name: "plan_crop_breeding", title: "Plan where to grow Crown crops",
        description: "Use a typed field or a field screenshot you actually received. Transcribe confirmed row and column positions, base crop names, ripe grades, and empty tilled soil. Leave unclear tiles unknown. The plan protects ripe Plump and Strange parents, separates whole plants from harvested produce and marks where to sow, care for seedlings or harvest.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["crop", "field"], "properties": [
            "crop": ["type": "string", "minLength": 1, "description": "Choose one English base crop name."],
            "field": ["type": "object", "additionalProperties": false, "required": ["tiles"], "properties": .object(field)],
            "target_grade": ["type": "string", "enum": ["dreamcrown", "radiant_crown"]],
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ arguments: [String: Value], reader: CatalogueReader) async throws -> String {
        guard arguments.keys.allSatisfy({ ["crop", "field", "target_grade"].contains($0) }),
              case .string(let input) = arguments["crop"],
              case .object(let values) = arguments["field"],
              case .string(let target) = arguments["target_grade"] ?? .string("dreamcrown"),
              target == "dreamcrown" || target == "radiant_crown" else {
            throw MCPError.invalidParams("Give one base crop, its field report, and Dreamcrown or Radiant Crown as the target.")
        }
        let crop = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !crop.isEmpty, validField(values) else {
            throw MCPError.invalidParams("Give unique field positions and only the listed details.")
        }
        let report: CropFieldReport
        let layout: CropFieldReport.Plan
        do {
            report = try JSONDecoder().decode(CropFieldReport.self, from: JSONEncoder().encode(values))
            if let stamp = report.observedAt {
                guard let at = PlanetReading.instant(stamp), at <= Date.now.addingTimeInterval(120) else {
                    throw MCPError.invalidParams("Use a past field observation time with a UTC offset or leave it unknown.")
                }
            }
            layout = try report.plan(crop: crop)
        } catch let error as MCPError {
            throw error
        } catch let error as CropFieldReport.InvalidReport {
            throw MCPError.invalidParams(error.localizedDescription)
        } catch {
            throw MCPError.invalidParams("Check the field report. Row, column, skill and counts need whole numbers. Use listed tile states and crop grades.")
        }
        var lines = ["\(crop) · \(target == "radiant_crown" ? "Radiant Crown" : "Dreamcrown")"] + report.report(layout)
        var care: [String: Value] = ["crop": .string(crop), "target_grade": .string(target)]
        if let skill = report.farmingSkill { care["farming_skill"] = .int(skill) }
        if let watered = report.wateredThisStage { care["watered_this_stage"] = .bool(watered) }
        if let pests = report.pestsPresent { care["pests_present"] = .bool(pests) }
        do {
            lines.append(try await FarmingLookup.run(care, reader: reader))
        } catch {
            try Task.checkCancellation()
            lines.append("Crop and skill reference unavailable. Check the grade unlock and care conditions in GreenNote.")
        }
        return lines.joined(separator: "\n")
    }

    private static func validField(_ values: [String: Value]) -> Bool {
        guard values.keys.allSatisfy({ field[$0] != nil }), case .array(let tiles) = values["tiles"],
              tiles.allSatisfy({ value in
                  guard case .object(let tile) = value else { return false }
                  return tile.keys.allSatisfy { position[$0] != nil }
              }) else { return false }
        for key in ["dug_up_plants", "harvested_produce"] {
            if case .object(let counts) = values[key], !counts.keys.allSatisfy({ stock[$0] != nil }) { return false }
        }
        return true
    }
}
