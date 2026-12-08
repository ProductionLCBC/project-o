import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §6 as corrected 2026-12-06 (Area 24) — the grid's header and View
/// menu for the cells' size and Changes Only: "the size slider (below), and
/// the View menu: chips, trigger glyph, notes, Compact, which drops the
/// thumbnails, and Changes Only (below), which is disabled while Compact is on.
/// While Changes Only is on and Compact off, a quiet "Changes only" tag follows
/// the count." Spec 10 §4's spacing rule for the header's row.
@MainActor
final class CueTilesViewTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    func test_theGridsViewMenuHoldsChangesOnlyDisabledUnderCompact() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        var menu = grid.viewMenu()
        XCTAssertEqual(menu.items.map(\.title), ["Chips", "Triggers", "Notes", "Section Names", "", "Compact", "Changes Only"])
        let changes = try XCTUnwrap(menu.items.last)
        XCTAssertTrue(changes.isEnabled)
        XCTAssertEqual(changes.state, .off)
        XCTAssertTrue(grid.changesTag.isHidden, "no tag while it is off")
        menu.performActionForItem(at: menu.items.count - 1)
        XCTAssertTrue(rig.model.settings.changesOnly)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(grid.changesTag.isHidden, "the tag while it is on")
        XCTAssertEqual(grid.changesTag.accessibilityLabel() ?? grid.changesTag.text, "Changes only")
        menu = grid.viewMenu()
        XCTAssertEqual(menu.items.last?.state, .on)
        // Compact drops the pictures: Changes Only is disabled, its tag goes, and the setting is kept for later.
        rig.model.change { $0.showsThumbnails = false }
        menu = grid.viewMenu()
        XCTAssertEqual(menu.items.first { $0.title == "Compact" }?.state, .on)
        XCTAssertEqual(menu.items.last?.isEnabled, false)
        XCTAssertTrue(grid.changesTag.isHidden)
        XCTAssertTrue(rig.model.settings.changesOnly)
        XCTAssertFalse(rig.model.settings.showsChangesOnly)
    }

    /// "the size slider in the grid's header sets it, from 180 points to the width at which two cells fill a row of
    /// the grid as it stands, 212 at first, and so do a pinch on the grid, the slider's arrow keys while it has the
    /// focus, and View ▸ Larger Cues (⌘+, or ⌘= without Shift, ...) and Smaller Cues (⌘−), each a quarter larger or
    /// smaller, as far as the range allows" (the top corrected 2026-12-06 on Adam's word after his try: "the slider
    /// should max out at the width of 2 cues"; the keys tested in `EntryTests`).
    func test_theSliderAPinchAndTheMenusSetTheSize() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        rig.view.layoutSubtreeIfNeeded()
        let top = CueTileSize.largest(gridWidth: Double(grid.scroll.contentSize.width))
        XCTAssertEqual(rig.model.largestCueWidth, top)
        XCTAssertEqual(grid.size.doubleValue, 212)
        XCTAssertEqual(grid.size.minValue, 180)
        XCTAssertEqual(grid.size.maxValue, top, "the slider's top: two cells a row of the grid")
        XCTAssertEqual(grid.size.accessibilityLabel(), "Cue size")
        XCTAssertEqual(grid.size.accessibilityValueDescription(), "212 points wide")
        grid.size.doubleValue = 300
        _ = grid.size.sendAction(grid.size.action, to: grid.size.target)
        XCTAssertEqual(rig.model.settings.cueWidth, 300)
        XCTAssertEqual(grid.size.accessibilityValueDescription(), "300 points wide", "VoiceOver's value follows")
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(grid.document.cells.allSatisfy { $0.frame.width == 300 })
        rig.model.pinchCues(by: 0.1)
        XCTAssertEqual(rig.model.settings.cueWidth, 330)
        rig.model.largerCues()
        XCTAssertEqual(rig.model.settings.cueWidth, min(413, top))
        XCTAssertEqual(grid.size.doubleValue, min(413, top), "the slider follows the menu")
        rig.model.largerCues()
        XCTAssertEqual(rig.model.settings.cueWidth, top, "as far as the range allows: two a row")
        XCTAssertFalse(rig.model.canEnlargeCues, "Larger Cues is disabled there")
        rig.view.layoutSubtreeIfNeeded()
        let columns = Set(grid.document.cells.filter { $0.section.listUuid == grid.document.cells.first?.section.listUuid }.map(\.frame.minX))
        XCTAssertEqual(columns.count, 2, "two cells a row")
        rig.model.smallerCues()
        XCTAssertEqual(rig.model.settings.cueWidth, (top / 1.25).rounded())
        // The slider's arrow keys step it, as a slider's do; the range holds it.
        grid.size.doubleValue = 1000
        _ = grid.size.sendAction(grid.size.action, to: grid.size.target)
        XCTAssertEqual(rig.model.settings.cueWidth, top)
        // Reset Layout puts back 212 and full pictures.
        rig.model.change { $0.changesOnly = true }
        rig.model.resetLayout()
        XCTAssertEqual(rig.model.settings.cueWidth, 212)
        XCTAssertFalse(rig.model.settings.changesOnly)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(grid.size.doubleValue, 212)
    }

    /// "When the window or a column's divider narrows the grid below two cells a row of the size chosen, the cells
    /// shrink to fit two a row, and the size chosen comes back as the grid widens again; `view.json` keeps the size
    /// chosen."
    func test_aNarrowerGridShowsTwoARowAndTheSizeChosenComesBack() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        rig.view.layoutSubtreeIfNeeded()
        let wide = rig.model.largestCueWidth
        rig.model.setCueWidth(wide)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(grid.document.cells.allSatisfy { $0.frame.width == CGFloat(wide) })
        // The right column widened to its most: the grid narrows by a hundred points.
        rig.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.max }
        rig.view.layoutSubtreeIfNeeded()
        let narrow = rig.model.largestCueWidth
        XCTAssertLessThan(narrow, wide)
        XCTAssertEqual(narrow, CueTileSize.largest(gridWidth: Double(grid.scroll.contentSize.width)))
        XCTAssertTrue(grid.document.cells.allSatisfy { $0.frame.width == CGFloat(narrow) }, "two a row of the narrower grid")
        XCTAssertEqual(rig.model.settings.cueWidth, wide, "the size chosen is kept")
        XCTAssertEqual(grid.size.doubleValue, narrow, "the slider shows the width shown, at its top")
        XCTAssertEqual(grid.size.maxValue, narrow)
        XCTAssertFalse(rig.model.canEnlargeCues)
        // Back again: the size chosen comes back.
        rig.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.standard }
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(grid.document.cells.allSatisfy { $0.frame.width == CGFloat(wide) })
        XCTAssertEqual(grid.size.doubleValue, wide)
    }

    /// Spec 10 §4, "Spacing" — the header's row 12 from the panel's top and sides; "the controls of a row 8 apart,
    /// groups of controls 12": the search field, then the size slider and View, which go together; all on one middle.
    func test_theHeadersRowKeepsTheSpacingRule() throws {
        let rig = try Rig()
        rig.model.change { $0.changesOnly = true }
        rig.view.layoutSubtreeIfNeeded()
        let grid = rig.view.grid
        XCTAssertEqual(grid.view.frame.maxX, grid.bounds.width - 12)
        XCTAssertEqual(grid.view.frame.minY, 12)
        XCTAssertEqual(grid.size.frame.maxX + 8, grid.view.frame.minX, "the slider 8 before View")
        XCTAssertEqual(grid.search.frame.maxX + 12, grid.size.frame.minX, "the search field 12 before the slider")
        XCTAssertEqual(grid.changesTag.frame.minX, grid.detail.frame.maxX + 8, "the tag 8 after the count")
        for control in [grid.search, grid.size, grid.view, grid.changesTag] as [NSView] {
            XCTAssertEqual(control.frame.midY, grid.view.frame.midY, accuracy: 0.5, "\(type(of: control)) on the row's middle")
        }
    }
}
