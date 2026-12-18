import Foundation
import Security

/// API keys live in the login Keychain, never in project or settings files.
/// All of them are kept in **one** Keychain item, read once per launch and
/// only when a key is first needed, so macOS asks at most once (and not at
/// all once "Always Allow" is chosen: the app's signature stays the same
/// across updates). An environment variable named in a profile's settings is
/// the fallback, for command-line use.
public enum Secrets {
    private static let service = "app.clipforge"
    private static let bundleAccount = "api-keys"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String]?

    /// The key for a Keychain account, else the environment variable `env`.
    public static func value(account: String, env: String? = nil) -> String? {
        if let v = all()[account], !v.isEmpty { return v }
        if let env, let v = ProcessInfo.processInfo.environment[env], !v.isEmpty { return v }
        return nil
    }

    public static func isStoredInKeychain(_ account: String) -> Bool { all()[account] != nil }

    public static func set(_ value: String, account: String) throws {
        var keys = all()
        keys[account] = value
        try save(keys)
    }

    public static func remove(account: String) throws {
        var keys = all()
        guard keys.removeValue(forKey: account) != nil else { return }
        try save(keys)
    }

    /// Every stored key, read from the Keychain the first time only.
    private static func all() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let cache { return cache }
        var keys: [String: String] = [:]
        if let data = item(bundleAccount), let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            keys = decoded
        } else {
            // Older versions kept one item per key: gather them into one, once.
            keys = legacyItems()
            if !keys.isEmpty, (try? write(keys)) != nil {
                for account in keys.keys { delete(account) }
            }
        }
        cache = keys
        return keys
    }

    private static func save(_ keys: [String: String]) throws {
        lock.lock(); defer { lock.unlock() }
        try write(keys)
        cache = keys
    }

    private static func write(_ keys: [String: String]) throws {
        delete(bundleAccount)
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: bundleAccount,
            kSecAttrLabel as String: "ClipForge API keys",
            kSecValueData as String: try JSONEncoder().encode(keys),
        ]
        if let access = trustedAccess() { query[kSecAttrAccess as String] = access }
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    /// Lets both the app and its command-line tool read the item without asking.
    private static func trustedAccess() -> SecAccess? {
        var apps: [SecTrustedApplication] = []
        var me: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath(nil, &me) == errSecSuccess, let me { apps.append(me) }
        for path in ["/Applications/ClipForge.app"] where FileManager.default.fileExists(atPath: path) {
            var app: SecTrustedApplication?
            if SecTrustedApplicationCreateFromPath(path, &app) == errSecSuccess, let app { apps.append(app) }
        }
        var access: SecAccess?
        guard SecAccessCreate("ClipForge API keys" as CFString, apps as CFArray, &access) == errSecSuccess else { return nil }
        return access
    }

    private static func item(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private static func legacyItems() -> [String: String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let list = out as? [[String: Any]] else { return [:] }
        var keys: [String: String] = [:]
        for attrs in list {
            guard let account = attrs[kSecAttrAccount as String] as? String, account != bundleAccount,
                  let data = item(account), let v = String(data: data, encoding: .utf8), !v.isEmpty else { continue }
            keys[account] = v
        }
        return keys
    }

    private static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
