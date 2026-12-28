import Foundation

public enum CookingReportError: LocalizedError {
    case invalidReport

    public var errorDescription: String? {
        "Use a confirmed dated cooking report, exact recipe IDs and consistent counters. Check that the capture time includes a time zone and is no more than two minutes in the future."
    }
}

/// A player's confirmed transcription of a cooking screen. Missing fields are unknown.
public struct CookingReport: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case playerReport = "player_report", screenshot }
    public enum XPBasis: String, Codable, Sendable {
        case intoLevel = "into_level", cumulative, displayedUnknown = "displayed_unknown"
    }

    public struct Dish: Codable, Equatable, Sendable {
        public let proficiencyPercent, proficiencyTier, cookedToday: Int?
        public let dailyCapReached: Bool?
        public let remainingToday: Int?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case proficiencyPercent = "proficiency_percent", proficiencyTier = "proficiency_tier", cookedToday = "cooked_today"
            case dailyCapReached = "daily_cap_reached", remainingToday = "remaining_today"
        }

        var valid: Bool {
            proficiencyPercent.map { (0...100).contains($0) } != false &&
            proficiencyTier.map { (1...4).contains($0) } != false &&
            cookedToday.map { $0 >= 0 } != false && remainingToday.map { $0 >= 0 } != false &&
            !(dailyCapReached == true && remainingToday.map { $0 != 0 } == true) &&
            !(dailyCapReached == false && remainingToday == 0)
        }
    }

    public let reportID, observedAt: String
    public let source: Source
    public let chefLevel, chefXP, chefXPTarget: Int?
    public let chefXPBasis: XPBasis?
    public let learnedTotal, cookedTotal, proficientTotal: Int?
    public let gameDay: String?
    public let repeatXPCapReached: Bool?
    public let cookware, lockedCookware: [String]?
    public let milestoneNotes: String?
    public let dishes: [String: Dish]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case reportID = "report_id", observedAt = "observed_at", source
        case chefLevel = "chef_level", chefXP = "chef_xp", chefXPTarget = "chef_xp_target", chefXPBasis = "chef_xp_basis"
        case learnedTotal = "learned_total", cookedTotal = "cooked_total", proficientTotal = "proficient_total", gameDay = "game_day"
        case repeatXPCapReached = "repeat_xp_cap_reached", cookware, lockedCookware = "locked_cookware"
        case milestoneNotes = "milestone_notes", dishes
    }

    /// A readable native receipt for the report. Raw tool and export data remain numeric and structured.
    public func playerSummary(names: GameNames) -> String {
        let copy = AdviceLanguage.player
        let date = instant.map(copy.stamp) ?? observedAt
        let origin = source == .screenshot ? copy.core("From a screenshot") : copy.core("Reported by you")
        var lines = [copy.core("Cooking report %@ · %@ · %@", reportID, date, origin)]
        if let gameDay { lines.append(copy.core("Confirmed game day: %@", gameDay)) }
        if let chefLevel { lines.append(copy.core("Chef Level %@", chefLevel)) }
        if let chefXP { lines.append(copy.core("Displayed Chef XP: %@", chefXP)) }
        if let chefXPTarget { lines.append(copy.core("Displayed XP target: %@", chefXPTarget)) }
        if let chefXPBasis { lines.append(copy.core("XP basis: %@", copy.core(chefXPBasis.rawValue))) }
        if let learnedTotal { lines.append(copy.core("Recipes learned: %@", learnedTotal)) }
        if let cookedTotal { lines.append(copy.core("Dishes cooked: %@", cookedTotal)) }
        if let proficientTotal { lines.append(copy.core("Reported proficient dishes: %@", proficientTotal)) }
        if let repeatXPCapReached {
            lines.append(copy.core("Repeat Chef XP cap today: %@", repeatXPCapReached ? copy.core("yes") : copy.core("no")))
        }
        if let cookware, !cookware.isEmpty { lines.append(copy.core("Reported cookware: %@", copy.names(cookware))) }
        if let lockedCookware, !lockedCookware.isEmpty {
            lines.append(copy.core("Reported locked cookware: %@", copy.names(lockedCookware)))
        }
        if let milestoneNotes { lines.append(copy.core("Promotion note: %@", milestoneNotes)) }
        for (id, dish) in (dishes ?? [:]).sorted(by: { $0.key < $1.key }) {
            lines.append(names.playerName(id, fallback: id))
            if let tier = dish.proficiencyTier { lines.append(copy.core("Observed proficiency tier: %@", tier)) }
            if let percent = dish.proficiencyPercent { lines.append(copy.core("Proficiency: %@%%", percent)) }
            if let cooked = dish.cookedToday { lines.append(copy.core("Cooks reported today: %@", cooked)) }
            if let cap = dish.dailyCapReached { lines.append(copy.core("Daily limit reached: %@", cap ? copy.core("yes") : copy.core("no"))) }
            lines.append(dish.remainingToday.map { copy.core("Reported cooks remaining today: %@", $0) }
                         ?? copy.core("Remaining cooks today are unknown."))
        }
        return lines.joined(separator: "\n")
    }

    public var instant: Date? { PlanetReading.instant(observedAt) }

    public static func validID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-zA-Z0-9_-]{1,80}/#) != nil
    }

    public static func validLabel(_ value: String) -> Bool { validText(value, limit: 300) }

    /// Suggest only explicitly labelled cookbook values. The review still asks the player to check them.
    public static func screenshotSuggestions(_ lines: [String]) -> (level: Int?, xp: Int?, target: Int?) {
        let levels = Set(lines.compactMap { line in
            line.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().wholeMatch(of: #/chef level\s*:?\s*([0-9]+)/#)
                .flatMap { Int($0.1) }.flatMap { $0 > 0 ? $0 : nil }
        })
        let xpRows = lines.compactMap { line -> (amount: Int, target: Int?)? in
            guard let match = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().wholeMatch(of: #/chef xp\s*:?\s*([0-9]+)(?:\s*\/\s*([0-9]+))?/#),
                  let amount = Int(match.1) else { return nil }
            return (amount, match.2.flatMap { Int($0) })
        }
        let amounts = Set(xpRows.map(\.amount))
        let targets = Set(xpRows.compactMap(\.target))
        return (levels.count == 1 ? levels.first : nil, amounts.count == 1 ? amounts.first : nil,
                amounts.count == 1 && targets.count == 1 ? targets.first : nil)
    }

    private static func validText(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.count <= limit && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var valid: Bool {
        Self.validID(reportID) && instant != nil && chefLevel.map { $0 >= 1 } != false &&
        [chefXP, chefXPTarget, learnedTotal, cookedTotal, proficientTotal].compactMap { $0 }.allSatisfy { $0 >= 0 } &&
        [gameDay, milestoneNotes].compactMap { $0 }.allSatisfy(Self.validLabel) &&
        ((cookware ?? []) + (lockedCookware ?? [])).allSatisfy { Self.validText($0, limit: 100) } &&
        (dishes?.count ?? 0) <= 200 &&
        (dishes ?? [:]).allSatisfy { $0.key.wholeMatch(of: #/recipe\.[0-9]+/#) != nil && $0.value.valid }
    }

    /// Decode the shared report contract without silently ignoring a misspelled field or dish counter.
    public static func decodeReport(_ object: [String: Any]) throws -> Self {
        let fields = Set(CodingKeys.allCases.map(\.rawValue))
        let dishFields = Set(Dish.CodingKeys.allCases.map(\.rawValue))
        guard Set(object.keys).isSubset(of: fields),
              (object["dishes"] as? [String: [String: Any]])?.values
                .allSatisfy({ Set($0.keys).isSubset(of: dishFields) }) != false else {
            throw CocoaError(.coderReadCorrupt)
        }
        var payload = object
        if payload["source"] == nil { payload["source"] = Source.playerReport.rawValue }
        return try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}
