import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 10 §3, "Topics" — `channels`: "One event per channel ... On every
/// change, and once a second while timed media plays"; `outputs`, `audio`,
/// `popups`: "On change"; `engine`: "On subscribe and on change; remote
/// activity at most ten times a second"; `commands` as Spec 2 §9 has it.
/// Spec 10 §18, Area 19 — "Each topic's event fires once per change ...
/// timed media sends its position once a second; `remote` is coalesced to
/// ten a second under a caption feed".
final class ApiTopicTests: XCTestCase {
    func subscribed(_ api: ApiFixture, to topics: [String]) -> ApiTestClient {
        let client = api.local()
        client.send("subscribe", ["topics": .array(topics.map(JSONValue.string))])
        api.tick()
        _ = client.next()
        return client
    }

    // MARK: - channels

    func test_aWriteSendsOneChannelsEventWithItsContentAndItsTransitionOnce() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["channels"])
        try api.engine.send("channel 2 write text \"Great is Thy faithfulness,\\nO God my Father\"", source: .ui).map { throw $0 }
        api.tick()
        let events = client.next().events("channels")
        XCTAssertEqual(events.count, 1, "one event for the one change")
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event["channel"], .number(2))
        XCTAssertEqual(event["state"], .string("held"), "as /o/channel/N/state reports it")
        XCTAssertEqual(event["lock"], .bool(false))
        let content = try XCTUnwrap(event["content"]?.objectValue)
        XCTAssertEqual(content["kind"], .string("text"))
        XCTAssertEqual(content["label"], .string("Great is Thy faithfulness,"), "its first line")
        XCTAssertEqual(content["fields"]?.objectValue?["body"], .string("Great is Thy faithfulness,\nO God my Father"))
        XCTAssertNotNil(event["provenance"]?.objectValue?["kind"])
        let attributes = try XCTUnwrap(event["attributes"]?.objectValue)
        XCTAssertEqual(Set(attributes.keys), ["grade", "transition", "audioTransition", "gain", "chase"])
        XCTAssertEqual(attributes["gain"]?.objectValue?["origin"], .string("default"), "each with its origin")
        XCTAssertNil(attributes["gain"]?.objectValue?["shadow"])
        XCTAssertNotNil(event["transition"]?.objectValue?["ms"], "a transition that starts, once")
        XCTAssertNotNil(event["transition"]?.objectValue?["audioMs"])
        XCTAssertNotNil(event["transition"]?.objectValue?["audioOffsetMs"])
        XCTAssertEqual(event["seq"]?.intValue, api.entries.last?.seq)

        api.tick(5)
        XCTAssertEqual(client.next().events("channels").count, 0, "nothing changed, nothing is sent")

        try api.engine.send("channel 2 clear", source: .ui).map { throw $0 }
        api.tick()
        let cleared = try XCTUnwrap(client.next().events("channels").first)
        XCTAssertEqual(cleared["content"], .null, "an empty channel has content null")
        XCTAssertEqual(cleared["state"], .string("empty"))
    }

    /// Spec 10 §3 as corrected 2026-11-25 — "for content a box draws, as text is, the picture's duration is that of the
    /// longest box transition the change started": the strip's bar runs as long as the text dissolves on air.
    func test_aTextChangesTransitionIsAsLongAsItsBoxesDissolve() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["channels"])
        try api.engine.send("channel 2 write text \"One\"", source: .ui).map { throw $0 }
        api.tick()
        let first = try XCTUnwrap(client.next().events("channels").first)
        XCTAssertEqual(first["transition"]?.objectValue?["ms"], .number(0), "channel 2's default cuts, and Preset 1's boxes take it")
        try api.engine.send("channel 2 write text \"Two\" transition 2 0.5 once", source: .ui).map { throw $0 }
        api.tick()
        let second = try XCTUnwrap(client.next().events("channels").first)
        XCTAssertEqual(second["transition"]?.objectValue?["ms"], .number(500), "the cue's dissolve, which the boxes now run")
    }

    func test_timedMediaSendsItsPositionOnceASecondWhileItPlays() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["channels"])
        try api.engine.send("channel 1 write media \(EngineFixtures.dawn)", source: .ui).map { throw $0 }
        api.tick()
        let first = try XCTUnwrap(client.next().events("channels").first)
        let content = try XCTUnwrap(first["content"]?.objectValue)
        XCTAssertEqual(content["kind"], .string("media"))
        XCTAssertEqual(content["ref"], .string(EngineFixtures.dawn))
        XCTAssertEqual(content["missing"], .bool(false))
        XCTAssertEqual(content["hasPicture"], .bool(true))
        XCTAssertNotNil(content["hasAudio"]?.boolValue)
        XCTAssertNotNil(content["loop"]?.boolValue)
        XCTAssertNotNil(content["endBehavior"]?.stringValue)
        let duration = try XCTUnwrap(content["durationMs"]?.intValue)
        XCTAssertGreaterThan(duration, 0, "within its in and out points")
        XCTAssertEqual(first["state"], .string("playing"))

        // Three seconds of ticks: an event as each second of its position turns over, and none between.
        var positions: [Int] = []
        for _ in 0..<180 {
            api.tick()
            for event in client.next(wait: 1).events("channels") where event["channel"] == .number(1) {
                positions.append(event["content"]?.objectValue?["positionMs"]?.intValue ?? -1)
            }
        }
        XCTAssertEqual(positions.count, 3, "once a second: \(positions)")
        for (index, position) in positions.enumerated() {
            XCTAssertEqual(Double(position % duration), Double(((index + 1) * 1000) % duration), accuracy: 60, "position \(index + 1): \(positions)")
        }

        // Paused, it stands where it is and says so once.
        try api.engine.send("channel 1 pause", source: .ui).map { throw $0 }
        api.tick()
        XCTAssertEqual(client.next().events("channels").first?["state"], .string("paused"))
        api.tick(120)
        XCTAssertEqual(client.next().events("channels").count, 0)
    }

    // MARK: - outputs, audio, popups

    func test_outputsStacksAudioAndPopupsEachSendOneEventPerChange() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["outputs", "audio", "popups"])

        try api.engine.send("output 1 stack 2", source: .ui).map { throw $0 }
        api.tick()
        var events = client.next().events()
        XCTAssertEqual(events.shape, ["event:outputs"])
        XCTAssertEqual(events.first?["output"], .number(1))
        XCTAssertEqual(events.first?["stack"], .number(2), "its live stack")
        XCTAssertEqual(events.first?["state"], .string("presenting"))
        XCTAssertEqual(events.first?["reference"], .null, "a display has no reference")

        try api.engine.send("stack 2 blackout on", source: .ui).map { throw $0 }
        api.tick()
        events = client.next().events()
        XCTAssertEqual(events.shape, ["event:outputs"])
        XCTAssertNil(events.first?["output"], "a stack's event")
        XCTAssertEqual(events.first?["stack"], .number(2))
        XCTAssertEqual(events.first?["blackout"], .bool(true))
        XCTAssertEqual(events.first?["muted"], .array([]))

        try api.engine.send("audio 1 mute on", source: .ui).map { throw $0 }
        api.tick()
        events = client.next().events()
        XCTAssertEqual(events.shape, ["event:audio"])
        XCTAssertEqual(events.first?["audioOutput"], .number(1))
        XCTAssertEqual(events.first?["muted"], .bool(true))
        XCTAssertNotNil(events.first?["state"]?.stringValue)

        try api.engine.send("popup 2 set \"Nursery: 214\" clearafter 2", source: .ui).map { throw $0 }
        api.tick()
        events = client.next().events()
        XCTAssertEqual(events.shape, ["event:popups"])
        XCTAssertEqual(events.first?["popup"], .number(2))
        XCTAssertEqual(events.first?["text"], .string("Nursery: 214"))
        let left = try XCTUnwrap(events.first?["clearInMs"]?.intValue)
        XCTAssertEqual(Double(left), 2000, accuracy: 40, "the milliseconds left on its clear-after")

        // It counts down in the engine, not on the wire: one more event, when it clears.
        api.tick(60)
        XCTAssertEqual(client.next().events().count, 0)
        api.tick(70)
        events = client.next().events()
        XCTAssertEqual(events.shape, ["event:popups"])
        XCTAssertEqual(events.first?["text"], .string(""))
        XCTAssertEqual(events.first?["clearInMs"], .null)
    }

    // MARK: - commands

    /// The lines logged after `seq`, as the topic sends them.
    func lines(after seq: Int, in api: ApiFixture) -> [JSONValue] {
        api.engine.control.commandLog.lines.filter { $0.seq > seq }.compactMap(CommandLog.event)
    }

    /// Spec 2 §9 as corrected 2026-12-08 (Area 28) — "The `commands` topic
    /// sends each line of the command log once, as it is written to the
    /// day's file (Spec 9 §2), with its own `seq` and `ts` ... A build's lines
    /// go first among its events"; the fire record's `by` names the line that
    /// fired the cue.
    func test_theCommandsTopicSendsEachLineOnceAsWritten() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["channels", "commands", "live"])
        let before = api.engine.control.commandLog.lastSeq
        try api.engine.send("playlist \"Sunday\"", source: .osc).map { throw $0 }
        try api.engine.send("next", source: .osc).map { throw $0 }
        api.tick()
        let messages = client.next()
        let events = messages.events("commands")
        let written = lines(after: before, in: api)
        XCTAssertGreaterThan(written.count, 2)
        XCTAssertEqual(events.map(JSONValue.object), written, "every line the build logged, as written: its own seq and ts")
        XCTAssertEqual(Array(messages.events().prefix(events.count)), events, "the build's lines first among its events")
        XCTAssertEqual(events.first?["source"]?.objectValue?["kind"], .string("osc"))
        XCTAssertEqual(events.first?["result"], .string("ok"))
        let next = try XCTUnwrap(events.first { $0["text"] == .string("next") })
        let fired = try XCTUnwrap(events.first { $0["fire"] != nil })
        XCTAssertEqual(fired["fire"]?.objectValue?["by"], next["seq"], "the cue's first line names the line that fired it")
        XCTAssertEqual(fired["fire"]?.objectValue?["cue"], .number(1))

        api.tick()
        XCTAssertTrue(client.next().events("commands").isEmpty, "each line once")
    }

    /// Spec 2 §9 as corrected 2026-12-08 — "a typing run as its one line when
    /// the run closes (Spec 5 §5)", nothing for its keystrokes; "and every
    /// note", which goes with the next build's events.
    func test_aTypingRunIsItsOneLineWhenItClosesAndNotesGoToo() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["commands"])
        let app = api.local()
        for text in ["G", "Gr", "Gre"] {
            try api.send("edit list 42 title \"\(text)\"", from: app)
            api.tick()
        }
        XCTAssertTrue(client.next().events("commands").isEmpty, "nothing while the run is open")
        api.tick(60)
        let closed = client.next().events("commands")
        XCTAssertEqual(closed.count, 1, "the run's one line")
        XCTAssertEqual(closed.first?["text"], .string("edit list 42 title \"Gre\""))
        XCTAssertEqual(closed.first?["seq"]?.intValue, api.entries.last?.seq)

        let note = app.send("note", ["note": .object(["event": .string("browse"), "list": .number(42)]), "text": .string("Browsed Great Is Thy Faithfulness")])
        api.tick()
        let seq = try XCTUnwrap(app.answer(to: note)?["seq"])
        api.tick()
        let notes = client.next().events("commands").filter { $0["kind"] == .string("note") }
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?["seq"], seq)
        XCTAssertEqual(notes.first?["text"], .string("Browsed Great Is Thy Faithfulness"))
    }

    /// Spec 2 §8 and §9 as corrected 2026-12-08 — "It also sends each
    /// refusal, from any source, as it happens: ... with `result: "rejected"`
    /// and its `reason`, the `source` and `ts`, and the `seq` of the last line
    /// logged before it, without `group`, `kind` or `undo`; with `command` and
    /// `text` when it parsed, else `text` alone, what was sent (an OSC message
    /// as its address and arguments, an API command that didn't read as its
    /// JSON) ... A refusal is never written". Spec 10 §18 — "refusals from OSC
    /// (one that didn't parse among them), the API and the command bar, each
    /// once"; "A group refused whole is refused for each of its commands".
    func test_refusalsFromOSCTheAPIAndTheBarGoOnTheTopicAndAreNeverWritten() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["commands"])
        let control = api.engine.control
        let server = OSCServer(port: 0, targets: [], mediaIDs: [], log: api.engine.log) { group in control.enqueue(group) }
        server.transmit = { _, _ in 0 }
        server.refused = { command, text, rejection in control.refuse(CommandSource(kind: .osc), command: command, text: text, rejection) }
        let peer = OSCPeer(host: "192.0.2.7", port: 9000)
        let lan = api.lan()
        let app = api.local()
        _ = client.next()
        let before = control.commandLog.lastSeq

        server.handle(OSCMessage("/o/chanel/2/clear").encoded(), from: peer)
        server.handle(OSCMessage("/o/channel/9/clear").encoded(), from: peer)
        lan.send("command", ["command": .object(["channel": .number(1), "verb": .string("clear")])])
        lan.send("command", ["command": .object(["cmd": .string("channel.wobble"), "channel": .number(1)])])
        try api.send("channel 9 clear", from: app, source: "commandbar")
        app.send("commands", ["commands": .array([try api.command("channel 1 clear"), try api.command("channel 9 clear")])])
        api.tick()

        let events = client.next().events("commands")
        let refusals = events.filter { $0["result"] == .string("rejected") }
        XCTAssertEqual(refusals.count, 7, "\(refusals)")
        for refusal in refusals {
            XCTAssertEqual(refusal["seq"]?.intValue, before, "the last line logged before it")
            XCTAssertNil(refusal["group"])
            XCTAssertNil(refusal["kind"])
            XCTAssertNil(refusal["undo"])
            XCTAssertNotNil(refusal["ts"]?.stringValue)
        }
        let oscText = try XCTUnwrap(refusals.first { $0["text"] == .string("/o/chanel/2/clear") })
        XCTAssertEqual(oscText["source"], .object(["kind": .string("osc")]))
        XCTAssertNil(oscText["command"], "it didn't parse: what was sent, alone")
        XCTAssertTrue(oscText["reason"]?.stringValue?.hasPrefix("unknownTarget: ") == true, "\(oscText)")
        let oscParsed = try XCTUnwrap(refusals.first { $0["text"] == .string("channel 9 clear") && $0["source"]?.objectValue?["kind"] == .string("osc") })
        XCTAssertNotNil(oscParsed["command"], "it parsed: the command and its text")
        let lanRefusals = refusals.filter { $0["source"]?.objectValue?["kind"] == .string("api") }
        XCTAssertEqual(lanRefusals.count, 2)
        let unread = try XCTUnwrap(lanRefusals.first)
        XCTAssertEqual(unread["text"], .string("{ \"channel\": 1, \"verb\": \"clear\" }"), "an API command that didn't read, as its JSON")
        XCTAssertNil(unread["command"])
        XCTAssertTrue(unread["reason"]?.stringValue?.hasPrefix("malformed: ") == true)
        let unknown = try XCTUnwrap(lanRefusals.last)
        XCTAssertEqual(unknown["command"], .object(["cmd": .string("channel.wobble"), "channel": .number(1)]), "it reads, outside the vocabulary")
        XCTAssertEqual(unknown["text"], .string("{ \"channel\": 1, \"cmd\": \"channel.wobble\" }"), "no canonical text: its JSON")
        XCTAssertTrue(unknown["reason"]?.stringValue?.hasPrefix("unknownCommand: ") == true)
        let bar = refusals.filter { $0["source"]?.objectValue?["kind"] == .string("commandbar") }
        XCTAssertEqual(bar.map { $0["text"] }, [.string("channel 9 clear")])
        let group = refusals.filter { $0["source"]?.objectValue?["kind"] == .string("ui") }
        XCTAssertEqual(group.map { $0["text"] }, [.string("channel 1 clear"), .string("channel 9 clear")], "a group refused for each of its commands")
        XCTAssertEqual(Set(group.compactMap { $0["reason"]?.stringValue }).count, 1, "each with the group's reason")

        XCTAssertEqual(control.commandLog.lastSeq, before, "no refusal is written")
        XCTAssertFalse(control.commandLog.lines.contains { $0.entry?.result.name == "rejected" })
        api.engine.settleLogs()
        XCTAssertFalse(api.disk.commandLog().contains { $0.entry?.result.name == "rejected" }, "nor in the day's file")
    }

    // MARK: - engine

    func test_theEngineTopicIsSentOnSubscribeAndOnChange() throws {
        let api = try ApiFixture()
        let client = api.local()
        client.send("subscribe", ["topics": .array([.string("engine")])])
        api.tick()
        let first = client.next().events("engine")
        XCTAssertEqual(first.count, 1, "on subscribe")
        let event = try XCTUnwrap(first.first)
        XCTAssertEqual(event["run"], .string(api.engine.engine.run.uuidString.lowercased()))
        XCTAssertEqual(event["lock"], .bool(false))
        XCTAssertEqual(event["passcode"], .bool(false))
        XCTAssertEqual(event["lan"]?.objectValue?["state"], .string("closed"), "no token has been read")
        XCTAssertEqual(event["lan"]?.objectValue?["clients"], .number(0))
        XCTAssertEqual(event["lastState"], .null, "the setting is off and this is no relaunch: nothing to say")
        XCTAssertEqual(event["badges"], .array([]))

        api.tick(10)
        XCTAssertEqual(client.next().events("engine").count, 0)

        api.hub.lan.state = .waiting
        api.tick()
        let changed = client.next().events("engine")
        XCTAssertEqual(changed.count, 1, "on change")
        XCTAssertEqual(changed.first?["lan"]?.objectValue?["state"], .string("waiting"))
    }

    /// Spec 10 §3 as corrected 2026-11-30 — "`errors` ...: the engine logged errors in the last five minutes, with
    /// `count` and `recent`, the newest twenty, each with `at` and `text`, the line as the engine logged it". Warnings
    /// are not errors; a line older than five minutes has gone.
    func test_theErrorsBadgeListsTheErrorsOfTheLastFiveMinutesNewestFirst() throws {
        let api = try ApiFixture()
        let client = api.local()
        client.send("subscribe", ["topics": .array([.string("engine")])])
        api.tick()
        XCTAssertEqual(client.next().events("engine").first?["badges"], .array([]))

        let log = api.engine.log
        let now = HeadlessEngine.fixedWallClock()
        log.setClock { now.addingTimeInterval(-301) }
        log.error("an error six seconds over five minutes ago")
        log.setClock { now.addingTimeInterval(-299) }
        log.error("the first error")
        log.setClock { now }
        log.warning("a warning")
        log.severe("the second error")
        api.tick()
        let event = try XCTUnwrap(client.next().events("engine").last, "on change")
        let badges = try XCTUnwrap(event["badges"]?.arrayValue)
        XCTAssertEqual(badges.count, 1)
        let badge = try XCTUnwrap(badges.first?.objectValue)
        XCTAssertEqual(badge["kind"], .string("errors"))
        XCTAssertEqual(badge["count"], .number(2))
        let iso = ISO8601DateFormatter()
        XCTAssertEqual(badge["recent"], .array([
            .object(["at": .string(iso.string(from: now)), "text": .string("the second error")]),
            .object(["at": .string(iso.string(from: now.addingTimeInterval(-299))), "text": .string("the first error")]),
        ]), "newest first, as the engine logged them")

        api.tick(5)
        XCTAssertEqual(client.next().events("engine").count, 0, "no change, no event")

        for n in 1...25 { log.error("error \(n)") }
        api.tick()
        let many = try XCTUnwrap(client.next().events("engine").last?["badges"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(many["count"], .number(27))
        let texts = many["recent"]?.arrayValue?.compactMap { $0.objectValue?["text"]?.stringValue }
        XCTAssertEqual(texts, (6...25).reversed().map { "error \($0)" }, "the newest twenty")
    }

    /// Spec 9 §4 and Spec 10 §3 — "the last state this run, put back with
    /// what didn't come back, or skipped with Spec 9 §2's reason".
    func test_theEngineTopicCarriesWhatBecameOfTheLastState() throws {
        let api = try ApiFixture(configure: { $0.settings.restoreLastState = true })
        // The fixture's last.json is days older than the tests' clock: skipped, as old.
        let client = api.local()
        client.send("subscribe", ["topics": .array([.string("engine")])])
        api.tick()
        let lastState = try XCTUnwrap(client.next().events("engine").first?["lastState"]?.objectValue)
        XCTAssertEqual(lastState["restored"], .bool(false))
        XCTAssertEqual(lastState["reason"], .string("old"))
    }

    func test_remoteActivityIsCoalescedToTenASecond() throws {
        let api = try ApiFixture()
        let client = subscribed(api, to: ["engine"])
        // A caption feed over OSC: a popup line on every tick for a second, and one command from the app.
        try api.send("stack 1 blackout toggle", from: client)
        for index in 0..<60 {
            try api.engine.send("popup 1 set \"caption \(index)\"", source: .osc).map { throw $0 }
            api.tick()
        }
        let remote = client.next(wait: 2).events("engine").filter { $0["remote"] != nil }
        XCTAssertGreaterThanOrEqual(remote.count, 9)
        XCTAssertLessThanOrEqual(remote.count, 10, "at most ten times a second")
        for event in remote {
            XCTAssertEqual(event["remote"], .array([.string("osc")]), "the sources from outside the app, and not the app's own")
        }

        // What arrived since the last event goes out once, a tenth of a second on; then it is quiet.
        api.tick(30)
        XCTAssertLessThanOrEqual(client.next().events("engine").filter { $0["remote"] != nil }.count, 1)
        api.tick(30)
        XCTAssertEqual(client.next().events("engine").filter { $0["remote"] != nil }.count, 0, "quiet again")
    }

    // MARK: - metrics

    /// Spec 4 §13 — "a live summary the API exposes under the `metrics`
    /// topic"; Spec 10 §3 — "`MetricsSnapshot` ... Once a second".
    func test_theMetricsTopicSendsTheLiveSummaryOnceASecondWhileSomeoneListens() throws {
        let api = try ApiFixture()
        let asked = LockedList()
        api.engine.engine.metricsSource = {
            asked.append("asked")
            return MetricsSnapshot(tickNanoseconds: 16_666_667)
        }
        api.tick(120)
        XCTAssertEqual(asked.values.count, 0, "nobody listens, so nothing is worked out")

        let client = subscribed(api, to: ["metrics"])
        var events: [[String: JSONValue]] = []
        for _ in 0..<180 {
            api.tick()
            events += client.next(wait: 1).events("metrics")
        }
        XCTAssertEqual(events.count, 3, "once a second")
        XCTAssertEqual(events.first?["tickNanoseconds"], .number(16_666_667), "the summary's own fields")
        XCTAssertNotNil(events.first?["seq"]?.intValue)
    }

    // MARK: - what was already published, now on the wire

    func test_theEarlierAreasTopicsReachASubscriber() throws {
        let api = try ApiFixture()
        let client = api.local()
        client.send("subscribe", ["topics": .array(["library", "live", "timers", "history", "saving"].map(JSONValue.string))])
        api.tick()
        let current = client.next().events()
        XCTAssertEqual(Set(current.shape), ["event:history", "event:saving"], "the topics that keep a current value send it on subscribe (Spec 9 §5, §7)")

        try api.engine.send("playlist \"Sunday\"", source: .ui).map { throw $0 }
        try api.engine.send("next", source: .ui).map { throw $0 }
        try api.engine.send("timer 1 set 5:00", source: .ui).map { throw $0 }
        try api.engine.send("edit playlist create \"Easter\"", source: .ui).map { throw $0 }
        api.tick()
        let events = client.next().events()
        XCTAssertTrue(events.shape.contains("event:live"))
        XCTAssertTrue(events.shape.contains("event:timers"))
        XCTAssertTrue(events.shape.contains("event:library"))
        XCTAssertTrue(events.shape.contains("event:history"))
        let live = try XCTUnwrap(events.events("live").last)
        XCTAssertEqual(live["playlistTitle"], .string("Sunday"), "with the titles Spec 10 §3 adds")
        XCTAssertEqual(live["listTitle"], .string("Great Is Thy Faithfulness"))
        XCTAssertNotNil(live["label"]?.stringValue)
        XCTAssertEqual(events.events("history").last?["undo"]?.objectValue?["source"]?.objectValue?["kind"], .string("ui"), "each group's source too")
    }
}
