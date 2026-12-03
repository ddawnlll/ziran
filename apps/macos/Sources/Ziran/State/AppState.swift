// WHY: Single source of truth for connections, backends/capabilities, sessions, live threads, pending sends, and notifications.
// WHAT: AppState (@MainActor @Observable) coordinating AdapterClient, SettingsStore, CredentialStore, and UNUserNotificationCenter.
// WHERE: State/AppState.swift — injected into the SwiftUI environment at App entry and driven by unit/live tests.
// INVARIANTS: Disconnect/navigation never cancels; pending sends track explicit states and never auto-resend; unknown capabilities stay false.

import AppKit
import Foundation
import Observation
import UserNotifications

/// Main observable state coordinating Wire v5 transport, threads, capabilities, and settings.
@MainActor
@Observable
public final class AppState {
    public let settings: SettingsStore
    public let credentials: CredentialStore
    public let client: AdapterClient

    // Navigation & layout
    public var selectedSessionID: String?
    public var selectedPlace: SidebarPlace?
    public var threadSubView: ThreadSubView = .thread
    public var showStartSheet: Bool = false
    public var showGoToPalette: Bool = false
    public var showNewThreadSheet: Bool = false
    public var showBrushPopover: Bool = false
    public var newThreadProject: String?
    /// Top visible message index per session when the user left it scrolled up; absent means "follow the bottom".
    public var savedScrollIndex: [String: Int] = [:]
    public var searchQuery: String = ""

    // Connection & backends
    public var connectionStatus: ConnectionStatus = .disconnected
    public var serverName: String = "not connected"
    public var adapterVersion: String = ""
    public var serverEpoch: String = ""
    public var backends: [BackendInfo] = []
    public var localAdapterProbe: (endpoint: ServerEndpoint, health: HealthProbeResult)?
    public var localLaunchStatus: String?
    public var lastConnectionError: String?

    // Sessions & Threads
    public var sessions: [SessionSummary] = []
    public var sessionsRevision: UInt64 = 0
    public var sessionsTotalCount: Int = 0
    public var sessionsHasMore: Bool = false
    public var sessionsNextCursor: String = ""
    public var threads: [String: ThreadRecord] = [:]
    public var modelsByBackend: [String: [ModelRoute]] = [:]

    // Scroll target request (honoured only when user explicitly clicks "go there")
    public var pendingScrollTarget: (sessionID: String, index: Int)?

    private var reconnectTask: Task<Void, Never>?
    private var readingSetDebounceTask: Task<Void, Never>?
    private var reconnectAttempt: Int = 0
    private var intentionallyDisconnected: Bool = false
    private var didBootstrap: Bool = false
    private var connectedServerID: String?
    private let notificationsAllowed: Bool

    /// Test-configurable base reconnect backoff in seconds (default 1.0s).
    public var reconnectBaseDelaySeconds: Double = 1.0

    public init(
        settings: SettingsStore? = nil,
        credentials: CredentialStore = CredentialStore(),
        client: AdapterClient = AdapterClient()
    ) {
        self.settings = settings ?? SettingsStore()
        self.credentials = credentials
        self.client = client
        self.notificationsAllowed = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"

        wireClientCallbacks()
    }

    /// Binds transport event and disconnect callbacks back onto the MainActor state.
    private func wireClientCallbacks() {
        client.onEvent = { [weak self] env in
            Task { @MainActor [weak self] in
                self?.handleIncomingEnvelope(env)
            }
        }
        client.onDisconnect = { [weak self] err in
            Task { @MainActor [weak self] in
                self?.handleTransportDisconnect(err)
            }
        }
    }

    // MARK: - Startup & Pairing

    /// Probes localhost:7644 and reconnects to the active saved server once per app lifecycle.
    public func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        if notificationsAllowed {
            await requestNotificationPermissions()
        }
        await probeLocalAdapter()
        if let activeID = settings.activeServerID,
           let ep = settings.servers.first(where: { $0.id == activeID }),
           let token = credentials.loadToken(forServerID: ep.id) {
            await connect(to: ep, token: token)
        } else {
            showStartSheet = true
        }
    }

    /// True when the active saved server currently has a stored bearer token.
    public var hasStoredTokenForActiveServer: Bool {
        guard let ep = activeServer else { return false }
        return credentials.loadToken(forServerID: ep.id) != nil
    }

    /// Selects a sidebar place, toggling it off when clicked again so unpaired or empty workspaces never dead-end.
    public func toggleSidebarPlace(_ place: SidebarPlace) {
        if selectedPlace == place {
            selectedPlace = nil
            return
        }
        if place == .swarm, let sid = selectedSessionID, capabilities(forSessionID: sid).swarm {
            selectedPlace = nil
            threadSubView = .swarm
            return
        }
        selectedPlace = place
    }

    /// Probes `http://localhost:7644/health` to surface a local adapter without requiring a code entry if open.
    public func probeLocalAdapter() async {
        let local = ServerEndpoint(id: "local-default", name: "localhost", host: "localhost", httpPort: 7644, quicPort: 7645, useTLS: false, isLocal: true)
        if let health = await PairingClient.probeHealth(endpoint: local) {
            localAdapterProbe = (local, health)
        } else {
            localAdapterProbe = nil
        }
    }

    /// Pairs with an adapter using a code (defaulting to local auto-code only if user chooses "use it") and connects.
    public func pairAndConnect(endpoint: ServerEndpoint, code: String) async throws {
        let hostName = Host.current().localizedName ?? "Ziran Mac"
        let res = try await PairingClient.pair(endpoint: endpoint, code: code, deviceName: hostName)
        var stored = endpoint
        if let sid = res.serverID, !sid.isEmpty {
            stored.id = sid
        }
        credentials.saveToken(res.token, forServerID: stored.id)
        settings.upsertServer(stored)
        showStartSheet = false
        await connect(to: stored, token: res.token)
    }

    /// Connects to a paired local adapter, or finds/starts `ziran-adapter-v5` when `autoStart` is true and pairs automatically.
    @discardableResult
    public func connectLocalAdapter(
        codeOverride: String? = nil,
        httpPort: Int = 7644,
        quicPort: Int = 7645,
        autoStart: Bool = true,
        dataDir: URL? = nil
    ) async throws -> Process? {
        defer { localLaunchStatus = nil }
        let local = ServerEndpoint(id: "local-default", name: "localhost", host: "localhost", httpPort: httpPort, quicPort: quicPort, useTLS: false, isLocal: true)
        let code = codeOverride ?? "ziran-pair"
        var launchedProcess: Process?

        var health = await PairingClient.probeHealth(endpoint: local)
        if health == nil {
            guard autoStart else {
                throw NSError(
                    domain: "ZiranLocalPairing",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "No local adapter listening on \(local.displayAddress). Start ziran-adapter-v5 and try again."]
                )
            }
            localLaunchStatus = "Starting local adapter…"
            let hostName = Host.current().localizedName ?? "localhost"
            launchedProcess = try await LocalAdapterLauncher.startAndWait(
                httpPort: httpPort,
                quicPort: quicPort,
                pairCode: code,
                serverName: hostName,
                dataDir: dataDir,
                onStatus: { [weak self] msg in
                    Task { @MainActor [weak self] in
                        self?.localLaunchStatus = msg
                    }
                }
            )
            health = await PairingClient.probeHealth(endpoint: local)
        }
        if let health, httpPort == 7644 {
            localAdapterProbe = (local, health)
        }

        localLaunchStatus = "Pairing locally…"
        if let existing = settings.servers.first(where: { ($0.host == local.host || $0.host == "127.0.0.1") && $0.httpPort == local.httpPort }),
           let tok = credentials.loadToken(forServerID: existing.id) {
            await connect(to: existing, token: tok)
            if connectionStatus.isConnected {
                showStartSheet = false
                return launchedProcess
            }
        }
        try await pairAndConnect(endpoint: local, code: code)
        if !connectionStatus.isConnected, let err = lastConnectionError {
            throw PairingError.network(err)
        }
        return launchedProcess
    }

    /// Connects to `endpoint` with `token`, negotiates capabilities, and fetches the initial session page.
    public func connect(to endpoint: ServerEndpoint, token: String, isAutoReconnect: Bool = false) async {
        intentionallyDisconnected = false
        reconnectTask?.cancel()
        if !isAutoReconnect {
            connectionStatus = .connecting
        }
        lastConnectionError = nil

        if let prevID = connectedServerID, prevID != endpoint.id {
            resetWorkspaceState()
        }

        do {
            let (hello, kind) = try await client.connect(
                endpoint: endpoint,
                token: token,
                preferWebSocket: settings.preferWebSocket
            )
            reconnectAttempt = 0
            connectedServerID = endpoint.id
            connectionStatus = .connected(kind)
            serverName = hello.name ?? endpoint.name
            adapterVersion = hello.adapterVersion ?? ""
            serverEpoch = hello.epoch ?? ""
            backends = hello.backends ?? []

            if !backends.contains(where: { $0.id == settings.defaultBackendID }), let first = backends.first {
                settings.defaultBackendID = first.id
            }
            try? await client.setPushPreferences(settings.pushPreferences)
            await refreshSessions(initial: true)
            await loadAllModels()

            if let sel = selectedSessionID {
                await openSession(sel)
            } else if let first = visibleSessions.first {
                await openSession(first.id)
            }
        } catch {
            lastConnectionError = error.localizedDescription
            if isAutoReconnect && !intentionallyDisconnected {
                connectionStatus = .reconnecting(error.localizedDescription)
                scheduleReconnect()
            } else {
                connectionStatus = .error(error.localizedDescription)
            }
        }
    }

    /// Reconnects to the currently active paired server using stored credentials, or opens pairing if none exist.
    public func reconnectActiveServer() async {
        guard let ep = activeServer,
              let token = credentials.loadToken(forServerID: ep.id) else {
            showStartSheet = true
            return
        }
        await connect(to: ep, token: token)
    }

    /// Forgets a server, deleting its token and disconnecting cleanly if it is currently active.
    public func forgetServer(id: String) {
        let wasActive = (id == settings.activeServerID || id == connectedServerID)
        credentials.deleteToken(forServerID: id)
        settings.removeServer(id: id)
        if wasActive {
            disconnect()
            connectedServerID = nil
            resetWorkspaceState()
            serverName = "not connected"
            backends = []
        }
    }

    /// Clears in-memory sessions and threads when switching or forgetting servers.
    private func resetWorkspaceState() {
        sessions = []
        sessionsRevision = 0
        sessionsTotalCount = 0
        sessionsHasMore = false
        sessionsNextCursor = ""
        threads = [:]
        modelsByBackend = [:]
        selectedSessionID = nil
        selectedPlace = nil
    }

    /// Disconnects cleanly without sending `operations.cancel` for any running turn.
    public func disconnect() {
        intentionallyDisconnected = true
        reconnectTask?.cancel()
        client.disconnect()
        connectionStatus = .disconnected
    }

    /// Marks any in-flight `.sending` operations as `.deliveryUnconfirmed` (never auto-resends) and schedules reconnect.
    private func handleTransportDisconnect(_ error: Error?) {
        guard !intentionallyDisconnected else { return }
        let reason = error?.localizedDescription ?? "connection lost"
        connectionStatus = .reconnecting(reason)

        // Any send whose wire response never arrived becomes Delivery Unconfirmed — never auto-resend.
        for sid in threads.keys {
            guard var thread = threads[sid] else { continue }
            var changed = false
            for idx in thread.pendingSends.indices {
                if thread.pendingSends[idx].state == .sending {
                    thread.pendingSends[idx].state = .deliveryUnconfirmed("connection dropped before confirmation")
                    changed = true
                }
            }
            if changed {
                threads[sid] = thread
            }
        }

        scheduleReconnect()
    }

    /// Schedules an exponential-backoff auto-reconnect until connected or intentionally disconnected.
    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectAttempt += 1
        let delay = min(15.0, reconnectBaseDelaySeconds * pow(1.6, Double(min(reconnectAttempt - 1, 6))))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.intentionallyDisconnected else { return }
            guard let activeID = self.settings.activeServerID,
                  let ep = self.settings.servers.first(where: { $0.id == activeID }),
                  let token = self.credentials.loadToken(forServerID: ep.id) else {
                return
            }
            await self.connect(to: ep, token: token, isAutoReconnect: true)
        }
    }

    // MARK: - Capabilities

    /// Returns declared capabilities for `backendID`, or `.none` when unknown.
    public func capabilities(for backendID: String) -> BackendCapabilities {
        backends.first(where: { $0.id == backendID })?.capabilities ?? .none
    }

    public func capabilities(forSessionID sessionID: String) -> BackendCapabilities {
        let bID = threads[sessionID]?.session.resolvedBackendID
            ?? sessions.first(where: { $0.id == sessionID })?.resolvedBackendID
            ?? settings.defaultBackendID
        return capabilities(for: bID)
    }

    public var currentBackendCapabilities: BackendCapabilities {
        guard let sid = selectedSessionID else {
            return capabilities(for: settings.defaultBackendID)
        }
        return capabilities(forSessionID: sid)
    }

    // MARK: - Sessions (List, Page, Delta, Create, Rename, Archive, Search, Sort)

    public var activeServer: ServerEndpoint? {
        settings.servers.first(where: { $0.id == settings.activeServerID })
    }

    public var visibleSessions: [SessionSummary] {
        let filtered = sessions.filter { s in
            if !settings.showArchived && (s.archived ?? false) {
                return false
            }
            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let q = searchQuery.lowercased()
                let title = (s.title ?? s.id).lowercased()
                let dir = (s.workingDir ?? "").lowercased()
                let backend = s.resolvedBackendID.lowercased()
                return title.contains(q) || dir.contains(q) || backend.contains(q)
            }
            return true
        }
        return sortSessions(filtered)
    }

    /// Groups visible sessions by project (`working_dir`), most recently active project first; threads without one go last.
    public var groupedSessions: [(group: String, items: [SessionSummary])] {
        var buckets: [String: [SessionSummary]] = [:]
        for s in visibleSessions { buckets[s.workingDir ?? "", default: []].append(s) }
        let latest = buckets.mapValues { $0.map(\.updatedAtMs).max() ?? 0 }
        return buckets.keys
            .sorted { a, b in
                if a.isEmpty != b.isEmpty { return b.isEmpty }
                return latest[a]! != latest[b]! ? latest[a]! > latest[b]! : a < b
            }
            .map { ($0, buckets[$0]!) }
    }

    /// Distinct project directories across loaded sessions (most recently active first) plus saved projects.
    public var knownProjects: [String] {
        var latest: [String: Int64] = [:]
        for s in sessions {
            guard let dir = s.workingDir, !dir.isEmpty else { continue }
            latest[dir] = max(latest[dir] ?? 0, s.updatedAtMs)
        }
        var ordered = latest.keys.sorted { latest[$0]! != latest[$1]! ? latest[$0]! > latest[$1]! : $0 < $1 }
        for saved in settings.savedProjects where !saved.isEmpty && latest[saved] == nil {
            ordered.append(saved)
        }
        return ordered
    }

    /// Short display name for a project directory ("" means no project).
    public nonisolated static func projectName(_ dir: String) -> String {
        dir.isEmpty ? "no project" : URL(fileURLWithPath: dir).lastPathComponent
    }

    /// Opens the new-thread project picker, highlighting `project` if provided.
    public func beginNewThread(project: String? = nil) {
        let current = selectedSessionID.flatMap { id in sessions.first { $0.id == id }?.workingDir }
        newThreadProject = project ?? current ?? knownProjects.first
        showNewThreadSheet = true
    }

    /// Persists a user-chosen project folder so it stays available in the new-thread picker.
    public func addProject(_ path: String) {
        settings.addSavedProject(path)
    }

    /// Immediately dismisses the project picker and creates + opens a new thread for `project` (nil = personal chat).
    public func startNewThread(project: String?, backendID: String? = nil) async {
        let trimmed = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        let workingDir = (trimmed?.isEmpty == false) ? trimmed : nil
        if let workingDir {
            settings.addSavedProject(workingDir)
        }
        let chosenBackend = backendID
            ?? (backends.contains(where: { $0.id == settings.defaultBackendID }) ? settings.defaultBackendID : (backends.first?.id ?? settings.defaultBackendID))
        showNewThreadSheet = false
        await createSession(
            backendID: chosenBackend,
            title: nil,
            workingDir: workingDir,
            model: settings.defaultModel
        )
    }

    public func visualState(for session: SessionSummary) -> ThreadVisualState {
        if let tr = threads[session.id] {
            return tr.visualState
        }
        switch session.status {
        case "waiting": return .waitingForYou
        case "working": return .working
        case "done": return .finished
        default: return .resting
        }
    }

    private func sortSessions(_ list: [SessionSummary]) -> [SessionSummary] {
        switch settings.sessionSort {
        case .recent:
            return list.sorted { $0.updatedAtMs > $1.updatedAtMs }
        case .title:
            return list.sorted { ($0.title ?? $0.id).localizedCaseInsensitiveCompare($1.title ?? $1.id) == .orderedAscending }
        case .status:
            func rank(_ s: SessionSummary) -> Int {
                switch visualState(for: s) {
                case .waitingForYou: return 0
                case .working: return 1
                case .finished: return 2
                case .resting: return 3
                }
            }
            return list.sorted {
                let r0 = rank($0), r1 = rank($1)
                if r0 != r1 { return r0 < r1 }
                return $0.updatedAtMs > $1.updatedAtMs
            }
        }
    }

    /// Fetches paginated sessions (`sessions.page`) or incremental delta (`sessions.delta`).
    public func refreshSessions(initial: Bool = false) async {
        guard connectionStatus.isConnected else { return }
        do {
            if initial || sessionsRevision == 0 {
                let page = try await client.sessionsPage(cursor: "", limit: 60)
                sessions = page.sessions
                sessionsRevision = page.revision
                sessionsTotalCount = page.totalCount
                sessionsHasMore = page.hasMore
                sessionsNextCursor = page.nextCursor ?? ""
                syncThreadStubsFromSessions()
            } else {
                let delta = try await client.sessionsDelta(sinceRevision: sessionsRevision)
                applySessionsDelta(delta)
            }
        } catch {
            lastConnectionError = error.localizedDescription
        }
    }

    public func loadMoreSessionsPage() async {
        guard connectionStatus.isConnected, sessionsHasMore, !sessionsNextCursor.isEmpty else { return }
        do {
            let page = try await client.sessionsPage(cursor: sessionsNextCursor, limit: 60)
            for s in page.sessions where !sessions.contains(where: { $0.id == s.id }) {
                sessions.append(s)
            }
            sessionsHasMore = page.hasMore
            sessionsNextCursor = page.nextCursor ?? ""
            sessionsRevision = page.revision
            syncThreadStubsFromSessions()
        } catch {
            lastConnectionError = error.localizedDescription
        }
    }

    private func applySessionsDelta(_ delta: SessionsDeltaResponse) {
        if delta.full {
            sessions = delta.sessions ?? []
        } else {
            if let removed = delta.removed, !removed.isEmpty {
                let dropSet = Set(removed)
                sessions.removeAll { dropSet.contains($0.id) }
            }
            for updated in (delta.sessions ?? []) {
                if let idx = sessions.firstIndex(where: { $0.id == updated.id }) {
                    sessions[idx] = updated
                } else {
                    sessions.insert(updated, at: 0)
                }
            }
        }
        sessionsRevision = delta.revision
        syncThreadStubsFromSessions()
    }

    private func syncThreadStubsFromSessions() {
        for s in sessions {
            if var tr = threads[s.id] {
                tr.session = s
                threads[s.id] = tr
            } else {
                threads[s.id] = ThreadRecord(session: s)
            }
        }
    }

    public func createSession(backendID: String, title: String?, workingDir: String?, model: String? = nil) async {
        lastConnectionError = nil
        do {
            let (sess, rev) = try await client.createSession(
                backendID: backendID,
                title: title,
                workingDir: workingDir,
                model: model
            )
            sessionsRevision = max(sessionsRevision, rev)
            sessions.insert(sess, at: 0)
            threads[sess.id] = ThreadRecord(session: sess)
            settings.setScene(settings.defaultScene, for: sess.id, serverID: settings.activeServerID)
            selectedPlace = nil
            await openSession(sess.id)
        } catch {
            lastConnectionError = error.localizedDescription
        }
    }

    public func renameSession(sessionID: String, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await client.renameSession(sessionID: sessionID, title: trimmed)
            if let idx = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[idx].title = trimmed
            }
            if var tr = threads[sessionID] {
                tr.session.title = trimmed
                threads[sessionID] = tr
            }
        } catch {
            lastConnectionError = error.localizedDescription
        }
    }

    public func setArchived(sessionID: String, archived: Bool) async {
        do {
            try await client.setSessionArchived(sessionID: sessionID, archived: archived)
            if let idx = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[idx].archived = archived
            }
            if var tr = threads[sessionID] {
                tr.session.archived = archived
                threads[sessionID] = tr
            }
        } catch {
            lastConnectionError = error.localizedDescription
        }
    }

    // MARK: - Open Thread, Viewport, Replay & Reading Position

    /// Opens a thread without cancelling any other thread, preserving capability gating and replay integrity.
    public func openSession(_ sessionID: String) async {
        selectedPlace = nil
        selectedSessionID = sessionID

        let caps = capabilities(forSessionID: sessionID)
        if threadSubView == .plan && !caps.plan { threadSubView = .thread }
        if threadSubView == .swarm && !caps.swarm { threadSubView = .thread }

        if threads[sessionID] == nil, let sess = sessions.first(where: { $0.id == sessionID }) {
            threads[sessionID] = ThreadRecord(session: sess)
        }

        guard connectionStatus.isConnected else { return }

        let knownSeq = threads[sessionID]?.lastSeq ?? 0
        let previousEpoch = threads[sessionID]?.epoch
        do {
            let sub = try await client.subscribe(sessionID: sessionID, afterSeq: knownSeq, limit: 400)
            var record = threads[sessionID] ?? ThreadRecord(session: SessionSummary(id: sessionID, status: "idle", updatedAtMs: 0))
            let epochChanged = previousEpoch != nil && previousEpoch != sub.epoch
            record.epoch = sub.epoch

            if sub.replay.gap || epochChanged {
                // Gap or server epoch reset: discard stale local live state and reconcile authoritatively.
                record.hasGap = true
                record.lastSeq = sub.replay.latestSeq
                record.liveAssistantText = ""
                record.liveReasoningText = ""
                record.reasoningStartedAt = nil
                record.liveTools = []
                record.pendingPermissions = []
                threads[sessionID] = record
                await fetchHistoryTail(sessionID: sessionID, replaceExisting: true)
            } else {
                threads[sessionID] = record
                if let events = sub.replay.events, !events.isEmpty {
                    for entry in events {
                        applySessionEvent(entry.payload, seq: entry.seq, isReplay: true)
                    }
                }
                var hasMore = sub.replay.hasMore
                var pagesRemaining = 6
                while hasMore && pagesRemaining > 0 {
                    pagesRemaining -= 1
                    let cursor = threads[sessionID]?.lastSeq ?? sub.replay.latestSeq
                    let more = try await client.replay(sessionID: sessionID, afterSeq: cursor, limit: 400)
                    if more.gap {
                        if var gapRec = threads[sessionID] {
                            gapRec.hasGap = true
                            gapRec.lastSeq = more.latestSeq
                            threads[sessionID] = gapRec
                        }
                        await fetchHistoryTail(sessionID: sessionID, replaceExisting: true)
                        hasMore = false
                        break
                    }
                    for entry in (more.events ?? []) {
                        applySessionEvent(entry.payload, seq: entry.seq, isReplay: true)
                    }
                    hasMore = more.hasMore && !(more.events ?? []).isEmpty
                }
                if hasMore {
                    if var gapRec = threads[sessionID] {
                        gapRec.hasGap = true
                        threads[sessionID] = gapRec
                    }
                    await fetchHistoryTail(sessionID: sessionID, replaceExisting: true)
                }
                if var updated = threads[sessionID] {
                    updated.lastSeq = max(updated.lastSeq, sub.replay.latestSeq)
                    threads[sessionID] = updated
                }
                if threads[sessionID]?.itemsByIndex.isEmpty ?? true {
                    await fetchHistoryTail(sessionID: sessionID, replaceExisting: false)
                }
            }
            if var updated = threads[sessionID] {
                updated.isAuthoritative = true
                threads[sessionID] = updated
            }
        } catch {
            if var tr = threads[sessionID] {
                tr.lastError = error.localizedDescription
                threads[sessionID] = tr
            }
        }

        // Load remote reading position and offer jump banner (never auto-scroll).
        if let reading = try? await client.getReadingPosition(sessionID: sessionID),
           reading.found,
           let pos = reading.position,
           pos.messageIndex >= 0 {
            if var tr = threads[sessionID] {
                tr.readingBanner = pos
                threads[sessionID] = tr
            }
        }
    }

    /// Loads the latest tail of history using `history.page`, optionally replacing stale items and recomputing touched files.
    public func fetchHistoryTail(sessionID: String, limit: Int = 60, replaceExisting: Bool = false) async {
        do {
            let page = try await client.historyPage(sessionID: sessionID, beforeIndex: 0, afterIndex: nil, limit: limit)
            var tr = threads[sessionID] ?? ThreadRecord(session: SessionSummary(id: sessionID, status: "idle", updatedAtMs: 0))
            if replaceExisting {
                tr.itemsByIndex.removeAll()
                tr.filesTouched.removeAll()
                tr.toolsByCallID.removeAll()
                tr.reasoningByIndex.removeAll()
            } else {
                for key in tr.itemsByIndex.keys where key >= page.totalCount {
                    tr.itemsByIndex.removeValue(forKey: key)
                }
            }
            tr.totalMessageCount = page.totalCount
            for item in page.items {
                let isNew = tr.itemsByIndex[item.index] == nil
                tr.itemsByIndex[item.index] = item
                if let r = item.reasoning, !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   tr.reasoningByIndex[item.index] == nil {
                    tr.reasoningByIndex[item.index] = CompletedReasoning(text: r, durationSeconds: 1)
                }
                if replaceExisting || isNew {
                    ingestHistoryToolInfo(item, into: &tr)
                }
            }
            tr.hasGap = false
            tr.isAuthoritative = true
            threads[sessionID] = tr
        } catch {
            if var tr = threads[sessionID] {
                tr.lastError = error.localizedDescription
                threads[sessionID] = tr
            }
        }
    }

    /// Fetches a specific viewport window via `history.viewport` (overscan included) to resolve stubs lazily.
    public func loadViewport(sessionID: String, startIndex: Int, endIndex: Int) async {
        guard connectionStatus.isConnected else { return }
        do {
            let vp = try await client.historyViewport(sessionID: sessionID, startIndex: startIndex, endIndex: endIndex, overscan: 10, previewChars: 120)
            guard var tr = threads[sessionID] else { return }
            tr.totalMessageCount = vp.totalCount
            for item in vp.items {
                if !(item.stub ?? false) || tr.itemsByIndex[item.index] == nil {
                    tr.itemsByIndex[item.index] = item
                    if let r = item.reasoning, !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       tr.reasoningByIndex[item.index] == nil {
                        tr.reasoningByIndex[item.index] = CompletedReasoning(text: r, durationSeconds: 1)
                    }
                    if !(item.stub ?? false) {
                        ingestHistoryToolInfo(item, into: &tr)
                    }
                }
            }
            threads[sessionID] = tr
        } catch {
            // Non-fatal: stubs remain visible until scrolled again.
        }
    }

    public func jumpToReadingPosition(sessionID: String) {
        guard let pos = threads[sessionID]?.readingBanner else { return }
        pendingScrollTarget = (sessionID, pos.messageIndex)
        Task {
            await loadViewport(sessionID: sessionID, startIndex: max(0, pos.messageIndex - 10), endIndex: pos.messageIndex + 15)
        }
        dismissReadingBanner(sessionID: sessionID)
    }

    public func dismissReadingBanner(sessionID: String) {
        threads[sessionID]?.readingBanner = nil
    }

    public func reportReadingPosition(sessionID: String, messageIndex: Int) {
        readingSetDebounceTask?.cancel()
        let lastSeq = threads[sessionID]?.lastSeq ?? 0
        readingSetDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self, self.connectionStatus.isConnected else { return }
            let pos = ReadingPosition(
                sessionID: sessionID,
                messageIndex: max(0, messageIndex),
                scrollOffsetPx: nil,
                lastReadSeq: lastSeq,
                updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            try? await self.client.setReadingPosition(pos)
        }
    }

    // MARK: - Send, Steer, Stop (Cancel), Permissions

    /// Dispatches a user prompt or mid-turn steering message with honest delivery state tracking.
    public func sendPrompt(sessionID: String, rawText: String) async {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let opID = "op-\(UUID().uuidString.prefix(12))"
        let caps = capabilities(forSessionID: sessionID)
        let activeTurn = threads[sessionID]?.activeTurnID
        let expectedTurnID = (activeTurn != nil && caps.steering) ? activeTurn : nil

        // Save draft -> sending state immediately.
        var tr = threads[sessionID] ?? ThreadRecord(session: SessionSummary(id: sessionID, status: "idle", updatedAtMs: 0))
        let pending = PendingMessage(
            id: opID,
            sessionID: sessionID,
            text: text,
            expectedTurnID: expectedTurnID,
            state: .sending
        )
        tr.pendingSends.append(pending)
        tr.lastError = nil
        threads[sessionID] = tr
        settings.setDraft("", for: sessionID, serverID: settings.activeServerID)

        guard connectionStatus.isConnected else {
            markPendingState(sessionID: sessionID, opID: opID, state: .deliveryUnconfirmed("offline"))
            return
        }

        do {
            let res = try await client.dispatchTurn(
                sessionID: sessionID,
                operationID: opID,
                text: text,
                expectedTurnID: expectedTurnID,
                model: tr.selectedModel ?? settings.defaultModel,
                effort: caps.reasoningEffort ? (tr.selectedEffort ?? settings.defaultEffort) : nil
            )
            if res.accepted {
                markPendingState(sessionID: sessionID, opID: opID, state: .sentToServer)
                if var updated = threads[sessionID] {
                    if updated.activeTurnID == nil {
                        updated.activeTurnID = res.turnID
                        updated.turnStartedAt = updated.turnStartedAt ?? Date()
                    }
                    threads[sessionID] = updated
                }
            } else {
                markPendingState(sessionID: sessionID, opID: opID, state: .deliveryUnconfirmed("not accepted (\(res.status))"))
            }
        } catch {
            // Never auto-resend: mark unconfirmed so the user decides.
            markPendingState(sessionID: sessionID, opID: opID, state: .deliveryUnconfirmed(error.localizedDescription))
        }
    }

    /// Explicitly cancels ONLY `sessionID` when the user invokes Stop or presses `⌘.`.
    public func stopTurn(sessionID: String) async {
        guard connectionStatus.isConnected else { return }
        guard capabilities(forSessionID: sessionID).cancel else { return }
        do {
            try await client.cancelTurn(sessionID: sessionID)
        } catch {
            threads[sessionID]?.lastError = error.localizedDescription
        }
    }

    /// Sends a permission decision (`allow_once`, `allow_session`, or `deny`) for a pending tool approval.
    public func respondPermission(sessionID: String, requestID: String, allow: Bool, alwaysInSession: Bool = false) async {
        let decision = allow ? (alwaysInSession ? "allow_session" : "allow_once") : "deny"
        await respondPermission(sessionID: sessionID, requestID: requestID, decision: decision)
    }

    /// Sends an explicit Wire v5 permission decision string for a pending tool approval.
    public func respondPermission(sessionID: String, requestID: String, decision: String) async {
        guard capabilities(forSessionID: sessionID).permissions else { return }
        if var tr = threads[sessionID],
           let idx = tr.pendingPermissions.firstIndex(where: { $0.requestID == requestID }) {
            tr.pendingPermissions[idx].isSubmitting = true
            threads[sessionID] = tr
        }
        do {
            try await client.respondPermission(sessionID: sessionID, requestID: requestID, decision: decision)
            threads[sessionID]?.pendingPermissions.removeAll { $0.requestID == requestID }
            if let idx = sessions.firstIndex(where: { $0.id == sessionID }),
               (threads[sessionID]?.pendingPermissions.isEmpty ?? true) {
                sessions[idx].status = threads[sessionID]?.activeTurnID != nil ? "working" : "idle"
            }
        } catch {
            if var tr = threads[sessionID],
               let idx = tr.pendingPermissions.firstIndex(where: { $0.requestID == requestID }) {
                tr.pendingPermissions[idx].isSubmitting = false
                tr.lastError = error.localizedDescription
                threads[sessionID] = tr
            }
        }
    }

    private func markPendingState(sessionID: String, opID: String, state: SendDeliveryState) {
        guard var tr = threads[sessionID],
              let idx = tr.pendingSends.firstIndex(where: { $0.id == opID }) else { return }
        tr.pendingSends[idx].state = state
        threads[sessionID] = tr
    }

    /// Manually retries an unconfirmed send ONLY when the user explicitly clicks Retry.
    public func retryUnconfirmedSend(sessionID: String, opID: String) async {
        guard var tr = threads[sessionID],
              let idx = tr.pendingSends.firstIndex(where: { $0.id == opID }) else { return }
        let msg = tr.pendingSends.remove(at: idx)
        threads[sessionID] = tr
        await sendPrompt(sessionID: sessionID, rawText: msg.text)
    }

    /// Moves an unconfirmed send back to the draft composer without sending it.
    public func editUnconfirmedSend(sessionID: String, opID: String) {
        guard var tr = threads[sessionID],
              let idx = tr.pendingSends.firstIndex(where: { $0.id == opID }) else { return }
        let msg = tr.pendingSends.remove(at: idx)
        threads[sessionID] = tr
        settings.setDraft(msg.text, for: sessionID, serverID: settings.activeServerID)
    }

    /// Switches to the next or previous visible thread (used by two-finger swipe and commands).
    public func selectRelativeThread(offset: Int) async {
        let list = visibleSessions
        guard !list.isEmpty else { return }
        guard let currentID = selectedSessionID,
              let curIdx = list.firstIndex(where: { $0.id == currentID }) else {
            await openSession(list[0].id)
            return
        }
        let target = max(0, min(list.count - 1, curIdx + offset))
        if target != curIdx {
            await openSession(list[target].id)
        }
    }

    // MARK: - Models & Effort

    public func loadAllModels() async {
        guard connectionStatus.isConnected else { return }
        for b in backends where b.capabilities.models {
            if let list = try? await client.listModels(backendID: b.id) {
                modelsByBackend[b.id] = list
            }
        }
    }

    public func setModel(sessionID: String, model: String, provider: String, effort: String? = nil) async {
        let caps = capabilities(forSessionID: sessionID)
        guard caps.models else { return }
        threads[sessionID]?.lastError = nil
        let appliedEffort = caps.reasoningEffort ? effort : nil
        do {
            try await client.setModel(sessionID: sessionID, model: model, provider: provider, effort: appliedEffort)
            if var tr = threads[sessionID] {
                tr.selectedModel = model
                tr.selectedProvider = provider
                tr.selectedEffort = appliedEffort
                tr.session.model = model
                threads[sessionID] = tr
            }
            if let idx = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[idx].model = model
            }
        } catch {
            threads[sessionID]?.lastError = error.localizedDescription
        }
    }

    // MARK: - Incoming Events

    private func handleIncomingEnvelope(_ env: Envelope) {
        switch env.type {
        case "sessions.delta":
            if let delta = try? env.payload?.decode(SessionsDeltaResponse.self) {
                applySessionsDelta(delta)
            }
        case "session.event":
            if let ev = try? env.payload?.decode(SessionEvent.self) {
                applySessionEvent(ev, seq: env.seq)
            }
        default:
            break
        }
    }

    /// Applies one live or replayed `SessionEvent` into `threads[sessionID]`, enforcing monotonic seq.
    public func applySessionEvent(_ ev: SessionEvent, seq: UInt64?, isReplay: Bool = false) {
        let sid = ev.sessionID
        var tr = threads[sid] ?? ThreadRecord(session: SessionSummary(id: sid, status: "working", updatedAtMs: ev.observedAtMs ?? 0))

        if let seq {
            if seq <= tr.lastSeq && tr.lastSeq > 0 {
                return
            }
            tr.lastSeq = seq
        }

        if let opID = ev.operationID,
           let pIdx = tr.pendingSends.firstIndex(where: { $0.id == opID }) {
            tr.pendingSends[pIdx].state = .accepted
        }

        switch ev.kind {
        case "turn_started":
            // Preserve partial streamed output if a mid-turn steer starts a fresh turn without turn_done.
            if !tr.liveAssistantText.isEmpty || !tr.liveTools.isEmpty || !tr.liveReasoningText.isEmpty {
                commitLiveTurnToHistory(&tr)
            }
            tr.activeTurnID = ev.turnID
            tr.activeOperationID = ev.operationID
            tr.turnStartedAt = Date()
            tr.reasoningStartedAt = nil
            tr.session.status = "working"
            tr.liveAssistantText = ""
            tr.liveReasoningText = ""
            tr.liveTools = []
            // Confirm matching pending send and move user prompt into live history view if needed.
            if let opID = ev.operationID {
                promotePendingSendToHistory(opID: opID, into: &tr)
            }

        case "reasoning_delta":
            if let t = ev.text {
                if tr.reasoningStartedAt == nil {
                    tr.reasoningStartedAt = Date()
                }
                tr.liveReasoningText += t
            }

        case "text_delta":
            if let t = ev.text { tr.liveAssistantText += t }

        case "tool_start":
            let cid = ev.callID ?? UUID().uuidString
            let name = ev.toolName ?? "tool"
            let parsed = ToolParser.parse(name: name, input: ev.toolInput ?? "", output: "")
            let entry = ToolCallEntry(
                id: cid,
                name: name,
                summary: parsed.summary,
                input: ev.toolInput ?? "",
                output: "",
                meta: parsed.meta,
                startedAt: Date(),
                isDone: false,
                presentation: parsed.presentation
            )
            tr.liveTools.append(entry)

        case "tool_done":
            let cid = ev.callID ?? ""
            let name = ev.toolName ?? "tool"
            let output = ev.toolOutput ?? ""
            let existingInput = tr.liveTools.first(where: { $0.id == cid })?.input ?? ev.toolInput ?? ""
            let parsed = ToolParser.parse(name: name, input: existingInput, output: output)
            let resolvedEntry: ToolCallEntry
            if let idx = tr.liveTools.firstIndex(where: { $0.id == cid }) {
                tr.liveTools[idx].output = output
                tr.liveTools[idx].summary = parsed.summary
                tr.liveTools[idx].meta = parsed.meta
                tr.liveTools[idx].isDone = true
                tr.liveTools[idx].finishedAt = Date()
                tr.liveTools[idx].presentation = parsed.presentation
                resolvedEntry = tr.liveTools[idx]
            } else {
                let entry = ToolCallEntry(
                    id: cid.isEmpty ? UUID().uuidString : cid,
                    name: name,
                    summary: parsed.summary,
                    input: existingInput,
                    output: output,
                    meta: parsed.meta,
                    startedAt: Date(),
                    finishedAt: Date(),
                    isDone: true,
                    presentation: parsed.presentation
                )
                tr.liveTools.append(entry)
                resolvedEntry = entry
            }
            tr.toolsByCallID[resolvedEntry.id] = resolvedEntry
            if let touch = parsed.fileTouch {
                upsertFileTouch(touch, into: &tr)
            }
            if let plan = ToolParser.parsePlanSteps(name: name, input: existingInput, output: output) {
                tr.planSteps = plan
            }

        case "permission_request":
            let reqID = ev.requestID ?? UUID().uuidString
            let prompt = PermissionPrompt(
                requestID: reqID,
                sessionID: sid,
                toolName: ev.toolName ?? "command",
                description: ev.description ?? ev.toolInput ?? "Approval required"
            )
            if !tr.pendingPermissions.contains(where: { $0.requestID == reqID }) {
                tr.pendingPermissions.append(prompt)
            }
            tr.session.status = "waiting"
            if !isReplay {
                postLocalNotification(
                    id: "perm-\(reqID)",
                    title: "\(tr.session.title ?? sid)",
                    body: "asks to run \(prompt.toolName): \(prompt.description)",
                    category: "PERMISSION_REQUEST",
                    userInfo: ["session_id": sid, "request_id": reqID]
                )
            }

        case "title_changed":
            if let t = ev.title, !t.isEmpty {
                tr.session.title = t
            }

        case "session_status":
            if let status = ev.status, !status.isEmpty {
                tr.session.status = status
            }

        case "turn_done":
            tr.activeTurnID = nil
            tr.activeOperationID = nil
            tr.turnStartedAt = nil
            tr.pendingPermissions.removeAll()
            tr.session.status = "done"
            commitLiveTurnToHistory(&tr)
            if !isReplay {
                postLocalNotification(
                    id: "done-\(sid)-\(ev.turnID ?? "")",
                    title: tr.session.title ?? sid,
                    body: "Finished turn",
                    category: "TURN_DONE",
                    userInfo: ["session_id": sid]
                )
            }

        case "turn_stopped":
            tr.activeTurnID = nil
            tr.activeOperationID = nil
            tr.turnStartedAt = nil
            tr.pendingPermissions.removeAll()
            tr.session.status = "idle"
            if let err = ev.error, !err.isEmpty {
                tr.lastError = err
            }
            commitLiveTurnToHistory(&tr)

        case "error":
            tr.activeTurnID = nil
            tr.activeOperationID = nil
            tr.turnStartedAt = nil
            tr.pendingPermissions.removeAll()
            tr.session.status = "error"
            tr.lastError = ev.error ?? "agent error"
            commitLiveTurnToHistory(&tr)
            if !isReplay {
                postLocalNotification(
                    id: "err-\(sid)",
                    title: tr.session.title ?? sid,
                    body: tr.lastError ?? "Turn error",
                    category: "TURN_ERROR",
                    userInfo: ["session_id": sid]
                )
            }

        default:
            break
        }

        threads[sid] = tr
        if let idx = sessions.firstIndex(where: { $0.id == sid }) {
            sessions[idx].status = tr.session.status
            if let title = tr.session.title { sessions[idx].title = title }
            sessions[idx].updatedAtMs = max(sessions[idx].updatedAtMs, ev.observedAtMs ?? Int64(Date().timeIntervalSince1970 * 1000))
        }
    }

    private func promotePendingSendToHistory(opID: String, into tr: inout ThreadRecord) {
        guard let idx = tr.pendingSends.firstIndex(where: { $0.id == opID }) else { return }
        let msg = tr.pendingSends.remove(at: idx)
        let nextIdx = max(tr.totalMessageCount, (tr.itemsByIndex.keys.max() ?? -1) + 1)
        tr.itemsByIndex[nextIdx] = HistoryItem(
            index: nextIdx,
            role: "user",
            content: msg.text,
            preview: nil,
            byteLen: msg.text.utf8.count,
            stub: false,
            toolCallID: nil,
            toolName: nil,
            timestampMs: Int64(msg.createdAt.timeIntervalSince1970 * 1000)
        )
        tr.totalMessageCount = max(tr.totalMessageCount, nextIdx + 1)
    }

    /// Moves completed live tools, reasoning, and assistant prose into indexed history items without losing rich tool state.
    private func commitLiveTurnToHistory(_ tr: inout ThreadRecord) {
        let reasoningText = tr.liveReasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoningDuration = max(1, Int((tr.reasoningStartedAt.map { Date().timeIntervalSince($0) } ?? 1).rounded()))
        var reasoningAnchorIndex: Int?

        for tool in tr.liveTools {
            var completedTool = tool
            completedTool.isDone = true
            tr.toolsByCallID[completedTool.id] = completedTool
            let idx = max(tr.totalMessageCount, (tr.itemsByIndex.keys.max() ?? -1) + 1)
            if reasoningAnchorIndex == nil { reasoningAnchorIndex = idx }
            tr.itemsByIndex[idx] = HistoryItem(
                index: idx,
                role: "tool",
                content: completedTool.output.isEmpty ? completedTool.input : completedTool.output,
                preview: nil,
                byteLen: completedTool.output.utf8.count,
                stub: false,
                toolCallID: completedTool.id,
                toolName: completedTool.name,
                toolInput: completedTool.input.isEmpty ? nil : completedTool.input,
                timestampMs: Int64(completedTool.startedAt.timeIntervalSince1970 * 1000)
            )
            tr.totalMessageCount = max(tr.totalMessageCount, idx + 1)
        }
        if !tr.liveAssistantText.isEmpty {
            let idx = max(tr.totalMessageCount, (tr.itemsByIndex.keys.max() ?? -1) + 1)
            if reasoningAnchorIndex == nil { reasoningAnchorIndex = idx }
            tr.itemsByIndex[idx] = HistoryItem(
                index: idx,
                role: "assistant",
                content: tr.liveAssistantText,
                reasoning: reasoningText.isEmpty ? nil : reasoningText,
                preview: nil,
                byteLen: tr.liveAssistantText.utf8.count,
                stub: false,
                toolCallID: nil,
                toolName: nil,
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            tr.totalMessageCount = max(tr.totalMessageCount, idx + 1)
        }
        if !reasoningText.isEmpty, let anchor = reasoningAnchorIndex {
            tr.reasoningByIndex[anchor] = CompletedReasoning(text: reasoningText, durationSeconds: reasoningDuration)
        }
        tr.liveTools = []
        tr.liveAssistantText = ""
        tr.liveReasoningText = ""
        tr.reasoningStartedAt = nil
    }

    private func ingestHistoryToolInfo(_ item: HistoryItem, into tr: inout ThreadRecord) {
        guard item.role == "tool", let name = item.toolName else { return }
        let content = item.content ?? ""
        let input = item.toolInput ?? content
        let parsed = ToolParser.parse(name: name, input: input, output: content)
        if let callID = item.toolCallID, !callID.isEmpty, tr.toolsByCallID[callID] == nil {
            tr.toolsByCallID[callID] = ToolCallEntry(
                id: callID,
                name: name,
                summary: parsed.summary,
                input: item.toolInput ?? "",
                output: content,
                meta: parsed.meta,
                isDone: true,
                presentation: parsed.presentation
            )
        }
        if let touch = parsed.fileTouch {
            upsertFileTouch(touch, into: &tr)
        }
        if let plan = ToolParser.parsePlanSteps(name: name, input: input, output: content) {
            tr.planSteps = plan
        }
    }

    private func upsertFileTouch(_ touch: FileTouchSummary, into tr: inout ThreadRecord) {
        if let idx = tr.filesTouched.firstIndex(where: { $0.path == touch.path }) {
            tr.filesTouched[idx].additions += touch.additions
            tr.filesTouched[idx].deletions += touch.deletions
        } else {
            tr.filesTouched.append(touch)
        }
    }

    // MARK: - Notifications (macOS .app bundle only, when window is not frontmost)

    private func requestNotificationPermissions() async {
        guard notificationsAllowed else { return }
        let center = UNUserNotificationCenter.current()
        let allowAction = UNNotificationAction(identifier: "ALLOW_TOOL", title: "Allow", options: [])
        let denyAction = UNNotificationAction(identifier: "DENY_TOOL", title: "Deny", options: [])
        let permCategory = UNNotificationCategory(
            identifier: "PERMISSION_REQUEST",
            actions: [allowAction, denyAction],
            intentIdentifiers: []
        )
        center.setNotificationCategories([permCategory])
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    private func postLocalNotification(id: String, title: String, body: String, category: String, userInfo: [AnyHashable: Any]) {
        guard notificationsAllowed, !NSApp.isActive else { return }
        if category == "TURN_DONE" && !settings.pushPreferences.turns { return }
        if category == "TURN_ERROR" && !settings.pushPreferences.failures { return }
        if category == "PERMISSION_REQUEST" && !settings.pushPreferences.approvals { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category
        content.userInfo = userInfo
        content.sound = .default

        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
