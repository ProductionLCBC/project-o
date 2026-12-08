import Foundation
import XCTest
import OCore
@testable import OApp

/// The `commands` topic's lines as a test writes them: Spec 2 §9's fields, at times counted from 9:00 a.m. on
/// 2026-12-08, five hours behind UTC.
enum LogEvents {
    static func ts(_ ms: Int) -> String {
        String(format: "2026-12-08T%02d:%02d:%02d.%03d-05:00", 9 + ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    /// One executed command's line. `macro` makes it `macro N`; `inMacro` puts it inside macro N (`source.macro`).
    static func line(_ seq: Int, _ text: String, source: String = "key", at ms: Int = 0, group: String? = nil, result: String = "ok",
                     fire: (by: Int, cue: Int, label: String?)? = nil, macro: Int? = nil, inMacro: Int? = nil) -> [String: JSONValue] {
        var from: [String: JSONValue] = ["kind": .string(source)]
        if let inMacro { from["macro"] = .number(Double(inMacro)) }
        var command: [String: JSONValue] = ["cmd": .string(String(text.split(separator: " ").first ?? ""))]
        if let macro { command = ["cmd": .string("macro.run"), "macro": .number(Double(macro))] }
        var fields: [String: JSONValue] = ["type": .string("event"), "topic": .string("commands"), "seq": .number(Double(seq)),
                                           "ts": .string(ts(ms)), "source": .object(from), "text": .string(text), "result": .string(result),
                                           "kind": .string("runtime"), "undo": .string("runtime"), "command": .object(command),
                                           "group": .string(group ?? "g-\(seq)")]
        if let fire {
            var record: [String: JSONValue] = ["by": .number(Double(fire.by)), "cue": .number(Double(fire.cue)), "listTitle": .string("Doxology")]
            if let label = fire.label { record["label"] = .string(label) }
            fields["fire"] = .object(record)
        }
        return fields
    }

    /// A refusal: "the `seq` of the last line logged before it, without `group`, `kind` or `undo`".
    static func refusal(after seq: Int, _ text: String, source: String = "osc", at ms: Int = 0, reason: String) -> [String: JSONValue] {
        ["type": .string("event"), "topic": .string("commands"), "seq": .number(Double(seq)), "ts": .string(ts(ms)),
         "source": .object(["kind": .string(source)]), "text": .string(text), "result": .string("rejected"), "reason": .string(reason)]
    }

    static func note(_ seq: Int, _ text: String, source: String = "ui", at ms: Int = 0, event: String = "browse") -> [String: JSONValue] {
        ["type": .string("event"), "topic": .string("commands"), "seq": .number(Double(seq)), "ts": .string(ts(ms)), "kind": .string("note"),
         "source": .object(["kind": .string(source)]), "text": .string(text), "note": .object(["event": .string(event)])]
    }

    /// The `commands` answer: `{"run": "51e2…", "lines": [ … ]}`.
    static func answer(run: String = "51e2", _ lines: [[String: JSONValue]]) -> [String: JSONValue] {
        ["run": .string(run), "lines": .array(lines.map { line in
            var bare = line
            bare["type"] = nil
            bare["topic"] = nil
            return .object(bare)
        })]
    }

    /// A key's `next` firing cue 3, "Verse 1", whose group writes two channels and runs macro 4, which sets a timer and
    /// clears a popup: Spec 2 §9's "a cue fired by `next` ... is logged as the navigation line, then the cue's commands
    /// as their own cue group", and "with the cue's source and the macro's number when a cue ran the macro".
    static func verse(from seq: Int, at ms: Int) -> [[String: JSONValue]] {
        let group = "g-cue\(seq)"
        return [line(seq, "next", source: "key", at: ms),
                line(seq + 1, "channel 1 write media sha256:" + String(repeating: "9f2c4e1a7b3d", count: 5) + "abcd loop", source: "cue", at: ms,
                     group: group, fire: (by: seq, cue: 3, label: "Verse 1")),
                line(seq + 2, "channel 2 clear", source: "cue", at: ms, group: group, result: "noop"),
                line(seq + 3, "macro 4", source: "cue", at: ms, group: group, macro: 4),
                line(seq + 4, "timer 2 set 10:00", source: "cue", at: ms, group: group, inMacro: 4),
                line(seq + 5, "popup 1 clear", source: "cue", at: ms, group: group, inMacro: 4)]
    }
}

/// Spec 10 §9 as corrected 2026-12-08 (Area 28) — "What the app keeps", "Under what ran it", "A burst" and "The filter
/// and the search", and §3's merge of the `commands` answer with the topic's events; §18's "**The app**: lines made
/// from recorded events; the answer merged with events from before, during and after it, a refusal before it, a
/// reconnect to the same run and a new run's mark, no line lost or shown twice; the indenting, a cue's lines under the
/// line that fired it and a macro's under its line, nested; the fold and what breaks it; the filter, Notes and the
/// lines shown dim; the search; 500 lines kept".
@MainActor
final class CommandLogModelTests: XCTestCase {
    private typealias E = LogEvents

    /// A model connected to run 51e2 with its answer in, taking `events` as the topic sends them.
    private func kept(_ events: [[String: JSONValue]] = []) -> CommandLogModel {
        var model = CommandLogModel()
        model.connected(run: "51e2")
        model.answered(E.answer([]))
        for event in events { model.received(event) }
        return model
    }

    private func texts(_ rows: [CommandLogModel.Row]) -> [String] {
        rows.map { $0.entry.isMark ? "— mark —" : String(repeating: "  ", count: $0.depth) + $0.entry.line.text }
    }

    private func everything(_ model: CommandLogModel, notes: Bool = true) -> [CommandLogModel.Row] {
        model.rows(filter: CommandLogFilter(notes: notes))
    }

    // MARK: - Lines from recorded events

    /// "each line of its command log as the `commands` topic sends it ... and each refusal".
    func test_linesAreReadFromTheRecordedEvents() throws {
        let fire = try XCTUnwrap(CommandLogLine(try RecordedAPI.event("commands.fire")))
        XCTAssertEqual(fire.kind, .command)
        XCTAssertEqual(fire.source, "cue")
        XCTAssertEqual(fire.cmd, "channel.write")
        XCTAssertEqual(fire.result, "ok")
        XCTAssertEqual(fire.fire, CommandLogLine.Fire(by: 0, cue: 1, label: "Verse 1"))
        XCTAssertTrue(fire.text.hasPrefix("channel 1 write media sha256:55c84469c37e"))

        let navigation = try XCTUnwrap(CommandLogLine(try RecordedAPI.event("commands.navigation")))
        XCTAssertEqual(navigation.kind, .command)
        XCTAssertEqual(navigation.source, "ui")
        XCTAssertEqual(navigation.text, "item 2 cue 1")
        XCTAssertNil(navigation.fire)

        let note = try XCTUnwrap(CommandLogLine(try RecordedAPI.event("commands.note")))
        XCTAssertEqual(note.kind, .note)
        XCTAssertEqual(note.noteEvent, "browse")
        XCTAssertEqual(note.text, "Browsed Great Is Thy Faithfulness")
        XCTAssertNil(note.result)

        let refused = try XCTUnwrap(CommandLogLine(try RecordedAPI.event("commands.refused")))
        XCTAssertEqual(refused.kind, .refusal)
        XCTAssertEqual(refused.text, "channel 9 clear")
        XCTAssertEqual(refused.reason, "noSuchTarget: command 1 of 1 (channel 9 clear): channel 9 does not exist")

        // Spec 10 §3 — an event is never trusted: one without its `seq`, `ts` or source is no line.
        var broken = try RecordedAPI.event("commands.navigation")
        broken["seq"] = nil
        XCTAssertNil(CommandLogLine(broken))
        XCTAssertNil(CommandLogLine(["seq": .number(3), "ts": .string(E.ts(0))]))
    }

    // MARK: - Under what ran it

    /// "A fired cue's lines sit under the line that fired it, found by its fire record's `by` ... A macro's lines sit
    /// under the line that ran it ... So a `next` from a key shows its cue's commands under it, and those of a macro
    /// the cue ran under the cue's `macro` line."
    func test_aCuesLinesSitUnderTheLineThatFiredItAndAMacrosUnderItsLine() {
        let model = kept(E.verse(from: 1, at: 0))
        let rows = everything(model)
        XCTAssertEqual(rows.map(\.depth), [0, 1, 1, 1, 2, 2])
        XCTAssertEqual(rows.first?.entry.line.text, "next")
        XCTAssertEqual(rows.first?.entry.fired, CommandLogLine.Fire(by: 1, cue: 3, label: "Verse 1"), "the line names the cue it fired")
        XCTAssertNil(rows[1].entry.fired, "the cue's own line names nothing")
        XCTAssertEqual(rows[3].entry.line.macroNumber, 4)
        XCTAssertEqual(model.count, 6)
    }

    /// Spec 2 §9 — "A cue fired inside a cue or a macro logs its group after its caller's lines, so `by`, not the order
    /// of lines, says what fired it".
    func test_aCueFiredInsideAMacroSitsUnderTheLineThatFiredItNotTheLastLine() {
        let model = kept([
            E.line(10, "macro 12", source: "key", at: 0, group: "g-m", macro: 12),
            E.line(11, "cue 5", source: "macro", at: 0, group: "g-m", inMacro: 12),
            E.line(12, "channel 3 clear", source: "macro", at: 0, group: "g-m", inMacro: 12),
            E.line(13, "channel 2 write text \"Amen\"", source: "cue", at: 0, group: "g-c", fire: (by: 11, cue: 5, label: "Amen")),
            E.line(14, "channel 4 clear", source: "cue", at: 0, group: "g-c"),
        ])
        XCTAssertEqual(texts(everything(model)), ["macro 12", "  cue 5", "    channel 2 write text \"Amen\"", "    channel 4 clear", "  channel 3 clear"])
        XCTAssertEqual(everything(model)[1].entry.fired?.label, "Amen")
    }

    /// A trigger's `next`, and a click's group: the line that fired the cue is whatever `by` names.
    func test_aTriggersNextAndAClickNameTheCuesTheyFired() {
        let model = kept([
            E.line(1, "next", source: "scheduler", at: 0, fire: nil),
            E.line(2, "channel 1 clear", source: "cue", at: 0, group: "g-a", fire: (by: 1, cue: 2, label: nil)),
            E.line(3, "item 1 cue 4", source: "ui", at: 5000),
            E.line(4, "channel 2 clear", source: "cue", at: 5000, group: "g-b", fire: (by: 3, cue: 4, label: "Chorus")),
        ])
        let rows = everything(model)
        XCTAssertEqual(rows.map(\.depth), [0, 1, 0, 1])
        XCTAssertEqual(rows[0].entry.fired?.cue, 2)
        XCTAssertEqual(rows[2].entry.fired?.label, "Chorus")
    }

    // MARK: - A burst

    /// "So a fader's thirty commands a second are one line that counts (G-149)." "The folded line shows the newest
    /// command, time and result, then the count, "×84"; its tooltip gives the first and last times."
    func test_aFadersBurstIsOneLineThatCounts() {
        let model = kept((0..<41).map { E.line(100 + $0, "channel 1 gain \(-40 + $0)", source: "osc", at: 10_000 + $0 * 35) })
        let rows = everything(model)
        XCTAssertEqual(rows.count, 1)
        let fold = rows[0].entry
        XCTAssertEqual(fold.count, 41)
        XCTAssertEqual(fold.line.text, "channel 1 gain 0")
        XCTAssertEqual(fold.line.ts, E.ts(10_000 + 40 * 35))
        XCTAssertEqual(fold.firstTs, E.ts(10_000))
        XCTAssertEqual(model.count, 1, "a fold counts as one")
    }

    /// "A line folds into the one shown before it when both sit under no other line, have no lines under them, and
    /// have the same source, the same command but for its values ..., and the same result, a refusal the same reason,
    /// and it came within a second of it."
    func test_whatBreaksAFold() {
        func folds(_ first: [String: JSONValue], _ second: [String: JSONValue]) -> Bool {
            everything(kept([first, second])).count == 1
        }
        XCTAssertTrue(folds(E.line(1, "channel 1 gain -3", source: "osc", at: 0), E.line(2, "channel 1 gain -2", source: "osc", at: 1000)),
                      "within a second, the values aside")
        XCTAssertFalse(folds(E.line(1, "channel 1 gain -3", source: "osc", at: 0), E.line(2, "channel 1 gain -2", source: "osc", at: 1001)),
                       "more than a second")
        XCTAssertFalse(folds(E.line(1, "channel 1 gain -3", source: "osc"), E.line(2, "channel 1 gain -2", source: "api")), "another source")
        XCTAssertFalse(folds(E.line(1, "channel 1 gain -3", source: "osc"), E.line(2, "channel 2 gain -2", source: "osc")), "another target")
        XCTAssertFalse(folds(E.line(1, "channel 1 gain -3", source: "osc"), E.line(2, "channel 1 grade 2", source: "osc")), "another verb")
        XCTAssertFalse(folds(E.line(1, "channel 1 gain -3", source: "osc"), E.line(2, "channel 1 gain -3", source: "osc", result: "noop")),
                       "another result")
        XCTAssertTrue(folds(E.line(1, "macro 12", source: "key", macro: 12), E.line(2, "macro 12", source: "key", macro: 12)), "macro N")
        XCTAssertFalse(folds(E.line(1, "macro 12", source: "key", macro: 12), E.line(2, "macro 13", source: "key", macro: 13)))
        XCTAssertTrue(folds(E.line(1, "stack all blackout on", source: "key"), E.line(2, "stack all blackout off", source: "key")))
        XCTAssertTrue(folds(E.refusal(after: 1, "/o/chanel/2/clear", reason: "badAddress: chanel is not a target"),
                            E.refusal(after: 1, "/o/chanel/2/clear 1", at: 400, reason: "badAddress: chanel is not a target")),
                      "a message that didn't parse, by its address")
        XCTAssertFalse(folds(E.refusal(after: 1, "channel 9 clear", reason: "noSuchTarget: channel 9 does not exist"),
                             E.refusal(after: 1, "channel 9 clear", reason: "onAir: the lock is on")), "a refusal, another reason")
        XCTAssertFalse(folds(E.note(1, "Browsed Doxology"), E.note(2, "Browsed Doxology")), "a note never folds")
        // A line with lines under it: a `next` that fired a cue.
        XCTAssertEqual(everything(kept(E.verse(from: 1, at: 0) + E.verse(from: 7, at: 300))).filter { $0.depth == 0 }.count, 2)
        // Lines under another never fold: a cue's two writes of one channel's gain.
        let cue = kept([E.line(1, "next", source: "key"),
                         E.line(2, "channel 1 gain -3", source: "cue", group: "g-c", fire: (by: 1, cue: 1, label: "A")),
                         E.line(3, "channel 1 gain -2", source: "cue", group: "g-c")])
        XCTAssertEqual(everything(cue).count, 3)
    }

    /// The fold's second reads a line's `ts` (Spec 2 §9) as the time words read it, its offset and milliseconds kept.
    func test_theFoldsClockReadsAStampAsTheTimeWordsDo() {
        for ts in ["2026-10-26T09:14:03.482-04:00", "2026-10-26T13:14:03.482Z", "2026-12-31T23:59:59.999+05:30", "2026-10-26T09:14:03-04:00"] {
            let date = LogClock.date(ts)
            XCTAssertNotNil(date, ts)
            XCTAssertEqual(LogClock.milliseconds(ts), date.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }, ts)
        }
        XCTAssertNil(LogClock.milliseconds("yesterday"))
    }

    /// A line folded as it came that turns out to have lines under it, a `next` whose cue's lines follow it, leaves
    /// the fold, which goes back to what it was.
    func test_aFoldedLineThatTurnsOutToHaveLinesUnderItStandsOnItsOwn() {
        let model = kept([E.line(1, "next", source: "key", at: 0, result: "noop"), E.line(2, "next", source: "key", at: 200, result: "noop"),
                           E.line(3, "next", source: "key", at: 400, result: "noop")]
                          + [E.line(4, "channel 1 clear", source: "cue", at: 400, group: "g-c", fire: (by: 3, cue: 9, label: "End"))])
        let rows = everything(model)
        XCTAssertEqual(texts(rows), ["next", "next", "  channel 1 clear"])
        XCTAssertEqual(rows[0].entry.count, 2)
        XCTAssertEqual(rows[0].entry.line.seq, 2, "the fold is back to its newest but one")
        XCTAssertEqual(rows[1].entry.count, 1)
        XCTAssertEqual(rows[1].entry.fired?.cue, 9)
        XCTAssertEqual(model.count, 3)
    }

    // MARK: - The filter and the search

    /// "A line shows when its source is checked, together with the lines it sits under, drawn dim when their own
    /// source isn't, so it is never out of place (G-144)." Notes "shown only with Notes checked".
    func test_theFilterShowsALineWithTheLinesItSitsUnderDim() {
        let model = kept(E.verse(from: 1, at: 0) + [E.note(7, "Unlocked the station", at: 2000), E.line(8, "channel 1 gain -3", source: "osc", at: 3000)])
        let all = model.rows(filter: CommandLogFilter())
        XCTAssertEqual(all.count, 7, "every source but notes")
        XCTAssertFalse(all.contains { $0.entry.line.kind == .note })
        XCTAssertEqual(model.rows(filter: CommandLogFilter(notes: true)).count, 8)

        // Cue alone: the cue's lines, under a `next` drawn dim.
        let cueAlone = model.rows(filter: CommandLogFilter(hidden: Set(CommandLogFilter.items).subtracting(["cue"])))
        XCTAssertEqual(texts(cueAlone), ["next", "  channel 1 write media sha256:" + String(repeating: "9f2c4e1a7b3d", count: 5) + "abcd loop",
                                         "  channel 2 clear", "  macro 4", "    timer 2 set 10:00", "    popup 1 clear"])
        XCTAssertEqual(cueAlone.map(\.isContext), [true, false, false, false, false, false])

        // Key alone: the key's line, naming its cue; the cue's own lines don't show.
        let keyAlone = model.rows(filter: CommandLogFilter(hidden: Set(CommandLogFilter.items).subtracting(["key"])))
        XCTAssertEqual(texts(keyAlone), ["next"])
        XCTAssertFalse(keyAlone[0].isContext)

        // Startup and Shutdown are one item; a source with no item yet always shows.
        let startup = kept([E.line(1, "macro 1", source: "startup", macro: 1), E.line(2, "macro 2", source: "shutdown", at: 5000, macro: 2),
                                  E.line(3, "next", source: "midi", at: 9000)])
        XCTAssertEqual(texts(startup.rows(filter: CommandLogFilter(hidden: ["startup"]))), ["next"])
        var filter = CommandLogFilter()
        filter.toggle("osc")
        XCTAssertFalse(filter.isChecked("osc"))
        filter.showAll()
        XCTAssertTrue(filter.showsEverySource)
    }

    /// "The search field keeps the lines whose words hold what is typed, case and accents aside, with the lines they
    /// sit under, dim".
    func test_theSearchKeepsTheLinesWhoseWordsHoldItWithWhatTheySitUnder() {
        let model = kept(E.verse(from: 1, at: 0) + [E.line(7, "channel 2 write text \"Café\"", source: "commandbar", at: 5000),
                                                     E.line(8, "channel 1 gain -3", source: "osc", at: 9000)])
        XCTAssertEqual(texts(model.rows(filter: CommandLogFilter(), search: "TIMER")), ["next", "  macro 4", "    timer 2 set 10:00"])
        XCTAssertEqual(model.rows(filter: CommandLogFilter(), search: "TIMER").map(\.isContext), [true, true, false])
        XCTAssertEqual(texts(model.rows(filter: CommandLogFilter(), search: "cafe")), ["channel 2 write text \"Café\""])
        XCTAssertEqual(texts(model.rows(filter: CommandLogFilter(), search: "  GAIN ")), ["channel 1 gain -3"])
        XCTAssertEqual(model.rows(filter: CommandLogFilter(), search: "nothing like it"), [])
        // The search and the filter together.
        XCTAssertEqual(model.rows(filter: CommandLogFilter(hidden: ["osc"]), search: "gain"), [])
    }

    // MARK: - What the app keeps

    /// "the app keeps the last 500 lines ... a fold counting as one and a refusal as one, the oldest going first (G-140,
    /// G-156)": a line goes whole, with the lines under it.
    func test_fiveHundredLinesAreKeptTheOldestGoingFirst() {
        var events = E.verse(from: 1, at: 0)
        for index in 0..<495 { events.append(E.line(10 + index, "timer \(index % 2 + 1) start", source: index % 2 == 0 ? "key" : "osc", at: 2000 + index)) }
        let full = kept(events)
        // Six for the verse and the lines under it, then 495 more: 501, over by one, so the verse goes whole.
        XCTAssertEqual(full.count, 495)
        XCTAssertEqual(texts(everything(full)).first, "timer 1 start")

        var refusals = kept()
        for index in 0..<520 { refusals.received(E.refusal(after: 0, "channel 9 clear", source: index % 2 == 0 ? "osc" : "api", at: index * 10, reason: "noSuchTarget: no")) }
        XCTAssertEqual(refusals.count, 500, "a refusal counts as one")
        XCTAssertEqual(everything(refusals).count, 500)
    }

    // MARK: - The answer and the events (Spec 10 §3 as corrected 2026-12-08)

    /// "The `commands` answer is merged with the topic's events by `seq` instead: its lines take the place of the
    /// events with the same `seq`, and a refusal that came before it, which no answer holds, stays after the line
    /// whose `seq` it carries."
    func test_theAnswerIsMergedWithTheEventsBeforeAndAfterItLosingAndDoublingNothing() {
        var model = CommandLogModel()
        model.connected(run: "51e2")
        // The subscribe is answered, then a build's events, a refusal among them, then the answer, then more events.
        XCTAssertFalse(model.received(E.line(5, "timer 1 start", source: "key", at: 5000)))
        XCTAssertFalse(model.received(E.refusal(after: 3, "/o/chanel/2/clear", at: 5100, reason: "badAddress: chanel is not a target")))
        XCTAssertFalse(model.received(E.line(6, "timer 1 stop", source: "osc", at: 6000)))
        XCTAssertTrue(model.isEmpty, "held until the answer")
        model.answered(E.answer((1...6).map { E.line($0, "stack 1 blackout toggle \($0)", source: "commandbar", at: $0 * 2000) }))
        XCTAssertTrue(model.received(E.line(7, "next", source: "key", at: 20_000)))
        XCTAssertFalse(model.received(E.line(7, "next", source: "key", at: 20_000)), "an event the app holds already")
        let rows = everything(model)
        XCTAssertEqual(rows.map { $0.entry.line.seq }, [1, 2, 3, 3, 4, 5, 6, 7])
        XCTAssertEqual(rows[3].entry.line.kind, .refusal, "after the line whose seq it carries")
        XCTAssertEqual(rows[5].entry.line.text, "stack 1 blackout toggle 5", "the answer's line takes the event's place")
        XCTAssertEqual(model.count, 8)
    }

    /// "so an app that starts again shows the run's lines as before": a reconnect to the same run adds what it lacks.
    func test_aReconnectToTheSameRunShowsEachLineOnce() {
        var model = CommandLogModel()
        model.connected(run: "51e2")
        model.answered(E.answer((1...3).map { E.line($0, "timer \($0) start", at: $0 * 2000) }))
        model.received(E.line(4, "timer 4 start", at: 8000))
        model.received(E.refusal(after: 4, "channel 9 clear", source: "api", at: 8100, reason: "noSuchTarget: no"))
        model.disconnected()
        model.connected(run: "51e2")
        model.received(E.line(6, "timer 6 start", at: 12_000))
        model.answered(E.answer((1...5).map { E.line($0, "timer \($0) start", at: $0 * 2000) }))
        let rows = everything(model)
        XCTAssertEqual(rows.map { $0.entry.line.text }, ["timer 1 start", "timer 2 start", "timer 3 start", "timer 4 start", "channel 9 clear",
                                                        "timer 5 start", "timer 6 start"])
        XCTAssertFalse(rows.contains { $0.entry.isMark }, "the same run: no mark")
    }

    /// "When the app connects to another run of the engine, the lines it holds stay above a mark, "Engine started
    /// again · 9:20:11", the new run's lines follow, and the 500 count both (G-141)."
    func test_anotherRunsLinesFollowAMark() {
        var model = CommandLogModel()
        model.connected(run: "51e2")
        model.answered(E.answer([E.line(1, "timer 1 start"), E.line(2, "next", at: 3000)]))
        model.disconnected()
        model.connected(run: "77f0")
        model.answered(E.answer(run: "77f0", [E.note(1, "Engine started", source: "engine", at: 20 * 60_000 + 11_000, event: "started"),
                                              E.line(2, "macro 1", source: "startup", at: 20 * 60_000 + 12_000, macro: 1)]))
        let rows = everything(model)
        XCTAssertEqual(texts(rows), ["timer 1 start", "next", "— mark —", "Engine started", "macro 1"])
        XCTAssertEqual(rows[2].entry.line.ts, E.ts(20 * 60_000 + 11_000), "the mark takes the new run's first line's time")
        XCTAssertEqual(model.count, 4, "a mark counts for nothing")
        // With Notes off the mark still stands between the runs; a mark with nothing after it says nothing.
        XCTAssertEqual(texts(model.rows(filter: CommandLogFilter())), ["timer 1 start", "next", "— mark —", "macro 1"])
        XCTAssertEqual(texts(model.rows(filter: CommandLogFilter(hidden: ["startup"]))), ["timer 1 start", "next"])
        XCTAssertEqual(texts(model.rows(filter: CommandLogFilter(hidden: ["key"]))), ["macro 1"], "nor one with nothing before it")
    }

    /// The query refused, or the connection gone before its answer: what arrived shows as it came.
    func test_withNoAnswerWhatArrivedShowsAsItCame() {
        var refused = CommandLogModel()
        refused.connected(run: "51e2")
        refused.received(E.line(4, "next", at: 1000))
        refused.answered(nil)
        XCTAssertEqual(texts(everything(refused)), ["next"])

        var gone = CommandLogModel()
        gone.connected(run: "51e2")
        gone.received(E.line(4, "next", at: 1000))
        gone.disconnected()
        XCTAssertEqual(texts(everything(gone)), ["next"])
        gone.answered(nil)
        XCTAssertEqual(texts(everything(gone)), ["next"], "a late word changes nothing")
    }
}
