// WHY: Defines the Wire Protocol v5 JSON Envelope and all typed request/response/event models matching adapter-v5.
// WHAT: Envelope, JSONValue, BackendCapabilities, SessionSummary, HistoryItem, ReplayResult, SessionEvent, ReadingPosition, ModelRoute.
// WHERE: Wire/Protocol.swift — shared across QUICTransport, WebSocketTransport, and State stores.
// INVARIANTS: Field names match adapter-v5/protocol/protocol.go and adapter-v5/agentsdk/sdk.go; unknown capability flags default to false.

import Foundation

public enum WireConstants {
    public static let versionV5 = 5
    public static let alpn = "ziran-v5"
    public static let subprotocolV5 = "ziran.v5"
    public static let subprotocolV4 = "jcode.mobile.v4"
    public static let tokenSubprefix = "token."
    public static let defaultQUICPort = 7645
    public static let defaultHTTPPort = 7644
}

public extension JSONEncoder {
    static let ziranWire: JSONEncoder = {
        let enc = JSONEncoder()
        return enc
    }()
}

public extension JSONDecoder {
    static let ziranWire: JSONDecoder = {
        let dec = JSONDecoder()
        return dec
    }()
}

/// Sendable recursive JSON AST for untyped Envelope payloads and lenient tool parsing.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }

    /// Decodes this JSON value into a strongly typed Decodable payload.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JSONEncoder.ziranWire.encode(self)
        return try JSONDecoder.ziranWire.decode(T.self, from: data)
    }

    /// Encodes an Encodable value into a JSONValue.
    public static func from<T: Encodable>(_ value: T) throws -> JSONValue {
        let data = try JSONEncoder.ziranWire.encode(value)
        return try JSONDecoder.ziranWire.decode(JSONValue.self, from: data)
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let map) = self { return map[key] }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        if case .number(let n) = self { return Int(n) }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}

public enum EnvelopeKind: String, Codable, Sendable {
    case request
    case response
    case event
}

/// Wire Protocol v5 envelope carried over both QUIC streams and WebSocket frames.
public struct Envelope: Codable, Equatable, Sendable {
    public var v: Int
    public var kind: EnvelopeKind
    public var id: String
    public var replyTo: String?
    public var backendID: String?
    public var sessionID: String?
    public var operationID: String?
    public var epoch: String?
    public var seq: UInt64?
    public var type: String
    public var payload: JSONValue?

    enum CodingKeys: String, CodingKey {
        case v, kind, id
        case replyTo = "reply_to"
        case backendID = "backend_id"
        case sessionID = "session_id"
        case operationID = "operation_id"
        case epoch, seq, type, payload
    }

    public init(
        v: Int = WireConstants.versionV5,
        kind: EnvelopeKind = .request,
        id: String = UUID().uuidString,
        replyTo: String? = nil,
        backendID: String? = nil,
        sessionID: String? = nil,
        operationID: String? = nil,
        epoch: String? = nil,
        seq: UInt64? = nil,
        type: String,
        payload: JSONValue? = nil
    ) {
        self.v = v
        self.kind = kind
        self.id = id
        self.replyTo = replyTo
        self.backendID = backendID
        self.sessionID = sessionID
        self.operationID = operationID
        self.epoch = epoch
        self.seq = seq
        self.type = type
        self.payload = payload
    }
}

/// Structured wire error payload when `Envelope.type == "error"`.
public struct WireErrorPayload: Codable, Equatable, Sendable, Error, LocalizedError {
    public let code: String
    public let message: String
    public let retryable: Bool?

    public var errorDescription: String? { message }
}

/// Explicit capabilities declared by a backend driver (`agent.v1`). Unknown flags stay false.
public struct BackendCapabilities: Codable, Equatable, Sendable {
    public let streaming: Bool
    public let steering: Bool
    public let cancel: Bool
    public let permissions: Bool
    public let models: Bool
    public let reasoningEffort: Bool
    public let plan: Bool
    public let swarm: Bool
    public let historyIndex: Bool
    public let sessionsManage: Bool
    public let checkpoints: Bool

    enum CodingKeys: String, CodingKey {
        case streaming, steering, cancel, permissions, models
        case reasoningEffort = "reasoning_effort"
        case plan, swarm
        case historyIndex = "history_index"
        case sessionsManage = "sessions_manage"
        case checkpoints
    }

    public static let none = BackendCapabilities(
        streaming: false, steering: false, cancel: false, permissions: false,
        models: false, reasoningEffort: false, plan: false, swarm: false,
        historyIndex: false, sessionsManage: false, checkpoints: false
    )

    public init(
        streaming: Bool, steering: Bool, cancel: Bool, permissions: Bool,
        models: Bool, reasoningEffort: Bool, plan: Bool, swarm: Bool,
        historyIndex: Bool, sessionsManage: Bool, checkpoints: Bool
    ) {
        self.streaming = streaming
        self.steering = steering
        self.cancel = cancel
        self.permissions = permissions
        self.models = models
        self.reasoningEffort = reasoningEffort
        self.plan = plan
        self.swarm = swarm
        self.historyIndex = historyIndex
        self.sessionsManage = sessionsManage
        self.checkpoints = checkpoints
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        streaming = (try? c.decode(Bool.self, forKey: .streaming)) ?? false
        steering = (try? c.decode(Bool.self, forKey: .steering)) ?? false
        cancel = (try? c.decode(Bool.self, forKey: .cancel)) ?? false
        permissions = (try? c.decode(Bool.self, forKey: .permissions)) ?? false
        models = (try? c.decode(Bool.self, forKey: .models)) ?? false
        reasoningEffort = (try? c.decode(Bool.self, forKey: .reasoningEffort)) ?? false
        plan = (try? c.decode(Bool.self, forKey: .plan)) ?? false
        swarm = (try? c.decode(Bool.self, forKey: .swarm)) ?? false
        historyIndex = (try? c.decode(Bool.self, forKey: .historyIndex)) ?? false
        sessionsManage = (try? c.decode(Bool.self, forKey: .sessionsManage)) ?? false
        checkpoints = (try? c.decode(Bool.self, forKey: .checkpoints)) ?? false
    }

    /// Lists capability names in board order for the backend inspector chip grid.
    public var inspectorFlags: [(name: String, supported: Bool)] {
        [
            ("steering", steering),
            ("cancel", cancel),
            ("permissions", permissions),
            ("models", models),
            ("effort", reasoningEffort),
            ("plan", plan),
            ("swarm", swarm),
            ("checkpoints", checkpoints),
        ]
    }
}

public struct BackendInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let version: String?
    public let agentProtocol: String?
    public let healthy: Bool
    public let capabilities: BackendCapabilities
    public let statusMessage: String?

    enum CodingKeys: String, CodingKey {
        case id, name, version, healthy, capabilities
        case agentProtocol = "agent_protocol"
        case statusMessage = "status_message"
    }
}

public struct HelloResponse: Codable, Equatable, Sendable {
    public let negotiatedVersion: Int
    public let serverID: String?
    public let name: String?
    public let adapterVersion: String?
    public let protocolVersion: Int?
    public let epoch: String?
    public let capabilities: [String]?
    public let backends: [BackendInfo]?

    enum CodingKeys: String, CodingKey {
        case negotiatedVersion = "negotiated_version"
        case serverID = "server_id"
        case name
        case adapterVersion = "adapter_version"
        case protocolVersion = "protocol_version"
        case epoch, capabilities, backends
    }
}

public struct SessionSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var backendID: String?
    public var title: String?
    public var status: String
    public var workingDir: String?
    public var updatedAtMs: Int64
    public var messageCount: Int?
    public var transcriptBytes: Int64?
    public var archived: Bool?
    public var parentSessionID: String?
    public var agentLabel: String?
    public var model: String?

    enum CodingKeys: String, CodingKey {
        case id, title, status, archived, model
        case backendID = "backend_id"
        case workingDir = "working_dir"
        case updatedAtMs = "updated_at_ms"
        case messageCount = "message_count"
        case transcriptBytes = "transcript_bytes"
        case parentSessionID = "parent_session_id"
        case agentLabel = "agent_label"
    }

    public var resolvedBackendID: String {
        if let b = backendID, !b.isEmpty { return b }
        if let idx = id.firstIndex(of: ":") { return String(id[..<idx]) }
        return "jcode"
    }

    public var displayTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t != id, !t.hasPrefix("session_") {
            return t
        }
        // Format raw session_seedling_1796301162481_0ffc63ce into "seedling" if no title was provided.
        if id.contains("session_") {
            let clean = id.split(separator: ":").last.map(String.init) ?? id
            let parts = clean.split(separator: "_")
            if parts.count >= 2 && parts[0] == "session" {
                return String(parts[1])
            }
        }
        return title ?? id
    }
}

public struct SessionsDeltaResponse: Codable, Equatable, Sendable {
    public let sessions: [SessionSummary]?
    public let removed: [String]?
    public let revision: UInt64
    public let full: Bool
}

public struct SessionsPageResponse: Codable, Equatable, Sendable {
    public let sessions: [SessionSummary]
    public let totalCount: Int
    public let hasMore: Bool
    public let nextCursor: String?
    public let revision: UInt64

    enum CodingKeys: String, CodingKey {
        case sessions, revision
        case totalCount = "total_count"
        case hasMore = "has_more"
        case nextCursor = "next_cursor"
    }
}

public struct HistoryItem: Codable, Equatable, Identifiable, Sendable {
    public let index: Int
    public let role: String
    public let content: String?
    public let reasoning: String?
    public let preview: String?
    public let byteLen: Int
    public let stub: Bool?
    public let toolCallID: String?
    public let toolName: String?
    public let toolInput: String?
    public let timestampMs: Int64?

    public var id: Int { index }

    enum CodingKeys: String, CodingKey {
        case index, role, content, reasoning, preview, stub
        case byteLen = "byte_len"
        case toolCallID = "tool_call_id"
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case timestampMs = "timestamp_ms"
    }

    public init(
        index: Int,
        role: String,
        content: String?,
        reasoning: String? = nil,
        preview: String? = nil,
        byteLen: Int,
        stub: Bool? = nil,
        toolCallID: String? = nil,
        toolName: String? = nil,
        toolInput: String? = nil,
        timestampMs: Int64? = nil
    ) {
        self.index = index
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.preview = preview
        self.byteLen = byteLen
        self.stub = stub
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.toolInput = toolInput
        self.timestampMs = timestampMs
    }
}

public struct HistoryPageResponse: Codable, Equatable, Sendable {
    public let sessionID: String
    public let items: [HistoryItem]
    public let totalCount: Int
    public let startIndex: Int
    public let endIndex: Int
    public let hasMore: Bool
    public let nextCursor: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case sessionID = "session_id"
        case totalCount = "total_count"
        case startIndex = "start_index"
        case endIndex = "end_index"
        case hasMore = "has_more"
        case nextCursor = "next_cursor"
    }
}

public struct ViewportResponse: Codable, Equatable, Sendable {
    public let sessionID: String
    public let totalCount: Int
    public let windowStart: Int
    public let windowEnd: Int
    public let items: [HistoryItem]

    enum CodingKeys: String, CodingKey {
        case items
        case sessionID = "session_id"
        case totalCount = "total_count"
        case windowStart = "window_start"
        case windowEnd = "window_end"
    }
}

public struct SessionEvent: Codable, Equatable, Sendable {
    public let kind: String
    public let sessionID: String
    public let turnID: String?
    public let operationID: String?
    public let text: String?
    public let callID: String?
    public let toolName: String?
    public let toolInput: String?
    public let toolOutput: String?
    public let error: String?
    public let status: String?
    public let title: String?
    public let requestID: String?
    public let description: String?
    public let raw: JSONValue?
    public let observedAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case kind, text, error, status, title, description, raw
        case sessionID = "session_id"
        case turnID = "turn_id"
        case operationID = "operation_id"
        case callID = "call_id"
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case toolOutput = "tool_output"
        case requestID = "request_id"
        case observedAtMs = "observed_at_ms"
    }
}

public struct JournalEntry: Codable, Equatable, Sendable {
    public let sessionID: String
    public let seq: UInt64
    public let epoch: String
    public let turnID: String?
    public let operationID: String?
    public let kind: String
    public let payload: SessionEvent
    public let observedAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case seq, epoch, kind, payload
        case sessionID = "session_id"
        case turnID = "turn_id"
        case operationID = "operation_id"
        case observedAtMs = "observed_at_ms"
    }
}

public struct ReplayResult: Codable, Equatable, Sendable {
    public let events: [JournalEntry]?
    public let floorSeq: UInt64
    public let latestSeq: UInt64
    public let gap: Bool
    public let hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case events, gap
        case floorSeq = "floor_seq"
        case latestSeq = "latest_seq"
        case hasMore = "has_more"
    }
}

public struct SubscribeResponse: Codable, Equatable, Sendable {
    public let sessionID: String
    public let epoch: String
    public let replay: ReplayResult

    enum CodingKeys: String, CodingKey {
        case epoch, replay
        case sessionID = "session_id"
    }
}

public struct TurnResult: Codable, Equatable, Sendable {
    public let turnID: String
    public let accepted: Bool
    public let status: String

    enum CodingKeys: String, CodingKey {
        case accepted, status
        case turnID = "turn_id"
    }
}

public struct ModelRoute: Codable, Equatable, Identifiable, Sendable {
    public let model: String
    public let provider: String
    public let apiMethod: String?
    public let available: Bool
    public let detail: String?
    public let efforts: [String]?

    public var id: String { "\(provider):\(model)" }

    enum CodingKeys: String, CodingKey {
        case model, provider, available, detail, efforts
        case apiMethod = "api_method"
    }
}

public struct ReadingPosition: Codable, Equatable, Sendable {
    public let sessionID: String
    public let messageIndex: Int
    public let scrollOffsetPx: Int?
    public let lastReadSeq: UInt64?
    public let updatedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case messageIndex = "message_index"
        case scrollOffsetPx = "scroll_offset_px"
        case lastReadSeq = "last_read_seq"
        case updatedAtMs = "updated_at_ms"
    }
}

public struct ReadingGetResponse: Codable, Equatable, Sendable {
    public let found: Bool
    public let position: ReadingPosition?
}

public struct PushPreferences: Codable, Equatable, Sendable {
    public var turns: Bool
    public var failures: Bool
    public var approvals: Bool

    public init(turns: Bool = true, failures: Bool = true, approvals: Bool = true) {
        self.turns = turns
        self.failures = failures
        self.approvals = approvals
    }
}
