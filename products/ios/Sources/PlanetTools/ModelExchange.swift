import Foundation
import PlanetCore

/// Failures safe to present without copying response bodies or network diagnostics into chat.
public enum ModelRequestError: LocalizedError, Equatable, PlayerFacingError {
    case keyRequired, accessDenied, modelUnavailable, requestTooLarge, busy, offline, refused

    public var errorDescription: String? {
        switch self {
        case .keyRequired: "Enter the API key for the selected provider."
        case .accessDenied: "Check your API key and this account’s access to the selected model."
        case .modelUnavailable: "Check the model name and whether your account can use it."
        case .requestTooLarge: "Try a shorter question in a new conversation."
        case .busy: "Check your API usage limits or try again later."
        case .offline: "Couldn’t reach the model provider. Check your connection."
        case .refused: "The provider didn’t accept this request. Check the model and its tool support."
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
        let exchange = try ModelExchange(provider: self, apiKey: apiKey, configuration: .ephemeral)
        defer { exchange.close() }
        return try await exchange.models()
    }
}

/// One provider, one listing or one question including follow-up exchanges for tool results.
struct ModelExchange: Sendable {
    private let session: URLSession
    private let request: URLRequest

    private final class DirectConnection: NSObject, URLSessionTaskDelegate {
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
        var request: URLRequest
        switch provider {
        case .responses:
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
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: DirectConnection(), delegateQueue: nil)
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
