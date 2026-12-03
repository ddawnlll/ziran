// WHY: Implements Adapter v5's length-prefixed QUIC stream framing and gzip compression using system zlib.
// WHAT: StreamType role bytes, FrameFlags, encodeFrame/decodeFrames, and RFC 1952 gzip compress/decompress.
// WHERE: Wire/Framing.swift — used by QUICTransport and tested directly against Go protocol/framing.go vectors.
// INVARIANTS: Frame cap is strictly 4 MiB checked before allocating; gzip flag 0x02 matches Go compress/gzip transparently.

import Foundation
import zlib

/// 1-byte stream role header sent as the first byte on each QUIC stream.
public enum StreamRole: UInt8, Sendable {
    case control = 0x01
    case session = 0x02
    case history = 0x03
    case metadata = 0x04
}

/// Frame flags matching adapter-v5/protocol/framing.go.
public struct FrameFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let json = FrameFlags([])
    public static let binary = FrameFlags(rawValue: 0x01)
    public static let gzip = FrameFlags(rawValue: 0x02)
}

public enum FramingError: Error, LocalizedError, Equatable {
    case frameTooLarge(Int)
    case decompressedTooLarge
    case gzipFailed(String)
    case unexpectedBinaryFrame

    public var errorDescription: String? {
        switch self {
        case .frameTooLarge(let n): return "frame size \(n) exceeds 4 MiB cap"
        case .decompressedTooLarge: return "decompressed frame exceeds 4 MiB cap"
        case .gzipFailed(let msg): return "gzip error: \(msg)"
        case .unexpectedBinaryFrame: return "expected JSON envelope frame, got binary"
        }
    }
}

public enum WireFraming {
    public static let maxFrameBytes = 4 * 1024 * 1024
    public static let compressThreshold = 2048

    /// Encodes a payload into `[uint32 big-endian len][uint8 flags][payload]`, gzip-compressing payloads > 2 KiB when smaller.
    public static func encodeFrame(flags: FrameFlags = .json, payload: Data) throws -> Data {
        if payload.count > maxFrameBytes {
            throw FramingError.frameTooLarge(payload.count)
        }
        var outPayload = payload
        var outFlags = flags
        if payload.count > compressThreshold && !flags.contains(.gzip) {
            if let compressed = try? gzipCompress(payload), compressed.count < payload.count {
                outPayload = compressed
                outFlags.insert(.gzip)
            }
        }
        var frame = Data(capacity: 5 + outPayload.count)
        var lenBE = UInt32(outPayload.count).bigEndian
        withUnsafeBytes(of: &lenBE) { frame.append(contentsOf: $0) }
        frame.append(outFlags.rawValue)
        frame.append(outPayload)
        return frame
    }

    /// Encodes an Envelope JSON object into a framed QUIC wire packet.
    public static func encodeEnvelope(_ env: Envelope, encoder: JSONEncoder = .ziranWire) throws -> Data {
        let data = try encoder.encode(env)
        return try encodeFrame(flags: .json, payload: data)
    }

    /// Compresses bytes using RFC 1952 gzip header (`windowBits = 15 + 16`) via system zlib.
    public static func gzipCompress(_ input: Data) throws -> Data {
        if input.isEmpty { return Data() }
        var stream = z_stream()
        let initErr = deflateInit2_(
            &stream,
            Z_BEST_SPEED,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initErr == Z_OK else {
            throw FramingError.gzipFailed("deflateInit2 failed (\(initErr))")
        }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: max(128, input.count / 2))
        let chunkSize = 16 * 1024
        var status: Int32 = Z_OK

        input.withUnsafeBytes { rawIn in
            guard let baseIn = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: baseIn)
            stream.avail_in = uInt(input.count)

            var buffer = [UInt8](repeating: 0, count: chunkSize)
            repeat {
                buffer.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw FramingError.gzipFailed("deflate failed (\(status))")
        }
        return output
    }

    /// Decompresses RFC 1952 gzip bytes via system zlib while enforcing the 4 MiB cap.
    public static func gzipDecompress(_ input: Data) throws -> Data {
        if input.isEmpty { return Data() }
        var stream = z_stream()
        let initErr = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initErr == Z_OK else {
            throw FramingError.gzipFailed("inflateInit2 failed (\(initErr))")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16 * 1024
        var status: Int32 = Z_OK

        input.withUnsafeBytes { rawIn in
            guard let baseIn = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: baseIn)
            stream.avail_in = uInt(input.count)

            var buffer = [UInt8](repeating: 0, count: chunkSize)
            repeat {
                buffer.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxFrameBytes {
                        status = Z_MEM_ERROR
                        return
                    }
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while status == Z_OK
        }

        if status == Z_MEM_ERROR {
            throw FramingError.decompressedTooLarge
        }
        guard status == Z_STREAM_END else {
            throw FramingError.gzipFailed("inflate failed (\(status))")
        }
        return output
    }
}

/// Incremental stream frame decoder that buffers incoming QUIC byte chunks into complete frames.
public final class FrameDecoder {
    private var buffer = Data()

    public init() {}

    /// Appends raw bytes from the stream and returns every complete decoded `(flags, payload)` frame.
    public func append(_ chunk: Data) throws -> [(FrameFlags, Data)] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }
        var frames: [(FrameFlags, Data)] = []
        while buffer.count >= 5 {
            let start = buffer.startIndex
            let b0 = UInt32(buffer[start])
            let b1 = UInt32(buffer[start + 1])
            let b2 = UInt32(buffer[start + 2])
            let b3 = UInt32(buffer[start + 3])
            let length = Int((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            if length > WireFraming.maxFrameBytes {
                buffer.removeAll()
                throw FramingError.frameTooLarge(length)
            }
            let totalLen = 5 + length
            if buffer.count < totalLen {
                break
            }
            let flags = FrameFlags(rawValue: buffer[start + 4])
            let rawPayload = buffer.subdata(in: (start + 5)..<(start + totalLen))
            buffer.removeFirst(totalLen)

            if flags.contains(.gzip) {
                let decompressed = try WireFraming.gzipDecompress(rawPayload)
                var cleanFlags = flags
                cleanFlags.remove(.gzip)
                frames.append((cleanFlags, decompressed))
            } else {
                frames.append((flags, rawPayload))
            }
        }
        return frames
    }
}
