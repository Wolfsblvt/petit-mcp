#if !JOURNAL_WIDGET
import PlanetCore
#endif
import SwiftUI

/// The next step on the Home Screen and in the app's preview of it.
struct HomeScreenPlanCard: View {
    let plan: HomeScreenPlan?
    let date: Date
    let wide: Bool

    static let night = Color(red: 0.10, green: 0.12, blue: 0.29)
    private let honey = Color(red: 1, green: 0.81, blue: 0.36)
    private let honeyInk = Color(red: 0.19, green: 0.13, blue: 0.23)
    private let paper = Color(red: 1, green: 0.96, blue: 0.84)
    private let quiet = Color(red: 0.79, green: 0.80, blue: 0.92)

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            lead
            if wide, let plan, plan.steps.count > 1 || plan.nextReset(after: date) != nil { rest(of: plan) }
        }
        .foregroundStyle(paper)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var lead: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let name = plan?.planetName {
                Text(name).font(.caption).foregroundStyle(quiet).lineLimit(1)
            }
            Text(title).font(.system(.headline, design: .rounded)).lineLimit(3).minimumScaleFactor(0.8)
            if let minutes = plan?.steps.first?.minutes {
                Text("\(minutes) min")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(fresh ? honeyInk : paper)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(fresh ? honey : .white.opacity(0.18), in: Capsule())
            }
            Spacer(minLength: 0)
            Text(footnote).font(.caption2).foregroundStyle(quiet).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rest(of plan: HomeScreenPlan) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if plan.steps.count > 1 {
                Text("After that").font(.caption).foregroundStyle(quiet)
                ForEach(Array(plan.steps.dropFirst().enumerated()), id: \.offset) { _, step in
                    Text(step.title + (step.minutes.map { " · \($0) min" } ?? "")).font(.footnote).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let reset = plan.nextReset(after: date) {
                (Text("Daily reset in ") + Text(reset, style: .timer))
                    .font(.caption2).foregroundStyle(quiet).monospacedDigit().lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fresh: Bool { plan?.isFromToday(at: date) == true }

    private var title: String {
        guard let plan else { return "Plan your next visit" }
        if let step = plan.steps.first { return step.title }
        return plan.hasOpenGoals ? "No saved goal fits your usual time" : "Nothing left on your plan"
    }

    private var footnote: String {
        guard let plan else { return "Open Today to choose a first step." }
        guard plan.isFromToday(at: date) else {
            return "Plan from \(plan.savedAt.formatted(.dateTime.month().day())). Open it to check today."
        }
        if plan.steps.isEmpty { return plan.hasOpenGoals ? "Open Today to try more time." : "Add a goal, or just look around." }
        return "Plan from today, \(plan.savedAt.formatted(date: .omitted, time: .shortened))"
    }
}
