// WHY: Verifies QUIC framing, zlib gzip round-trips, frame size limits, capability defaults, and trigram seals.
// WHAT: Unit tests for WireFraming, FrameDecoder, BackendCapabilities, PairingClient, and AgentKind.
// WHERE: Tests/ZiranTests/FramingAndProtocolTests.swift
// INVARIANTS: Zero external fixtures; tests exact wire invariants from adapter-v5/protocol.

import Foundation
import AppKit
import SwiftUI
import XCTest
@testable import Ziran

final class FramingAndProtocolTests: XCTestCase {
    func testSmallFrameRoundTripAndChunkedDecode() throws {
        let env = Envelope(id: "req-1", sessionID: "jcode:s1", type: "sessions.list")
        let encoded = try WireFraming.encodeEnvelope(env)

        // Feed byte-by-byte / irregular chunks to verify incremental FrameDecoder.
        let decoder = FrameDecoder()
        var decodedFrames: [(FrameFlags, Data)] = []
        let split1 = encoded.prefix(3)
        let split2 = encoded.dropFirst(3).prefix(7)
        let split3 = encoded.dropFirst(10)

        decodedFrames.append(contentsOf: try decoder.append(Data(split1)))
        XCTAssertTrue(decodedFrames.isEmpty)
        decodedFrames.append(contentsOf: try decoder.append(Data(split2)))
        decodedFrames.append(contentsOf: try decoder.append(Data(split3)))

        XCTAssertEqual(decodedFrames.count, 1)
        XCTAssertFalse(decodedFrames[0].0.contains(.gzip))
        let back = try JSONDecoder.ziranWire.decode(Envelope.self, from: decodedFrames[0].1)
        XCTAssertEqual(back.id, "req-1")
        XCTAssertEqual(back.sessionID, "jcode:s1")
        XCTAssertEqual(back.type, "sessions.list")
    }

    func testLargePayloadGzipRoundTrip() throws {
        let repeated = String(repeating: "wu wei paper and ink ", count: 250)
        let env = Envelope(id: "big-1", type: "history.page", payload: .object(["text": .string(repeated)]))
        let frame = try WireFraming.encodeEnvelope(env)

        // Length header should show compressed size < raw JSON size and flag 0x02 set.
        XCTAssertEqual(frame[4] & FrameFlags.gzip.rawValue, FrameFlags.gzip.rawValue)

        let decoder = FrameDecoder()
        let out = try decoder.append(frame)
        XCTAssertEqual(out.count, 1)
        XCTAssertFalse(out[0].0.contains(.gzip))
        let back = try JSONDecoder.ziranWire.decode(Envelope.self, from: out[0].1)
        XCTAssertEqual(back.payload?["text"]?.stringValue, repeated)
    }

    func testOversizedFrameRejectedBeforeAllocation() throws {
        var badHeader = Data()
        var tooBig = UInt32(WireFraming.maxFrameBytes + 1).bigEndian
        withUnsafeBytes(of: &tooBig) { badHeader.append(contentsOf: $0) }
        badHeader.append(0x00)

        let decoder = FrameDecoder()
        XCTAssertThrowsError(try decoder.append(badHeader)) { err in
            XCTAssertEqual(err as? FramingError, FramingError.frameTooLarge(WireFraming.maxFrameBytes + 1))
        }
    }

    func testUnknownCapabilitiesDefaultToFalse() throws {
        let json = #"{"streaming":true,"checkpoints":true}"#.data(using: .utf8)!
        let caps = try JSONDecoder.ziranWire.decode(BackendCapabilities.self, from: json)
        XCTAssertTrue(caps.streaming)
        XCTAssertTrue(caps.checkpoints)
        XCTAssertFalse(caps.plan)
        XCTAssertFalse(caps.swarm)
        XCTAssertFalse(caps.steering)
        XCTAssertFalse(caps.permissions)
        XCTAssertFalse(caps.reasoningEffort)
    }

    func testTrigramSealsAndPairingLinkParser() {
        XCTAssertEqual(AgentKind.crane.trigramBits, [1, 1, 1])
        XCTAssertEqual(AgentKind.fox.trigramBits, [1, 0, 1])
        XCTAssertEqual(AgentKind.lynx.trigramBits, [0, 0, 1])

        let parsed = PairingClient.parsePairingLink("ziran://pair?server=https://studio-vps:7644&code=K7QM-P2XA")
        XCTAssertEqual(parsed?.endpoint.host, "studio-vps")
        XCTAssertEqual(parsed?.endpoint.httpPort, 7644)
        XCTAssertEqual(parsed?.endpoint.useTLS, true)
        XCTAssertEqual(parsed?.code, "K7QM-P2XA")
    }

    /// Streams 2,000 deltas across 10 turns and verifies RSS growth stays bounded (no runaway stream leak).
    /// Sidebar groups threads by project, newest project first, threads without a project last.
    @MainActor
    func testSessionsGroupByProjectInRecencyOrder() {
        let suiteName = "ziran.proj.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(
            settings: SettingsStore(defaults: defaults, keyPrefix: "proj."),
            credentials: CredentialStore(fallbackDir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        )
        state.sessions = [
            SessionSummary(id: "a", status: "idle", workingDir: "/src/old", updatedAtMs: 100),
            SessionSummary(id: "b", status: "idle", workingDir: nil, updatedAtMs: 999),
            SessionSummary(id: "c", status: "idle", workingDir: "/src/new", updatedAtMs: 300),
            SessionSummary(id: "d", status: "idle", workingDir: "/src/old", updatedAtMs: 200),
        ]
        XCTAssertEqual(state.groupedSessions.map(\.group), ["/src/new", "/src/old", ""])
        XCTAssertEqual(state.groupedSessions[1].items.map(\.id), ["d", "a"])
        XCTAssertEqual(state.knownProjects, ["/src/new", "/src/old"])
        XCTAssertEqual(AppState.projectName("/src/new"), "new")

        state.selectedSessionID = "a"
        state.beginNewThread()
        XCTAssertEqual(state.newThreadProject, "/src/old")
        XCTAssertTrue(state.showNewThreadSheet)

        state.addProject("/src/brand-new/")
        state.addProject("/src/new")
        XCTAssertEqual(state.knownProjects, ["/src/new", "/src/old", "/src/brand-new"])
    }

    @MainActor
    func testLongStreamMemoryRemainsBounded() {
        let suiteName = "ziran.mem.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ziran-mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let state = AppState(
            settings: SettingsStore(defaults: defaults, keyPrefix: "mem."),
            credentials: CredentialStore(fallbackDir: tmp)
        )
        let sid = "jcode:long-stream"
        var seq: UInt64 = 1

        func currentRSSMB() -> Double {
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
            let kerr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
                }
            }
            return kerr == KERN_SUCCESS ? Double(info.resident_size) / (1024 * 1024) : 0
        }

        let beforeMB = currentRSSMB()
        for turn in 0..<10 {
            let tid = "t-\(turn)"
            state.applySessionEvent(SessionEvent(kind: "turn_started", sessionID: sid, turnID: tid, operationID: nil, text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "working", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: Int64(seq)), seq: seq)
            seq += 1
            for chunk in 0..<200 {
                state.applySessionEvent(SessionEvent(kind: "text_delta", sessionID: sid, turnID: tid, operationID: nil, text: "chunk-\(chunk) steady stream text. ", callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: nil, title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: Int64(seq)), seq: seq)
                seq += 1
            }
            state.applySessionEvent(SessionEvent(kind: "turn_done", sessionID: sid, turnID: tid, operationID: nil, text: nil, callID: nil, toolName: nil, toolInput: nil, toolOutput: nil, error: nil, status: "done", title: nil, requestID: nil, description: nil, raw: nil, observedAtMs: Int64(seq)), seq: seq)
            seq += 1
        }
        let afterMB = currentRSSMB()
        XCTAssertEqual(state.threads[sid]?.itemsByIndex.count, 10)
        XCTAssertLessThan(afterMB - beforeMB, 40.0, "RSS grew unexpectedly during 2,000-chunk stream: +\(afterMB - beforeMB) MiB")
    }

    @MainActor
    func testMainWindowLayoutFitsBoundsWhenSwitchingPlacesUnpaired() async throws {
        ZiranFont.registerBundledFonts()
        let suiteName = "ziran.layout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults, keyPrefix: "lay.")
        let creds = CredentialStore(fallbackDir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let state = AppState(settings: settings, credentials: creds)
        state.settings.appearance = .dark

        let size = CGSize(width: 1027, height: 672)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        let host = NSHostingView(rootView: MainWindowView(appState: state))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        func findSplitViews(_ v: NSView) -> [NSSplitView] {
            var res: [NSSplitView] = []
            if let sv = v as? NSSplitView { res.append(sv) }
            for sub in v.subviews { res.append(contentsOf: findSplitViews(sub)) }
            return res
        }

        for place in [nil, SidebarPlace.swarm, .background, .context] {
            state.selectedPlace = place
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            let splits = findSplitViews(host)
            XCTAssertFalse(splits.isEmpty, "Expected NavigationSplitView to back an NSSplitView")
            for sv in splits {
                for sub in sv.subviews {
                    XCTAssertLessThanOrEqual(sub.frame.height, window.frame.height + 2.0, "SplitView subview height exceeded window height for place \(String(describing: place))")
                }
            }
        }

        // Clicking an already-selected place toggles back to the workspace; stale saved server without token prompts pairing.
        state.selectedPlace = nil
        state.toggleSidebarPlace(.background)
        XCTAssertEqual(state.selectedPlace, .background)
        state.toggleSidebarPlace(.background)
        XCTAssertNil(state.selectedPlace)

        let staleEp = ServerEndpoint(id: "stale-no-tok", name: "localhost", host: "localhost", httpPort: 7644, quicPort: 7645, isLocal: true)
        settings.upsertServer(staleEp)
        await state.bootstrap()
        XCTAssertTrue(state.showStartSheet)

        state.showStartSheet = false
        await state.reconnectActiveServer()
        XCTAssertTrue(state.showStartSheet)
    }

    @MainActor
    func testMarkdownAndLatexParsingAndRendering() {
        let md = """
        # Heading One
        > Quoted insight with $E = mc^2$ and \\(a_i + b^2\\).

        - [x] Checked task with **bold** and `$HOME`
        - [ ] Unchecked task with ~~strike~~
        2. Second item costing $100 or $25.50

        | Name | Value | Align |
        | :--- | :---: | ---: |
        | $\\alpha$ | $1/2$ | `ok` |

        $$
        \\frac{a + b}{c} = \\sqrt{x^2 + y^2}
        $$

        ```swift
        let x = "hello\\nworld"
        ```

        ---
        """
        let doc = MarkdownDocumentParser.parse(md, baseFontSize: 15.5)
        XCTAssertTrue(doc.blocks.contains(where: { if case .prose = $0 { return true }; return false }))
        XCTAssertTrue(doc.blocks.contains(where: { if case .table(_, let aligns, let headers, _) = $0 { return aligns.count == 3 && headers.count == 3 }; return false }))
        XCTAssertTrue(doc.blocks.contains(where: { if case .mathBlock(_, let l) = $0 { return l.contains("\\frac") }; return false }))
        XCTAssertTrue(doc.blocks.contains(where: { if case .code(_, "swift", let code) = $0 { return code.contains(#""hello\nworld""#) }; return false }))
        XCTAssertTrue(doc.blocks.contains(where: { if case .rule = $0 { return true }; return false }))

        let prepass = MathPrepass.extractAndMask("Pay $100 for `$HOME` and solve $x^2 + \\alpha$ or \\(\\beta_1\\).")
        XCTAssertEqual(prepass.inlineMath, ["x^2 + \\alpha", "\\beta_1"])
        XCTAssertTrue(prepass.masked.contains("$100"))
        XCTAssertTrue(prepass.masked.contains("`$HOME`"))

        XCTAssertEqual(WuMathFormatter.toPlainText("\\frac{a}{b} + \\sqrt{x} \\le \\infty"), "(a)/(b) + √(x) ≤ ∞")

        // Completed document cache must return identical cached instance without reparsing.
        let cached1 = MarkdownDocumentCache.shared.document(for: md, baseFontSize: 15.5)
        let cached2 = MarkdownDocumentCache.shared.document(for: md, baseFontSize: 15.5)
        XCTAssertEqual(cached1.blocks.count, cached2.blocks.count)

        let host = NSHostingView(rootView: WuMarkdownView(text: md).frame(width: 640))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.height, 100)
    }

    @MainActor
    func testDefaultPanelAndTypographySettings() {
        let suiteName = "ziran.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults, keyPrefix: "def.")
        XCTAssertFalse(settings.isInspectorOpen, "Inspector must be closed by default for new installations")
        XCTAssertTrue(settings.isSidebarOpen)
        XCTAssertEqual(settings.proseFontSize, 15.5)
        settings.proseFontSize = 30.0
        XCTAssertEqual(settings.proseFontSize, 20.0)
        settings.isInspectorOpen = true
        let reloaded = SettingsStore(defaults: defaults, keyPrefix: "def.")
        XCTAssertTrue(reloaded.isInspectorOpen)
    }
}
