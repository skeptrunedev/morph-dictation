import Foundation
import Security
import LocalAuthentication
import DictationCore

public enum KeychainStore {
    public static let service = AppIdentity.bundleIdentifier
    // Security's legacy code-signature access prompt can block even when an
    // LAContext disallows interaction. Keep every SecItem call off the UI and
    // off Swift's cooperative executor, including reads in headless commands.
    private static let queue = DispatchQueue(label: "com.morph.dictation.keychain", qos: .userInitiated)
    public static func load(allowInteraction: Bool = false) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try loadBlocking(allowInteraction: allowInteraction)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    public static func save(_ key: String, allowInteraction: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try saveBlocking(key, allowInteraction: allowInteraction); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    private static func query(allowInteraction: Bool = false) -> [String: Any] {
        let context = LAContext(); context.interactionNotAllowed = !allowInteraction
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "morph-api-key", kSecUseAuthenticationContext as String: context]
    }
    private static func loadBlocking(allowInteraction: Bool) throws -> String? {
        var attributes = query(allowInteraction: allowInteraction)
        attributes[kSecReturnData as String] = true; attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data, let key = String(data: bytes, encoding: .utf8) else { throw failure(status) }
        return key
    }
    private static func saveBlocking(_ key: String, allowInteraction: Bool) throws {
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
