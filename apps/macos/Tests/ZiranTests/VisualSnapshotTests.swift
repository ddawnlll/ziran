// WHY: Generates real SwiftUI/AppKit PNG screenshots and a <=10s motion clip when ZIRAN_VISUAL_OUT is set.
// WHAT: VisualSnapshotTests rendering Start, Main (Day/Night), Plan, Swarm, Settings, MenuBar, and a motion GIF via NSWindow.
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

        // 6. Short <=10s motion clip (switching threads + switching into Plan)
        var frames: [CGImage] = []
        let seqView1 = MainWindowView(appState: appState)
        for _ in 0..<4 {
            if let cg = renderCGImage(seqView1, size: CGSize(width: 960, height: 620), appearance: .aqua) { frames.append(cg) }
        }
        appState.threadSubView = .plan
        for _ in 0..<4 {
            if let cg = renderCGImage(seqView1, size: CGSize(width: 960, height: 620), appearance: .aqua) { frames.append(cg) }
        }
        settings.appearance = .dark
        appState.threadSubView = .thread
        for _ in 0..<4 {
            if let cg = renderCGImage(seqView1, size: CGSize(width: 960, height: 620), appearance: .darkAqua) { frames.append(cg) }
        }
        try writeAnimatedGIF(frames: frames, frameDelay: 0.45, to: outDir.appendingPathComponent("motion.gif"))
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
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))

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
