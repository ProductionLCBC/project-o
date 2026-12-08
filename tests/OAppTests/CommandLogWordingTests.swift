import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 10 §9 as corrected 2026-12-08 (Area 28), "A line" and "A click" — "its time, its source, its command and its
/// result"; §18's "what a click puts in the bar ...; what a copy makes". Read in English, in New York's time zone,
/// with the system's narrow space before AM and PM read as a space.
@MainActor
final class CommandLogWordingTests: XCTestCase {
    private typealias E = LogEvents
    private typealias W = CommandLogWording
    private let locale = Locale(identifier: "en_US")
    private let zone = TimeZone(identifier: "America/New_York") ?? .current

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private func kept(_ events: [[String: JSONValue]]) -> CommandLogModel {
        var model = CommandLogModel()
        model.connected(run: "51e2")
        model.answered(E.answer([]))
        for event in events { model.received(event) }
        return model
    }

    private func line(_ event: [String: JSONValue]) throws -> CommandLogLine {
        try XCTUnwrap(CommandLogLine(event))
    }

    /// "The time is the clock time of the line's `ts`, to the second, and its tooltip to the millisecond (G-142)";
    /// a fold's tooltip "gives the first and last times"; the mark, "Engine started again · 9:20:11".
    func test_theTimeToTheSecondItsTooltipToTheMillisecondAndTheMark() throws {
        let ts = E.ts(14 * 60_000 + 3_482)
        XCTAssertEqual(plain(W.time(ts, locale: locale, timeZone: zone)), "9:14:03 AM")
        XCTAssertEqual(plain(W.timeToTheMillisecond(ts, locale: locale, timeZone: zone)), "9:14:03.482 AM")
        XCTAssertEqual(plain(W.time(ts, locale: Locale(identifier: "en_GB"), timeZone: zone)), "09:14:03", "as the system formats it")

        let burst = kept((0..<3).map { E.line(10 + $0, "channel 1 gain \($0)", source: "osc", at: 6 * 60_000 + 10_204 + $0 * 400) })
        let fold = try XCTUnwrap(burst.rows(filter: CommandLogFilter()).first?.entry)
        XCTAssertEqual(plain(W.timeTooltip(fold, locale: locale, timeZone: zone)), "9:06:10.204 AM to 9:06:11.004 AM")

        var model = kept([E.line(1, "next")])
        model.disconnected()
        model.connected(run: "77f0")
        model.answered(E.answer(run: "77f0", [E.line(1, "macro 1", source: "startup", at: 20 * 60_000 + 11_000, macro: 1)]))
        let mark = try XCTUnwrap(model.rows(filter: CommandLogFilter()).first { $0.entry.isMark }?.entry)
        XCTAssertEqual(plain(W.mark(mark, locale: locale, timeZone: zone)), "Engine started again · 9:20:11")
    }

    /// "The source is its words (§15), on a line that sits under no other (G-143). The command is its canonical text, a
    /// media hash cut to its first 12 hex characters as the bar shows it (Spec 2 §2; G-154)."
    func test_theSourceOnATopLineAndTheCommandWithItsHashCut() {
        let rows = kept(E.verse(from: 1, at: 0)).rows(filter: CommandLogFilter())
        XCTAssertEqual(rows.map(W.source), ["Key", "", "", "", "", ""])
        XCTAssertEqual(W.command(rows[1].entry.line), "channel 1 write media sha256:9f2c4e1a7b3d loop")
        XCTAssertEqual(W.shortened("channel 1 write media sha256:55c84469c37e5c127241c8304246f3527 in 0:05 loop"),
                       "channel 1 write media sha256:55c84469c37e in 0:05 loop")
        XCTAssertEqual(W.shortened("channel 2 write text \"see sha256:55c84469c37e5c127241c\""), "channel 2 write text \"see sha256:55c84469c37e5c127241c\"",
                       "a text's own words stay whole")
        XCTAssertEqual(W.shortened("channel 2 write text \"a \\\"q\\\" sha256:55c84469c37e5c12\" title \"x\""),
                       "channel 2 write text \"a \\\"q\\\" sha256:55c84469c37e5c12\" title \"x\"")
        XCTAssertEqual(W.shortened("timer 1 start"), "timer 1 start")
    }

    /// "→ cue 3 · Verse 1", the count "×84", and the words after a command in that order.
    func test_theCueALineFiredAndAFoldsCount() throws {
        let rows = kept(E.verse(from: 1, at: 0)).rows(filter: CommandLogFilter())
        XCTAssertEqual(W.fired(rows[0].entry), "→ cue 3 · Verse 1")
        XCTAssertNil(W.fired(rows[1].entry))
        let unlabeled = kept([E.line(1, "next"), E.line(2, "channel 1 clear", source: "cue", group: "g-c", fire: (by: 1, cue: 7, label: nil))])
        XCTAssertEqual(W.fired(try XCTUnwrap(unlabeled.rows(filter: CommandLogFilter()).first?.entry)), "→ cue 7")
        let burst = kept((0..<84).map { E.line(10 + $0, "channel 1 gain \($0)", source: "osc", at: $0 * 30) })
        let fold = try XCTUnwrap(burst.rows(filter: CommandLogFilter()).first?.entry)
        XCTAssertEqual(W.count(fold), "×84")
        XCTAssertEqual(W.commandWords(fold), "channel 1 gain 83 ×84")
        XCTAssertNil(W.count(rows[0].entry))
    }

    /// ""done" for `ok`, "no change" for `noop`, "stepped on", "blocked", or "refused" with the engine's reason (G-153)",
    /// in Reading 14's colors.
    func test_theResultsWordsAndColors() throws {
        func result(_ value: String) throws -> CommandLogLine {
            try line(E.line(1, "channel 1 clear", result: value))
        }
        XCTAssertEqual(W.result(try result("ok")), "done")
        XCTAssertEqual(W.result(try result("noop")), "no change")
        XCTAssertEqual(W.result(try result("steppedOn")), "stepped on")
        XCTAssertEqual(W.result(try result("blocked")), "blocked")
        let refusal = try line(E.refusal(after: 1, "channel 9 clear", reason: "noSuchTarget: channel 9 does not exist"))
        XCTAssertEqual(W.result(refusal), "refused: channel 9 does not exist", "the engine's sentence, as the bar shows it")
        XCTAssertEqual(W.result(try line(E.refusal(after: 1, "x", reason: "onAir"))), "refused: onAir", "a reason with no sentence: its code")
        XCTAssertEqual([try result("ok"), try result("noop"), try result("steppedOn"), try result("blocked"), refusal].map(W.tone),
                       [.dim, .dim, .amber, .red, .red])
        XCTAssertNil(W.result(try line(E.note(1, "Unlocked the station"))), "a note has no result")
    }

    /// ""312 lines", or "12 of 312 lines" while the filter or the search hides some"; Sources' button "reads "All
    /// Sources", one source's words, or "4 Sources"".
    func test_theCountAndTheSourcesButton() {
        XCTAssertEqual(W.count(shown: 312, total: 312), "312 lines")
        XCTAssertEqual(W.count(shown: 1, total: 1), "1 line")
        XCTAssertEqual(W.count(shown: 12, total: 312), "12 of 312 lines")
        XCTAssertEqual(W.count(shown: 0, total: 1), "0 of 1 line")
        XCTAssertEqual(W.sourcesButton(CommandLogFilter()), "All Sources")
        XCTAssertEqual(W.sourcesButton(CommandLogFilter(notes: true)), "All Sources", "Notes is no source")
        let all = Set(CommandLogFilter.items)
        XCTAssertEqual(W.sourcesButton(CommandLogFilter(hidden: all.subtracting(["key"]))), "Key")
        XCTAssertEqual(W.sourcesButton(CommandLogFilter(hidden: all.subtracting(["startup"]))), "Startup and Shutdown")
        XCTAssertEqual(W.sourcesButton(CommandLogFilter(hidden: all.subtracting(["key", "osc", "api", "cue"]))), "4 Sources")
        XCTAssertEqual(W.sourcesButton(CommandLogFilter(hidden: all)), "0 Sources")
    }

    /// "A click on a line selects it and puts its command in the bar, unsent ...; a note puts nothing there." A
    /// refusal's command "is what was sent".
    func test_whatAClickPutsInTheBar() throws {
        let model = kept(E.verse(from: 1, at: 0) + [E.note(7, "Unlocked the station", at: 2000)]
                         + [E.refusal(after: 7, "/o/chanel/2/clear", at: 3000, reason: "badAddress: chanel is not a target")])
        let rows = model.rows(filter: CommandLogFilter(notes: true))
        XCTAssertEqual(W.barText(rows[0].entry), "next")
        XCTAssertEqual(W.barText(rows[1].entry), "channel 1 write media sha256:9f2c4e1a7b3d loop", "as it is shown: the parser expands the hash")
        XCTAssertNil(W.barText(rows[6].entry), "a note puts nothing there")
        XCTAssertEqual(W.barText(rows[7].entry), "/o/chanel/2/clear")
    }

    /// "⌘C copies the selected lines as they are shown, one a row, a tab between the columns and two spaces a level
    /// before a command (G-147)."
    func test_whatACopyMakes() {
        let rows = kept(E.verse(from: 1, at: 14 * 60_000 + 3_482)).rows(filter: CommandLogFilter())
        let copied = plain(W.copyText(Array(rows[0...4]), locale: locale, timeZone: zone)).split(separator: "\n").map(String.init)
        XCTAssertEqual(copied, ["9:14:03 AM\tKey\tnext → cue 3 · Verse 1\tdone",
                                "9:14:03 AM\t\t  channel 1 write media sha256:9f2c4e1a7b3d loop\tdone",
                                "9:14:03 AM\t\t  channel 2 clear\tno change",
                                "9:14:03 AM\t\t  macro 4\tdone",
                                "9:14:03 AM\t\t    timer 2 set 10:00\tdone"])
    }

    /// Spec 10 §15 — a line as VoiceOver reads it, with what ran it.
    func test_aLineAsVoiceOverReadsIt() throws {
        let rows = kept(E.verse(from: 1, at: 14 * 60_000 + 3_482) + [E.note(7, "Unlocked the station", at: 20 * 60_000)])
            .rows(filter: CommandLogFilter(notes: true))
        XCTAssertEqual(plain(W.voice(rows[0], locale: locale, timeZone: zone)), "9:14:03 AM, Key, next → cue 3 · Verse 1, done")
        XCTAssertEqual(plain(W.voice(rows[2], parent: rows[0].entry, locale: locale, timeZone: zone)),
                       "9:14:03 AM, Cue, channel 2 clear, no change, in cue 3, Verse 1")
        XCTAssertEqual(plain(W.voice(rows[4], parent: rows[3].entry, locale: locale, timeZone: zone)),
                       "9:14:03 AM, Cue, timer 2 set 10:00, done, in macro 4")
        XCTAssertEqual(plain(W.voice(rows[6], locale: locale, timeZone: zone)), "9:20:00 AM, App, note: Unlocked the station")
        let burst = kept((0..<3).map { E.line(10 + $0, "channel 1 gain \($0)", source: "osc", at: $0 * 30) }).rows(filter: CommandLogFilter())
        XCTAssertEqual(plain(W.voice(burst[0], locale: locale, timeZone: zone)), "9:00:00 AM, OSC, channel 1 gain 2 ×3, done, 3 times")
    }

    /// The search reads a line's words as shown, its time aside: its source on a top line, its command, what it fired
    /// and its result.
    func test_theSearchReadsALinesWordsAsShown() {
        let model = kept(E.verse(from: 1, at: 0))
        let found = model.rows(filter: CommandLogFilter(), search: "verse 1", words: { entry, depth in W.searchWords(entry, depth: depth) })
        XCTAssertEqual(found.map(\.depth), [0], "the cue's name, on the line that fired it")
        XCTAssertEqual(model.rows(filter: CommandLogFilter(), search: "no change", words: { W.searchWords($0, depth: $1) }).map(\.depth), [0, 1])
        XCTAssertEqual(model.rows(filter: CommandLogFilter(), search: "key", words: { W.searchWords($0, depth: $1) }).count, 1)
    }
}
