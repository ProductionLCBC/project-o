import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 10 §11 — "Each change is an edit of a machine object or the machine
/// settings (C1), sent when the control commits, and applies at once (S12)":
/// the time zone and format, the timer and popup counts (Spec 5 §2 as
/// corrected 2026-11-28, "lowering one drops the slots above it"), OSC's
/// targets and in-port, and the `engine` topic's `tick`, `restart` and
/// `oscAt` (Spec 10 §3 as corrected).
final class MachineSettingsEngineTests: XCTestCase {
    typealias E = EngineFixtures

    var engine: HeadlessEngine!
    var control: ControlLoop { engine.control }

    override func setUpWithError() throws {
        var machine = try E.spikeMachine()
        machine.settings.libraryMode = .writable
        engine = try HeadlessEngine(library: E.library(), machine: machine, media: E.media)
        engine.tick()
    }

    override func tearDown() {
        engine = nil
    }

    func apply(_ texts: String..., file: StaticString = #filePath, line: UInt = #line) {
        for text in texts {
            if let rejection = engine.send(text, source: .ui) { XCTFail("\(text) → \(rejection.reason): \(rejection.message)", file: file, line: line) }
            let before = engine.rejections.count
            engine.tick()
            if engine.rejections.count > before, let last = engine.rejections.last {
                XCTFail("\(text) → \(last.reason): \(last.message)", file: file, line: line)
            }
        }
    }

    /// Spec 6 §5 — `[Time]` "The wall clock, in the machine's time zone", in "The machine's `timeFormat`": an edit of
    /// either reads from the next wall-clock reading, and the log's stamps follow the zone.
    func test_theTimeZoneAndFormatChangeAtOnce() {
        let before = control.variables.reading().hour
        apply("edit machine timeZone \"Europe/London\"")
        XCTAssertEqual(control.variables.timeZone.identifier, "Europe/London")
        let after = control.variables.reading().hour
        // The hours between the zones at the harness's fixed wall clock, whichever side of a summer-time change it is.
        let now = control.variables.now()
        let london = TimeZone(identifier: "Europe/London")?.secondsFromGMT(for: now) ?? 0
        let newYork = TimeZone(identifier: "America/New_York")?.secondsFromGMT(for: now) ?? 0
        XCTAssertEqual((after - before + 24) % 24, (london - newYork) / 3600, "New York to London")
        apply("edit machine timeFormat \"HH:mm\"")
        XCTAssertEqual(control.variables.timeFormat, "HH:mm")
        let offset = london == 0 ? "+00:00" : "+01:00"
        XCTAssertTrue(control.variables.timestamp().hasSuffix(offset), control.variables.timestamp())
    }

    /// Spec 5 §2 as corrected 2026-11-28 — "lowering one drops the slots above it, a running timer or a set popup
    /// with them, and raising one adds empty slots".
    func test_theTimerAndPopupCountsFollowTheSettings() {
        apply("timer 3 set 5:00", "timer 3 start", "popup 3 set \"Parking lot B\"", "popup 1 set \"Welcome\"")
        XCTAssertEqual(control.timers.count, 4)
        apply("edit machine timers 2", "edit machine popups 2")
        XCTAssertEqual(control.timers.count, 2)
        XCTAssertEqual(control.variables.timerSlots, 2)
        XCTAssertEqual(control.variables.popupSlots, 2)
        XCTAssertEqual(control.model.state.popups, [1: "Welcome"])
        apply("edit machine timers 6")
        XCTAssertEqual(control.timers.count, 6)
        XCTAssertEqual(control.timers.slots[5], .unset, "a new slot is empty")
    }

    /// Spec 1 §3 as corrected 2026-11-29 — "the label only names it in the app": labeling a slot leaves a running
    /// timer and a set popup as they are, and a slot added at the end is a slot like any other.
    func test_aSlotsLabelLeavesItRunning() {
        apply("timer 1 set 5:00", "timer 1 start", "popup 1 set \"Welcome\"")
        let running = control.timers.slots[0]
        apply("edit machine timers.0.label \"Walk-in\"", "edit machine popups.0.label \"Lobby\"")
        XCTAssertEqual(control.timers.slots[0], running, "the timer runs on")
        XCTAssertEqual(control.model.state.popups, [1: "Welcome"])
        XCTAssertEqual(control.appliedSettings.timerSlots.first?.label, "Walk-in")
        apply("edit machine insert timers 4 {\"label\": \"Offering\"}")
        XCTAssertEqual(control.timers.count, 5)
        XCTAssertEqual(control.variables.timerSlots, 5)
    }

    /// Spec 10 §3 as corrected 2026-11-28 — the `engine` topic carries "the tick the engine runs at, `tick` as
    /// `{num, den}`; `restart`, true while a saved output edit waits for the next start ...; and `oscAt`".
    func test_theEngineTopicSaysTheTickAndARestartWaiting() throws {
        func standing() -> JSONValue? { engine.engine.publisher.current("engine") }
        engine.tick()
        XCTAssertEqual(standing()?["tick"], .object(["num": .number(60), "den": .number(1)]))
        XCTAssertEqual(standing()?["restart"], .bool(false))
        XCTAssertEqual(standing()?["oscAt"], .null)
        apply("edit output 2 delete", "edit output 1 format.rate {\"den\": 1001, \"num\": 60000}")
        engine.tick()
        XCTAssertEqual(standing()?["restart"], .bool(true))
        XCTAssertEqual(standing()?["tick"], .object(["num": .number(60), "den": .number(1)]), "the tick is fixed for the run")
        _ = engine.send("channel 1 clear", source: .osc)
        engine.tick()
        XCTAssertNotEqual(standing()?["oscAt"], .null, "OSC arrived")
    }

    /// Spec 10 §11 — "Changing the OSC in port or out targets" applies at once: the feedback goes to the new
    /// targets, and a new in-port is bound in the old one's place.
    func test_oscTakesItsNewTargetsAndPort() throws {
        let sent = SentPeers()
        let server = OSCServer(port: 0, targets: [OSCTarget(host: "192.0.2.20", port: 9000)], mediaIDs: [],
                               log: EngineLog(category: "test-osc")) { _ in }
        server.transmit = { _, peer in sent.add(peer) }
        try server.start()
        defer { server.stop() }
        server.feedback([OSCMessage("/o/channel/1/state", [.int32(1)])])
        XCTAssertEqual(sent.peers, [OSCPeer(host: "192.0.2.20", port: 9000)])
        let old = server.boundPort
        try server.rebind(port: 0, targets: [OSCTarget(host: "192.0.2.21", port: 9001)])
        XCTAssertEqual(server.boundPort, old, "the same port asked for: nothing to bind again")
        server.feedback([OSCMessage("/o/channel/1/state", [.int32(2)])])
        XCTAssertEqual(sent.peers.last, OSCPeer(host: "192.0.2.21", port: 9001))
        // A port of its own: bound again, and still listening.
        let probe = OSCServer(port: 0, targets: [], mediaIDs: [], log: EngineLog(category: "test-osc")) { _ in }
        try probe.start()
        let free = probe.boundPort
        probe.stop()
        try server.rebind(port: free, targets: [])
        XCTAssertEqual(server.boundPort, free)
        XCTAssertEqual(server.requestedPort, free)
    }
}

private final class SentPeers: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [OSCPeer] = []
    func add(_ peer: OSCPeer) -> Int32 {
        lock.withLock { list.append(peer) }
        return 0
    }
    var peers: [OSCPeer] { lock.withLock { list } }
}
