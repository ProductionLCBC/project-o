import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §6 as corrected at Area 25's approval (2026-12-07, on Adam's word: "would be nice if the section text in the
/// showtime view was an optional toggle under view"; Spec 11 §14, G-86) — "the name's tag shows while Section Names is
/// on, as it is at first, and with it off the wider edge alone marks the start"; the grid header's View menu and the
/// menu bar's View menu both hold it (§6, §4), and `view.json` keeps it (§4).
@MainActor
final class SectionNamesViewTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// The fixture list's cells, laid out: list 42 starts its sections at cues 1, 4 and 5.
    private func cells(_ rig: Rig) -> [CueCellView] {
        rig.view.layoutSubtreeIfNeeded()
        return rig.view.grid.document.cells
    }

    private func start(_ rig: Rig) throws -> CueCellView {
        try XCTUnwrap(cells(rig).first { $0.cell.startsSection && $0.cell.number > 1 }, "the fixture's list starts a section after its first cue")
    }

    private func other(_ rig: Rig) throws -> CueCellView {
        try XCTUnwrap(cells(rig).first { !$0.cell.startsSection }, "and has a cue inside a section")
    }

    func test_theGridsViewMenuHidesTheSectionNamesAndTheStartStaysMarked() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        XCTAssertTrue(rig.model.settings.showsSectionNames, "on at first")
        XCTAssertNotNil(try start(rig).startTagRect, "the name's tag at the picture's top left")

        // "the View menu: chips, trigger glyph, notes, section names (...), Compact, ... and Changes Only".
        var menu = grid.viewMenu()
        XCTAssertEqual(menu.items.map(\.title), ["Chips", "Triggers", "Notes", "Section Names", "", "Compact", "Changes Only"])
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == "Section Names" })
        XCTAssertEqual(menu.items[index].state, .on)
        menu.performActionForItem(at: index)
        XCTAssertFalse(rig.model.settings.showsSectionNames)
        let cell = try start(rig)
        XCTAssertNil(cell.startTagRect, "no tag")
        XCTAssertTrue(cell.cell.startsSection, "the start is still one, its wider edge marking it")
        XCTAssertTrue((cell.accessibilityLabel() ?? "").contains("starts a section"), "VoiceOver still says so")
        menu = grid.viewMenu()
        XCTAssertEqual(menu.items[index].state, .off)

        // In Compact with Chips off, the label takes the line's start, as in any other cell.
        rig.model.change { $0.showsThumbnails = false; $0.showsChips = false }
        XCTAssertNil(try start(rig).startTagRect)
        XCTAssertEqual(try start(rig).labelRect.minX, try other(rig).labelRect.minX)
        rig.model.change { $0.showsSectionNames = true }
        XCTAssertNotNil(try start(rig).startTagRect, "the tag at the label line's start")
        XCTAssertGreaterThan(try start(rig).labelRect.minX, try other(rig).labelRect.minX, "the label following 8 after it")
    }
}
