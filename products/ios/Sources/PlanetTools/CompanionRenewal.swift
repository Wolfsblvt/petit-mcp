import Foundation
import MCP

/// Renews the grant for a public client registered during an earlier sign-in.
/// The pinned SDK still handles interactive sign-in, discovery for it, and PKCE.
enum CompanionRenewal {
    enum Problem: Error, Equatable {
        case discoveryUnavailable, issuerChanged, responseRejected
    }

    static func refresh(
        _ grant: OAuthAccessToken,
        endpoint: URL,
        headers: [String: String],
        request: (URLRequest) async throws -> (Data, URLResponse)
    ) async throws -> OAuthAccessToken? {
        guard let issuer = grant.authorizationServer, let clientID = grant.clientID, !clientID.isEmpty,
              let refreshToken = grant.refreshToken, !refreshToken.isEmpty else { return nil }
        guard secure(issuer) else { throw Problem.issuerChanged }

        let discovery = DefaultOAuthMetadataDiscovery()
        let challenge = DefaultOAuthWWWAuthenticateParser().parseBearer(from: headers)
        let metadataURLs = discovery.protectedResourceMetadataURLs(for: endpoint)
        let metadata: ResourceMetadata
        if let location = challenge?.resourceMetadataURL {
            guard secure(location), sameOrigin(location, endpoint) else { throw Problem.discoveryUnavailable }
            metadata = try await discover([location], request: request)
        } else {
            metadata = try await discover(metadataURLs, request: request)
        }
        let resource = try discovery.canonicalResourceURI(from: endpoint)
        guard let advertised = URL(string: metadata.resource),
              discovery.protectedResourceMatches(resource: advertised, endpoint: resource),
              metadata.authorizationServers.contains(issuer) else { throw Problem.issuerChanged }
        let authorization: IssuerMetadata = try await discover(
            discovery.authorizationServerMetadataURLs(for: issuer), request: request)
        guard authorization.issuer == issuer, secure(authorization.tokenEndpoint) else { throw Problem.issuerChanged }

        var exchange = URLRequest(url: authorization.tokenEndpoint)
        exchange.httpMethod = "POST"
        exchange.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        exchange.setValue("application/json", forHTTPHeaderField: "Accept")
        exchange.httpBody = Data([
            ("grant_type", "refresh_token"), ("client_id", clientID),
            ("refresh_token", refreshToken), ("resource", resource.absoluteString)
        ].map { formValue($0.0) + "=" + formValue($0.1) }.joined(separator: "&").utf8)

        let (body, response) = try await request(exchange)
        guard let http = response as? HTTPURLResponse, http.url == authorization.tokenEndpoint else {
            throw Problem.responseRejected
        }
        if http.statusCode == 400 || http.statusCode == 401 {
            let failure = try? JSONDecoder().decode(TokenError.self, from: body)
            if failure?.error == "invalid_grant" { return nil }
        }
        guard http.statusCode == 200,
              let reply = try? JSONDecoder().decode(TokenResponse.self, from: body),
              !reply.accessToken.isEmpty, reply.tokenType.lowercased() == "bearer",
              reply.expiresIn.map({ $0 > 0 && $0.isFinite }) ?? true else { throw Problem.responseRejected }
        let scopes = reply.scope.map { Set($0.split(separator: " ").map(String.init)) } ?? grant.scopes
        return OAuthAccessToken(value: reply.accessToken, tokenType: "Bearer",
                                expiresAt: reply.expiresIn.map { Date().addingTimeInterval($0) },
                                scopes: scopes, authorizationServer: issuer,
                                refreshToken: reply.refreshToken ?? refreshToken, clientID: clientID)
    }

    private static func discover<T: Decodable>(
        _ locations: [URL], request: (URLRequest) async throws -> (Data, URLResponse)
    ) async throws -> T {
        for location in locations where secure(location) {
            var lookup = URLRequest(url: location)
            lookup.setValue("application/json", forHTTPHeaderField: "Accept")
            let (body, response) = try await request(lookup)
            if let http = response as? HTTPURLResponse, http.url == location, http.statusCode == 200,
               let metadata = try? JSONDecoder().decode(T.self, from: body) { return metadata }
        }
        throw Problem.discoveryUnavailable
    }

    private static func secure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil
            && url.password == nil && url.fragment == nil
    }

    private static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        first.host?.lowercased() == second.host?.lowercased() && (first.port ?? 443) == (second.port ?? 443)
    }

    private static func formValue(_ value: String) -> String {
        // Encode "+" as data and spaces as "+" per application/x-www-form-urlencoded.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? ""
    }

    private struct ResourceMetadata: Decodable {
        let resource: String
        let authorizationServers: [URL]

        private enum CodingKeys: String, CodingKey {
            case resource
            case authorizationServers = "authorization_servers"
        }
    }

    private struct IssuerMetadata: Decodable {
        let issuer: URL
        let tokenEndpoint: URL

        private enum CodingKeys: String, CodingKey {
            case issuer
            case tokenEndpoint = "token_endpoint"
        }
    }

    private struct TokenError: Decodable { let error: String }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let tokenType: String
        let refreshToken: String?
        let expiresIn: TimeInterval?
        let scope: String?

        private enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", tokenType = "token_type", refreshToken = "refresh_token"
            case expiresIn = "expires_in", scope
        }
    }
}
