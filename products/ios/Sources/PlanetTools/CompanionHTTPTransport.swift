import Foundation
import Logging
import MCP

/// Streamable HTTP's JSON response path used by the private and community companions.
/// The MCP SDK client still owns the JSON-RPC lifecycle and tool calls.
actor CompanionHTTPTransport: Transport {
    enum Problem: Error, Equatable {
        case invalidResponse, redirect, responseStatus(Int), eventStreamUnsupported
    }

    nonisolated let logger = Logger(label: "planet-journal.companion", factory: { _ in SwiftLogNoOpLogHandler() })
    private let endpoint: URL
    private let session: URLSession
    private let authorizer: any HTTPClientAuthorizer
    private let messages = AsyncThrowingStream<Data, any Error>.makeStream()
    private var protocolVersion = Version.latest
    private var initialized = false
    private var sessionID: String?

    init(endpoint: URL, authorizer: any HTTPClientAuthorizer, configuration: URLSessionConfiguration = .ephemeral) {
        self.endpoint = endpoint
        self.authorizer = authorizer
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: DirectRequest(), delegateQueue: nil)
    }

    func connect() async throws {
        try authorizer.validateEndpointSecurity(for: endpoint)
    }

    func disconnect() async {
        session.invalidateAndCancel()
        messages.continuation.finish()
    }

    func receive() -> AsyncThrowingStream<Data, any Error> { messages.stream }

    func send(_ data: Data) async throws {
        try await authorizer.prepareAuthorization(for: endpoint, session: session)
        var (body, response) = try await request(data)
        if authorizer.maxAuthorizationAttempts > 0 && (response.statusCode == 401 || response.statusCode == 403) {
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, field in
                if let name = field.key as? String, let value = field.value as? String {
                    result[name] = value
                }
            }
            if try await authorizer.handleChallenge(statusCode: response.statusCode, headers: headers, endpoint: endpoint,
                                                    operationKey: nil, session: session) {
                (body, response) = try await request(data)
            }
        }
        guard (200..<300).contains(response.statusCode) else { throw Problem.responseStatus(response.statusCode) }
        if let identifier = response.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = identifier }
        if response.statusCode == 202 && body.isEmpty { return }
        guard response.mimeType == "application/json" else {
            if response.mimeType == "text/event-stream" { throw Problem.eventStreamUnsupported }
            throw Problem.invalidResponse
        }
        if !initialized {
            let version = try JSONDecoder().decode(Initialization.self, from: body)
            protocolVersion = version.result.protocolVersion
            initialized = true
        }
        messages.continuation.yield(body)
    }

    private func request(_ data: Data) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        request.setValue(authorizer.authorizationHeader(for: endpoint), forHTTPHeaderField: "Authorization")
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Problem.invalidResponse }
        guard !(300..<400).contains(http.statusCode), http.url == endpoint else { throw Problem.redirect }
        return (body, http)
    }

    private struct Initialization: Decodable {
        struct Result: Decodable { let protocolVersion: String }
        let result: Result
    }

    private final class DirectRequest: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            // The same session handles authorization exchanges and journal content.
            nil
        }
    }
}
