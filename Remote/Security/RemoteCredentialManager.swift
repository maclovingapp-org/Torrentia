import Foundation

public enum RemoteCredentialError: Error, Sendable, Equatable, LocalizedError {
    case passwordTooShort(minimum: Int)
    case passwordTooLong(maximum: Int)
    case derivationFailed

    public var errorDescription: String? {
        switch self {
        case .passwordTooShort(let minimum):
            String(localized: "The password must be at least \(minimum) characters long.")
        case .passwordTooLong(let maximum):
            String(localized: "The password must be at most \(maximum) characters long.")
        case .derivationFailed:
            String(localized: "The password couldn’t be processed.")
        }
    }
}

/// Owns every secret the web remote relies on: the password verifier (persisted through
/// `RemoteSecretStorage`), one-time pairing codes and browser sessions (memory only, so a
/// relaunch signs everyone out).
public actor RemoteCredentialManager {
    public static let minimumPasswordLength = 12
    public static let maximumPasswordLength = 1024
    public static let pbkdf2Iterations = 310_000
    /// Verifiers claiming fewer iterations are treated as tampered with and never match.
    static let minimumAcceptedIterations = 200_000
    static let verifierAccount = "remote-access.password-verifier"
    static let pairingLifetime: TimeInterval = 5 * 60
    /// Guesses allowed against one pairing code before it is burned, independent of the
    /// per-address throttle, so a distributed attacker gets at most this many tries.
    static let maximumPairingAttempts = 10
    static let maximumSessions = 32
    static let userAgentLimit = 160

    struct Verifier: Codable, Equatable {
        var version: Int
        var algorithm: String
        var iterations: Int
        var salt: String
        var hash: String
    }

    private let storage: RemoteSecretStorage
    private var sessionLifetime: TimeInterval
    private var pairing: (digits: String, expires: Date)?
    private var pairingFailures = 0
    /// Keyed by the SHA-256 of the bearer token.
    private var sessions: [String: RemoteSession] = [:]
    /// Changes whenever the password does, so cached sign-ins can be dropped.
    public private(set) var passwordGeneration = 0

    public init(storage: RemoteSecretStorage, sessionLifetime: TimeInterval = 8 * 3600) {
        self.storage = storage
        self.sessionLifetime = sessionLifetime
    }

    public func setSessionLifetime(minutes: Int) {
        sessionLifetime = TimeInterval(max(1, minutes)) * 60
    }

    // MARK: Password

    public func hasPassword() -> Bool {
        loadVerifier() != nil
    }

    /// Generates a password such as "k7qd-mz3p-…" (five groups of four, ~99 bits), stores
    /// only its verifier, and returns the plaintext exactly once.
    public func generatePassword() throws -> String {
        // No 0/o, 1/l/i: the password is meant to be read off one screen and typed on another.
        let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
        let groups = (0..<5).map { _ in
            String((0..<4).map { _ in alphabet[SecureRandom.uniform(alphabet.count)] })
        }
        let password = groups.joined(separator: "-")
        try setPassword(password)
        return password
    }

    public func setPassword(_ password: String) throws {
        let normalized = Self.normalize(password)
        guard normalized.count >= Self.minimumPasswordLength else {
            throw RemoteCredentialError.passwordTooShort(minimum: Self.minimumPasswordLength)
        }
        guard normalized.utf8.count <= Self.maximumPasswordLength else {
            throw RemoteCredentialError.passwordTooLong(maximum: Self.maximumPasswordLength)
        }
        let salt = SecureRandom.bytes(16)
        guard let hash = PBKDF2.sha256(password: normalized, salt: salt, iterations: Self.pbkdf2Iterations) else {
            throw RemoteCredentialError.derivationFailed
        }
        let verifier = Verifier(version: 1, algorithm: "pbkdf2-hmac-sha256", iterations: Self.pbkdf2Iterations,
                                salt: Data(salt).base64EncodedString(), hash: Data(hash).base64EncodedString())
        try storage.set(try JSONEncoder().encode(verifier), for: Self.verifierAccount)
        // A new password invalidates every browser that knew the old one.
        sessions.removeAll()
        passwordGeneration += 1
    }

    public func verifyPassword(_ candidate: String) -> Bool {
        guard let verifier = loadVerifier(),
              verifier.algorithm == "pbkdf2-hmac-sha256",
              verifier.iterations >= Self.minimumAcceptedIterations,
              let salt = Data(base64Encoded: verifier.salt), salt.count >= 16,
              let expected = Data(base64Encoded: verifier.hash), expected.count == 32 else { return false }
        let normalized = Self.normalize(candidate)
        guard !normalized.isEmpty, normalized.utf8.count <= Self.maximumPasswordLength,
              let derived = PBKDF2.sha256(password: normalized, salt: Array(salt), iterations: verifier.iterations)
        else { return false }
        return ConstantTime.equals(derived, Array(expected))
    }

    public func removePassword() throws {
        try storage.remove(Self.verifierAccount)
        sessions.removeAll()
    }

    private func loadVerifier() -> Verifier? {
        guard let data = try? storage.get(Self.verifierAccount) else { return nil }
        return try? JSONDecoder().decode(Verifier.self, from: data)
    }

    /// Canonical composition so a password typed on a phone matches the one set on the Mac.
    static func normalize(_ password: String) -> String {
        password.precomposedStringWithCanonicalMapping
    }

    // MARK: Pairing

    /// Creates a fresh eight-digit code ("1234-5678"), replacing any previous one.
    public func createPairingCode(now: Date = Date()) -> PairingCode {
        let digits = String((0..<8).map { _ in Character(String(SecureRandom.uniform(10))) })
        let expires = now.addingTimeInterval(Self.pairingLifetime)
        pairing = (digits, expires)
        pairingFailures = 0
        return PairingCode(code: "\(digits.prefix(4))-\(digits.suffix(4))", expires: expires)
    }

    /// Redeems the current code. Success consumes it; so does expiry or too many wrong guesses.
    public func redeemPairingCode(_ code: String, now: Date = Date()) -> Bool {
        guard let current = pairing else { return false }
        guard now < current.expires else {
            pairing = nil
            return false
        }
        let candidate = code.filter { $0 != "-" && $0 != " " }
        if ConstantTime.equals(candidate, current.digits) {
            pairing = nil
            return true
        }
        pairingFailures += 1
        if pairingFailures >= Self.maximumPairingAttempts { pairing = nil }
        return false
    }

    public func cancelPairingCode() {
        pairing = nil
    }

    // MARK: Sessions

    public func createSession(remoteAddress: String, userAgent: String?, now: Date = Date()) -> RemoteSession {
        purgeExpired(now: now)
        if sessions.count >= Self.maximumSessions,
           let oldest = sessions.min(by: { $0.value.lastSeen < $1.value.lastSeen }) {
            sessions.removeValue(forKey: oldest.key)
        }
        let token = SecureRandom.token()
        let session = RemoteSession(
            id: UUID(), token: token, csrfToken: SecureRandom.token(), created: now,
            expires: now.addingTimeInterval(sessionLifetime), lastSeen: now,
            remoteAddress: remoteAddress,
            userAgent: userAgent.map { String($0.filter { !$0.isNewline }.prefix(Self.userAgentLimit)) }
        )
        sessions[token.sha256Hex] = session
        return session
    }

    /// Returns the live session for a token and refreshes its last-seen time. Expired
    /// sessions are removed and yield nil.
    public func validateSession(token: String, now: Date = Date()) -> RemoteSession? {
        guard !token.isEmpty, token.utf8.count <= 128 else { return nil }
        let key = token.sha256Hex
        guard var session = sessions[key] else { return nil }
        guard now < session.expires else {
            sessions.removeValue(forKey: key)
            return nil
        }
        session.lastSeen = now
        sessions[key] = session
        return session
    }

    public func revokeSession(id: UUID) {
        sessions = sessions.filter { $0.value.id != id }
    }

    public func revokeAllSessions() {
        sessions.removeAll()
    }

    /// Live sessions for display. Tokens are blanked: the UI has no use for them.
    public func activeSessions(now: Date = Date()) -> [RemoteSession] {
        purgeExpired(now: now)
        return sessions.values
            .map { session -> RemoteSession in
                var copy = session
                copy.token = ""
                return copy
            }
            .sorted { $0.created < $1.created }
    }

    private func purgeExpired(now: Date) {
        sessions = sessions.filter { now < $0.value.expires }
    }
}
