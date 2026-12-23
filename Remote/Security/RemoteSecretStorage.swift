import Foundation

/// Persistent storage for remote-access secrets. The app bridges this to the Keychain;
/// only password verifiers are ever stored, never plaintext passwords.
public protocol RemoteSecretStorage: Sendable {
    func set(_ data: Data, for account: String) throws
    func get(_ account: String) throws -> Data?
    func remove(_ account: String) throws
}

/// Volatile storage for tests and previews.
public final class InMemoryRemoteSecretStorage: RemoteSecretStorage, @unchecked Sendable {
    // All access to `items` goes through `lock`, which is what makes the unchecked conformance sound.
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    public init() {}

    public func set(_ data: Data, for account: String) throws {
        lock.withLock { items[account] = data }
    }

    public func get(_ account: String) throws -> Data? {
        lock.withLock { items[account] }
    }

    public func remove(_ account: String) throws {
        lock.withLock { _ = items.removeValue(forKey: account) }
    }

    /// Every stored value, for tests that inspect what actually reached storage.
    public func allItems() -> [String: Data] {
        lock.withLock { items }
    }
}
