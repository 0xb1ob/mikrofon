import Foundation
import Security

/// An endpoint change must never forward a saved token to a different service.
struct Keychain {
    static let openAI = "https://api.openai.com/v1"
    // Preserve the original service for existing transcription keys. An
    // independent cleanup key can use the exact same URL without replacing it.
    static let transcription = Keychain(service: "local.mikrofon.dictation.api", label: "Mikrofon")
    static let cleanup = Keychain(service: "local.mikrofon.dictation.cleanup", label: "Mikrofon cleanup")
    let service: String
    private let label: String

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain error (\(status)). Unlock your login keychain and try again." }
    }

    private func query(_ endpoint: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: endpoint,
         kSecAttrSynchronizable as String: false]
    }

    func read(_ endpoint: String) throws -> String? {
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

    func save(_ input: String, for endpoint: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure(status: errSecParam)
        }
        var q = query(endpoint)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrLabel as String: "\(label) — \(endpoint)",
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        q.merge(attributes) { _, new in new }
        var status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query(endpoint) as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove(_ endpoint: String) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
