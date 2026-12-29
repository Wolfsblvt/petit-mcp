import AppIntents
import SwiftUI
import WidgetKit

@main
struct JournalWidgets: WidgetBundle {
    var body: some Widget {
        NextStepWidget()
        JournalPlanetWidget()
        if #available(iOSApplicationExtension 18.0, *) {
            JournalQuickControls().body
        }
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct JournalQuickControls: WidgetBundle {
    var body: some Widget {
        ScreenshotsControl()
        NoteControl()
        CatchesControl()
    }
}

// The system creates each control without arguments, so every action needs its own type.
@available(iOSApplicationExtension 18.0, *)
private struct ScreenshotsControl: ControlWidget {
    var body: some ControlWidgetConfiguration { quickControl(.screenshots) }
}

@available(iOSApplicationExtension 18.0, *)
private struct NoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration { quickControl(.note) }
}

@available(iOSApplicationExtension 18.0, *)
private struct CatchesControl: ControlWidget {
    var body: some ControlWidgetConfiguration { quickControl(.catches) }
}

@available(iOSApplicationExtension 18.0, *)
@MainActor
private func quickControl(_ action: JournalQuickAction) -> some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: action.identifier) {
        ControlWidgetButton(action: OpenJournalQuickAction(action)) {
            Label {
                Text(action.title)
            } icon: {
                Image(systemName: action.symbol)
            }
        }
    }
    .displayName(action.title)
}

struct NextStepWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: JournalWidgetRoute.planKind, provider: NextStepProvider()) { entry in
            NextStepView(entry: entry).environment(\.locale, PlayerLanguage.locale)
        }
        .configurationDisplayName("Your next step")
        .description("The first steps of your play plan, as you last left it.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

private struct NextStepView: View {
    let entry: NextStepProvider.Entry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular || family == .accessoryInline { lockScreen } else { homeScreen }
    }

    /// Goal names can be personal, so they follow the player's choice to hide Lock Screen details.
    @ViewBuilder private var lockScreen: some View {
        let line = LockScreenPlanLine(plan: entry.plan, date: entry.date, inline: family == .accessoryInline)
            .privacySensitive()
            .widgetURL(JournalWidgetRoute.today)
        if #available(iOS 17, *) {
            line.containerBackground(for: .widget) { Color.clear }
        } else {
            line
        }
    }

    @ViewBuilder private var homeScreen: some View {
        let wide = family != .systemSmall
        let card = HomeScreenPlanCard(plan: entry.plan, date: entry.date, wide: wide)
            .widgetURL(JournalWidgetRoute.today)
        if #available(iOS 17, *) {
            card.containerBackground(for: .widget) { HomeScreenPlanSky(wide: wide) }
        } else {
            card.padding(16).background(HomeScreenPlanSky(wide: wide))
        }
    }
}

private struct NextStepProvider: TimelineProvider {
    struct Entry: TimelineEntry {
        let date: Date
        let plan: HomeScreenPlan?
    }

    private static let example = HomeScreenPlan(planetName: String(localized: "Your planet"), steps: [
        .init(title: String(localized: "Water the pear trees"), minutes: 5),
        .init(title: String(localized: "Pick the ripe pears"), minutes: 10),
        .init(title: String(localized: "Visit a Neighbor"), minutes: nil)
    ], hasOpenGoals: true, savedAt: .now, reset: nil)

    func placeholder(in context: Context) -> Entry { Entry(date: .now, plan: Self.example) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : Entry(date: .now, plan: saved))
    }

    /// The app reloads this after a visit. In between, only the day and the reset change what is shown.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let plan = saved
        let now = Date.now
        let entries = ([now] + (plan?.changes(after: now) ?? [])).map { Entry(date: $0, plan: plan) }
        completion(Timeline(entries: entries, policy: plan == nil ? .never : .atEnd))
    }

    private var saved: HomeScreenPlan? { try? HomeScreenPlanFile.device?.read() }
}

struct JournalPlanetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MyLittlePlanet", provider: PlanetViewProvider()) { _ in
            let content = VStack(spacing: 5) {
                JournalPlanetIllustration(rotation: 0.45).accessibilityHidden(true)
                Text("Your planet").font(.caption.weight(.medium))
            }
            .widgetURL(JournalWidgetRoute.landmark)
            if #available(iOS 17, *) {
                content.containerBackground(.fill.tertiary, for: .widget)
            } else {
                content.padding(12)
            }
        }
        .configurationDisplayName("Your planet")
        .description("A quiet view that takes you back to your journal.")
        .supportedFamilies([.systemSmall])
    }
}

private struct PlanetViewProvider: TimelineProvider {
    struct Entry: TimelineEntry { let date: Date }

    func placeholder(in context: Context) -> Entry { Entry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .never))
    }
}
