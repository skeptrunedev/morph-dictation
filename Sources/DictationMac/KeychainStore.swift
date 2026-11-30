import Foundation
import Security
import LocalAuthentication
import DictationCore

public enum KeychainStore {
    public static let service = AppIdentity.bundleIdentifier
    private static func query(allowInteraction: Bool = false) -> [String: Any] {
        let context = LAContext(); context.interactionNotAllowed = !allowInteraction
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "morph-api-key", kSecUseAuthenticationContext as String: context]
    }
    public static func load() throws -> String? {
        var attributes = query()
        attributes[kSecReturnData as String] = true; attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data, let key = String(data: bytes, encoding: .utf8) else { throw failure(status) }
        return key
    }
    public static func save(_ key: String, allowInteraction: Bool = false) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw DictationError.local("Enter a Morph API key.", code: "missing_api_key") }
        let value = [kSecValueData as String: Data(key.utf8)]
        let query = query(allowInteraction: allowInteraction)
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = Data(key.utf8)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(attributes as CFDictionary, nil)
            guard added == errSecSuccess else { throw failure(added) }
        } else if status != errSecSuccess { throw failure(status) }
    }
    private static func failure(_ status: OSStatus) -> DictationError {
        .local("Keychain access failed (\(status)): \(SecCopyErrorMessageString(status, nil) as String? ?? "Unlock your login Keychain and try again.")", code: "keychain_error")
    }
}
