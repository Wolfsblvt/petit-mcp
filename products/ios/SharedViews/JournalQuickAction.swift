import AppIntents
import Foundation

/// A shared destination for controls, the Home Screen menu and the journal.
enum JournalQuickAction: String, CaseIterable, Sendable {
    case screenshots, note, catches

    var title: LocalizedStringResource {
        switch self {
        case .screenshots: "Add Screenshots"
        case .note: "Write a Page"
        case .catches: "Catch Now"
        }
    }

    var symbol: String {
        switch self {
        case .screenshots: "photo.on.rectangle"
        case .note: "square.and.pencil"
        case .catches: "ladybug"
        }
    }

    var identifier: String { "com.wolfsblvt.petitplanet.journal.quick.\(rawValue)" }
}

@available(iOS 18.0, *)
extension JournalQuickAction: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Journal page" }

    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        // Xcode reads these at build time, so they repeat the titles and symbols as literals.
        [
            .screenshots: DisplayRepresentation(title: "Add Screenshots", image: .init(systemName: "photo.on.rectangle")),
            .note: DisplayRepresentation(title: "Write a Page", image: .init(systemName: "square.and.pencil")),
            .catches: DisplayRepresentation(title: "Catch Now", image: .init(systemName: "ladybug")),
        ]
    }
}

/// WidgetKit discovers this intent in both targets and runs the foreground action in the app.
@available(iOS 18.0, *)
struct OpenJournalQuickAction: OpenIntent {
    static let title: LocalizedStringResource = "Open Journal Page"
    static var openAppWhenRun: Bool { true }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Page") var target: JournalQuickAction

    init() {}
    init(_ target: JournalQuickAction) { self.target = target }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !JOURNAL_WIDGET
        JournalRequest.shared.quickAction = target
        #endif
        return .result()
    }
}
