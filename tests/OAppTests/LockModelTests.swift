import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 10 §12 in the app (Area 18): Lock Station, the unlock sheet, Set or
/// Change Passcode…, Forgot Passcode…, the token's Show, Copy and New Token…,
/// and what each sends, against the engine's answers as Spec 10 §12 has them
/// (corrected 2026-11-29 on Adam's answers to the Area 18 plan).
@MainActor
final class LockModelTests: XCTestCase {
    final class FakeAuthorizer: AdminAuthorizer {
        var asked = 0
        var released = 0
        var answer: AdminAuthorization = .granted(Data([1, 2, 3]))

        func authorize(_ done: @escaping @MainActor (AdminAuthorization, @escaping @MainActor () -> Void) -> Void) {
            asked += 1
            done(answer) { [weak self] in self?.released += 1 }
        }
    }

    var rig: ShowModelTests.Rig!
    var lock: LockModel { rig.model.lock }
    var authorizer: FakeAuthorizer!
    var copied: [String] = []

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    /// The rig each test starts from: a connected model, a fake administrator's dialog, an unlocked station with a passcode.
    func prepare() throws {
        rig = try ShowModelTests.Rig()
        authorizer = FakeAuthorizer()
        lock.authorizer = authorizer
        lock.copy = { [unowned self] in self.copied.append($0) }
        engine(locked: false, passcode: true)
    }

    /// The `engine` topic as it stands.
    func engine(locked: Bool, passcode: Bool?, clients: Int = 0) {
        var event: [String: JSONValue] = ["type": .string("event"), "topic": .string("engine"), "run": .string("51e2"),
                                          "lock": .bool(locked), "passcode": passcode.map(JSONValue.bool) ?? .null,
                                          "lan": .object(["state": .string("open"), "clients": .number(Double(clients))]), "badges": .array([])]
        event["seq"] = .number(1)
        rig.store.apply(event: "engine", event, now: rig.clock.now)
    }

    var last: EngineRequest? { rig.sent.last }

    func answer(_ result: String, _ fields: [String: JSONValue] = [:]) {
        var members = fields
        members["result"] = .string(result)
        rig.answers.last?(.result(CommandOutcome(members) ?? CommandOutcome(kind: .ok)))
    }

    func refuse(_ code: String, retryMs: Int? = nil) {
        var fields: [String: JSONValue] = ["reason": .string("\(code): words")]
        if let retryMs { fields["retryMs"] = .number(Double(retryMs)) }
        answer("rejected", fields)
    }

    // MARK: - Lock Station (Spec 10 §4, §12)

    /// "Lock Station ⌃⌘L, which reads Unlock Station… while the lock is on"; "Lock Station (⌃⌘L) sends it, first
    /// asking for a passcode when none is set."
    func test_lockStationSendsTheLockEditOrAsksForAPasscodeFirst() throws {
        try prepare()
        XCTAssertEqual(lock.stationTitle, "Lock Station")
        XCTAssertNil(lock.cannotUseStation)
        lock.station(from: .window)
        XCTAssertEqual(rig.commands.last, ["edit machine operatorLock.enabled true"])
        answer("ok")
        XCTAssertNil(lock.sheet)

        engine(locked: false, passcode: false)
        let sent = rig.sent.count
        lock.station(from: .window)
        XCTAssertEqual(rig.sent.count, sent, "nothing is sent before a passcode exists")
        XCTAssertEqual(lock.sheet, .passcode(.init(asksCurrent: false, thenLock: true)))
        XCTAssertEqual(lock.host, .window)
        lock.setPasscode(current: nil, new: "2580", confirm: "2580")
        XCTAssertEqual(last, .passcode(new: "2580", old: nil))
        answer("ok")
        XCTAssertNil(lock.sheet)
        XCTAssertEqual(rig.commands.last, ["edit machine operatorLock.enabled true"], "then it locks")
    }

    func test_whileLockedTheItemUnlocksAndWhenThePasscodeCantBeReadItWaits() throws {
        try prepare()
        engine(locked: true, passcode: true)
        XCTAssertEqual(lock.stationTitle, "Unlock Station…")
        lock.station(from: .window)
        XCTAssertEqual(lock.sheet, .unlock)
        lock.close()
        // "refused ... with `keychain` while the passcode can't be read": Lock Station shows disabled with why.
        engine(locked: false, passcode: nil)
        XCTAssertEqual(lock.cannotUseStation.map { LockWording.cannot($0) }, "The passcode can’t be read from the Keychain.")
        let sent = rig.sent.count
        lock.station(from: .window)
        XCTAssertEqual(rig.sent.count, sent)
        // Locked with the passcode unreadable, Unlock Station… still opens: Forgot Passcode… is the way out.
        engine(locked: true, passcode: nil)
        XCTAssertNil(lock.cannotUseStation)
        // The engine away: nothing is sent, and it says why.
        rig.store.disconnected()
        XCTAssertEqual(lock.cannotUseStation, .unavailable(.engineAway))
    }

    /// A refusal of the lock edit is said in plain words.
    func test_aRefusedLockEditIsSaid() throws {
        try prepare()
        lock.station(from: .window)
        refuse("keychain")
        XCTAssertEqual(rig.model.notices[.top].map(EditWording.notice), "The Keychain can’t be read.")
        lock.lockNow(from: .settings)
        refuse("noPasscode")
        XCTAssertEqual(lock.problem.map { LockWording.problem($0, remainingMs: nil) }, "No passcode is set.")
    }

    // MARK: - The unlock sheet (Spec 10 §12)

    /// "A wrong passcode shakes the field and says so; after five, it says when to try again."
    func test_aWrongPasscodeShakesAndSaysSoAndAfterFiveSaysWhen() throws {
        try prepare()
        engine(locked: true, passcode: true)
        lock.openUnlock(from: .window)
        lock.unlock("1111")
        XCTAssertEqual(last, .unlock(passcode: "1111"))
        refuse("badPasscode")
        XCTAssertEqual(lock.shakes, 1)
        XCTAssertEqual(lock.problem, .wrongPasscode)
        XCTAssertEqual(LockWording.problem(.wrongPasscode, remainingMs: nil), "The passcode is wrong.")
        XCTAssertEqual(lock.sheet, .unlock, "the sheet stays")
        lock.unlock("2222")
        refuse("tooManyAttempts", retryMs: 60_000)
        XCTAssertEqual(lock.shakes, 2)
        XCTAssertEqual(lock.problem, .tooMany)
        XCTAssertEqual(lock.remainingMs, 60_000)
        XCTAssertEqual(lock.problemWords, "Too many wrong passcodes. Try again in 1:00.")
        XCTAssertTrue(lock.isWaiting)
        // While it counts down, Unlock sends nothing.
        let sent = rig.sent.count
        lock.unlock("2580")
        XCTAssertEqual(rig.sent.count, sent)
        rig.clock.advance(by: 18.2)
        XCTAssertEqual(lock.problemWords, "Too many wrong passcodes. Try again in 0:42.")
        rig.clock.advance(by: 42)
        XCTAssertFalse(lock.isWaiting)
        XCTAssertNil(lock.problem, "the minute is over")
        lock.unlock("2580")
        answer("ok")
        XCTAssertNil(lock.sheet, "the sheet closes")
    }

    /// The lock goes off from elsewhere while the sheet is open: it closes.
    func test_theSheetClosesWhenTheStationIsUnlockedElsewhere() throws {
        try prepare()
        engine(locked: true, passcode: true)
        lock.openUnlock(from: .window)
        engine(locked: false, passcode: true)
        XCTAssertNil(lock.sheet)
    }

    // MARK: - Set or Change Passcode… (Spec 10 §12 as corrected 2026-11-29: "asks for it twice ... the current one first")

    func test_aPasscodeIsAskedForTwiceAndChangingItAsksForTheCurrentOne() throws {
        try prepare()
        engine(locked: false, passcode: false)
        XCTAssertEqual(lock.passcodeTitle, "Set Passcode…")
        lock.openPasscode(from: .settings)
        XCTAssertEqual(lock.sheet, .passcode(.init(asksCurrent: false, thenLock: false)))
        XCTAssertEqual(lock.host, .settings, "Settings' questions are sheets on the Settings window")
        let sent = rig.sent.count
        lock.setPasscode(current: nil, new: "123", confirm: "123")
        XCTAssertEqual(lock.problem, .tooShort)
        lock.setPasscode(current: nil, new: "1234", confirm: "1243")
        XCTAssertEqual(lock.problem, .mismatch)
        XCTAssertEqual(rig.sent.count, sent, "neither is sent")
        lock.setPasscode(current: nil, new: "1234", confirm: "1234")
        answer("ok")
        XCTAssertNil(lock.sheet)

        engine(locked: false, passcode: true)
        XCTAssertEqual(lock.passcodeTitle, "Change Passcode…")
        lock.openPasscode(from: .settings)
        XCTAssertEqual(lock.sheet, .passcode(.init(asksCurrent: true, thenLock: false)))
        lock.setPasscode(current: "", new: "5678", confirm: "5678")
        XCTAssertEqual(lock.problem, .currentMissing)
        lock.setPasscode(current: "0000", new: "5678", confirm: "5678")
        XCTAssertEqual(last, .passcode(new: "5678", old: "0000"))
        refuse("badPasscode")
        XCTAssertEqual(lock.problem, .wrongCurrent)
        XCTAssertEqual(lock.shakes, 1)
        lock.setPasscode(current: "1234", new: "5678", confirm: "5678")
        refuse("keychain")
        XCTAssertEqual(lock.problemWords, "The Keychain can’t be read.")
        XCTAssertNotNil(lock.sheet, "a passcode the Keychain didn't take leaves the sheet open")
    }

    // MARK: - Forgot Passcode… (Spec 10 §12)

    /// "Forgot Passcode… asks macOS for an administrator's name and password ... and sends the authorization to the
    /// engine ... The app then says the passcode was removed and the station unlocked, and that locking needs a new one."
    func test_forgotPasscodeSendsTheAdministratorsAuthorizationAndSaysWhatHappened() throws {
        try prepare()
        engine(locked: true, passcode: true)
        lock.openUnlock(from: .window)
        lock.forgot()
        XCTAssertEqual(authorizer.asked, 1)
        XCTAssertEqual(last, .resetPasscode(authorization: Data([1, 2, 3])))
        refuse("notAdmin")
        XCTAssertEqual(lock.problem, .refused(EngineRejection(code: "notAdmin", message: "words")))
        XCTAssertEqual(lock.problemWords, "That isn’t an administrator’s name and password.")
        XCTAssertEqual(authorizer.released, 1, "the authorization is let go once the engine has answered")
        lock.forgot()
        answer("ok")
        XCTAssertEqual(lock.sheet, .reset)
        XCTAssertEqual(LockWording.resetDone, "The passcode was removed and the station is unlocked. Locking it needs a new passcode.")
        // Cancelled in the system's dialog: nothing is sent.
        lock.close()
        authorizer.answer = .cancelled
        let sent = rig.sent.count
        lock.forgot()
        XCTAssertEqual(rig.sent.count, sent)
        XCTAssertNil(lock.problem)
    }

    func test_forgotPasscodeIsDisabledWithNoPasscodeToForget() throws {
        try prepare()
        engine(locked: false, passcode: false)
        XCTAssertEqual(lock.cannotForget, .noPasscode)
        engine(locked: true, passcode: false)
        XCTAssertNil(lock.cannotForget, "a station locked with no passcode is unlocked this way")
    }

    // MARK: - The token (Spec 10 §11, Network; §12)

    func test_showCopyAndNewToken() throws {
        try prepare()
        lock.showToken()
        XCTAssertEqual(last, .token)
        answer("ok", ["token": .string("abc-123")])
        XCTAssertEqual(lock.shownToken, "abc-123")
        lock.hideToken()
        XCTAssertNil(lock.shownToken)
        lock.copyToken()
        answer("ok", ["token": .string("abc-123")])
        XCTAssertEqual(copied, ["abc-123"])
        XCTAssertNil(lock.shownToken, "Copy doesn't show it")
        lock.renewToken()
        XCTAssertEqual(last, .newToken)
        answer("ok", ["token": .string("def-456")])
        XCTAssertEqual(lock.shownToken, "def-456", "New Token… shows the new one, to hand to the remotes")
        // "New Token…" is disabled under the lock; Show and Copy work.
        engine(locked: true, passcode: true)
        XCTAssertEqual(lock.cannotRenewToken, .unavailable(.locked))
        XCTAssertNil(lock.cannotShowToken)
        let sent = rig.sent.count
        lock.renewToken()
        XCTAssertEqual(rig.sent.count, sent)
    }

    /// "changing the API port, or New Token…, while LAN clients are connected ("2 clients will be disconnected")".
    func test_newTokenAsksFirstWhileClientsAreConnected() throws {
        try prepare()
        XCTAssertNil(lock.renewQuestion)
        engine(locked: false, passcode: true, clients: 2)
        XCTAssertEqual(lock.renewQuestion, .lanClients(2))
    }

    // MARK: - Wording

    func test_everyLockCodeHasASentence() throws {
        try prepare()
        for code in ["badPasscode", "tooManyAttempts", "notAdmin", "noPasscode", "keychain"] {
            XCTAssertNotEqual(EditWording.rejection(code: code), "The engine refused it (\(code)).", code)
        }
        XCTAssertEqual(LockWording.countdown(ms: 61_000), "1:01")
        XCTAssertEqual(LockWording.countdown(ms: 999), "0:01")
    }
}
