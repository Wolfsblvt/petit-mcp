import Foundation
import Network

/// A one-attempt HTTP endpoint bound to IPv4 loopback, with no external interface or browser storage.
@MainActor
public final class ChatGPTPlanListener {
    private let listener: NWListener
    private var starting: CheckedContinuation<UInt16, Error>?
    private var receiving: CheckedContinuation<URL, Error>?
    private var attempt: ChatGPTPlanAuthorization?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var deadline: Task<Void, Never>?
    private var terminal: Error?
    private var port: UInt16?
#if DEBUG && targetEnvironment(simulator)
    private static let fixturePath = "/sign-in-fixture"
    private var servesFixture = false
    private var servedFixture = false
#endif

    public init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        do { listener = try NWListener(using: parameters) }
        catch { throw ModelRequestError.planSignInFailed }
    }

    public func start() async throws -> UInt16 {
        try await start(timeout: .seconds(300))
    }

    private func start(timeout: Duration) async throws -> UInt16 {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { pending in
            if let terminal { pending.resume(throwing: terminal); return }
            starting = pending
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.changed(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    if let self { self.accept(connection) }
                    else { connection.cancel() }
                }
            }
            deadline = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                    self?.stop(ModelRequestError.planSignInFailed)
                } catch { }
            }
            listener.start(queue: .main)
        }
    }

#if DEBUG && targetEnvironment(simulator)
    public enum BrowserFixtureResult {
        case redirectReceived, fixtureNotReached, callbackNotReceived
    }

    /// Starts a loopback-only browser journey. The callback has no code and cannot create an account.
    public func exerciseBrowserHandoff(open: (URL) -> Bool) async -> BrowserFixtureResult {
        defer { stop() }
        do {
            let port = try await start(timeout: .seconds(90))
            let attempt = try ChatGPTPlanAuthorization(port: port, hostID: UUID(), clientID: nil, consent: false)
            let page = URL(string: "http://127.0.0.1:\(port)\(Self.fixturePath)")!
            servesFixture = true
            _ = try await receive(attempt) { open(page) }
            return .redirectReceived
        } catch {
            return servedFixture ? .callbackNotReceived : .fixtureNotReached
        }
    }
#endif

    public func receive(_ attempt: ChatGPTPlanAuthorization, open: () -> Bool) async throws -> URL {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { pending in
            if let terminal { pending.resume(throwing: terminal); return }
            self.attempt = attempt
            receiving = pending
            if !open() { stop(ModelRequestError.planSignInFailed) }
        }
    }

    public func stop(_ error: Error = CancellationError()) {
        guard terminal == nil else { return }
        terminal = error
        close()
        starting?.resume(throwing: error)
        starting = nil
        receiving?.resume(throwing: error)
        receiving = nil
    }

    private func close() {
        deadline?.cancel()
        deadline = nil
        attempt = nil
        listener.cancel()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }

    private func changed(_ state: NWListener.State) {
        guard terminal == nil else { return }
        switch state {
        case .ready:
            guard let port = listener.port?.rawValue, port != 0 else {
                stop(ModelRequestError.planSignInFailed)
                return
            }
            self.port = port
            starting?.resume(returning: port)
            starting = nil
        case .failed, .cancelled: stop(ModelRequestError.planSignInFailed)
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard terminal == nil, receiving != nil, connections.count < 8 else { connection.cancel(); return }
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        read(connection, received: Data())
    }

    private func read(_ connection: NWConnection, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, ended, error in
            Task { @MainActor in
                guard let self, self.terminal == nil else { connection.cancel(); return }
                let bytes = received + (data ?? Data())
                if bytes.count > 16_384 || error != nil { self.disconnect(connection); return }
                if let end = bytes.range(of: Data("\r\n\r\n".utf8)) {
                    self.handle(connection, headers: Data(bytes[..<end.lowerBound]))
                } else if ended {
                    self.disconnect(connection)
                } else {
                    self.read(connection, received: bytes)
                }
            }
        }
    }

    private func handle(_ connection: NWConnection, headers: Data) {
#if DEBUG && targetEnvironment(simulator)
        if servesFixture, let attempt, let port,
           Self.requestTarget(headers: headers, port: port).map(String.init) == Self.fixturePath {
            servedFixture = true
            let callback = attempt.redirect.appending(queryItems: [
                .init(name: "state", value: attempt.state), .init(name: "error", value: "access_denied")
            ])
            respond(connection, status: "302 Found", location: callback)
            return
        }
#endif
        guard let port, let attempt, let pending = receiving,
              let callback = Self.callbackURL(headers: headers, port: port), attempt.accepts(callback) else {
            respond(connection, status: "400 Bad Request")
            return
        }
        // The first validated redirect wins, even if the sheet closes while the response is being written.
        receiving = nil
        terminal = CancellationError()
        connections.removeValue(forKey: ObjectIdentifier(connection))
        close()
        respond(connection, status: "204 No Content")
        pending.resume(returning: callback)
    }

    static func callbackURL(headers: Data, port: UInt16) -> URL? {
        guard let target = requestTarget(headers: headers, port: port),
              target.hasPrefix(ChatGPTPlanAuthorization.callbackPath + "?") else { return nil }
        return URL(string: "http://127.0.0.1:\(port)\(target)")
    }

    private static func requestTarget(headers: Data, port: UInt16) -> Substring? {
        guard let request = String(data: headers, encoding: .utf8) else { return nil }
        let lines = request.components(separatedBy: "\r\n")
        guard let line = lines.first?.split(separator: " ", omittingEmptySubsequences: false),
              line.count == 3, line[0] == "GET", line[2] == "HTTP/1.1" else { return nil }
        let authority = "127.0.0.1:\(port)"
        let hosts = lines.dropFirst().compactMap { header -> String? in
            guard let colon = header.firstIndex(of: ":"), header[..<colon].lowercased() == "host" else { return nil }
            return header[header.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard hosts == [authority] else { return nil }
        return line[1]
    }

    private func respond(_ connection: NWConnection, status: String, location: URL? = nil) {
        let redirect = location.map { "Location: \($0.absoluteString)\r\nContent-Length: 0\r\n" } ?? ""
        let response = "HTTP/1.1 \(status)\r\n\(redirect)Connection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in
                if let self { self.disconnect(connection) }
                else { connection.cancel() }
            }
        })
    }

    private func disconnect(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }
}
