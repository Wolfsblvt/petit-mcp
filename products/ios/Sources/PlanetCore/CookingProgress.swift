import Foundation

struct CookingMilestone: Sendable {
    let level: Int
    let title, requirement, unlocks: String?
    var displayFacts: [String]? = nil

    var line: String { line(copy: .tool) }

    func line(copy: AdviceLanguage) -> String {
        let facts = copy == .player ? displayFacts ?? [title, requirement, unlocks].compactMap { $0 }
            : [title, requirement, unlocks].compactMap { $0 }
        return ([copy.core("Chef Level %@", level)] + facts).joined(separator: " · ")
    }

    func reportedGap(learned: Int?, proficient: Int?, copy: AdviceLanguage) -> String? {
        guard let requirement else { return nil }
        if let match = requirement.prefixMatch(of: #/([0-9]+) dishes discovered/#),
           let required = Int(match.1), let learned {
            return copy.coreCount("%1$lld more discoveries from the reported total.", max(0, required - learned))
        }
        if let match = requirement.prefixMatch(of: #/([0-9]+) dishes at Proficient/#),
           let required = Int(match.1), let proficient {
            return copy.coreCount("%1$lld more Proficient dishes from the reported total.", max(0, required - proficient))
        }
        return nil
    }
}

struct CookingReadings {
    let dated: [(report: CookingReport, date: Date)]
    let future: [(report: CookingReport, date: Date)]
    let today: [(report: CookingReport, date: Date)]
    let historical: [(report: CookingReport, date: Date)]

    init(_ reports: [CookingReport], gameDay: String? = nil, clock: BeforeResetGuide? = nil, at now: Date = .now) {
        let instant = clock?.now ?? now
        let captures = reports.compactMap { report in report.instant.map { (report: report, date: $0) } }
        dated = captures.filter { $0.date <= instant }
        future = captures.filter { $0.date > instant }
        func isCurrent(_ row: (report: CookingReport, date: Date)) -> Bool {
            if let clock { return clock.isCurrentReport(row.date) }
            return gameDay != nil && row.report.gameDay == gameDay
        }
        today = dated.filter(isCurrent)
        historical = dated.filter { !isCurrent($0) }
    }

    var timeWarning: String? { timeWarning(copy: .tool) }

    func timeWarning(copy: AdviceLanguage) -> String? {
        guard !future.isEmpty else { return nil }
        let reports = future.map { "\($0.report.reportID) · \($0.report.observedAt)" }
        return copy.core("Check cooking reports dated after this plan: %@.", copy.names(reports))
    }

    struct Fact<Value: Equatable> {
        let value: Value?
        let date: Date
        let IDs: [String]

        func line(_ label: String, copy: AdviceLanguage = .tool) -> String {
            let stamp = copy.usesLocalizedProse ? copy.stamp(date) : PlanetReading.exportTimestamp(date)
            let reading = value.map { value in
                if let basis = value as? CookingReport.XPBasis { return copy.core(basis.rawValue) }
                guard copy.usesLocalizedProse else { return String(describing: value) }
                if Value.self == Bool.self, let flag = value as? Bool { return flag ? copy.core("yes") : copy.core("no") }
                if let status = value as? CookwareStatus { return status.label(copy: copy) }
                return String(describing: value)
            } ?? copy.core("conflicting reports")
            return "\(copy.core(label)): \(reading) · \(stamp) [\(copy.names(IDs))]"
        }
    }

    func fact<Value: Equatable>(_ daily: Bool = false, _ extract: (CookingReport) -> Value?) -> Fact<Value>? {
        let rows = (daily ? today : dated).compactMap { row in
            extract(row.report).map { (value: $0, date: row.date, id: row.report.reportID) }
        }
        guard let latest = rows.max(by: { $0.date < $1.date }) else { return nil }
        let sameTime = rows.filter { $0.date == latest.date }
        return Fact(value: sameTime.allSatisfy { $0.value == latest.value } ? latest.value : nil,
                    date: latest.date, IDs: sameTime.map(\.id).sorted())
    }

    enum CookwareStatus: Equatable {
        case available, locked, conflicting, pending

        func label(copy: AdviceLanguage) -> String {
            switch self {
            case .available: copy.core("available")
            case .locked: copy.core("locked")
            case .conflicting: copy.core("conflicting")
            case .pending: copy.core("pending")
            }
        }
    }

    /// An omitted appliance in a partial report supplies no new evidence about it.
    var cookware: [String: Fact<CookwareStatus>] {
        let names = Set(dated.flatMap { ($0.report.cookware ?? []) + ($0.report.lockedCookware ?? []) }.map(MemoGuide.Appliance.key))
        var facts: [String: Fact<CookwareStatus>] = [:]
        for name in names {
            facts[name] = fact { report in
                let available = report.cookware?.contains { MemoGuide.Appliance.key($0) == name } == true
                let locked = report.lockedCookware?.contains { MemoGuide.Appliance.key($0) == name } == true
                switch (available, locked) {
                case (true, true): return .conflicting
                case (true, false): return .available
                case (false, true): return .locked
                case (false, false): return nil
                }
            }
        }
        // A future-only reading is a reason to check this appliance, never an unlock.
        for (report, date) in future.sorted(by: { $0.date < $1.date }) {
            for appliance in (report.cookware ?? []) + (report.lockedCookware ?? []) {
                let name = MemoGuide.Appliance.key(appliance)
                if facts[name] == nil {
                    facts[name] = Fact(value: .pending, date: date, IDs: [report.reportID])
                }
            }
        }
        return facts
    }

    static func cookwareCheck(for station: String?, in evidence: [String: Fact<CookwareStatus>], copy: AdviceLanguage = .tool) -> String? {
        guard let station, let fact = evidence[MemoGuide.Appliance.key(station)], fact.value != .available else { return nil }
        let action = fact.value == .locked ? copy.core("Unlock the %@ before cooking.", station) : copy.core("Check the %@ in game before cooking.", station)
        return action + " " + fact.line("Cookware", copy: copy)
    }

    func tier(_ id: String, thresholds: [Int: Int]) -> Int? {
        let tier = fact { $0.dishes?[id]?.proficiencyTier }
        let percent = fact { $0.dishes?[id]?.proficiencyPercent }
        let inferred = percent?.value.flatMap { value in thresholds.filter { $0.value <= value }.keys.max() }
        guard let tier, let percent else { return tier?.value ?? inferred }
        if (tier.value == nil && tier.date >= percent.date) ||
            (percent.value == nil && percent.date >= tier.date) { return nil }
        guard let inferred else { return tier.value }
        if tier.date == percent.date, tier.value != inferred { return nil }
        return tier.date >= percent.date ? tier.value : inferred
    }

    enum DailyLimit {
        case today(Int?), capped, conflicting([String])

        var canTry: Bool {
            if case .today = self { return true }
            return false
        }
    }

    /// An absent limit permits a trial. Contradictory reports at the latest capture require a check first.
    func dailyLimit(_ id: String) -> DailyLimit {
        let flag = fact(true) { $0.dishes?[id]?.dailyCapReached }
        let count = fact(true) { $0.dishes?[id]?.remainingToday }
        let latest = max(flag?.date ?? .distantPast, count?.date ?? .distantPast)
        let cap = flag?.date == latest ? flag : nil
        let remaining = count?.date == latest ? count : nil
        let flagsDisagree = cap.map { $0.value == nil } == true || remaining.map { $0.value == nil } == true
        let readingsDisagree = cap != nil && remaining != nil && cap?.value != (remaining?.value == 0)
        if flagsDisagree || readingsDisagree {
            return .conflicting(Set((cap?.IDs ?? []) + (remaining?.IDs ?? [])).sorted())
        }
        if cap?.value == true || remaining?.value == 0 { return .capped }
        guard let remaining, fact(true, { $0.dishes?[id]?.cookedToday }).map({ $0.date > remaining.date }) != true else {
            return .today(nil)
        }
        return .today(remaining.value)
    }

    func summary(copy: AdviceLanguage) -> [String] {
        let level = fact { $0.chefLevel }
        let xp = fact { $0.chefXP }
        let target = fact { $0.chefXPTarget }
        var lines = [
            timeWarning(copy: copy),
            level?.line("Chef Level", copy: copy), xp?.line("Displayed Chef XP", copy: copy), target?.line("Displayed XP target", copy: copy),
            fact { $0.chefXPBasis }?.line("XP basis", copy: copy),
            fact { $0.learnedTotal }?.line("Recipes learned", copy: copy),
            fact { $0.cookedTotal }?.line("Dishes cooked", copy: copy),
            fact { $0.proficientTotal }?.line("Reported proficient dishes", copy: copy),
            fact { $0.cookware?.joined(separator: ", ") }?.line("Reported cookware", copy: copy),
            fact { $0.lockedCookware?.joined(separator: ", ") }?.line("Reported locked cookware", copy: copy),
            fact { $0.milestoneNotes }?.line("Promotion note", copy: copy),
            fact(true) { $0.repeatXPCapReached }?.line("Repeat Chef XP cap today", copy: copy)
        ].compactMap { $0 }
        if let level, [xp, target].compactMap({ $0 }).contains(where: { $0.date < level.date }) {
            lines.append(copy.core("The XP bar was read before the latest level report. Check the current bar and target before estimating progress."))
        }
        return lines
    }
}

extension PlayGoals {
    /// Explain a reported lock or disagreement before suggesting a dish as a gift.
    public func cookwareCheck(for station: String?) -> String? {
        CookingReadings.cookwareCheck(for: station, in: CookingReadings(cookingReports).cookware)
    }
}

extension RecipeGuide {
    /// One shortlist, with both alternative rotations calculated from the same pantry.
    public struct CookingProgressPage: Sendable {
        public let text: String
        public let nextOffset: Int?
        public let gameDayStart: Date?
    }

    /// Plan Chef progression from the selected planet and the public cooking reference.
    /// Only public recipe slugs are requested from the catalogue.
    public func cookingProgress(in plan: PlayGoals, gameDay: String?, target: Int, reserving: [String: Int],
                                offset: Int = 0, clock: BeforeResetGuide? = nil) async throws -> String {
        try await cookingProgressPage(in: plan, gameDay: gameDay, target: target, reserving: reserving, offset: offset, clock: clock).text
    }

    /// Restart a clock-based shortlist if its previous page was calculated before reset.
    public func cookingProgressPage(in plan: PlayGoals, gameDay: String?, target: Int, reserving: [String: Int],
                                    offset: Int = 0, clock: BeforeResetGuide? = nil,
                                    previousGameDayStart: Date? = nil, language: String = "eng",
                                    copy: AdviceLanguage = .tool) async throws -> CookingProgressPage {
        let now = clock?.now ?? Date.now
        let names = copy == .player ? await reader.displayNames(GameLanguage(rawValue: language) ?? .eng) : GameNames()
        let (plan, warning) = plan.planningBag(at: now, copy: copy)
        let dayStart = clock?.gameDayStart
        let gameDayChanged = offset > 0 && dayStart != nil && previousGameDayStart.map { $0 != dayStart } == true
        let pageOffset = gameDayChanged ? 0 : offset
        let readings = CookingReadings(plan.cookingReports, gameDay: gameDay, clock: clock, at: now)
        let level = readings.fact { $0.chefLevel }?.value
        let ids = Set(readings.dated.flatMap { ($0.report.dishes ?? [:]).keys })
        var headings = [copy.core("Chef progression to Level %@", target)]
        if let warning { headings.append(warning) }
        if let warning = plan.recipeTimeWarning(at: now, copy: copy) { headings.append(warning) }
        if gameDayChanged { headings.append(copy.core("A new game day started. Showing the first group of recipes again.")) }
        if let clock, let start = dayStart, let reset = clock.reset {
            let basis = clock.usedReportedReset ? copy.core("reported reset") : copy.core("published server schedule")
            headings.append(copy.core("Game day started %@ · %@.", clock.local(start), basis))
            headings.append(copy.core("Next game reset · %@", clock.local(reset)))
            if let words = clock.inWords { headings.append(words) }
            if !clock.usedReportedReset { headings.append(BeforeResetGuide.resetSource) }
        } else {
            headings.append(copy.core("Game day: %@", gameDay ?? copy.core("unconfirmed")))
        }
        var lines = headings + readings.summary(copy: copy)
        if level == nil { lines.append(copy.core("Confirm the current Chef Level to check discovery unlocks.")) }
        let historical = readings.historical.filter { row in
            let report = row.report
            return report.repeatXPCapReached != nil || (report.dishes ?? [:]).values.contains {
                $0.dailyCapReached != nil || $0.cookedToday != nil || $0.remainingToday != nil
            }
        }.max { ($0.date, $0.report.reportID) < ($1.date, $1.report.reportID) }?.report
        if let report = historical {
            let rule = clock == nil ? copy.core("Only a confirmed matching game day affects this plan.") : copy.core("Only captures in the current reset window affect this plan.")
            lines.append(copy.isTool
                ? "Historical cap/counter readings exist [\(report.reportID), \(report.observedAt)]. \(rule) Open list_cooking_reports to see all readings."
                : copy.core("There are older readings of the cap and counter from %@. %@ Your cooking reports show them all.",
                            report.instant.map { copy.stamp($0) } ?? report.observedAt, rule))
        }
        if !reserving.isEmpty {
            lines.append("Set aside in both rotations: \(copy.names(reserving.sorted { $0.key < $1.key }.map { "\($0.value) × \(plan.stackLabel($0.key))" }))")
            lines += plan.reserveChecks(reserving, at: now, copy: copy)
        }
        lines.append(copy.core("Per-dish proficiency and repeat Chef XP have separate limits. Published XP and cap amounts disagree. Follow the in-game counters, XP target and game clock."))
        guard let guide = try? await dishGuide(language: language) else {
            try Task.checkCancellation()
            lines.append(copy.core("Cooking reference unavailable. The saved readings above remain available. Try the catalogue again for milestones, exact requirements and rotations."))
            return CookingProgressPage(text: lines.joined(separator: "\n"), nextOffset: nil, gameDayStart: dayStart)
        }
        let qualifying = ids.filter { (readings.tier($0, thresholds: guide.tierThresholds) ?? 0) >= 3 }
        lines.append(copy.core("Observed Tier 3 or higher: %@. Unreported dishes may add to that count.", qualifying.count))
        let milestones = guide.milestones.filter { $0.level > (level ?? 0) && $0.level <= target }
        if milestones.isEmpty, (level ?? 0) < target { lines.append(copy.core("No matching milestones are listed in the public table.")) }
        if let level, level >= target { lines.append(copy.core("The reported level already reaches this target.")) }
        let learnedTotal = readings.fact { $0.learnedTotal }?.value
        let proficientTotal = readings.fact { $0.proficientTotal }?.value
        for milestone in milestones {
            lines.append(milestone.line(copy: copy))
            if let gap = milestone.reportedGap(learned: learnedTotal, proficient: proficientTotal, copy: copy) { lines.append("  " + gap) }
        }
        lines.append(copy.core("Cooking reference: https://miracleparade.com/data/cooking"))
        let cookware = readings.cookware
        func needsCookwareCheck(_ station: String?) -> Bool {
            station.flatMap { cookware[MemoGuide.Appliance.key($0)] }.map { $0.value != .available } ?? false
        }
        let learned = guide.learned(in: plan, at: now)
        let discoveries = guide.ideas(in: plan, chefLevel: level, cookware: nil, at: now)
        let future = guide.ideas(in: plan, chefLevel: target, cookware: nil, at: now).filter {
            guard let level, let unlockAt = $0.dish.level else { return false }
            return unlockAt > level
        }
        if !future.isEmpty {
            lines.append("After leveling: \(copy.names(future.prefix(5).map { "\($0.title) (\($0.dish.conditions(copy: copy)))" }))")
        }

        let discoveryLeads = try await pantryLeads(in: plan, reserving: reserving, dishes: discoveries.map(\.dish))
        func rankedDishes(_ dishes: [DishGuide.Dish], proficiency: Bool) -> [DishGuide.Dish] {
            var seen = Set<String>()
            let unique = dishes.filter { seen.insert($0.id).inserted }
            return unique.sorted { a, b in
                func rank(_ dish: DishGuide.Dish) -> (Int, Int, Int, Int, Double, String) {
                    let percent = readings.fact { $0.dishes?[dish.id]?.proficiencyPercent }?.value ?? 0
                    let later = needsCookwareCheck(dish.cookware) || !readings.dailyLimit(dish.id).canTry ||
                        (proficiency && qualifying.contains(dish.id))
                    let leads = proficiency ? 0 : discoveryLeads[dish.id, default: 0]
                    return (later ? 1 : 0, -leads, dish.cookingCategory == "Simple" ? 0 : 1, proficiency ? -percent : (dish.level ?? Int.max),
                            dish.listedMinSellPrice ?? .infinity, dish.id)
                }
                return rank(a) < rank(b)
            }
        }
        let pageSize = 8
        let blocked = Set(discoveries.filter { idea in
            let state = PlayGoals.recipeKnowledge(idea.observation, legacy: idea.entry, at: now)
            return state == .locked || state == .pending
        }.map(\.id))
        let proficiencyDishes = rankedDishes(learned, proficiency: true)
        let discoveryDishes = rankedDishes(discoveries.map(\.dish), proficiency: false)
        let selected = proficiencyDishes.dropFirst(pageOffset).prefix(pageSize).map { ($0, true) } +
            discoveryDishes.dropFirst(pageOffset).prefix(pageSize).map { ($0, false) }

        var candidates: [CookingCandidate] = []
        for (dish, known) in selected {
            let name = copy == .player ? names.playerName(dish.id, fallback: dish.name ?? dish.id) : dish.name ?? dish.id
            guard let slug = dish.slug, let detail = try? await recipe(slug, language: language), detail.id == dish.id else {
                try Task.checkCancellation()
                lines.append(copy.core("%@: exact recipe details unavailable. Check %@.", name, dish.conditions(copy: copy)))
                continue
            }
            let limit = readings.dailyLimit(dish.id)
            let station = detail.station ?? dish.cookware
            let next: CookingCandidate.Next
            let remaining: Int?
            if case .today(let count) = limit { remaining = count } else { remaining = nil }
            if needsCookwareCheck(station) { next = .unlock }
            else if case .conflicting = limit { next = .checkLimit }
            else if known && qualifying.contains(dish.id) { next = .optional }
            else if case .capped = limit { next = .reset }
            else if !known && (level == nil || dish.level == nil || detail.sourceType != "chef" ||
                               blocked.contains(dish.id)) { next = .unlock }
            else { next = .today }
            let saved = SavedRecipe(detail)
            let packing = RecipePacking.cooking([(saved, 1)], in: plan, reserving: reserving, names: names, copy: copy)
            let candidate = CookingCandidate(recipe: saved, known: known, next: next, remaining: known ? remaining : nil,
                                             covered: packing.covered)
            candidates.append(candidate)
            let label = copy == .player ? name : "\(name) [\(dish.id)]"
            lines.append("\(label) · \(candidate.label(copy: copy)) · \(dish.conditions(copy: copy))" +
                         (packing.covered ? copy.core(" · recorded stock covers one after reserves") : copy.core(" · check pantry or ingredient requirements")))
            if let station, let evidence = cookware[MemoGuide.Appliance.key(station)] {
                lines.append("  " + evidence.line(copy.core("Cookware · %@", station), copy: copy))
            }
            if case .conflicting(let ids) = limit {
                lines.append(copy.core("  Check the dish in game before cooking. Reports disagree: %@", copy.names(ids)))
            }
            if next == .reset {
                var again = ""
                if let clock, let reset = clock.reset { again = copy.core(" The next reset is %@.", clock.local(reset)) }
                lines.append(copy.core("  Reported at its daily cap. Cook it after the reset that follows that report.") + again)
            }
            if known, next == .today {
                if let remaining { lines.append(copy.core("  %@ proficiency cooks reported remaining for this game day.", remaining)) }
                else { lines.append(copy.core("  Today's remaining proficiency capacity is unknown. Check after each cook.")) }
            }
            if next == .today, packing.canLookUpStops { lines.append("  " + packing.nextAction) }
            if let teacher = detail.neighborTeacher { lines.append(copy.core("  Recipe teacher: %@", teacher)) }
            else if let source = detail.sourceText ?? detail.sourceType { lines.append(copy.core("  Listed recipe source: %@", source)) }
            if !dish.secretTeachers.isEmpty {
                lines.append(copy.core("  Secret recipe teacher: %@ · Check the Neighbor event in game.", copy.names(dish.secretTeachers)))
            }
            if let memo = detail.cookwareMemo { lines.append(copy.core("  Cookware Memo: %@", memo)) }
            if let tier = readings.tier(dish.id, thresholds: guide.tierThresholds) { lines.append(copy.core("  Observed proficiency tier: %@", tier)) }
            if let progress = readings.fact(false, { $0.dishes?[dish.id]?.proficiencyPercent }) { lines.append("  " + progress.line("Proficiency %", copy: copy)) }
            lines += saved.instructions(copy: copy, names: names).dropFirst().map { "  " + $0 }
        }
        if selected.isEmpty { lines.append(copy.core("No recipe candidates on this page. Confirm learned cards separately from cooking progress.")) }
        let nextOffset = pageOffset < max(proficiencyDishes.count, discoveryDishes.count) - pageSize ? pageOffset + pageSize : nil
        if let nextOffset { lines.append(copy.core("More recipe candidates at offset %@.", nextOffset)) }
        let eligible = candidates.filter { $0.next == .today && $0.covered }.sorted {
            ($0.cost, $0.recipe.slug) < ($1.cost, $1.recipe.slug)
        }
        lines += ["", copy.core("Proficiency first"), Self.cookingRotation(eligible.filter(\.known) + eligible.filter { !$0.known }, plan, reserving, names: names, copy: copy),
                  "", copy.core("Discovery first"), Self.cookingRotation(eligible.filter { !$0.known } + eligible.filter(\.known), plan, reserving, names: names, copy: copy),
                  copy.core("These are alternatives using the same pantry. Try one cook at a time when the cap is unknown. Use plan_gathering_trip for missing exact ingredients. No counts or recipe marks changed.")]
        return CookingProgressPage(text: lines.joined(separator: "\n"), nextOffset: nextOffset, gameDayStart: dayStart)
    }

    private static func cookingRotation(_ candidates: [CookingCandidate], _ plan: PlayGoals, _ reserves: [String: Int],
                                        names: GameNames, copy: AdviceLanguage) -> String {
        var chosen: [(recipe: SavedRecipe, crafts: Int)] = []
        var capacities: [Int] = []
        var packing: RecipePacking?
        for row in candidates {
            let next = chosen + [(row.recipe, 1)]
            let packed = RecipePacking.cooking(next, in: plan, reserving: reserves, names: names, copy: copy)
            guard packed.covered else { continue }
            chosen = next
            capacities.append(row.remaining ?? 1)
            packing = packed
        }
        for index in chosen.indices where capacities[index] > 1 {
            var low = 1
            var high = capacities[index]
            // Counted stock only. Each trial keeps all the other dishes and can reassign flexible slots.
            while low < high {
                let gap = high - low
                let middle = low + gap / 2 + gap % 2
                var next = chosen
                next[index].crafts = middle
                let packed = RecipePacking.cooking(next, in: plan, reserving: reserves, names: names, copy: copy)
                if packed.covered {
                    low = middle
                    packing = packed
                } else {
                    high = middle - 1
                }
            }
            chosen[index].crafts = low
        }
        guard let packing else { return copy.core("No cook in this shortlist is covered by the dated, unreserved counts and known requirements.") }
        let actions = copy.names(chosen.map { row in
            "\(row.crafts) × \(copy == .player ? names.playerRecipe(row.recipe) : row.recipe.title)"
        })
        return actions + "\n" + packing.report
    }
}

private struct CookingCandidate {
    enum Next { case today, reset, unlock, checkLimit, optional }
    let recipe: SavedRecipe
    let known: Bool
    let next: Next
    let remaining: Int?
    let covered: Bool

    var cost: Int {
        recipe.requirements?.reduce(0) { total, slot in
            let sum = total.addingReportingOverflow(slot.quantity ?? 100)
            return sum.overflow ? Int.max : sum.partialValue
        } ?? Int.max
    }

    func label(copy: AdviceLanguage) -> String {
        switch next {
        case .today: known ? copy.core("raise proficiency today") : copy.core("discovery candidate today")
        case .reset: copy.core("wait for the in-game reset before progressing this dish")
        case .checkLimit: copy.core("check today's conflicting limit reports")
        case .unlock: copy.core("check the unlock or cookware first")
        case .optional: copy.core("already observed at Tier 3 or higher")
        }
    }
}
