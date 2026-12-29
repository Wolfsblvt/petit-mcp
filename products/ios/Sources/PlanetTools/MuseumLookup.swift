import Foundation
import MCP
import PlanetCore

enum MuseumLookup {
    private static let reportFields: [String: Value] = [
        "creature": ["type": "string"], "mark": ["type": "string", "enum": ["donated", "not_donated"]],
        "source": ["type": "string", "enum": ["player_report", "screenshot"]],
        "observed_at": ["type": "string", "format": "date-time"]]
    private static let entrySchema: Value = ["type": "object", "additionalProperties": false,
        "required": ["creature", "mark", "source", "observed_at"], "properties": .object(reportFields)]

    static let preview = Tool(name: "plan_museum_donations", title: "Match a reviewed Omni-Gallery report",
        description: "Match visible or typed donation marks locally to unique public creature names or IDs. Return matched rows, unresolved names and conflicting duplicate rows for review. No marks are saved by this operation.",
        inputSchema: ["type": "object", "required": ["entries"], "additionalProperties": false,
            "properties": ["language": CatalogueLanguage.schema, "entries": ["type": "array", "minItems": 1, "items": entrySchema]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))
    static let list = Tool(name: "list_museum_donations", title: "Read my dated Omni-Gallery marks",
        description: "Read the selected planet’s explicit donation observations. Missing marks are unknown; discovery totals do not prove donation.",
        inputSchema: ["type": "object", "additionalProperties": false],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let record = Tool(name: "record_museum_donations", title: "Save a confirmed Omni-Gallery mark",
        description: "When asked, record a confirmed donated or not_donated mark from a player report or screenshot. Use an exact public creature ID or unambiguous game name with language and the observation's actual timestamp. Omitted creatures stay unknown.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["entries"],
            "properties": ["language": CatalogueLanguage.schema, "entries": ["type": "array", "minItems": 1, "items": entrySchema], "confirm_conflict": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static let forget = Tool(name: "forget_museum_donation", title: "Forget a saved donation mark",
        description: "When asked, remove the exact confirmed donation mark shown by list_museum_donations, leaving discovery notes intact.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["creature_id", "observed_at"],
            "properties": ["creature_id": ["type": "string"], "observed_at": ["type": "string"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    private static let reportsSchema: Value = ["type": "array", "minItems": 1, "maxItems": 12, "items": [
        "type": "object", "additionalProperties": false, "required": ["reports"], "properties": [
            "reports": ["type": "object", "minProperties": 1, "maxProperties": 500,
                        "additionalProperties": ["type": "string", "enum": ["donated", "not_donated"]]],
            "observed_at": ["type": "string", "format": "date-time"], "source": reportFields["source"]!]]]

    static let plan = Tool(name: "plan_saved_museum_donations", title: "Plan an Omni-Gallery donation trip",
        description: "Which fish am I still missing? Compare saved marks and optional reports with the public directory. Show progress by hall and exhibit. Only explicit not_donated marks become targets. Unmarked creatures stay unknown. Set name_unmarked only when the player asks for names, as these may include unseen creatures.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": .object(CreatureOutingTool.conditionFields.merging([
                        "query": ["type": "string", "minLength": 1], "include_vignettes": ["type": "boolean"],
                        "name_unmarked": ["type": "boolean"], "language": CatalogueLanguage.schema,
                        "reports": reportsSchema
                      ]) { _, new in new })],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    private static func observations(_ value: Value?) throws -> [GalleryProgress.Observation] {
        guard let value else { return [] }
        guard case .array(let rows) = value, (1...12).contains(rows.count) else {
            throw MCPError.invalidParams("Give 1 to 12 reports.")
        }
        var result: [GalleryProgress.Observation] = []
        for row in rows {
            guard case .object(let fields) = row, fields.keys.allSatisfy(["reports", "observed_at", "source"].contains),
                  case .object(let marks) = fields["reports"], (1...500).contains(marks.count),
                  case .string(let source) = fields["source"] ?? .string("player_report"),
                  MuseumDonation.Source(rawValue: source) != nil else {
                throw MCPError.invalidParams("Give marks by creature name or ID, with a source and time when known.")
            }
            var date: Date?
            if let value = fields["observed_at"] {
                guard case .string(let stamp) = value, let observed = PlanetReading.instant(stamp) else {
                    throw MCPError.invalidParams("Give the observation time with a UTC offset.")
                }
                date = observed
            }
            for (label, value) in marks {
                guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      case .string(let raw) = value, let mark = MuseumDonation.Mark(rawValue: raw) else {
                    throw MCPError.invalidParams("Use donated or not_donated for each named creature.")
                }
                result.append(.init(label: label, mark: mark, date: date))
            }
        }
        return result
    }

    private enum MatchGap {
        case creature(String, [String])
        case duplicate(String)

        func line(copy: AdviceLanguage) -> String {
            switch self {
            case .creature(let query, let choices):
                choices.isEmpty ? copy.tools("Unresolved creature: %@", query)
                    : copy.tools("Which creature is “%@”? %@", query, copy.names(choices))
            case .duplicate(let id): copy.tools("Resolve duplicate marks for %@", id)
            }
        }
    }

    static func previewReport(_ arguments: [String: Value], role: PlanetReading.Role, reader: CatalogueReader,
                              sample: Bool, showPlayer: Bool) async throws -> (text: String, display: String?) {
        let result = try await matchedMarks(arguments, role: role, reader: reader, sample: sample, writing: false)
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            (result.matches.map { $0.report(names: .init(), copy: copy) } + result.gaps.map { $0.line(copy: copy) }
                + [copy.tools("Review these exact observations before saving. Other creatures are unknown.")]).joined(separator: "\n")
        }
    }

    private static func matchedMarks(_ arguments: [String: Value], role: PlanetReading.Role, reader: CatalogueReader,
                                     sample: Bool, writing: Bool) async throws
        -> (matches: [MuseumDonation], gaps: [MatchGap], confirm: Bool) {
        guard arguments.keys.allSatisfy((writing ? ["entries", "confirm_conflict", "language"] : ["entries", "language"]).contains),
              case .array(let rows) = arguments["entries"], !rows.isEmpty,
              case .bool(let confirm) = arguments["confirm_conflict"] ?? .bool(false) else {
            throw MCPError.invalidParams("Give reviewed donation observation entries.")
        }
        let language = try CatalogueLanguage.read(arguments["language"])
        let directory = sample ? try CreatureGuide.sample().directory : try await CreatureGuide.loadDirectory(using: reader, language: language)
        var matches: [MuseumDonation] = []
        var gaps: [MatchGap] = []
        for row in rows {
            guard case .object(let fields) = row, fields.count == 4,
                  case .string(let query) = fields["creature"], case .string(let raw) = fields["mark"],
                  let mark = MuseumDonation.Mark(rawValue: raw), case .string(let origin) = fields["source"],
                  let source = MuseumDonation.Source(rawValue: origin), case .string(let stamp) = fields["observed_at"],
                  let at = PlanetReading.instant(stamp) else {
                throw MCPError.invalidParams("Each entry needs a creature, visible mark, observation source and timestamp.")
            }
            let candidates = directory.museumCandidates(query)
            guard candidates.count == 1, let creature = candidates.first else {
                let choices = candidates.map { "\($0.title) [\($0.id)]" }
                gaps.append(.creature(query, choices))
                continue
            }
            matches.append(MuseumDonation(role: role, creature: creature, mark: mark, source: source, at: at))
        }
        for (id, entries) in Dictionary(grouping: matches, by: \.id) where entries.count > 1 { gaps.append(.duplicate(id)) }
        return (matches, gaps, confirm)
    }

    static func report(_ plan: PlayGoals, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        let marks = plan.museumDonations
        return ([copy.tools("%@ marked donated · %@ marked not donated. Other creatures are unknown.", marks.filter { $0.mark == .donated }.count, marks.filter { $0.mark == .notDonated }.count)] + marks.map { $0.report(names: names, copy: copy) }).joined(separator: "\n")
    }

    static func run(_ name: String, arguments: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope, reader: CatalogueReader, sample: Bool, copy: AdviceLanguage = .tool) async throws
        -> (text: String, display: String?) {
        guard let role = scope.role else { throw MCPError.invalidParams("Open the planet you want to review.") }
        let saved = try await journal.read(scope)
        let player = AdviceLanguage.player
        if name == list.name {
            guard arguments.isEmpty else { throw MCPError.invalidParams("Open the selected planet’s donation list.") }
            return (report(saved, names: await reader.displayNames(), copy: copy), nil)
        }
        if name == forget.name {
            guard arguments.count == 2, case .string(let id) = arguments["creature_id"],
                  case .string(let at) = arguments["observed_at"],
                  let entry = saved.museumDonations.first(where: { $0.id == id && $0.observedAt == at }) else {
                throw MCPError.invalidParams("Review the current mark with list_museum_donations first.")
            }
            try await journal.forgetMuseumDonation(entry, in: scope)
            return ("Forgot the donation mark for \(entry.name). Donation status is unknown.",
                    player.tools("Removed the saved donation mark for %@. Its donation status is unknown. To add it again, report the mark from the Omni-Gallery.", entry.name))
        }
        if name == preview.name {
            return try await previewReport(arguments, role: role, reader: reader, sample: sample, showPlayer: false)
        }
        if name == record.name {
            let result = try await matchedMarks(arguments, role: role, reader: reader, sample: sample, writing: true)
            guard result.gaps.isEmpty else { throw MCPError.invalidParams(result.gaps.map { $0.line(copy: .tool) }.joined(separator: "\n")) }
            let written = try await journal.recordMuseumDonationMarks(result.matches, in: scope, confirmConflict: result.confirm)
            let count = written.count
            let summary = player.tools("Donation marks saved: %@ of %@. Existing marks from the same time or later were kept.",
                                       player.number(count), player.number(result.matches.count))
            let undo = count > 0 ? [player.tools("Ask me to review the saved donation marks, then name the one you want to correct or remove.")] : []
            let display = [summary] + written.map { $0.report(names: .init(), copy: player) } + undo
            return ("Saved \(count) of \(result.matches.count) marks. Same or newer saved marks retained.", display.joined(separator: "\n"))
        }
        var options = arguments
        let reports = try observations(options.removeValue(forKey: "reports"))
        let language = try CatalogueLanguage.read(options.removeValue(forKey: "language"))
        guard case .bool(let names) = options.removeValue(forKey: "name_unmarked") ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for name_unmarked.")
        }
        let filters = try CreatureOutingTool.selection(options, role: role)
        let guide = sample ? try CreatureGuide.sample() : try await CreatureGuide.load(using: reader, language: language, copy: copy)
        let gallery = GalleryProgress(directory: guide.directory, saved: saved.museumDonations,
                                      reports: reports, language: language, nameUnmarked: names, copy: copy)
        let targets = gallery.targets.filter {
            filters.query.isEmpty || [$0.title, $0.english].contains { $0.localizedStandardContains(filters.query) } || $0.id == filters.query
        }
        let outing = guide.outing(targets: targets, conditions: filters.conditions)
        var lines = [report(saved, names: copy.usesLocalizedProse ? await reader.displayNames() : .init(), copy: copy)] + gallery.lines
        if let clock = filters.clock { lines.insert(clock.line(copy: copy), at: 0) }
        if !reports.isEmpty { lines.insert(copy.tools("Saved marks before this comparison"), at: 0) }
        if let notice = guide.directory.offlineNotice { lines.append(notice) }
        if let notice = guide.isletNotice { lines.append(notice) }
        if gallery.targets.isEmpty {
            lines.append(copy.tools("Nothing is marked not donated, so there is no trip yet. Use find_what_to_catch for what is out now, then ask which of those the gallery still lacks."))
        }
        for creature in outing.targets {
            let stack = saved.recordedIngredients.first { $0.itemID == creature.id }
            lines.append(creature.title + " · " + creature.clues(copy: copy))
            if let stack {
                let check = saved.countWarning(stack, ingredientID: creature.id, ingredientName: creature.title, copy: copy)
                lines.append(copy.tools("%@ counted · %@ · %@. ", stack.quantity, stack.sourceLabel(copy: copy), copy.stamp(stack.observedAt)) +
                             (check ?? copy.tools("Check bag before catching.")))
            } else { lines.append(copy.tools("No comparable bag count. Check in game.")) }
        }
        for stop in outing.stops { lines.append(stop.title + " · " + stop.summary(for: filters.conditions, copy: copy)) }
        if let later = outing.later { lines.append(later.suggestion(copy: copy)) }
        if filters.includeVignettes && !sample && !outing.targets.isEmpty {
            do {
                let table = try await reader.referenceTable("vignettes")
                lines += table.vignetteLeads(for: outing.targets).map { copy.tools("%@ · May attract %@", $0.name, copy.names($0.creatures.map(\.title))) }
            } catch { try Task.checkCancellation(); lines.append(copy.tools("Vignette attraction reference unavailable.")) }
        }
        lines.append(copy.tools("Catch and donation remain separate. Verify access, bag and game conditions before visiting."))
        return (lines.joined(separator: "\n"), nil)
    }
}
