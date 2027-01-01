import Foundation
import MCP
import PlanetCore

enum FarmingLookup {
    static let compareCrops = Tool(name: "compare_crops_to_plant", title: "What should I plant?",
        description: "Compare every crop for money or fewer waterings, including for a player who logs in once a day. Shows seed cost, purchase limit, seedling stages, days to first harvest, listed harvest count, regular and Dreamcrown prices, Greenmarket range and current and next featured weeks. No exact growing hours or live plot timer. Pass language and a known game_server. Optionally add checked seed_counts by crop and planted crop names. These stay on the phone and nothing is saved.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "game_server": BeforeResetLookup.clockFields["game_server"]!,
            "seed_counts": ["type": "object", "maxProperties": 100, "propertyNames": ["minLength": 1, "maxLength": 100],
                            "additionalProperties": ["type": "integer", "minimum": 0]],
            "planted": ["type": "array", "maxItems": 100, "items": ["type": "string", "minLength": 1, "maxLength": 100]]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func comparison(_ args: [String: Value], reader: CatalogueReader, role: PlanetReading.Role?, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        guard args.keys.allSatisfy(["language", "game_server", "seed_counts", "planted"].contains),
              case .object(let counts) = args["seed_counts"] ?? .object([:]), counts.count <= 100,
              case .array(let names) = args["planted"] ?? .array([]), names.count <= 100 else {
            throw MCPError.invalidParams("Give the game language, server, checked seed counts or planted crop names.")
        }
        let seedCounts = try seedQuantities(counts, minimum: 0)
        guard seedCounts.keys.allSatisfy({ (1...100).contains($0.count) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw MCPError.invalidParams("Name the crop for each checked seed count.")
        }
        let planted = try names.map { value in
            guard case .string(let name) = value, (1...100).contains(name.count),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Name each planted crop.")
            }
            return name
        }
        return try await reader.plantingReport(language: CatalogueLanguage.read(args["language"]),
                                               server: ShoppingLookup.gameServer(args, role: role),
                                               seedCounts: seedCounts, planted: planted, showPlayer: showPlayer)
    }

    static let homeBidAssessment = Tool(name: "assess_home_crop_bids", title: "How do my home bids compare with the published range?",
        description: "Compare saved home bids to Miracle Parade's published ranges by exact harvest grade ID. Check the observed date and period before selling. Only the public crop table is requested.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [:]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func balanceReport(_ count: BagCrop, currency: String, copy: AdviceLanguage = .tool) -> String {
        copy.tools("%@ %@ · %@ · %@", count.quantity, currency, count.sourceLabel(copy: copy), copy.stamp(count.observedAt))
    }

    static let shopping = Tool(name: "plan_seed_shopping", title: "How much Dough for these seeds?",
        description: "Estimate a seed list at Miracle Parade reference prices. Give English crop or seed names and quantities. A one-trip budget overrides the selected planet’s last Dough count. Names the shops that sell each seed. Check dated saved shelf and board sightings. No live stock check.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["crops"], "properties": [
            "language": CatalogueLanguage.schema,
            "crops": ["type": "object", "minProperties": 1, "additionalProperties": ["type": "integer", "minimum": 1]],
            "available_dough": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func shoppingReport(_ args: [String: Value], reader: CatalogueReader, saved: BagCrop?,
                               canPriceBag: Bool, shop: HomeShopReading? = nil, at now: Date = .now,
                               doughCounts: [BagCrop] = [], passage: PlayerPassage?) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ ["crops", "available_dough", "language"].contains($0) }),
              case .object(let crops) = args["crops"], !crops.isEmpty else {
            throw MCPError.invalidParams("Give a list of crops and seed quantities.")
        }
        var budget: Int?
        if let value = args["available_dough"] {
            guard case .int(let amount) = value, amount >= 0 else {
                throw MCPError.invalidParams("Use a nonnegative whole Dough budget.")
            }
            budget = amount
        }
        var order: [String: Int] = [:]
        for (name, value) in crops {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .int(let count) = value, count > 0 else {
                throw MCPError.invalidParams("Give a name and a positive whole number of seeds for each crop.")
            }
            order[name] = count
        }
        let language = try CatalogueLanguage.read(args["language"])
        let table = try await CropTable.load(using: reader, language: language)
        let shelves = try await table.seedShelves(for: order.keys.sorted(), using: reader)
        func render(_ copy: AdviceLanguage) -> String {
            let currency = GameMoney.name("Dough", language: copy.isTool ? language : GameLanguage.selected.rawValue)
            let estimate = table.seedEstimate(order, availableDough: budget ?? saved?.quantity, currency: currency,
                                              shop: shop, at: now, doughCounts: budget == nil ? doughCounts : [],
                                              dateLabel: copy.stamp, copy: copy)
            var lines = estimate.report(copy: copy) + shelves(copy)
            if let budget { lines.append(copy.tools("Trip budget · %@ %@", copy.number(budget), currency)) }
            else if let saved { lines.append(copy.tools("Using %@", balanceReport(saved, currency: currency, copy: copy))) }
            if canPriceBag, let gap = estimate.fundingGap {
                lines.append(copy.isTool
                    ? "To check whether surplus covers this order, use plan_bag_sale with target_dough \(gap). Keep this visit’s packing choices."
                    : copy.tools("Ask Sprout what you could sell to raise %@ %@. Keep anything you packed for this visit.", copy.number(gap), currency))
            }
            return (lines + [CropTable.source.absoluteString]).joined(separator: "\n")
        }
        return (render(.tool), passage.map { render(.passage($0)) })
    }

    static let compareBids = Tool(name: "compare_crop_bids", title: "Which bid pays more?",
        description: "Compare two bids the player supplies for the same crop, quality, unit, period and currency: the home shop's unit bid and a visiting buyer's. Only multiplies the numbers given. Travel, availability and freshness need separate observations. Reads no saved data and saves nothing.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "required": ["crop", "quantity", "currency", "home_unit_bid", "visiting_unit_bid"],
                      "properties": ["crop": ["type": "string", "minLength": 1, "maxLength": 100],
                                     "quantity": ["type": "integer", "minimum": 1],
                                     "currency": ["type": "string", "minLength": 1, "maxLength": 40],
                                     "home_unit_bid": ["type": "integer", "minimum": 0],
                                     "visiting_unit_bid": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func compareBidsReport(_ args: [String: Value], showPlayer: Bool = false) throws -> (text: String, display: String?) {
        let fields: Set<String> = ["crop", "quantity", "currency", "home_unit_bid", "visiting_unit_bid"]
        guard Set(args.keys) == fields,
              case .string(let rawCrop) = args["crop"], case .string(let rawCurrency) = args["currency"],
              case .int(let quantity) = args["quantity"], quantity >= 1,
              case .int(let home) = args["home_unit_bid"], home >= 0,
              case .int(let visiting) = args["visiting_unit_bid"], visiting >= 0 else {
            throw MCPError.invalidParams("Give the crop, quantity, currency and both unit bids as whole numbers.")
        }
        let crop = rawCrop.trimmingCharacters(in: .whitespacesAndNewlines)
        let currency = rawCurrency.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !crop.isEmpty, !currency.isEmpty else { throw MCPError.invalidParams("Name the crop and the currency.") }
        let (homeTotal, homeOverflow) = quantity.multipliedReportingOverflow(by: home)
        let (visitingTotal, visitingOverflow) = quantity.multipliedReportingOverflow(by: visiting)
        guard !homeOverflow, !visitingOverflow else { throw MCPError.invalidParams("The total is too large. Check the quantity and bids.") }
        let (difference, differenceOverflow) = visitingTotal.subtractingReportingOverflow(homeTotal)
        guard !differenceOverflow else { throw MCPError.invalidParams("The total is too large. Check the quantity and bids.") }
        let verdict = difference == 0 ? "The two bids pay the same."
            : difference > 0 ? "Selling to the visiting buyer pays \(difference) \(currency) more."
            : "Selling at the home shop pays \(-difference) \(currency) more."
        let text = ["\(quantity) × \(crop) · supplied bids in \(currency)",
                "Home shop · \(home) each · \(homeTotal) \(currency)",
                "Visiting buyer · \(visiting) each · \(visitingTotal) \(currency)",
                verdict,
                "Calculated from the two supplied bids. Travel availability and freshness need separate observations."]
            .joined(separator: "\n")
        let display = showPlayer ? PlayerPassage.render { copy in
            let unit = GameMoney.name(currency, language: GameLanguage.selected.rawValue)
            let result: String
            if difference == 0 {
                result = copy.tools("The two bids pay the same.")
            } else if difference > 0 {
                result = copy.tools("The visiting buyer pays %@ %@ more.", copy.number(difference), unit)
            } else {
                result = copy.tools("The home shop pays %@ %@ more.", copy.number(-difference), unit)
            }
            return [
                copy.tools("%@ × %@ · bids you provided in %@", copy.number(quantity), crop, unit),
                copy.tools("Home shop · %@ each · %@ %@", copy.number(home), copy.number(homeTotal), unit),
                copy.tools("Visiting buyer · %@ each · %@ %@", copy.number(visiting), copy.number(visitingTotal), unit),
                result,
                copy.tools("These totals use the prices you gave. Check whether the bid still holds and whether you can visit.")
            ].joined(separator: "\n")
        } : nil
        return (text, display)
    }

    static let planting = Tool(name: "plan_seed_planting", title: "Which seeds do I still need to buy?",
        description: "Plan seed purchases for planting targets. Give targets by English crop or seed name and seed_counts keyed by the same names, from stacks the player actually counted. Use 0 when they counted none and leave out a stack they did not check. The estimate prices only the known shortages at Miracle Parade reference prices. A one-trip budget overrides the selected planet’s last Dough count. Uses saved home seeds and board codes when available, with their dates. Saves nothing and makes no live stock check.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["targets", "seed_counts"], "properties": [
            "language": CatalogueLanguage.schema,
            "targets": ["type": "object", "minProperties": 1, "maxProperties": 100,
                        "additionalProperties": ["type": "integer", "minimum": 1]],
            "seed_counts": ["type": "object", "maxProperties": 100,
                            "additionalProperties": ["type": "integer", "minimum": 0]],
            "available_dough": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func plantingReport(_ args: [String: Value], reader: CatalogueReader, saved: BagCrop?,
                               canPriceBag: Bool, shop: HomeShopReading? = nil, at now: Date = .now,
                               doughCounts: [BagCrop] = [], passage: PlayerPassage?) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ ["targets", "seed_counts", "available_dough", "language"].contains($0) }),
              case .object(let targetValues) = args["targets"], !targetValues.isEmpty, targetValues.count <= 100,
              case .object(let countValues) = args["seed_counts"], countValues.count <= 100 else {
            throw MCPError.invalidParams("Give planting targets and the checked seed counts for the same crop names.")
        }
        _ = try CatalogueLanguage.read(args["language"])
        let planting: SeedPlanting
        do {
            planting = try SeedPlanting(targets: seedQuantities(targetValues, minimum: 1),
                                        counts: seedQuantities(countValues, minimum: 0))
        } catch let problem as SeedPlanting.Problem {
            throw MCPError.invalidParams(problem.localizedDescription)
        }
        let order = planting.purchases
        var estimate: (text: String, display: String?)?
        if !order.isEmpty {
            var shopping: [String: Value] = ["crops": .object(order.mapValues { .int($0) })]
            shopping["language"] = args["language"]
            if let budget = args["available_dough"] { shopping["available_dough"] = budget }
            estimate = try await shoppingReport(shopping, reader: reader, saved: saved, canPriceBag: canPriceBag,
                                                shop: shop, at: now, doughCounts: doughCounts, passage: passage)
        }
        func render(_ copy: AdviceLanguage, shopping: String?) -> String {
            var lines = [copy.tools("Planting targets and checked seed counts")] + planting.lines(copy: copy)
            if let shopping { lines += ["", shopping] }
            else { lines.append(copy.tools("Nothing is known to be short. Count any unchecked seeds before buying.")) }
            return (lines + [SeedPlanting.coverage(copy: copy)]).joined(separator: "\n")
        }
        return (render(.tool, shopping: estimate?.text), passage.map { render(.passage($0), shopping: estimate?.display) })
    }

    private static func seedQuantities(_ values: [String: Value], minimum: Int) throws -> [String: Int] {
        try values.mapValues { value in
            guard case .int(let count) = value, count >= minimum else {
                throw MCPError.invalidParams("Use whole seed counts: at least 1 for a target, 0 or more for a checked count.")
            }
            return count
        }
    }

    static let tool = Tool(name: "plan_crop_care", title: "Plan the next step for a plot",
        description: "Check watering, pests, target grade, Farming Skill and fertilizer options. With a crop, also show catalogue days to first harvest and listed harvest count, separate from stages and live plot status. Only supply conditions the player reports. Crop is an optional English base crop name. Miracle Parade receives fixed table requests only.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema,
            "crop": ["type": "string", "minLength": 1],
            "target_grade": ["type": "string", "enum": .array(FarmingGuide.Grade.allCases.map { .string($0.rawValue) })],
            "farming_skill": ["type": "integer", "minimum": 1],
            "watered_this_stage": ["type": "boolean"], "pests_present": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], reader: CatalogueReader, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        let player = showPlayer ? PlayerPassage.begin() : nil
        let answer = try await assessment(args, reader: reader, player: player)
        return (answer.lines.joined(separator: "\n"), answer.playerLines.flatMap { player?.finish($0.joined(separator: "\n")) })
    }

    /// Keep the grade check available to field planning without interpreting rendered advice.
    static func assessment(_ args: [String: Value], reader: CatalogueReader, prose: AdviceLanguage = .tool,
                           player: PlayerPassage? = nil) async throws
        -> (skillStatus: FarmingGuide.SkillStatus, lines: [String], playerLines: [String]?) {
        let keys = ["crop", "target_grade", "farming_skill", "watered_this_stage", "pests_present", "language"]
        guard args.keys.allSatisfy(keys.contains),
              case .string(let target) = args["target_grade"] ?? .string("regular"),
              let grade = FarmingGuide.Grade(rawValue: target) else {
            throw MCPError.invalidParams("Use a listed target grade and the reported conditions for one plot.")
        }
        var skill: Int?
        if let value = args["farming_skill"] {
            guard case .int(let level) = value, level > 0 else {
                throw MCPError.invalidParams("Farming Skill starts at level 1.")
            }
            skill = level
        }
        var crop: String?
        if let value = args["crop"] {
            guard case .string(let name) = value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Choose a crop by name or omit it.")
            }
            crop = name
        }
        func flag(_ key: String) throws -> Bool? {
            guard let value = args[key] else { return nil }
            guard case .bool(let flag) = value else { throw MCPError.invalidParams("Use true or false for \(key), or omit it if unknown.") }
            return flag
        }
        let watered = try flag("watered_this_stage")
        let pests = try flag("pests_present")
        let language = try CatalogueLanguage.read(args["language"])
        let currency = GameMoney.name("Dough", language: language)
        let guide = try await FarmingGuide.load(using: reader, language: language)
        var table: CropTable?
        var tableError: String?
        if crop != nil {
            do {
                table = try await CropTable.load(using: reader, language: language)
            } catch {
                try Task.checkCancellation()
                tableError = error.localizedDescription
            }
        }
        func render(_ copy: AdviceLanguage) -> (FarmingGuide.SkillStatus, [String]) {
            let plan = guide.plan(grade: grade, skill: skill, watered: watered, pests: pests, crop: crop, prose: copy)
            var lines = plan.care + plan.target
            if let crop, let table {
                lines += table.details(for: crop, grade: grade, currency: currency, prose: copy)
                lines.append(copy.tools("Catalogue days to first harvest are separate from seedling stages and the live plot timer. Listed harvests give neither an amount per picking nor guaranteed proceeds."))
                lines.append(CropTable.source.absoluteString)
            } else if let tableError {
                lines.append(copy.isTool ? "Seed and variant details unavailable. " + tableError
                    : copy.tools("Seed and crop variety details are unavailable. Check them in game."))
            }
            if !plan.nextLevel.isEmpty { lines.append(copy.tools("Next unlock · %@", plan.nextLevel.joined(separator: " · "))) }
            lines += plan.fertilizers
            lines += plan.yieldSteps + plan.pestRiskSteps
            if !plan.yieldSteps.isEmpty || !plan.pestRiskSteps.isEmpty { lines.append(FarmingGuide.thresholdCoverage(copy)) }
            lines += [FarmingGuide.coverage(copy), FarmingGuide.source.absoluteString]
            return (plan.skillStatus, lines)
        }
        let original = render(prose)
        return (original.0, original.1, player.map { render(.passage($0)).1 })
    }
}
