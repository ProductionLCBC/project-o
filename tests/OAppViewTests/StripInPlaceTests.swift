import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §7, the channel strip, and Area 20's stage 3 (Adam's order of
/// 2026-12-05): the strip is kept in place. A channel's report that moves
/// only its remaining time keeps its cell's views and shows the new time; a
/// cell that changed otherwise is made again, alone; the strip updated in
/// place equals the strip built fresh.
@MainActor
final class StripInPlaceTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func event(_ name: String) throws -> [String: JSONValue] {
        try XCTUnwrap(try ShowWindowTests.Rig.load("events")[name]?.objectValue)
    }

    /// A cell as the operator meets it: its words, tags, buttons, where it sits and what VoiceOver says.
    private func described(_ cell: StripCellView) -> String {
        "\(cell.cell.number)|\(cell.label.stringValue)|\(cell.kind.stringValue)|\(cell.detail.stringValue)|\(cell.remaining.stringValue)|"
            + "\(cell.shownTags)|\(cell.buttons.map { "\($0.title) \($0.isEnabled)" })|\(cell.dots.map(\.isEnabled))|\(cell.frame)|"
            + "\(cell.accessibilityLabel() ?? "")|\(cell.badge.isOn)"
    }

    func test_aReportThatMovesOnlyTheRemainingTimeKeepsTheCellsViews() throws {
        let rig = try Rig()
        var playing = try event("channels.media")
        playing["state"] = .string("playing")
        // A minute's clip that holds at its end, so its remaining time counts.
        var content = try XCTUnwrap(playing["content"]?.objectValue)
        content["loop"] = .bool(false)
        content["endBehavior"] = .string("hold")
        content["durationMs"] = .number(60_000)
        playing["content"] = .object(content)
        rig.store.apply(event: "channels", playing, now: rig.clock.now)
        rig.view.layoutSubtreeIfNeeded()
        let before = rig.view.strip.cells
        let shown = try XCTUnwrap(before.first { $0.cell.number == 1 })
        let wasRemaining = shown.remaining.stringValue
        // The same content, a second on.
        content["positionMs"] = .number(1000)
        playing["content"] = .object(content)
        rig.store.apply(event: "channels", playing, now: rig.clock.now)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.view.strip.cells.map(ObjectIdentifier.init), before.map(ObjectIdentifier.init), "every cell is the same view")
        XCTAssertNotEqual(shown.remaining.stringValue, wasRemaining, "and shows its new remaining time")
    }

    func test_aCellThatChangesShowsItInItsOwnViews() throws {
        let rig = try Rig()
        let before = rig.view.strip.cells
        let two = try XCTUnwrap(before.first { $0.cell.number == 2 })
        let label = two.label
        XCTAssertFalse(two.buttons.isEmpty, "channel 2 holds content: it has its buttons")
        rig.store.apply(event: "channels", try event("channels.empty"), now: rig.clock.now)
        let after = rig.view.strip.cells
        XCTAssertEqual(after.map(ObjectIdentifier.init), before.map(ObjectIdentifier.init), "every cell is the same view")
        XCTAssertTrue(two.label === label, "its label the same field")
        XCTAssertEqual(two.cell.kind, .empty)
        XCTAssertTrue(two.buttons.isEmpty, "an empty channel shows no buttons")
        // Selecting a channel outlines its cell, in place.
        rig.model.selectOnly(3)
        XCTAssertEqual(rig.view.strip.cells.map(ObjectIdentifier.init), before.map(ObjectIdentifier.init))
        XCTAssertEqual(rig.view.strip.cells.filter(\.cell.isSelected).map(\.cell.number), [3])
        XCTAssertEqual(rig.view.strip.cells.filter { $0.badge.isOn }.map(\.cell.number), [3])
    }

    /// Area 20 — "meters redraw only on level change": read at the display's pace, a meter is drawn again only when its
    /// bar's height in whole points, or its color, moves.
    func test_aMeterIsDrawnAgainOnlyWhenWhatItDrawsChanges() {
        let meter = MeterView(frame: NSRect(x: 0, y: 0, width: 6, height: 60))
        meter.level = -20
        XCTAssertEqual(meter.redraws, 1)
        meter.level = -20
        meter.level = -20.2
        XCTAssertEqual(meter.redraws, 1, "the same bar, to the point")
        meter.level = -10
        XCTAssertEqual(meter.redraws, 2, "ten points higher")
        meter.level = -3.4
        XCTAssertEqual(meter.redraws, 3)
        meter.level = -2.9
        XCTAssertEqual(meter.redraws, 4, "into the red, though the bar moves less than a point")
        meter.level = nil
        XCTAssertEqual(meter.redraws, 5, "no sound: the bar goes")
        meter.level = nil
        XCTAssertEqual(meter.redraws, 5)
    }

    func test_theStripUpdatedInPlaceEqualsTheStripBuiltFresh() throws {
        let rig = try Rig()
        var playing = try event("channels.media")
        playing["steppedOn"] = .bool(true)
        rig.store.apply(event: "channels", playing, now: rig.clock.now)
        rig.store.apply(event: "channels", try event("channels.empty"), now: rig.clock.now)
        rig.store.apply(event: "channels", try event("channels.locked"), now: rig.clock.now)
        rig.model.selectOnly(1)
        rig.model.toggleSelection(3)
        var content = try XCTUnwrap(playing["content"]?.objectValue)
        content["positionMs"] = .number(1500)
        playing["content"] = .object(content)
        playing["steppedOn"] = nil
        rig.store.apply(event: "channels", playing, now: rig.clock.now)
        rig.view.layoutSubtreeIfNeeded()
        let fresh = StripView(model: rig.model, mach: nil)
        fresh.frame = rig.view.strip.frame
        fresh.refresh()
        fresh.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.view.strip.cells.map(described), fresh.cells.map(described))
        // Each cell's parts in the same order, VoiceOver's, however they were brought up to date.
        func order(_ cell: StripCellView) -> [String] { cell.subviews.map { String(describing: type(of: $0)) } }
        XCTAssertEqual(rig.view.strip.cells.map(order), fresh.cells.map(order))
    }
}
