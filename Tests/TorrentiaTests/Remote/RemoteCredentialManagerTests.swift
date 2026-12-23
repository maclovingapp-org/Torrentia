import Foundation
import Testing
@testable import TorrentiaRemote

@Suite("Remote credentials")
struct RemoteCredentialManagerTests {
    let storage = InMemoryRemoteSecretStorage()

    @Test func verifierAcceptsRightPasswordAndRejectsWrongOnes() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        #expect(await manager.hasPassword() == false)
        #expect(await manager.verifyPassword("anything at all") == false)
        try await manager.setPassword("a sufficiently long passphrase")
        #expect(await manager.hasPassword())
        #expect(await manager.verifyPassword("a sufficiently long passphrase"))
        #expect(await manager.verifyPassword("a sufficiently long passphrasE") == false)
        #expect(await manager.verifyPassword("a sufficiently long passphrase ") == false)
        #expect(await manager.verifyPassword("") == false)
    }

    @Test func plaintextIsNeverStored() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        let password = "hunter2-hunter2-hunter2"
        try await manager.setPassword(password)
        let items = storage.allItems()
        #expect(items.count == 1)
        for data in items.values {
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains(password))
            #expect(!text.contains(Data(password.utf8).base64EncodedString()))
            #expect(data.range(of: Data(password.utf8)) == nil)
            let verifier = try JSONDecoder().decode(RemoteCredentialManager.Verifier.self, from: data)
            #expect(verifier.algorithm == "pbkdf2-hmac-sha256")
            #expect(verifier.iterations >= 200_000)
            #expect(Data(base64Encoded: verifier.salt)?.count == 16)
            #expect(Data(base64Encoded: verifier.hash)?.count == 32)
        }
    }

    @Test func saltsAreRandomPerPassword() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        try await manager.setPassword("same password twice")
        let first = storage.allItems().values.first
        try await manager.setPassword("same password twice")
        let second = storage.allItems().values.first
        #expect(first != nil && first != second)
    }

    @Test func shortPasswordsAreRefused() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        await #expect(throws: RemoteCredentialError.passwordTooShort(minimum: 12)) {
            try await manager.setPassword("short-pass")
        }
        #expect(await manager.hasPassword() == false)
    }

    @Test func generatedPasswordIsStrongReadableAndVerifies() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        let password = try await manager.generatePassword()
        #expect(password.count >= 20)
        #expect(password.wholeMatch(of: /[a-z2-9]{4}(-[a-z2-9]{4}){4}/) != nil)
        #expect(await manager.verifyPassword(password))
        let other = try await manager.generatePassword()
        #expect(other != password)
        #expect(await manager.verifyPassword(password) == false)
    }

    @Test func tamperedLowIterationVerifierNeverMatches() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        try await manager.setPassword("tamper-test-password")
        var verifier = try JSONDecoder().decode(RemoteCredentialManager.Verifier.self,
                                                from: storage.allItems().values.first!)
        verifier.iterations = 1
        try storage.set(try JSONEncoder().encode(verifier), for: RemoteCredentialManager.verifierAccount)
        #expect(await manager.verifyPassword("tamper-test-password") == false)
    }

    @Test func removingPasswordRevokesEverything() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        try await manager.setPassword("remove-me-password")
        let session = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil)
        try await manager.removePassword()
        #expect(await manager.hasPassword() == false)
        #expect(await manager.verifyPassword("remove-me-password") == false)
        #expect(await manager.validateSession(token: session.token) == nil)
        #expect(storage.allItems().isEmpty)
    }

    @Test func changingPasswordRevokesSessions() async throws {
        let manager = RemoteCredentialManager(storage: storage)
        try await manager.setPassword("first-password-value")
        let session = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil)
        try await manager.setPassword("second-password-value")
        #expect(await manager.validateSession(token: session.token) == nil)
    }

    // MARK: Pairing

    @Test func pairingCodeIsFormattedSingleUseAndExpires() async {
        let manager = RemoteCredentialManager(storage: storage)
        let now = Date(timeIntervalSince1970: 1_000_000)
        let pairing = await manager.createPairingCode(now: now)
        #expect(pairing.code.wholeMatch(of: /\d{4}-\d{4}/) != nil)
        #expect(pairing.expires == now.addingTimeInterval(300))
        #expect(await manager.redeemPairingCode(pairing.code, now: now.addingTimeInterval(10)))
        // Replay of the same code fails.
        #expect(await manager.redeemPairingCode(pairing.code, now: now.addingTimeInterval(11)) == false)

        let second = await manager.createPairingCode(now: now)
        #expect(await manager.redeemPairingCode(second.code, now: now.addingTimeInterval(301)) == false)
        // Expiry consumed it, so even an in-window clock can't bring it back.
        #expect(await manager.redeemPairingCode(second.code, now: now.addingTimeInterval(1)) == false)
    }

    @Test func pairingCodeAcceptsDigitsWithoutSeparator() async {
        let manager = RemoteCredentialManager(storage: storage)
        let pairing = await manager.createPairingCode()
        #expect(await manager.redeemPairingCode(pairing.code.replacingOccurrences(of: "-", with: "")))
    }

    @Test func newPairingCodeReplacesOldOne() async {
        let manager = RemoteCredentialManager(storage: storage)
        let first = await manager.createPairingCode()
        let second = await manager.createPairingCode()
        if first.code != second.code {
            #expect(await manager.redeemPairingCode(first.code) == false)
        }
        #expect(await manager.redeemPairingCode(second.code))
    }

    @Test func pairingCodeBurnsAfterTooManyWrongGuesses() async {
        let manager = RemoteCredentialManager(storage: storage)
        let pairing = await manager.createPairingCode()
        let wrong = pairing.code == "0000-0000" ? "1111-1111" : "0000-0000"
        for _ in 0..<RemoteCredentialManager.maximumPairingAttempts {
            #expect(await manager.redeemPairingCode(wrong) == false)
        }
        #expect(await manager.redeemPairingCode(pairing.code) == false)
    }

    // MARK: Sessions

    @Test func sessionsHaveIndependentRandomTokens() async {
        let manager = RemoteCredentialManager(storage: storage)
        let a = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: "Safari")
        let b = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: "Safari")
        #expect(a.token.count == 43)          // 32 bytes, base64url without padding
        #expect(a.token.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil)
        #expect(a.token != b.token)
        #expect(a.csrfToken != b.csrfToken)
        #expect(a.csrfToken != a.token)
        #expect(a.id != b.id)
    }

    @Test func expiredSessionsAreRejectedAndRemoved() async {
        let manager = RemoteCredentialManager(storage: storage, sessionLifetime: 60)
        let now = Date(timeIntervalSince1970: 2_000_000)
        let session = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil, now: now)
        #expect(await manager.validateSession(token: session.token, now: now.addingTimeInterval(59))?.id == session.id)
        #expect(await manager.validateSession(token: session.token, now: now.addingTimeInterval(60)) == nil)
        #expect(await manager.activeSessions(now: now).isEmpty)
    }

    @Test func validationRefreshesLastSeen() async {
        let manager = RemoteCredentialManager(storage: storage)
        let now = Date(timeIntervalSince1970: 3_000_000)
        let session = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil, now: now)
        let seen = await manager.validateSession(token: session.token, now: now.addingTimeInterval(30))
        #expect(seen?.lastSeen == now.addingTimeInterval(30))
    }

    @Test func revokingSessions() async {
        let manager = RemoteCredentialManager(storage: storage)
        let a = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil)
        let b = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil)
        await manager.revokeSession(id: a.id)
        #expect(await manager.validateSession(token: a.token) == nil)
        #expect(await manager.validateSession(token: b.token) != nil)
        await manager.revokeAllSessions()
        #expect(await manager.validateSession(token: b.token) == nil)
    }

    @Test func activeSessionsNeverExposeTokens() async {
        let manager = RemoteCredentialManager(storage: storage)
        let long = String(repeating: "x", count: 500)
        _ = await manager.createSession(remoteAddress: "192.168.1.9", userAgent: long)
        let listed = await manager.activeSessions()
        #expect(listed.count == 1)
        #expect(listed[0].token.isEmpty)
        #expect(listed[0].remoteAddress == "192.168.1.9")
        #expect((listed[0].userAgent?.count ?? 0) <= 160)
    }

    @Test func forgedAndOversizedTokensAreRejected() async {
        let manager = RemoteCredentialManager(storage: storage)
        _ = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil)
        #expect(await manager.validateSession(token: "") == nil)
        #expect(await manager.validateSession(token: String(repeating: "A", count: 43)) == nil)
        #expect(await manager.validateSession(token: String(repeating: "A", count: 10_000)) == nil)
    }

    @Test func sessionCountIsCapped() async {
        let manager = RemoteCredentialManager(storage: storage)
        let base = Date(timeIntervalSince1970: 4_000_000)
        var first: RemoteSession?
        for index in 0..<(RemoteCredentialManager.maximumSessions + 5) {
            let session = await manager.createSession(remoteAddress: "127.0.0.1", userAgent: nil,
                                                      now: base.addingTimeInterval(Double(index)))
            if first == nil { first = session }
        }
        #expect(await manager.activeSessions(now: base).count == RemoteCredentialManager.maximumSessions)
        #expect(await manager.validateSession(token: first!.token, now: base) == nil)
    }

    @Test func constantTimeComparison() {
        #expect(ConstantTime.equals("abc", "abc"))
        #expect(!ConstantTime.equals("abc", "abd"))
        #expect(!ConstantTime.equals("abc", "abcd"))
        #expect(!ConstantTime.equals("", "a"))
    }
}
