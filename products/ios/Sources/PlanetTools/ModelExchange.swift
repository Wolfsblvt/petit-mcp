import Foundation
import PlanetCore

/// Failures safe to present without copying response bodies or network diagnostics into chat.
public enum ModelRequestError: LocalizedError, Equatable, PlayerFacingError {
    case keyRequired, accessDenied, modelUnavailable, requestTooLarge, busy, offline, refused
    case planSignInRequired, planSignInFailed, planSharingOff, planLimit, planAccessDenied
    case planCodeExpired, planPermissionDenied, planTemporarilyUnavailable, planKeychain

    public var errorDescription: String? {
        switch self {
        case .keyRequired: "Enter the API key for the selected provider."
        case .accessDenied: "Check your API key and this account’s access to the selected model."
        case .modelUnavailable: "Check the model name and whether your account can use it."
        case .requestTooLarge: "Try a shorter question in a new conversation."
        case .busy: "Check your API usage limits or try again later."
        case .offline: "Couldn’t reach the model provider. Check your connection."
        case .refused: "The provider didn’t accept this request. Check the model and its tool support."
        case .planSignInRequired: "Your ChatGPT sign-in has ended. Sign in again to use your plan."
        case .planSignInFailed: "Couldn’t finish signing in to ChatGPT. Try again."
        case .planCodeExpired: "That ChatGPT sign-in code no longer works. Try signing in again."
        case .planSharingOff: "ChatGPT plan sharing is off for this app. Enable it in the ChatGPT plan settings to continue."
        case .planPermissionDenied: "OpenAI refused ChatGPT plan access for this app. Check sharing in the ChatGPT plan settings."
        case .planLimit: "You’ve reached a ChatGPT usage limit. Check your usage in ChatGPT settings."
        case .planAccessDenied: "ChatGPT plan access is unavailable for this account, workspace, or model."
        case .planTemporarilyUnavailable: "ChatGPT plan access is temporarily unavailable. Try again later."
        case .planKeychain: "Couldn’t open or update the ChatGPT sign-in in Keychain. Unlock your device and try again."
        }
    }

    public var playerMessage: String {
        let copy = AdviceLanguage.player
        return switch self {
        case .keyRequired: copy.tools("Enter your API key in the provider settings.")
        case .accessDenied: copy.tools("This account couldn’t use the selected model. Check your API key and model access.")
        case .modelUnavailable: copy.tools("This model is unavailable for your account. Choose another model in settings.")
        case .requestTooLarge: copy.tools("Try a shorter question in a new conversation.")
        case .busy: copy.tools("The provider is busy or your usage limit was reached. Try again later.")
        case .offline: copy.tools("Couldn’t reach the chat provider. Check your connection and try again.")
        case .refused: copy.tools("The provider didn’t accept the request. Try a different model in settings.")
        case .planSignInRequired: copy.tools("Your ChatGPT sign-in has ended. Sign in again to use your plan.")
        case .planSignInFailed: copy.tools("Couldn’t finish signing in to ChatGPT. Try again.")
        case .planCodeExpired: copy.tools("That ChatGPT sign-in code no longer works. Try signing in again.")
        case .planSharingOff: copy.tools("ChatGPT plan sharing is off for this app. Enable it in the ChatGPT plan settings to continue.")
        case .planPermissionDenied: copy.tools("OpenAI refused ChatGPT plan access for this app. Check sharing in the ChatGPT plan settings.")
        case .planLimit: copy.tools("You’ve reached a ChatGPT usage limit. Check your usage in ChatGPT settings.")
        case .planAccessDenied: copy.tools("ChatGPT plan access is unavailable for this account, workspace, or model.")
        case .planTemporarilyUnavailable: copy.tools("ChatGPT plan access is temporarily unavailable. Try again later.")
        case .planKeychain: copy.tools("Couldn’t open or update the ChatGPT sign-in in Keychain. Unlock your device and try again.")
        }
    }

    // Keep provider diagnostics, including bodies that may echo user data, out of the conversation.
    static func planError(code: String?) -> Self? {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": .planLimit
        case "subscription_sharing_user_not_eligible", "subscription_sharing_invalid_user": .planAccessDenied
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": .planPermissionDenied
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": .planTemporarilyUnavailable
        case "subscription_sharing_route_not_supported", "subscription_sharing_unsupported_capability": .refused
        default: nil
        }
    }
}

/// A provider-listed model. Inclusion alone doesn't establish tool support.
public struct ProviderModel: Decodable, Identifiable, Sendable {
    public let id: String
    public let displayName: String?
    public let maxTokens: Int?
}

extension ModelTurn.Provider {
    /// Fetch account choices before opening a journal or starting a conversation.
    public func models(apiKey: String) async throws -> [ProviderModel] {
        guard !usesChatGPTPlan else { throw ModelRequestError.planSignInRequired }
        let exchange = try ModelExchange(provider: self, apiKey: apiKey, configuration: .ephemeral)
        defer { exchange.close() }
        return try await exchange.models()
    }
}

/// One provider, one listing or one question including follow-up exchanges for tool results.
struct ModelExchange: Sendable {
    private let session: URLSession
    private let request: URLRequest
    private let usesPlan: Bool

    final class DirectConnection: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            // Neither the question nor its authorization can follow a redirect.
            nil
        }
    }

    init(provider: ModelTurn.Provider, apiKey: String, configuration: URLSessionConfiguration) throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ModelRequestError.keyRequired
        }
        usesPlan = provider.usesChatGPTPlan
        var request: URLRequest
        switch provider {
        case .responses, .chatGPTPlan:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            // Messages returns one complete JSON object, even for long answers.
            request.timeoutInterval = 600
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        self.request = request
        session = URLSession(configuration: Self.privateConfiguration(configuration),
                             delegate: DirectConnection(), delegateQueue: nil)
    }

    static func privateConfiguration(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return configuration
    }

    func close() { session.invalidateAndCancel() }

    func send(_ body: Data) async throws -> Data {
        var message = request
        message.httpBody = body
        return try await load(message)
    }

    func models() async throws -> [ProviderModel] {
        struct Page: Decodable {
            let data: [ProviderModel]
            let hasMore: Bool?
            let lastId: String?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let url = request.url!.deletingLastPathComponent().appendingPathComponent("models")
        var listing = request
        listing.url = url
        listing.httpMethod = "GET"
        listing.timeoutInterval = session.configuration.timeoutIntervalForRequest
        listing.setValue(nil, forHTTPHeaderField: "Content-Type")
        listing.setValue("application/json", forHTTPHeaderField: "Accept")
        if usesPlan {
            struct PlanPage: Decodable {
                struct Model: Decodable {
                    let slug: String
                    let displayName: String
                    let visibility: String
                }
                let models: [Model]
            }
            let data = try await load(listing)
            guard let page = try? decoder.decode(PlanPage.self, from: data) else { throw ModelRequestError.refused }
            var seen = Set<String>()
            return page.models.compactMap { model in
                guard model.visibility == "list", !model.slug.isEmpty, seen.insert(model.slug).inserted else { return nil }
                return ProviderModel(id: model.slug, displayName: model.displayName, maxTokens: nil)
            }
        }
        var choices: [ProviderModel] = []
        var seen = Set<String>()
        while true {
            try Task.checkCancellation()
            let data = try await load(listing)
            guard let page = try? decoder.decode(Page.self, from: data) else { throw ModelRequestError.refused }
            choices += page.data
            guard page.hasMore == true else { return choices }
            guard let cursor = page.lastId, !cursor.isEmpty, seen.insert(cursor).inserted else {
                throw ModelRequestError.refused
            }
            listing.url = url.appending(queryItems: [URLQueryItem(name: "after_id", value: cursor)])
        }
    }

    private func load(_ message: URLRequest) async throws -> Data {
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: message)
        } catch {
            try Task.checkCancellation()
            throw ModelRequestError.offline
        }
        guard let response = result.1 as? HTTPURLResponse else { throw ModelRequestError.refused }
        if usesPlan && response.statusCode != 200 {
            if response.statusCode >= 500 { throw ModelRequestError.planTemporarilyUnavailable }
            struct Envelope: Decodable {
                struct Problem: Decodable { let code: String? }
                let error: Problem?
            }
            let code = (try? JSONDecoder().decode(Envelope.self, from: result.0))?.error?.code
            if let error = ModelRequestError.planError(code: code) { throw error }
            if response.statusCode == 401 || response.statusCode == 403 { throw ModelRequestError.planAccessDenied }
        }
        switch response.statusCode {
        case 200: return result.0
        case 401, 403: throw ModelRequestError.accessDenied
        case 404: throw ModelRequestError.modelUnavailable
        case 413: throw ModelRequestError.requestTooLarge
        case 429, 500...599: throw ModelRequestError.busy
        default: throw ModelRequestError.refused
        }
    }
}
