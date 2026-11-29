import Foundation
import Security
import XCTest
import OCore
@testable import OEngine

/// A monotonic clock a test moves, for the lockout's minute.
final class SettableMonotonic: @unchecked Sendable {
    private let lock = NSLock()
    private var current = MonotonicTime(nanoseconds: 1_000_000_000_000)

    var now: MonotonicTime {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(seconds: Double) {
        lock.lock()
        current = current.advanced(by: Int64(seconds * 1e9))
        lock.unlock()
    }
}

/// Spec 10 §12 and §18's Area 18 tests, on the engine side: "The table of
/// §12's requests and refusals; `newToken` closes every LAN connection; the
/// lock edit is refused with `keychain` while the passcode can't be read; an
/// unlock answers at once while the count's Keychain write waits; five wrong
/// passcodes across `unlock` and `passcode` lock out for 60 seconds, across a
/// restart; the lock edit is `noPasscode` until a passcode exists and never
/// joins the undo stack; ... the administrator's reset checks its
/// authorization; the Keychain is reached only through the engine, tested with
/// an in-memory store". All as corrected 2026-11-29 on Adam's answers to the
/// Area 18 plan.
final class LockRequestTests: XCTestCase {
    var api: ApiFixture!
    var store: MemorySecretStore!
    var admin: FakeAdministratorCheck!
    var clock: SettableMonotonic!
    var keeper: SecretKeeper!
    var client: ApiTestClient!
    var control: ControlLoop { api.engine.control }
    var machine: UUID { api.engine.engine.machine.settings.uuid }

    override func setUpWithError() throws {
        api = try ApiFixture()
        store = MemorySecretStore()
        admin = FakeAdministratorCheck()
        clock = SettableMonotonic()
        attach()
        client = api.local()
    }

    override func tearDown() {
        store?.releaseWrites()
        store?.answerPrompt()
        client = nil
        keeper = nil
        api = nil
    }

    /// A keeper over `store`, as a launch makes one: a restart of the engine's secrets.
    func attach(settle: Bool = true) {
        let clock = self.clock!
        keeper = SecretKeeper(store: store, machine: machine, administrator: admin, log: api.engine.log,
                              iterations: HeadlessEngine.quickIterations, now: { clock.now })
        api.engine.engine.attachSecrets(keeper)
        keeper.start()
        if settle { keeper.settle() }
    }

    /// A request and its answer: taken when the next build starts, worked off the control thread, and an unlock or a
    /// reset applied at the build after, its answer sent once that build's events have gone.
    @discardableResult
    func request(_ type: String, _ fields: [String: JSONValue] = [:], from sender: ApiTestClient? = nil) -> [String: JSONValue] {
        let who = sender ?? client!
        let id = who.send(type, fields)
        api.tick()
        keeper.settle()
        api.tick()
        return who.answer(to: id) ?? [:]
    }

    /// An answer that comes without the Keychain's thread being waited for.
    func answerWithoutSettling(_ type: String, _ fields: [String: JSONValue]) -> [String: JSONValue] {
        let id = client.send(type, fields)
        api.tick()
        var answer: [String: JSONValue]?
        _ = waitUntil(5) {
            api.tick()
            answer = client.answer(to: id, wait: 0.05)
            return answer != nil
        }
        return answer ?? [:]
    }

    func code(_ answer: [String: JSONValue]) -> String {
        if answer["result"] == .string("ok") { return "ok" }
        return answer["reason"]?.stringValue.flatMap { $0.split(separator: ":").first.map(String.init) } ?? "none"
    }

    func setPasscode(_ new: String, old: String? = nil) -> String {
        var fields: [String: JSONValue] = ["new": .string(new)]
        if let old { fields["old"] = .string(old) }
        return code(request("passcode", fields))
    }

    func unlock(_ passcode: String) -> [String: JSONValue] {
        request("unlock", ["passcode": .string(passcode)])
    }

    /// The lock edit, sent as the app sends it.
    func lock() throws -> [String: JSONValue] {
        let id = try api.send("edit machine operatorLock.enabled true", from: client)
        api.tick()
        return client.answer(to: id) ?? [:]
    }

    var isLocked: Bool { control.machine.settings.operatorLock.enabled }

    // MARK: - The table (Spec 10 §12)

    func test_eachRequestAndItsRefusals() throws {
        // `token` answers the token the launch made.
        let token = request("token")
        XCTAssertEqual(code(token), "ok")
        let made = try XCTUnwrap(token["token"]?.stringValue)
        XCTAssertEqual(store.item(SecretAccount.token(machine: machine)).flatMap { String(data: $0, encoding: .utf8) }, made)
        // No passcode yet: unlocking is `noPasscode`; locking too (the edit's own refusal).
        XCTAssertEqual(code(unlock("1234")), "noPasscode")
        XCTAssertEqual(code(try lock()), "noPasscode")
        // `passcode`: four characters at least; the first needs no `old`.
        XCTAssertEqual(setPasscode("123"), "badValue")
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertNotNil(PasscodeItem.read(try XCTUnwrap(store.item(SecretAccount.passcode(machine: machine)))))
        // Changing it needs the current one.
        XCTAssertEqual(setPasscode("5678"), "badValue", "no `old` when one is set")
        XCTAssertEqual(setPasscode("5678", old: "0000"), "badPasscode")
        XCTAssertEqual(setPasscode("5678", old: "1234"), "ok")
        // Unlocking a station that isn't locked checks the passcode and changes nothing.
        XCTAssertEqual(code(unlock("5678")), "ok")
        XCTAssertFalse(isLocked)
        // The lock edit, now a passcode exists.
        XCTAssertEqual(code(try lock()), "ok")
        XCTAssertTrue(isLocked)
        XCTAssertEqual(code(unlock("1234")), "badPasscode", "the old passcode")
        XCTAssertTrue(isLocked)
        XCTAssertEqual(code(unlock("5678")), "ok")
        XCTAssertFalse(isLocked)
        // `resetPasscode`: the base64 of an external form, which the administrator's check must take.
        XCTAssertEqual(code(request("resetPasscode", ["authorization": .string("not base64!")])), "badValue")
        XCTAssertEqual(code(request("resetPasscode", ["authorization": .string(Data(count: 32).base64EncodedString())])), "notAdmin")
        // `newToken`: a new token, in the Keychain; refused under the lock.
        let renewed = request("newToken")
        XCTAssertEqual(code(renewed), "ok")
        let fresh = try XCTUnwrap(renewed["token"]?.stringValue)
        XCTAssertNotEqual(fresh, made)
        XCTAssertEqual(store.item(SecretAccount.token(machine: machine)).flatMap { String(data: $0, encoding: .utf8) }, fresh)
        XCTAssertEqual(request("token")["token"]?.stringValue, fresh)
        XCTAssertEqual(code(try lock()), "ok")
        XCTAssertEqual(code(request("newToken")), "operatorLock")
        XCTAssertEqual(code(request("token")), "ok", "Show and Copy work under the lock")
        // Malformed requests name the field they wanted.
        XCTAssertEqual(code(request("unlock")), "badValue")
        XCTAssertEqual(code(request("unlock", ["passcode": .number(5678)])), "badValue")
        XCTAssertEqual(code(request("passcode", ["new": .string("9999"), "old": .number(5678)])), "badValue")
        XCTAssertEqual(code(request("resetPasscode")), "badValue")
    }

    /// Spec 10 §12 — "Each request but `token` writes a note with the requester's source and no secret".
    func test_eachRequestButTokenWritesItsNote() throws {
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertEqual(setPasscode("4321", old: "1234"), "ok")
        XCTAssertEqual(code(try lock()), "ok")
        XCTAssertEqual(code(unlock("0000")), "badPasscode")
        XCTAssertEqual(code(request("unlock", ["passcode": .string("4321"), "source": .string("key")])), "ok")
        XCTAssertEqual(code(request("token")), "ok")
        XCTAssertEqual(code(request("newToken")), "ok")
        let form = Data(repeating: 7, count: 32)
        admin.accept(form)
        XCTAssertEqual(code(request("resetPasscode", ["authorization": .string(form.base64EncodedString())])), "ok")
        api.engine.settleLogs()
        XCTAssertEqual(api.disk.notes("passcodeSet").map { $0.note["changed"] }, [.bool(false), .bool(true)])
        let failed = try XCTUnwrap(api.disk.notes("unlockFailed").first)
        XCTAssertEqual(failed.note["request"], .string("unlock"))
        XCTAssertEqual(failed.note["attempts"], .number(1))
        XCTAssertEqual(api.disk.notes("unlocked").map(\.source.kind), [.key], "with the requester's source")
        XCTAssertEqual(api.disk.notes("tokenRenewed").count, 1)
        XCTAssertEqual(api.disk.notes("passcodeReset").map { $0.note["unlocked"] }, [.bool(false)])
        XCTAssertEqual(api.disk.notes("passcodeSet").map(\.source.kind), [.ui, .ui])
    }

    // MARK: - Five wrong in a row (Spec 10 §12 as corrected 2026-11-29)

    func test_fiveWrongPasscodesAcrossUnlockAndOldLockOutForAMinute() throws {
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertEqual(code(try lock()), "ok")
        for _ in 1...3 { XCTAssertEqual(code(unlock("0000")), "badPasscode") }
        XCTAssertEqual(setPasscode("9999", old: "0000"), "badPasscode", "a wrong `old` counts too")
        let fifth = unlock("0000")
        XCTAssertEqual(code(fifth), "tooManyAttempts", "the fifth wrong one's answer included")
        XCTAssertEqual(fifth["retryMs"], .number(60_000))
        // A refusal while the minute runs neither counts nor extends it, the right passcode included.
        clock.advance(seconds: 20)
        let waiting = unlock("1234")
        XCTAssertEqual(code(waiting), "tooManyAttempts")
        XCTAssertEqual(waiting["retryMs"], .number(40_000))
        XCTAssertTrue(isLocked)
        // After the minute, each wrong one starts another, until a right one.
        clock.advance(seconds: 40)
        let sixth = unlock("0000")
        XCTAssertEqual(code(sixth), "tooManyAttempts")
        XCTAssertEqual(sixth["retryMs"], .number(60_000))
        clock.advance(seconds: 60)
        XCTAssertEqual(code(unlock("1234")), "ok")
        XCTAssertFalse(isLocked)
        XCTAssertEqual(keeper.attempts, 0)
        api.engine.settleLogs()
        XCTAssertEqual(api.disk.notes("unlockFailed").compactMap { $0.note["attempts"]?.intValue }, [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(api.disk.notes("unlockFailed").compactMap { $0.note["request"]?.stringValue },
                       ["unlock", "unlock", "unlock", "passcode", "unlock", "unlock"])
    }

    /// "The engine keeps the count in memory and writes it with the passcode in the Keychain ..., so a restart
    /// doesn't reset it: an engine that reads a count of five or more starts a full 60 seconds then".
    func test_theLockoutHoldsAcrossARestart() throws {
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertEqual(code(try lock()), "ok")
        for _ in 1...5 { _ = unlock("0000") }
        keeper.settle()
        XCTAssertEqual(PasscodeItem.read(try XCTUnwrap(store.item(SecretAccount.passcode(machine: machine))))?.attempts, 5)
        clock.advance(seconds: 3_600)
        attach()   // the restart: a new keeper reads the same item
        let refused = unlock("1234")
        XCTAssertEqual(code(refused), "tooManyAttempts")
        XCTAssertEqual(refused["retryMs"], .number(60_000), "a full minute from the read")
        clock.advance(seconds: 60)
        XCTAssertEqual(code(unlock("1234")), "ok")
        keeper.settle()
        XCTAssertEqual(PasscodeItem.read(try XCTUnwrap(store.item(SecretAccount.passcode(machine: machine))))?.attempts, 0)
    }

    // MARK: - The Keychain (Spec 10 §12)

    /// "an unlock answers at once while the count's Keychain write waits".
    func test_anUnlockAnswersWhileTheCountsWriteWaits() throws {
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertEqual(code(try lock()), "ok")
        store.holdWrites()
        XCTAssertEqual(code(answerWithoutSettling("unlock", ["passcode": .string("0000")])), "badPasscode")
        XCTAssertTrue(waitUntil(5) { self.store.heldWrites == 1 }, "the count's write waits on its prompt")
        XCTAssertEqual(code(answerWithoutSettling("unlock", ["passcode": .string("1234")])), "ok")
        XCTAssertFalse(isLocked)
        store.releaseWrites()
        keeper.settle()
        XCTAssertEqual(PasscodeItem.read(try XCTUnwrap(store.item(SecretAccount.passcode(machine: machine))))?.attempts, 0,
                       "the writes land in order: the right one's count last")
    }

    /// "the lock edit is refused with `keychain` while the passcode can't be read"; and while the launch read waits
    /// on its prompt (Spec 10 §12 as corrected 2026-11-29).
    func test_whileThePasscodeCantBeReadLockingAndUnlockingAreKeychain() throws {
        let subscriber = api.local()
        _ = request("subscribe", ["topics": .array([.string("engine")])], from: subscriber)
        store.unreadable = "the user refused the system's prompt"
        attach()
        XCTAssertEqual(code(try lock()), "keychain")
        XCTAssertEqual(setPasscode("1234"), "keychain")
        XCTAssertEqual(code(unlock("1234")), "keychain")
        api.tick()
        let engine = try XCTUnwrap(subscriber.next().events("engine").last)
        XCTAssertEqual(engine["passcode"], .null, "null while it can't be read")
        XCTAssertTrue(engine["badges"]?.arrayValue?.contains { $0.objectValue?["kind"] == .string("keychain") } == true)

        store.unreadable = nil
        store.holdReads()
        attach(settle: false)
        XCTAssertEqual(code(try lock()), "keychain", "not read yet")
        api.tick()
        let waiting = try XCTUnwrap(subscriber.next().events("engine").last)
        XCTAssertEqual(waiting["passcode"], .null)
        XCTAssertFalse(waiting["badges"]?.arrayValue?.contains { $0.objectValue?["kind"] == .string("keychain") } == true,
                       "the badge shows once a read has failed, not while it waits")
        store.answerPrompt()
        keeper.settle()
        api.tick()
        XCTAssertEqual(subscriber.next().events("engine").last?["passcode"], .bool(false))
    }

    /// "a new passcode and a new token are answered once they are in the Keychain, and refused with `keychain`,
    /// changing nothing, when they can't be written".
    func test_aPasscodeOrTokenThatCantBeWrittenChangesNothing() throws {
        let token = try XCTUnwrap(request("token")["token"]?.stringValue)
        store.acceptsWrites = false
        XCTAssertEqual(setPasscode("1234"), "keychain")
        XCTAssertEqual(keeper.standing, .notSet)
        XCTAssertEqual(code(try lock()), "noPasscode")
        XCTAssertEqual(code(request("newToken")), "keychain")
        XCTAssertEqual(request("token")["token"]?.stringValue, token)
    }

    // MARK: - The lock edit and the unlock (Spec 10 §12, Spec 5 §2 and §8)

    func test_lockingIsAnEditOffTheUndoStackAndUnlockingIsALockEvent() throws {
        let subscriber = client!
        _ = request("subscribe", ["topics": .array([.string("library"), .string("engine")])], from: subscriber)
        XCTAssertEqual(setPasscode("1234"), "ok")
        try api.send("edit list 7 title \"Doxology (Old 100th)\"", from: client)
        api.tick()
        let steps = control.history.undo
        XCTAssertEqual(steps.count, 1)
        _ = subscriber.next()
        let revision = control.revision
        XCTAssertEqual(code(try lock()), "ok")
        XCTAssertEqual(control.history.undo, steps, "the lock edit never joins the undo stack")
        XCTAssertEqual(control.revision, revision + 1, "an edit like any other")
        let locking = subscriber.next()
        XCTAssertEqual(locking.events("library").last?["cause"], .string("edit"))
        XCTAssertEqual(locking.events("engine").last?["lock"], .bool(true))
        XCTAssertEqual(locking.events("engine").last?["passcode"], .bool(true))
        api.tick(70)
        api.engine.waitForWrites()
        XCTAssertEqual(try lockOnDisk(), true, "machine.json written")

        let id = client.send("unlock", ["passcode": .string("1234")])
        api.tick()
        keeper.settle()
        api.tick()
        XCTAssertFalse(isLocked)
        XCTAssertEqual(control.revision, revision + 2, "and every unlock")
        let unlocking = subscriber.next()
        let event = try XCTUnwrap(unlocking.events("library").last)
        XCTAssertEqual(event["cause"], .string("lock"))
        XCTAssertEqual(event["changed"]?.arrayValue?.first?.objectValue?["object"], .string("machine"))
        XCTAssertEqual(event["changed"]?.arrayValue?.first?.objectValue?["paths"], .array([.string("operatorLock.enabled")]))
        XCTAssertEqual(unlocking.events("engine").last?["lock"], .bool(false))
        // The unlock's answer comes after its events, on the connection that sent it.
        let answer = try XCTUnwrap(unlocking.firstIndex { $0["id"] == .number(Double(id)) })
        XCTAssertEqual(unlocking[answer]["result"], .string("ok"))
        let lockEvent = try XCTUnwrap(unlocking.firstIndex { $0["topic"] == .string("library") })
        let engineEvent = try XCTUnwrap(unlocking.lastIndex { $0["topic"] == .string("engine") })
        XCTAssertLessThan(lockEvent, answer)
        XCTAssertLessThan(engineEvent, answer)
        api.engine.settleLogs()
        let note = try XCTUnwrap(api.disk.notes("unlocked").last)
        XCTAssertEqual(event["seq"], .number(Double(note.seq)), "the event carries the note's seq")
        api.tick(70)
        api.engine.waitForWrites()
        XCTAssertEqual(try lockOnDisk(), false, "machine.json written")
        // The steps from before the lock are still there to undo.
        XCTAssertEqual(control.history.undo, steps)
    }

    func lockOnDisk() throws -> Bool? {
        let data = try Data(contentsOf: api.disk.machineRoot.appendingPathComponent("machine.json"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (object["operatorLock"] as? [String: Any])?["enabled"] as? Bool
    }

    /// `machine.json` edited by hand, as a person with a text editor would: `change` gets the file's JSON.
    func editByHand(_ change: (inout [String: Any]) -> Void) throws {
        let url = api.disk.machineRoot.appendingPathComponent("machine.json")
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        change(&object)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]).write(to: url)
    }

    /// The writer's second passes and what is due is written.
    func letTheWriterWrite() {
        api.tick(70)
        api.engine.waitForWrites()
        api.tick()
    }

    // MARK: - On disk (Spec 10 §12 as corrected 2026-11-29)

    /// "a hand edit of `machine.json` doesn't unlock": "the reload keeps the engine's value and writes it back, with a
    /// log line"; and the other way, a hand edit doesn't lock a station without a passcode.
    func test_aHandEditOfMachineJsonDoesntUnlock() throws {
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertEqual(code(try lock()), "ok")
        letTheWriterWrite()
        XCTAssertEqual(try lockOnDisk(), true)
        try editByHand { $0["operatorLock"] = ["enabled": false] }
        api.engine.scanDisk()
        XCTAssertTrue(isLocked, "the engine's lock stands")
        XCTAssertTrue(api.engine.log.contains("written back"), "with a log line")
        letTheWriterWrite()
        XCTAssertEqual(try lockOnDisk(), true, "and is written back")
        // A file that doesn't read while the station is locked is written over too.
        try Data("{ \"operatorLock\": ".utf8).write(to: api.disk.machineRoot.appendingPathComponent("machine.json"))
        api.engine.scanDisk()
        letTheWriterWrite()
        XCTAssertEqual(try lockOnDisk(), true)

        XCTAssertEqual(code(unlock("1234")), "ok")
        letTheWriterWrite()
        XCTAssertEqual(try lockOnDisk(), false)
        try editByHand { $0["operatorLock"] = ["enabled": true] }
        api.engine.scanDisk()
        XCTAssertFalse(isLocked, "a hand edit doesn't lock either")
        letTheWriterWrite()
        XCTAssertEqual(try lockOnDisk(), false)
    }

    /// Nothing else of a hand-edited `machine.json` is read while the engine runs, and the engine doesn't write over a
    /// change that leaves the lock alone: it is read at the next launch, as before (Area 18 reading).
    func test_aHandEditThatLeavesTheLockAloneIsLeftForTheNextLaunch() throws {
        let campus = control.machine.settings.campusName
        try editByHand { $0["campusName"] = "Edited by hand" }
        api.engine.scanDisk()
        letTheWriterWrite()
        XCTAssertEqual(control.machine.settings.campusName, campus)
        let data = try Data(contentsOf: api.disk.machineRoot.appendingPathComponent("machine.json"))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["campusName"] as? String, "Edited by hand")
        XCTAssertFalse(api.engine.log.contains("written back"))
    }

    // MARK: - The token (Spec 10 §12)

    /// "`newToken` closes every LAN connection"; the local socket's stay, and the next LAN client signs in with the new one.
    func test_newTokenClosesEveryLanConnection() throws {
        let first = api.lan()
        let second = api.lan()
        XCTAssertFalse(first.connection.isClosed || second.connection.isClosed)
        let renewed = request("newToken")
        let token = try XCTUnwrap(renewed["token"]?.stringValue)
        XCTAssertTrue(first.connection.isClosed)
        XCTAssertTrue(second.connection.isClosed)
        XCTAssertFalse(client.connection.isClosed, "the local socket's connections stay")
        let old = ApiTestClient(hub: api.hub, origin: .lan)
        old.send("auth", ["token": .string(ApiFixture.token)])
        api.tick()
        XCTAssertTrue(old.connection.isClosed, "the old token is refused")
        let fresh = ApiTestClient(hub: api.hub, origin: .lan)
        let auth = fresh.send("auth", ["token": .string(token)])
        api.tick()
        XCTAssertEqual(fresh.answer(to: auth)?["result"], .string("ok"))
        XCTAssertFalse(fresh.connection.isClosed)
    }

    // MARK: - The administrator's reset (Spec 10 §12)

    /// "the administrator's reset checks its authorization": refused, the station stays locked with its passcode; taken,
    /// the passcode is removed and the lock goes off, "even while the Keychain can't be read".
    func test_theAdministratorsResetChecksItsAuthorization() throws {
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertEqual(code(try lock()), "ok")
        let form = Data((0..<32).map { UInt8($0) })
        XCTAssertEqual(code(request("resetPasscode", ["authorization": .string(form.base64EncodedString())])), "notAdmin")
        XCTAssertTrue(isLocked)
        XCTAssertEqual(admin.checks, [form])
        admin.accept(form)
        let revision = control.revision
        XCTAssertEqual(code(request("resetPasscode", ["authorization": .string(form.base64EncodedString())])), "ok")
        XCTAssertFalse(isLocked)
        XCTAssertEqual(control.revision, revision + 1)
        XCTAssertEqual(keeper.standing, .notSet, "locking needs a new one")
        keeper.settle()
        XCTAssertNil(store.item(SecretAccount.passcode(machine: machine)), "the item is removed")
        XCTAssertEqual(code(try lock()), "noPasscode")

        // Even while the Keychain can't be read: the passcode forgotten, the lock off, the removal's failure logged.
        XCTAssertEqual(setPasscode("1234"), "ok")
        XCTAssertEqual(code(try lock()), "ok")
        store.unreadable = "the keychain is locked"
        store.acceptsWrites = false
        attach()
        XCTAssertEqual(code(request("resetPasscode", ["authorization": .string(form.base64EncodedString())])), "ok")
        XCTAssertFalse(isLocked)
        keeper.settle()
        XCTAssertTrue(api.engine.log.contains("could not be removed"))
    }

    /// The real check never asks: a form that isn't one, and an authorization that holds no right, are refused, with
    /// no prompt from the engine.
    func test_theSystemsCheckRefusesWithoutAsking() throws {
        let check = SystemAdministratorCheck()
        XCTAssertFalse(check.holdsAdministratorRight(Data()))
        XCTAssertFalse(check.holdsAdministratorRight(Data(count: 7)))
        XCTAssertFalse(check.holdsAdministratorRight(Data(count: 32)))
        var made: AuthorizationRef?
        XCTAssertEqual(AuthorizationCreate(nil, nil, [], &made), errAuthorizationSuccess)
        let authorization = try XCTUnwrap(made)
        defer { AuthorizationFree(authorization, []) }
        var form = AuthorizationExternalForm()
        XCTAssertEqual(AuthorizationMakeExternalForm(authorization, &form), errAuthorizationSuccess)
        let data = withUnsafeBytes(of: &form) { Data($0) }
        XCTAssertFalse(check.holdsAdministratorRight(data), "an authorization with no administrator's credential")
    }
}
