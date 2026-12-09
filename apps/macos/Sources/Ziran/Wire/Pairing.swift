// WHY: Handles adapter health probing (including local localhost:7644 discovery), pairing over HTTP /pair, and token persistence.
// WHAT: HealthProbeResult, PairingResponse, PairingClient, and CredentialStore (Keychain + 0600 file fallback for unentitled tests).
// WHERE: Wire/Pairing.swift — used by StartView, SettingsView, and AppState on launch.
// INVARIANTS: Never logs or leaks bearer tokens; parses pairing links safely; local health probe uses short 1.2s timeout.

import Foundation
import Security

public struct HealthProbeResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let adapterVersion: String?
    public let protocolVersion: Int?
    public let jcodeConnected: Bool?
    public let backends: [String]?
    public let capabilities: [String]?

    enum CodingKeys: String, CodingKey {
        case ok, backends, capabilities
        case adapterVersion = "adapter_version"
        case protocolVersion = "protocol_version"
        case jcodeConnected = "jcode_connected"
    }
}

public struct PairingResponse: Codable, Equatable, Sendable {
    public let token: String
    public let serverID: String?

    enum CodingKeys: String, CodingKey {
        case token
        case serverID = "server_id"
    }
}

public enum PairingError: Error, LocalizedError {
    case invalidAddress
    case invalidCodeOrUnauthorized(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: return "enter a valid server address (host:port or URL)"
        case .invalidCodeOrUnauthorized(let msg): return msg
        case .network(let msg): return msg
        }
    }
}

/// Probes `/health`, pairs via `/pair`, and parses pairing URLs (`ziran://pair?...` or `http(s)://...`).
public enum PairingClient {
    /// Checks `/health` on an endpoint with a short timeout to detect local or reachable adapters.
    public static func probeHealth(endpoint: ServerEndpoint, timeout: TimeInterval = 1.2) async -> HealthProbeResult? {
        guard let base = endpoint.httpBaseURL else { return nil }
        let url = base.appendingPathComponent("health")
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try JSONDecoder.ziranWire.decode(HealthProbeResult.self, from: data)
        } catch {
            return nil
        }
    }

    /// Exchanges a pairing code for a bearer token via `POST /pair`.
    public static func pair(endpoint: ServerEndpoint, code: String, deviceName: String) async throws -> PairingResponse {
        guard let base = endpoint.httpBaseURL else {
            throw PairingError.invalidAddress
        }
        let url = base.appendingPathComponent("pair")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 6.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["code": code, "device_name": deviceName]
        req.httpBody = try JSONEncoder.ziranWire.encode(body)

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await URLSession.shared.data(for: req)
        } catch {
            throw PairingError.network(error.localizedDescription)
        }
        guard let http = resp as? HTTPURLResponse else {
            throw PairingError.network("invalid HTTP response")
        }
        if !(200..<300).contains(http.statusCode) {
            if let errObj = try? JSONDecoder.ziranWire.decode([String: WireErrorPayload].self, from: data),
               let msg = errObj["error"]?.message {
                throw PairingError.invalidCodeOrUnauthorized(msg)
            }
            throw PairingError.invalidCodeOrUnauthorized("pairing rejected (HTTP \(http.statusCode))")
        }
        return try JSONDecoder.ziranWire.decode(PairingResponse.self, from: data)
    }

    /// Parses user-entered server addresses (`localhost:7644`, `https://studio-vps:7644`) into a ServerEndpoint.
    public static func parseEndpoint(input: String, defaultName: String? = nil) -> ServerEndpoint? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let comps = URLComponents(string: normalized), let host = comps.host, !host.isEmpty else {
            return nil
        }
        let useTLS = comps.scheme?.lowercased() == "https" || comps.scheme?.lowercased() == "wss"
        let port = comps.port ?? WireConstants.defaultHTTPPort
        let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
        return ServerEndpoint(
            name: defaultName ?? host,
            host: host,
            httpPort: port,
            quicPort: port == WireConstants.defaultHTTPPort ? WireConstants.defaultQUICPort : port + 1,
            useTLS: useTLS,
            isLocal: isLocal
        )
    }

    /// Parses a pasted pairing link (`ziran://pair?server=...&code=...` or URL query) into endpoint + code.
    public static func parsePairingLink(_ raw: String) -> (endpoint: ServerEndpoint, code: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed) else { return nil }
        let items = comps.queryItems ?? []
        let serverStr = items.first(where: { $0.name == "server" || $0.name == "url" || $0.name == "host" })?.value
        let code = items.first(where: { $0.name == "code" || $0.name == "pair_code" })?.value ?? ""
        if let serverStr, let ep = parseEndpoint(input: serverStr) {
            return (ep, code)
        }
        if let host = comps.host, !host.isEmpty, comps.scheme != "ziran" {
            if let ep = parseEndpoint(input: trimmed) {
                return (ep, code)
            }
        }
        return nil
    }
}

/// Persists bearer tokens scoped per server ID using macOS Keychain (when Team-signed) or 0600 file fallback (for ad-hoc/headless builds).
public final class CredentialStore: @unchecked Sendable {
    private let service = "dev.ziran.macos.token"
    private let fallbackDir: URL
    private let useKeychain: Bool

    public init(fallbackDir: URL? = nil, forceFallbackFile: Bool? = nil) {
        if let fallbackDir {
            self.fallbackDir = fallbackDir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.fallbackDir = appSupport.appendingPathComponent("Ziran", isDirectory: true)
        }
        if let forceFallbackFile {
            self.useKeychain = !forceFallbackFile
        } else {
            self.useKeychain = fallbackDir == nil && Self.hasSigningTeamIdentifier()
        }
    }

    /// Returns true only when the binary carries an Apple signing TeamIdentifier so ad-hoc rebuilds never trigger SecurityAgent prompts.
    private static func hasSigningTeamIdentifier() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else {
            return false
        }
        return true
    }

    public func saveToken(_ token: String, forServerID serverID: String) {
        if useKeychain && saveToKeychain(token, account: serverID) {
            return
        }
        saveToFallbackFile(token, account: serverID)
    }

    public func loadToken(forServerID serverID: String) -> String? {
        if useKeychain, let kc = loadFromKeychain(account: serverID) {
            return kc
        }
        return loadFromFallbackFile(account: serverID)
    }

    public func deleteToken(forServerID serverID: String) {
        if useKeychain {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: serverID,
            ]
            SecItemDelete(query as CFDictionary)
        }
        try? FileManager.default.removeItem(at: fallbackURL(account: serverID))
    }

    private func saveToKeychain(_ token: String, account: String) -> Bool {
        guard let data = token.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    private func loadFromKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func fallbackURL(account: String) -> URL {
        let safe = account.replacingOccurrences(of: "/", with: "_")
        return fallbackDir.appendingPathComponent("cred_\(safe).tok")
    }

    private func saveToFallbackFile(_ token: String, account: String) {
        try? FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        let url = fallbackURL(account: account)
        try? token.data(using: .utf8)?.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func loadFromFallbackFile(account: String) -> String? {
        let url = fallbackURL(account: account)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
