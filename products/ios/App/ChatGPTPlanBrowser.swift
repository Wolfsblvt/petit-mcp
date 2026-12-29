import AuthenticationServices
import Foundation
import PlanetTools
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
            browser?.cancel()
            browser = nil
        }
        try await withTaskCancellationHandler {
            let port = try await listener.start()
            let attempt = try await plan.begin(port: port, account: account, consent: consent)
            do {
                let callback = try await listener.receive(attempt) {
                    // The loopback HTTP request completes authorization. The sheet has no app URL to match.
                    let sheet = ASWebAuthenticationSession(url: attempt.url, callbackURLScheme: nil) { _, _ in
                        Task { @MainActor in listener.stop(CancellationError()) }
                    }
                    sheet.presentationContextProvider = self
                    browser = sheet
                    return sheet.start()
                }
                browser?.cancel()
                browser = nil
                try await plan.complete(attempt, callback: callback)
            } catch {
                await plan.cancel(attempt)
                throw error
            }
        } onCancel: {
            Task { @MainActor in listener.stop(CancellationError()) }
        }
    }
}
