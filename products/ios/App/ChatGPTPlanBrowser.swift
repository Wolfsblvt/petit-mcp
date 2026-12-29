import AuthenticationServices
import Foundation
import PlanetTools
#if DEBUG && CHATGPT_PLAN_BROWSER_TEST && targetEnvironment(simulator)
import SwiftUI
#endif
import UIKit

/// Keep the system sign-in sheet over this app while its loopback listener receives the HTTP redirect.
@MainActor
final class ChatGPTPlanBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: UIWindow
    private var browser: ASWebAuthenticationSession?

    init(window: UIWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func signIn(to plan: ChatGPTPlanSession, account: String?, consent: Bool) async throws {
        let listener = try ChatGPTPlanListener()
        defer {
            listener.stop()
            dismiss()
        }
        try await withTaskCancellationHandler {
            let port = try await listener.start()
            let attempt = try await plan.begin(port: port, account: account, consent: consent)
            do {
                let callback = try await listener.receive(attempt) {
                    present(attempt.url, listener: listener)
                }
                dismiss()
                try await plan.complete(attempt, callback: callback)
            } catch {
                await plan.cancel(attempt)
                throw error
            }
        } onCancel: {
            Task { @MainActor in listener.stop(CancellationError()) }
        }
    }

    private func present(_ url: URL, listener: ChatGPTPlanListener) -> Bool {
        // The loopback HTTP request completes authorization. The sheet has no app URL to match.
        let sheet = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { _, error in
            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            Task { @MainActor in
                if cancelled { listener.stop(CancellationError()) }
                else { listener.stop(ModelRequestError.planSignInFailed) }
            }
        }
        sheet.presentationContextProvider = self
        browser = sheet
        return sheet.start()
    }

    private func dismiss() {
        browser?.cancel()
        browser = nil
    }

#if DEBUG && CHATGPT_PLAN_BROWSER_TEST && targetEnvironment(simulator)
    func exerciseLoopback() async throws -> ChatGPTPlanListener.BrowserFixtureResult {
        let listener = try ChatGPTPlanListener()
        defer { dismiss() }
        return await withTaskCancellationHandler {
            await listener.exerciseBrowserHandoff { present($0, listener: listener) }
        } onCancel: {
            Task { @MainActor in listener.stop(CancellationError()) }
        }
    }
#endif
}

#if DEBUG && CHATGPT_PLAN_BROWSER_TEST && targetEnvironment(simulator)
/// A separate launch route for XCTest. It never uses the device account store or the provider's endpoints.
struct ChatGPTPlanBrowserJourney: View {
    @State private var window: UIWindow?
    @State private var status = "chatgpt-plan-handoff-ready"
    @State private var trial: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack {
            Button("Test ChatGPT sign-in window") {
                guard let window else { return }
                trial = Task { @MainActor in
                    defer { trial = nil }
                    do {
                        switch try await ChatGPTPlanBrowser(window: window).exerciseLoopback() {
                        case .redirectReceived: status = "chatgpt-plan-handoff-received"
                        case .fixtureNotReached: status = "chatgpt-plan-handoff-fixture-not-reached"
                        case .callbackNotReceived: status = "chatgpt-plan-handoff-callback-not-received"
                        }
                    } catch { status = "chatgpt-plan-handoff-listener-failed" }
                }
            }
            .accessibilityIdentifier("chatgpt-plan-handoff-start")
            .disabled(window == nil || trial != nil)
            Text(verbatim: status).accessibilityIdentifier("chatgpt-plan-handoff-status")
        }
        .background { CompanionWindow { window = $0 }.frame(width: 0, height: 0) }
        .onChange(of: scenePhase) { phase in
            if phase == .background { trial?.cancel() }
        }
    }
}
#endif
