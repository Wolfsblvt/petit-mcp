import Foundation
import MCP
import Security

/// One player-selected MCP destination. A connection only reads its description and tools.
public struct CompanionConnection: Equatable, Sendable {
    public struct Workspace: Equatable, Sendable {
        public let name: String
        public let canSavePages: Bool
    }

    public enum Problem: Error, Equatable {
        case invalidAddress, invalidCallback, missingJournal, authorizationRequired, secureStorage
    }

    public let endpoint: URL

    public init(address: String) throws {
        guard let endpoint = Self.httpsURL(address.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw Problem.invalidAddress
        }
        self.endpoint = endpoint
    }

    /// Ask for the connected journal's capabilities without reading or sending player data.
    public func inspect(callback: URL, authorize: @escaping @Sendable (URL) async throws -> URL) async throws -> Workspace {
        guard let registeredCallback = Self.httpsURL(callback.absoluteString), !registeredCallback.path.isEmpty else {
            throw Problem.invalidCallback
        }
        let tokens = CompanionTokens(endpoint: endpoint)
        let authorization = OAuthConfiguration(
            grantType: .authorizationCode,
            authentication: .none(clientID: ""),
            endpointOverrides: .init(resource: endpoint),
            authorizationRedirectURI: registeredCallback,
            clientName: "Planet Journal",
            authorizationDelegate: Browser(present: authorize))
        let network = URLSessionConfiguration.ephemeral
        network.httpShouldSetCookies = false
        network.httpCookieStorage = nil
        network.urlCredentialStorage = nil
        let transport = HTTPClientTransport(endpoint: endpoint, configuration: network, streaming: false,
                                            authorizer: OAuthAuthorizer(configuration: authorization, tokenStorage: tokens))
        let client = Client(name: "Planet Journal", version: "0.1")
        do {
            let server = try await client.connect(transport: transport)
            let tools = try await client.listTools().tools
            let names = Set(tools.map(\.name))
            guard names.contains("search_journal_pages"), names.contains("open_journal_picture") else {
                throw Problem.missingJournal
            }
            let authorized = tokens.load() != nil
            if tokens.failed { throw Problem.secureStorage }
            guard authorized else { throw Problem.authorizationRequired }
            await client.disconnect()
            return Workspace(name: server.serverInfo.name, canSavePages: names.contains("remember_journal_page"))
        } catch {
            await client.disconnect()
            throw error
        }
    }

    /// Forget the retained grant for this exact destination.
    public func forgetAuthorization() throws {
        let tokens = CompanionTokens(endpoint: endpoint)
        tokens.clear()
        if tokens.failed { throw Problem.secureStorage }
    }

    private static func httpsURL(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        return parts.url
    }

    private struct Browser: OAuthAuthorizationDelegate {
        let present: @Sendable (URL) async throws -> URL

        func presentAuthorizationURL(_ url: URL) async throws -> URL {
            try await present(url)
        }
    }
}

/// The SDK calls these synchronous methods while authorizing requests.
private final class CompanionTokens: TokenStorage, @unchecked Sendable {
    private let endpoint: URL
    private let lock = NSLock()
    private var storageFailed = false

    var failed: Bool { lock.withLock { storageFailed } }

    init(endpoint: URL) { self.endpoint = endpoint }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.wolfsblvt.petitplanet.journal.companion",
         kSecAttrAccount as String: endpoint.absoluteString]
    }

    func save(_ token: OAuthAccessToken) {
        lock.withLock {
            guard let data = try? JSONEncoder().encode(token) else { storageFailed = true; return }
            let values = [kSecValueData as String: data]
            var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            }
            if status != errSecSuccess { storageFailed = true }
        }
    }

    func load() -> OAuthAccessToken? {
        lock.withLock {
            var search = query
            search[kSecReturnData as String] = true
            var value: CFTypeRef?
            let status = SecItemCopyMatching(search as CFDictionary, &value)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let bytes = value as? Data,
                  let token = try? JSONDecoder().decode(OAuthAccessToken.self, from: bytes) else {
                storageFailed = true
                return nil
            }
            return token
        }
    }

    func clear() {
        lock.withLock {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound { storageFailed = true }
        }
    }
}
