import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §4 as rewritten 2026-12-05 (Area 22), "Nothing moves under the pointer" and "The right column is four
/// panels", with §7 as corrected that day; Spec 10 §18, Area 22 — "the strip's frame stays the same when a tab is
/// switched, the Transport tab changes state, Hold or Clear Popups comes or goes, or the line that says why shows; the
/// next row is as tall as its contents; the tabbed panel's divider sets its height and `view.json` keeps it".
@MainActor
final class RightColumnLookTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// A rig in a window tall enough that the tabbed panel is open (Spec 10 §4: from 1000 points).
    private func tall() throws -> Rig {
        let rig = try Rig()
        rig.view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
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

    func test_theStripAndClearAllStayWhereTheyAreWhateverTheColumnShows() throws {
        let rig = try tall()
        let view = rig.view
        let strip = view.strip
        let top = strip.frame.minY
        let clearAll = strip.clearAll.convert(strip.clearAll.bounds, to: view)
        func check(_ what: String) {
            settle(rig)
            XCTAssertEqual(strip.frame.minY, top, "the strip stays (\(what))")
            XCTAssertEqual(strip.clearAll.convert(strip.clearAll.bounds, to: view), clearAll, "Clear All stays (\(what))")
        }
        for tab in TabsView.Tab.allCases {
            view.tabs.show(tab)
            check("the \(tab) tab")
        }
        view.tabs.show(.transport)
        rig.model.selectNone()
        check("Transport, nothing selected")
        rig.model.selectOnly(1)
        check("Transport, one channel")
        rig.model.selectAll()
        check("Transport, several channels")
        // Hold comes while a trigger is armed, taking half of Next's room (Adam, 2026-12-06); the go-to field stays.
        let goTo = view.nextRow.goTo.frame
        rig.store.apply(event: "live", try live(armedInMs: 8_600), now: rig.clock.now)
        check("Hold showing")
        XCTAssertFalse(view.nextRow.hold.isHidden)
        XCTAssertEqual(view.nextRow.goTo.frame, goTo, "the go-to field doesn't move when Hold comes")
        rig.store.apply(event: "live", try live(armedInMs: nil), now: rig.clock.now)
        check("Hold gone")
        // The line that says why nothing happened.
        view.nextRow.next.press()
        rig.answers.last?(.result(CommandOutcome(kind: .noop)))
        XCTAssertNotNil(rig.model.why)
        check("the why line showing")
        // Clear Popups, beside Clear All while a popup is set (the recorded state has one), in a place kept for it.
        XCTAssertFalse(strip.clearPopups.isHidden, "the recorded state has a popup up")
        let clearSelected = strip.clearSelected.frame
        rig.store.apply(event: "popups", try XCTUnwrap(try ShowWindowTests.Rig.load("events")["popups.cleared"]?.objectValue), now: rig.clock.now)
        check("Clear Popups gone")
        XCTAssertTrue(strip.clearPopups.isHidden)
        XCTAssertEqual(strip.clearSelected.frame, clearSelected, "nothing in the header moves")
    }

    /// Spec 10 §7 as corrected 2026-12-06 — "Last and Next on the first row ...; the go-to field and the line beside it
    /// on the second ...; 12 points from every edge of the panel"; nothing else sits between it and the tabbed panel.
    func test_theNextRowIsAsTallAsItsTwoRows() throws {
        let rig = try tall()
        let row = rig.view.nextRow
        XCTAssertEqual(row.next.frame.height, Kit.Height.large)
        XCTAssertEqual(row.last.frame.height, Kit.Height.large)
        XCTAssertEqual(row.frame.height, Kit.inset + Kit.Height.large + Kit.controlGap + Kit.Height.regular + Kit.inset, "12 + 40 + 8 + 28 + 12")
        XCTAssertEqual(rig.view.tabs.frame.minY, row.frame.maxY + 4, "the tabbed panel 4 points under it: no band")
        XCTAssertEqual(row.next.style, .strong, "Next is a strong button (Spec 10 §4)")
        XCTAssertEqual(row.hold.frame.height, Kit.Height.large)
    }

    /// Spec 10 §4 — "The right column is four panels, as edit mode's monitors are: the preview, the next row, the tabbed
    /// panel and the strip, each with its own edge, 4 points apart."
    func test_theRightColumnIsFourPanelsFourPointsApart() throws {
        let rig = try tall()
        let view = rig.view
        let parts: [Surface] = [view.preview, view.nextRow, view.tabs, view.strip]
        for part in parts {
            XCTAssertEqual(part.fill, Palette.panel, "\(type(of: part)): the panel fill")
            XCTAssertEqual(part.radius, Kit.Corner.regular, "\(type(of: part)): 6-point corners")
            XCTAssertNotNil(part.outline, "\(type(of: part)): its own edge")
            XCTAssertEqual(part.frame.minX, view.preview.frame.minX)
            XCTAssertEqual(part.frame.width, view.preview.frame.width)
        }
        for (upper, lower) in zip(parts, parts.dropFirst()) {
            XCTAssertEqual(lower.frame.minY - upper.frame.maxY, 4, "\(type(of: upper)) to \(type(of: lower))")
        }
    }

    /// Area 22, the right column's divider — the panels a divider resizes, which draw nothing but their fill, corners and
    /// edge, are drawn by their layers in the running app, so a step repaints none of them.
    func test_theRunningAppDrawsThePlainPanelsThroughTheirLayers() throws {
        Surface.layersDraw = true
        defer { Surface.layersDraw = false }
        let rig = try tall()
        let view = rig.view
        for part in [view.preview, view.nextRow, view.tabs, view.strip, view.grid] as [Surface] {
            XCTAssertTrue(part.wantsUpdateLayer, "\(type(of: part))")
            part.updateLayer()
            XCTAssertEqual(part.layer?.backgroundColor, Palette.panel.cgColor, "\(type(of: part))")
            XCTAssertEqual(part.layer?.cornerRadius, Kit.Corner.regular)
            XCTAssertEqual(part.layer?.borderWidth, 1)
        }
        XCTAssertFalse(view.pool.wantsUpdateLayer, "the pool draws its own content")
        Surface.layersDraw = false
        XCTAssertFalse(view.strip.wantsUpdateLayer, "offscreen pictures paint every surface")
    }

    /// Spec 10 §7 as corrected — "the divider between it and the strip sets it, dragging as the other dividers do ...,
    /// and `view.json` keeps it"; "it starts at the Transport tab's height with one channel. A tab taller than the panel
    /// scrolls inside it."
    func test_theTabbedPanelsHeightIsSetByItsDividerAndKept() throws {
        let rig = try tall()
        let view = rig.view
        XCTAssertNil(rig.model.settings.tabsHeight, "the default: the Transport tab's height with one channel")
        let start = view.tabs.frame.height
        XCTAssertEqual(start, TabsView.defaultHeight)
        let top = view.strip.frame.minY
        view.tabsDivider.drag(by: 40)
        settle(rig)
        XCTAssertEqual(view.tabs.frame.height, start + 40, "dragged down 40 points")
        XCTAssertEqual(view.strip.frame.minY, top + 40, "the strip gives the room")
        XCTAssertEqual(rig.model.settings.tabsHeight, Double(start + 40), "kept for view.json")
        view.tabsDivider.drag(by: -2_000)
        settle(rig)
        XCTAssertEqual(view.tabs.frame.height, TabsView.leastHeight, "no smaller than the tab bar and two rows of tiles")
        view.tabsDivider.drag(by: 4_000)
        settle(rig)
        XCTAssertGreaterThanOrEqual(view.strip.frame.height, StripView.leastHeight, "the strip keeps its header and one cell")
        // The Popups tab is taller than the panel: it scrolls inside, and the panel keeps its height.
        view.tabsDivider.drag(by: -4_000)
        settle(rig)
        view.tabs.show(.popups)
        settle(rig)
        XCTAssertEqual(view.tabs.frame.height, TabsView.leastHeight)
        XCTAssertGreaterThan(view.tabs.contentHeight, view.tabs.frame.height - TabsView.barHeight, "the tab's rows run past the panel")
        XCTAssertTrue(view.tabs.scrolls, "and scroll inside it")
    }
}
