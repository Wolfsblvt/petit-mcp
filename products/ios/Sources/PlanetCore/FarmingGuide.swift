import Foundation

/// A plot assessment uses only the conditions the player has actually checked.
public struct FarmingGuide: Decodable, Sendable {
    public enum Grade: String, CaseIterable, Codable, Sendable {
        case regular, plump, strange, dreamcrown, radiantCrown = "radiant_crown", stunted
        public var label: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized }

        public func title(_ language: AdviceLanguage) -> String {
            switch self {
            case .regular: language.core("Regular")
            case .plump: language.core("Plump")
            case .strange: language.core("Strange")
            case .dreamcrown: language.core("Dreamcrown")
            case .radiantCrown: language.core("Radiant Crown")
            case .stunted: language.core("Stunted")
            }
        }
    }

    private struct Section: Decodable {
        let id: String
        let rows: [Row]
    }

    private struct Row: Decodable {
        let grade, how, check, effect, goal, perk, limits, mix, crops, crop, color: [String: String]?
        let level, points: Int?
        let chance: Double?
        let fertilizer, reward, unlockedItems, variant: [Item]?
    }

    private struct Item: Decodable {
        let name: [String: String]?
        let qty: Int?

        func label(language: String) -> String? {
            guard let text = name?.gameName(language) else { return nil }
            return text + (qty.map { " × \($0)" } ?? "")
        }
    }

    public enum SkillStatus: Sendable { case met, needsHigherLevel, unknown }

    public struct Plan: Sendable {
        public let skillStatus: SkillStatus
        public let care, target, nextLevel, fertilizers: [String]
        public let yieldSteps, pestRiskSteps: [String]
    }

    private let sections: [Section]
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/farming?langs=eng")!
    public static let coverage = "Conditions and skill are your report. Growth stages are watering steps, not a harvest time. A grade is never guaranteed."
    public static let thresholdCoverage = "These thresholds come from the guide. Check your plot for its actual conditions."

    public static func coverage(_ prose: AdviceLanguage) -> String {
        prose.core("Conditions and skill are your report. Growth stages are watering steps, not a harvest time. A grade is never guaranteed.")
    }

    public static func thresholdCoverage(_ prose: AdviceLanguage) -> String {
        prose.core("These thresholds come from the guide. Check your plot for its actual conditions.")
    }

    private enum CodingKeys: CodingKey { case sections }
    private var language = "eng"

    public static func load(using reader: CatalogueReader = .shared, language: String = "eng") async throws -> Self {
        var table = try await reader.read(Self.self, path: "datasets/farming", route: "datasets", params: [],
                                          language: language, publicGuide: true)
        table.language = language
        return table
    }

    private func rows(_ id: String) -> [Row] { sections.first { $0.id == id }?.rows ?? [] }

    private func rows(_ id: String, forCrop crop: String?) -> [Row] {
        guard let crop = crop?.trimmingCharacters(in: .whitespacesAndNewlines), !crop.isEmpty else { return [] }
        return rows(id).filter { row in
            [row.crops?["eng"], row.crops?[language]].compactMap { $0 }.contains { names in
                names.split(separator: ",").contains {
                    $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(crop) == .orderedSame
                }
            }
        }
    }

    public func plan(grade: Grade, skill: Int?, watered: Bool?, pests: Bool?, crop: String? = nil,
                     prose: AdviceLanguage = .tool) -> Plan {
        let copyLanguage = GameLanguage.preferred([PlayerLanguage.identifier]).rawValue
        func sourceText(_ labels: [String: String]?) -> String? {
            guard let english = labels?["eng"] else { return nil }
            guard prose.usesLocalizedProse else { return english }
            if let translated = labels?[copyLanguage], !translated.isEmpty, translated != english { return translated }
            let translated = prose.core(english)
            return translated == english ? prose.core("%@ (source wording)", english) : translated
        }

        var care: [String] = []
        if grade != .stunted {
            for (check, needed, question, action) in [
                ("The plot is watered", watered.map { !$0 }, prose.core("Check whether you watered this stage."), prose.core("Water this plot.")),
                ("Pests are on the plant", pests, prose.core("Check the plant for pests."), prose.core("Remove the pests."))
            ] where needed != false {
                guard let rule = rows("care").first(where: { $0.check?["eng"] == check }) else {
                    care.append(prose.core("No guide entry for “%@”.", prose.core(check)))
                    continue
                }
                let instruction = needed == nil ? question : action
                care.append(sourceText(rule.effect).map { prose.core("%@ %@", instruction, $0) } ?? instruction)
            }
            if care.isEmpty { care.append(prose.core("Watered and free of pests at this stage.")) }
        }

        var target = [grade.title(prose)]
        var skillStatus = SkillStatus.unknown
        if let row = rows("grades").first(where: { $0.grade?["eng"] == grade.label }) {
            if let level = row.level {
                target.append(prose.core("Requires Farming Skill %@.", level))
                if let skill {
                    skillStatus = skill >= level ? .met : .needsHigherLevel
                    target.append(skill >= level ? prose.core("Your level meets the requirement.") : prose.core("Your current level is %@. Level up first.", skill))
                }
            }
            if let how = sourceText(row.how) { target.append(how) }
        } else { target.append(prose.core("No growing conditions listed for this grade.")) }
        if grade == .radiantCrown, let crop = crop?.trimmingCharacters(in: .whitespacesAndNewlines) {
            for row in rows("radiant-colors") where [row.crop?["eng"], row.crop?[language]].contains(where: { $0?.caseInsensitiveCompare(crop) == .orderedSame }) {
                let variants = (row.variant ?? []).compactMap { $0.label(language: language) }
                guard let color = sourceText(row.color), !variants.isEmpty else { continue }
                target.append(prose.core("%@ plants nearby favor %@.", color, variants.joined(separator: ", ")))
            }
        }

        var next: [String] = []
        var fertilizers: [String] = []
        if let skill {
            let later = rows("levels").filter { ($0.level ?? 0) > skill }
            if let row = later.min(by: { ($0.level ?? 0) < ($1.level ?? 0) }), let level = row.level {
                next = [prose.core("Farming Skill %@", level)] + [sourceText(row.goal), sourceText(row.perk)].compactMap { $0 }
                next += (row.reward ?? []).compactMap { $0.label(language: language) }
                let unlocks = (row.unlockedItems ?? []).compactMap { $0.label(language: language) }
                if !unlocks.isEmpty { next.append(prose.core("Unlocks %@.", unlocks.joined(separator: ", "))) }
            }
            for row in rows("fertilizers") {
                guard let level = row.level, level <= skill else { continue }
                let names = (row.fertilizer ?? []).compactMap { $0.label(language: language) }
                guard !names.isEmpty else { continue }
                let notes = [row.effect, row.limits, row.mix].compactMap(sourceText)
                let heading = prose.core("%@ · Level %@", names.joined(separator: ", "), level)
                fertilizers.append(([heading] + notes).joined(separator: "\n"))
            }
        }
        let yieldSteps = rows("yield", forCrop: crop).compactMap { row -> String? in
            guard let points = row.points, let effect = sourceText(row.effect) else { return nil }
            return prose.core("%@ yield points · %@", points, effect)
        }
        let pestRiskSteps = rows("pests", forCrop: crop).compactMap { row -> String? in
            guard let points = row.points, let chance = row.chance else { return nil }
            let percent = prose.usesLocalizedProse
                ? (chance / 100).formatted(.percent.locale(PlayerLanguage.locale)) : (chance / 100).formatted(.percent)
            return prose.core("%@ pest points · %@ chance", points, percent)
        }
        return Plan(skillStatus: skillStatus, care: care, target: target, nextLevel: next, fertilizers: fertilizers,
                    yieldSteps: yieldSteps, pestRiskSteps: pestRiskSteps)
    }
}
