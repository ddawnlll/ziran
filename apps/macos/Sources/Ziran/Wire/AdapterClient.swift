// WHY: Orchestrates QUIC-first connection, automatic silent WebSocket fallback, typed RPC helpers, and reconnect hooks.
// WHAT: AdapterClient, ServerEndpoint, and ConnectionStatus.
// WHERE: Wire/AdapterClient.swift — used by State/AppState to communicate with adapter-v5.
// INVARIANTS: Disconnecting never cancels turns; every error envelope surfaces honestly; typed RPC helpers route to the right QUIC stream role.

import Foundation

public struct ServerEndpoint: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var host: String
    public var httpPort: Int
    public var quicPort: Int
    public var useTLS: Bool
    public var isLocal: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        host: String,
        httpPort: Int = WireConstants.defaultHTTPPort,
        quicPort: Int = WireConstants.defaultQUICPort,
        useTLS: Bool = false,
        isLocal: Bool = false
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.httpPort = httpPort
        self.quicPort = quicPort
        self.useTLS = useTLS
        self.isLocal = isLocal
    }

    public var httpBaseURL: URL? {
        let scheme = useTLS ? "https" : "http"
        return URL(string: "\(scheme)://\(host):\(httpPort)")
    }

    public var wsURL: URL? {
        let scheme = useTLS ? "wss" : "ws"
        return URL(string: "\(scheme)://\(host):\(httpPort)/ws")
    }

    public var displayAddress: String {
        "\(host):\(httpPort)"
    }
}

public enum ConnectionStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case connected(TransportKind)
    case reconnecting(String)
    case error(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var statusText: String {
        switch self {
        case .disconnected: return "disconnected"
        case .connecting: return "connecting…"
        case .connected(let kind): return "via \(kind.label.lowercased())"
        case .reconnecting(let reason): return "reconnecting · \(reason)"
        case .error(let msg): return msg
        }
    }
}

/// High-level async client speaking Wire v5 over QUIC with silent WebSocket fallback.
public final class AdapterClient: @unchecked Sendable {
    private let lock = NSLock()
    private var transport: WireTransport?
    private var endpoint: ServerEndpoint?
    private var token: String?
    private var requestCounter: UInt64 = 0

    public var onEvent: (@Sendable (Envelope) -> Void)?
    public var onDisconnect: (@Sendable (Error?) -> Void)?

    public init() {}

    public private(set) var lastQuicFallbackError: String?

    public var activeTransportKind: TransportKind? {
        lock.lock()
        defer { lock.unlock() }
        return transport?.kind
    }

    /// Connects to `endpoint` using `token`, trying QUIC first and falling back silently to WebSocket on failure.
    public func connect(endpoint: ServerEndpoint, token: String, preferWebSocket: Bool = false) async throws -> (HelloResponse, TransportKind) {
        disconnect()
        lock.withLock {
            self.endpoint = endpoint
            self.token = token
        }

        final class WeakTransportBox: @unchecked Sendable {
            weak var value: (any WireTransport)?
        }

        /// Forwards callbacks only while `box.value` remains the installed active transport.
        func makeCallbacks(for box: WeakTransportBox) -> TransportCallbacks {
            TransportCallbacks(
                onEvent: { [weak self] env in
                    guard let self, let candidate = box.value else { return }
                    let isActive = self.lock.withLock { self.transport === candidate }
                    if isActive { self.onEvent?(env) }
                },
                onDisconnect: { [weak self] err in
                    guard let self, let candidate = box.value else { return }
                    let isActive = self.lock.withLock { self.transport === candidate }
                    if isActive { self.onDisconnect?(err) }
                }
            )
        }

        if !preferWebSocket {
            let quicBox = WeakTransportBox()
            let quic = QUICTransport(
                host: endpoint.host,
                port: UInt16(clamping: endpoint.quicPort),
                allowSelfSigned: true,
                connectTimeoutSeconds: 2.5,
                callbacks: makeCallbacks(for: quicBox)
            )
            quicBox.value = quic
            do {
                let hello = try await quic.connect(token: token)
                lock.withLock { self.transport = quic }
                return (hello, .quic)
            } catch {
                quic.close()
                lock.withLock { self.lastQuicFallbackError = String(describing: error) }
                // Fall back silently to WebSocket over TCP.
            }
        }

        guard let wsURL = endpoint.wsURL else {
            throw TransportError.invalidEndpoint
        }
        let wsBox = WeakTransportBox()
        let ws = WebSocketTransport(wsURL: wsURL, callbacks: makeCallbacks(for: wsBox))
        wsBox.value = ws
        do {
            let hello = try await ws.connect(token: token)
            lock.withLock { self.transport = ws }
            return (hello, .webSocket)
        } catch {
            ws.close()
            throw error
        }
    }

    /// Closes the underlying transport without cancelling remote agent sessions.
    public func disconnect() {
        let current = lock.withLock { () -> WireTransport? in
            let existing = transport
            transport = nil
            return existing
        }
        current?.close()
    }

    /// Sends a typed RPC request on the chosen stream role and decodes its payload, throwing WireErrorPayload on error envelopes.
    public func call<Response: Decodable>(
        type: String,
        role: StreamRole,
        backendID: String? = nil,
        sessionID: String? = nil,
        operationID: String? = nil,
        payload: [String: JSONValue] = [:]
    ) async throws -> Response {
        let resp = try await rawCall(
            type: type,
            role: role,
            backendID: backendID,
            sessionID: sessionID,
            operationID: operationID,
            payload: payload
        )
        guard let p = resp.payload else {
            throw TransportError.connectionFailed("empty payload for \(type)")
        }
        return try p.decode(Response.self)
    }

    /// Sends a raw envelope request on the chosen stream role and unwraps wire errors.
    public func rawCall(
        type: String,
        role: StreamRole,
        backendID: String? = nil,
        sessionID: String? = nil,
        operationID: String? = nil,
        payload: [String: JSONValue] = [:]
    ) async throws -> Envelope {
        let (active, id): (WireTransport?, String) = lock.withLock {
            requestCounter &+= 1
            return (transport, "mac-\(requestCounter)")
        }

        guard let active else {
            throw TransportError.notConnected
        }
        let env = Envelope(
            v: WireConstants.versionV5,
            kind: .request,
            id: id,
            backendID: backendID,
            sessionID: sessionID,
            operationID: operationID,
            type: type,
            payload: payload.isEmpty ? nil : .object(payload)
        )
        let resp = try await active.sendRequest(env, on: role)
        if resp.type == "error" {
            if let errPayload = try? resp.payload?.decode(WireErrorPayload.self) {
                throw errPayload
            }
            throw TransportError.connectionFailed("request \(type) returned error")
        }
        return resp
    }

    // MARK: - Typed RPCs

    public func listBackends() async throws -> [BackendInfo] {
        struct Res: Decodable { let backends: [BackendInfo] }
        let res: Res = try await call(type: "backends.list", role: .control)
        return res.backends
    }

    public func listSessions(backendID: String? = nil) async throws -> (sessions: [SessionSummary], revision: UInt64) {
        struct Res: Decodable { let sessions: [SessionSummary]; let revision: UInt64 }
        var p: [String: JSONValue] = [:]
        if let backendID { p["backend_id"] = .string(backendID) }
        let res: Res = try await call(type: "sessions.list", role: .control, payload: p)
        return (res.sessions, res.revision)
    }

    public func sessionsDelta(sinceRevision: UInt64, backendID: String? = nil) async throws -> SessionsDeltaResponse {
        var p: [String: JSONValue] = ["since_revision": .number(Double(sinceRevision))]
        if let backendID { p["backend_id"] = .string(backendID) }
        return try await call(type: "sessions.delta", role: .control, payload: p)
    }

    public func sessionsPage(cursor: String = "", limit: Int = 40, backendID: String? = nil) async throws -> SessionsPageResponse {
        var p: [String: JSONValue] = ["limit": .number(Double(limit))]
        if !cursor.isEmpty { p["cursor"] = .string(cursor) }
        if let backendID { p["backend_id"] = .string(backendID) }
        return try await call(type: "sessions.page", role: .control, payload: p)
    }

    public func createSession(backendID: String, title: String?, workingDir: String?, model: String?) async throws -> (session: SessionSummary, revision: UInt64) {
        struct Res: Decodable { let session: SessionSummary; let revision: UInt64 }
        var p: [String: JSONValue] = ["backend_id": .string(backendID)]
        if let title, !title.isEmpty { p["title"] = .string(title) }
        if let workingDir, !workingDir.isEmpty { p["working_dir"] = .string(workingDir) }
        if let model, !model.isEmpty { p["model"] = .string(model) }
        let res: Res = try await call(type: "sessions.create", role: .control, backendID: backendID, payload: p)
        return (res.session, res.revision)
    }

    public func renameSession(sessionID: String, title: String) async throws {
        _ = try await rawCall(type: "sessions.rename", role: .control, sessionID: sessionID, payload: [
            "session_id": .string(sessionID),
            "title": .string(title),
        ])
    }

    public func setSessionArchived(sessionID: String, archived: Bool) async throws {
        let msgType = archived ? "sessions.archive" : "sessions.restore"
        _ = try await rawCall(type: msgType, role: .control, sessionID: sessionID, payload: [
            "session_id": .string(sessionID)
        ])
    }

    public func subscribe(sessionID: String, afterSeq: UInt64 = 0, limit: Int = 400) async throws -> SubscribeResponse {
        try await call(type: "sessions.subscribe", role: .session, sessionID: sessionID, payload: [
            "session_id": .string(sessionID),
            "after_seq": .number(Double(afterSeq)),
            "limit": .number(Double(limit)),
        ])
    }

    public func unsubscribe(sessionID: String) async throws {
        _ = try await rawCall(type: "sessions.unsubscribe", role: .session, sessionID: sessionID, payload: [
            "session_id": .string(sessionID)
        ])
    }

    public func replay(sessionID: String, afterSeq: UInt64, limit: Int = 500) async throws -> ReplayResult {
        try await call(type: "events.replay", role: .session, sessionID: sessionID, payload: [
            "session_id": .string(sessionID),
            "after_seq": .number(Double(afterSeq)),
            "limit": .number(Double(limit)),
        ])
    }

    public func historyPage(sessionID: String, beforeIndex: Int = 0, afterIndex: Int? = nil, limit: Int = 80, maxBytes: Int = 512 * 1024) async throws -> HistoryPageResponse {
        var p: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "before_index": .number(Double(beforeIndex)),
            "limit": .number(Double(limit)),
            "max_bytes": .number(Double(maxBytes)),
        ]
        if let afterIndex { p["after_index"] = .number(Double(afterIndex)) }
        return try await call(type: "history.page", role: .history, sessionID: sessionID, payload: p)
    }

    public func historyViewport(sessionID: String, startIndex: Int, endIndex: Int, overscan: Int = 12, previewChars: Int = 120) async throws -> ViewportResponse {
        try await call(type: "history.viewport", role: .history, sessionID: sessionID, payload: [
            "session_id": .string(sessionID),
            "start_index": .number(Double(startIndex)),
            "end_index": .number(Double(endIndex)),
            "overscan": .number(Double(overscan)),
            "preview_chars": .number(Double(previewChars)),
        ])
    }

    public func dispatchTurn(
        sessionID: String,
        operationID: String,
        text: String,
        expectedTurnID: String? = nil,
        model: String? = nil,
        effort: String? = nil
    ) async throws -> TurnResult {
        var p: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "operation_id": .string(operationID),
            "text": .string(text),
        ]
        if let expectedTurnID, !expectedTurnID.isEmpty { p["expected_turn_id"] = .string(expectedTurnID) }
        if let model, !model.isEmpty { p["model"] = .string(model) }
        if let effort, !effort.isEmpty { p["effort"] = .string(effort) }
        return try await call(type: "operations.dispatch", role: .session, sessionID: sessionID, operationID: operationID, payload: p)
    }

    /// Cancels ONLY the specified session when the user explicitly triggers Stop.
    public func cancelTurn(sessionID: String) async throws {
        _ = try await rawCall(type: "operations.cancel", role: .session, sessionID: sessionID, payload: [
            "session_id": .string(sessionID)
        ])
    }

    public func listModels(backendID: String? = nil) async throws -> [ModelRoute] {
        struct Res: Decodable { let routes: [ModelRoute] }
        var p: [String: JSONValue] = [:]
        if let backendID { p["backend_id"] = .string(backendID) }
        let res: Res = try await call(type: "models.list", role: .control, backendID: backendID, payload: p)
        return res.routes
    }

    public func setModel(sessionID: String, model: String, provider: String, effort: String? = nil) async throws {
        var p: [String: JSONValue] = [
            "session_id": .string(sessionID),
            "model": .string(model),
            "provider": .string(provider),
        ]
        if let effort, !effort.isEmpty { p["effort"] = .string(effort) }
        _ = try await rawCall(type: "models.set", role: .control, sessionID: sessionID, payload: p)
    }

    public func respondPermission(sessionID: String, requestID: String, decision: String) async throws {
        _ = try await rawCall(type: "tool.permission_response", role: .session, sessionID: sessionID, payload: [
            "session_id": .string(sessionID),
            "request_id": .string(requestID),
            "decision": .string(decision),
        ])
    }

    public func getReadingPosition(sessionID: String) async throws -> ReadingGetResponse {
        try await call(type: "reading.get", role: .control, sessionID: sessionID, payload: [
            "session_id": .string(sessionID)
        ])
    }

    public func setReadingPosition(_ pos: ReadingPosition) async throws {
        let encoded = try JSONValue.from(pos)
        guard case .object(let obj) = encoded else { return }
        _ = try await rawCall(type: "reading.set", role: .control, sessionID: pos.sessionID, payload: obj)
    }

    public func setPushPreferences(_ prefs: PushPreferences) async throws {
        let encoded = try JSONValue.from(prefs)
        guard case .object(let obj) = encoded else { return }
        _ = try await rawCall(type: "push.preferences", role: .control, payload: obj)
    }
}
