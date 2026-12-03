// WHY: Implements the two Wire v5 transports: QUIC over UDP (primary, 4 stream roles) and WebSocket (TCP fallback).
// WHAT: TransportMode, WireTransport protocol, QUICTransport (Network.framework), and WebSocketTransport (URLSessionWebSocketTask).
// WHERE: Wire/Transport.swift — owned by AdapterClient.
// INVARIANTS: Disconnects never send cancel; QUIC uses ALPN ziran-v5 with 4 MiB framing; WS uses ziran.v5 subprotocol + Bearer auth.

import Foundation
import Network
import Security

public enum TransportKind: String, Sendable, Equatable {
    case quic
    case webSocket = "websocket"

    public var label: String {
        switch self {
        case .quic: return "QUIC"
        case .webSocket: return "WebSocket"
        }
    }
}

public enum TransportError: Error, LocalizedError {
    case notConnected
    case timeout(String)
    case connectionFailed(String)
    case cancelled
    case invalidEndpoint

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "not connected to adapter"
        case .timeout(let what): return "timed out: \(what)"
        case .connectionFailed(let msg): return msg
        case .cancelled: return "connection closed"
        case .invalidEndpoint: return "invalid server address"
        }
    }
}

/// Thread-safe one-shot latch for continuation resumption across callbacks and timers.
private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var tripped = false

    func tryEnter() -> Bool {
        lock.withLock {
            if tripped { return false }
            tripped = true
            return true
        }
    }
}

/// Abstract multiplexed envelope transport shared by QUICTransport and WebSocketTransport.
public protocol WireTransport: AnyObject, Sendable {
    var kind: TransportKind { get }
    func connect(token: String) async throws -> HelloResponse
    func sendRequest(_ env: Envelope, on role: StreamRole) async throws -> Envelope
    func close()
}

/// Callbacks delivered from transport receive loops to AdapterClient.
public struct TransportCallbacks: Sendable {
    public let onEvent: @Sendable (Envelope) -> Void
    public let onDisconnect: @Sendable (Error?) -> Void

    public init(onEvent: @escaping @Sendable (Envelope) -> Void, onDisconnect: @escaping @Sendable (Error?) -> Void) {
        self.onEvent = onEvent
        self.onDisconnect = onDisconnect
    }
}

// MARK: - QUIC Transport (Primary, UDP, ALPN ziran-v5)

/// QUIC transport multiplexing control (0x01), live session (0x02), history (0x03), and server metadata push (0x04).
public final class QUICTransport: WireTransport, @unchecked Sendable {
    public let kind: TransportKind = .quic
    private let host: String
    private let port: UInt16
    private let allowSelfSigned: Bool
    private let callbacks: TransportCallbacks
    private let queue = DispatchQueue(label: "dev.ziran.quic", qos: .userInitiated)

    private let lock = NSLock()
    private var group: NWConnectionGroup?
    private var controlStream: StreamChannel?
    private var sessionStream: StreamChannel?
    private var historyStream: StreamChannel?
    private var metadataStream: StreamChannel?
    private var pendingReplies: [String: CheckedContinuation<Envelope, Error>] = [:]
    private var closed = false
    private let connectTimeoutSeconds: TimeInterval

    public init(
        host: String,
        port: UInt16,
        allowSelfSigned: Bool = true,
        connectTimeoutSeconds: TimeInterval = 3.0,
        callbacks: TransportCallbacks
    ) {
        self.host = host
        self.port = port
        self.allowSelfSigned = allowSelfSigned
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.callbacks = callbacks
    }

    /// Connects the QUIC multiplex group, opens control/session/history streams, and authenticates with `hello`.
    public func connect(token: String) async throws -> HelloResponse {
        let quicOptions = NWProtocolQUIC.Options(alpn: [WireConstants.alpn])
        quicOptions.direction = .bidirectional
        quicOptions.idleTimeout = 60_000

        sec_protocol_options_set_verify_block(quicOptions.securityProtocolOptions, { [allowSelfSigned] _, trust, complete in
            if allowSelfSigned {
                complete(true)
                return
            }
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            var error: CFError?
            complete(SecTrustEvaluateWithError(secTrust, &error))
        }, queue)

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw TransportError.invalidEndpoint
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let params = NWParameters(quic: quicOptions)
        let group = NWConnectionGroup(with: NWMultiplexGroup(to: endpoint), using: params)

        group.newConnectionHandler = { [weak self] incoming in
            self?.handleIncomingServerStream(incoming)
        }

        lock.withLock {
            self.group = group
        }

        try await startGroup(group)

        // Open control stream (0x01) first and complete hello authentication before opening secondary streams.
        let ctrl = try await openStream(group: group, role: .control)
        lock.withLock {
            self.controlStream = ctrl
        }

        let helloPayload = try JSONValue.from([
            "token": JSONValue.string(token),
            "min_version": JSONValue.number(2),
            "max_version": JSONValue.number(Double(WireConstants.versionV5))
        ])
        let helloReq = Envelope(type: "hello", payload: helloPayload)
        let helloRespEnv = try await sendOnStream(ctrl, envelope: helloReq)
        if helloRespEnv.type == "error", let errPayload = try? helloRespEnv.payload?.decode(WireErrorPayload.self) {
            throw errPayload
        }
        guard let hello = try helloRespEnv.payload?.decode(HelloResponse.self) else {
            throw TransportError.connectionFailed("malformed hello response")
        }

        // Open independent session-live (0x02) and history (0x03) streams so neither stalls control.
        let sess = try await openStream(group: group, role: .session)
        let hist = try await openStream(group: group, role: .history)
        lock.withLock {
            self.sessionStream = sess
            self.historyStream = hist
        }

        return hello
    }

    /// Sends a request envelope on the appropriate QUIC stream role and awaits its correlated response.
    public func sendRequest(_ env: Envelope, on role: StreamRole) async throws -> Envelope {
        let (isClosed, stream): (Bool, StreamChannel?) = lock.withLock {
            let selected: StreamChannel?
            switch role {
            case .control, .metadata: selected = controlStream
            case .session: selected = sessionStream ?? controlStream
            case .history: selected = historyStream ?? controlStream
            }
            return (closed, selected)
        }

        guard !isClosed, let stream else {
            throw TransportError.notConnected
        }
        return try await sendOnStream(stream, envelope: env)
    }

    /// Closes the QUIC connection group cleanly without sending any cancel frame.
    public func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let pending = pendingReplies
        pendingReplies.removeAll()
        let grp = group
        group = nil
        controlStream = nil
        sessionStream = nil
        historyStream = nil
        metadataStream = nil
        lock.unlock()

        for (_, cont) in pending {
            cont.resume(throwing: TransportError.cancelled)
        }
        grp?.cancel()
    }

    /// Starts the NWConnectionGroup and waits for `.ready` or timeout/failure.
    private func startGroup(_ group: NWConnectionGroup) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = OnceGate()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + connectTimeoutSeconds)
            timer.setEventHandler {
                guard gate.tryEnter() else { return }
                group.cancel()
                cont.resume(throwing: TransportError.timeout("QUIC connect"))
            }
            timer.resume()

            group.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard gate.tryEnter() else { return }
                    timer.cancel()
                    cont.resume()
                case .failed(let err):
                    timer.cancel()
                    if gate.tryEnter() {
                        cont.resume(throwing: err)
                    } else {
                        self?.notifyDisconnect(err)
                    }
                case .cancelled:
                    timer.cancel()
                    if gate.tryEnter() {
                        cont.resume(throwing: TransportError.cancelled)
                    } else {
                        self?.notifyDisconnect(nil)
                    }
                default:
                    break
                }
            }
            group.start(queue: queue)
        }
    }

    /// Opens a client-initiated bidirectional QUIC stream and writes its 1-byte StreamRole header.
    private func openStream(group: NWConnectionGroup, role: StreamRole) async throws -> StreamChannel {
        guard let conn = NWConnection(from: group) else {
            throw TransportError.connectionFailed("unable to open QUIC stream for role \(role.rawValue)")
        }
        let channel = StreamChannel(connection: conn, role: role, queue: queue) { [weak self] env in
            self?.handleIncomingEnvelope(env)
        } onClosed: { [weak self] err in
            self?.notifyDisconnect(err)
        }
        try await channel.startAndWriteRoleHeader()
        return channel
    }

    /// Accepts server-initiated unidirectional streams (0x04 metadata push).
    private func handleIncomingServerStream(_ conn: NWConnection) {
        let channel = StreamChannel(connection: conn, role: nil, queue: queue) { [weak self] env in
            self?.handleIncomingEnvelope(env)
        } onClosed: { _ in }
        lock.lock()
        metadataStream = channel
        lock.unlock()
        channel.startIncoming()
    }

    /// Registers a response continuation by envelope ID and transmits the framed envelope.
    private func sendOnStream(_ stream: StreamChannel, envelope: Envelope) async throws -> Envelope {
        let frameData = try WireFraming.encodeEnvelope(envelope)
        return try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if closed {
                lock.unlock()
                cont.resume(throwing: TransportError.notConnected)
                return
            }
            pendingReplies[envelope.id] = cont
            lock.unlock()

            stream.send(frameData) { [weak self] err in
                if let err {
                    self?.failPending(id: envelope.id, error: err)
                }
            }
        }
    }

    /// Routes an incoming frame either to a waiting request continuation or to event callbacks.
    private func handleIncomingEnvelope(_ env: Envelope) {
        if env.kind == .response, let replyID = env.replyTo {
            lock.lock()
            let cont = pendingReplies.removeValue(forKey: replyID)
            lock.unlock()
            if let cont {
                cont.resume(returning: env)
                return
            }
        }
        callbacks.onEvent(env)
    }

    private func failPending(id: String, error: Error) {
        lock.lock()
        let cont = pendingReplies.removeValue(forKey: id)
        lock.unlock()
        cont?.resume(throwing: error)
    }

    /// Fails in-flight continuations, tears down the QUIC group, and notifies disconnect once.
    private func notifyDisconnect(_ err: Error?) {
        lock.lock()
        let wasClosed = closed
        if !closed {
            closed = true
        }
        let pending = pendingReplies
        pendingReplies.removeAll()
        let grp = group
        group = nil
        controlStream = nil
        sessionStream = nil
        historyStream = nil
        metadataStream = nil
        lock.unlock()

        for (_, cont) in pending {
            cont.resume(throwing: err ?? TransportError.cancelled)
        }
        grp?.cancel()
        if !wasClosed {
            callbacks.onDisconnect(err)
        }
    }
}

/// Manages framing and sequential reading on one NWConnection QUIC stream.
private final class StreamChannel: @unchecked Sendable {
    private let connection: NWConnection
    private let role: StreamRole?
    private let queue: DispatchQueue
    private let decoder = FrameDecoder()
    private let onEnvelope: @Sendable (Envelope) -> Void
    private let onClosed: @Sendable (Error?) -> Void
    private var needsRoleByteOnRead: Bool

    init(
        connection: NWConnection,
        role: StreamRole?,
        queue: DispatchQueue,
        onEnvelope: @escaping @Sendable (Envelope) -> Void,
        onClosed: @escaping @Sendable (Error?) -> Void
    ) {
        self.connection = connection
        self.role = role
        self.queue = queue
        self.onEnvelope = onEnvelope
        self.onClosed = onClosed
        self.needsRoleByteOnRead = (role == nil)
    }

    func startAndWriteRoleHeader() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = OnceGate()
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard let self, let roleByte = self.role?.rawValue else { return }
                    self.connection.send(content: Data([roleByte]), completion: .contentProcessed { err in
                        if gate.tryEnter() {
                            if let err {
                                cont.resume(throwing: err)
                            } else {
                                self.readLoop()
                                cont.resume()
                            }
                        }
                    })
                case .failed(let err):
                    if gate.tryEnter() {
                        cont.resume(throwing: err)
                    } else {
                        self?.onClosed(err)
                    }
                case .cancelled:
                    if gate.tryEnter() {
                        cont.resume(throwing: TransportError.cancelled)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func startIncoming() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed(let err) = state {
                self?.onClosed(err)
            }
        }
        connection.start(queue: queue)
        readLoop()
    }

    func send(_ data: Data, completion: @escaping @Sendable (Error?) -> Void) {
        connection.send(content: data, completion: .contentProcessed { err in
            completion(err)
        })
    }

    private func readLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                var chunk = data
                if self.needsRoleByteOnRead {
                    self.needsRoleByteOnRead = false
                    chunk = chunk.dropFirst()
                }
                if !chunk.isEmpty {
                    do {
                        let frames = try self.decoder.append(chunk)
                        for (flags, payload) in frames {
                            if flags.contains(.binary) { continue }
                            if let env = try? JSONDecoder.ziranWire.decode(Envelope.self, from: payload) {
                                self.onEnvelope(env)
                            }
                        }
                    } catch {
                        self.onClosed(error)
                        return
                    }
                }
            }
            if let error {
                self.onClosed(error)
                return
            }
            if isComplete {
                self.onClosed(nil)
                return
            }
            self.readLoop()
        }
    }
}

// MARK: - WebSocket Fallback Transport (TCP /ws, ziran.v5)

/// WebSocket fallback carrying the exact same Wire v5 JSON Envelope over HTTP/HTTPS `/ws`.
public final class WebSocketTransport: NSObject, WireTransport, URLSessionWebSocketDelegate, @unchecked Sendable {
    public let kind: TransportKind = .webSocket
    private let wsURL: URL
    private let callbacks: TransportCallbacks

    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pendingReplies: [String: CheckedContinuation<Envelope, Error>] = [:]
    private var closed = false
    private var connectCont: CheckedContinuation<Void, Error>?

    public init(wsURL: URL, callbacks: TransportCallbacks) {
        self.wsURL = wsURL
        self.callbacks = callbacks
        super.init()
    }

    /// Connects to `/ws` with Bearer token + `ziran.v5` subprotocol and sends `hello`.
    public func connect(token: String) async throws -> HelloResponse {
        var req = URLRequest(url: wsURL)
        req.timeoutInterval = 10
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(WireConstants.subprotocolV5, forHTTPHeaderField: "Sec-WebSocket-Protocol")

        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        let urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let wsTask = urlSession.webSocketTask(with: req)

        lock.withLock {
            self.session = urlSession
            self.task = wsTask
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if closed {
                lock.unlock()
                cont.resume(throwing: TransportError.cancelled)
                return
            }
            self.connectCont = cont
            lock.unlock()
            wsTask.resume()
        }

        receiveLoop()

        let helloPayload = try JSONValue.from([
            "min_version": JSONValue.number(2),
            "max_version": JSONValue.number(Double(WireConstants.versionV5))
        ])
        let resp = try await sendRequest(Envelope(type: "hello", payload: helloPayload), on: .control)
        if resp.type == "error", let errPayload = try? resp.payload?.decode(WireErrorPayload.self) {
            throw errPayload
        }
        guard let hello = try resp.payload?.decode(HelloResponse.self) else {
            throw TransportError.connectionFailed("malformed hello response over WebSocket")
        }
        return hello
    }

    /// Sends one JSON Envelope frame over the WebSocket and awaits its correlated reply.
    public func sendRequest(_ env: Envelope, on role: StreamRole) async throws -> Envelope {
        let (isClosed, currentTask): (Bool, URLSessionWebSocketTask?) = lock.withLock {
            (closed, task)
        }

        guard !isClosed, let currentTask else {
            throw TransportError.notConnected
        }
        let data = try JSONEncoder.ziranWire.encode(env)
        guard let text = String(data: data, encoding: .utf8) else {
            throw TransportError.connectionFailed("utf8 encode failed")
        }

        return try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if closed {
                lock.unlock()
                cont.resume(throwing: TransportError.notConnected)
                return
            }
            pendingReplies[env.id] = cont
            lock.unlock()

            currentTask.send(.string(text)) { [weak self] err in
                if let err {
                    self?.failPending(id: env.id, error: err)
                }
            }
        }
    }

    /// Closes the WebSocket cleanly without cancelling any remote agent work.
    public func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let pending = pendingReplies
        pendingReplies.removeAll()
        let cc = connectCont
        connectCont = nil
        let wsTask = task
        let urlSess = session
        task = nil
        session = nil
        lock.unlock()

        cc?.resume(throwing: TransportError.cancelled)
        for (_, cont) in pending {
            cont.resume(throwing: TransportError.cancelled)
        }
        wsTask?.cancel(with: .normalClosure, reason: nil)
        urlSess?.invalidateAndCancel()
    }

    private func receiveLoop() {
        lock.lock()
        let currentTask = task
        let isClosed = closed
        lock.unlock()
        guard !isClosed, let currentTask else { return }

        currentTask.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let data: Data?
                switch message {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: data = nil
                }
                if let data, let env = try? JSONDecoder.ziranWire.decode(Envelope.self, from: data) {
                    if env.kind == .response, let replyID = env.replyTo {
                        self.lock.lock()
                        let cont = self.pendingReplies.removeValue(forKey: replyID)
                        self.lock.unlock()
                        if let cont {
                            cont.resume(returning: env)
                        } else {
                            self.callbacks.onEvent(env)
                        }
                    } else {
                        self.callbacks.onEvent(env)
                    }
                }
                self.receiveLoop()
            case .failure(let err):
                self.handleDisconnect(err)
            }
        }
    }

    private func failPending(id: String, error: Error) {
        lock.lock()
        let cont = pendingReplies.removeValue(forKey: id)
        lock.unlock()
        cont?.resume(throwing: error)
    }

    /// Tears down the URLSession (breaking its strong delegate reference) and notifies disconnect once.
    private func handleDisconnect(_ err: Error?) {
        lock.lock()
        let wasClosed = closed
        closed = true
        let pending = pendingReplies
        pendingReplies.removeAll()
        let cc = connectCont
        connectCont = nil
        let wsTask = task
        let urlSess = session
        task = nil
        session = nil
        lock.unlock()

        cc?.resume(throwing: err ?? TransportError.connectionFailed("websocket closed"))
        for (_, cont) in pending {
            cont.resume(throwing: err ?? TransportError.cancelled)
        }
        wsTask?.cancel(with: .goingAway, reason: nil)
        urlSess?.invalidateAndCancel()
        if !wasClosed {
            callbacks.onDisconnect(err)
        }
    }

    // MARK: URLSessionWebSocketDelegate

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        lock.lock()
        let cc = connectCont
        connectCont = nil
        lock.unlock()
        cc?.resume()
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        handleDisconnect(nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        handleDisconnect(error)
    }
}
