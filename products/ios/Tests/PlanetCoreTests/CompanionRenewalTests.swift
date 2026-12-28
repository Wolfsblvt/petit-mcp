import Foundation
import MCP
@testable import PlanetTools
import XCTest

final class CompanionRenewalTests: XCTestCase {
    func testRenewalUsesTheSavedPublicClientAndKeepsAnUnrotatedRefreshGrant() async throws {
        let fixture = try Fixture()
        var seen: [URL] = []
        let result = try await CompanionRenewal.refresh(fixture.expired, endpoint: fixture.endpoint,
                                                        headers: fixture.challenge) { request in
            let url = try XCTUnwrap(request.url)
            seen.append(url)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if url == fixture.metadata { return try fixture.resourceMetadata() }
            if url == fixture.issuerMetadata { return try fixture.authorizationMetadata() }
            XCTAssertEqual(url, fixture.tokenEndpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            let form = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            XCTAssertTrue(form.contains("client_id=fixture-client"))
            XCTAssertTrue(form.contains("refresh_token=fixture%2Brefresh"))
            XCTAssertTrue(form.contains("resource=https%3A%2F%2Fcompanion.example.test%2Fmcp"))
            return try fixture.response(url, #"{"access_token":"next","token_type":"Bearer","expires_in":3600}"#)
        }
        let renewed = try XCTUnwrap(result)
        XCTAssertEqual(seen, [fixture.metadata, fixture.issuerMetadata, fixture.tokenEndpoint])
        XCTAssertEqual(renewed.clientID, fixture.expired.clientID)
        XCTAssertEqual(renewed.refreshToken, fixture.expired.refreshToken)
        XCTAssertEqual(renewed.scopes, fixture.expired.scopes)
        XCTAssertFalse(renewed.isExpired())
    }

    func testRenewalWillNotExchangeARefreshTokenWhenTheResourceChangesIssuer() async throws {
        let fixture = try Fixture()
        do {
            _ = try await CompanionRenewal.refresh(fixture.expired, endpoint: fixture.endpoint,
                                                    headers: fixture.challenge) { request in
                XCTAssertEqual(request.url, fixture.metadata)
                XCTAssertNil(request.httpBody)
                return try fixture.resourceMetadata(issuer: "https://replacement.example.test")
            }
            XCTFail("Replacement issuer must require a fresh connection.")
        } catch {
            XCTAssertEqual(error as? CompanionRenewal.Problem, .issuerChanged)
        }
    }

    func testRenewalWillNotExchangeARefreshTokenWhenIssuerDocumentNamesAnotherIssuer() async throws {
        let fixture = try Fixture()
        do {
            _ = try await CompanionRenewal.refresh(fixture.expired, endpoint: fixture.endpoint,
                                                    headers: fixture.challenge) { request in
                XCTAssertNil(request.httpBody)
                if request.url == fixture.metadata { return try fixture.resourceMetadata() }
                XCTAssertEqual(request.url, fixture.issuerMetadata)
                return try fixture.authorizationMetadata(issuer: "https://replacement.example.test")
            }
            XCTFail("Issuer metadata must identify the issuer of the original grant.")
        } catch {
            XCTAssertEqual(error as? CompanionRenewal.Problem, .issuerChanged)
        }
    }

    private struct Fixture {
        let endpoint: URL
        let metadata: URL
        let issuer: URL
        let issuerMetadata: URL
        let tokenEndpoint: URL

        init() throws {
            endpoint = try XCTUnwrap(URL(string: "https://companion.example.test/mcp"))
            metadata = try XCTUnwrap(URL(string: "https://companion.example.test/.well-known/oauth-protected-resource/mcp"))
            issuer = try XCTUnwrap(URL(string: "https://provider.example.test"))
            issuerMetadata = try XCTUnwrap(DefaultOAuthMetadataDiscovery().authorizationServerMetadataURLs(for: issuer).first)
            tokenEndpoint = try XCTUnwrap(URL(string: "https://provider.example.test/token"))
        }

        var challenge: [String: String] {
            ["WWW-Authenticate": "Bearer resource_metadata=\"" + metadata.absoluteString + "\""]
        }

        var expired: OAuthAccessToken {
            OAuthAccessToken(value: "expired", tokenType: "Bearer", expiresAt: .distantPast,
                             scopes: ["journal:read"], authorizationServer: issuer,
                             refreshToken: "fixture+refresh", clientID: "fixture-client")
        }

        func resourceMetadata(issuer: String? = nil) throws -> (Data, URLResponse) {
            try json(metadata, ["resource": endpoint.absoluteString,
                                "authorization_servers": [issuer ?? self.issuer.absoluteString]])
        }

        func authorizationMetadata(issuer: String? = nil) throws -> (Data, URLResponse) {
            try json(issuerMetadata, ["issuer": issuer ?? self.issuer.absoluteString,
                                      "token_endpoint": tokenEndpoint.absoluteString])
        }

        func response(_ url: URL, _ text: String) throws -> (Data, URLResponse) {
            let status = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(text.utf8), status)
        }

        private func json(_ url: URL, _ payload: [String: Any]) throws -> (Data, URLResponse) {
            let status = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: payload), status)
        }
    }
}
