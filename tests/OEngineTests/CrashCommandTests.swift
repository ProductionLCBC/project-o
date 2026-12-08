import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 2 §3 as corrected 2026-12-08 (Area 28) — `system crash engine`,
/// `system crash app` and `system hang engine`; Spec 10 §2 as corrected the
/// same day, "When the app ends". Spec 10 §18, Area 28's crash commands — "A
/// real engine answers `system crash engine`, writes and sends its line, then
/// ends by an abort, not on the render thread, and the next launch is a
/// relaunch that puts the last state back; `system hang engine` answers, then
/// neither its control loop nor `ping` answers while its outputs keep
/// presenting ... `system crash app` sends `crash` to each connection that
/// named the app, `noop` with none ... A connection that named the app and
/// closes with neither `bye` nor `stop` has the engine open its path, at once
/// three times in two minutes and then five seconds apart, each with its note
/// in the command log; `bye`, `stop`, a LAN client and a connection that never
/// named the app open nothing."
///
/// The harness records the abort and the hang in their place (`crashedAt`,
/// `hungAt`); `EngineProcessCrashTests` runs them on the real threads.
/// A value handed to a closure that may run on another thread; the test reads it only between ticks.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
}

final class CrashCommandTests: XCTestCase {
    static let second = 60   // ticks, at the harness's 60 fps
    static let appPath = "/Applications/Project O.app"

    private func subscribed(_ api: ApiFixture, to topics: [String]) -> ApiTestClient {
        let client = api.local()
        client.send("subscribe", ["topics": .array(topics.map(JSONValue.string))])
        api.tick()
        _ = client.next()
        return client
    }

    /// A local connection that has named the app.
    private func app(_ api: ApiFixture, path: String = CrashCommandTests.appPath) -> ApiTestClient {
        let client = api.local()
        let id = client.send("app", ["path": .string(path)])
        api.tick()
        XCTAssertEqual(client.answer(to: id)?["result"], .string("ok"))
        _ = client.next()
        return client
    }

    // MARK: - system crash engine

    func test_systemCrashEngineAnswersWritesAndSendsItsLineThenAbortsHalfASecondLater() throws {
        let api = try ApiFixture()
        let disk = api.disk
        let client = subscribed(api, to: ["commands"])
        try api.send("popup 1 set \"Welcome\"", from: client)
        api.tick(Self.second + 1)   // the state is on disk a second later (Spec 9 §4)
        _ = client.next()
        // At the abort: is the line in the day's file?
        let seen = LockedList(), frames = LockedList()
        let held = Unchecked(value: disk)
        api.engine.engine.crashEngine = {
            guard seen.values.isEmpty else { return }
            let disk = held.value
            let written = disk.commandLog().contains { $0.entry?.command == .systemCrash(target: .engine) && $0.entry?.result == .ok }
            seen.append("written \(written)")
            frames.append("\(disk.engine.frame)")
        }

        let sent = try api.send("system crash engine", from: client)
        api.tick()
        let first = api.engine.frame
        XCTAssertEqual(client.answer(to: sent)?["result"], .string("ok"), "it answers ok")
        let line = try XCTUnwrap(client.next().events("commands").first { $0["text"] == .string("system crash engine") }, "and sends its line")
        XCTAssertEqual(line["result"], .string("ok"))
        XCTAssertEqual(line["command"], .object(["cmd": .string("system.crash"), "target": .string("engine")]))
        XCTAssertTrue(seen.values.isEmpty, "not at once")

        api.tick(Self.second / 2 - 1)
        XCTAssertTrue(seen.values.isEmpty, "not before half a second")
        api.tick(3)
        XCTAssertEqual(seen.values, ["written true"], "its line written first")
        XCTAssertTrue(Self.halfASecond(after: first, at: frames.values.first), "half a second later, to the frame: \(frames.values)")

        // It doesn't end clean: the next launch, a relaunch as the app makes it, puts the last state back.
        XCTAssertEqual((try JSONValue.parse(try XCTUnwrap(disk.data(.machine, "state/last.json")))).objectValue?["clean"], .bool(false))
        let after = try DiskFixture(continuing: disk, configure: { $0.settings.restoreLastState = false }, relaunch: true)
        XCTAssertEqual(after.engine.state.popups, [1: "Welcome"])
        let start = after.commandLog().last { $0.note?.event == "start" }
        XCTAssertEqual(start?.note?.note["previous"], .string("unclean"))
    }

    func test_aSecondCrashCommandKeepsTheFirstsTime() throws {
        let api = try ApiFixture()
        let client = api.local()
        try api.send("system crash engine", from: client)
        api.tick()
        let first = api.engine.frame
        api.tick(10)
        try api.send("system crash engine", from: client)
        api.tick(Self.second / 2 - 10 + 2)
        XCTAssertTrue(Self.halfASecond(after: first, at: api.engine.crashedAt.map(String.init)), "half a second after the first: \(String(describing: api.engine.crashedAt))")
    }

    /// The first frame at or past half a second on: the 30th or the 31st at 60 fps, as the period rounds.
    static func halfASecond(after first: Int64, at frame: String?) -> Bool {
        guard let frame, let crashed = Int64(frame) else { return false }
        return (Int64(second / 2)...Int64(second / 2 + 1)).contains(crashed - first)
    }

    // MARK: - system hang engine

    func test_systemHangEngineAnswersThenNeitherTheControlLoopNorPingAnswersWhileTheOutputsPresent() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["commands"])
        try api.send("channel 2 write text \"Amen\"", from: client)
        api.tick(2)
        _ = client.next()

        let sent = try api.send("system hang engine", from: client)
        api.tick()
        XCTAssertEqual(client.answer(to: sent)?["result"], .string("ok"), "it answers")
        XCTAssertNotNil(client.next().events("commands").first { $0["text"] == .string("system hang engine") }, "and sends its line")
        XCTAssertTrue(api.engine.engine.isHung)
        XCTAssertEqual(api.engine.hungAt, api.engine.frame, "the control side stops at the end of that build")
        api.disk.engine.settleLogs()
        XCTAssertTrue(api.disk.commandLog().contains { $0.entry?.command == .systemHang }, "its line is written")

        let render = api.engine.renderLoop
        let ticks = render.totalTicks, plan = render.lastTakenPlanFrame
        let ping = client.send("ping")
        try api.send("channel 2 clear", from: client)
        api.tick(Self.second)
        XCTAssertNil(client.answer(to: ping, wait: 0.2), "ping isn't answered")
        XCTAssertTrue(client.next(wait: 0.2).isEmpty, "nothing is sent")
        guard case .text(let text)? = api.engine.state.channels[2]?.content else { return XCTFail("channel 2 keeps its text") }
        XCTAssertEqual(text.fields["body"], "Amen", "the clear never ran")
        XCTAssertEqual(render.totalTicks, ticks + Int64(Self.second), "the outputs keep presenting")
        XCTAssertEqual(render.lastTakenPlanFrame, plan, "on what was live")
        XCTAssertEqual(api.engine.hungAt, api.engine.frame - Int64(Self.second), "and the hang came once")
    }

    // MARK: - system crash app

    func test_systemCrashAppIsNoopWithNoAppConnected() throws {
        let api = try ApiFixture()
        let client = api.local()
        let sent = try api.send("system crash app", from: client)
        api.tick()
        XCTAssertEqual(client.answer(to: sent)?["result"], .string("noop"))
        XCTAssertFalse(client.next().contains { $0["type"] == .string("crash") })
        XCTAssertEqual(api.entries.last?.command, .systemCrash(target: .app))
        XCTAssertEqual(api.entries.last?.result, .noop, "logged noop")
    }

    func test_systemCrashAppSendsCrashToEachConnectionThatNamedTheAppAfterItsResult() throws {
        let api = try ApiFixture()
        let first = app(api)
        let second = app(api, path: "/Applications/Project O 2.app")
        let other = api.local()
        let lan = api.lan()
        let refused = lan.send("app", ["path": .string(Self.appPath)])
        api.tick()
        XCTAssertTrue(lan.answer(to: refused)?["reason"]?.stringValue?.hasPrefix("localOnly: ") == true, "the LAN can't name the app")
        _ = other.next()
        _ = lan.next()

        let sent = try api.send("system crash app", from: first)
        api.tick()
        let toFirst = first.next()
        XCTAssertEqual(toFirst.shape, ["result", "crash"], "its result first, then crash")
        XCTAssertEqual(toFirst.first?["result"], .string("ok"))
        XCTAssertEqual(toFirst.first?["id"], .number(Double(sent)))
        XCTAssertEqual(second.next().shape, ["crash"])
        XCTAssertTrue(other.next().isEmpty, "a connection that never named the app gets nothing")
        XCTAssertTrue(lan.next().isEmpty)
        XCTAssertEqual(api.entries.last?.result, .ok)

        api.tick()
        XCTAssertTrue(first.next().isEmpty, "once")
    }

    // MARK: - When the app ends

    private final class Seconds: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double = 1_000
        var now: Double {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    /// An engine whose reopener opens into `opened` and waits into `waits`, at once.
    private func reopening(_ api: ApiFixture, clock: Seconds, opened: LockedList, waits: LockedList) {
        let reopener = api.engine.engine.reopener
        reopener.now = { clock.now }
        reopener.after = { seconds, work in
            waits.append("\(seconds)")
            work()
        }
        api.engine.engine.openApp = { path, done in
            opened.append(path)
            done(true)
        }
    }

    private func reopenNotes(_ api: ApiFixture) -> [LogNote] {
        api.engine.control.commandLog.lines.compactMap(\.note).filter { $0.event == "appReopened" }
    }

    func test_anAppThatClosesWithoutByeOrStopIsOpenedAgainAtOnceThreeTimesInTwoMinutesThenFiveSecondsApart() throws {
        let api = try ApiFixture()
        let clock = Seconds(), opened = LockedList(), waits = LockedList()
        reopening(api, clock: clock, opened: opened, waits: waits)
        let start = clock.now
        for offset in [0.0, 10, 20, 30, 40] {
            clock.now = start + offset
            app(api).connection.close()
        }
        XCTAssertEqual(opened.values, Array(repeating: Self.appPath, count: 5), "every end opens it")
        XCTAssertEqual(waits.values, ["5.0", "5.0"], "the fourth and fifth in two minutes after five seconds")
        // The two minutes slide: at 141 s only the ends at 30 and 40 lie in the two minutes before it.
        clock.now = start + 141
        app(api).connection.close()
        XCTAssertEqual(waits.values.count, 2, "at once")
        clock.now = start + 145
        app(api).connection.close()
        XCTAssertEqual(waits.values.count, 3, "30, 40 and 141 lie in the two minutes before it: after five seconds")
        clock.now = start + 300
        app(api).connection.close()
        XCTAssertEqual(waits.values.count, 3, "after a quiet two minutes, at once again")
        XCTAssertEqual(opened.values.count, 8)

        api.tick()
        let notes = reopenNotes(api)
        XCTAssertEqual(notes.count, 8, "each with its note in the command log")
        XCTAssertEqual(notes.first?.text, "Opened the app again after it ended")
        XCTAssertEqual(notes.first?.note["path"], .string(Self.appPath))
        XCTAssertEqual(notes.first?.source.kind, .engine)
    }

    func test_byeStopALanClientAndAConnectionThatNeverNamedTheAppOpenNothing() throws {
        let api = try ApiFixture()
        let clock = Seconds(), opened = LockedList(), waits = LockedList()
        reopening(api, clock: clock, opened: opened, waits: waits)
        api.hub.stopEngine = { Engine.StopReport() }

        let bye = app(api)
        let said = bye.send("bye")
        api.tick()
        XCTAssertEqual(bye.answer(to: said)?["result"], .string("ok"))
        bye.connection.close()

        let stop = app(api)
        let exited = expectation(description: "the stop answered")
        api.hub.afterStop = { exited.fulfill() }
        let stopped = stop.send("stop")
        api.tick()
        wait(for: [exited], timeout: 10)
        XCTAssertEqual(stop.answer(to: stopped)?["result"], .string("ok"))
        stop.connection.close()

        let lan = api.lan()
        lan.send("app", ["path": .string(Self.appPath)])
        api.tick()
        lan.connection.close()

        api.local().connection.close()

        let unnamed = api.local()
        let bad = unnamed.send("app", ["path": .string("Project O.app")])
        api.tick()
        XCTAssertTrue(unnamed.answer(to: bad)?["reason"]?.stringValue?.hasPrefix("badValue: ") == true, "a path that isn't whole is refused")
        unnamed.connection.close()

        XCTAssertTrue(opened.values.isEmpty, "\(opened.values)")
        api.tick()
        XCTAssertTrue(reopenNotes(api).isEmpty)
    }

    func test_anEngineThatIsStoppingOpensNothingWhenItsConnectionsClose() throws {
        let api = try ApiFixture()
        let clock = Seconds(), opened = LockedList(), waits = LockedList()
        reopening(api, clock: clock, opened: opened, waits: waits)
        _ = app(api)
        api.engine.stop()
        api.hub.closeAll()
        api.tick()
        XCTAssertTrue(opened.values.isEmpty, "the engine closed it: the app didn't end")
    }

    func test_anEngineWithNoOpenerOpensNothingAndWritesNoNote() throws {
        // The harness, as an engine started by hand with nothing to open the app with.
        let api = try ApiFixture()
        app(api).connection.close()
        api.tick()
        XCTAssertTrue(reopenNotes(api).isEmpty)
    }

    func test_anAppThatCouldNotBeOpenedWritesNoNote() throws {
        let api = try ApiFixture()
        api.engine.engine.openApp = { _, done in done(false) }
        app(api).connection.close()
        api.tick()
        XCTAssertTrue(reopenNotes(api).isEmpty, "the note says it opened; it didn't")
    }
}
