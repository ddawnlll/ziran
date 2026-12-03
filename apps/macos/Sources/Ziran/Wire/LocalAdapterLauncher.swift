// WHY: Automatically locates (or builds from repo fallback) and starts local `ziran-adapter-v5` when the user presses "Use local".
// WHAT: LocalAdapterLauncher with bundled/PATH/repo discovery, enriched PATH for jcode/pu, detached launch, log capture, and /health wait.
// WHERE: Wire/LocalAdapterLauncher.swift — called by AppState.connectLocalAdapter when localhost:7644 is not yet listening.
// INVARIANTS: Never kills or restarts an already-running daemon or adapter; launched adapter survives app quit; never blocks MainActor.

import Foundation

public enum LocalAdapterLaunchError: Error, LocalizedError {
    case binaryNotFound
    case buildFailed(String)
    case exitedEarly(Int32, String)
    case healthTimedOut(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "Could not find ziran-adapter-v5 (checked app bundle, PATH, and adapter-v5 source). Install it or build via make app."
        case .buildFailed(let detail):
            return "Failed to build ziran-adapter-v5: \(detail)"
        case .exitedEarly(let code, let detail):
            return detail.isEmpty
                ? "Local ziran-adapter-v5 exited immediately (status \(code))."
                : "Local ziran-adapter-v5 exited (\(code)): \(detail)"
        case .healthTimedOut(let detail):
            return detail.isEmpty
                ? "Local ziran-adapter-v5 started but did not answer /health in time."
                : "Local ziran-adapter-v5 did not become ready: \(detail)"
        }
    }
}

/// Discovers and launches a local `ziran-adapter-v5` instance on demand.
public enum LocalAdapterLauncher {
    /// Finds an existing `ziran-adapter-v5` executable in the app bundle, Application Support cache, or PATH.
    public static func locateExistingBinary(
        bundleURL: URL = Bundle.main.bundleURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        var candidates: [URL] = [
            bundleURL.appendingPathComponent("Contents/Helpers/ziran-adapter-v5"),
            cachedBinaryURL(),
            home.appendingPathComponent(".local/bin/ziran-adapter-v5"),
            home.appendingPathComponent("bin/ziran-adapter-v5"),
            URL(fileURLWithPath: "/opt/homebrew/bin/ziran-adapter-v5"),
            URL(fileURLWithPath: "/usr/local/bin/ziran-adapter-v5"),
        ]

        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("ziran-adapter-v5"))
            }
        }

        for url in candidates {
            if fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Finds the `adapter-v5` Go module directory when running from a source checkout.
    public static func locateAdapterSourceDirectory(bundleURL: URL = Bundle.main.bundleURL) -> URL? {
        let fm = FileManager.default
        let roots: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath),
            bundleURL.deletingLastPathComponent(),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent(),
        ]
        for start in roots {
            var dir = start.standardizedFileURL
            for _ in 0..<8 {
                let candidate = dir.appendingPathComponent("adapter-v5", isDirectory: true)
                let mainGo = candidate.appendingPathComponent("cmd/ziran-adapter-v5/main.go")
                if fm.fileExists(atPath: mainGo.path) {
                    return candidate
                }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        return nil
    }

    /// Resolves `ziran-adapter-v5`, compiling it into Application Support from a local repo checkout if needed.
    public static func resolveOrBuildBinary(
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> URL {
        if let existing = locateExistingBinary() {
            return existing
        }
        guard let sourceDir = locateAdapterSourceDirectory(),
              let goBin = locateGoBinary() else {
            throw LocalAdapterLaunchError.binaryNotFound
        }

        onStatus?("Building local adapter…")
        let target = cachedBinaryURL()
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

        return try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = goBin
            proc.currentDirectoryURL = sourceDir
            proc.arguments = ["build", "-o", target.path, "./cmd/ziran-adapter-v5"]
            proc.environment = enrichedEnvironment()
            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe
            proc.terminationHandler = { p in
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if p.terminationStatus == 0 && FileManager.default.isExecutableFile(atPath: target.path) {
                    cont.resume(returning: target)
                } else {
                    cont.resume(throwing: LocalAdapterLaunchError.buildFailed(errText.isEmpty ? "exit \(p.terminationStatus)" : errText))
                }
            }
            do {
                try proc.run()
            } catch {
                cont.resume(throwing: LocalAdapterLaunchError.buildFailed(error.localizedDescription))
            }
        }
    }

    /// Starts `ziran-adapter-v5` on `httpPort`/`quicPort` in the background and waits until `/health` returns ok.
    @discardableResult
    public static func startAndWait(
        httpPort: Int,
        quicPort: Int,
        pairCode: String,
        serverName: String,
        dataDir: URL? = nil,
        timeoutSeconds: TimeInterval = 6.0,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> Process {
        let binary = try await resolveOrBuildBinary(onStatus: onStatus)
        onStatus?("Starting local adapter…")

        let logURL = defaultSupportDirectory().appendingPathComponent("adapter-v5-\(httpPort).log")
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)

        let proc = Process()
        proc.executableURL = binary
        var args = [
            "-http-addr", "127.0.0.1:\(httpPort)",
            "-quic-addr", "127.0.0.1:\(quicPort)",
            "-pair-code", pairCode,
            "-name", serverName,
        ]
        if let dataDir {
            args.append(contentsOf: ["-data-dir", dataDir.path])
        }
        proc.arguments = args
        proc.environment = enrichedEnvironment()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = logHandle
        proc.standardError = logHandle
        try proc.run()
        try? logHandle.close()

        let endpoint = ServerEndpoint(
            id: "local-\(httpPort)",
            name: serverName,
            host: "127.0.0.1",
            httpPort: httpPort,
            quicPort: quicPort,
            useTLS: false,
            isLocal: true
        )

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let health = await PairingClient.probeHealth(endpoint: endpoint, timeout: 0.5), health.ok {
                return proc
            }
            if !proc.isRunning {
                let tail = readLogTail(logURL)
                throw LocalAdapterLaunchError.exitedEarly(proc.terminationStatus, tail)
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }

        let tail = readLogTail(logURL)
        throw LocalAdapterLaunchError.healthTimedOut(tail)
    }

    /// Returns an environment with common user/Homebrew binary paths prepended so `jcode` and `pu` are found from Finder launches.
    public static func enrichedEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extras = [
            "\(home)/.local/bin",
            "\(home)/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        for entry in extras + existing where !entry.isEmpty && !merged.contains(entry) {
            merged.append(entry)
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    private static func defaultSupportDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport.appendingPathComponent("Ziran", isDirectory: true)
    }

    private static func cachedBinaryURL() -> URL {
        defaultSupportDirectory().appendingPathComponent("bin/ziran-adapter-v5")
    }

    private static func locateGoBinary() -> URL? {
        let fm = FileManager.default
        var candidates = [
            URL(fileURLWithPath: "/opt/homebrew/bin/go"),
            URL(fileURLWithPath: "/usr/local/bin/go"),
            URL(fileURLWithPath: "/usr/local/go/bin/go"),
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("go"))
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    private static func readLogTail(_ url: URL) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        let lines = text.split(whereSeparator: \.isNewline).suffix(3).map(String.init)
        return lines.joined(separator: " | ")
    }
}
