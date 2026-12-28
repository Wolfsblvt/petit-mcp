import CryptoKit
import Foundation
import MCP
import PlanetCore
import Security

/// One player-selected MCP destination. Connecting reads capabilities. Sending requires a separate action.
public struct CompanionConnection: Equatable, Sendable {
    public struct Workspace: Equatable, Sendable {
        public let name: String
        let identity: WorkspaceIdentity?
        /// The short ID a multi-player service gives the signed-in player. A single-player companion has none.
        public var workspaceID: String? { identity?.display }
        public let canSavePages: Bool
        public let canSaveMultiplePictures: Bool
        public let canSaveIdeas: Bool
    }

    struct WorkspaceIdentity: Decodable, Equatable, Sendable {
        let id: String
        let display: String
        let canWrite: Bool

        private enum CodingKeys: String, CodingKey {
            case id = "workspace_id", display, canWrite = "write_allowed"
        }
    }

    public enum Problem: Error, Equatable {
        case invalidAddress, invalidCallback, missingJournal, authorizationRequired, secureStorage, issuerChanged
        case readOnlyWorkspace, unsupportedPage, pictureRequired, unsupportedPicture, unconfirmedSave
        case unsupportedIdea
        case unidentifiedWorkspace, workspaceChanged, keptPrivate, takenBack
    }

    public let endpoint: URL

    public init(address: String) throws {
        guard let endpoint = Self.httpsURL(address.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw Problem.invalidAddress
        }
        self.endpoint = endpoint
    }

    /// Ask which workspace this sign-in opens and what it supports, without reading or sending journal pages.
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
        let transport = CompanionHTTPTransport(endpoint: endpoint,
                                               authorizer: CompanionAuthorization(endpoint: endpoint, tokens: tokens,
                                                                                 configuration: authorization))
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
            let identity = names.contains("get_workspace") ? try await Self.workspaceIdentity(from: client) : nil
            await client.disconnect()
            let saveTool = tools.first { $0.name == "remember_journal_page" }
            return Workspace(name: server.serverInfo.name, identity: identity,
                             canSavePages: saveTool != nil && identity?.canWrite != false,
                             canSaveMultiplePictures: Self.supportsPictureList(saveTool),
                             canSaveIdeas: Self.hasSaveField("page_kind", in: saveTool))
        } catch {
            await client.disconnect()
            throw error
        }
    }

    private static func workspaceIdentity(from client: Client) async throws -> WorkspaceIdentity {
        let response = try await client.callTool(name: "get_workspace", arguments: [:])
        guard response.isError != true, let identity = decoded(WorkspaceIdentity.self, in: response.content),
              !identity.id.isEmpty, !identity.display.isEmpty else { throw Problem.unidentifiedWorkspace }
        return identity
    }

    private static func decoded<Reply: Decodable>(_ type: Reply.Type, in content: [Tool.Content]) -> Reply? {
        for case .text(let json, _, _) in content {
            if let reply = try? JSONDecoder().decode(type, from: Data(json.utf8)) { return reply }
        }
        return nil
    }

    /// Forget the retained grant for this exact destination.
    public func forgetAuthorization() throws {
        let tokens = CompanionTokens(endpoint: endpoint)
        tokens.clear()
        if tokens.failed { throw Problem.secureStorage }
    }

    public struct PageAuthorization: Sendable {
        public let workspace: Workspace
        fileprivate let endpoint: URL
        fileprivate let bearer: String
    }

    /// Renew the existing grant if needed, without asking the player to change accounts mid-share.
    public func preparePageSend(callback: URL) async throws -> PageAuthorization {
        let workspace = try await inspect(callback: callback) { _ in throw Problem.authorizationRequired }
        guard workspace.canSavePages else { throw Problem.readOnlyWorkspace }
        let tokens = CompanionTokens(endpoint: endpoint)
        let token = tokens.load()
        if tokens.failed { throw Problem.secureStorage }
        guard let token, !token.isExpired(skewSeconds: 0) else { throw Problem.authorizationRequired }
        return PageAuthorization(workspace: workspace, endpoint: endpoint, bearer: token.value)
    }

    public struct PageReceipt: Decodable, Equatable, Sendable {
        public let entryID: UUID
        public let imageSaved: Bool
        public let storage: String?
        public let status: String
        public var pictureCount: Int { pictures?.count ?? (imageSaved ? 1 : 0) }
        let imageSHA256: String?
        let scope: String
        let pictures: [SavedPicture]?
        let pageKind: MemoryPage.Idea?

        struct SavedPicture: Decodable, Equatable, Sendable {
            let number: Int
            let sha256: String
        }

        private enum CodingKeys: String, CodingKey {
            case entryID = "entry_id", imageSaved = "image_saved", imageSHA256 = "image_sha256"
            case scope, storage, status, pictures
            case pageKind = "page_kind"
        }
    }

    /// The companion remembers a copy the player withheld or took back. That reply omits the page's content.
    struct PageDecision: Decodable, Equatable, Sendable {
        let entryID: UUID
        let scope: String
        let status: String

        private enum CodingKeys: String, CodingKey { case entryID = "entry_id", scope, status }
    }

    /// The companion has no separate author field, so the copied note names who wrote it.
    public static func agentNote(copiedFrom page: MemoryPage) -> String {
        guard !page.agentNote.isEmpty, let name = page.agentName else { return page.agentNote }
        return "Written by \(name)\n\n\(page.agentNote)"
    }

    /// Copy the exact reviewed page fields and selected originals to the confirmed workspace.
    public func send(page: MemoryPage, in scope: PlayGoalScope, pictures indices: [Int],
                     from book: MemoryBook, authorized grant: PageAuthorization) async throws -> PageReceipt {
        let tokens = CompanionTokens(endpoint: endpoint)
        guard grant.endpoint == endpoint, let token = tokens.load(), token.value == grant.bearer,
              !token.isExpired(skewSeconds: 0) else { throw Problem.authorizationRequired }
        let client = Client(name: "Planet Journal", version: "0.1")
        let transport = CompanionHTTPTransport(endpoint: endpoint,
                                               authorizer: ConfirmedBearer(endpoint: endpoint, value: grant.bearer))
        do {
            _ = try await client.connect(transport: transport)
            if let reviewed = grant.workspace.identity {
                guard try await Self.workspaceIdentity(from: client) == reviewed else { throw Problem.workspaceChanged }
            }
            if page.isIdea {
                let tools = try await client.listTools().tools
                guard Self.hasSaveField("page_kind", in: tools.first { $0.name == "remember_journal_page" }) else {
                    throw Problem.unsupportedIdea
                }
            }
            let material = try await pageCopy(page, in: scope, pictures: indices, from: book,
                                              acceptsPictureList: grant.workspace.canSaveMultiplePictures)
            guard tokens.load()?.value == grant.bearer else { throw Problem.authorizationRequired }
            let response = try await client.callTool(name: "remember_journal_page", arguments: material.arguments)
            guard response.isError != true else { throw Problem.unconfirmedSave }
            if let reply = Self.decoded(PageDecision.self, in: response.content), let decision = material.decision(in: reply) {
                throw decision
            }
            guard let receipt = Self.decoded(PageReceipt.self, in: response.content), material.matches(receipt) else {
                throw Problem.unconfirmedSave
            }
            await client.disconnect()
            return receipt
        } catch {
            await client.disconnect()
            throw error
        }
    }

    /// Use the original first-picture field when the selected copy has one picture.
    func pageCopy(_ page: MemoryPage, in scope: PlayGoalScope, pictures indices: [Int],
                  from book: MemoryBook, acceptsPictureList: Bool = false) async throws -> PageCopy {
        guard page.allowsRecall, page.correction == nil, page.keptCardText == nil,
              try await book.page(page.id, in: scope, forAssistant: false) == page else { throw Problem.unsupportedPage }
        guard indices.allSatisfy(page.pictures.indices.contains), indices == Array(Set(indices)).sorted(),
              !indices.isEmpty || page.pictures.isEmpty else { throw Problem.pictureRequired }
        guard indices.count <= (acceptsPictureList ? 32 : 1) else { throw Problem.unsupportedPicture }
        var originals: [Value] = []
        var remaining = 20 * 1024 * 1024
        for index in indices {
            let bytes = try await book.picture(page.pictures[index], on: page, in: scope, forAssistant: true)
            let png = bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82])
                && bytes.suffix(8).elementsEqual([73, 69, 78, 68, 174, 66, 96, 130])
            let jpeg = bytes.starts(with: [255, 216, 255]) && bytes.suffix(2).elementsEqual([255, 217])
            guard bytes.count <= remaining, png || jpeg else { throw Problem.unsupportedPicture }
            remaining -= bytes.count
            originals.append(.string(bytes.base64EncodedString()))
        }
        guard try await book.page(page.id, in: scope, forAssistant: false) == page else { throw Problem.unsupportedPage }
        let event = page.happenedAt?.ISO8601Format()
        let hashes = indices.map { page.pictures[$0] }
        let agentNote = Self.agentNote(copiedFrom: page)
        let role = scope.role.map { $0.server + "/" + $0.uid } ?? "personal"
        // The same reviewed snapshot retries with the same UUID, even after restarting the app.
        var identity = [page.id.uuidString, page.title, page.playerText, agentNote, event ?? "",
                        hashes.joined(separator: ","), role]
        if let idea = page.idea { identity += [idea.rawValue, page.place ?? ""] }
        let fingerprint = try JSONEncoder().encode(identity)
        var digest = Array(SHA256.hash(data: fingerprint).prefix(16))
        digest[6] = (digest[6] & 0x0F) | 0x80
        digest[8] = (digest[8] & 0x3F) | 0x80
        let id = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                             digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        var arguments: [String: Value] = ["entry_id": .string(id.uuidString), "title": .string(page.title),
                                          "player_text": .string(page.playerText), "agent_note": .string(agentNote)]
        if let event { arguments["happened_at"] = .string(event) }
        if let idea = page.idea {
            arguments["page_kind"] = .string(idea.rawValue)
            if let place = page.place { arguments["place"] = .string(place) }
        }
        if originals.count == 1 { arguments["image_base64"] = originals[0] }
        if originals.count > 1 { arguments["pictures_base64"] = .array(originals) }
        if let planet = scope.role { arguments["planet"] = .object(["uid": .string(planet.uid), "server": .string(planet.server)]) }
        return PageCopy(id: id, scope: role, hashes: hashes, arguments: arguments, idea: page.idea)
    }

    struct PageCopy {
        let id: UUID
        let scope: String
        let hashes: [String]
        let arguments: [String: Value]
        let idea: MemoryPage.Idea?

        /// A repeat of this copy cannot change a choice the player already made on the companion.
        func decision(in reply: PageDecision) -> Problem? {
            guard reply.entryID == id, reply.scope == scope else { return nil }
            switch reply.status {
            case "private": return .keptPrivate
            case "taken_back": return .takenBack
            default: return nil
            }
        }

        func matches(_ receipt: PageReceipt) -> Bool {
            guard receipt.entryID == id, receipt.scope == scope, ["saved", "already_saved"].contains(receipt.status),
                  receipt.pageKind == idea,
                  receipt.imageSHA256 == hashes.first, receipt.imageSaved == !hashes.isEmpty else { return false }
            if let pictures = receipt.pictures {
                return pictures.map(\.sha256) == hashes && pictures.map(\.number) == hashes.indices.map { $0 + 1 }
            }
            return hashes.count <= 1
        }
    }

    static func supportsPictureList(_ tool: Tool?) -> Bool {
        hasSaveField("pictures_base64", in: tool)
    }

    private static func hasSaveField(_ name: String, in tool: Tool?) -> Bool {
        guard let tool, case .object(let schema) = tool.inputSchema,
              case .object(let properties)? = schema["properties"] else { return false }
        return properties[name] != nil
    }

    private final class ConfirmedBearer: HTTPClientAuthorizer {
        let maxAuthorizationAttempts = 0
        private let endpoint: URL
        private let value: String

        init(endpoint: URL, value: String) {
            self.endpoint = endpoint
            self.value = value
        }

        func validateEndpointSecurity(for endpoint: URL) throws {
            guard endpoint == self.endpoint else { throw Problem.invalidAddress }
        }
        func authorizationHeader(for endpoint: URL) -> String? { endpoint == self.endpoint ? "Bearer " + value : nil }
        func handleChallenge(statusCode: Int, headers: [String: String], endpoint: URL,
                             operationKey: String?, session: URLSession) async throws -> Bool { false }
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

/// Stores the grant in a device-only Keychain record for the exact MCP address.
private final class CompanionTokens: @unchecked Sendable {
    private let endpoint: URL
    private static let lock = NSLock()
    private var storageFailed = false

    var failed: Bool { Self.lock.withLock { storageFailed } }

    init(endpoint: URL) { self.endpoint = endpoint }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.wolfsblvt.petitplanet.journal.companion",
         kSecAttrAccount as String: endpoint.absoluteString]
    }

    func replace(_ token: OAuthAccessToken, previous: OAuthAccessToken?) throws {
        try Self.lock.withLock {
            let current = loadLocked()
            guard !storageFailed else { throw CompanionConnection.Problem.secureStorage }
            guard current?.value == previous?.value, current?.refreshToken == previous?.refreshToken else {
                throw CompanionConnection.Problem.authorizationRequired
            }
            let data = try JSONEncoder().encode(token)
            let values = [kSecValueData as String: data]
            var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            }
            if status != errSecSuccess { throw CompanionConnection.Problem.secureStorage }
        }
    }

    func load() -> OAuthAccessToken? {
        Self.lock.withLock { loadLocked() }
    }

    private func loadLocked() -> OAuthAccessToken? {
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

    func clear() {
        Self.lock.withLock {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound { storageFailed = true }
        }
    }
}

/// Keeps retained refresh tokens out of the pinned SDK's unbound 401 renewal path.
private final class CompanionAuthorization: HTTPClientAuthorizer {
    let maxAuthorizationAttempts = 1
    private let endpoint: URL
    private let tokens: CompanionTokens
    private let configuration: OAuthConfiguration

    init(endpoint: URL, tokens: CompanionTokens, configuration: OAuthConfiguration) {
        self.endpoint = endpoint
        self.tokens = tokens
        self.configuration = configuration
    }

    func validateEndpointSecurity(for endpoint: URL) throws {
        guard endpoint == self.endpoint else { throw CompanionConnection.Problem.invalidAddress }
    }

    func authorizationHeader(for endpoint: URL) -> String? {
        guard endpoint == self.endpoint, let token = tokens.load(), !token.isExpired() else { return nil }
        return "Bearer " + token.value
    }

    func handleChallenge(statusCode: Int, headers: [String: String], endpoint: URL,
                         operationKey: String?, session: URLSession) async throws -> Bool {
        try validateEndpointSecurity(for: endpoint)
        let previous = tokens.load()
        guard !tokens.failed else { throw CompanionConnection.Problem.secureStorage }
        if statusCode == 401, let previous, previous.refreshToken != nil {
            let renewed = try await Self.renewals.run(endpoint: endpoint) {
                do {
                    if let replacement = try await CompanionRenewal.refresh(previous, endpoint: endpoint, headers: headers,
                                                                             request: { try await session.data(for: $0) }) {
                        try self.tokens.replace(replacement, previous: previous)
                        return true
                    }
                    return false
                } catch CompanionRenewal.Problem.issuerChanged {
                    throw CompanionConnection.Problem.issuerChanged
                }
            }
            if renewed { return true }
        }

        let interactive = InMemoryTokenStorage()
        if statusCode == 403, let previous {
            interactive.save(OAuthAccessToken(value: previous.value, tokenType: previous.tokenType,
                                              expiresAt: previous.expiresAt, scopes: previous.scopes,
                                              authorizationServer: previous.authorizationServer, refreshToken: nil,
                                              clientID: previous.clientID))
        }
        let authorizer = OAuthAuthorizer(configuration: configuration, tokenStorage: interactive)
        guard try await authorizer.handleChallenge(statusCode: statusCode, headers: headers, endpoint: endpoint,
                                                   operationKey: operationKey, session: session),
              let replacement = interactive.load() else { return false }
        try tokens.replace(replacement, previous: previous)
        return true
    }

    private static let renewals = RenewalInFlight()

    /// Two iPad windows may enter renewal together. A rotating refresh token has one exchange.
    private actor RenewalInFlight {
        private var byEndpoint: [URL: Task<Bool, any Error>] = [:]

        func run(endpoint: URL, refresh: @escaping @Sendable () async throws -> Bool) async throws -> Bool {
            if let existing = byEndpoint[endpoint] { return try await existing.value }
            let task = Task { try await refresh() }
            byEndpoint[endpoint] = task
            defer { byEndpoint[endpoint] = nil }
            return try await task.value
        }
    }
}
