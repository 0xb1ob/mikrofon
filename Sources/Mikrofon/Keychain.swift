import Foundation
import Security

/// An endpoint change must never forward a saved token to a different service.
enum Keychain {
    static let openAI = "https://api.openai.com/v1"

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain error (\(status)). Unlock your login keychain and try again." }
    }

    private static func query(_ endpoint: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.mikrofon.dictation.api",
         kSecAttrAccount as String: endpoint,
         kSecAttrSynchronizable as String: false]
    }

    static func read(_ endpoint: String) throws -> String? {
        var q = query(endpoint)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw Failure(status: status) }
        return key
    }

    static func save(_ input: String, for endpoint: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure(status: errSecParam)
        }
        var q = query(endpoint)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrLabel as String: "Mikrofon — \(endpoint)",
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        q.merge(attributes) { _, new in new }
        var status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query(endpoint) as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func remove(_ endpoint: String) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
