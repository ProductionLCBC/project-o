import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 10 §12 — "The Keychain (R2). Only the engine reads or writes it";
/// Spec 10 §1 — the app "never touches the Keychain (Spec 5 §1, R2)". Spec 10
/// §18, Area 18 — "the Keychain is reached only through the engine, tested
/// with an in-memory store, with one bench test against the real login
/// keychain".
final class KeychainTests: XCTestCase {
    /// The Keychain's calls appear in one file of the engine, the real store behind the seam, and nowhere in the app.
    func test_theKeychainIsReachedOnlyThroughTheEnginesStore() throws {
        let root = EngineFixtures.repoRoot
        let calls = ["SecItem", "SecKeychain", "kSecClass"]
        var reaching: [String] = []
        for folder in ["engine", "core", "app", "formats"] {
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let url as URL in walker where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                if calls.contains(where: { text.contains($0) }) {
                    reaching.append(String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)))
                }
            }
        }
        XCTAssertEqual(reaching, ["engine/OEngine/Process/KeychainStore.swift"])
    }

    /// The bench test: the real login keychain, through the engine's store and its keeper. It adds items under the
    /// service "Project O" with accounts no machine has, reads them back and removes them. It runs only with
    /// `O_REAL_KEYCHAIN=1`, on Adam's go: it touches his login keychain.
    func test_theLoginKeychainOnTheBench() throws {
        guard ProcessInfo.processInfo.environment["O_REAL_KEYCHAIN"] == "1" else {
            throw XCTSkip("the real login keychain is touched only with O_REAL_KEYCHAIN=1")
        }
        let store = KeychainStore()
        let account = "bench-test." + UUID().uuidString.lowercased()
        defer { _ = store.delete(account: account) }
        XCTAssertEqual(store.read(account: account), .missing)
        XCTAssertTrue(store.write(Data("one".utf8), account: account))
        XCTAssertEqual(store.read(account: account), .found(Data("one".utf8)))
        XCTAssertTrue(store.write(Data("two".utf8), account: account), "replacing what it held")
        XCTAssertEqual(store.read(account: account), .found(Data("two".utf8)))
        XCTAssertTrue(store.delete(account: account))
        XCTAssertEqual(store.read(account: account), .missing)
        XCTAssertTrue(store.delete(account: account), "an item that isn't there is gone")

        // The keeper over the real store, for a machine nobody has: the token made, a passcode set, read again by a
        // second keeper as a restart would, unlocked, then reset.
        let machine = UUID()
        defer {
            _ = store.delete(account: SecretAccount.token(machine: machine))
            _ = store.delete(account: SecretAccount.passcode(machine: machine))
        }
        let admin = FakeAdministratorCheck()
        let log = EngineLog(category: "keychain-bench")
        let first = SecretKeeper(store: store, machine: machine, administrator: admin, log: log, iterations: HeadlessEngine.quickIterations)
        first.start()
        first.settle()
        XCTAssertEqual(first.standing, .notSet)
        XCTAssertFalse(first.keychainUnreadable)
        let set = expectation(description: "set")
        first.setPasscode(new: "bench-passcode", old: nil) { outcome in
            XCTAssertEqual(outcome, .passcodeSet(changed: false))
            set.fulfill()
        }
        wait(for: [set], timeout: 10)
        let second = SecretKeeper(store: store, machine: machine, administrator: admin, log: log, iterations: HeadlessEngine.quickIterations)
        second.start()
        second.settle()
        XCTAssertEqual(second.standing, .set, "read back from the login keychain")
        let unlocked = expectation(description: "unlock")
        second.unlock(passcode: "bench-passcode") { outcome in
            XCTAssertEqual(outcome, .verified)
            unlocked.fulfill()
        }
        wait(for: [unlocked], timeout: 10)
        let form = Data(repeating: 1, count: 32)
        admin.accept(form)
        let reset = expectation(description: "reset")
        second.reset(authorization: form) { outcome in
            XCTAssertEqual(outcome, .reset)
            reset.fulfill()
        }
        wait(for: [reset], timeout: 10)
        second.settle()
        XCTAssertEqual(store.read(account: SecretAccount.passcode(machine: machine)), .missing, "removed")
    }
}
