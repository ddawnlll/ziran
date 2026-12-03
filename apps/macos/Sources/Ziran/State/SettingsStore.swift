// WHY: Persists user preferences, known servers, per-session scenes, and scoped drafts cleanly in UserDefaults.
// WHAT: SessionSortOrder, SidebarDestination, and SettingsStore.
// WHERE: State/SettingsStore.swift — owned by AppState and read by SettingsView / SidebarView.
// INVARIANTS: Every draft, scene override, and reading cursor is scoped by `serverID::sessionID`; zero sensitive tokens stored here.

import Foundation
import Observation

public enum SessionSortOrder: String, CaseIterable, Codable, Identifiable, Sendable {
    case recent
    case status
    case title

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .recent: return "Recent"
        case .status: return "State"
        case .title: return "Title"
        }
    }
}

public enum SidebarPlace: String, CaseIterable, Hashable, Sendable {
    case swarm
    case background
    case context
}

public enum ThreadSubView: String, CaseIterable, Identifiable, Sendable {
    case thread = "Thread"
    case plan = "Plan"
    case swarm = "Swarm"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class SettingsStore {
    private let defaults: UserDefaults
    private let prefix: String

    public var servers: [ServerEndpoint] {
        didSet { saveCodable(servers, key: "servers") }
    }
    public var activeServerID: String? {
        didSet { defaults.set(activeServerID, forKey: k("activeServerID")) }
    }
    public var appearance: AppearancePreference {
        didSet { defaults.set(appearance.rawValue, forKey: k("appearance")) }
    }
    public var defaultScene: SceneKind {
        didSet { defaults.set(defaultScene.rawValue, forKey: k("defaultScene")) }
    }
    public var defaultBackendID: String {
        didSet { defaults.set(defaultBackendID, forKey: k("defaultBackendID")) }
    }
    public var defaultModel: String? {
        didSet { defaults.set(defaultModel, forKey: k("defaultModel")) }
    }
    public var defaultProvider: String? {
        didSet { defaults.set(defaultProvider, forKey: k("defaultProvider")) }
    }
    public var defaultEffort: String? {
        didSet { defaults.set(defaultEffort, forKey: k("defaultEffort")) }
    }
    public var preferWebSocket: Bool {
        didSet { defaults.set(preferWebSocket, forKey: k("preferWebSocket")) }
    }
    public var sessionSort: SessionSortOrder {
        didSet { defaults.set(sessionSort.rawValue, forKey: k("sessionSort")) }
    }
    public var showArchived: Bool {
        didSet { defaults.set(showArchived, forKey: k("showArchived")) }
    }
    public var proseFontSize: Double {
        didSet {
            let clamped = Self.clampFontSize(proseFontSize)
            if proseFontSize != clamped { proseFontSize = clamped }
            defaults.set(clamped, forKey: k("proseFontSize"))
        }
    }
    public var isInspectorOpen: Bool {
        didSet { defaults.set(isInspectorOpen, forKey: k("isInspectorOpen")) }
    }
    public var isSidebarOpen: Bool {
        didSet { defaults.set(isSidebarOpen, forKey: k("isSidebarOpen")) }
    }
    public var pushPreferences: PushPreferences {
        didSet { saveCodable(pushPreferences, key: "pushPreferences") }
    }
    public var savedProjects: [String] {
        didSet { saveCodable(savedProjects, key: "savedProjects") }
    }
    private var sessionScenes: [String: SceneKind] {
        didSet { saveCodable(sessionScenes, key: "sessionScenes") }
    }
    private var drafts: [String: String] {
        didSet { saveCodable(drafts, key: "drafts") }
    }

    public init(defaults: UserDefaults = .standard, keyPrefix: String = "ziran.macos.") {
        self.defaults = defaults
        self.prefix = keyPrefix

        self.servers = Self.loadCodable([ServerEndpoint].self, defaults: defaults, key: keyPrefix + "servers") ?? []
        self.activeServerID = defaults.string(forKey: keyPrefix + "activeServerID")
        self.appearance = AppearancePreference(rawValue: defaults.string(forKey: keyPrefix + "appearance") ?? "") ?? .system
        self.defaultScene = SceneKind(rawValue: defaults.string(forKey: keyPrefix + "defaultScene") ?? "") ?? .peaks
        self.defaultBackendID = defaults.string(forKey: keyPrefix + "defaultBackendID") ?? "jcode"
        self.defaultModel = defaults.string(forKey: keyPrefix + "defaultModel")
        self.defaultProvider = defaults.string(forKey: keyPrefix + "defaultProvider")
        self.defaultEffort = defaults.string(forKey: keyPrefix + "defaultEffort")
        self.preferWebSocket = defaults.bool(forKey: keyPrefix + "preferWebSocket")
        self.sessionSort = SessionSortOrder(rawValue: defaults.string(forKey: keyPrefix + "sessionSort") ?? "") ?? .recent
        self.showArchived = defaults.bool(forKey: keyPrefix + "showArchived")
        let storedFontSize = defaults.object(forKey: keyPrefix + "proseFontSize") as? Double ?? Double(ZiranFont.conversationSize)
        self.proseFontSize = Self.clampFontSize(storedFontSize)
        self.isInspectorOpen = defaults.object(forKey: keyPrefix + "isInspectorOpen") as? Bool ?? false
        self.isSidebarOpen = defaults.object(forKey: keyPrefix + "isSidebarOpen") as? Bool ?? true
        self.pushPreferences = Self.loadCodable(PushPreferences.self, defaults: defaults, key: keyPrefix + "pushPreferences") ?? PushPreferences()
        self.savedProjects = Self.loadCodable([String].self, defaults: defaults, key: keyPrefix + "savedProjects") ?? []
        self.sessionScenes = Self.loadCodable([String: SceneKind].self, defaults: defaults, key: keyPrefix + "sessionScenes") ?? [:]
        self.drafts = Self.loadCodable([String: String].self, defaults: defaults, key: keyPrefix + "drafts") ?? [:]
    }

    public static func clampFontSize(_ size: Double) -> Double {
        min(20.0, max(13.0, size))
    }

    private func k(_ name: String) -> String { prefix + name }

    private func scopeKey(serverID: String?, sessionID: String) -> String {
        "\(serverID ?? "none")::\(sessionID)"
    }

    /// Returns the scene assigned to a thread, preserving the scene it began with.
    public func scene(for sessionID: String, serverID: String?) -> SceneKind {
        let key = scopeKey(serverID: serverID, sessionID: sessionID)
        if let saved = sessionScenes[key] {
            return saved
        }
        return SceneKind.defaultForSession(sessionID)
    }

    public func setScene(_ scene: SceneKind, for sessionID: String, serverID: String?) {
        sessionScenes[scopeKey(serverID: serverID, sessionID: sessionID)] = scene
    }

    public func draft(for sessionID: String, serverID: String?) -> String {
        drafts[scopeKey(serverID: serverID, sessionID: sessionID)] ?? ""
    }

    public func setDraft(_ text: String, for sessionID: String, serverID: String?) {
        let key = scopeKey(serverID: serverID, sessionID: sessionID)
        if text.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = text
        }
    }

    public func upsertServer(_ server: ServerEndpoint) {
        if let idx = servers.firstIndex(where: { $0.id == server.id || ($0.host == server.host && $0.httpPort == server.httpPort) }) {
            servers[idx] = server
            activeServerID = server.id
        } else {
            servers.append(server)
            activeServerID = server.id
        }
    }

    public func removeServer(id: String) {
        servers.removeAll { $0.id == id }
        if activeServerID == id {
            activeServerID = servers.first?.id
        }
    }

    /// Saves a project directory path for quick selection in the new-thread picker.
    public func addSavedProject(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = trimmed.count > 1 && trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        savedProjects.removeAll { $0 == normalized }
        savedProjects.insert(normalized, at: 0)
    }

    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder.ziranWire.encode(value) {
            defaults.set(data, forKey: k(key))
        }
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder.ziranWire.decode(T.self, from: data)
    }
}
