import Foundation
import MCP
import PlanetCore

/// A checked plot layout with the published skill and care guidance used by the local tool.
public struct CropBreedingAdvice: Sendable {
    public typealias Target = CropFieldReport.Target

    public let layout: CropFieldReport.Plan
    public let skillStatus: FarmingGuide.SkillStatus
    public let lines: [String]
    public var text: String { lines.joined(separator: "\n") }

    /// Evaluate only the confirmed field. The reader supplies public reference tables.
    public static func preview(crop input: String, target: Target, field: CropFieldReport,
                               includeUnreportedTiles: Bool = true,
                               language: AdviceLanguage = .tool, gameLanguage: GameLanguage = .eng,
                               reader: CatalogueReader = .shared) async throws -> Self {
        try await previews(crop: input, target: target, field: field, includeUnreportedTiles: includeUnreportedTiles,
                           language: language, gameLanguage: gameLanguage, reader: reader, player: nil).original
    }

    static func previews(crop input: String, target: Target, field: CropFieldReport,
                         includeUnreportedTiles: Bool = true, language: AdviceLanguage = .tool,
                         gameLanguage: GameLanguage = .eng, reader: CatalogueReader, player: PlayerPassage?)
        async throws -> (original: Self, display: String?) {
        let crop = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !crop.isEmpty else { throw MCPError.invalidParams("Choose an English base crop name.") }
        let layout = try field.plan(crop: crop, includeUnreportedTiles: includeUnreportedTiles)
        var care: [String: Value] = ["crop": .string(crop), "target_grade": .string(target.rawValue)]
        if let skill = field.farmingSkill { care["farming_skill"] = .int(skill) }
        if let watered = field.wateredThisStage { care["watered_this_stage"] = .bool(watered) }
        if let pests = field.pestsPresent { care["pests_present"] = .bool(pests) }
        if gameLanguage != .eng { care["language"] = .string(gameLanguage.rawValue) }
        let assessment: (skillStatus: FarmingGuide.SkillStatus, lines: [String], playerLines: [String]?)
        do {
            assessment = try await FarmingLookup.assessment(care, reader: reader, prose: language, player: player)
        } catch {
            try Task.checkCancellation()
            let unavailable = "Crop and skill reference unavailable. Check the grade unlock and care conditions in GreenNote."
            assessment = (.unknown, [language.tools(unavailable)], player.map { [AdviceLanguage.passage($0).tools(unavailable)] })
        }
        func lines(_ copy: AdviceLanguage, care: [String]) -> [String] {
            let heading = copy.tools("%@ · %@", crop, target.title(copy))
            return [heading] + field.report(layout, skillStatus: assessment.skillStatus, language: copy) + care
        }
        let original = CropBreedingAdvice(layout: layout, skillStatus: assessment.skillStatus, lines: lines(language, care: assessment.lines))
        let display = player.flatMap { passage in
            assessment.playerLines.map { lines(.passage(passage), care: $0).joined(separator: "\n") }
        }
        return (original, display)
    }
}

enum CropBreedingLookup {
    private static let position: [String: Value] = [
        "row": ["type": "integer"], "column": ["type": "integer"],
        "state": ["type": "string", "enum": .array(CropFieldReport.Tile.State.allCases.map { .string($0.rawValue) })],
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
    private static let fieldSchema: Value = ["type": "object", "additionalProperties": false,
                                             "required": ["tiles"], "properties": .object(field)]
    private static let grade: Value = ["type": "string", "enum": .array(CropFieldReport.Target.allCases.map { .string($0.rawValue) })]
    private static let reportID: Value = ["type": "string", "format": "uuid"]
    private static let saved: Value = ["type": "object", "additionalProperties": false,
        "required": ["report_id", "name", "crop", "target_grade", "field"], "properties": [
            "report_id": reportID, "name": ["type": "string", "minLength": 1],
            "crop": ["type": "string", "minLength": 1], "target_grade": grade, "field": fieldSchema,
        ]]

    static let tool = Tool(name: "plan_crop_breeding", title: "Plan where to grow Crown crops",
        description: "Without a field, explains how to breed a Crown crop and what to harvest meanwhile. For exact tiles, give a crop and confirmed field, or use one saved_report_id on the selected planet. Mark uncertain tiles unknown. Saved layouts describe an earlier observation. The plan distinguishes whole plants from harvested produce, protects ripe Plump and Strange parents, and checks where to sow or harvest.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "crop": ["type": "string", "minLength": 1, "description": "Choose one English base crop name."],
            "field": fieldSchema, "target_grade": grade, "saved_report_id": reportID,
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let history = Tool(name: "list_crop_field_reports", title: "Find saved Crown beds",
        description: "List confirmed field reports on the selected planet. Give report_id to read the exact observation and facts for a correction.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": ["report_id": reportID]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let record = Tool(name: "record_crop_field_report", title: "Save a confirmed Crown bed",
        description: "Save a field only when the player asks. Use its actual observation time if known. Reuse the same report UUID on retry. For a requested correction pass the exact previous report as replacing. Leave uncertain tiles unknown.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report"],
                      "properties": ["report": saved, "replacing": saved]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let forget = Tool(name: "forget_crop_field_report", title: "Forget a saved Crown bed",
        description: "On request, forget the exact field report the player reviewed. Read its snapshot with list_crop_field_reports first.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report"], "properties": ["report": saved]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let journalTools = [history, record, forget]

    static func run(_ name: String, _ arguments: [String: Value], reader: CatalogueReader,
                    journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> String {
        do {
            if name == tool.name {
                return try await plan(arguments, reader: reader, journal: journal, scope: scope, player: nil).text
            }
            return try await journalReply(name, arguments, journal: journal, scope: scope).text
        } catch CropFieldReport.InvalidReport.future(let stamp) {
            return CropFieldReport.InvalidReport.future(stamp).localizedDescription
        } catch let error as CropFieldReport.InvalidReport {
            throw MCPError.invalidParams(error.localizedDescription)
        }
    }

    static func advice(_ args: [String: Value], reader: CatalogueReader, journal: PlayGoalJournal,
                       scope: PlayGoalScope, showPlayer: Bool) async throws -> (text: String, display: String?) {
        let player = showPlayer ? PlayerPassage.begin() : nil
        do {
            let result = try await plan(args, reader: reader, journal: journal, scope: scope, player: player)
            return (result.text, result.display.flatMap { player?.finish($0) })
        } catch CropFieldReport.InvalidReport.future(let stamp) {
            let original = CropFieldReport.InvalidReport.future(stamp).localizedDescription
            return PlayerPassage.answer(showPlayer: showPlayer) { copy in
                copy.isTool ? original : copy.tools("This field report is dated in the future: %@. Check the recorded time and try again.", stamp)
            }
        } catch let error as CropFieldReport.InvalidReport {
            throw MCPError.invalidParams(error.localizedDescription)
        }
    }

    private static func plan(_ args: [String: Value], reader: CatalogueReader,
                             journal: PlayGoalJournal, scope: PlayGoalScope, player: PlayerPassage?) async throws
        -> (text: String, display: String?) {
        let target = try args["target_grade"].map { value in
            guard case .string(let text) = value, let grade = CropFieldReport.Target(rawValue: text) else {
                throw MCPError.invalidParams("Choose Dreamcrown or Radiant Crown.")
            }
            return grade
        }
        if let id = args["saved_report_id"] {
            guard scope.role != nil, args.keys.allSatisfy({ ["saved_report_id", "target_grade"].contains($0) }) else {
                throw MCPError.invalidParams("Open the planet and choose one saved field, or enter a new crop and field observation.")
            }
            let selectedID = try uuid(id)
            guard let saved = try await journal.read(scope).cropFields.first(where: { $0.id == selectedID }) else {
                throw MCPError.invalidParams("No field report with that ID on this planet.")
            }
            let answer = try await CropBreedingAdvice.previews(crop: saved.crop, target: target ?? saved.target, field: saved.field,
                                                              reader: reader, player: player)
            let original = "Saved bed · \(saved.name) · \(saved.id.uuidString)\nCheck the current field, stock and crop care in game before acting.\n"
            let display = player.flatMap { passage in
                answer.display.map {
                    let copy = AdviceLanguage.passage(passage)
                    return copy.tools("Saved bed · %@", saved.name) + "\n"
                        + copy.tools("Check the current field, stock and crop care in game before acting.") + "\n" + $0
                }
            }
            return (original + answer.original.text, display)
        }
        if args["field"] == nil, args.keys.allSatisfy({ ["crop", "target_grade"].contains($0) }) {
            return try await firstSteps(args, target: target ?? .dreamcrown, reader: reader, player: player)
        }
        guard args.keys.allSatisfy({ ["crop", "field", "target_grade"].contains($0) }), case .string(let crop) = args["crop"],
              case .object(let values) = args["field"], validField(values),
              let report = try? JSONDecoder().decode(CropFieldReport.self, from: JSONEncoder().encode(values)) else {
            throw MCPError.invalidParams("Give one base crop and a field report with confirmed positions, crop grades and any known counts.")
        }
        let answer = try await CropBreedingAdvice.previews(crop: crop, target: target ?? .dreamcrown, field: report, reader: reader,
                                                          player: player)
        return (answer.original.text, answer.display)
    }

    /// The whole route to a Crown crop, for a player who has not described any plots.
    private static func firstSteps(_ args: [String: Value], target: CropFieldReport.Target,
                                   reader: CatalogueReader, player: PlayerPassage?) async throws -> (text: String, display: String?) {
        var care: [String: Value] = ["target_grade": .string(target.rawValue)]
        if let crop = args["crop"] { care["crop"] = crop }
        let reference = try await FarmingLookup.assessment(care, reader: reader, player: player)
        let guide = try await FarmingGuide.load(using: reader)
        func render(_ copy: AdviceLanguage, care: [String]) -> String {
            let parents = [FarmingGuide.Grade.plump, .strange].map {
                guide.plan(grade: $0, skill: nil, watered: nil, pests: nil, prose: copy).target.joined(separator: " · ")
            }
            return ([copy.tools("First grow both parents from the same crop.")] + parents + [
                copy.tools("Then sow that crop’s seeds beside them. One 2×2 bed: ripe Plump, seed / seed, ripe Strange."),
                copy.tools("Harvest Regular and Stunted crops when ripe. Leave one ripe Plump and one ripe Strange plant standing. Picked produce cannot be a parent, but a whole plant can be dug up and moved."),
                copy.tools("This is general advice. For exact tiles, describe the plots around your ripe plants or share a field picture."),
            ] + care).joined(separator: "\n")
        }
        return (render(.tool, care: reference.lines), player.flatMap { passage in
            reference.playerLines.map { render(.passage(passage), care: $0) }
        })
    }

    static func journalReply(_ name: String, _ args: [String: Value], journal: PlayGoalJournal,
                             scope: PlayGoalScope) async throws -> (text: String, display: String) {
        do {
            return try await useJournal(name, args, journal: journal, scope: scope)
        } catch CropFieldReport.InvalidReport.future(let stamp) {
            let display = AdviceLanguage.player.tools("This field report is dated in the future (%@). Check the time before saving it.", stamp)
            return (CropFieldReport.InvalidReport.future(stamp).localizedDescription, display)
        } catch let error as CropFieldReport.InvalidReport {
            throw MCPError.invalidParams(error.localizedDescription)
        }
    }

    private static func useJournal(_ toolName: String, _ args: [String: Value], journal: PlayGoalJournal,
                                   scope: PlayGoalScope) async throws -> (text: String, display: String) {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the planet that owns this field report.") }
        let copy = AdviceLanguage.player
        let missing = "No field report with that ID on this planet."
        let noReport = copy.tools("I couldn’t find that saved field report on this planet.")
        func summary(_ report: CropFieldReport.Saved) -> String {
            "\(report.name) · \(report.playerProvenance)"
        }
        switch toolName {
        case history.name:
            guard args.keys.allSatisfy({ $0 == "report_id" }) else { throw MCPError.invalidParams("Use an exact field report UUID.") }
            let reports = try await journal.read(scope).cropFields.reversed()
            if let value = args["report_id"] {
                let id = try uuid(value)
                guard let report = reports.first(where: { $0.id == id }) else { return (missing, noReport) }
                let tiles = report.field.tiles.map { tile in
                    let state = switch tile.state {
                    case .empty: copy.tools("Empty")
                    case .growing: copy.tools("Growing")
                    case .ripe: copy.tools("Ripe")
                    case .untilled: copy.tools("Untilled")
                    case .unknown: copy.tools("Unknown")
                    }
                    return ([tile.position.title(copy), state] + [tile.crop, tile.grade?.title(copy)].compactMap { $0 }).joined(separator: " · ")
                }
                return (String(decoding: try JSONEncoder().encode(report), as: UTF8.self),
                        ([summary(report)] + tiles).joined(separator: "\n"))
            }
            if reports.isEmpty {
                let message = "No saved Crown beds on this planet."
                return (message, copy.tools(message))
            }
            return (reports.map { "\($0.name) · \($0.provenance) · \($0.id.uuidString)" }.joined(separator: "\n"),
                    reports.map(summary).joined(separator: "\n"))
        case record.name:
            guard args.keys.allSatisfy({ ["report", "replacing"].contains($0) }) else {
                throw MCPError.invalidParams("Give a confirmed field report and its exact previous snapshot for a correction.")
            }
            let report = try savedReport(args["report"])
            let previous = try args["replacing"].map { try savedReport($0) }
            try await journal.saveCropField(report, replacing: previous, in: scope)
            let undo = if previous != nil {
                copy.tools("Ask me to correct the report again if the layout or another detail was wrong.")
            } else {
                copy.tools("Ask me to remove this field report to take it back.")
            }
            return ("Saved \(report.name) · \(report.provenance) · \(report.id.uuidString)",
                    copy.tools("Saved · %@", summary(report)) + "\n" + undo)
        case forget.name:
            guard args.keys.allSatisfy({ $0 == "report" }) else { throw MCPError.invalidParams("Give the exact field report to forget.") }
            let report = try savedReport(args["report"])
            let removed = try await journal.forgetCropField(report, in: scope)
            return removed
                ? ("Forgot \(report.name).", copy.tools("Removed the saved field report for %@. To add it again, describe the field you observed.", report.name))
                : (missing, noReport)
        default:
            throw MCPError.invalidParams("Choose a Crown bed tool.")
        }
    }

    private static func savedReport(_ value: Value?) throws -> CropFieldReport.Saved {
        guard case .object(let values) = value, CropFieldReport.Saved.fields.isSuperset(of: values.keys),
              case .object(let layout) = values["field"], validField(layout),
              let report = try? JSONDecoder().decode(CropFieldReport.Saved.self, from: JSONEncoder().encode(values)) else {
            throw MCPError.invalidParams("Give a field report with a UUID, name, crop, target and confirmed layout.")
        }
        return report
    }

    private static func uuid(_ value: Value) throws -> UUID {
        guard case .string(let text) = value, let id = UUID(uuidString: text) else {
            throw MCPError.invalidParams("Use the exact field report UUID.")
        }
        return id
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
