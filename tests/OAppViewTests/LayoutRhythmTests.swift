import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §4, "Spacing", and §7, as corrected 2026-12-06 on Adam's word after his look at Area 22's brief ("the
/// spacing around elements is all over the place, the border around next above and below is not at all even, the
/// transport looks way to different when its in multi channel vs single"; Next to "fill the space and then hold splits
/// it"): every panel of the right column holds its content 12 points from each of its edges; the controls of a row share
/// its middle and its height; Next fills its row, and Hold, when it shows, takes half of it; the Transport tab keeps one
/// layout in every state, with what doesn't apply disabled rather than gone.
@MainActor
final class LayoutRhythmTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private let inset = Kit.Space.regular

    /// A rig in a window tall enough that the tabbed panel is open (Spec 10 §4: from 1000 points).
    private func tall() throws -> Rig {
        let rig = try Rig()
        rig.view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        settle(rig)
        return rig
    }

    private func settle(_ rig: Rig) {
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
    }

    private func live(armedInMs: Int?) throws -> [String: JSONValue] {
        var live = try XCTUnwrap(try ShowWindowTests.Rig.load("state").items("events")?.compactMap(\.objectValue).first { $0.text("topic") == "live" })
        if let armedInMs {
            live["armed"] = .object(["item": live["item"] ?? .null, "cue": .string("33cc0000-0000-4000-8000-000000000003"),
                                     "position": .object(["item": .number(2), "cue": .number(3)]), "inMs": .number(Double(armedInMs))])
        } else {
            live["armed"] = .null
        }
        return live
    }

    /// A view's frame in a panel's own space.
    private func rect(_ view: NSView, in panel: NSView) -> NSRect { view.convert(view.bounds, to: panel) }

    // MARK: - The next row

    /// "the border around next above and below is not at all even": 12 points over the first row and under the last.
    func test_theNextRowHoldsItsTwoRowsTwelveFromEveryEdge() throws {
        let rig = try tall()
        let row = rig.view.nextRow
        let w = row.bounds.width, h = row.bounds.height
        XCTAssertEqual(row.last.frame.minX, inset)
        XCTAssertEqual(row.last.frame.minY, inset, "12 over the buttons")
        XCTAssertEqual(row.next.frame.minY, inset)
        XCTAssertEqual(row.next.frame.maxX, w - inset, "Next fills the row to its far edge")
        XCTAssertEqual(row.next.frame.minX, row.last.frame.maxX + Kit.Space.small)
        // The go-to field and its line, on the row under the buttons.
        XCTAssertEqual(row.goTo.frame.minX, inset, "the go-to field under Last")
        XCTAssertEqual(row.goTo.frame.minY, row.last.frame.maxY + Kit.Space.small)
        XCTAssertEqual(row.goTo.frame.height, Kit.Height.regular)
        XCTAssertEqual(row.goTo.frame.maxY, h - inset, "12 under the last row, as over the first")
        XCTAssertEqual(row.line.frame.minX, row.goTo.frame.maxX + Kit.Space.small)
        XCTAssertEqual(row.line.frame.maxX, w - inset)
        XCTAssertEqual(row.line.frame.midY, row.goTo.frame.midY, accuracy: 0.5, "the line on the field's middle")
        XCTAssertEqual(h, inset + Kit.Height.large + Kit.Space.small + Kit.Height.regular + inset)
    }

    /// "have it fill the space and then hold splits it".
    func test_nextFillsItsRowAndHoldTakesHalfOfItWhenItShows() throws {
        let rig = try tall()
        let row = rig.view.nextRow
        let w = row.bounds.width
        XCTAssertTrue(row.hold.isHidden)
        rig.store.apply(event: "live", try live(armedInMs: 8_600), now: rig.clock.now)
        settle(rig)
        XCTAssertFalse(row.hold.isHidden)
        XCTAssertEqual(row.next.frame.minX, row.last.frame.maxX + Kit.Space.small)
        XCTAssertEqual(row.hold.frame.minX, row.next.frame.maxX + Kit.Space.small)
        XCTAssertEqual(row.hold.frame.maxX, w - inset)
        XCTAssertEqual(row.next.frame.width, row.hold.frame.width, accuracy: 0.5, "Hold takes half of Next's space")
        XCTAssertEqual(row.hold.frame.minY, row.next.frame.minY)
        XCTAssertEqual(row.hold.frame.height, row.next.frame.height)
        rig.store.apply(event: "live", try live(armedInMs: nil), now: rig.clock.now)
        settle(rig)
        XCTAssertTrue(row.hold.isHidden)
        XCTAssertEqual(row.next.frame.maxX, w - inset, "and Next fills the row again")
    }

    // MARK: - The Transport tab

    /// "the transport looks way to different when its in multi channel vs single": the same rows at the same places in
    /// every state, with what doesn't apply disabled.
    func test_theTransportTabKeepsOneLayoutInEveryState() throws {
        let rig = try tall()
        let tabs = rig.view.tabs
        tabs.show(.transport)
        let transport = tabs.transport
        func rows() -> [String: NSRect] {
            settle(rig)
            transport.layoutSubtreeIfNeeded()
            let buttons = transport.shownControls.filter { !$0.isHidden && $0.superview === transport && !transport.ending.segments.contains($0) && $0 !== transport.clearLine }
            let row = buttons.map(\.frame).reduce(buttons.first?.frame ?? .zero) { $0.union($1) }
            return ["title": transport.header.frame, "scrubber": transport.scrubber.frame, "elapsed": transport.elapsed.frame,
                    "remaining": transport.remaining.frame, "atEnd": transport.atEnd.frame, "ending": transport.ending.frame,
                    "clear": transport.clearLine.frame, "buttons": NSRect(x: 0, y: row.minY, width: 0, height: row.height)]
        }
        rig.model.selectOnly(1)
        let one = rows()
        XCTAssertFalse(transport.scrubber.isHidden)
        rig.model.selectAll()
        let several = rows()
        for key in one.keys.sorted() {
            XCTAssertEqual(several[key], one[key], "\(key): the same place with several channels")
        }
        for view in [transport.header, transport.scrubber, transport.elapsed, transport.remaining, transport.atEnd, transport.ending,
                     transport.clearLine] as [NSView] {
            XCTAssertFalse(view.isHidden, "\(type(of: view)) stays with several channels")
        }
        XCTAssertFalse(transport.clearLine.isEnabled, "no one clear with several channels")
        XCTAssertEqual(transport.clearLine.title, "–")
        XCTAssertFalse(transport.scrubber.isEnabled, "no one position to seek with several channels")
        XCTAssertTrue(transport.ending.segments.allSatisfy { !$0.isEnabled }, "no one end behavior with several")
        rig.model.selectNone()
        let none = rows()
        for key in ["title", "scrubber", "atEnd", "ending", "clear", "buttons"] {
            XCTAssertEqual(none[key], one[key], "\(key): the same place with nothing to play")
        }
        XCTAssertEqual(transport.header.stringValue, Strings.text(.transportNone))

        // One height and one middle for every button of the row; the secondary ones square.
        for state in ["one", "several"] {
            if state == "one" { rig.model.selectOnly(1) } else { rig.model.selectAll() }
            settle(rig)
            let buttons = transport.shownControls.filter { !transport.ending.segments.contains($0) && $0 !== transport.clearLine }
            XCTAssertGreaterThanOrEqual(buttons.count, 4)
            for button in buttons {
                XCTAssertEqual(button.frame.height, Kit.Height.large, "\(state): \(button.title) at the row's height")
                XCTAssertEqual(button.frame.midY, buttons[0].frame.midY, accuracy: 0.5, "\(state): \(button.title) on the row's middle")
                if button.style != .strong { XCTAssertEqual(button.frame.width, Kit.Height.large, "\(state): \(button.title) square") }
            }
        }
    }

    /// The rows of the Transport tab: 12 apart, the first 12 under the tab bar, the edges at the panel's 12.
    func test_theTransportTabsRowsStandTwelveApart() throws {
        let rig = try tall()
        let tabs = rig.view.tabs
        tabs.show(.transport)
        rig.model.selectOnly(1)
        settle(rig)
        let transport = tabs.transport
        let title = rect(transport.header, in: tabs)
        let scrubberRow = rect(transport.scrubber, in: tabs)
        let buttons = transport.shownControls.filter { !transport.ending.segments.contains($0) && $0 !== transport.clearLine }.map { rect($0, in: tabs) }
        let row = buttons.reduce(buttons[0]) { $0.union($1) }
        let ending = rect(transport.ending, in: tabs)
        let clear = rect(transport.clearLine, in: tabs)
        // Through the panel's scroll view, which keeps its content on the screen's pixels: half a point either way.
        XCTAssertEqual(title.minY, rect(tabs.bar, in: tabs).maxY + inset, accuracy: 0.5, "the first row 12 under the tab bar")
        XCTAssertEqual(scrubberRow.minY, title.maxY + inset, accuracy: 0.01)
        XCTAssertEqual(row.minY, scrubberRow.maxY + inset, accuracy: 0.01)
        XCTAssertEqual(ending.minY, row.maxY + inset, accuracy: 0.01)
        XCTAssertEqual(rect(transport.elapsed, in: tabs).minX, inset, "the times at the panel's edges")
        XCTAssertEqual(rect(transport.remaining, in: tabs).maxX, tabs.bounds.width - inset)
        XCTAssertEqual(rect(transport.atEnd, in: tabs).minX, inset, "At the end at the panel's left edge, under the time played")
        XCTAssertEqual(ending.maxX, tabs.bounds.width - inset, "its control to the far edge")
        let segments = transport.ending.segments.map(\.frame)
        XCTAssertEqual(segments.last?.maxX ?? 0, transport.ending.bounds.width - Kit.Space.well, accuracy: 0.5, "its segments share its width")
        XCTAssertEqual(row.midX, tabs.bounds.width / 2, accuracy: 0.5, "the buttons in the middle")
        // Spec 10 §7 as corrected 2026-12-08 (Area 27) — the clear's line, "under the segmented control, a row with no
        // label, a button drawn as a pop-up across the tab".
        XCTAssertEqual(clear.minY, ending.maxY + inset, accuracy: 0.01, "the clear's line 12 under the end action")
        XCTAssertEqual(clear.height, Kit.Height.regular)
        XCTAssertEqual(clear.minX, inset, "across the tab")
        XCTAssertEqual(clear.maxX, tabs.bounds.width - inset)
        XCTAssertEqual(TabsView.defaultHeight, clear.maxY + inset, accuracy: 0.5, "the panel starts 12 under its last row")
    }

    // MARK: - The panels' edges

    /// Every panel of the right column holds its content 12 from each edge; a borderless button is placed by its words.
    func test_everyRightColumnPanelHoldsItsContentTwelveFromItsEdges() throws {
        let rig = try tall()
        let view = rig.view
        // The preview: the picture, then the row of its picker, feeds and Multiviewer.
        let preview = view.preview
        let picture = try XCTUnwrap(preview.subviews.first { $0.accessibilityRole() == .image })
        XCTAssertEqual(rect(picture, in: preview).minX, inset)
        XCTAssertEqual(rect(picture, in: preview).minY, inset)
        XCTAssertEqual(rect(picture, in: preview).maxX, preview.bounds.width - inset)
        XCTAssertEqual(rect(preview.picker, in: preview).minX, inset)
        XCTAssertEqual(rect(preview.picker, in: preview).maxY, preview.bounds.height - inset)
        let multiviewer = preview.multiviewer
        XCTAssertEqual(multiviewer.convert(multiviewer.wordsFrame, to: preview).maxX, preview.bounds.width - inset, accuracy: 0.5,
                       "Multiviewer's words end at the picture's edge")
        // The tabbed panel: its bar 12 from the top and sides.
        let tabs = view.tabs
        XCTAssertEqual(rect(tabs.bar, in: tabs).minX, inset)
        XCTAssertEqual(rect(tabs.bar, in: tabs).minY, inset)
        XCTAssertEqual(rect(tabs.collapse, in: tabs).maxX, tabs.bounds.width - inset)
        XCTAssertEqual(rect(tabs.collapse, in: tabs).midY, rect(tabs.bar, in: tabs).midY, accuracy: 0.5)
        XCTAssertEqual(tabs.bar.frame.height, Kit.Height.regular, "the tab bar a regular segmented control")
        // The strip: Clear All 12 from the top and left, Clear Selected 12 from the right; All's words at the left edge.
        let strip = view.strip
        XCTAssertEqual(rect(strip.clearAll, in: strip).minX, inset)
        XCTAssertEqual(rect(strip.clearAll, in: strip).minY, inset)
        XCTAssertEqual(rect(strip.clearSelected, in: strip).maxX, strip.bounds.width - inset)
        XCTAssertEqual(strip.all.convert(strip.all.wordsFrame, to: strip).minX, inset, accuracy: 0.5, "All's words under Clear All's edge")
        XCTAssertEqual(rect(strip.view, in: strip).maxX, strip.bounds.width - inset)
        let firstCell = try XCTUnwrap(strip.cells.first)
        XCTAssertEqual(rect(firstCell, in: strip).minX, inset)
        XCTAssertEqual(rect(firstCell, in: strip).maxX, strip.bounds.width - inset)
    }

    /// The tabbed panel folded to its bar keeps 12 over and under it.
    func test_theFoldedTabbedPanelKeepsTwelveAroundItsBar() throws {
        let rig = try tall()
        let tabs = rig.view.tabs
        rig.model.change { $0.tabbedPanelCollapsed = true }
        settle(rig)
        XCTAssertEqual(tabs.frame.height, TabsView.collapsedHeight)
        XCTAssertEqual(rect(tabs.bar, in: tabs).minY, inset)
        XCTAssertEqual(rect(tabs.bar, in: tabs).maxY, tabs.bounds.height - inset)
    }
}
