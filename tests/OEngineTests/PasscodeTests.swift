import Foundation
import XCTest
@testable import OEngine

/// Spec 10 §12 — "holding the passcode as a salted hash (PBKDF2) with the
/// attempt count", and the five wrong passcodes in a row as corrected
/// 2026-11-29 on Adam's answers to the Area 18 plan.
final class PasscodeTests: XCTestCase {
    /// A low count keeps the tests quick; the item records it, so any count checks.
    let quick = 1_000

    func test_aHashMatchesItsPasscodeAndNoOther() throws {
        let hash = try XCTUnwrap(PasscodeHash.make("1234", iterations: quick))
        XCTAssertTrue(hash.matches("1234"))
        XCTAssertFalse(hash.matches("1235"))
        XCTAssertFalse(hash.matches("12345"))
        XCTAssertFalse(hash.matches(""))
        XCTAssertEqual(hash.salt.count, PasscodeHash.saltBytes)
        XCTAssertEqual(hash.key.count, PasscodeHash.keyBytes)
        XCTAssertEqual(hash.iterations, quick)
    }

    /// "a salted hash": the same passcode twice makes two hashes that share nothing but what they check.
    func test_eachHashHasASaltOfItsOwn() throws {
        let one = try XCTUnwrap(PasscodeHash.make("Sunday", iterations: quick))
        let two = try XCTUnwrap(PasscodeHash.make("Sunday", iterations: quick))
        XCTAssertNotEqual(one.salt, two.salt)
        XCTAssertNotEqual(one.key, two.key)
        XCTAssertTrue(one.matches("Sunday") && two.matches("Sunday"))
    }

    /// The same characters typed two ways (a precomposed é, or e and a combining accent) are one passcode.
    func test_theSameCharactersTypedTwoWaysMatch() throws {
        let hash = try XCTUnwrap(PasscodeHash.make("caf\u{E9}1", iterations: quick))
        XCTAssertTrue(hash.matches("cafe\u{301}1"))
    }

    /// PBKDF2-HMAC-SHA256's published vectors (P "password", S "salt", 32 bytes).
    func test_theDerivationIsPBKDF2WithHMACSHA256() {
        let salt = Data("salt".utf8)
        XCTAssertEqual(PasscodeHash.derive("password", salt: salt, iterations: 1).map(Self.hex),
                       "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        XCTAssertEqual(PasscodeHash.derive("password", salt: salt, iterations: 4096).map(Self.hex),
                       "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    /// The Keychain item: the hash with its salt and count, and the attempt count, as JSON with sorted keys.
    func test_theItemRoundTripsWithItsCount() throws {
        let item = PasscodeItem(hash: try XCTUnwrap(PasscodeHash.make("1234", iterations: quick)), attempts: 3)
        let data = item.data()
        XCTAssertEqual(PasscodeItem.read(data), item)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("1234"), "the item never holds the passcode")
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["attempts", "hash", "iterations", "salt", "version"])
        let keys = ["\"attempts\"", "\"hash\"", "\"iterations\"", "\"salt\"", "\"version\""].compactMap { text.range(of: $0)?.lowerBound }
        XCTAssertEqual(keys, keys.sorted(), "sorted keys")
    }

    /// An item that isn't one, or is a later version's, reads as nothing, never as a passcode.
    func test_anItemThatIsntOneReadsAsNothing() throws {
        XCTAssertNil(PasscodeItem.read(Data("not json".utf8)))
        XCTAssertNil(PasscodeItem.read(Data("{}".utf8)))
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: PasscodeItem(hash: try XCTUnwrap(PasscodeHash.make("1234", iterations: quick)),
                                                                                         attempts: 0).data()) as? [String: Any])
        object["version"] = 2
        XCTAssertNil(PasscodeItem.read(try JSONSerialization.data(withJSONObject: object)))
    }

    // MARK: - The lockout (Spec 10 §12 as corrected 2026-11-29)

    func at(_ seconds: Double) -> MonotonicTime { MonotonicTime(nanoseconds: Int64(seconds * 1e9)) }

    /// "After five wrong passcodes in a row ... both are refused with `tooManyAttempts` for 60 seconds, the fifth
    /// wrong one's answer included"; "each wrong passcode after them starts another 60 seconds, until a right one".
    func test_fiveWrongInARowRefuseForAMinuteAndEachAfterAnother() {
        var lockout = Lockout(attempts: 0, now: at(0))
        for wrong in 1...4 {
            XCTAssertNil(lockout.failed(at: at(Double(wrong))), "wrong passcode \(wrong)")
            XCTAssertNil(lockout.remaining(at: at(Double(wrong))))
        }
        XCTAssertEqual(lockout.failed(at: at(5)), 60_000, "the fifth starts the minute")
        XCTAssertEqual(lockout.attempts, 5)
        XCTAssertEqual(lockout.remaining(at: at(35)), 30_000)
        XCTAssertEqual(lockout.remaining(at: at(64.9995)), 1, "rounded up to the millisecond")
        XCTAssertNil(lockout.remaining(at: at(65)))
        XCTAssertEqual(lockout.failed(at: at(70)), 60_000, "the sixth starts another minute")
        XCTAssertEqual(lockout.remaining(at: at(70)), 60_000)
        lockout.succeeded()
        XCTAssertEqual(lockout.attempts, 0)
        XCTAssertNil(lockout.remaining(at: at(71)))
        XCTAssertNil(lockout.failed(at: at(72)), "a right one put the count back to nothing")
    }

    /// "an engine that reads a count of five or more starts a full 60 seconds then".
    func test_aLaunchThatReadsFiveStartsAFullMinute() {
        XCTAssertEqual(Lockout(attempts: 5, now: at(100)).remaining(at: at(100)), 60_000)
        XCTAssertEqual(Lockout(attempts: 9, now: at(100)).remaining(at: at(130)), 30_000)
        XCTAssertNil(Lockout(attempts: 4, now: at(100)).remaining(at: at(100)))
        var four = Lockout(attempts: 4, now: at(100))
        XCTAssertEqual(four.failed(at: at(101)), 60_000, "the count read goes on")
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
