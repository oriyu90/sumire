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
        let key = try generateKey()
        try store(key)
        return key
    }

    /// Get the stored API key, generating one if none exists.
    static func getOrCreate() throws -> String {
        do { return try load() }
        catch KeychainError.itemNotFound { return try generateAndStore() }
    }

    static func effectiveKey(fallback: String?) throws -> String {
        if let value = ProcessInfo.processInfo.environment["SUMIRE_API_KEY"], !value.isEmpty { return value }
        do { return try load() }
        catch KeychainError.itemNotFound {
            if let fallback, !fallback.isEmpty { return fallback }
            throw KeychainError.itemNotFound
        }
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

        if status == errSecItemNotFound { throw KeychainError.itemNotFound }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw KeychainError.invalidData
        }
        return key
    }

    /// Store the API key in Keychain.
    static func store(_ key: String) throws {
        let data = key.data(using: .utf8)!

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError.unexpectedStatus(update) }

        // Add an item only if there was nothing to update.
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

    static func generateKey() throws -> String {
        // Generate a secure random key: sk-<32 random bytes as hex>
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return "sk-\(hex)"
    }

    enum KeychainError: Error, LocalizedError {
        case itemNotFound
        case invalidData
        case unexpectedStatus(OSStatus)

        var errorDescription: String? {
            switch self {
            case .itemNotFound: return "API key not found in Keychain"
            case .invalidData: return "API key entry is invalid"
            case .unexpectedStatus(let s): return "Keychain error: \(s)"
            }
        }
    }
}
