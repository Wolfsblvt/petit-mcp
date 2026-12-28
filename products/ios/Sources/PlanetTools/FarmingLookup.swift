import Foundation
import MCP
import PlanetCore

enum FarmingLookup {
    static let homeBidAssessment = Tool(name: "assess_home_crop_bids", title: "How do my home bids compare with the published range?",
        description: "Compare saved home bids to Miracle Parade's published ranges by exact harvest grade ID. Check the observed date and period before selling. Only the public crop table is requested.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [:]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func balanceReport(_ count: BagCrop) -> String {
        "\(count.quantity) Dough · \(count.sourceLabel) · \(count.observedAt.ISO8601Format())"
    }

    static let shopping = Tool(name: "plan_seed_shopping", title: "How much Dough for these seeds?",
        description: "Estimate a seed list at Miracle Parade reference prices. Give English crop or seed names and quantities. A one-trip budget overrides the selected planet’s last Dough count. No live stock check.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["crops"], "properties": [
            "crops": ["type": "object", "minProperties": 1, "additionalProperties": ["type": "integer", "minimum": 1]],
            "available_dough": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func shoppingReport(_ args: [String: Value], reader: CatalogueReader, saved: BagCrop?,
                               canPriceBag: Bool) async throws -> String {
        guard args.keys.allSatisfy({ ["crops", "available_dough"].contains($0) }),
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
        let table = try await CropTable.load(using: reader)
        let estimate = table.seedEstimate(order, availableDough: budget ?? saved?.quantity)
        var lines = estimate.report
        if let budget { lines.append("Trip budget · \(budget) Dough") }
        else if let saved { lines.append("Using " + balanceReport(saved)) }
        if canPriceBag, let gap = estimate.fundingGap {
            lines.append("To check whether surplus covers this order, use plan_bag_sale with target_dough \(gap). Keep this visit’s packing choices.")
        }
        return (lines + [CropTable.source.absoluteString]).joined(separator: "\n")
    }

    static let tool = Tool(name: "plan_crop_care", title: "Plan the next step for a plot",
        description: "Check watering, pests, target grade, Farming Skill and fertilizer options. Only supply conditions the player reports. Crop is an optional English base crop name. Miracle Parade receives fixed table requests only.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "crop": ["type": "string", "minLength": 1],
            "target_grade": ["type": "string", "enum": .array(FarmingGuide.Grade.allCases.map { .string($0.rawValue) })],
            "farming_skill": ["type": "integer", "minimum": 1],
            "watered_this_stage": ["type": "boolean"], "pests_present": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], reader: CatalogueReader) async throws -> String {
        try await assessment(args, reader: reader).lines.joined(separator: "\n")
    }

    /// Keep the grade check available to field planning without interpreting rendered advice.
    static func assessment(_ args: [String: Value], reader: CatalogueReader) async throws
        -> (skillStatus: FarmingGuide.SkillStatus, lines: [String]) {
        let keys = ["crop", "target_grade", "farming_skill", "watered_this_stage", "pests_present"]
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
        let guide = try await FarmingGuide.load(using: reader)
        let plan = guide.plan(grade: grade, skill: skill, watered: watered, pests: pests, crop: crop)
        var lines = plan.care + plan.target
        if let crop {
            do {
                let table = try await CropTable.load(using: reader)
                lines += table.details(for: crop, grade: grade)
                lines.append(CropTable.source.absoluteString)
            } catch {
                try Task.checkCancellation()
                lines.append("Seed and variant details unavailable. " + error.localizedDescription)
            }
        }
        if !plan.nextLevel.isEmpty { lines.append("Next unlock · " + plan.nextLevel.joined(separator: " · ")) }
        lines += plan.fertilizers
        lines += plan.yieldSteps + plan.pestRiskSteps
        if !plan.yieldSteps.isEmpty || !plan.pestRiskSteps.isEmpty { lines.append(FarmingGuide.thresholdCoverage) }
        lines += [FarmingGuide.coverage, FarmingGuide.source.absoluteString]
        return (plan.skillStatus, lines)
    }
}
