import PlanetCore
import SwiftUI
import UIKit

/// Home Screen quick actions use scene connection options on cold launch and a scene callback when warm.
@MainActor
final class JournalAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.shortcutItems = JournalQuickAction.allCases.map { action in
            UIApplicationShortcutItem(type: action.identifier, localizedTitle: String(localized: action.title),
                                      localizedSubtitle: nil, icon: .init(systemImageName: action.symbol), userInfo: nil)
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = JournalSceneDelegate.self
        return configuration
    }
}

@MainActor
final class JournalSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { open(item) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(open(shortcutItem))
    }

    @discardableResult private func open(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = JournalQuickAction.allCases.first(where: { $0.identifier == item.type }) else { return false }
        JournalRequest.shared.quickAction = action
        return true
    }
}

/// Present over the visible page, including a sheet, so its navigation and any in-memory edit survive.
@MainActor
enum JournalQuickActionPresentation {
    static func openPending(names: GameNames) {
        let requests = JournalRequest.shared
        guard let action = requests.quickAction, UIApplication.shared.isProtectedDataAvailable,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil }),
              var presenter = scene.keyWindow?.rootViewController else { return }

        while let presented = presenter.presentedViewController { presenter = presented }
        if let transition = presenter.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { _ in
               Task { @MainActor in openPending(names: names) }
           }) { return }

        requests.quickAction = nil
        if (presenter as? QuickActionController)?.action == action { return }

        let page = QuickJournalPage(action: action, names: names) { [weak presenter] in
            presenter?.dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
        }
        let controller = QuickActionController(page: page)
        controller.modalPresentationStyle = .overFullScreen
        presenter.present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private final class QuickActionController: UIHostingController<QuickJournalPage> {
        var action: JournalQuickAction { rootView.action }

        init(page: QuickJournalPage) {
            super.init(rootView: page)
        }

        @MainActor required dynamic init?(coder: NSCoder) { return nil }
    }
}

private struct QuickJournalPage: View {
    let action: JournalQuickAction
    let names: GameNames
    let close: () -> Void

    var body: some View {
        Group {
            switch action {
            case .screenshots:
                ScreenshotInbox(scope: .personal, name: String(localized: "Personal journal"), shared: nil, screenshotsOnly: true, close: close)
            case .note:
                WriteMemoryPage(scope: .personal, name: String(localized: "Personal journal"), close: close) { _ in }
            case .catches:
                NavigationStack {
                    PlanetShortcutDestination(route: .init(page: .catches))
                        .barStays()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Close", action: close) }
                        }
                }
            }
        }
        .gameNames(names)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }
}
