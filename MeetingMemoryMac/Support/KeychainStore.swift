import Foundation
import Security

/// Stores the optional Claude API key in the login Keychain. The key is never logged or written to disk elsewhere.
enum KeychainStore {
    private static let service = "com.brownsunited.meetingmemory"
    private static let account = "anthropic-api-key"

    static func apiKey() -> String? {
        if AppPaths.isTesting { return nil }
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty
        else { return nil }
        return key
    }

    static var hasAPIKey: Bool { apiKey() != nil }

    @discardableResult
    static func setAPIKey(_ key: String?) -> Bool {
        SecItemDelete(baseQuery as CFDictionary)
        guard let key, !key.isEmpty else { return true }
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(key.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        attributes[kSecAttrLabel as String] = "Meeting Memory – Claude API key"
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
