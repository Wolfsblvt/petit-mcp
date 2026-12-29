import Foundation

/// A device-local minimum for one exact market grade. Each result is evaluated from the open display.
public struct PriceWatch: Codable, Equatable, Identifiable, Sendable {
    public let itemID: String
    public let name: String
    public let minimum: Int
    public var id: String { itemID }
    public var label: String { "\(name) [\(itemID)] · target \(minimum) Dough per unit" }

    public struct Result: Sendable {
        public let reached: Bool
        public let advice: MarketAdvice
        public let price: Int?

        init(reached: Bool, advice: MarketAdvice, price: Int? = nil) {
            self.reached = reached
            self.advice = advice
            self.price = price
        }
    }

    public func evaluate(_ reading: HomeShopReading, at now: Date, language: AdviceLanguage = .tool) -> Result {
        guard reading.observedAt <= now, let end = reading.endsAt, now < end else {
            return Result(reached: false, advice: MarketAdvice(language.core("Refresh the shop to check this target.")))
        }
        let homeRows = reading.bids.filter { $0.itemID == itemID }
        let home = homeRows.allSatisfy { $0.unitPrice == homeRows.first?.unitPrice } ? homeRows.first?.unitPrice : nil
        let board = reading.board.flatMap { $0.observedAt <= now && now < ($0.endsAt ?? end) ? $0 : nil }
        let buyers = board?.rankedOffers(itemID: itemID).ranked ?? []
        let outsideFilter = board?.leavesAwayBidsUnchecked(for: itemID) == true
        let coverage: String
        if outsideFilter {
            coverage = "\n" + language.core("The saved board filter leaves away bids unchecked for this grade.")
        } else if let saved = reading.board, saved.observedAt > now {
            coverage = "\n" + language.core("Check the board observation time before comparing buyers.")
        } else if board == nil {
            coverage = "\n" + (reading.board == nil ? language.core("No paired buyer board. Check away bids separately.")
                : language.core("Board expired. Read it again before comparing buyers."))
        } else {
            coverage = ""
        }
        let price: Int
        let code: String?
        if let board = buyers.first, board.unitPrice > (home ?? -1) {
            price = board.unitPrice
            code = board.code
        } else if let home {
            price = home
            code = nil
        } else {
            return Result(reached: false, advice: MarketAdvice(language.core("No confirmed bid for this grade in the saved display.") + coverage))
        }
        let reached = price >= minimum
        let below = board == nil || outsideFilter ? language.core("Home below target") : language.core("Below target")
        let status = reached ? language.core("Target met") : below
        let buyer = code.map { language.core("buyer ") + $0 } ?? language.core("home")
        var text = language.core("%@ · %@ Dough per unit · %@", status, price, buyer) + coverage
        guard reached, let code else { return Result(reached: reached, advice: MarketAdvice(text), price: price) }
        let backup = buyers.dropFirst().first { $0.unitPrice >= minimum && $0.unitPrice > (home ?? -1) }
        if let backup {
            text += "\n" + language.core("Backup buyer %@ · %@ Dough per unit", backup.code, String(backup.unitPrice))
        }
        if let home {
            let comparison = home >= minimum ? language.core("also meets target") : language.core("%@ below target", minimum - home)
            text += "\n" + language.core("Home · %@ Dough per unit · %@", String(home), comparison)
        } else {
            text += "\n" + language.core("No confirmed home bid for this grade.")
        }
        return Result(reached: true, advice: MarketAdvice(text, visitCode: code, backupVisitCode: backup?.code), price: price)
    }
}

/// A dated match survives a later refresh. Never put a buyer code or a player record in the alert.
public struct PriceNotice: Codable, Equatable, Sendable {
    public let itemID: String
    public let price: Int
    public let observedAt: Date
    public let endsAt: Date
    public let periodEnd: Date

    init?(watch: PriceWatch, reading: HomeShopReading, at now: Date) {
        let result = watch.evaluate(reading, at: now)
        guard result.reached, let price = result.price, let periodEnd = reading.endsAt else { return nil }
        let board = result.advice.visitCode == nil ? nil : reading.board
        self.itemID = watch.itemID
        self.price = price
        self.observedAt = board?.observedAt ?? reading.observedAt
        self.endsAt = min(periodEnd, board?.endsAt ?? periodEnd)
        self.periodEnd = periodEnd
    }
}

/// The watch screen and Sprout describe the same current device settings.
public struct PriceNoticeSettings: Sendable {
    public let allowed: Bool
    public let liveChecks: Bool
    public let backgroundChecks: Bool

    public init(allowed: Bool, liveChecks: Bool, backgroundChecks: Bool) {
        self.allowed = allowed
        self.liveChecks = liveChecks
        self.backgroundChecks = backgroundChecks
    }

    public func message(for watch: PriceWatch, in plan: PlayGoals, at now: Date = .now,
                        language: AdviceLanguage = .tool) -> String {
        guard plan.notifies(watch) else { return language.core("Notifications off for this watch.") }
        guard allowed else { return language.core("Paused. Allow notifications in iOS Settings.") }
        if let end = plan.notifiedPeriod(for: watch), end > now {
            if language.isTool { return "Alert requested for the period ending " + end.formatted() + "." }
            return language.core("Alert requested for the period ending %@.", language.stamp(end))
        }
        guard liveChecks else { return language.core("On for manual checks. Live price checks are off in Market.") }
        return backgroundChecks ? language.core("On for live and background checks.") : language.core("On while using the app. Background checks are off.")
    }

    public static let timing = "Once per price period, when a check finds your price. iOS decides when background checks run. A price can come and go unseen."

    public static func timing(copy: AdviceLanguage) -> String { copy.core(timing) }
}

extension HomeShopReading {
    /// Resolve drafts and saved targets against the same exact market grade.
    public func priceWatch(itemID: String, minimum: Int) -> PriceWatch? {
        guard minimum > 0, let bid = watchableCrops.first(where: { $0.itemID == itemID }) else { return nil }
        return PriceWatch(itemID: itemID, name: bid.label, minimum: minimum)
    }

    /// Times when a saved display can give different advice without a new reading.
    public func priceChanges(minutes: Int? = nil, agenda: PlayAgenda? = nil) -> [Date] {
        var dates = [observedAt, board?.observedAt].compactMap { $0 }
        for deadline in Set([endsAt, comparisonEnd].compactMap { $0 }) {
            dates.append(deadline)
            if let start = watchPriorityStart(minutes: minutes, deadline: deadline) { dates.append(start) }
            if let agenda { dates += watchCheckpoints(for: agenda, deadline: deadline).map(\.start) }
        }
        return dates.sorted()
    }

    /// Reconsider a bid as soon as its deadline moves inside the player's visit.
    public func watchPriorityStart(minutes: Int?, deadline: Date? = nil) -> Date? {
        guard let minutes, minutes > 0 else { return nil }
        return (deadline ?? endsAt)?.addingTimeInterval(-Double(minutes) * 60)
    }

    /// In visit order, when would starting the plan put each estimated finish at the bid deadline?
    public func watchCheckpoints(for agenda: PlayAgenda, deadline: Date? = nil) -> [(start: Date, goal: PlayGoal)] {
        guard var start = deadline ?? endsAt else { return [] }
        var checkpoints: [(Date, PlayGoal)] = []
        for goal in agenda.selected {
            guard let minutes = goal.minutes else { break }
            start = start.addingTimeInterval(-Double(minutes) * 60)
            checkpoints.append((start, goal))
        }
        return checkpoints
    }

    /// The caller still checks each exact grade against the display before showing this advice.
    public func watchLead(at now: Date, minutes: Int?, agenda: PlayAgenda, watches: [PriceWatch] = [],
                          names: GameNames = .init(), language: AdviceLanguage = .tool) -> String? {
        let travel = watches.contains { $0.evaluate(self, at: now).advice.visitCode != nil }
        guard observedAt <= now, let deadline = travel ? comparisonEnd : endsAt, now < deadline else { return nil }
        if let crossing = watchCheckpoints(for: agenda, deadline: deadline).first(where: { now >= $0.start }) {
            let goal = language == .player ? names.playerGoal(crossing.goal) : names.goal(crossing.goal)
            return language.core("Check the bid before “%@”. Based on your estimates, it would expire by the time you finish that goal.", goal)
        }
        if let start = watchPriorityStart(minutes: minutes, deadline: deadline), now >= start {
            return language.core("Check the bid first. This price period ends during your visit.")
        }
        if agenda.selected.isEmpty { return language.core("Check the bid first. A price target has been met.") }
        return nil
    }

    public var watchableCrops: [Bid] {
        var seen = Set<String>()
        return (bids + boardOnlyCrops).filter { bid in
            guard let id = bid.itemID, !id.isEmpty else { return false }
            return seen.insert(id).inserted
        }
    }

    public func watchReport(_ watches: [PriceWatch], at now: Date, matchesOnly: Bool = false,
                            names: GameNames = .init(), language: AdviceLanguage = .tool) -> String {
        let lines = watches.compactMap { watch -> String? in
            let result = watch.evaluate(self, at: now, language: language)
            if matchesOnly && !result.reached { return nil }
            let label = watch.label(names: names, copy: language)
            return label + "\n" + result.advice.text
        }
        guard !lines.isEmpty else { return matchesOnly ? "" : language.core("No price watches saved on this device.") }
        var report = [language.core("Starmigo home shop · %@ · %@", language.stamp(observedAt), period(at: now, language: language))]
        if let endsAt { report.append(language.core("Period ends: %@",
                                                    language.stamp(endsAt))) }
        report.append(board?.coverage(language: language) ?? language.core("Home bids only. No buyer board saved with this display."))
        return (report + lines + [language.core("Check the bid in game. This shop has no planet ID.")]).joined(separator: "\n")
    }
}

extension PriceWatch {
    public func label(names: GameNames, copy: AdviceLanguage) -> String {
        if copy.isTool { return names.watch(self) }
        return copy.core("%@ · target %@ Dough per unit", names.playerMarket(itemID, fallback: name), copy.number(minimum))
    }
}
