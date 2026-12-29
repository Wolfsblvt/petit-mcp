import CryptoKit
import Foundation
import os
import Security
@testable import PlanetTools
import XCTest

final class PlanStore: Sendable {
    private let record: OSAllocatedUnfairLock<ChatGPTPlanSession.Record>

    init(_ initial: ChatGPTPlanSession.Record = .init()) {
        record = OSAllocatedUnfairLock(initialState: initial)
    }

    var store: ChatGPTPlanSession.Store {
        ChatGPTPlanSession.Store {
            self.record.withLock { $0 }
        } save: { value in
            self.record.withLock { $0 = value }
        }
    }
}

/// Responses are produced locally. No URLSession is used for these OpenAI endpoints.
private actor PlanEndpoint {
    private let now: Date
    private var jwks = Data()
    private var idToken = ""
    private var renewalCalls = 0
    private var offline = false
    private var scope = "openid offline_access resource.invoke chatgpt.tokens.use.direct"
    private var tokenFailure: (code: String, status: Int)?

    init(now: Date) { self.now = now }

    func setOffline() { offline = true }
    func setSharingOff() { scope = "openid offline_access" }
    func failTokenExchange(code: String, status: Int) { tokenFailure = (code, status) }
    func allowTokenExchange() { tokenFailure = nil }
    func renewalCount() -> Int { renewalCalls }

    func prepare(_ attempt: ChatGPTPlanAuthorization, wrongNonce: Bool = false) throws {
        let configuration: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048
        ]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(configuration as CFDictionary, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let encoded = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        let (modulus, exponent) = try Self.parsePublicIntegers(encoded)
        jwks = try JSONSerialization.data(withJSONObject: ["keys": [
            ["kid": "test-key", "kty": "RSA", "alg": "RS256", "use": "sig",
             "n": ChatGPTPlanAuthorization.base64URL(modulus), "e": ChatGPTPlanAuthorization.base64URL(exponent)]
        ]])
        let header = Data(#"{"kid":"test-key","alg":"RS256"}"#.utf8)
        let claims = try JSONSerialization.data(withJSONObject: [
            "iss": "https://auth.openai.com", "sub": "synthetic-person", "aud": "oaiapp_fixture",
            "nonce": wrongNonce ? "wrong-nonce" : attempt.nonce, "email": "sprout@example.test",
            "iat": now.timeIntervalSince1970, "exp": now.addingTimeInterval(3600).timeIntervalSince1970
        ])
        let jwt = [header, claims].map(ChatGPTPlanAuthorization.base64URL).joined(separator: ".")
        let signature = try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                                           Data(jwt.utf8) as CFData, nil)) as Data
        idToken = jwt + "." + ChatGPTPlanAuthorization.base64URL(signature)
    }

    // Security exports the fixture's RSA public key as a sequence of two DER integers.
    private static func parsePublicIntegers(_ data: Data) throws -> (Data, Data) {
        func read(_ tag: UInt8, in data: Data, at index: inout Int) throws -> Data {
            guard index + 2 <= data.count, data[index] == tag else { throw URLError(.cannotDecodeContentData) }
            index += 1
            var length = Int(data[index])
            index += 1
            if length >= 128 {
                let count = length - 128
                guard (1...3).contains(count), index + count <= data.count else { throw URLError(.cannotDecodeContentData) }
                length = 0
                for _ in 0..<count {
                    length = (length << 8) | Int(data[index])
                    index += 1
                }
            }
            guard index + length <= data.count else { throw URLError(.cannotDecodeContentData) }
            defer { index += length }
            return data.subdata(in: index..<(index + length))
        }
        var index = 0
        let sequence = try read(0x30, in: data, at: &index)
        var member = 0
        let modulus = try read(0x02, in: sequence, at: &member)
        let exponent = try read(0x02, in: sequence, at: &member)
        return (modulus, exponent)
    }

    func respond(_ request: URLRequest) async throws -> (Data, Int) {
        if offline { throw URLError(.notConnectedToInternet) }
        switch request.url?.path {
        case "/.well-known/jwks.json": return (jwks, 200)
        case "/.well-known/openid-configuration":
            return (Data(#"{"revocation_endpoint":"https://auth.openai.com/fixture/revoke"}"#.utf8), 200)
        case "/fixture/revoke":
            XCTAssertTrue(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("token_type_hint=refresh_token"))
            return (Data(), 200)
        case "/api/accounts/oauth/token":
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.contains("client_id=oaiapp_fixture"))
            XCTAssertFalse(body.contains("client_secret"))
            let renewed = body.contains("grant_type=refresh_token")
            if renewed {
                renewalCalls += 1
                try await Task.sleep(for: .milliseconds(30))
            } else {
                XCTAssertTrue(body.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fauth%2Fcallback"))
                XCTAssertTrue(body.contains("code_verifier="))
            }
            if let tokenFailure {
                return (try JSONEncoder().encode(["error": tokenFailure.code]), tokenFailure.status)
            }
            if !scope.contains("chatgpt.tokens.use.direct") {
                return (try JSONSerialization.data(withJSONObject: ["id_token": idToken, "scope": scope]), 200)
            }
            let response: [String: Any] = [
                "access_token": renewed ? "next-fixture" : "first-fixture",
                "refresh_token": renewed ? "rotated-fixture" : "renewable-fixture",
                "id_token": idToken, "token_type": "Bearer", "expires_in": renewed ? 3600 : 30, "scope": scope
            ]
            return (try JSONSerialization.data(withJSONObject: response), 200)
        default: throw URLError(.unsupportedURL)
        }
    }
}

final class ChatGPTPlanTests: XCTestCase {
    func testFreshAttemptChecksExactLoopbackAndReturnsIssuedClient() throws {
        let host = UUID()
        let attempt = try ChatGPTPlanAuthorization(port: 1455, hostID: host, clientID: nil, consent: false)
        let retry = try ChatGPTPlanAuthorization(port: 1455, hostID: host, clientID: nil, consent: false)
        XCTAssertNotEqual(attempt.state, retry.state)
        XCTAssertNotEqual(attempt.nonce, retry.nonce)
        XCTAssertNotEqual(attempt.verifier, retry.verifier)
        let query = try XCTUnwrap(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.first { $0.name == "code_challenge" }?.value,
                       ChatGPTPlanAuthorization.base64URL(Data(SHA256.hash(data: Data(attempt.verifier.utf8)))))
        let callback = callbackURL(attempt)
        XCTAssertTrue(attempt.accepts(callback))
        XCTAssertFalse(retry.accepts(callback))
        XCTAssertFalse(attempt.accepts(callback.appending(queryItems: [.init(name: "state", value: attempt.state)])))
        for invalid in [":1455/other", ":1456/auth/callback", ":1455/auth/callback/"] {
            let url = URL(string: "http://127.0.0.1\(invalid)?state=\(attempt.state)&code=fixture&client_id=oaiapp_fixture")!
            XCTAssertFalse(attempt.accepts(url))
        }
        let fields = try attempt.exchangeFields(callback)
        XCTAssertEqual(fields["client_id"], "oaiapp_fixture")
        XCTAssertEqual(fields["redirect_uri"], attempt.redirect.absoluteString)
        let returning = try ChatGPTPlanAuthorization(port: 1455, hostID: host, clientID: "oaiapp_other", consent: true)
        XCTAssertFalse(returning.accepts(callbackURL(returning)))
    }

    @MainActor
    func testActualLoopbackListenerIgnoresUnrelatedRequestThenAcceptsCallback() async throws {
        let listener = try ChatGPTPlanListener()
        let port = try await listener.start()
        defer { listener.stop() }
        let attempt = try ChatGPTPlanAuthorization(port: port, hostID: UUID(), clientID: nil, consent: false)
        let callback = callbackURL(attempt)
        let client = URLSession(configuration: .ephemeral)
        defer { client.invalidateAndCancel() }
        let browser = Task { @MainActor in
            do {
                let unrelated = attempt.redirect.appending(queryItems: [.init(name: "state", value: "unrelated")])
                let (_, wrong) = try await client.data(for: URLRequest(url: unrelated, timeoutInterval: 3))
                XCTAssertEqual((wrong as? HTTPURLResponse)?.statusCode, 400)
                let (body, right) = try await client.data(for: URLRequest(url: callback, timeoutInterval: 3))
                XCTAssertEqual((right as? HTTPURLResponse)?.statusCode, 204)
                XCTAssertTrue(body.isEmpty)
            } catch {
                XCTFail("Couldn’t complete the synthetic loopback request")
                listener.stop(error)
            }
        }
        defer { browser.cancel() }
        let received = try await listener.receive(attempt) { true }
        await browser.value
        XCTAssertTrue(attempt.accepts(received))
    }

    func testSignedIdentityRestartsRotatesOnceAndClearsTokensOnOfflineSignOut() async throws {
        let now = Date()
        let endpoint = PlanEndpoint(now: now)
        let store = PlanStore().store
        let original = ChatGPTPlanSession(store: store, transport: endpoint.respond, now: { now })
        let attempt = try await original.begin(port: 1455)
        try await endpoint.prepare(attempt)
        try await original.complete(attempt, callback: callbackURL(attempt))

        let session = ChatGPTPlanSession(store: store, transport: endpoint.respond, now: { now })
        let settings = try await session.settings()
        XCTAssertEqual(settings.active?.email, "sprout@example.test")
        XCTAssertTrue(settings.active?.sharingEnabled == true)
        async let first = session.authorization(account: "oaiapp_fixture")
        async let second = session.authorization(account: "oaiapp_fixture")
        let values = try await [first, second]
        XCTAssertTrue(values.allSatisfy { $0 == "next-fixture" })
        let calls = await endpoint.renewalCount()
        XCTAssertEqual(calls, 1)

        await endpoint.setOffline()
        let revoked = try await session.signOut("oaiapp_fixture")
        XCTAssertFalse(revoked)
        let saved = try store.load()
        XCTAssertNil(saved.active)
        XCTAssertNil(saved.registrations.first?.tokens)
        XCTAssertEqual(saved.registrations.first?.id, "oaiapp_fixture")
        do {
            _ = try await session.authorization(account: "oaiapp_fixture")
            XCTFail("A signed-out registration authorized a request")
        } catch ModelRequestError.planSignInRequired { }
    }

    func testBadNonceNeverCreatesSessionAndMissingScopeNeverAuthorizesInference() async throws {
        let now = Date()
        let endpoint = PlanEndpoint(now: now)
        let store = PlanStore().store
        let session = ChatGPTPlanSession(store: store, transport: endpoint.respond, now: { now })
        let invalid = try await session.begin(port: 1455)
        try await endpoint.prepare(invalid, wrongNonce: true)
        do {
            try await session.complete(invalid, callback: callbackURL(invalid))
            XCTFail("Accepted an ID token for another attempt")
        } catch ModelRequestError.planSignInFailed { }
        let saved = try store.load()
        XCTAssertTrue(saved.registrations.isEmpty)

        let valid = try await session.begin(port: 1455)
        try await endpoint.prepare(valid)
        await endpoint.setSharingOff()
        try await session.complete(valid, callback: callbackURL(valid))
        do {
            _ = try await session.authorization(account: "oaiapp_fixture")
            XCTFail("Issued an access token for a session without ChatGPT plan scope")
        } catch ModelRequestError.planSharingOff { }
    }

    func testExpiredFirstCodeResumesIssuedRegistrationWithoutActivatingIt() async throws {
        let now = Date()
        let endpoint = PlanEndpoint(now: now)
        let store = PlanStore().store
        let initial = ChatGPTPlanSession(store: store, transport: endpoint.respond, now: { now })
        let first = try await initial.begin(port: 1455)
        await endpoint.failTokenExchange(code: "invalid_grant", status: 400)
        do {
            try await initial.complete(first, callback: callbackURL(first))
            XCTFail("An expired code completed sign-in")
        } catch ModelRequestError.planCodeExpired { }

        let session = ChatGPTPlanSession(store: store, transport: endpoint.respond, now: { now })
        let afterExpiry = try await session.settings()
        XCTAssertTrue(afterExpiry.canRetryRegistration)
        XCTAssertTrue(afterExpiry.accounts.isEmpty)
        XCTAssertNil(afterExpiry.active)
        let retry = try await session.begin(port: 1455)
        XCTAssertEqual(retry.clientID, "oaiapp_fixture")
        XCTAssertTrue(retry.state != first.state && retry.nonce != first.nonce && retry.verifier != first.verifier)
        XCTAssertFalse(retry.accepts(callbackURL(first)))

        await endpoint.allowTokenExchange()
        try await endpoint.prepare(retry, wrongNonce: true)
        do {
            try await session.complete(retry, callback: callbackURL(retry, includeClientID: false))
            XCTFail("The saved registration stood in for verified identity")
        } catch ModelRequestError.planSignInFailed { }
        let afterUnverifiedIdentity = try await session.settings()
        XCTAssertNil(afterUnverifiedIdentity.active)
        XCTAssertTrue(afterUnverifiedIdentity.canRetryRegistration)

        let fresh = try await session.begin(port: 1455)
        try await endpoint.prepare(fresh)
        try await session.complete(fresh, callback: callbackURL(fresh, includeClientID: false))
        let verified = try await session.settings()
        XCTAssertEqual(verified.active?.id, "oaiapp_fixture")
        XCTAssertTrue(verified.active?.sharingEnabled == true)
        XCTAssertFalse(verified.canRetryRegistration)
    }

    func testRefreshDistinguishesOutagePermissionRefusalAndDisconnection() async throws {
        let now = Date()
        let endpoint = PlanEndpoint(now: now)
        let store = PlanStore().store
        let session = ChatGPTPlanSession(store: store, transport: endpoint.respond, now: { now })
        let initial = try await session.begin(port: 1455)
        try await endpoint.prepare(initial)
        try await session.complete(initial, callback: callbackURL(initial))

        // Even a misleading provider body cannot make an infrastructure failure erase the sign-in.
        await endpoint.failTokenExchange(code: "invalid_grant", status: 503)
        do {
            _ = try await session.authorization(account: "oaiapp_fixture")
            XCTFail("An unavailable refresh authorized inference")
        } catch ModelRequestError.planTemporarilyUnavailable { }
        let afterOutage = try await session.settings()
        XCTAssertTrue(afterOutage.active?.sharingEnabled == true)

        await endpoint.failTokenExchange(code: "invalid_scope", status: 400)
        do {
            _ = try await session.authorization(account: "oaiapp_fixture")
            XCTFail("A refused refresh authorized inference")
        } catch ModelRequestError.planPermissionDenied { }
        let afterRefusal = try await session.settings()
        XCTAssertTrue(afterRefusal.active?.signedIn == true)
        XCTAssertTrue(afterRefusal.active?.permissionDenied == true)
        XCTAssertFalse(afterRefusal.active?.sharingEnabled == true)
        XCTAssertTrue(try store.load().registrations.first?.tokens?.refresh != nil)

        await endpoint.allowTokenExchange()
        let recovery = try await session.begin(port: 1455, account: "oaiapp_fixture", consent: true)
        try await endpoint.prepare(recovery)
        try await session.complete(recovery, callback: callbackURL(recovery))
        let afterConsent = try await session.settings()
        XCTAssertTrue(afterConsent.active?.sharingEnabled == true)

        await endpoint.failTokenExchange(code: "invalid_grant", status: 400)
        do {
            _ = try await session.authorization(account: "oaiapp_fixture")
            XCTFail("An unusable refresh credential authorized inference")
        } catch ModelRequestError.planSignInRequired { }
        let afterDisconnection = try await session.settings()
        XCTAssertEqual(afterDisconnection.active?.id, "oaiapp_fixture")
        XCTAssertFalse(afterDisconnection.active?.signedIn == true)
        XCTAssertFalse(afterDisconnection.active?.permissionDenied == true)
        XCTAssertNil(try store.load().registrations.first?.tokens)
    }

    private func callbackURL(_ attempt: ChatGPTPlanAuthorization, includeClientID: Bool = true) -> URL {
        var fields: [URLQueryItem] = [
            .init(name: "state", value: attempt.state),
            .init(name: "code", value: "synthetic-code")
        ]
        if includeClientID { fields.append(.init(name: "client_id", value: "oaiapp_fixture")) }
        return attempt.redirect.appending(queryItems: fields)
    }
}
