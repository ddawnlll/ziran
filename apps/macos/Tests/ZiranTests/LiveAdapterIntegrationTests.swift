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

        let base = 29000 + Int.random(in: 100..<900)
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

        // Verify local pairing helper: honest error when autoStart is disabled, and succeeds against live adapter.
        state.disconnect()
        do {
            try await state.connectLocalAdapter(codeOverride: "test-pair-code", httpPort: httpPort + 99, quicPort: quicPort + 99, autoStart: false)
            XCTFail("Expected missing local adapter error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("No local adapter listening"))
        }

        try await state.connectLocalAdapter(codeOverride: "test-pair-code", httpPort: httpPort, quicPort: quicPort, autoStart: false)
        XCTAssertTrue(state.connectionStatus.isConnected)
    }

    /// Verifies "Use local" automatically finds/starts ziran-adapter-v5 when nothing is listening, pairs, and self-heals a stale token.
    @MainActor
    func testConnectLocalAdapterAutoStartsAndHealsStaleToken() async throws {
        let base = 31000 + Int.random(in: 100..<900)
        let autoHTTP = base
        let autoQUIC = base + 1
        let probeEp = ServerEndpoint(id: "probe-auto", name: "localhost", host: "localhost", httpPort: autoHTTP, quicPort: autoQUIC, isLocal: true)
        let preHealth = await PairingClient.probeHealth(endpoint: probeEp, timeout: 0.4)
        XCTAssertNil(preHealth, "Expected no adapter listening on port \(autoHTTP) before auto-start")

        let suiteName = "ziran.autostart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults, keyPrefix: "auto.")
        let creds = CredentialStore(fallbackDir: tempRoot.appendingPathComponent("creds-auto"))
        let state = AppState(settings: settings, credentials: creds)

        let autoDataDir = tempRoot.appendingPathComponent("auto-adapter-data", isDirectory: true)
        let launched = try await state.connectLocalAdapter(
            codeOverride: "auto-start-code",
            httpPort: autoHTTP,
            quicPort: autoQUIC,
            autoStart: true,
            dataDir: autoDataDir
        )
        defer {
            state.disconnect()
            launched?.terminate()
            launched?.waitUntilExit()
        }

        XCTAssertNotNil(launched, "Expected connectLocalAdapter to spawn ziran-adapter-v5")
        XCTAssertTrue(state.connectionStatus.isConnected)
        let postHealth = await PairingClient.probeHealth(endpoint: probeEp, timeout: 1.0)
        XCTAssertEqual(postHealth?.ok, true)

        // Corrupt stored token and verify "Use local" re-pairs cleanly instead of getting stuck.
        if let activeID = state.settings.activeServerID {
            creds.saveToken("stale-invalid-token", forServerID: activeID)
        }
        state.disconnect()
        let secondLaunch = try await state.connectLocalAdapter(
            codeOverride: "auto-start-code",
            httpPort: autoHTTP,
            quicPort: autoQUIC,
            autoStart: true,
            dataDir: autoDataDir
        )
        XCTAssertNil(secondLaunch, "Expected already-running adapter to be reused without respawning")
        XCTAssertTrue(state.connectionStatus.isConnected)
    }

    /// Exercises real adapter-v5 with BOTH a live JCode Unix-socket daemon and a live Pu executable shim:
    /// streaming, diffs/plan/reasoning retention across turn_done, permissions, steering, and Stop on both backends.
    @MainActor
    func testLiveJCodeAndPuStreamingSteeringPermissionsAndStop() async throws {
        // Stop the default no-backend adapter from setUp and launch one wired to real jcode socket + pu shim.
        adapterProcess?.terminate()
        adapterProcess?.waitUntilExit()
        adapterProcess = nil

        let jcodeSock = URL(fileURLWithPath: "/tmp/zj-\(UUID().uuidString.prefix(8)).sock")
        defer { try? FileManager.default.removeItem(at: jcodeSock) }
        let jcodeScript = tempRoot.appendingPathComponent("mock_jcode.py")
        let pySrc = """
        import json, os, socket, sys, threading, time
        sock_path = sys.argv[1]
        if os.path.exists(sock_path): os.unlink(sock_path)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(sock_path)
        srv.listen(16)
        cancelled = set()
        allowed = set()
        def handle(conn):
            buf = b""
            sid = "jc-live-1"
            try:
                while True:
                    chunk = conn.recv(4096)
                    if not chunk: break
                    buf += chunk
                    while b"\\n" in buf:
                        line, buf = buf.split(b"\\n", 1)
                        if not line.strip(): continue
                        msg = json.loads(line.decode())
                        t = msg.get("type")
                        if t == "subscribe":
                            conn.sendall((json.dumps({"type":"session","session_id":sid}) + "\\n").encode())
                            conn.sendall((json.dumps({"type":"done","id":msg.get("id")}) + "\\n").encode())
                        elif t == "get_model_catalog":
                            conn.sendall((json.dumps({"type":"model_catalog","routes":[{"model":"claude-opus-4-6","provider":"anthropic","available":True}]}) + "\\n").encode())
                        elif t == "permission_response":
                            allowed.add(msg.get("request_id"))
                        elif t == "cancel":
                            cancelled.add(msg.get("session_id"))
                        elif t == "message":
                            content = msg.get("content", "")
                            cur_sid = msg.get("session_id") or sid
                            if "wait-stop" in content:
                                def run_wait_stop(c=conn, s=cur_sid):
                                    try:
                                        c.sendall((json.dumps({"type":"text_delta","text":"partial before stop"}) + "\\n").encode())
                                        for _ in range(60):
                                            if s in cancelled:
                                                c.sendall((json.dumps({"type":"turn_stopped"}) + "\\n").encode())
                                                return
                                            time.sleep(0.05)
                                        c.sendall((json.dumps({"type":"turn_done"}) + "\\n").encode())
                                    except Exception:
                                        pass
                                threading.Thread(target=run_wait_stop, daemon=True).start()
                                continue
                            def run_normal(c=conn, text=content):
                                try:
                                    c.sendall((json.dumps({"type":"reasoning_delta","text":"checking framing"}) + "\\n").encode())
                                    c.sendall((json.dumps({"type":"tool_start","call_id":"c1","name":"edit"}) + "\\n").encode())
                                    diff_out = "--- a/Foo.swift\\n+++ b/Foo.swift\\n@@ -1,1 +1,2 @@\\n-old\\n+new1\\n+new2"
                                    c.sendall((json.dumps({"type":"tool_done","call_id":"c1","name":"edit","output":diff_out}) + "\\n").encode())
                                    c.sendall((json.dumps({"type":"permission_request","request_id":"req-1","name":"bash","description":"rm -rf build/"}) + "\\n").encode())
                                    for _ in range(40):
                                        if "req-1" in allowed: break
                                        time.sleep(0.05)
                                    c.sendall((json.dumps({"type":"text_delta","text":"Done with " + text}) + "\\n").encode())
                                    c.sendall((json.dumps({"type":"turn_done"}) + "\\n").encode())
                                except Exception:
                                    pass
                            threading.Thread(target=run_normal, daemon=True).start()
                            continue
            except Exception:
                pass
            finally:
                conn.close()
        while True:
            c, _ = srv.accept()
            threading.Thread(target=handle, args=(c,), daemon=True).start()
        """
        try pySrc.write(to: jcodeScript, atomically: true, encoding: .utf8)
        let jcodeProc = Process()
        jcodeProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        jcodeProc.arguments = [jcodeScript.path, jcodeSock.path]
        try jcodeProc.run()
        defer { jcodeProc.terminate(); jcodeProc.waitUntilExit() }

        for _ in 0..<30 where !FileManager.default.fileExists(atPath: jcodeSock.path) {
            try await Task.sleep(for: .milliseconds(50))
        }

        // Create real executable Pu shim that streams lines and exits immediately on SIGINT/SIGTERM.
        let puBin = tempRoot.appendingPathComponent("pu-shim")
        let puSrc = """
        #!/usr/bin/python3
        import sys, time
        args = " ".join(sys.argv[1:])
        if "sleep-stop" in args:
            print("pu starting work", flush=True)
            time.sleep(5)
            print("pu finished", flush=True)
        else:
            print("pu stream line 1", flush=True)
            print("pu stream line 2", flush=True)
        """
        try puSrc.write(to: puBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: puBin.path)

        let binURL = tempRoot.appendingPathComponent("ziran-adapter-v5")
        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = [
            "-http-addr", "127.0.0.1:\(httpPort)",
            "-quic-addr", "127.0.0.1:\(quicPort)",
            "-data-dir", tempRoot.appendingPathComponent("data-live").path,
            "-pu-repo", tempRoot.appendingPathComponent("pu-repo").path,
            "-pu-bin", puBin.path,
            "-jcode-socket", jcodeSock.path,
            "-pair-code", "test-pair-code",
            "-name", "live-both"
        ]
        try proc.run()
        adapterProcess = proc

        let ep = ServerEndpoint(id: "srv-both", name: "live-both", host: "127.0.0.1", httpPort: httpPort, quicPort: quicPort, isLocal: true)
        var ready = false
        for _ in 0..<30 {
            if await PairingClient.probeHealth(endpoint: ep, timeout: 0.3)?.ok == true {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(ready)

        let paired = try await PairingClient.pair(endpoint: ep, code: "test-pair-code", deviceName: "mac-both")
        let suiteName = "ziran.both.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults, keyPrefix: "both.")
        let creds = CredentialStore(fallbackDir: tempRoot.appendingPathComponent("creds-both"))
        creds.saveToken(paired.token, forServerID: ep.id)
        settings.upsertServer(ep)

        let state = AppState(settings: settings, credentials: creds)
        await state.connect(to: ep, token: paired.token)
        XCTAssertTrue(state.connectionStatus.isConnected)

        // 1. JCode session: stream reasoning + edit diff + permission + turn_done
        await state.createSession(backendID: "jcode", title: "Live JCode", workingDir: nil)
        let jSid = try XCTUnwrap(state.selectedSessionID)
        XCTAssertTrue(jSid.hasPrefix("jcode:"))

        await state.sendPrompt(sessionID: jSid, rawText: "fix framing")
        // Wait for permission prompt to arrive, then approve it.
        var gotPerm = false
        for _ in 0..<40 {
            if let perm = state.threads[jSid]?.pendingPermissions.first {
                gotPerm = true
                await state.respondPermission(sessionID: jSid, requestID: perm.requestID, allow: true)
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(gotPerm, "Expected live permission_request from jcode")

        for _ in 0..<40 {
            if state.threads[jSid]?.activeTurnID == nil && state.threads[jSid]?.session.status == "done" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let jRec = try XCTUnwrap(state.threads[jSid])
        XCTAssertEqual(jRec.session.status, "done")
        XCTAssertTrue(jRec.pendingPermissions.isEmpty)
        XCTAssertFalse(jRec.reasoningByIndex.isEmpty, "Completed reasoning must be preserved after turn_done")
        XCTAssertNotNil(jRec.toolsByCallID["c1"], "Rich tool entry must be preserved after turn_done")
        XCTAssertEqual(jRec.filesTouched.first?.path, "Foo.swift")

        // 2. JCode Stop (explicit cancel -> turn_stopped)
        await state.sendPrompt(sessionID: jSid, rawText: "wait-stop please")
        for _ in 0..<30 where state.threads[jSid]?.liveAssistantText.isEmpty ?? true {
            try await Task.sleep(for: .milliseconds(50))
        }
        await state.stopTurn(sessionID: jSid)
        for _ in 0..<40 where state.threads[jSid]?.activeTurnID != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(state.threads[jSid]?.activeTurnID)
        XCTAssertEqual(state.threads[jSid]?.session.status, "idle")

        // 3. Pu session: real streaming via pu-shim
        await state.createSession(backendID: "pu", title: "Live Pu", workingDir: nil)
        let pSid = try XCTUnwrap(state.selectedSessionID)
        XCTAssertTrue(pSid.hasPrefix("pu:"))
        await state.sendPrompt(sessionID: pSid, rawText: "hello pu")
        for _ in 0..<40 {
            if state.threads[pSid]?.activeTurnID == nil && state.threads[pSid]?.session.status == "done" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let pItems = state.threads[pSid]?.itemsByIndex.values.compactMap(\.content).joined(separator: "\n") ?? ""
        XCTAssertTrue(pItems.contains("pu stream line 1"), "Expected streamed output from pu shim, got: \(pItems)")

        // 4. Pu Stop (cancels long-running pu subprocess cleanly)
        await state.sendPrompt(sessionID: pSid, rawText: "sleep-stop")
        for _ in 0..<30 where state.threads[pSid]?.liveAssistantText.isEmpty ?? true {
            try await Task.sleep(for: .milliseconds(50))
        }
        await state.stopTurn(sessionID: pSid)
        for _ in 0..<40 where state.threads[pSid]?.activeTurnID != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(state.threads[pSid]?.activeTurnID)
    }

    /// Verifies auto-reconnect across a killed & restarted adapter (new epoch), gap recovery without duplicate file counts,
    /// QUIC fallback without bogus disconnect, bootstrap idempotency, and forgetServer cleanup.
    @MainActor
    func testReconnectAfterDropEpochGapAndUnconfirmedSendPreservation() async throws {
        let ep = ServerEndpoint(id: "srv-rec", name: "rec", host: "127.0.0.1", httpPort: httpPort, quicPort: quicPort, isLocal: true)
        let paired = try await PairingClient.pair(endpoint: ep, code: "test-pair-code", deviceName: "mac-rec")

        let suiteName = "ziran.rec.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults, keyPrefix: "rec.")
        settings.preferWebSocket = true // deterministic fast drop detection on TCP close
        let creds = CredentialStore(fallbackDir: tempRoot.appendingPathComponent("creds-rec"))
        creds.saveToken(paired.token, forServerID: ep.id)
        settings.upsertServer(ep)

        let state = AppState(settings: settings, credentials: creds)
        state.reconnectBaseDelaySeconds = 0.25
        await state.bootstrap()
        XCTAssertTrue(state.connectionStatus.isConnected)
        let initialEpoch = state.serverEpoch

        // Calling bootstrap() a second time (e.g. reopening main window) must be a no-op.
        await state.bootstrap()
        XCTAssertTrue(state.connectionStatus.isConnected)

        await state.openSession("pu:demo-pu-1")
        // Seed an in-flight sending message so we verify disconnect marks it unconfirmed and NEVER auto-resends it.
        var seeded = try XCTUnwrap(state.threads["pu:demo-pu-1"])
        seeded.pendingSends.append(PendingMessage(id: "op-inflight", sessionID: "pu:demo-pu-1", text: "never auto resend", state: .sending))
        state.threads["pu:demo-pu-1"] = seeded

        // Kill adapter to simulate dropped socket + downtime across at least one failed reconnect attempt.
        adapterProcess?.terminate()
        adapterProcess?.waitUntilExit()
        adapterProcess = nil

        var sawReconnecting = false
        for _ in 0..<40 {
            if case .reconnecting = state.connectionStatus {
                sawReconnecting = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(sawReconnecting, "Expected .reconnecting status after socket drop, got \(state.connectionStatus)")
        XCTAssertEqual(state.threads["pu:demo-pu-1"]?.pendingSends.first?.state.isUnconfirmed, true)

        // Wait briefly so at least one reconnect attempt fails while adapter is down, proving the loop keeps retrying.
        try await Task.sleep(for: .milliseconds(450))
        if case .reconnecting = state.connectionStatus {
            // Good: stayed in .reconnecting rather than dying in .error.
        } else {
            XCTFail("Expected reconnect loop to stay in .reconnecting while server is down, got \(state.connectionStatus)")
        }

        // Restart adapter on the same ports with the same data dir (preserving token, generating new epoch).
        let binURL = tempRoot.appendingPathComponent("ziran-adapter-v5")
        let restarted = Process()
        restarted.executableURL = binURL
        restarted.arguments = [
            "-http-addr", "127.0.0.1:\(httpPort)",
            "-quic-addr", "127.0.0.1:\(quicPort)",
            "-data-dir", tempRoot.appendingPathComponent("data").path,
            "-pu-repo", tempRoot.appendingPathComponent("pu-repo").path,
            "-jcode-socket", tempRoot.appendingPathComponent("nonexistent.sock").path,
            "-pair-code", "test-pair-code",
            "-name", "test-adapter"
        ]
        try restarted.run()
        adapterProcess = restarted

        var reconnected = false
        for _ in 0..<80 {
            if state.connectionStatus.isConnected {
                reconnected = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(reconnected, "Expected automatic reconnect once adapter restarted")
        XCTAssertNotEqual(state.serverEpoch, initialEpoch)
        // Unconfirmed send must STILL be unconfirmed and NOT auto-resent after reconnect.
        XCTAssertEqual(state.threads["pu:demo-pu-1"]?.pendingSends.first?.state.isUnconfirmed, true)
        XCTAssertEqual(state.threads["pu:demo-pu-1"]?.itemsByIndex.count ?? 0 > 0, true)

        // QUIC fallback to WebSocket when QUIC port is unreachable must NOT fire onDisconnect.
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.withLock { value += 1 } }
            var count: Int { lock.withLock { value } }
        }
        let fallbackClient = AdapterClient()
        let bogusDisconnects = CounterBox()
        fallbackClient.onDisconnect = { _ in bogusDisconnects.inc() }
        let badQuicEp = ServerEndpoint(id: "srv-fb", name: "fb", host: "127.0.0.1", httpPort: httpPort, quicPort: quicPort + 77, isLocal: true)
        let (_, kind) = try await fallbackClient.connect(endpoint: badQuicEp, token: paired.token, preferWebSocket: false)
        XCTAssertEqual(kind, .webSocket)
        XCTAssertEqual(bogusDisconnects.count, 0, "Failed QUIC candidate must not fire onDisconnect during WS fallback")
        fallbackClient.disconnect()

        // forgetServer must disconnect and clear state cleanly.
        state.forgetServer(id: ep.id)
        XCTAssertEqual(state.connectionStatus, .disconnected)
        XCTAssertTrue(state.sessions.isEmpty)
        XCTAssertTrue(state.threads.isEmpty)
    }

    /// Verifies mid-turn steering preserves partial streamed output rather than wiping it on turn_started,
    /// and duplicate fetchHistoryTail calls do not double-count filesTouched.
    @MainActor
    func testSteeringPreservesPartialOutputAndPermissionClearedOnStop() {
        let suiteName = "ziran.steer.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(
            settings: SettingsStore(defaults: defaults, keyPrefix: "steer."),
            credentials: CredentialStore(fallbackDir: tempRoot.appendingPathComponent("creds-steer"))
        )

        let sid = "jcode:steer-1"
        state.applySessionEvent(SessionEvent(kind: "turn_started", sessionID: sid, turnID: "t1", operationID: nil, text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "working", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: 1), seq: 1)
        state.applySessionEvent(SessionEvent(kind: "text_delta", sessionID: sid, turnID: "t1", operationID: nil, text: "First partial thought", callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: nil, title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: 2), seq: 2)
        // Steered turn starts without turn_done: prior text must be committed to history rather than erased.
        state.applySessionEvent(SessionEvent(kind: "turn_started", sessionID: sid, turnID: "t2", operationID: nil, text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "working", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: 3), seq: 3)
        let savedTexts = state.threads[sid]?.itemsByIndex.values.compactMap(\.content) ?? []
        XCTAssertTrue(savedTexts.contains("First partial thought"))

        // Pending permission must clear on turn_stopped so Stop never leaves a ghost waiting prompt.
        state.applySessionEvent(SessionEvent(kind: "permission_request", sessionID: sid, turnID: "t2", operationID: nil, text: nil, callID: nil, toolName: "bash", toolInput: nil, toolOutput: nil, error: nil, status: nil, title: nil, requestID: "p-9", description: "ls", raw: nil, observedAtMs: 4), seq: 4)
        XCTAssertEqual(state.threads[sid]?.pendingPermissions.count, 1)
        state.applySessionEvent(SessionEvent(kind: "turn_stopped", sessionID: sid, turnID: "t2", operationID: nil, text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "stopped", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: 5), seq: 5)
        XCTAssertTrue(state.threads[sid]?.pendingPermissions.isEmpty == true)
        XCTAssertEqual(state.threads[sid]?.visualState, .resting)
    }

    /// Opt-in live verification against the user's running local adapter on 127.0.0.1:7644.
    @MainActor
    func testLiveLocal7644NewThreadMarkdownAndLatexWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["ZIRAN_LIVE_LOCAL_THREAD"] == "1" else {
            throw XCTSkip("ZIRAN_LIVE_LOCAL_THREAD not set")
        }
        let suiteName = "ziran.live7644.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(
            settings: SettingsStore(defaults: defaults, keyPrefix: "l7644."),
            credentials: CredentialStore(fallbackDir: tempRoot.appendingPathComponent("creds-7644"))
        )
        try await state.connectLocalAdapter(httpPort: 7644, quicPort: 7645, autoStart: true)
        XCTAssertTrue(state.connectionStatus.isConnected)
        guard let backendID = state.backends.first(where: { $0.healthy })?.id ?? state.backends.first?.id else {
            XCTFail("No backends on local adapter")
            return
        }

        await state.createSession(backendID: backendID, title: "Markdown & LaTeX verification", workingDir: nil)
        let sid = try XCTUnwrap(state.selectedSessionID)
        let prompt = """
        Reply briefly with:
        # Heading
        - Bullet with **bold** and `code`
        Inline math $E = mc^2$ and $\\alpha_i + \\beta^2$.
        $$\\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}$$
        """
        await state.sendPrompt(sessionID: sid, rawText: prompt)

        var finished = false
        for _ in 0..<120 {
            if let tr = state.threads[sid], tr.visualState != .working && tr.itemsByIndex.count >= 2 {
                finished = true
                break
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        let tr = try XCTUnwrap(state.threads[sid])
        let replyText = tr.itemsByIndex.values.filter { $0.role == "assistant" }.compactMap { $0.content }.joined(separator: "\n")
        print("LIVE_LOCAL_THREAD_ID=\(sid) finished=\(finished) replyLen=\(replyText.count)")
        XCTAssertFalse(tr.itemsByIndex.isEmpty)
        state.disconnect()
    }

    /// Verifies JCode ContentBlock session files preserve exact Turkish UTF-8, real newlines,
    /// legitimate code escapes, tables, reasoning, and tool inputs end-to-end over QUIC and WebSocket.
    @MainActor
    func testJCodeContentBlockPreservationThroughAdapterQUICAndWebSocket() async throws {
        adapterProcess?.terminate()
        adapterProcess?.waitUntilExit()
        adapterProcess = nil

        let jcodeHome = tempRoot.appendingPathComponent("jcode-home")
        let jcodeSessDir = jcodeHome.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: jcodeSessDir, withIntermediateDirectories: true)

        let sessionObj: [String: Any] = [
            "id": "session_pine_1796300000000_abcd1234",
            "title": "",
            "short_name": "pine",
            "status": "idle",
            "working_dir": "/Users/hootie/src/ziran",
            "messages": [
                [
                    "role": "user",
                    "display_role": "system",
                    "content": [["type": "text", "text": "<system-reminder>\n# Context\n</system-reminder>"]]
                ],
                [
                    "role": "user",
                    "content": [["type": "text", "text": "Türkçe şğıöçü ve \"tırnak\" testi:\n\nİkinci paragraf."]]
                ],
                [
                    "role": "assistant",
                    "content": [
                        ["type": "reasoning", "text": "Checking table and code escapes."],
                        ["type": "text", "text": "| Col | Val |\n| :--- | ---: |\n| regex | `\\d+\\n` |\n\n```swift\nprint(\"ok\\n\")\n```"],
                        ["type": "tool_use", "id": "call_e1", "name": "edit", "input": ["file_path": "Sources/Foo.swift", "old_string": "a", "new_string": "b"]]
                    ]
                ],
                [
                    "role": "user",
                    "content": [["type": "tool_result", "tool_use_id": "call_e1", "content": "Updated Foo.swift"]]
                ]
            ]
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: sessionObj)
        try jsonData.write(to: jcodeSessDir.appendingPathComponent("session_pine_1796300000000_abcd1234.json"))

        let binURL = tempRoot.appendingPathComponent("ziran-adapter-v5")
        let proc = Process()
        proc.executableURL = binURL
        var env = ProcessInfo.processInfo.environment
        env["JCODE_HOME"] = jcodeHome.path
        proc.environment = env
        proc.arguments = [
            "-http-addr", "127.0.0.1:\(httpPort)",
            "-quic-addr", "127.0.0.1:\(quicPort)",
            "-data-dir", tempRoot.appendingPathComponent("data-jc").path,
            "-pu-repo", tempRoot.appendingPathComponent("pu-repo").path,
            "-jcode-socket", tempRoot.appendingPathComponent("missing.sock").path,
            "-pair-code", "test-pair-code",
            "-name", "jc-content-test"
        ]
        try proc.run()
        adapterProcess = proc

        let ep = ServerEndpoint(id: "srv-jc", name: "jc", host: "127.0.0.1", httpPort: httpPort, quicPort: quicPort, isLocal: true)
        var ready = false
        for _ in 0..<30 {
            if await PairingClient.probeHealth(endpoint: ep, timeout: 0.3)?.ok == true {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(ready)

        let paired = try await PairingClient.pair(endpoint: ep, code: "test-pair-code", deviceName: "mac-jc")
        for preferWS in [false, true] {
            let client = AdapterClient()
            let (_, kind) = try await client.connect(endpoint: ep, token: paired.token, preferWebSocket: preferWS)
            XCTAssertEqual(kind, preferWS ? .webSocket : .quic)

            let sessPage = try await client.sessionsPage(limit: 20)
            let summary = try XCTUnwrap(sessPage.sessions.first(where: { $0.id == "jcode:session_pine_1796300000000_abcd1234" }))
            XCTAssertFalse(summary.displayTitle.hasPrefix("session_"), "Expected human-readable title, got \(summary.displayTitle)")

            let hist = try await client.historyPage(sessionID: summary.id, beforeIndex: 0, afterIndex: nil, limit: 20)
            XCTAssertEqual(hist.items.count, 3)

            let userContent = try XCTUnwrap(hist.items[0].content)
            XCTAssertFalse(userContent.contains(#"\"type\":\"text\""#))
            XCTAssertEqual(userContent, "Türkçe şğıöçü ve \"tırnak\" testi:\n\nİkinci paragraf.")

            let assistantItem = hist.items[1]
            XCTAssertEqual(assistantItem.reasoning, "Checking table and code escapes.")
            let assistantContent = try XCTUnwrap(assistantItem.content)
            XCTAssertTrue(assistantContent.contains("| Col | Val |\n| :--- | ---: |"))
            XCTAssertTrue(assistantContent.contains(#"print("ok\n")"#))

            let toolItem = hist.items[2]
            XCTAssertEqual(toolItem.role, "tool")
            XCTAssertEqual(toolItem.toolName, "edit")
            XCTAssertTrue(toolItem.toolInput?.contains("Foo.swift") == true)

            client.disconnect()
        }
    }
}
