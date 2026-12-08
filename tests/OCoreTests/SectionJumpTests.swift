import Foundation
import XCTest
@testable import OCore

/// Spec 3 §5 as corrected 2026-12-07 (Area 25) — "**Section jumps** (`item N
/// section "chorus"`) fire the first cue of the nearest section of that name
/// in item N ... In the item the pointer is in, found by the item's uuid so a
/// song linked twice uses its own copy, that is the section the pointer's
/// place is in, else the first after its place, else the last before it (Spec
/// 7 §4); in any other item, the first. A name no section has is `rejected`."
/// Spec 7 §10, "Sections (Area 25)". On the fixture's "Sunday Night" (2 list
/// 42, 3 list 7, 4 list 42 again), list 42 holds Great Is Thy Faithfulness:
/// Verse 1, Chorus, Verse 2, Chorus and its copy, two cues each.
final class SectionJumpTests: XCTestCase {
    typealias F = FixtureLibrary

    static func cue(_ n: Int) -> UUID { F.uuid("50e9", n) }
    static func identity(_ n: Int) -> UUID { F.uuid("5ec7", n) }

    /// Cues 1–2 Verse 1, 3–4 Chorus, 5–6 Verse 2, 7–8 Chorus, 9–10 the copy.
    static let song: [Cue] = [("Verse 1", 1), ("Verse 1", 1), ("Chorus", 2), ("Chorus", 2), ("Verse 2", 3), ("Verse 2", 3),
                              ("Chorus", 4), ("Chorus", 4), ("Chorus", 5), ("Chorus", 5)]
        .enumerated().map { k, s in Cue(uuid: cue(k + 1), label: "\(s.0) \(k + 1)", section: s.0, sectionUuid: identity(s.1)) }

    func show(liveAt item: Int, cue: Int) -> LivePlaceTests.Show {
        var show = LivePlaceTests.Show()
        if let index = show.library.lists.firstIndex(where: { $0.number == 42 }) { show.library.lists[index].cues = Self.song }
        XCTAssertNil(show.run("playlist \"Sunday Night\"", "item \(item) cue \(cue)"))
        return show
    }

    /// The cue a jump fires, by its number in list 42, and the item it fires in.
    func jump(_ show: inout LivePlaceTests.Show, _ text: String, file: StaticString = #filePath, line: UInt = #line) -> (item: Int?, cue: Int?) {
        XCTAssertNil(show.run(text), file: file, line: line)
        let pointer = show.state.pointer
        let item = pointer.flatMap { p in show.items.firstIndex(of: p.itemUuid ?? UUID()) }.map { $0 + 1 }
        let cue = pointer.flatMap { p in Self.song.firstIndex { $0.uuid == p.cueUuid } }.map { $0 + 1 }
        return (item, cue)
    }

    func test_fromInsideAChorusItRestartsThatChorus() {
        var live = show(liveAt: 2, cue: 4)
        XCTAssertTrue(jump(&live, "item 2 section \"Chorus\"") == (2, 3))
        var copy = show(liveAt: 2, cue: 10)
        XCTAssertTrue(jump(&copy, "item 2 section \"chorus\"") == (2, 9), "the copy, not the Chorus before it; the name ignoring case")
        var second = show(liveAt: 2, cue: 8)
        XCTAssertTrue(jump(&second, "item 2 section \"Chorus\"") == (2, 7))
    }

    func test_fromBeforeOneItFiresTheNext() {
        var live = show(liveAt: 2, cue: 5)
        XCTAssertTrue(jump(&live, "item 2 section \"Chorus\"") == (2, 7))
        var first = show(liveAt: 2, cue: 1)
        XCTAssertTrue(jump(&first, "item 2 section \"Chorus\"") == (2, 3))
    }

    func test_afterTheLastItFiresTheLast() {
        var live = show(liveAt: 2, cue: 9)
        XCTAssertTrue(jump(&live, "item 2 section \"Verse 2\"") == (2, 5))
        var verse = show(liveAt: 2, cue: 10)
        XCTAssertTrue(jump(&verse, "item 2 section \"Verse 1\"") == (2, 1))
    }

    /// "in any other item, the first"; and "a song linked twice uses its own copy".
    func test_inAnItemThatIsntLiveTheFirstAndASongLinkedTwiceUsesTheLiveCopy() {
        var other = show(liveAt: 3, cue: 1)
        XCTAssertTrue(jump(&other, "item 2 section \"Chorus\"") == (2, 3))
        var twice = show(liveAt: 4, cue: 8)
        XCTAssertTrue(jump(&twice, "item 4 section \"Chorus\"") == (4, 7), "the live copy's place")
        var elsewhere = show(liveAt: 4, cue: 8)
        XCTAssertTrue(jump(&elsewhere, "item 2 section \"Chorus\"") == (2, 3), "the other copy isn't live: its first")
    }

    /// Spec 7 §4 — with the live cue gone, from its place: just after the cue before it.
    func test_withTheLiveCueGoneFromItsPlace() {
        var live = show(liveAt: 2, cue: 10)
        XCTAssertNil(live.run("edit list 42 cue \(Self.cue(10).uuidString.lowercased()) remove"))
        XCTAssertEqual(live.reading.gone, ["cue"])
        XCTAssertTrue(jump(&live, "item 2 section \"Chorus\"") == (2, 9), "the place follows cue 9, in the copy")
        var between = show(liveAt: 2, cue: 5)
        XCTAssertNil(between.run("edit list 42 cue \(Self.cue(5).uuidString.lowercased()) remove"))
        XCTAssertTrue(jump(&between, "item 2 section \"Verse 2\"") == (2, 6), "the place is before Verse 2's other cue: the next")
    }

    /// "A name no section has is `rejected`"; a blank name is no section (Spec 7 §2).
    func test_noSuchSectionIsStillRefused() {
        var live = show(liveAt: 2, cue: 3)
        XCTAssertNotNil(live.run(["item 2 section \"Bridge\""].compactMap { text in
            if case .success(let command) = CommandText.parse(text) { return command }
            return nil
        }), "rejected")
        XCTAssertEqual(live.state.pointer?.cueUuid, Self.cue(3), "nothing fired")
    }
}
