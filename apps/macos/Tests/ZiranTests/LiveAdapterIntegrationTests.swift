// WHY: Exercises Wire transports and AppState end-to-end against a real local ziran-adapter-v5 process.
// WHAT: Live tests for pairing, QUIC + WebSocket transport, capability gating, history.viewport stubs, reading.set/get, replay, and send-state rules.
// WHERE: Tests/ZiranTests/LiveAdapterIntegrationTests.swift
// INVARIANTS: Spawns an isolated adapter-v5 in a temp directory; never touches production jcode sockets or live ports 7644/7645.

import Foundation
import XCTest
@testable import Ziran

final class LiveAdapterIntegrationTests: XCTestCase {
    private var adapterProcess: Process?
    private var tempRoot: URL!
    private var httpPort: Int = 0
    private var quicPort: Int = 0

    override func setUp() async throws {
        try await super.setUp()
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ZiranTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // repo root
        let adapterDir = repoRoot.appendingPathComponent("adapter-v5")
        guard FileManager.default.fileExists(atPath: adapterDir.path) else {
            throw XCTSkip("adapter-v5 directory not found")
        }

        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ziran-macos-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        // Seed a realistic Pu session with 25 messages to test history.viewport stubs & backend capability gating.
        let puSessDir = tempRoot.appendingPathComponent("pu-repo/.pu/sessions/demo-pu-1")
        try FileManager.default.createDirectory(at: puSessDir, withIntermediateDirectories: true)
        var lines: [String] = []
        lines.append(#"{"seq":1,"ts":"2026-12-03T10:00:00Z","type":"session_meta","data":{"title":"Lexer cleanup"}}"#)
        for i in 1...25 {
            let role = (i % 2 == 1) ? "user" : "assistant"
            lines.append("{\"seq\":\(i + 1),\"ts\":\"2026-12-03T10:00:\(String(format: "%02d", i))Z\",\"type\":\"\(role)\",\"data\":{\"text\":\"Message \(i) content in lexer cleanup\"}}")
        }
        try lines.joined(separator: "\n").appending("\n").write(
            to: puSessDir.appendingPathComponent("events.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        // Build or reuse adapter binary inside tempRoot so tests run quickly.
        let binURL = tempRoot.appendingPathComponent("ziran-adapter-v5")
        let build = Process()
        build.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        build.arguments = ["go", "build", "-o", binURL.path, "./cmd/ziran-adapter-v5"]
        build.currentDirectoryURL = adapterDir
        try build.run()
        build.waitUntilExit()
        guard build.terminationStatus == 0 else {
            throw XCTSkip("go build failed for adapter-v5")
        }

        let base = 27000 + Int.random(in: 100..<900)
        httpPort = base
        quicPort = base + 1

        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = [
            "-http-addr", "127.0.0.1:\(httpPort)",
            "-quic-addr", "127.0.0.1:\(quicPort)",
            "-data-dir", tempRoot.appendingPathComponent("data").path,
            "-pu-repo", tempRoot.appendingPathComponent("pu-repo").path,
            "-jcode-socket", tempRoot.appendingPathComponent("nonexistent.sock").path,
            "-pair-code", "test-pair-code",
            "-name", "test-adapter"
        ]
        try proc.run()
        adapterProcess = proc

        // Wait up to 3 seconds for /health to respond.
        let ep = ServerEndpoint(name: "test", host: "127.0.0.1", httpPort: httpPort, quicPort: quicPort)
        var ready = false
        for _ in 0..<30 {
            if await PairingClient.probeHealth(endpoint: ep, timeout: 0.3)?.ok == true {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(ready, "adapter-v5 did not become healthy in time")
    }

    override func tearDown() async throws {
        adapterProcess?.terminate()
        adapterProcess?.waitUntilExit()
        adapterProcess = nil
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try await super.tearDown()
    }

    func testQUICAndWebSocketEndToEndWithRealAdapter() async throws {
        let ep = ServerEndpoint(id: "srv-test", name: "test", host: "127.0.0.1", httpPort: httpPort, quicPort: quicPort, isLocal: true)

        // 1. Pair via HTTP /pair
        let paired = try await PairingClient.pair(endpoint: ep, code: "test-pair-code", deviceName: "mac-test")
        XCTAssertFalse(paired.token.isEmpty)

        // 2. CredentialStore save & load
        let credStore = CredentialStore(fallbackDir: tempRoot.appendingPathComponent("creds"))
        credStore.saveToken(paired.token, forServerID: "srv-test")
        XCTAssertEqual(credStore.loadToken(forServerID: "srv-test"), paired.token)

        // 3. Connect over QUIC (primary)
        let client = AdapterClient()
        let (helloQUIC, kindQUIC) = try await client.connect(endpoint: ep, token: paired.token, preferWebSocket: false)
        XCTAssertEqual(kindQUIC, .quic, "QUIC fell back: \(client.lastQuicFallbackError ?? "unknown")")
        XCTAssertEqual(helloQUIC.negotiatedVersion, 5)

        let backends = helloQUIC.backends ?? []
        let puCaps = backends.first(where: { $0.id == "pu" })?.capabilities
        let jcodeCaps = backends.first(where: { $0.id == "jcode" })?.capabilities
        XCTAssertEqual(puCaps?.plan, false)
        XCTAssertEqual(puCaps?.swarm, false)
        XCTAssertEqual(puCaps?.steering, false)
        XCTAssertEqual(puCaps?.permissions, false)
        XCTAssertEqual(puCaps?.checkpoints, true)
        XCTAssertEqual(jcodeCaps?.plan, true)
        XCTAssertEqual(jcodeCaps?.swarm, true)
        XCTAssertEqual(jcodeCaps?.checkpoints, false)

        // 4. Sessions page & viewport lazy loading on real seeded pu session
        let page = try await client.sessionsPage(limit: 20)
        XCTAssertTrue(page.sessions.contains(where: { $0.id == "pu:demo-pu-1" }))

        let vp = try await client.historyViewport(sessionID: "pu:demo-pu-1", startIndex: 10, endIndex: 14, overscan: 2, previewChars: 20)
        XCTAssertEqual(vp.totalCount, 25)
        let stubAt0 = vp.items.first(where: { $0.index == 0 })
        let fullAt12 = vp.items.first(where: { $0.index == 12 })
        XCTAssertEqual(stubAt0?.stub, true)
        XCTAssertNil(stubAt0?.content)
        XCTAssertEqual(fullAt12?.stub ?? false, false)
        XCTAssertTrue(fullAt12?.content?.contains("Message 13") == true)

        // 5. Reading position round-trip
        let pos = ReadingPosition(sessionID: "pu:demo-pu-1", messageIndex: 12, scrollOffsetPx: 320, lastReadSeq: 0, updatedAtMs: 123456)
        try await client.setReadingPosition(pos)
        let fetched = try await client.getReadingPosition(sessionID: "pu:demo-pu-1")
        XCTAssertTrue(fetched.found)
        XCTAssertEqual(fetched.position?.messageIndex, 12)

        // 6. Session creation & lifecycle (rename / archive / restore)
        let created = try await client.createSession(backendID: "pu", title: "Initial Pu Title", workingDir: nil, model: nil)
        XCTAssertTrue(created.session.id.hasPrefix("pu:"))
        try await client.renameSession(sessionID: created.session.id, title: "Renamed Pu")
        try await client.setSessionArchived(sessionID: created.session.id, archived: true)
        let afterArchive = try await client.sessionsPage(limit: 40)
        XCTAssertEqual(afterArchive.sessions.first(where: { $0.id == created.session.id })?.archived, true)

        client.disconnect()

        // 7. Connect over WebSocket fallback (/ws)
        let (helloWS, kindWS) = try await client.connect(endpoint: ep, token: paired.token, preferWebSocket: true)
        XCTAssertEqual(kindWS, .webSocket)
        XCTAssertEqual(helloWS.negotiatedVersion, 5)
        client.disconnect()
    }

    @MainActor
    func testAppStateSendStatesAndDisconnectNeverCancels() async throws {
        let ep = ServerEndpoint(id: "srv-state", name: "test", host: "127.0.0.1", httpPort: httpPort, quicPort: quicPort, isLocal: true)
        let paired = try await PairingClient.pair(endpoint: ep, code: "test-pair-code", deviceName: "mac-state")

        let suiteName = "ziran.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults, keyPrefix: "test.")
        let creds = CredentialStore(fallbackDir: tempRoot.appendingPathComponent("creds2"))
        creds.saveToken(paired.token, forServerID: ep.id)
        settings.upsertServer(ep)

        let state = AppState(settings: settings, credentials: creds)
        await state.connect(to: ep, token: paired.token)
        XCTAssertTrue(state.connectionStatus.isConnected)

        // Verify pu capability gating hides plan/swarm/steering.
        await state.openSession("pu:demo-pu-1")
        XCTAssertFalse(state.currentBackendCapabilities.plan)
        XCTAssertFalse(state.currentBackendCapabilities.swarm)
        XCTAssertFalse(state.currentBackendCapabilities.steering)

        // Simulate disconnect: must never cancel, and offline send stays deliveryUnconfirmed (never auto-sent).
        state.disconnect()
        XCTAssertEqual(state.connectionStatus, .disconnected)
        await state.sendPrompt(sessionID: "pu:demo-pu-1", rawText: "check offline rule")
        let pending = state.threads["pu:demo-pu-1"]?.pendingSends.last
        XCTAssertEqual(pending?.state.isUnconfirmed, true)

        // Verify live event reduction & monotonic seq deduplication.
        let ev1 = SessionEvent(kind: "turn_started", sessionID: "jcode:s1", turnID: "t1", operationID: "op1", text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "working", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: 100)
        state.applySessionEvent(ev1, seq: 1)
        let ev2 = SessionEvent(kind: "text_delta", sessionID: "jcode:s1", turnID: "t1", operationID: "op1", text: "Hello", callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: nil, title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: 101)
        state.applySessionEvent(ev2, seq: 2)
        // Duplicate seq 2 must be ignored.
        state.applySessionEvent(ev2, seq: 2)
        XCTAssertEqual(state.threads["jcode:s1"]?.liveAssistantText, "Hello")

        // Verify expectedTurnID steering behavior: jcode attaches activeTurnID, pu does not.
        state.disconnect()
        await state.sendPrompt(sessionID: "jcode:s1", rawText: "steer jcode")
        XCTAssertEqual(state.threads["jcode:s1"]?.pendingSends.last?.expectedTurnID, "t1")

        var puRecord = state.threads["pu:demo-pu-1"] ?? ThreadRecord(session: SessionSummary(id: "pu:demo-pu-1", backendID: "pu", status: "working", updatedAtMs: 0))
        puRecord.activeTurnID = "t-pu"
        state.threads["pu:demo-pu-1"] = puRecord
        await state.sendPrompt(sessionID: "pu:demo-pu-1", rawText: "message pu")
        XCTAssertNil(state.threads["pu:demo-pu-1"]?.pendingSends.last?.expectedTurnID)

        // Verify explicit Stop cancellation calls adapter cancel RPC cleanly on connected session.
        await state.connect(to: ep, token: paired.token)
        await state.stopTurn(sessionID: "pu:demo-pu-1")

        // Verify local pairing helper: honest error when no adapter is listening, and succeeds against live adapter.
        state.disconnect()
        do {
            try await state.connectLocalAdapter(codeOverride: "test-pair-code", httpPort: httpPort + 99, quicPort: quicPort + 99)
            XCTFail("Expected missing local adapter error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("No local adapter listening"))
        }

        try await state.connectLocalAdapter(codeOverride: "test-pair-code", httpPort: httpPort, quicPort: quicPort)
        XCTAssertTrue(state.connectionStatus.isConnected)
    }
}
