// WHY: Generates real SwiftUI/AppKit PNG screenshots and <=10s motion clips for all 8 design movements when ZIRAN_VISUAL_OUT is set.
// WHAT: VisualSnapshotTests rendering Start, Main (Day/Night), Plan, Settings, MenuBar, Sidebar, Inspector, edge cases, and 8 motion clips via NSWindow.
// WHERE: Tests/ZiranTests/VisualSnapshotTests.swift
// INVARIANTS: Skips during normal `make test`; only writes files into ZIRAN_VISUAL_OUT when explicitly requested.

import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Ziran

final class VisualSnapshotTests: XCTestCase {
    @MainActor
    func testRenderVisualVerificationArtifactsWhenRequested() async throws {
        guard let outPath = ProcessInfo.processInfo.environment["ZIRAN_VISUAL_OUT"], !outPath.isEmpty else {
            throw XCTSkip("ZIRAN_VISUAL_OUT not set")
        }

        ZiranFont.registerBundledFonts()
        let outDir = URL(fileURLWithPath: outPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let suiteName = "ziran.visual.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults, keyPrefix: "vis.")
        let creds = CredentialStore(fallbackDir: outDir.appendingPathComponent("creds"))
        let appState = AppState(settings: settings, credentials: creds)

        // Seed realistic multi-backend visual state matching the live adapter schema.
        appState.serverName = "studio-mac"
        appState.backends = [
            BackendInfo(
                id: "jcode",
                name: "jcode",
                version: "1.0",
                agentProtocol: "agent.v1",
                healthy: true,
                capabilities: BackendCapabilities(
                    streaming: true, steering: true, cancel: true, permissions: true,
                    models: true, reasoningEffort: true, plan: true, swarm: true,
                    historyIndex: true, sessionsManage: true, checkpoints: false
                ),
                statusMessage: nil
            ),
            BackendInfo(
                id: "pu",
                name: "pu",
                version: "1.0",
                agentProtocol: "agent.v1",
                healthy: true,
                capabilities: BackendCapabilities(
                    streaming: true, steering: false, cancel: true, permissions: false,
                    models: true, reasoningEffort: false, plan: false, swarm: false,
                    historyIndex: true, sessionsManage: true, checkpoints: true
                ),
                statusMessage: nil
            )
        ]

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let s1 = SessionSummary(id: "jcode:refactor-wire", backendID: "jcode", title: "Wire v5 QUIC framing", status: "working", workingDir: "~/src/ziran", updatedAtMs: nowMs, agentLabel: "claude")
        let s2 = SessionSummary(id: "pu:lexer-fix", backendID: "pu", title: "Fix lexer escape sequences", status: "done", workingDir: "~/src/pu", updatedAtMs: nowMs - 180_000, agentLabel: "qwen")
        appState.sessions = [s1, s2]
        appState.selectedSessionID = s1.id
        appState.modelsByBackend["jcode"] = [ModelRoute(model: "claude-opus-4-6", provider: "anthropic", apiMethod: nil, available: true, detail: nil, efforts: ["low", "medium", "high"])]

        var rec = ThreadRecord(session: s1)
        rec.isAuthoritative = true
        rec.itemsByIndex[0] = HistoryItem(index: 0, role: "user", content: "Verify RFC 1952 gzip framing and add unified diff support in ThreadView.", preview: nil, byteLen: 72, stub: false, toolCallID: nil, toolName: nil, timestampMs: nil)
        rec.itemsByIndex[1] = HistoryItem(index: 1, role: "assistant", content: "I updated `Wire/Framing.swift` and verified frame round-trips across QUIC (`ziran-v5`) and WebSocket (`ziran.v5`).", preview: nil, byteLen: 112, stub: false, toolCallID: nil, toolName: nil, timestampMs: nil)
        rec.liveTools = [
            ToolCallEntry(
                id: "tc-1",
                name: "edit",
                summary: "Sources/Ziran/Wire/Framing.swift",
                input: "",
                output: "",
                meta: "+2 -1",
                isDone: true,
                presentation: .diff(DiffBlock(path: "Sources/Ziran/Wire/Framing.swift", additions: 2, deletions: 1, lines: [
                    DiffLine(id: 0, lineNumber: 41, kind: .context, text: "let flags: UInt8 = compress ? 1 : 0"),
                    DiffLine(id: 1, lineNumber: 42, kind: .deletion, text: "guard body.count <= 1_048_576 else { throw WireError.tooLarge }"),
                    DiffLine(id: 2, lineNumber: 42, kind: .addition, text: "guard body.count <= maxFrameBytes else { throw WireError.tooLarge }"),
                    DiffLine(id: 3, lineNumber: 43, kind: .addition, text: "var header = Data([0, 0, 0, 0, flags])"),
                ]))
            )
        ]
        rec.filesTouched = [FileTouchSummary(path: "Sources/Ziran/Wire/Framing.swift", additions: 2, deletions: 1)]
        rec.planSteps = [
            PlanStepItem(id: "p1", index: 1, title: "Verify adapter-v5 protocol", detail: "QUIC + WS", owner: "qwen", touchedFile: "Framing.swift", status: .done, elapsed: "1m 12s"),
            PlanStepItem(id: "p2", index: 2, title: "Render native SwiftUI workspace", detail: "Three-column + inspector", owner: "claude", touchedFile: "ThreadView.swift", status: .active, elapsed: "0m 34s"),
            PlanStepItem(id: "p3", index: 3, title: "Sign and verify Ziran.app", detail: "make app", owner: "codex", touchedFile: "Makefile", status: .waiting, elapsed: "waiting")
        ]
        rec.selectedModel = "claude-opus-4-6"
        rec.selectedEffort = "medium"
        appState.threads[s1.id] = rec

        // 1. StartView
        try capture(StartView(appState: appState), size: CGSize(width: 900, height: 520), appearance: .aqua, to: outDir.appendingPathComponent("start.png"))

        // 2. MainWindowView Day
        settings.appearance = .light
        try capture(MainWindowView(appState: appState), size: CGSize(width: 1180, height: 740), appearance: .aqua, to: outDir.appendingPathComponent("main-day.png"))

        // 3. MainWindowView Night
        settings.appearance = .dark
        try capture(MainWindowView(appState: appState), size: CGSize(width: 1180, height: 740), appearance: .darkAqua, to: outDir.appendingPathComponent("main-night.png"))

        // 4. PlanView Day
        settings.appearance = .light
        appState.threadSubView = .plan
        try capture(MainWindowView(appState: appState), size: CGSize(width: 1180, height: 740), appearance: .aqua, to: outDir.appendingPathComponent("plan-day.png"))
        appState.threadSubView = .thread

        // 5. SettingsView & MenuBarView + Sidebar & Inspector renders
        try capture(SettingsView(appState: appState), size: CGSize(width: 760, height: 500), appearance: .aqua, to: outDir.appendingPathComponent("settings.png"))
        try capture(MenuBarView(appState: appState), size: CGSize(width: 340, height: 420), appearance: .aqua, to: outDir.appendingPathComponent("menubar.png"))
        try capture(SidebarView(appState: appState, renamingSession: .constant(nil)), size: CGSize(width: 260, height: 740), appearance: .aqua, to: outDir.appendingPathComponent("sidebar-day.png"))
        try capture(InspectorView(appState: appState, sessionID: s1.id), size: CGSize(width: 260, height: 740), appearance: .aqua, to: outDir.appendingPathComponent("inspector-day.png"))

        // 5b. Edge-case screenshot: long title, very long message, unconfirmed send, error notice
        let edgeSID = "jcode:edge-long"
        let edgeSess = SessionSummary(
            id: edgeSID,
            backendID: "jcode",
            title: "Investigate extraordinarily long session title truncation across narrow and wide macOS windows without clipping",
            status: "error",
            workingDir: "~/src/very/deeply/nested/workspace/directory/jcode-mobile-app/apps/macos",
            updatedAtMs: nowMs,
            agentLabel: "crane"
        )
        var edgeRec = ThreadRecord(session: edgeSess)
        edgeRec.isAuthoritative = true
        edgeRec.lastError = "Adapter returned backend unavailable while reconciling journal."
        edgeRec.itemsByIndex[0] = HistoryItem(
            index: 0,
            role: "user",
            content: String(repeating: "Verify that very long prose messages wrap comfortably within the 760pt reading column and never clip or push the send stamp off screen. ", count: 4),
            preview: nil, byteLen: 500, stub: false, toolCallID: nil, toolName: nil, timestampMs: nowMs
        )
        edgeRec.totalMessageCount = 1
        edgeRec.pendingSends = [
            PendingMessage(id: "op-edge", sessionID: edgeSID, text: "Check pending send unconfirmed banner", state: .deliveryUnconfirmed("connection dropped before confirmation"))
        ]
        appState.threads[edgeSID] = edgeRec
        try capture(ThreadView(appState: appState, sessionID: edgeSID).background(ZiranColor.paper), size: CGSize(width: 820, height: 640), appearance: .aqua, to: outDir.appendingPathComponent("edge-cases.png"))

        // 5c. Rich Markdown + Tables + Syntax-Highlighted Code + Math + Turkish/CJK + Narrow Window
        let richSID = "jcode:rich-md"
        let richSess = SessionSummary(
            id: richSID,
            backendID: "jcode",
            title: "Rendering overhaul & Türkçe Markdown",
            status: "done",
            workingDir: "~/src/ziran",
            updatedAtMs: nowMs,
            agentLabel: "fox"
        )
        var richRec = ThreadRecord(session: richSess)
        richRec.isAuthoritative = true
        richRec.itemsByIndex[0] = HistoryItem(
            index: 0,
            role: "user",
            content: "Tablo, kod bloğu, iç içe liste ve Türkçe karakterleri test et.",
            byteLen: 60
        )
        richRec.itemsByIndex[1] = HistoryItem(
            index: 1,
            role: "assistant",
            content: """
            ## Özet — Rendering Mimarisi

            Türkçe **şğıöçü**, Almanca *äöüß*, Çince 自然无为 ve satır içi kod `MarkdownDocumentParser.parse()` ile uyumlu.
            Satır içi matematik: $E = mc^2$ ve \\(\\alpha_i + \\beta^2\\); fiyatlar $100 ve `$HOME` korunur.

            > Tek bir `NSTextView` (TextKit 2) içinde çoklu paragraf seçimi ve alıntı çizgisi.

            - [x] `swift-markdown` (cmark-gfm) AST
            - [ ] 10k mesaj stres testi
              1. Paylaşımlı sütun genişliği (`Grid`)
              2. Yatay kaydırmalı kod blokları

            | Bileşen | Durum | Bellek |
            | :--- | :---: | ---: |
            | `MarkdownView` | Hazır | 42 MB |
            | `HighlightSwift` | Aktif | +4 MB |

            ```swift
            struct Greeting {
                let message = "Merhaba\\nDünya"
            }
            ```

            $$
            \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}
            $$
            """,
            byteLen: 720
        )
        richRec.totalMessageCount = 2
        appState.threads[richSID] = richRec
        try capture(ThreadView(appState: appState, sessionID: richSID).background(ZiranColor.paper), size: CGSize(width: 820, height: 820), appearance: .aqua, to: outDir.appendingPathComponent("rich-markdown-day.png"))
        settings.appearance = .dark
        try capture(ThreadView(appState: appState, sessionID: richSID).background(ZiranColor.paper), size: CGSize(width: 820, height: 820), appearance: .darkAqua, to: outDir.appendingPathComponent("rich-markdown-night.png"))
        settings.appearance = .light
        try capture(ThreadView(appState: appState, sessionID: richSID).background(ZiranColor.paper), size: CGSize(width: 520, height: 740), appearance: .aqua, to: outDir.appendingPathComponent("narrow-window.png"))

        // 6. Eight focused <=10s motion clips covering every design movement.
        try recordClip(name: "clip-window-open", size: CGSize(width: 900, height: 520), appearance: .aqua, outDir: outDir) {
            StartView(appState: appState)
        } steps: { capture in
            for _ in 0..<12 { try capture(0.05) }
        }

        // Streaming clip: reasoning -> running tool + InkFlowLine -> tool_done diff -> text_delta -> turn_done (zero jump)
        let streamSID = "jcode:stream-clip"
        let streamSess = SessionSummary(id: streamSID, backendID: "jcode", title: "Stream smoothness check", status: "working", workingDir: "~/src/ziran", updatedAtMs: nowMs, agentLabel: "fox")
        appState.sessions.insert(streamSess, at: 0)
        var sRec = ThreadRecord(session: streamSess)
        sRec.isAuthoritative = true
        sRec.itemsByIndex[0] = HistoryItem(index: 0, role: "user", content: "Check reconnect backoff and keep framing clean.", preview: nil, byteLen: 46, stub: false, toolCallID: nil, toolName: nil, timestampMs: nowMs)
        sRec.totalMessageCount = 1
        appState.threads[streamSID] = sRec
        appState.selectedSessionID = streamSID
        appState.threadSubView = .thread

        try recordClip(name: "clip-streaming", size: CGSize(width: 820, height: 640), appearance: .aqua, outDir: outDir) {
            ThreadView(appState: appState, sessionID: streamSID)
                .background(ZiranColor.paper)
        } steps: { capture in
            try capture(0.06)
            appState.applySessionEvent(SessionEvent(kind: "turn_started", sessionID: streamSID, turnID: "t-vis", operationID: nil, text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "working", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: nowMs), seq: 1)
            appState.applySessionEvent(SessionEvent(kind: "reasoning_delta", sessionID: streamSID, turnID: "t-vis", operationID: nil, text: "Inspecting backoff timer and framing cap.", callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: nil, title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: nowMs + 10), seq: 2)
            for _ in 0..<5 { try capture(0.06) }
            appState.applySessionEvent(SessionEvent(kind: "tool_start", sessionID: streamSID, turnID: "t-vis", operationID: nil, text: nil, callID: "tc-s1", toolName: "edit", toolInput: "Framing.swift", toolOutput: nil, error: nil, status: nil, title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: nowMs + 20), seq: 3)
            for _ in 0..<7 { try capture(0.06) }
            let diffTxt = "--- a/Wire/Framing.swift\n+++ b/Wire/Framing.swift\n@@ -40,2 +40,3 @@\n-let timeout = 5\n+let timeout = 15\n+let retries = 3"
            appState.applySessionEvent(SessionEvent(kind: "tool_done", sessionID: streamSID, turnID: "t-vis", operationID: nil, text: nil, callID: "tc-s1", toolName: "edit", toolInput: nil, toolOutput: diffTxt, error: nil, status: nil, title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: nowMs + 30), seq: 4)
            for _ in 0..<5 { try capture(0.06) }
            for chunk in ["The backoff holds. ", "Missed frames replay in order ", "without shifting layout."] {
                appState.applySessionEvent(SessionEvent(kind: "text_delta", sessionID: streamSID, turnID: "t-vis", operationID: nil, text: chunk, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: nil, title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: nowMs + 40), seq: nil)
                for _ in 0..<4 { try capture(0.06) }
            }
            appState.applySessionEvent(SessionEvent(kind: "turn_done", sessionID: streamSID, turnID: "t-vis", operationID: nil, text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "done", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: nowMs + 50), seq: 5)
            for _ in 0..<6 { try capture(0.06) }
        }

        // Session switch clip: sidebar painting cross-fade + thread wash cross-fade
        struct SwitchHarness: View {
            @Bindable var appState: AppState
            let fallbackID: String
            var body: some View {
                let sid = appState.selectedSessionID ?? fallbackID
                HStack(spacing: 0) {
                    SidebarView(appState: appState, renamingSession: .constant(nil)).frame(width: 260)
                    ZStack(alignment: .top) {
                        ZiranColor.paper
                        ThreadWashHeader(scene: appState.settings.scene(for: sid, serverID: appState.settings.activeServerID))
                        ThreadView(appState: appState, sessionID: sid)
                    }
                }
            }
        }
        appState.settings.setScene(.peaks, for: s1.id, serverID: appState.settings.activeServerID)
        appState.settings.setScene(.riders, for: s2.id, serverID: appState.settings.activeServerID)
        appState.selectedSessionID = s1.id
        try recordClip(name: "clip-session-switch", size: CGSize(width: 960, height: 640), appearance: .aqua, outDir: outDir) {
            SwitchHarness(appState: appState, fallbackID: s1.id)
        } steps: { capture in
            for _ in 0..<5 { try capture(0.06) }
            appState.selectedSessionID = s2.id
            for _ in 0..<10 { try capture(0.06) }
            appState.selectedSessionID = s1.id
            for _ in 0..<8 { try capture(0.06) }
        }

        // Panels & sheets clip: Go-To palette (⌘K) open & close
        struct PaletteHarness: View {
            @Bindable var appState: AppState
            let sid: String
            var body: some View {
                ZStack {
                    ZiranColor.paper
                    ThreadView(appState: appState, sessionID: sid)
                    if appState.showGoToPalette {
                        GoToPaletteView(appState: appState)
                            .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                    }
                }
                .animation(ZiranMotion.ease(ZiranMotion.popoverDuration), value: appState.showGoToPalette)
            }
        }
        appState.showGoToPalette = false
        try recordClip(name: "clip-panels-sheets", size: CGSize(width: 960, height: 640), appearance: .aqua, outDir: outDir) {
            PaletteHarness(appState: appState, sid: s1.id)
        } steps: { capture in
            for _ in 0..<4 { try capture(0.06) }
            appState.showGoToPalette = true
            for _ in 0..<10 { try capture(0.06) }
            appState.showGoToPalette = false
            for _ in 0..<6 { try capture(0.06) }
        }

        // Send & Stop clip: draft -> send -> active Stop button -> Stop clears cleanly
        appState.settings.setDraft("Verify stop transition cleanly.", for: s1.id, serverID: appState.settings.activeServerID)
        try recordClip(name: "clip-send-stop", size: CGSize(width: 820, height: 640), appearance: .aqua, outDir: outDir) {
            ThreadView(appState: appState, sessionID: s1.id).background(ZiranColor.paper)
        } steps: { capture in
            for _ in 0..<4 { try capture(0.06) }
            appState.threads[s1.id]?.activeTurnID = "t-stop-demo"
            appState.settings.setDraft("", for: s1.id, serverID: appState.settings.activeServerID)
            for _ in 0..<10 { try capture(0.06) }
            appState.threads[s1.id]?.activeTurnID = nil
            for _ in 0..<6 { try capture(0.06) }
        }

        // Connection status clip: connected -> reconnecting (calm pulse + inline reconnect banner) -> connected
        let srv = ServerEndpoint(id: "srv-vis", name: "studio-mac", host: "127.0.0.1", httpPort: 7644, quicPort: 7645, isLocal: true)
        appState.settings.upsertServer(srv)
        try recordClip(name: "clip-connection-status", size: CGSize(width: 260, height: 480), appearance: .aqua, outDir: outDir) {
            SidebarView(appState: appState, renamingSession: .constant(nil))
        } steps: { capture in
            appState.connectionStatus = .connected(.quic)
            for _ in 0..<5 { try capture(0.07) }
            appState.connectionStatus = .reconnecting("socket dropped")
            for _ in 0..<10 { try capture(0.07) }
            appState.connectionStatus = .connected(.quic)
            for _ in 0..<5 { try capture(0.07) }
        }

        // Plan & Swarm clip: step progression + Swarm view
        struct PlanSwarmHarness: View {
            @Bindable var appState: AppState
            let sid: String
            var body: some View {
                ZStack {
                    ZiranColor.paper
                    if appState.threadSubView == .plan {
                        PlanView(appState: appState, sessionID: sid)
                    } else {
                        SwarmView(appState: appState, sessionID: sid)
                    }
                }
                .animation(ZiranMotion.ease(ZiranMotion.controlDuration), value: appState.threadSubView)
            }
        }
        try recordClip(name: "clip-plan-swarm", size: CGSize(width: 820, height: 600), appearance: .aqua, outDir: outDir) {
            PlanSwarmHarness(appState: appState, sid: s1.id)
        } steps: { capture in
            appState.threadSubView = .plan
            for _ in 0..<6 { try capture(0.07) }
            if var tr = appState.threads[s1.id], tr.planSteps.count >= 3 {
                tr.planSteps[1].status = .done
                tr.planSteps[1].elapsed = "done"
                tr.planSteps[2].status = .active
                tr.planSteps[2].elapsed = "working"
                appState.threads[s1.id] = tr
            }
            for _ in 0..<8 { try capture(0.07) }
            appState.threadSubView = .swarm
            for _ in 0..<6 { try capture(0.07) }
            appState.threadSubView = .thread
        }

        // Menu bar clip: permission card -> resolved in place
        appState.threads[s1.id]?.pendingPermissions = [
            PermissionPrompt(requestID: "perm-vis", sessionID: s1.id, toolName: "bash", description: "rm -rf target/debug/incremental")
        ]
        try recordClip(name: "clip-menubar", size: CGSize(width: 340, height: 420), appearance: .aqua, outDir: outDir) {
            MenuBarView(appState: appState)
        } steps: { capture in
            for _ in 0..<8 { try capture(0.07) }
            appState.threads[s1.id]?.pendingPermissions = []
            for _ in 0..<8 { try capture(0.07) }
        }
    }

    @MainActor
    private func recordClip<V: View>(
        name: String,
        size: CGSize,
        appearance: NSAppearance.Name,
        outDir: URL,
        @ViewBuilder content: () -> V,
        steps: ((_ delay: TimeInterval) throws -> Void) throws -> Void
    ) throws {
        let host = NSHostingView(rootView: content().frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: appearance)
        host.wantsLayer = true

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.displayIfNeeded()

        var frames: [CGImage] = []
        try steps { delay in
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(delay))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                if let cg = rep.cgImage { frames.append(cg) }
            }
        }
        try writeAnimatedGIF(frames: frames, frameDelay: 0.08, to: outDir.appendingPathComponent("\(name).gif"))
    }

    @MainActor
    private func renderCGImage<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name) -> CGImage? {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: appearance)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.22))

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage
    }

    @MainActor
    private func capture<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, to url: URL) throws {
        guard let cg = renderCGImage(view, size: size, appearance: appearance) else {
            throw NSError(domain: "VisualSnapshot", code: 1)
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "VisualSnapshot", code: 2)
        }
        try data.write(to: url)
    }

    private func writeAnimatedGIF(frames: [CGImage], frameDelay: Double, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else {
            throw NSError(domain: "VisualSnapshot", code: 3)
        }
        let gifProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(dest, gifProps)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: frameDelay]] as CFDictionary
        for img in frames {
            CGImageDestinationAddImage(dest, img, frameProps)
        }
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "VisualSnapshot", code: 4)
        }
    }
}
