import Foundation
import XCTest
import OCore
import OFormats
@testable import OEngine
@testable import OMach

/// Spec 2 §3 as corrected 2026-12-08 (Area 28) and Spec 10 §18's crash
/// commands, on the engine process as `oengine run` assembles it: the real
/// threads, clocks and socket, on a temporary copy of the fixture roots, its
/// outputs absent and its audio off (as `EngineProcessApiTests`). The abort,
/// the hang and the opening of the app are swapped for recorders, so the test
/// process lives on; what they prove is where and when each is called. It
/// needs a GPU, so it runs where the Metal tests run.
final class EngineProcessCrashTests: XCTestCase {
    @MainActor
    private func makeProcess(_ folder: URL) throws -> EngineProcess {
        try FileManager.default.copyItem(at: EngineFixtures.libraryRoot, to: folder.appendingPathComponent("library"))
        try FileManager.default.copyItem(at: EngineFixtures.machineRoot, to: folder.appendingPathComponent("machine"))
        var roots = try LoadedRoots.load(libraryRoot: folder.appendingPathComponent("library"), machineRoot: folder.appendingPathComponent("machine"))
        // Outputs on screens that aren't there: absent, so no window opens.
        roots.machine.outputs = try EngineFixtures.spikeMachine().outputs
        roots.machine.settings.network.oscOutTargets = []
        roots.machine.settings.startupMacro = nil
        var options = EngineProcess.Options()
        options.audio = false
        options.oscPort = 0
        return try EngineProcess(roots: roots, options: options, log: EngineLog(category: "test-process"))
    }

    /// Every message within `seconds`, in order.
    private static func messages(_ client: SocketClient, for seconds: Double) -> [[String: JSONValue]] {
        let deadline = Date(timeIntervalSinceNow: seconds)
        var all: [[String: JSONValue]] = []
        while deadline.timeIntervalSinceNow > 0, let message = client.next(seconds: deadline.timeIntervalSinceNow) { all.append(message) }
        return all
    }

    private static func commandLogText(_ folder: URL) -> String {
        let logs = folder.appendingPathComponent("machine/logs")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []).filter { $0.hasPrefix("commands-") }.sorted()
        return names.map { (try? String(contentsOf: logs.appendingPathComponent($0), encoding: .utf8)) ?? "" }.joined()
    }

    /// "A real engine answers `system crash engine`, writes and sends its
    /// line, then ends by an abort, not on the render thread".
    @MainActor
    func test_theRealEngineAbortsOnItsControlThreadOnceItsLineIsWrittenAndSent() throws {
        try MetalHarness.skipOnHostedRunner("the engine process")
        guard MetalBackend.isAvailable else { throw XCTSkip("no Metal device on this machine") }
        let folder = try ShortFolder.make()
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = try makeProcess(folder)
        let at = LockedList()
        let aborted = expectation(description: "the abort was called")
        process.engine.crashEngine = {
            guard at.values.isEmpty else { return }
            let written = Self.commandLogText(folder).contains("\"system.crash\"")
            at.append("\(Thread.current.name ?? "?") written=\(written)")
            aborted.fulfill()
        }
        process.start()
        defer { process.stop() }

        let socketPath = folder.appendingPathComponent("machine/engine.sock").path
        let outcome = LockedList()
        let done = expectation(description: "the client has its answers")
        Thread.detachNewThread {
            defer { done.fulfill() }
            guard case .success(let client) = SocketClient.connect(to: socketPath), client.next()?["type"] == .string("hello") else {
                return outcome.append("no connection")
            }
            let subscribe = client.send("subscribe", ["topics": .array([.string("commands")])])
            _ = client.answer(to: subscribe)
            let sent = client.send("command", ["command": .object(["cmd": .string("system.crash"), "target": .string("engine")])])
            let got = Self.messages(client, for: 1.5)
            outcome.append("result \(got.first { $0["id"] == .number(Double(sent)) }?["result"]?.stringValue ?? "none")")
            let line = got.first { $0["topic"] == .string("commands") && $0["text"] == .string("system crash engine") }
            outcome.append("line \(line?["result"]?.stringValue ?? "none")")
        }
        wait(for: [done, aborted], timeout: 30)
        XCTAssertEqual(outcome.values, ["result ok", "line ok"], "it answers and sends its line")
        XCTAssertEqual(at.values, ["o.engine.control written=true"], "on the control thread, its line written first")
    }

    /// "`system hang engine` answers, then neither its control loop nor
    /// `ping` answers while its outputs keep presenting".
    @MainActor
    func test_theRealEngineHangsItsControlThreadWhileTheRenderThreadRunsOn() throws {
        try MetalHarness.skipOnHostedRunner("the engine process")
        guard MetalBackend.isAvailable else { throw XCTSkip("no Metal device on this machine") }
        let folder = try ShortFolder.make()
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = try makeProcess(folder)
        let at = LockedList()
        let release = DispatchSemaphore(value: 0)
        process.engine.hangControl = {
            at.append(Thread.current.name ?? "?")
            release.wait()
        }
        process.start()
        defer {
            release.signal()
            process.stop()
        }

        let socketPath = folder.appendingPathComponent("machine/engine.sock").path
        let outcome = LockedList()
        let render = process.engine.render
        let done = expectation(description: "the client has its answers")
        Thread.detachNewThread {
            defer { done.fulfill() }
            guard case .success(let client) = SocketClient.connect(to: socketPath), client.next()?["type"] == .string("hello") else {
                return outcome.append("no connection")
            }
            let sent = client.send("command", ["command": .object(["cmd": .string("system.hang")])])
            outcome.append("result \(client.answer(to: sent)?["result"]?.stringValue ?? "none")")
            Thread.sleep(forTimeInterval: 0.2)
            let ticks = render.totalTicks, plan = render.lastTakenPlanFrame
            let ping = client.send("ping")
            outcome.append("ping \(client.answer(to: ping, seconds: 1.5)?["type"]?.stringValue ?? "unanswered")")
            outcome.append("render ran \(render.totalTicks > ticks + 30) on plan \(render.lastTakenPlanFrame == plan ? "held" : "moved")")
        }
        wait(for: [done], timeout: 30)
        XCTAssertEqual(outcome.values, ["result ok", "ping unanswered", "render ran true on plan held"])
        XCTAssertEqual(at.values, ["o.engine.control"], "the control thread stops, once")
    }

    /// Spec 10 §2 as corrected 2026-12-08 — the process opens the app again
    /// when the connection that named it closes on the real socket. The
    /// system's opener is wired; the test's records in its place.
    @MainActor
    func test_theAppsConnectionClosingOnTheSocketHasTheProcessOpenItAgain() throws {
        try MetalHarness.skipOnHostedRunner("the engine process")
        guard MetalBackend.isAvailable else { throw XCTSkip("no Metal device on this machine") }
        let folder = try ShortFolder.make()
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = try makeProcess(folder)
        process.start()
        defer { process.stop() }
        XCTAssertNotNil(process.engine.openApp, "the process opens the app through the system")
        XCTAssertNotNil(process.engine.reopener.running, "and looks at the system's running apps first")
        let opened = LockedList()
        process.engine.openApp = { path, done in
            opened.append(path)
            done(nil)
        }
        process.engine.reopener.running = { _, answer in answer(false) }

        let socketPath = folder.appendingPathComponent("machine/engine.sock").path
        let named = expectation(description: "the app named itself, then went")
        Thread.detachNewThread {
            defer { named.fulfill() }
            guard case .success(let client) = SocketClient.connect(to: socketPath), client.next()?["type"] == .string("hello") else { return }
            let id = client.send("app", ["path": .string("/Applications/Project O.app")])
            _ = client.answer(to: id)
            // The client goes out of scope here: its socket closes with neither `bye` nor `stop`.
        }
        wait(for: [named], timeout: 30)
        XCTAssertTrue(waitUntil(10) { opened.values == ["/Applications/Project O.app"] }, "\(opened.values)")
        XCTAssertTrue(waitUntil(10) { process.engine.control.commandLog.lines.contains { $0.note?.event == "appReopened" } }, "with its note")
    }

    /// Spec 10 §2 as corrected 2026-12-08 — the system's own opener, the one
    /// the process wires, on an app that isn't there, so nothing opens: the
    /// system answers on a queue of its own, and the answer says the app
    /// didn't open. Until Adam's try of 2026-12-08 found it, that answer was
    /// checked for the main thread and ended the process, here the tests.
    @MainActor
    func test_theSystemsOpenerAnswersOffTheMainThreadAndTheProcessLivesOn() {
        let answered = expectation(description: "the opener answered")
        let got = LockedList()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("No Such App \(UUID().uuidString).app").path
        EngineProcess.openApp(at: path) { refused in
            got.append("opened \(refused == nil), on the main thread \(Thread.isMainThread)")
            answered.fulfill()
        }
        wait(for: [answered], timeout: 30)
        XCTAssertEqual(got.values, ["opened false, on the main thread false"])
    }

    /// Spec 10 §2 as corrected 2026-12-08 after Adam's try — "as soon as
    /// macOS has let the ended app go": the system's look at its running apps,
    /// by the bundle's path. An app that isn't there isn't running.
    @MainActor
    func test_theSystemsLookFindsNoRunningAppAtAPathWithNone() {
        let answered = expectation(description: "the look answered")
        let got = LockedList()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("No Such App \(UUID().uuidString).app").path
        EngineProcess.stillRunning(path) { running in
            got.append("running \(running)")
            answered.fulfill()
        }
        wait(for: [answered], timeout: 30)
        XCTAssertEqual(got.values, ["running false"])
    }

    /// Spec 10 §2 as corrected 2026-12-08 after Adam's try — the same look
    /// finds an app that runs, here the Finder, by its bundle's path.
    @MainActor
    func test_theSystemsLookFindsARunningAppByItsBundlesPath() throws {
        try MetalHarness.skipOnHostedRunner("a desktop's Finder")
        let answered = expectation(description: "the look answered")
        let got = LockedList()
        EngineProcess.stillRunning("/System/Library/CoreServices/Finder.app") { running in
            got.append("running \(running)")
            answered.fulfill()
        }
        wait(for: [answered], timeout: 30)
        XCTAssertEqual(got.values, ["running true"])
    }
}
