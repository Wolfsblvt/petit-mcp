import Foundation
import Security

/// Device-owned registrations and renewable sessions for the documented open-source plan route.
public actor ChatGPTPlanSession {
    public static let device = ChatGPTPlanSession()
    public static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    public struct Account: Identifiable, Sendable {
        public let id: String
        public let email: String?
        public let number: Int
        public let signedIn: Bool
        public let sharingEnabled: Bool
        public let permissionDenied: Bool
    }

    public struct Settings: Sendable {
        public let accounts: [Account]
        public let active: Account?
        public let canRetryRegistration: Bool
    }

    struct Tokens: Codable, Sendable {
        let access: String?
        let refresh: String?
        let expires: Date?
        let scopes: Set<String>
        var permissionDenied: Bool? = nil

        var allowsPlan: Bool { permissionDenied != true && ChatGPTPlanAuthorization.planScopes.isSubset(of: scopes) }

        var sharingError: ModelRequestError { permissionDenied == true ? .planPermissionDenied : .planSharingOff }
    }

    struct Registration: Codable, Sendable {
        let id: String
        let subject: String
        let email: String?
        var tokens: Tokens?
    }

    struct Record: Codable, Sendable {
        var hostID = UUID()
        var active: String?
        var registrations: [Registration] = []
        // A validated callback can supply a client ID before we can verify the account's identity.
        var unverifiedRegistration: String?
    }

    struct Store: Sendable {
        let load: @Sendable () throws -> Record
        let save: @Sendable (Record) throws -> Void

        private static var query: [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: "com.wolfsblvt.petitplanet.journal.model",
             kSecAttrAccount as String: "chatgpt-plan"]
        }

        static let keychain = Store {
            var search = query
            search[kSecReturnData as String] = true
            var item: CFTypeRef?
            let status = SecItemCopyMatching(search as CFDictionary, &item)
            if status == errSecItemNotFound { return Record() }
            guard status == errSecSuccess, let data = item as? Data,
                  let record = try? JSONDecoder().decode(Record.self, from: data) else {
                throw ModelRequestError.planKeychain
            }
            return record
        } save: { record in
            guard let data = try? JSONEncoder().encode(record) else { throw ModelRequestError.planKeychain }
            let values = [kSecValueData as String: data]
            var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw ModelRequestError.planKeychain }
        }
    }

    private struct TokenResponse: Decodable {
        let accessToken: String?
        let refreshToken: String?
        let idToken: String?
        let tokenType: String?
        let expiresIn: TimeInterval?
        let scope: String?

        func tokens(now: Date) throws -> Tokens {
            let scopes = Set((scope ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
            let refresh = refreshToken.flatMap { $0.isEmpty ? nil : $0 }
            if !ChatGPTPlanAuthorization.planScopes.isSubset(of: scopes) {
                return Tokens(access: nil, refresh: refresh, expires: nil, scopes: scopes)
            }
            guard tokenType?.caseInsensitiveCompare("Bearer") == .orderedSame,
                  let accessToken, !accessToken.isEmpty, accessToken.utf8.allSatisfy({ (33...126).contains($0) }),
                  let expiresIn, expiresIn.isFinite, expiresIn > 0 else { throw ModelRequestError.planSignInFailed }
            return Tokens(access: accessToken, refresh: refresh, expires: now.addingTimeInterval(expiresIn), scopes: scopes)
        }
    }

    private struct OAuthFailure: Error {
        let code: String?
        let status: Int
        var isTemporary: Bool { status == 408 || status == 429 || status >= 500 }
        var invalidatesRefresh: Bool {
            switch code {
            case "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                 "refresh_token_invalidated", "refresh_token_reused": true
            default: false
            }
        }

        var deniesPermission: Bool {
            code == "invalid_scope" || code == "insufficient_scope" ||
                ModelRequestError.planError(code: code) == .planPermissionDenied
        }
    }

    private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let jwksURL = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    private static let discoveryURL = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
    private let store: Store
    private let transport: @Sendable (URLRequest) async throws -> (Data, Int)
    private let now: @Sendable () -> Date
    private var pendingState: String?
    private var managing = false
    private var refreshes: [String: Task<Void, Error>] = [:]
    private var requests: [UUID: (account: String, exchange: ModelExchange)] = [:]

    private init() {
        let session = URLSession(configuration: ModelExchange.privateConfiguration(.ephemeral),
                                 delegate: ModelExchange.DirectConnection(), delegateQueue: nil)
        store = .keychain
        transport = { request in
            let (body, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ModelRequestError.planSignInFailed }
            return (body, http.statusCode)
        }
        now = { Date() }
    }

    init(store: Store, transport: @escaping @Sendable (URLRequest) async throws -> (Data, Int),
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.transport = transport
        self.now = now
    }

    public func settings() throws -> Settings {
        let record = try store.load()
        let accounts = record.registrations.enumerated().map { index, registration in
            Account(id: registration.id, email: registration.email, number: index + 1,
                    signedIn: registration.tokens != nil, sharingEnabled: registration.tokens?.allowsPlan == true,
                    permissionDenied: registration.tokens?.permissionDenied == true)
        }
        return Settings(accounts: accounts, active: accounts.first { $0.id == record.active },
                        canRetryRegistration: record.unverifiedRegistration != nil)
    }

    /// Begin on the port already bound by the caller's loopback listener.
    public func begin(port: UInt16, account: String? = nil, consent: Bool = false) throws -> ChatGPTPlanAuthorization {
        guard !managing else { throw ModelRequestError.planTemporarilyUnavailable }
        let record = try store.load()
        guard account == nil || record.registrations.contains(where: { $0.id == account }) else {
            throw ModelRequestError.planSignInFailed
        }
        try store.save(record)
        let attempt = try ChatGPTPlanAuthorization(port: port, hostID: record.hostID,
                                                   clientID: account ?? record.unverifiedRegistration, consent: consent)
        pendingState = attempt.state
        return attempt
    }

    public func cancel(_ attempt: ChatGPTPlanAuthorization) {
        if pendingState == attempt.state { pendingState = nil }
    }

    public func complete(_ attempt: ChatGPTPlanAuthorization, callback: URL) async throws {
        guard !managing, pendingState == attempt.state else { throw ModelRequestError.planSignInFailed }
        pendingState = nil
        let fields = try attempt.exchangeFields(callback)
        guard let id = fields["client_id"] else { throw ModelRequestError.planSignInFailed }
        managing = true
        defer { managing = false }
        if let rotation = refreshes[id] { _ = try? await rotation.value }
        do {
            let response = try await token(fields)
            guard let idToken = response.idToken else { throw ModelRequestError.planSignInFailed }
            let (jwks, status) = try await load(URLRequest(url: Self.jwksURL, timeoutInterval: 15))
            guard status == 200 else { throw ModelRequestError.planTemporarilyUnavailable }
            let identity = try attempt.verifiedIdentity(idToken, clientID: id, jwks: jwks, now: now())
            let tokens = try response.tokens(now: now())
            try Task.checkCancellation()
            var record = try store.load()
            let registration = Registration(id: id, subject: identity.sub, email: identity.email, tokens: tokens)
            if let index = record.registrations.firstIndex(where: { $0.id == id }) {
                guard record.registrations[index].subject == identity.sub else { throw ModelRequestError.planSignInFailed }
                record.registrations[index] = registration
            } else {
                record.registrations.append(registration)
            }
            record.active = id
            if record.unverifiedRegistration == id { record.unverifiedRegistration = nil }
            try store.save(record)
        } catch let failure as OAuthFailure {
            if failure.isTemporary { throw ModelRequestError.planTemporarilyUnavailable }
            if failure.code == "invalid_grant" {
                try Task.checkCancellation()
                var record = try store.load()
                if !record.registrations.contains(where: { $0.id == id }) {
                    record.unverifiedRegistration = id
                    try store.save(record)
                }
                throw ModelRequestError.planCodeExpired
            }
            throw ModelRequestError.planSignInFailed
        }
    }

    public func select(_ id: String) throws {
        guard !managing else { throw ModelRequestError.planTemporarilyUnavailable }
        var record = try store.load()
        guard record.registrations.contains(where: { $0.id == id && $0.tokens != nil }) else {
            throw ModelRequestError.planSignInRequired
        }
        pendingState = nil
        for request in requests.values where request.account != id { request.exchange.close() }
        record.active = id
        try store.save(record)
    }

    /// Stop requests immediately, attempt revocation, then remove local tokens even when offline.
    public func signOut(_ id: String) async throws -> Bool {
        guard !managing else { throw ModelRequestError.planTemporarilyUnavailable }
        managing = true
        pendingState = nil
        defer { managing = false }
        for request in requests.values where request.account == id { request.exchange.close() }
        if let rotation = refreshes[id] { _ = try? await rotation.value }
        var record = try store.load()
        guard let index = record.registrations.firstIndex(where: { $0.id == id }),
              let tokens = record.registrations[index].tokens else { return true }
        let revoked: Bool
        if let refresh = tokens.refresh { revoked = await revoke(refresh, clientID: id) }
        else { revoked = false }
        // Other registrations can finish an already-started rotation during revocation.
        record = try store.load()
        guard let current = record.registrations.firstIndex(where: { $0.id == id }) else {
            throw ModelRequestError.planKeychain
        }
        record.registrations[current].tokens = nil
        if record.active == id { record.active = nil }
        try store.save(record)
        return revoked
    }

    public func models(account id: String) async throws -> [ProviderModel] {
        try await models(account: id, configuration: .ephemeral)
    }

    func models(account id: String, configuration: URLSessionConfiguration) async throws -> [ProviderModel] {
        try await withExchange(account: id, configuration: configuration) { try await $0.models() }
    }

    func reply(to body: Data, account id: String, configuration: URLSessionConfiguration) async throws -> ModelReply {
        try await withExchange(account: id, configuration: configuration) { exchange in
            let bytes = try await exchange.send(body)
            return try ModelReply(provider: .chatGPTPlan, data: ModelTurn.terminalEvent(in: bytes))
        }
    }

    private func withExchange<Output: Sendable>(account id: String, configuration: URLSessionConfiguration,
                                                 operation: @Sendable (ModelExchange) async throws -> Output) async throws -> Output {
        let access = try await authorization(account: id)
        try Task.checkCancellation()
        let current = try activeTokens(for: id)
        guard current.allowsPlan else { throw current.sharingError }
        guard current.access == access else { throw ModelRequestError.planTemporarilyUnavailable }
        let exchange = try ModelExchange(provider: .chatGPTPlan, apiKey: access, configuration: configuration)
        let requestID = UUID()
        requests[requestID] = (id, exchange)
        defer {
            requests.removeValue(forKey: requestID)
            exchange.close()
        }
        let result: Result<Output, Error>
        do { result = .success(try await operation(exchange)) }
        catch { result = .failure(error) }
        try Task.checkCancellation()
        var tokens = try activeTokens(for: id)
        if case .failure(let error) = result, error as? ModelRequestError == .planPermissionDenied, tokens.access == access {
            // A late refusal from a replaced access token cannot block the new one.
            tokens.permissionDenied = true
            try replaceTokens(tokens, account: id)
        }
        guard tokens.allowsPlan else { throw tokens.sharingError }
        return try result.get()
    }

    private func activeTokens(for id: String) throws -> Tokens {
        let record = try store.load()
        guard !managing, record.active == id, let tokens = record.registrations.first(where: { $0.id == id })?.tokens else {
            throw ModelRequestError.planSignInRequired
        }
        return tokens
    }

    func authorization(account id: String) async throws -> String {
        guard !managing else { throw ModelRequestError.planTemporarilyUnavailable }
        let tokens = try activeTokens(for: id)
        guard tokens.allowsPlan else { throw tokens.sharingError }
        guard let expires = tokens.expires, let access = tokens.access else { throw ModelRequestError.planSignInRequired }
        if expires.timeIntervalSince(now()) > 60 { return access }
        guard tokens.refresh != nil || expires <= now() else { return access }
        let rotation: Task<Void, Error>
        if let existing = refreshes[id] {
            rotation = existing
        } else {
            rotation = Task { try await refresh(tokens, account: id) }
            refreshes[id] = rotation
        }
        try await rotation.value
        let renewed = try activeTokens(for: id)
        guard renewed.allowsPlan else { throw renewed.sharingError }
        guard let access = renewed.access else { throw ModelRequestError.planSignInRequired }
        return access
    }

    private func refresh(_ previous: Tokens, account id: String) async throws {
        defer { refreshes.removeValue(forKey: id) }
        guard let credential = previous.refresh else {
            try replaceTokens(nil, account: id)
            throw ModelRequestError.planSignInRequired
        }
        do {
            let response = try await token([
                "grant_type": "refresh_token", "client_id": id, "refresh_token": credential,
                "resource": ChatGPTPlanAuthorization.resource
            ])
            var updated = try response.tokens(now: now())
            guard !updated.allowsPlan || updated.refresh != nil else { throw ModelRequestError.planSignInFailed }
            // Rotation may have started before another request learned that this grant was refused.
            let record = try store.load()
            updated.permissionDenied = record.registrations.first(where: { $0.id == id })?.tokens?.permissionDenied
            try replaceTokens(updated, account: id)
        } catch let failure as OAuthFailure {
            if failure.isTemporary { throw ModelRequestError.planTemporarilyUnavailable }
            if failure.invalidatesRefresh {
                try replaceTokens(nil, account: id)
                throw ModelRequestError.planSignInRequired
            }
            if failure.deniesPermission {
                var denied = previous
                denied.permissionDenied = true
                try replaceTokens(denied, account: id)
                throw ModelRequestError.planPermissionDenied
            }
            throw ModelRequestError.planAccessDenied
        }
    }

    private func replaceTokens(_ tokens: Tokens?, account id: String) throws {
        var record = try store.load()
        guard let index = record.registrations.firstIndex(where: { $0.id == id }) else {
            throw ModelRequestError.planKeychain
        }
        record.registrations[index].tokens = tokens
        try store.save(record)
        if tokens?.allowsPlan != true {
            for request in requests.values where request.account == id { request.exchange.close() }
        }
    }

    private func token(_ fields: [String: String]) async throws -> TokenResponse {
        let (body, status) = try await load(Self.form(Self.tokenURL, fields))
        struct ErrorResponse: Decodable { let error: String }
        guard status == 200 else {
            throw OAuthFailure(code: (try? JSONDecoder().decode(ErrorResponse.self, from: body))?.error, status: status)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(TokenResponse.self, from: body) else {
            throw ModelRequestError.planSignInFailed
        }
        return response
    }

    private func revoke(_ credential: String, clientID: String) async -> Bool {
        struct Discovery: Decodable { let revocation_endpoint: URL }
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            do {
                let (body, status) = try await load(URLRequest(url: Self.discoveryURL, timeoutInterval: 15))
                if status >= 500 { continue }
                guard status == 200,
                      let url = (try? JSONDecoder().decode(Discovery.self, from: body))?.revocation_endpoint,
                      url.scheme == "https", url.host == "auth.openai.com", url.port == nil,
                      url.user == nil, url.password == nil, url.fragment == nil else { return false }
                let (_, result) = try await load(Self.form(url, [
                    "token": credential, "token_type_hint": "refresh_token", "client_id": clientID
                ]))
                if result < 500 { return result == 200 }
            } catch {
                if Task.isCancelled { return false }
            }
        }
        return false
    }

    private func load(_ request: URLRequest) async throws -> (Data, Int) {
        do { return try await transport(request) }
        catch {
            try Task.checkCancellation()
            throw ModelRequestError.offline
        }
    }

    private static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let body = fields.sorted(by: { $0.key < $1.key }).map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        return request
    }
}
