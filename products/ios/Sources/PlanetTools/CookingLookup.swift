import Foundation
import MCP
import PlanetCore

enum CookingLookup {
    private static let count: Value = ["type": "integer", "minimum": 0]
    private static let label: Value = ["type": "string", "minLength": 1, "maxLength": 300]
    private static let id: Value = ["type": "string", "pattern": "^[a-zA-Z0-9_-]{1,80}$"]
    private static let flag: Value = ["type": "boolean"]
    private static let cookware: Value = ["type": "array", "items": ["type": "string", "minLength": 1, "maxLength": 100]]
    private static let dish: Value = ["type": "object", "additionalProperties": false, "properties": [
        "proficiency_percent": ["type": "integer", "minimum": 0, "maximum": 100],
        "proficiency_tier": ["type": "integer", "minimum": 1, "maximum": 4],
        "cooked_today": count, "daily_cap_reached": flag, "remaining_today": count
    ]]

    private static let record = Tool(name: "record_cooking_report", title: "Remember a cooking report",
        description: "Save a confirmed screenshot transcription or typed cooking report for this planet. Use the actual capture time with UTC offset, a stable report ID, and exact recipe IDs in dishes. Omit unreadable fields. Supply game_day only if the player confirmed the game day. Use correct only to replace that exact earlier report after confirmation. Save learned cookbook marks separately.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report"], "properties": [
            "correct": flag,
            "report": ["type": "object", "additionalProperties": false, "required": ["report_id", "observed_at"], "properties": [
                "report_id": id, "observed_at": ["type": "string", "format": "date-time"],
                "source": ["type": "string", "enum": ["player_report", "screenshot"]],
                "chef_level": ["type": "integer", "minimum": 1], "chef_xp": count, "chef_xp_target": count,
                "chef_xp_basis": ["type": "string", "enum": ["into_level", "cumulative", "displayed_unknown"]],
                "learned_total": count, "cooked_total": count, "proficient_total": count, "game_day": label,
                "repeat_xp_cap_reached": flag, "cookware": cookware, "locked_cookware": cookware, "milestone_notes": label,
                "dishes": ["type": "object", "maxProperties": 200, "propertyNames": ["pattern": "^recipe\\.[0-9]+$"],
                           "additionalProperties": dish]
            ]]
        ]], annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    private static let list = Tool(name: "list_cooking_reports", title: "Read saved cooking reports",
        description: "Return this planet’s dated reports, including historical or unknown-day counters. This works offline.",
        inputSchema: ["type": "object", "additionalProperties": false],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    private static let forget = Tool(name: "forget_cooking_report", title: "Forget a cooking report",
        description: "Remove the exact saved report ID from this planet on request.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report_id"], "properties": ["report_id": id]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    private static let reservesSchema: Value = ["type": "object", "additionalProperties": count]

    private static let plan = Tool(name: "plan_cooking_progress", title: "What should I cook to reach my next Chef Level?",
        description: "Use the planet’s Chef XP, proficiency, learned marks and bag counts for a plan to Banquets or another Chef Level. To apply daily counters, give the confirmed game server or reported reset in clock, or pass a confirmed game_day label. Reserve scarce or promised supplies with set_aside by exact ingredient ID. Each rotation uses one budget. For more recipes, reuse the returned continuation fields with the same plan inputs. With a clock, keep previous_game_day_start to restart the shortlist when the game day changes.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "game_day": label, "target_level": ["type": "integer", "minimum": 1, "maximum": 10],
            "clock": ["type": "object", "additionalProperties": false, "properties": .object(BeforeResetLookup.clockFields)],
            "set_aside": reservesSchema, "offset": count,
            "previous_game_day_start": ["type": "string", "format": "date-time"]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    private static let quest = Tool(name: "resolve_quest_dish", title: "Which cooking recipe does this quest mean?",
        description: "Find a dish for every named ingredient, e.g. egg and tomato, even without a title. Pass ingredient_clue as a list and dish_clue as the player's words. Use the catalogue language of the clues. Compare a remembered dish name with recipe cards. Use memo_query for a Memo title or a feature that explicitly requires one. Add an ingredient clue or a visible slot grade such as stellar. If both are given, look for a slot that matches both. Exact title and Memo evidence keep precedence. Include the reported Dough reward and exact ingredient IDs to set aside when useful. Candidate matches do not record recipe knowledge.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["dish_clue"], "properties": [
            "dish_clue": label, "memo_query": label, "ingredient_clue": ["oneOf": .array([label, ["type": "array", "minItems": 1, "maxItems": 5, "items": label]])],
            "language": CatalogueLanguage.schema, "ingredient_grade": label, "set_aside": reservesSchema,
            "order_reward_dough": count,
            "chef_level": ["type": "integer", "minimum": 1,
                           "description": "Give only a level the player states. Otherwise the dated level in their latest saved cooking report is named and used."]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let tools = [record, list, forget, plan, quest]

    static func run(_ name: String, args: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope, recipes: RecipeGuide, showTranslation: Bool) async throws -> (text: String, display: String?) {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the planet whose cooking progress you want to use.") }
        switch name {
        case record.name:
            guard args.keys.allSatisfy({ ["report", "correct"].contains($0) }),
                  case .object(let payload) = args["report"], case .bool(let correct) = args["correct"] ?? .bool(false),
                  let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any],
                  let report = try? CookingReport.decodeReport(object), report.valid else {
                throw MCPError.invalidParams("Provide a confirmed dated cooking report, exact recipe IDs and consistent counters.")
            }
            do {
                let accepted = try await journal.recordCooking(report, correct: correct, in: scope)
                func receipt(copy: AdviceLanguage) -> String {
                    let date = report.instant.map { copy.usesLocalizedProse ? copy.stamp($0) : report.observedAt } ?? report.observedAt
                    return accepted ? copy.tools("Saved cooking report %@ · %@.", report.reportID, date) :
                        copy.tools("A different report has ID %@. Read it first, then use correct after confirmation to replace it.", report.reportID)
                }
                guard showTranslation else { return (receipt(copy: .tool), nil) }
                let player = AdviceLanguage.player
                let display: String
                if accepted {
                    let names = await recipes.displayNames()
                    display = [player.tools("Cooking report saved."), report.playerSummary(names: names),
                               player.tools("Ask me to correct or remove this report if the figures were wrong.")].joined(separator: "\n")
                } else {
                    display = player.tools("A different cooking report is already saved for this entry. Which report should I keep?")
                }
                return (receipt(copy: .tool), display)
            } catch let error as CookingReportError { throw MCPError.invalidParams(error.localizedDescription) }
        case list.name:
            guard args.isEmpty else { throw MCPError.invalidParams("Open this planet to list its saved reports.") }
            let reports = try await journal.read(scope).cookingReports.sorted { $0.reportID < $1.reportID }
            if reports.isEmpty {
                func empty(copy: AdviceLanguage) -> String { copy.tools("No cooking reports saved for this planet.") }
                return (empty(copy: .tool), showTranslation ? empty(copy: .player) : nil)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let text = String(decoding: try encoder.encode(reports), as: UTF8.self)
            guard showTranslation else { return (text, nil) }
            let names = await recipes.displayNames()
            return (text, reports.map { $0.playerSummary(names: names) }.joined(separator: "\n\n"))
        case forget.name:
            guard args.count == 1, case .string(let id) = args["report_id"], CookingReport.validID(id) else {
                throw MCPError.invalidParams("Supply the saved cooking report ID.")
            }
            let removed = try await journal.forgetCooking(id, in: scope)
            func receipt(copy: AdviceLanguage) -> String {
                removed ? copy.tools("Forgot cooking report %@.", id) : copy.tools("No cooking report has ID %@.", id)
            }
            let display = AdviceLanguage.player.tools(removed
                ? "Cooking report removed. Tell me the dated figures to add it back."
                : "I found no matching cooking report to remove.")
            return (receipt(copy: .tool), showTranslation ? display : nil)
        case plan.name:
            let args = BeforeResetLookup.homeClock(args, role: scope.role)
            guard args.keys.allSatisfy({ ["game_day", "clock", "target_level", "set_aside", "offset",
                                          "previous_game_day_start"].contains($0) }),
                  case .int(let target) = args["target_level"] ?? .int(8), (1...10).contains(target),
                  case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
                throw MCPError.invalidParams("Choose a target Chef Level from 1 to 10 and a nonnegative offset.")
            }
            let day = try optionalLabel(args, "game_day")
            let clock: BeforeResetGuide?
            if let value = args["clock"] {
                guard case .object(let fields) = value, day == nil else {
                    throw MCPError.invalidParams("Choose a game clock or a confirmed game-day label.")
                }
                let selected = try BeforeResetLookup.clockPlan(fields, at: .now)
                guard selected.gameDayStart != nil else {
                    throw MCPError.invalidParams("Choose the game server or give the next reset time shown in game with its time zone offset.")
                }
                clock = selected
            } else { clock = nil }
            let previousDay = try BeforeResetLookup.time(args["previous_game_day_start"], label: "previous game-day start")
            guard previousDay == nil || (clock != nil && offset > 0) else {
                throw MCPError.invalidParams("Use the returned continuation fields with a game clock, or start a fresh cooking plan.")
            }
            let saved = try await journal.read(scope)
            let (named, note) = await recipes.naming(saved)
            let page = try await recipes.cookingProgressPage(in: named, gameDay: day, target: target,
                                                           reserving: reserves(args), offset: offset, clock: clock,
                                                           previousGameDayStart: previousDay)
            var display: String?
            if showTranslation {
                let language = GameLanguage.selected.rawValue
                let (playerPlan, playerNote) = await recipes.naming(saved, language: language, copy: .player)
                let playerClock = clock.map { BeforeResetGuide(now: $0.now, server: $0.server, localZone: $0.localZone,
                    reportedReset: $0.usedReportedReset ? $0.reset : nil, language: .player) }
                let shown = try? await recipes.cookingProgressPage(in: playerPlan, gameDay: day, target: target,
                    reserving: reserves(args), offset: offset, clock: playerClock, previousGameDayStart: previousDay,
                    language: language, copy: .player)
                try Task.checkCancellation()
                display = shown.map { result in
                    let next = result.nextOffset == nil ? "" : "\n\n" + AdviceLanguage.player.tools("Ask Sprout for more recipes with these choices.")
                    return noted(result.text, playerNote) + next
                }
            } else { display = nil }
            guard let next = page.nextOffset else { return (noted(page.text, note), display) }
            var continuation: [String: Value] = ["offset": .int(next)]
            if let dayStart = page.gameDayStart {
                continuation["previous_game_day_start"] = .string(PlanetReading.exportTimestamp(dayStart))
            }
            let fields = String(decoding: try JSONEncoder().encode(continuation), as: UTF8.self)
            return (noted(page.text, note) + "\n\nFor more recipes, reuse these fields with the same plan inputs.\n" + fields, display)
        case quest.name:
            guard args.keys.allSatisfy({ ["dish_clue", "memo_query", "ingredient_clue", "language", "ingredient_grade", "set_aside", "order_reward_dough", "chef_level"].contains($0) }),
                  let clue = try optionalLabel(args, "dish_clue") else {
                throw MCPError.invalidParams("Supply the quest dish clue.")
            }
            let reward: Int?
            if let value = args["order_reward_dough"] {
                guard case .int(let amount) = value, amount >= 0 else { throw MCPError.invalidParams("Use a nonnegative Dough reward.") }
                reward = amount
            } else { reward = nil }
            var statedLevel: Int?
            if let value = args["chef_level"] {
                guard case .int(let level) = value, level >= 1 else { throw MCPError.invalidParams("Use a positive Chef Level.") }
                statedLevel = level
            }
            let saved = try await journal.read(scope)
            let (named, note) = await recipes.naming(saved)
            let ingredients: [String]
            if case .array(let rows) = args["ingredient_clue"] {
                guard (1...5).contains(rows.count) else { throw MCPError.invalidParams("Give one to five ingredients.") }
                ingredients = try rows.map { value in
                    guard case .string(let name) = value, CookingReport.validLabel(name) else {
                        throw MCPError.invalidParams("Give each ingredient by name.")
                    }
                    return name
                }
            } else {
                ingredients = try [optionalLabel(args, "ingredient_clue")].compactMap { $0 }
            }
            let answer = try await recipes.questDish(clue, memoQuery: optionalLabel(args, "memo_query"),
                                                    ingredients: ingredients, language: CatalogueLanguage.read(args["language"]),
                                                    ingredientGrade: optionalLabel(args, "ingredient_grade"), reward: reward,
                                                    chefLevel: statedLevel, in: named, reserving: reserves(args))
            guard showTranslation else { return (noted(answer, note), nil) }
            let language = GameLanguage.selected.rawValue
            let (playerPlan, playerNote) = await recipes.naming(saved, language: language, copy: .player)
            let shown = try? await recipes.questDish(clue, memoQuery: optionalLabel(args, "memo_query"),
                ingredients: ingredients, language: language, ingredientGrade: optionalLabel(args, "ingredient_grade"),
                reward: reward, chefLevel: statedLevel, in: playerPlan, reserving: reserves(args), copy: .player)
            try Task.checkCancellation()
            return (noted(answer, note), shown.map { noted($0, playerNote) })
        default: throw MCPError.invalidParams("Unknown cooking operation.")
        }
    }

    /// Say once, ahead of the answer, that some stacks keep their catalogue ID because the public name list was down.
    static func noted(_ text: String, _ note: String?) -> String {
        note.map { $0 + "\n" + text } ?? text
    }

    private static func optionalLabel(_ args: [String: Value], _ field: String) throws -> String? {
        guard let value = args[field] else { return nil }
        guard case .string(let label) = value, CookingReport.validLabel(label) else {
            throw MCPError.invalidParams("Use a nonempty label for \(field).")
        }
        return label
    }

    private static func reserves(_ args: [String: Value]) throws -> [String: Int] {
        guard case .object(let rows) = args["set_aside"] ?? .object([:]) else {
            throw MCPError.invalidParams("Set aside ingredients by exact public ingredient ID and quantity.")
        }
        var counts: [String: Int] = [:]
        for (id, value) in rows {
            guard RecipeGuide.isGatheringItemID(id), case .int(let count) = value, count >= 0 else {
                throw MCPError.invalidParams("Set aside ingredients by exact public ingredient ID and nonnegative quantity.")
            }
            counts[id] = count
        }
        return counts
    }
}
