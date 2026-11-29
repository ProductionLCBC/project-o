// OEngine — Spec 10 §12, the passcode as a salted PBKDF2 hash and the Keychain item that keeps it.

import CommonCrypto
import Foundation

/// Spec 10 §12 — "holding the passcode as a salted hash (PBKDF2)". PBKDF2
/// with HMAC-SHA256 through CommonCrypto, the system's own (no package and no
/// ADR, as CryptoKit needed none); a 16-byte salt from the system's random
/// source and a 32-byte key. The iteration count is kept with the hash, so a
/// hash made with another count still checks (Area 18 readings). The passcode
/// is read in its NFC form, so the same characters typed two ways match.
public struct PasscodeHash: Equatable, Sendable {
    public static let saltBytes = 16
    public static let keyBytes = 32
    /// The count for a new hash: OWASP's 2023 figure for PBKDF2-HMAC-SHA256.
    public static let iterations = 600_000

    public var salt: Data
    public var key: Data
    public var iterations: Int

    public init(salt: Data, key: Data, iterations: Int) {
        self.salt = salt
        self.key = key
        self.iterations = iterations
    }

    /// A new hash of `passcode` with a fresh salt; nil when it can't be made
    /// (an empty passcode, which nothing sets: Spec 10 §12 wants four
    /// characters at least).
    public static func make(_ passcode: String, iterations: Int = Self.iterations) -> PasscodeHash? {
        var generator = SystemRandomNumberGenerator()
        var salt = [UInt8](repeating: 0, count: saltBytes)
        for index in salt.indices { salt[index] = UInt8.random(in: .min ... .max, using: &generator) }
        guard let key = derive(passcode, salt: Data(salt), iterations: iterations) else { return nil }
        return PasscodeHash(salt: Data(salt), key: key, iterations: iterations)
    }

    /// Whether `passcode` is the one this hash was made from, compared in
    /// time that doesn't depend on where the keys differ.
    public func matches(_ passcode: String) -> Bool {
        guard let derived = Self.derive(passcode, salt: salt, iterations: iterations), derived.count == key.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(derived, key) { difference |= a ^ b }
        return difference == 0
    }

    /// PBKDF2-HMAC-SHA256 of the passcode's NFC form; nil for an empty
    /// passcode or a count CommonCrypto doesn't take.
    static func derive(_ passcode: String, salt: Data, iterations: Int) -> Data? {
        let password = Array(passcode.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        guard !password.isEmpty, !salt.isEmpty, iterations > 0, iterations <= Int(UInt32.max) else { return nil }
        var derived = [UInt8](repeating: 0, count: keyBytes)
        let saltBytes = [UInt8](salt)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, saltBytes, saltBytes.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &derived, derived.count)
        return status == kCCSuccess ? Data(derived) : nil
    }
}

/// Spec 10 §12 — the passcode's Keychain item: "the passcode as a salted
/// hash (PBKDF2) with the attempt count", as JSON with sorted keys
/// (`attempts`, `hash`, `iterations`, `salt`, `version`; the hash and the
/// salt in base64). It never holds the passcode.
public struct PasscodeItem: Equatable, Sendable {
    public static let version = 1

    public var hash: PasscodeHash
    /// Spec 10 §12 — the wrong passcodes in a row, which "a restart doesn't reset".
    public var attempts: Int

    public init(hash: PasscodeHash, attempts: Int) {
        self.hash = hash
        self.attempts = attempts
    }

    private struct Stored: Codable {
        var attempts: Int
        var hash: String
        var iterations: Int
        var salt: String
        var version: Int
    }

    /// The item's bytes.
    public func data() -> Data {
        let stored = Stored(attempts: attempts, hash: hash.key.base64EncodedString(), iterations: hash.iterations,
                            salt: hash.salt.base64EncodedString(), version: Self.version)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(stored)) ?? Data()
    }

    /// An item's bytes read back; nil when they aren't an item this version
    /// reads, which the engine treats as an item it can't read.
    public static func read(_ data: Data) -> PasscodeItem? {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == version,
              let key = Data(base64Encoded: stored.hash), let salt = Data(base64Encoded: stored.salt),
              key.count == PasscodeHash.keyBytes, !salt.isEmpty, stored.iterations > 0, stored.attempts >= 0 else { return nil }
        return PasscodeItem(hash: PasscodeHash(salt: salt, key: key, iterations: stored.iterations), attempts: stored.attempts)
    }
}
