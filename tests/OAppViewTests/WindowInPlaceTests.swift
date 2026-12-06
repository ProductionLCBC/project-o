import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §7, the right column, and Area 20's stage 3 (Adam's order of
/// 2026-12-05): "the window in place". The tabbed panel is drawn once for a
/// change, and lets go of what an earlier drawing held.
@MainActor
final class WindowInPlaceTests: XCTestCase {
    typealias Rig = ShowWindowTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// The plan's stop-1 finding (Area 20) — "each remake also leaks one object per popup slot": the Popups tab's
    /// clear-after menus each kept a target that no redraw let go. Since Area 22 each is §4's picker button whose menu
    /// items hold their own actions, so a redraw keeps no target at all.
    func test_redrawingThePopupsTabKeepsNoMenuTargetBehind() throws {
        // Tall enough that the tabbed panel is open (Spec 10 §7: under a thousand points it is its bar).
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        rig.view.layoutSubtreeIfNeeded()
        let tabs = rig.view.tabs
        tabs.show(.popups)
        let slots = rig.model.store.catalog?.settings?.popups ?? 0
        XCTAssertGreaterThan(slots, 0)
        let kept = tabs.keptTargets
        for _ in 0..<5 { tabs.refresh() }
        XCTAssertEqual(tabs.keptTargets, kept, "however often it is drawn")
        XCTAssertEqual(kept, 0)
    }

    /// Spec 10 §7, "The preview" — each stack keeps its tile through a report, a blackout shows on it in place, and
    /// the multiviewer's tiles equal those built fresh.
    func test_thePreviewKeepsItsTilesInPlace() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        rig.view.layoutSubtreeIfNeeded()
        let preview = rig.view.preview
        func tiles() -> [ObjectIdentifier] { preview.subviews.filter { $0.accessibilityRole() == .image }.map(ObjectIdentifier.init) }
        let before = tiles()
        XCTAssertEqual(before.count, 1)
        rig.store.apply(event: "channels", try XCTUnwrap(try Rig.load("events")["channels.empty"]?.objectValue), now: rig.model.now)
        XCTAssertEqual(tiles(), before, "the same tile after a report")
        rig.model.change { $0.multiviewer = true }
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(preview.shownStacks, (rig.store.catalog?.stacks ?? []).map(\.number).sorted())
        XCTAssertTrue(tiles().contains(before[0]), "the stack shown before keeps its tile")
        let fresh = PreviewView(model: rig.model, mach: nil)
        fresh.frame = preview.frame
        fresh.refresh()
        fresh.layoutSubtreeIfNeeded()
        func described(_ view: PreviewView) -> [String] {
            view.subviews.filter { $0.accessibilityRole() == .image }.map { tile in
                "\(tile.frame)|\(tile.accessibilityLabel() ?? "")|\((tile as? Surface)?.outline == nil)|"
                    + tile.subviews.compactMap { ($0 as? NSTextField).map { "\($0.stringValue) \($0.isHidden)" } }.joined(separator: ",")
            }
        }
        XCTAssertEqual(described(preview), described(fresh))
    }

    /// Area 20 — "the layout stops redrawing the top bar and right column": a channel's reports lay the window out, and
    /// neither the window's ground with the right column's panel nor the top bar's own surface is drawn again for them.
    /// On the benchmark's window, which is ordered in, so what is marked to draw can be read.
    func test_aChannelsReportDrawsNeitherTheGroundNorTheTopBarAgain() throws {
        let bench = try Bench(counts: LongSunday.small)
        defer { bench.stop() }
        try bench.goLive()
        bench.settle()
        bench.captureSecond()
        let channels = bench.captured.filter { $0.topic == "channels" }
        XCTAssertFalse(channels.isEmpty, "a clip plays, so a second sends its channel's position")
        bench.display()
        for message in channels { bench.session?.receive(message.incoming) }
        bench.view.layoutSubtreeIfNeeded()
        let marked = bench.marked()
        XCTAssertFalse(marked.contains("ShowWindowView"), "\(marked)")
        XCTAssertFalse(marked.contains("TopBarView"), "\(marked)")
    }

    /// Spec 10 §7 as corrected 2026-12-05 (Area 22) — "switching tabs, a change of the Transport tab's state and the
    /// panel's own content never move the strip or Clear All". Adam's try of that day found the strip moving late when
    /// the taller Transport tab came in (Area 20 made it move at once); Area 22 keeps it still.
    func test_theStripStaysPutWhicheverTabShows() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        rig.model.selectOnly(1)
        rig.view.layoutSubtreeIfNeeded()
        let tabs = rig.view.tabs
        let strip = rig.view.strip
        tabs.show(.clears)
        rig.view.layoutSubtreeIfNeeded()
        let top = strip.frame.minY
        let height = tabs.frame.height
        for tab in [TabsView.Tab.transport, .clears, .popups, .macros, .transport] {
            tabs.show(tab)
            rig.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(tabs.frame.height, height, "\(tab): one height for every tab")
            XCTAssertEqual(strip.frame.minY, top, "\(tab): the strip stays where it is")
        }
    }

    /// Spec 10 §18, Area 22 — "The right column's divider: a step lays out only the center and the right column, places
    /// no cue cell again while the grid keeps its column count, and redraws neither the whole window nor edit mode's
    /// regions". Area 20's review found a step at 16.6 ms against its 16 ms target, much of it these.
    func test_aStepOfTheRightColumnsDividerLaysOutOnlyWhatItMoves() throws {
        let bench = try Bench(counts: LongSunday.small)
        defer { bench.stop() }
        try bench.goLive()
        bench.settle()
        let view = bench.view
        view.layoutSubtreeIfNeeded()
        bench.display()
        let modes = view.placements
        let document = view.grid.document
        let cells = document.placements
        let columns = GridDocument.columns(width: document.frame.width, cellWidth: CueCellView.width(settings: bench.model.settings))
        let divider = view.rightDivider
        divider.onBegin?()
        for step in 1...3 {
            divider.onDrag?(CGFloat(-step))
            view.layoutSubtreeIfNeeded()
            let marked = bench.marked()
            XCTAssertEqual(view.placements, modes, "step \(step): no region shown or hidden again")
            if GridDocument.columns(width: document.frame.width, cellWidth: CueCellView.width(settings: bench.model.settings)) == columns {
                XCTAssertEqual(document.placements, cells, "step \(step): no cue cell placed again while the columns stay")
            }
            XCTAssertFalse(marked.contains("ShowWindowView"), "step \(step): the whole window isn't drawn again: \(marked)")
            for region in ["WorkspaceView", "BrowserView", "InspectorView", "PreviewPanelView", "ProgramPanelView"] {
                XCTAssertFalse(marked.contains(region), "step \(step): edit mode's \(region) is left alone")
            }
            bench.display()
        }
        divider.onEnd?()
        // A width that changes the column count does place the cells again.
        bench.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.max }
        view.layoutSubtreeIfNeeded()
        bench.model.resize { $0.rightColumnWidth = ViewSettings.rightWidth.min }
        view.layoutSubtreeIfNeeded()
        if GridDocument.columns(width: document.frame.width, cellWidth: CueCellView.width(settings: bench.model.settings)) != columns {
            XCTAssertGreaterThan(document.placements, cells, "a new column count places them")
        }
    }

    /// The hosted runner's failure of 8b0e524: a grid first laid out at no width gave a header a negative width, AppKit
    /// moved its origin to make the frame whole, and a later width that kept the columns widened it from there. Its
    /// headers stand at the margin whatever width came first.
    func test_aGridFirstLaidOutAtNoWidthPlacesItsHeadersAtTheMargin() throws {
        let rig = try Rig()
        let document = rig.view.grid.document
        document.arrange(width: 0, contentChanged: true)
        document.arrange(width: 800)
        XCTAssertFalse(document.headers.isEmpty)
        for (view, _) in document.headers {
            XCTAssertEqual(view.frame.minX, GridDocument.margin, "at the margin")
            XCTAssertEqual(view.frame.width, 800 - 2 * GridDocument.margin)
        }
    }

    /// The panel's fold set to what it is already doesn't draw the tab again; the window draws it once per change.
    func test_theTabIsDrawnOncePerChange() throws {
        // Tall enough that the tabbed panel is open (Spec 10 §7: under a thousand points it is its bar).
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        rig.view.layoutSubtreeIfNeeded()
        let tabs = rig.view.tabs
        tabs.show(.clears)
        let before = tabs.controls
        XCTAssertFalse(before.isEmpty)
        let fold = tabs.isCollapsed
        tabs.isCollapsed = fold
        XCTAssertTrue(tabs.controls.elementsEqual(before, by: ===), "the same fold draws nothing")
        // A change the right column hears draws the tab: the Clears tiles follow what the channels hold.
        rig.store.apply(event: "channels", try XCTUnwrap(try Rig.load("events")["channels.empty"]?.objectValue), now: rig.model.now)
        XCTAssertFalse(tabs.controls.elementsEqual(before, by: ===), "drawn for the change")
    }
}
