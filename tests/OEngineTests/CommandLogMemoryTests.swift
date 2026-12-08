import XCTest
import OCore
@testable import OEngine

/// Spec 9 §2 as corrected 2026-11-27 — "Beside the file, the engine keeps the run's last 500 lines in memory ..., so a
/// soak's memory is flat within its first minutes". Every line still reaches the sink, which writes the file.
final class CommandLogMemoryTests: XCTestCase {
    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add(_ k: Int) { lock.lock(); n += k; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    func test_theEngineKeepsTheRunsLast500LinesAndHandsEveryOneOn() {
        XCTAssertEqual(CommandLog.defaultCapacity, 500)
        let log = CommandLog()
        let handed = Count()
        log.attach { lines in handed.add(lines.count) }
        for n in 1...1200 {
            _ = log.note(["n": .number(Double(n))], text: "line \(n)", source: CommandSource(kind: .ui), ts: "2026-11-27T12:00:00.000Z")
        }
        XCTAssertEqual(log.lines.count, 500)
        XCTAssertEqual(log.lines.first?.seq, 701, "the oldest kept is the 700th line on")
        XCTAssertEqual(log.lines.last?.seq, 1200)
        XCTAssertEqual(handed.value, 1200, "every line goes to the file")
    }

    static let ts = "2026-12-08T09:00:00.000-05:00"

    static func line(_ command: Command, group: String = "g-1", source: SourceKind = .key, fire: FireRecord? = nil) -> ExecutedCommand {
        ExecutedCommand(group: GroupID(group), source: CommandSource(kind: source), command: command, result: .ok, effects: [], fire: fire)
    }

    /// Spec 2 §9 as corrected 2026-12-08 (Area 28) — the topic "sends each
    /// line of the command log once, as it is written ... with its own `seq`
    /// and `ts`"; Spec 10 §18 — "a group of more lines than the engine keeps,
    /// sent whole". The lines waiting for the topic are apart from the 500.
    func test_aGroupOfMoreLinesThanTheLogKeepsGoesOutWholeOnTheTopic() {
        let log = CommandLog(capacity: 3)
        let group = (1...5).map { Self.line(.channelGain(channel: .number(1), db: Double(-$0))) }
        _ = log.record(group, client: nil, now: MonotonicTime(nanoseconds: 0), ts: Self.ts)
        XCTAssertEqual(log.lines.map(\.seq), [3, 4, 5], "the log keeps its last three")
        let sent = log.takeUnsent()
        XCTAssertEqual(sent.compactMap(\.line).map(\.seq), [1, 2, 3, 4, 5], "the topic sends all five")
        XCTAssertEqual(sent.compactMap(\.line?.ts), Array(repeating: Self.ts, count: 5))
        XCTAssertTrue(log.takeUnsent().isEmpty, "each line once")
        XCTAssertEqual(log.sentSeq, 5)
    }

    /// Spec 2 §9 as corrected 2026-12-08 — "`by`, the `seq` of the line that
    /// fired the cue": the log gives it as it gives the firing line its
    /// `seq`, after a typing run the group closes takes its own.
    func test_theLogGivesEachFireTheSeqOfTheLineThatFiredIt() {
        let log = CommandLog()
        let typing = ExecutedCommand(group: GroupID("g-0"), source: CommandSource(kind: .ui),
                                     command: .edit(EditCommand(.list(42), .set(path: "title", value: .string("G")))), result: .ok, effects: [])
        _ = log.record([typing], client: "app", now: MonotonicTime(nanoseconds: 0), ts: Self.ts)
        XCTAssertEqual(log.lastSeq, 0, "the run is open")
        let fire = FireRecord(listTitle: "Hymn one", ccli: "", cue: 2, label: "Chorus", firedBy: 0)
        let logged = log.record([Self.line(.next), Self.line(.channelClear(channel: .number(2)), group: "g-2", source: .cue, fire: fire)],
                                client: "app", now: MonotonicTime(nanoseconds: 1), ts: Self.ts)
        XCTAssertEqual(log.entries.map(\.seq), [1, 2, 3], "the run's line, then the group's")
        XCTAssertEqual(log.entries.last?.fire, FireRecord(listTitle: "Hymn one", ccli: "", by: 2, cue: 2, label: "Chorus"))
        XCTAssertEqual(logged.last?.executed.fire?.by, 2, "the result carries the line as written")
        XCTAssertNil(logged.last?.executed.fire?.firedBy)
    }

    /// Spec 2 §8 as corrected 2026-12-08 — a refusal "goes to its sender and
    /// on the `commands` topic (§9), and is never written to the log"; it
    /// carries "the `seq` of the last line logged before it".
    func test_aRefusalGoesOnTheTopicAfterTheLinesBeforeItAndIsNeverWritten() {
        let log = CommandLog()
        let handed = Count()
        log.attach { lines in handed.add(lines.count) }
        _ = log.record([Self.line(.next)], client: nil, now: MonotonicTime(nanoseconds: 0), ts: Self.ts)
        log.refuse(CommandRefusal(ts: Self.ts, source: CommandSource(kind: .osc), text: "/o/chanel/2/clear",
                                  rejection: Rejection(reason: .unknownTarget, message: "chanel is not a target")))
        _ = log.record([Self.line(.previous)], client: nil, now: MonotonicTime(nanoseconds: 0), ts: Self.ts)
        XCTAssertEqual(log.lines.map(\.seq), [1, 2], "no refusal among the lines kept")
        XCTAssertEqual(handed.value, 2, "nor in the day's file")
        let sent = log.takeUnsent()
        XCTAssertEqual(sent.map(\.seq), [1, 1, 2])
        XCTAssertEqual(sent[1].refusal?.text, "/o/chanel/2/clear")
        let event = try? XCTUnwrap(sent[1].event).objectValue
        XCTAssertEqual(event?["type"], .string("event"))
        XCTAssertEqual(event?["topic"], .string("commands"))
        XCTAssertEqual(event?["seq"], .number(1))
        XCTAssertEqual(event?["result"], .string("rejected"))
        XCTAssertEqual(event?["reason"], .string("unknownTarget: chanel is not a target"))
        XCTAssertEqual(event?["source"], .object(["kind": .string("osc")]))
        XCTAssertNil(event?["group"])
        XCTAssertNil(event?["kind"])
        XCTAssertNil(event?["undo"])
        XCTAssertNil(event?["command"], "it didn't parse: what was sent, alone")
        // "cut at 1,000 characters".
        XCTAssertEqual(CommandRefusal(ts: Self.ts, source: CommandSource(kind: .api), text: String(repeating: "x", count: 1500),
                                      rejection: Rejection(reason: .malformed, message: "m")).text.count, 1000)
    }
}
