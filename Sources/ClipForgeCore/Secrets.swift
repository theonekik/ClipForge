import Foundation
import Security

/// API keys live in the login Keychain, never in project files. The
/// environment is a fallback for command-line use.
public enum Secrets {
    public enum Key: String, CaseIterable, Sendable {
        case fishAudio = "fish-audio"
        case anthropic, openAI = "openai", nvidia

        var environmentName: String {
            switch self {
            case .fishAudio: "FISH_API_KEY"
            case .anthropic: "CLIPFORGE_ANTHROPIC_KEY"
            case .openAI: "CLIPFORGE_OPENAI_KEY"
            case .nvidia: "CLIPFORGE_NVIDIA_KEY"
            }
        }
    }

    private static let service = "app.clipforge"

    public static func value(_ key: Key) -> String? {
        if let v = keychainValue(key), !v.isEmpty { return v }
        if let v = ProcessInfo.processInfo.environment[key.environmentName], !v.isEmpty { return v }
        return nil
    }

    public static func isStoredInKeychain(_ key: Key) -> Bool { keychainValue(key) != nil }

    public static func set(_ value: String, for key: Key) throws {
        try remove(key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    public static func remove(_ key: Key) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static func keychainValue(_ key: Key) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
