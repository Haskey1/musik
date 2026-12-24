import Foundation
import Security
import UIKit

/// Persistent client settings: server URL and session id in UserDefaults,
/// the API token in the Keychain.
final class Settings: @unchecked Sendable {
    static let shared = Settings()

    private let defaults = UserDefaults.standard
    private let serverLock = NSLock()
    /// In-memory only: every launch tries the primary first, then can use the fallback.
    private var activeBuiltInServer: String?

    /// Server address built into the app (Info.plist `MusikServerURL`); empty when none.
    static let builtInServer: String = builtInURL(forKey: "MusikServerURL")

    /// Backup address built into the app (Info.plist `MusikFallbackURL`); empty when none.
    static let builtInFallbackServer: String = builtInURL(forKey: "MusikFallbackURL")

    private static func builtInURL(forKey key: String) -> String {
        let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        return raw.hasPrefix("$(") ? "" : normalize(raw)
    }

    private var customServer: String? {
        guard let saved = defaults.string(forKey: "baseURL").nonEmpty else { return nil }
        let normalized = Self.normalize(saved)
        // Older builds persisted the CI-provided primary as a custom address. Treat both
        // built-in addresses as built-ins after an upgrade, or failover stays disabled.
        if normalized == Self.builtInServer || normalized == Self.builtInFallbackServer {
            return nil
        }
        return normalized
    }

    var baseURL: String {
        get {
            if let customServer { return customServer }
            return serverLock.withLock { activeBuiltInServer } ?? Self.builtInServer
        }
        set {
            let normalized = Self.normalize(newValue)
            serverLock.withLock {
                activeBuiltInServer = normalized == Self.builtInFallbackServer ? normalized : nil
            }
            // Keep the two CI-provided addresses as built-ins, not as a custom server:
            // otherwise entering them on the login screen would disable failover.
            if normalized == Self.builtInServer || normalized == Self.builtInFallbackServer {
                defaults.removeObject(forKey: "baseURL")
            } else {
                defaults.set(normalized, forKey: "baseURL")
            }
        }
    }

    /// Switches a built-in primary to the fallback once. Custom server addresses and an
    /// already active fallback are left alone. Returns the address for an immediate retry.
    func activateFallback(after failedBaseURL: String) -> String? {
        guard customServer == nil,
              !Self.builtInServer.isEmpty,
              !Self.builtInFallbackServer.isEmpty,
              Self.builtInFallbackServer != Self.builtInServer else { return nil }
        return serverLock.withLock {
            let current = activeBuiltInServer ?? Self.builtInServer
            guard failedBaseURL == current, current == Self.builtInServer else { return nil }
            activeBuiltInServer = Self.builtInFallbackServer
            return Self.builtInFallbackServer
        }
    }

    var token: String? {
        get { Keychain.shared.get() }
        set { Keychain.setToken(newValue) }
    }

    var tokenPersistenceWarning: Bool { Keychain.shared.hasWarning }

    /// Set once the server accepted this install; lets a later launch without a connection
    /// open the saved tracks instead of the login screen (also for cookie sessions, which
    /// have no token to check).
    var signedInBefore: Bool {
        get { defaults.bool(forKey: "signedInBefore") }
        set { defaults.set(newValue, forKey: "signedInBefore") }
    }

    /// Last playback session, used to resume after the app was killed.
    var sessionId: String? {
        get { defaults.string(forKey: "sessionId") }
        set { defaults.set(newValue, forKey: "sessionId") }
    }

    /// Ask the server for its mobile AAC/MP3 profile instead of the original file.
    var mobileStream: Bool {
        get { defaults.object(forKey: "mobileStream") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "mobileStream") }
    }

    /// Download the next couple of tracks ahead of time (keeps the music going when the
    /// connection drops at a track boundary); off = stream only what plays now.
    var prefetchNext: Bool {
        get { defaults.object(forKey: "prefetchNext") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "prefetchNext") }
    }

    /// Crossfade between tracks: on/off, length in seconds, and whether tracks of one
    /// album are left gapless.
    var crossfadeEnabled: Bool {
        get { defaults.object(forKey: "crossfadeEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "crossfadeEnabled") }
    }

    var crossfadeSeconds: Int {
        get { min(12, max(1, defaults.object(forKey: "crossfadeSeconds") as? Int ?? 6)) }
        set { defaults.set(min(12, max(1, newValue)), forKey: "crossfadeSeconds") }
    }

    var crossfadeKeepAlbums: Bool {
        get { defaults.object(forKey: "crossfadeKeepAlbums") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "crossfadeKeepAlbums") }
    }

    /// Vibration on the heart and other rating buttons.
    var haptics: Bool {
        get { defaults.object(forKey: "haptics") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "haptics") }
    }

    /// Stable per-install id sent with playback events.
    var clientId: String {
        if let id = defaults.string(forKey: "clientId") { return id }
        let id = "ios-" + UUID().uuidString.lowercased()
        defaults.set(id, forKey: "clientId")
        return id
    }

    @MainActor var deviceId: String {
        let d = UIDevice.current
        return "\(d.model) \(d.systemName) \(d.systemVersion)"
    }

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.isEmpty && !s.contains("://") {
            // A domain is served over HTTPS; a LAN IP or an explicit port (…:8787) is plain HTTP.
            let host = s.split(separator: "/").first.map(String.init) ?? s
            let isIP = host.split(separator: ":").first.map { $0.allSatisfy { $0.isNumber || $0 == "." } } ?? false
            s = (isIP || host.contains(":") ? "http://" : "https://") + s
        }
        return s
    }
}

final class CredentialStorage: @unchecked Sendable {
    private let lock = NSLock()
    private let read: () -> String?
    private let write: (String) -> Bool
    private let erase: () -> Bool
    private let legacy: () -> String?
    private let eraseLegacy: () -> Void
    private var override: String??
    private var warning = false

    init(read: @escaping () -> String?, write: @escaping (String) -> Bool, erase: @escaping () -> Bool,
         legacy: @escaping () -> String?, eraseLegacy: @escaping () -> Void) {
        self.read = read
        self.write = write
        self.erase = erase
        self.legacy = legacy
        self.eraseLegacy = eraseLegacy
    }

    var hasWarning: Bool { lock.withLock { warning } }

    func get() -> String? {
        lock.withLock {
            if let override { return override }
            if let value = read() {
                if legacy() != nil { eraseLegacy() }
                warning = false
                return value
            }
            guard let value = legacy() else { return nil }
            if write(value), read() == value {
                eraseLegacy()
                warning = false
            } else {
                warning = true
                override = .some(value)
            }
            return value
        }
    }

    func set(_ value: String?) {
        lock.withLock {
            guard let value, !value.isEmpty else {
                warning = !erase()
                eraseLegacy()
                override = .some(nil)
                return
            }
            if write(value), read() == value {
                override = nil
                warning = false
                eraseLegacy()
            } else {
                override = .some(value)
                warning = true
            }
        }
    }
}

enum Keychain {
    static func setToken(_ value: String?) {
        shared.set(value)
        UserDefaults.standard.set(shared.hasWarning, forKey: suppressKey)
    }

    static let shared = CredentialStorage(
        read: {
            guard !UserDefaults.standard.bool(forKey: suppressKey) else { return nil }
            return read("apiToken")
        },
        write: {
            let success = write("apiToken", $0)
            if success { UserDefaults.standard.removeObject(forKey: suppressKey) }
            return success
        },
        erase: {
            let success = erase("apiToken")
            UserDefaults.standard.set(!success, forKey: suppressKey)
            return success
        },
        legacy: {
            guard !UserDefaults.standard.bool(forKey: suppressKey) else { return nil }
            return UserDefaults.standard.string(forKey: "kc.apiToken")
        },
        eraseLegacy: { UserDefaults.standard.removeObject(forKey: "kc.apiToken") }
    )
    private static let suppressKey = "keychainPreviousTokenUnavailable"
    private static let service = "app.musik.ios"

    private static func read(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
           let data = out as? Data {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    private static func erase(_ key: String) -> Bool {
        let status = SecItemDelete(query(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func query(_ key: String) -> [String: Any] {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        return base
    }

    private static func write(_ key: String, _ value: String) -> Bool {
        let base = query(key)
        let data = Data(value.utf8)
        let values = [kSecValueData as String: data]
        let status = SecItemUpdate(base as CFDictionary, values as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
