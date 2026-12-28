#if !JOURNAL_WIDGET
import PlanetCore
#endif
import SwiftUI

/// The next step on the Home Screen and in the app's preview of it.
struct HomeScreenPlanCard: View {
    let plan: HomeScreenPlan?
    let date: Date
    let wide: Bool

    private let honey = Color(red: 1, green: 0.81, blue: 0.36)
    private let honeyInk = Color(red: 0.19, green: 0.13, blue: 0.23)
    private let paper = Color(red: 1, green: 0.96, blue: 0.84)
    private let quiet = Color(red: 0.79, green: 0.80, blue: 0.92)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if plan?.planetName != nil || (wide && plan?.steps.first?.minutes != nil) {
                HStack(spacing: 8) {
                    if let name = plan?.planetName {
                        Text(name).font(.caption).foregroundStyle(quiet).lineLimit(1)
                    }
                    if wide { minutes }
                }
            }
            Text(title).font(.system(.headline, design: .rounded).weight(.bold))
                .lineLimit(wide ? 2 : 3).minimumScaleFactor(0.8)
            if !wide { minutes }
            if wide, let plan {
                ForEach(Array(plan.steps.dropFirst().enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("Then: " + step.title).lineLimit(plan.steps.count > 2 ? 1 : 2)
                        if let minutes = step.minutes { Text("· \(minutes) min").fixedSize() }
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                }
            }
            Spacer(minLength: 0)
            footer
        }
        .foregroundStyle(paper)
        // The little planet fills this corner.
        .padding(.trailing, wide ? 104 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private var minutes: some View {
        if let minutes = plan?.steps.first?.minutes {
            Text("\(minutes) min")
                .font(.caption.weight(.semibold))
                .foregroundStyle(fresh ? honeyInk : paper)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(fresh ? honey : .white.opacity(0.18), in: Capsule())
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            if let savedOn {
                Text(fresh ? savedOn.prefix(1).uppercased() + savedOn.dropFirst() : "From \(savedOn)")
                    .accessibilityLabel("Plan from \(savedOn)")
            } else {
                Text(invitation)
            }
            if wide, let reset = plan?.nextReset(after: date) {
                (Text(" · Daily reset in ") + Text(reset, style: .timer)).monospacedDigit()
            }
        }
        .lineLimit(wide ? 1 : 4)
        .font(.caption2).foregroundStyle(quiet).minimumScaleFactor(0.8)
        .padding(.trailing, wide ? 0 : 58)
    }

    private var fresh: Bool { plan?.isFromToday(at: date) == true }
    private var title: String { HomeScreenPlan.firstLine(of: plan) }

    private var savedOn: String? {
        guard let plan, !fresh || !plan.steps.isEmpty else { return nil }
        return fresh ? "today, \(plan.savedAt.formatted(date: .omitted, time: .shortened))"
            : plan.savedAt.formatted(.dateTime.month().day())
    }

    private var invitation: String {
        guard let plan else { return "Open Today to choose a first step." }
        return plan.hasOpenGoals ? "Open Today to try more time." : "Add a goal, or just look around."
    }
}

/// The next step above or below the clock, where the system chooses the colors.
struct LockScreenPlanLine: View {
    let plan: HomeScreenPlan?
    let date: Date
    let inline: Bool

    var body: some View {
        if inline {
            Text(([HomeScreenPlan.firstLine(of: plan)] + details.prefix(1)).joined(separator: " · "))
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text(HomeScreenPlan.firstLine(of: plan)).font(.system(.headline, design: .rounded))
                    .lineLimit(2).minimumScaleFactor(0.8)
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    /// An older plan names its day before anything else, because there is room for little more.
    private var details: [String] {
        guard let plan else { return [] }
        let minutes = plan.steps.first?.minutes.map { "\($0) min" }
        guard plan.isFromToday(at: date) else {
            return ["From " + plan.savedAt.formatted(.dateTime.month().day())] + [minutes].compactMap { $0 }
        }
        return [minutes, plan.planetName].compactMap { $0 }
    }
}

private extension HomeScreenPlan {
    static func firstLine(of plan: Self?) -> String {
        guard let plan else { return "Plan your next visit" }
        if let step = plan.steps.first { return step.title }
        return plan.hasOpenGoals ? "No saved goal fits your usual time" : "Nothing left on your plan"
    }
}

/// Dusk over the journal's little planet, reaching the edges of the widget.
struct HomeScreenPlanSky: View {
    let wide: Bool

    var body: some View {
        LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.29), Color(red: 0.17, green: 0.21, blue: 0.45),
                                Color(red: 0.32, green: 0.28, blue: 0.51)], startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .bottomTrailing) {
                Image("WidgetWorld").resizable().scaledToFit()
                    .frame(width: wide ? 160 : 112)
                    .offset(x: wide ? 26 : 33, y: wide ? 54 : 38)
            }
            .clipped()
            .accessibilityHidden(true)
    }
}
