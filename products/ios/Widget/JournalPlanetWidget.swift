import SwiftUI
import WidgetKit

@main
struct JournalPlanetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MyLittlePlanet", provider: PlanetViewProvider()) { _ in
            let content = VStack(spacing: 5) {
                JournalPlanetIllustration(rotation: 0.45).accessibilityHidden(true)
                Text("My little planet").font(.caption.weight(.medium))
            }
            .widgetURL(JournalWidgetRoute.landmark)
            if #available(iOS 17, *) {
                content.containerBackground(.fill.tertiary, for: .widget)
            } else {
                content.padding(12)
            }
        }
        .configurationDisplayName("My little planet")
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
