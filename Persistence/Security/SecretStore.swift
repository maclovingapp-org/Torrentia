import Foundation
import Security
import LocalAuthentication

/// Stores small secrets (remote-access password verifier, pairing secrets, proxy password).
/// Settings files only record *that* a secret exists, never the secret itself.
public protocol SecretStore: Sendable {
    func set(_ data: Data, for account: String) throws
    func get(_ account: String) throws -> Data?
    func remove(_ account: String) throws
}

public enum SecretStoreError: Error, Sendable, LocalizedError {
    case keychain(OSStatus)
    /// The item exists but this build can't read it without prompting (e.g. the app's
    /// signature changed). Torrentia never shows a Keychain prompt on its own.
    case interactionRequired

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            (SecCopyErrorMessageString(status, nil) as String?) ?? String(localized: "Keychain error \(status)")
        case .interactionRequired:
            String(localized: "The saved credential can’t be read by this copy of Torrentia. Create a new one to continue.")
        }
    }
}

/// Keychain-backed secret store. Queries never show UI: if macOS would need to prompt, the
/// call fails with `.interactionRequired` so Torrentia can offer to regenerate instead.
public struct KeychainSecretStore: SecretStore {
    public let service: String

    public init(service: String = "com.macloving.torrentia") { self.service = service }

    private func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func set(_ data: Data, for account: String) throws {
        var query = baseQuery(account)
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecSuccess { return }
        if update == errSecInteractionNotAllowed || update == errSecAuthFailed {
            // Can't touch the old item silently; store under a fresh account suffix instead.
            throw SecretStoreError.interactionRequired
        }
        guard update == errSecItemNotFound else { throw SecretStoreError.keychain(update) }
        query.merge(attributes) { $1 }
        let add = SecItemAdd(query as CFDictionary, nil)
        guard add == errSecSuccess else { throw SecretStoreError.keychain(add) }
    }

    public func get(_ account: String) throws -> Data? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        switch status {
        case errSecSuccess: return out as? Data
        case errSecItemNotFound: return nil
        case errSecInteractionNotAllowed, errSecAuthFailed: throw SecretStoreError.interactionRequired
        default: throw SecretStoreError.keychain(status)
        }
    }

    public func remove(_ account: String) throws {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            if status == errSecInteractionNotAllowed { throw SecretStoreError.interactionRequired }
            throw SecretStoreError.keychain(status)
        }
    }
}

/// In-memory store for tests and UI-test runs (never touches the login Keychain).
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    public init() {}
    public func set(_ data: Data, for account: String) throws { lock.withLock { values[account] = data } }
    public func get(_ account: String) throws -> Data? { lock.withLock { values[account] } }
    public func remove(_ account: String) throws { _ = lock.withLock { values.removeValue(forKey: account) } }
}
