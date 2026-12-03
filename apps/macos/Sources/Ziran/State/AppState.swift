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
    public var searchQuery: String = ""

    // Connection & backends
    public var connectionStatus: ConnectionStatus = .disconnected
    public var serverName: String = "not connected"
    public var adapterVersion: String = ""
    public var serverEpoch: String = ""
    public var backends: [BackendInfo] = []
    public var localAdapterProbe: (endpoint: ServerEndpoint, health: HealthProbeResult)?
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
    private let notificationsAllowed: Bool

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

    /// Probes localhost:7644 and reconnects to the active saved server if credentials exist.
    public func bootstrap() async {
        if notificationsAllowed {
            await requestNotificationPermissions()
        }
        await probeLocalAdapter()
        if let activeID = settings.activeServerID,
           let ep = settings.servers.first(where: { $0.id == activeID }),
           let token = credentials.loadToken(forServerID: ep.id) {
            await connect(to: ep, token: token)
        } else if settings.servers.isEmpty {
            showStartSheet = true
        }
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

    /// Connects to a paired local adapter if a token is stored, or pairs with localhost:7644 using default local code.
    public func connectLocalAdapter(codeOverride: String? = nil, httpPort: Int = 7644, quicPort: Int = 7645) async throws {
        if httpPort == 7644 && localAdapterProbe == nil {
            await probeLocalAdapter()
        }
        let local = (httpPort == 7644 ? localAdapterProbe?.endpoint : nil)
            ?? ServerEndpoint(id: "local-default", name: "localhost", host: "localhost", httpPort: httpPort, quicPort: quicPort, useTLS: false, isLocal: true)
        guard let _ = await PairingClient.probeHealth(endpoint: local) else {
            throw NSError(
                domain: "ZiranLocalPairing",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No local adapter listening on \(local.displayAddress). Start ziran-adapter-v5 and try again."]
            )
        }
        if let existing = settings.servers.first(where: { $0.host == local.host && $0.httpPort == local.httpPort }),
           let tok = credentials.loadToken(forServerID: existing.id) {
            showStartSheet = false
            await connect(to: existing, token: tok)
            return
        }
        let code = codeOverride ?? "ziran-pair"
        try await pairAndConnect(endpoint: local, code: code)
    }

    /// Connects to `endpoint` with `token`, negotiates capabilities, and fetches the initial session page.
    public func connect(to endpoint: ServerEndpoint, token: String) async {
        intentionallyDisconnected = false
        reconnectTask?.cancel()
        connectionStatus = .connecting
        lastConnectionError = nil

        do {
            let (hello, kind) = try await client.connect(
                endpoint: endpoint,
                token: token,
                preferWebSocket: settings.preferWebSocket
            )
            reconnectAttempt = 0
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
            connectionStatus = .error(error.localizedDescription)
            lastConnectionError = error.localizedDescription
        }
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

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectAttempt += 1
        let delay = min(15.0, pow(1.6, Double(min(reconnectAttempt, 6))))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.intentionallyDisconnected else { return }
            guard let activeID = self.settings.activeServerID,
                  let ep = self.settings.servers.first(where: { $0.id == activeID }),
                  let token = self.credentials.loadToken(forServerID: ep.id) else {
                return
            }
            await self.connect(to: ep, token: token)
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

    /// Groups visible sessions by board state: waiting for you, working, finished, resting.
    public var groupedSessions: [(group: String, items: [SessionSummary])] {
        let items = visibleSessions
        var buckets: [String: [SessionSummary]] = [:]
        let order = ["waiting for you", "working", "finished", "resting"]
        for s in items {
            let v = visualState(for: s)
            let key: String
            switch v {
            case .waitingForYou: key = "waiting for you"
            case .working: key = "working"
            case .finished: key = "finished"
            case .resting: key = "resting"
            }
            buckets[key, default: []].append(s)
        }
        return order.compactMap { key in
            guard let list = buckets[key], !list.isEmpty else { return nil }
            return (key, list)
        }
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
        do {
            let sub = try await client.subscribe(sessionID: sessionID, afterSeq: knownSeq, limit: 400)
            var record = threads[sessionID] ?? ThreadRecord(session: SessionSummary(id: sessionID, status: "idle", updatedAtMs: 0))
            record.epoch = sub.epoch
            if sub.replay.gap {
                // Gap reported: fetch an authoritative fresh page instead of guessing.
                record.hasGap = true
                record.liveAssistantText = ""
                record.liveReasoningText = ""
                threads[sessionID] = record
                await fetchHistoryTail(sessionID: sessionID)
            } else {
                threads[sessionID] = record
                if let events = sub.replay.events, !events.isEmpty {
                    for entry in events {
                        applySessionEvent(entry.payload, seq: entry.seq)
                    }
                }
                if threads[sessionID]?.itemsByIndex.isEmpty ?? true {
                    await fetchHistoryTail(sessionID: sessionID)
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

    /// Loads the latest tail of history using `history.page` and `history.viewport`.
    public func fetchHistoryTail(sessionID: String, limit: Int = 60) async {
        do {
            let page = try await client.historyPage(sessionID: sessionID, beforeIndex: 0, afterIndex: nil, limit: limit)
            var tr = threads[sessionID] ?? ThreadRecord(session: SessionSummary(id: sessionID, status: "idle", updatedAtMs: 0))
            tr.totalMessageCount = page.totalCount
            for item in page.items {
                tr.itemsByIndex[item.index] = item
                ingestHistoryToolInfo(item, into: &tr)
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

    public func respondPermission(sessionID: String, requestID: String, allow: Bool) async {
        guard capabilities(forSessionID: sessionID).permissions else { return }
        if var tr = threads[sessionID],
           let idx = tr.pendingPermissions.firstIndex(where: { $0.requestID == requestID }) {
            tr.pendingPermissions[idx].isSubmitting = true
            threads[sessionID] = tr
        }
        let decision = allow ? "allow_once" : "deny"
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
    public func applySessionEvent(_ ev: SessionEvent, seq: UInt64?) {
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
            tr.activeTurnID = ev.turnID
            tr.activeOperationID = ev.operationID
            tr.turnStartedAt = Date()
            tr.session.status = "working"
            tr.liveAssistantText = ""
            tr.liveReasoningText = ""
            tr.liveTools = []
            // Confirm matching pending send and move user prompt into live history view if needed.
            if let opID = ev.operationID {
                promotePendingSendToHistory(opID: opID, into: &tr)
            }

        case "reasoning_delta":
            if let t = ev.text { tr.liveReasoningText += t }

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
            if let idx = tr.liveTools.firstIndex(where: { $0.id == cid }) {
                tr.liveTools[idx].output = output
                tr.liveTools[idx].summary = parsed.summary
                tr.liveTools[idx].meta = parsed.meta
                tr.liveTools[idx].isDone = true
                tr.liveTools[idx].finishedAt = Date()
                tr.liveTools[idx].presentation = parsed.presentation
            } else {
                tr.liveTools.append(ToolCallEntry(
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
                ))
            }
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
            postLocalNotification(
                id: "perm-\(reqID)",
                title: "\(tr.session.title ?? sid)",
                body: "asks to run \(prompt.toolName): \(prompt.description)",
                category: "PERMISSION_REQUEST",
                userInfo: ["session_id": sid, "request_id": reqID]
            )

        case "title_changed":
            if let t = ev.title, !t.isEmpty {
                tr.session.title = t
            }

        case "turn_done":
            tr.activeTurnID = nil
            tr.turnStartedAt = nil
            tr.session.status = "done"
            commitLiveTurnToHistory(&tr)
            postLocalNotification(
                id: "done-\(sid)-\(ev.turnID ?? "")",
                title: tr.session.title ?? sid,
                body: "Finished turn",
                category: "TURN_DONE",
                userInfo: ["session_id": sid]
            )

        case "turn_stopped":
            tr.activeTurnID = nil
            tr.turnStartedAt = nil
            tr.session.status = "idle"
            commitLiveTurnToHistory(&tr)

        case "error":
            tr.activeTurnID = nil
            tr.turnStartedAt = nil
            tr.session.status = "error"
            tr.lastError = ev.error ?? "agent error"
            postLocalNotification(
                id: "err-\(sid)",
                title: tr.session.title ?? sid,
                body: tr.lastError ?? "Turn error",
                category: "TURN_ERROR",
                userInfo: ["session_id": sid]
            )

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

    private func commitLiveTurnToHistory(_ tr: inout ThreadRecord) {
        for tool in tr.liveTools {
            let idx = max(tr.totalMessageCount, (tr.itemsByIndex.keys.max() ?? -1) + 1)
            tr.itemsByIndex[idx] = HistoryItem(
                index: idx,
                role: "tool",
                content: tool.output.isEmpty ? tool.input : tool.output,
                preview: nil,
                byteLen: tool.output.utf8.count,
                stub: false,
                toolCallID: tool.id,
                toolName: tool.name,
                timestampMs: Int64(tool.startedAt.timeIntervalSince1970 * 1000)
            )
            tr.totalMessageCount = max(tr.totalMessageCount, idx + 1)
        }
        if !tr.liveAssistantText.isEmpty {
            let idx = max(tr.totalMessageCount, (tr.itemsByIndex.keys.max() ?? -1) + 1)
            tr.itemsByIndex[idx] = HistoryItem(
                index: idx,
                role: "assistant",
                content: tr.liveAssistantText,
                preview: nil,
                byteLen: tr.liveAssistantText.utf8.count,
                stub: false,
                toolCallID: nil,
                toolName: nil,
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            tr.totalMessageCount = max(tr.totalMessageCount, idx + 1)
        }
        tr.liveTools = []
        tr.liveAssistantText = ""
        tr.liveReasoningText = ""
    }

    private func ingestHistoryToolInfo(_ item: HistoryItem, into tr: inout ThreadRecord) {
        guard item.role == "tool", let name = item.toolName else { return }
        let content = item.content ?? ""
        let parsed = ToolParser.parse(name: name, input: content, output: content)
        if let touch = parsed.fileTouch {
            upsertFileTouch(touch, into: &tr)
        }
        if let plan = ToolParser.parsePlanSteps(name: name, input: content, output: content) {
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
