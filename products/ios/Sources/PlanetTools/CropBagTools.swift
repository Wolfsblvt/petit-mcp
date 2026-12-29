import Foundation
import MCP
import PlanetCore

enum CropBagTools {
    static let reservedGoals: Value = [
        "type": "array", "items": ["type": "string", "format": "uuid"],
        "description": "Pack once for these open recipe or gift goals, even when skipped or outside the visit. Does not schedule them."
    ]

    static func reservations(_ value: Value?, in plan: PlayGoals) throws -> Set<UUID> {
        let ids = try LocalPlanetSession.openGoalIDs(value, in: plan)
        guard ids.isSubset(of: Set(plan.openPackingGoals.map(\.id))) else {
            throw MCPError.invalidParams("Only open recipes and gift visits can be packed.")
        }
        return ids
    }

    static let homeOnly: Value = ["type": "boolean", "description": "Use only home bids for this sale, without visiting buyers."]
    static let skipBuyers: Value = ["type": "array", "items": ["type": "string", "minLength": 1],
                                    "description": "Exact buyer Star Codes to ignore for this sale only."]
    static let harvestSchema: Value = [
        "type": "array", "minItems": 1, "maxItems": 100, "items": [
            "type": "object", "additionalProperties": false, "required": ["crop", "quantity"],
            "properties": ["crop": ["type": "string", "minLength": 1], "quantity": ["type": "integer", "minimum": 1]],
        ],
    ]

    static func harvestStacks(_ value: Value) throws -> [HarvestStack] {
        guard case .array(let rows) = value, (1...100).contains(rows.count) else {
            throw MCPError.invalidParams("Supply 1 to 100 harvest stacks.")
        }
        return try rows.map { row in
            guard case .object(let fields) = row, fields.count == 2, case .string(let crop) = fields["crop"],
                  !crop.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .int(let quantity) = fields["quantity"], quantity > 0 else {
                throw MCPError.invalidParams("Each stack needs a crop and a positive whole quantity.")
            }
            return HarvestStack(crop: crop, quantity: quantity)
        }
    }

    static func travel(_ arguments: [String: Value]) throws -> SaleTravel {
        guard case .bool(let home) = arguments["home_only"] ?? .bool(false),
              case .array(let codes) = arguments["skip_buyer_codes"] ?? .array([]) else {
            throw MCPError.invalidParams("Use true or false for home_only and an array of Star Codes for skip_buyer_codes.")
        }
        var skipped = Set<String>()
        for value in codes {
            guard case .string(let code) = value, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Supply a nonempty Star Code for each buyer to skip.")
            }
            skipped.insert(code)
        }
        return SaleTravel(homeOnly: home, skipped: skipped)
    }

    static let keepSchema: Value = ["type": "object", "additionalProperties": ["type": "integer", "minimum": 0]]

    static func quantitiesToKeep(_ value: Value?) throws -> [String: Int] {
        guard case .object(let values) = value ?? .object([:]) else {
            throw MCPError.invalidParams("Use keep quantities by exact market ID.")
        }
        return try values.mapValues { value in
            guard case .int(let count) = value, count >= 0 else { throw MCPError.invalidParams("Use nonnegative whole quantities.") }
            return count
        }
    }

    static let list = Tool(name: "get_crop_bag", title: "What’s in my backpack?",
        description: "Read this planet’s dated backpack counts, including crop market grades, catalogue ingredients and gifts, and personally named items. Personal labels do not establish crafting or sale eligibility. Ask for a new count when a recipe or gift may have used a stack.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": ["language": CatalogueLanguage.schema]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let sale = Tool(name: "plan_bag_sale", title: "What surplus could I sell at the home shop?",
        description: "Compare this planet’s counts against the device shop and board (no planet ID). Pack each recipe goal’s saved batch and one gift per goal in Next up. Pass keep as minimum totals by exact market ID, including packed units. Set reserve_visit false only to ignore planned goals on request. Supply target_dough to sell the fewest surplus units for that amount. Set include_weeks to also check the public Greenmarket calendar for counted crops. For general Dough tips use search_game_guides.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "reserve_visit": ["type": "boolean", "default": true],
            "include_weeks": ["type": "boolean"],
            "reserve_goal_ids": reservedGoals,
            "target_dough": ["type": "integer", "minimum": 1],
            "home_only": homeOnly, "skip_buyer_codes": skipBuyers,
            "available_minutes": LocalPlanetSession.visitMinutesSchema,
            "skip_goal_ids": LocalPlanetSession.skippedGoalsSchema,
            "first_goal_id": LocalPlanetSession.firstGoalSchema,
            "visit_estimates": LocalPlanetSession.visitEstimatesSchema,
            "keep": keepSchema]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let normalPrices = Tool(name: "get_normal_sell_prices", title: "What are these worth at normal prices?",
        description: "Rank stacks by the catalogue's normal sell price. Use it when no live Starmigo price is saved or the player asks what something normally sells for. Give harvest as in-game names or exact IDs with quantities, or leave it out to price this planet's recorded bag surplus. The bag keeps one cook of each learned dish and what open goals need, and any minimum totals passed in keep by exact ID. Says that today's shop or a buyer may pay differently.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "harvest": harvestSchema, "keep": keepSchema]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let change = Tool(name: "change_crop_bag", title: "Record crop counts or forget a count",
        description: "Use exact market IDs and absolute counts reported by the player. Record multiple crops together with additional_counts. Zero is a known count. Forget one item at a time. For a single ingredient or gift, use its catalogue item_id and pass its saved goal ID as recipe_goal_id.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["action", "item_id"],
            "properties": ["action": ["type": "string", "enum": ["record", "forget"]], "item_id": ["type": "string"],
                           "name": ["type": "string"], "quantity": ["type": "integer", "minimum": 0],
                           "additional_counts": ["type": "array", "items": [
                               "type": "object", "additionalProperties": false, "required": ["item_id", "quantity"],
                               "properties": ["item_id": ["type": "string"], "name": ["type": "string"],
                                              "quantity": ["type": "integer", "minimum": 0]]]],
                           "recipe_goal_id": ["type": "string", "format": "uuid"]]],
        annotations: .init(readOnlyHint: false, openWorldHint: false))

    static let named = Tool(name: "record_named_bag_counts", title: "Record counts by the names the game shows",
        description: "Save checked counts by displayed name. Names are matched on this device. Unclear and conflicting names stay unrecorded. Zero is a known count. For a screenshot, give source screenshot and its capture time. For a dated player report of Dough alone, give observed_at. Older Dough remains in history, and other older stacks leave newer counts alone.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["readings"], "properties": [
            "language": CatalogueLanguage.schema, "readings": ["type": "array", "minItems": 1, "maxItems": 500, "items": [
                "type": "object", "additionalProperties": false, "required": ["name", "quantity"],
                "properties": ["name": ["type": "string", "minLength": 1, "maxLength": 300],
                               "quantity": ["type": "integer", "minimum": 0]]]],
            "source": ["type": "string", "enum": ["player_report", "screenshot"]],
            "observed_at": ["type": "string", "format": "date-time"]]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, openWorldHint: true))

    static func recordNamed(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                            reader: CatalogueReader) async throws -> (text: String, display: String) {
        guard Set(arguments.keys).isSubset(of: ["readings", "source", "observed_at", "language"]),
              case .array(let rows) = arguments["readings"], (1...500).contains(rows.count),
              case .string(let source) = arguments["source"] ?? .string("player_report"),
              ["player_report", "screenshot"].contains(source) else {
            throw MCPError.invalidParams("Give 1 to 500 named stack counts and, for a screenshot, its capture time.")
        }
        var observed: Date?
        if let value = arguments["observed_at"] {
            guard case .string(let stamp) = value, let date = PlanetReading.instant(stamp) else {
                throw MCPError.invalidParams("Give observed_at as a date and time with a time zone.")
            }
            observed = date
        }
        if source == "screenshot" && observed == nil {
            throw MCPError.invalidParams("Give the capture time with a time zone for counts read from a screenshot.")
        }
        if let observed, observed > Date().addingTimeInterval(120) {
            throw MCPError.invalidParams("Check the clock. A reading cannot be more than two minutes in the future.")
        }
        let readings = try rows.map { row -> (name: String, quantity: Int) in
            guard case .object(let fields) = row, Set(fields.keys) == ["name", "quantity"],
                  case .string(let text) = fields["name"], case .int(let quantity) = fields["quantity"], quantity >= 0 else {
                throw MCPError.invalidParams("Each reading needs the displayed name and a whole count of 0 or more.")
            }
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...300).contains(name.count) else { throw MCPError.invalidParams("Each name needs 1 to 300 characters.") }
            return (name, quantity)
        }
        do {
            let result = try await journal.recordNamedCounts(readings, reader: reader, in: scope,
                                                              language: CatalogueLanguage.read(arguments["language"]),
                                                              screenshotTakenAt: source == "screenshot" ? observed.map { min($0, .now) } : nil,
                                                              doughObservedAt: source == "player_report" ? observed : nil)
            return ((result.report + ["Counts keep the date of this report. Use get_crop_bag to read them back."]).joined(separator: "\n"),
                    result.playerReport.joined(separator: "\n"))
        } catch PlayGoalJournal.InputError.changedPlan {
            throw MCPError.invalidParams("A named stack is already kept in a different part of the bag. Review the Backpack screen.")
        } catch PlayGoalJournal.InputError.invalidBagCount where source == "player_report" && observed != nil {
            throw MCPError.invalidParams("Only a player report of Dough alone can have observed_at. Use a count dated no later than now.")
        }
    }

    /// What the bag can spare and where to sell it, with the comparison as a card when one could be made.
    static func saleAnswer(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope, shop: HomeShopReading?,
                           reader: CatalogueReader, sampleDate: Date?, displayCards: Bool = false) async throws
        -> (text: String, cards: [AnswerCard], displayCards: [AnswerCard]) {
        guard Set(arguments.keys).isSubset(of: ["keep", "reserve_visit", "available_minutes", "skip_goal_ids",
                                                "visit_estimates", "first_goal_id", "target_dough", "reserve_goal_ids",
                                                "home_only", "skip_buyer_codes", "include_weeks"]),
              case .bool(let includeWeeks) = arguments["include_weeks"] ?? .bool(false),
              case .bool(let reserve) = arguments["reserve_visit"] ?? .bool(true) else {
            throw MCPError.invalidParams("Use true or false for reserve_visit and keep quantities by exact market ID.")
        }
        let keep = try quantitiesToKeep(arguments["keep"])
        let target = try LocalPlanetSession.doughTarget(arguments["target_dough"])
        let minutes = try LocalPlanetSession.visitMinutes(arguments["available_minutes"])
        let visit = try await LocalPlanetSession.visitPlan(journal.read(scope), estimates: arguments["visit_estimates"])
        let plan = if shop != nil { try await reader.marketSalePlan(visit) } else { visit }
        let skipped = try LocalPlanetSession.openGoalIDs(arguments["skip_goal_ids"], in: plan)
        let extra = try reservations(arguments["reserve_goal_ids"], in: plan)
        let first = try LocalPlanetSession.firstGoal(arguments["first_goal_id"], in: plan)
        let prefix = sampleDate == nil ? "" : "Sample prices at the time of the reading.\n"
        let names = await reader.displayNames()
        let travel = try travel(arguments)
        let now = sampleDate ?? Date.now
        func estimate(_ language: AdviceLanguage) -> MarketAdvice {
            plan.bagSaleAdvice(using: shop, keep: keep, reserveVisit: reserve, availableMinutes: minutes,
                               skipping: skipped, firstGoalID: first, reserveGoalIDs: extra, at: now,
                               targetDough: target, travel: travel, names: names, language: language)
        }
        let advice = estimate(.tool)
        let cards = [advice.card(samplePrices: sampleDate != nil)].compactMap { $0 }
        let shown = displayCards && !cards.isEmpty
            ? [estimate(.player).card(samplePrices: sampleDate != nil, language: .player)].compactMap { $0 } : []
        let sale = prefix + advice.text
        guard includeWeeks, sampleDate == nil else { return (sale, cards, shown) }
        let crops = plan.cropBag.filter { $0.quantity > 0 }.map(\.label)
        return (sale + (try await ShoppingLookup.saleWeeks(crops, reader: reader, role: scope.role)), cards, shown)
    }

    static func backpack(_ arguments: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                         reader: CatalogueReader, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ $0 == "language" }) else { throw MCPError.invalidParams("Give only the game language.") }
        let language = try CatalogueLanguage.read(arguments["language"])
        let saved = try await journal.read(scope)
        var names = GameNames()
        var unavailable = false
        if language != "eng" || GameLanguage.isChosen {
            do { names = try await reader.backpackNames(for: saved, language: language) }
            catch {
                try Task.checkCancellation()
                unavailable = true
            }
        }
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            let note = unavailable ? copy.tools("The game names are unavailable. Here are the saved labels.") + "\n" : ""
            return note + saved.backpackReport(names: names, copy: copy)
        }
    }

    static func report(_ operation: String, arguments: [String: Value], journal: PlayGoalJournal,
                       scope: PlayGoalScope, shop: HomeShopReading?, reader: CatalogueReader,
                       sampleDate: Date?) async throws -> (text: String, display: String?) {
        let copy = AdviceLanguage.player
        switch operation {
        case named.name:
            let result = try await recordNamed(arguments, journal: journal, scope: scope, reader: reader)
            return (result.text, result.display)
        case list.name:
            return try await backpack(arguments, journal: journal, scope: scope, reader: reader, showPlayer: false)
        case sale.name:
            return (try await saleAnswer(arguments, journal: journal, scope: scope, shop: shop, reader: reader, sampleDate: sampleDate).text, nil)
        default:
            guard case .string(let action) = arguments["action"], case .string(let id) = arguments["item_id"],
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Choose record or forget and an exact market item ID.")
            }
            if let value = arguments["recipe_goal_id"] {
                guard case .string(let goalID) = value, let goal = UUID(uuidString: goalID) else {
                    throw MCPError.invalidParams("Use a saved recipe or gift goal ID.")
                }
                let count: Int?
                if action == "forget", arguments.count == 3 { count = nil }
                else if action == "record", arguments.count == 4, case .int(let n) = arguments["quantity"], n >= 0 { count = n }
                else { throw MCPError.invalidParams("Use the saved goal and item IDs, plus a quantity only when recording.") }
                do {
                    _ = try await journal.countIngredient(goalID: goal, itemID: id, quantity: count, in: scope)
                } catch PlayGoalJournal.InputError.missingGradeTable {
                    throw MCPError.invalidParams("Refresh the saved recipe or gift online to match its market grades.")
                }
                let names = await reader.savedNames(.selected) ?? GameNames(language: .selected)
                let name = names.playerName(id, fallback: id)
                let shown = count.map { copy.tools("Saved a count of %@ for %@ in this plan.", copy.number($0), name) }
                    ?? copy.tools("The saved count for %@ in this plan is now unknown.", name)
                return (count.map { "Recorded \($0) units of \(id)." } ?? "The count for \(id) is now unknown.",
                        shown + " " + copy.tools("Tell me the corrected count or ask me to remove the count from this plan."))
            }
            if action == "forget", arguments.count == 2 {
                let saved = try await journal.forgetCrop(itemID: id, in: scope)
                let names = await reader.savedNames(.selected) ?? GameNames(language: .selected)
                let shown = copy.tools("The saved count for %@ is now unknown. Tell me the count to set it again.",
                                      names.playerMarket(id, fallback: id))
                return (saved.bagReport, shown + "\n" + saved.playerBackpackReport(names: names))
            }
            var primary = arguments
            primary.removeValue(forKey: "action")
            guard action == "record", case .array(let extra) = primary.removeValue(forKey: "additional_counts") ?? .array([]) else {
                throw MCPError.invalidParams("Only a crop count report can include a list of additional counts.")
            }
            let counts = try ([Value.object(primary)] + extra).map { value -> (String, String?, Int) in
                guard case .object(let row) = value,
                      row.keys.allSatisfy({ ["item_id", "name", "quantity"].contains($0) }),
                      case .string(let key) = row["item_id"], case .int(let count) = row["quantity"], count >= 0 else {
                    throw MCPError.invalidParams("Each crop needs an exact market ID and a nonnegative whole quantity.")
                }
                guard let name = row["name"] else { return (key, nil, count) }
                guard case .string(let text) = name else { throw MCPError.invalidParams("Use a crop name as text.") }
                return (key, text, count)
            }
            do {
                let saved = try await journal.recordCrops(counts, in: scope)
                let names = await reader.savedNames(.selected) ?? GameNames(language: .selected)
                let shown = copy.tools("Crop counts saved. Tell me the corrected count or ask me to remove a saved count.")
                return (saved.bagReport, shown + "\n" + saved.playerBackpackReport(names: names))
            } catch PlayGoalJournal.InputError.invalidBagCount {
                throw MCPError.invalidParams("No counts saved. Use a distinct, nonempty market ID for each crop grade.")
            }
        }
    }
}
