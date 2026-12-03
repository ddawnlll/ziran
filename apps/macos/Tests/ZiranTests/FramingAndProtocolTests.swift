// WHY: Verifies QUIC framing, zlib gzip round-trips, frame size limits, capability defaults, and trigram seals.
// WHAT: Unit tests for WireFraming, FrameDecoder, BackendCapabilities, PairingClient, and AgentKind.
// WHERE: Tests/ZiranTests/FramingAndProtocolTests.swift
// INVARIANTS: Zero external fixtures; tests exact wire invariants from adapter-v5/protocol.

import Foundation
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
}
