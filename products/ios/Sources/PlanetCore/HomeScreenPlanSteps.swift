import Foundation

extension PlayGoals {
    /// Repeat Today's order with the player's usual time. A visit's leftover minutes end with that visit.
    public func homeScreenPlan(named name: String?, server: BeforeResetGuide.Server?, skipping skipped: Set<UUID> = [],
                               firstGoalID: UUID? = nil, estimates: [UUID: Int] = [:], at date: Date = .now,
                               calendar: Calendar = .current, names: GameNames = .init()) -> HomeScreenPlan {
        let agenda = forVisit(estimates: estimates)
            .agenda(skipping: skipped, firstGoalID: firstGoalID, on: date, calendar: calendar)
        let steps = agenda.selected.map { HomeScreenPlan.Step(title: names.playerGoal($0), minutes: $0.minutes) }
            + agenda.personalSteps.map { HomeScreenPlan.Step(title: $0.title, minutes: $0.minutes > 0 ? $0.minutes : nil) }
        let reset = BeforeResetGuide(now: date, server: server, localZone: calendar.timeZone, reportedReset: nil).reset
        return HomeScreenPlan(planetName: name, steps: steps, hasOpenGoals: goals.contains(where: \.isOpen),
                              savedAt: date, reset: reset)
    }
}
