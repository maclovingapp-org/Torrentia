import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Cryptographic helpers shared by the credential manager and the request pipeline.
enum SecureRandom {
    static func bytes(_ count: Int) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &buffer)
        // A failing system CSPRNG is not recoverable; continuing would mint predictable secrets.
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return buffer
    }

    /// URL-safe base64 without padding, suitable for cookies and headers.
    static func token(byteCount: Int = 32) -> String {
        base64URL(bytes(byteCount))
    }

    static func base64URL(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Uniform index in 0..<upperBound using rejection sampling (no modulo bias).
    static func uniform(_ upperBound: Int) -> Int {
        precondition(upperBound > 0 && upperBound <= 256)
        let limit = 256 - (256 % upperBound)
        while true {
            let value = Int(bytes(1)[0])
            if value < limit { return value % upperBound }
        }
    }
}

enum ConstantTime {
    /// Compares two byte sequences without an early exit. Length is not secret here: every
    /// value compared (verifiers, CSRF tokens, pairing codes) has a fixed, public length.
    static func equals(_ lhs: some Collection<UInt8>, _ rhs: some Collection<UInt8>) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { difference |= a ^ b }
        return difference == 0
    }

    static func equals(_ lhs: String, _ rhs: String) -> Bool {
        equals(Array(lhs.utf8), Array(rhs.utf8))
    }
}

enum PBKDF2 {
    static func sha256(password: String, salt: [UInt8], iterations: Int, keyLength: Int = 32) -> [UInt8]? {
        guard iterations > 0, iterations <= UInt32.max else { return nil }
        let passwordBytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: keyLength)
        let status = passwordBytes.withUnsafeBufferPointer { passwordBuffer in
            passwordBuffer.withMemoryRebound(to: CChar.self) { passwordChars in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordChars.baseAddress, passwordBytes.count,
                    salt, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &derived, keyLength
                )
            }
        }
        return status == kCCSuccess ? derived : nil
    }
}

extension String {
    /// SHA-256 hex digest; used to key in-memory session tables so that lookups never
    /// compare raw bearer tokens.
    var sha256Hex: String {
        SHA256.hash(data: Data(utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
