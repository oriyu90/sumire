// APIKeyGenerator — generates and stores API keys in Keychain.

import Foundation
import Security

struct APIKeyGenerator {
    static let service = ProductIdentity.keychainService
    static let account = "api-key"

    /// Generate a new API key and store it in Keychain.
    /// Returns the generated key.
    @discardableResult
    static func generateAndStore() throws -> String {
        let key = generateKey()
        try store(key)
        return key
    }

    /// Get the stored API key, generating one if none exists.
    static func getOrCreate() throws -> String {
        if let existing = try? load() {
            return existing
        }
        return try generateAndStore()
    }

    /// Load the API key from Keychain.
    static func load() throws -> String {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8)
        else {
            throw KeychainError.itemNotFound
        }
        return key
    }

    /// Store the API key in Keychain.
    static func store(_ key: String) throws {
        let data = key.data(using: .utf8)!

        // Delete existing
        var deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        // Add new
        var addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    /// Delete the API key from Keychain.
    static func delete() throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private static func generateKey() -> String {
        // Generate a secure random key: sk-<32 random bytes as hex>
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return "sk-\(hex)"
    }

    enum KeychainError: Error, LocalizedError {
        case itemNotFound
        case unexpectedStatus(OSStatus)

        var errorDescription: String? {
            switch self {
            case .itemNotFound: return "API key not found in Keychain"
            case .unexpectedStatus(let s): return "Keychain error: \(s)"
            }
        }
    }
}
