import CryptoKit
import Foundation
import Security

/// One sign-in attempt. The HTTP listener and token exchange share the exact redirect URI.
public struct ChatGPTPlanAuthorization: Sendable {
    public static let callbackPath = "/auth/callback"
    private static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let planScopes: Set<String> = ["resource.invoke", "chatgpt.tokens.use.direct"]
    let clientID: String?
    let redirect: URL
    let state: String
    let nonce: String
    let verifier: String
    public let url: URL

    init(port: UInt16, hostID: UUID, clientID: String?, consent: Bool) throws {
        guard port != 0 else { throw ModelRequestError.planSignInFailed }
        self.clientID = clientID
        redirect = URL(string: "http://127.0.0.1:\(port)\(Self.callbackPath)")!
        state = try Self.random()
        nonce = try Self.random()
        verifier = try Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var fields = [
            "client_id": clientID ?? "dynamic_agent_client",
            "ext_agent_host_id": "urn:uuid:" + hostID.uuidString.lowercased(),
            "response_type": "code", "redirect_uri": redirect.absoluteString,
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "resource": Self.resource, "state": state, "nonce": nonce,
            "code_challenge_method": "S256", "code_challenge": challenge
        ]
        if clientID == nil { fields["agent_name_hint"] = "Dear Little Planet" }
        if consent { fields["prompt"] = "consent" }
        url = URL(string: Self.issuer + "/api/accounts/authorize")!.appending(
            queryItems: fields.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) })
    }

    /// Validates the local redirect before the browser is dismissed or any exchange starts.
    public func accepts(_ callback: URL) -> Bool {
        (try? callbackFields(callback)) != nil
    }

    func exchangeFields(_ callback: URL) throws -> [String: String] {
        let fields = try callbackFields(callback)
        if fields["error"] == "access_denied" { throw ModelRequestError.planSharingOff }
        guard fields["error"] == nil, let code = fields["code"],
              let issued = clientID ?? fields["client_id"], !issued.isEmpty,
              issued != "dynamic_agent_client" else { throw ModelRequestError.planSignInFailed }
        return [
            "grant_type": "authorization_code", "client_id": issued, "code": code,
            "code_verifier": verifier, "redirect_uri": redirect.absoluteString, "resource": Self.resource
        ]
    }

    private func callbackFields(_ callback: URL) throws -> [String: String] {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == redirect.scheme, parts.host == redirect.host, parts.port == redirect.port,
              parts.percentEncodedPath == Self.callbackPath, parts.user == nil, parts.password == nil,
              parts.fragment == nil else { throw ModelRequestError.planSignInFailed }
        var fields: [String: String] = [:]
        for item in parts.queryItems ?? [] where ["state", "code", "client_id", "error"].contains(item.name) {
            guard fields[item.name] == nil, let value = item.value, !value.isEmpty else {
                throw ModelRequestError.planSignInFailed
            }
            fields[item.name] = value
        }
        guard fields["state"] == state, (fields["code"] == nil) != (fields["error"] == nil),
              clientID == nil || fields["client_id"] == nil || fields["client_id"] == clientID,
              fields["code"] == nil || clientID != nil ||
                (fields["client_id"] != nil && fields["client_id"] != "dynamic_agent_client") else {
            throw ModelRequestError.planSignInFailed
        }
        return fields
    }

    private static func random() throws -> String {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw ModelRequestError.planSignInFailed }
        return base64URL(bytes)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func decodeBase64URL(_ value: String) -> Data? {
        let base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }

    struct Identity: Decodable, Sendable {
        let iss: String
        let sub: String
        let aud: Audience
        let exp: TimeInterval
        let iat: TimeInterval
        let nonce: String
        let email: String?
    }

    enum Audience: Decodable, Sendable {
        case single(String)
        case multiple([String])

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let single = try? value.decode(String.self) { self = .single(single) }
            else { self = .multiple(try value.decode([String].self)) }
        }

        func matches(_ clientID: String) -> Bool {
            switch self {
            case .single(let value): value == clientID
            case .multiple(let values): values == [clientID]
            }
        }
    }

    func verifiedIdentity(_ token: String, clientID: String, jwks: Data, now: Date) throws -> Identity {
        struct Header: Decodable { let alg: String; let kid: String }
        struct KeySet: Decodable {
            struct Key: Decodable {
                let kid: String?
                let kty: String
                let alg: String?
                let use: String?
                let n: String?
                let e: String?
            }
            let keys: [Key]
        }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let decoder = JSONDecoder()
        guard parts.count == 3, let headerData = Self.decodeBase64URL(parts[0]),
              let claims = Self.decodeBase64URL(parts[1]), let signature = Self.decodeBase64URL(parts[2]),
              let header = try? decoder.decode(Header.self, from: headerData), header.alg == "RS256", !header.kid.isEmpty,
              let keys = try? decoder.decode(KeySet.self, from: jwks),
              keys.keys.filter({ $0.kid == header.kid }).count == 1,
              let key = keys.keys.first(where: { $0.kid == header.kid }), key.kty == "RSA",
              key.alg == nil || key.alg == "RS256", key.use == nil || key.use == "sig",
              let n = key.n.flatMap(Self.decodeBase64URL), let e = key.e.flatMap(Self.decodeBase64URL),
              !n.isEmpty, !e.isEmpty else { throw ModelRequestError.planSignInFailed }
        // Security verifies RS256. The JWK integers are marshalled into its PKCS#1 public-key format.
        let pkcs1 = Self.der(0x30, Self.derInteger(n) + Self.derInteger(e))
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        guard let publicKey = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, nil),
              let attributes = SecKeyCopyAttributes(publicKey) as? [String: Any],
              let bits = attributes[kSecAttrKeySizeInBits as String] as? Int, bits >= 2048,
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let identity = try? decoder.decode(Identity.self, from: claims),
              identity.iss == Self.issuer, identity.aud.matches(clientID), !identity.sub.isEmpty,
              identity.exp > now.timeIntervalSince1970, identity.iat <= now.timeIntervalSince1970 + 5,
              identity.nonce == nonce else {
            throw ModelRequestError.planSignInFailed
        }
        return identity
    }

    private static func derInteger(_ value: Data) -> Data {
        let bytes = value.drop(while: { $0 == 0 })
        if bytes.isEmpty || (bytes.first ?? 0) >= 0x80 { return der(0x02, Data([0]) + bytes) }
        return der(0x02, Data(bytes))
    }

    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        if content.count < 128 { return Data([tag, UInt8(content.count)]) + content }
        var length = content.count
        var bytes: [UInt8] = []
        while length > 0 {
            bytes.append(UInt8(truncatingIfNeeded: length))
            length >>= 8
        }
        return Data([tag, 0x80 | UInt8(bytes.count)] + Array(bytes.reversed())) + content
    }
}
