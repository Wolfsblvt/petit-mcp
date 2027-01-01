import AuthenticationServices
import PlanetTools
import SwiftUI
import UIKit

struct CompanionConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("companion-mcp-address") private var savedAddress = ""
    @State private var address = ""
    @State private var workspace: CompanionConnection.Workspace?
    @State private var message: String?
    @State private var window: UIWindow?
    @State private var task: Task<Void, Never>?

    static var callback: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CompanionMCPCallbackURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil, !url.path.isEmpty else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if savedAddress.isEmpty {
                        TextField("Companion MCP address", text: $address)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        Text(savedAddress).textSelection(.enabled)
                    }
                    if let workspace {
                        LabeledContent("Connected to", value: workspace.name)
                        if let id = workspace.workspaceID {
                            LabeledContent("Your workspace ID") { Text(id).textSelection(.enabled) }
                        }
                        Text(workspace.canSavePages ? String(localized: "This connection can save journal pages.") : String(localized: "This connection can read journal pages."))
                            .font(.footnote)
                    }
                    if task != nil { ProgressView("Checking the companion…") }
                    if let message { Text(message).font(.footnote) }
                    if #available(iOS 17.4, *), let callback = Self.callback {
                        Button(savedAddress.isEmpty ? String(localized: "Connect") : String(localized: "Check connection")) { connect(callback: callback) }
                            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Text("This build needs a configured sign-in callback and iOS 17.4 or later to connect.")
                            .font(.footnote)
                    }
                } header: {
                    Text("Companion MCP")
                } footer: {
                    Text("Connecting checks the selected companion. Your device journal stays here until you choose what to send.")
                }
                if !savedAddress.isEmpty {
                    Button("Disconnect", role: .destructive, action: disconnect)
                }
            }
            .disabled(task != nil)
            .background(CompanionWindow { window = $0 })
            .navigationTitle("Companion connection")
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let task { Button("Cancel") { task.cancel() } }
                    else { Button("Done") { dismiss() } }
                }
            }
            .interactiveDismissDisabled(task != nil)
            .onAppear { address = savedAddress }
            .onDisappear { task?.cancel() }
        }
    }

    @available(iOS 17.4, *)
    private func connect(callback: URL) {
        guard let window else { message = String(localized: "Reopen the connection settings in this window."); return }
        guard let connection = try? CompanionConnection(address: address) else {
            message = String(localized: "Enter the secure address for your companion connection. It starts with https://.")
            return
        }
        let browser = CompanionBrowser(window: window, callback: callback)
        let existing = !savedAddress.isEmpty
        message = nil
        workspace = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let result = try await connection.inspect(callback: callback) { try await browser.authorize($0) }
                try Task.checkCancellation()
                savedAddress = connection.endpoint.absoluteString
                workspace = result
            } catch {
                if !existing { try? connection.forgetAuthorization() }
                guard !Task.isCancelled else { return }
                if (error as? CompanionConnection.Problem) == .missingJournal {
                    message = String(localized: "This connection doesn’t offer journal pages. Check the address and workspace.")
                } else if (error as? CompanionConnection.Problem) == .authorizationRequired {
                    message = String(localized: "This companion did not provide an authenticated workspace. Choose a connection that asks you to sign in.")
                } else if (error as? CompanionConnection.Problem) == .secureStorage {
                    message = String(localized: "Couldn’t save the connection in this device’s Keychain.")
                } else if (error as? CompanionConnection.Problem) == .issuerChanged {
                    message = String(localized: "This companion reports a different sign-in provider. Disconnect and reconnect if you expect that change.")
                } else if (error as? CompanionConnection.Problem) == .unidentifiedWorkspace {
                    message = String(localized: "This companion couldn’t say which workspace your sign-in opens. Try again later.")
                } else {
                    message = String(localized: "Couldn’t connect. Check the address and complete the sign-in before trying again.")
                }
            }
        }
    }

    private func disconnect() {
        do {
            try CompanionConnection(address: savedAddress).forgetAuthorization()
            savedAddress = ""
            address = ""
            workspace = nil
            message = String(localized: "Disconnected on this device.")
        } catch {
            message = String(localized: "Couldn’t remove the saved sign-in. Try again.")
        }
    }
}

@available(iOS 17.4, *)
@MainActor
private final class CompanionBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: UIWindow
    private let callback: URL
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?

    init(window: UIWindow, callback: URL) {
        self.window = window
        self.callback = callback
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func authorize(_ url: URL) async throws -> URL {
        guard let host = callback.host, continuation == nil else { throw CompanionConnection.Problem.invalidCallback }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { pending in
                continuation = pending
                let userAgent = ASWebAuthenticationSession(url: url, callback: .https(host: host, path: callback.path)) {
                    [weak self] returned, error in
                    Task { @MainActor in
                        if let returned { self?.finish(.success(returned)) }
                        else { self?.finish(.failure(error ?? CompanionConnection.Problem.invalidCallback)) }
                    }
                }
                userAgent.presentationContextProvider = self
                session = userAgent
                if !userAgent.start() { finish(.failure(CompanionConnection.Problem.invalidCallback)) }
            }
        } onCancel: {
            Task { @MainActor in
                self.session?.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        let pending = continuation
        continuation = nil
        session = nil
        pending?.resume(with: result)
    }
}

/// Bind the sign-in sheet to the window that opened Settings, including on iPad.
private struct CompanionWindow: UIViewRepresentable {
    let update: (UIWindow?) -> Void

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.update = update
        return view
    }

    func updateUIView(_ uiView: Anchor, context: Context) { uiView.update = update }

    final class Anchor: UIView {
        var update: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                update?(window)
            }
        }
    }
}
