import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// What VoiceOver would find wrong in a view: Spec 10 §15, "Every control
/// has a label and its state".
@MainActor
enum Audit {
    /// Each visible control or accessibility element under `view` that has no label, by its type.
    static func unlabeled(in view: NSView) -> [String] {
        var found: [String] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else { return }
            // The editor AppKit puts in a field while it is typed in reads as that field, which has the label.
            if (view as? NSTextView)?.isFieldEditor == true { return }
            // A line of text reads itself, and a scroll area is not a control: everything else VoiceOver stops on needs a label.
            let isStaticText = (view as? NSTextField).map { !$0.isEditable } ?? false
            let isContainer = view is NSScrollView || view is NSScroller || view is NSClipView
            if view.isAccessibilityElement(), !isStaticText, !isContainer {
                let label = view.accessibilityLabel() ?? (view as? NSButton)?.title ?? (view as? NSTextField)?.placeholderString ?? ""
                if label.isEmpty { found.append("\(type(of: view))") }
            }
            for subview in view.subviews { walk(subview) }
        }
        walk(view)
        return found
    }

    /// Whether AppKit would draw this label cut short with an ellipsis in
    /// the frame it has. The answer is AppKit's own (the frame its cell says
    /// it would need to show everything), not the measure the layout used,
    /// so a layout that measures wrongly can't pass itself.
    static func isCutOff(_ label: NSTextField) -> Bool {
        guard !label.stringValue.isEmpty, let cell = label.cell else { return false }
        return !cell.expansionFrame(withFrame: label.bounds, in: label).isEmpty
    }

    /// Every visible view of a type under `view`.
    static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else { return }
            if let match = view as? T { found.append(match) }
            for subview in view.subviews { walk(subview) }
        }
        walk(view)
        return found
    }
}

/// Spec 10 §4–§8 — the show-mode window laid out with no screen, over a
/// store fed the engine's recorded answers (`tests/fixtures/api-v1/`).
@MainActor
final class ShowWindowTests: XCTestCase {
    static let sunday = "b1a70000-0000-4000-8000-000000000001"
    static let list7 = "a9f00000-0000-4000-8000-000000000007"

    /// A window, its model and every command it sent.
    @MainActor
    final class Rig {
        let store = ShowStore()
        let model: ShowModel
        let window: MainWindowController
        var sent: [EngineRequest] = []
        var view: ShowWindowView { window.regions }

        init(size: NSSize = NSSize(width: 1440, height: 900)) throws {
            model = ShowModel(store: store, clock: SystemAppClock())
            window = MainWindowController(model: model, mach: nil)
            model.transmit = { [unowned self] request, _ in self.sent.append(request) }
            store.connected(Hello(api: Hello.api, engine: OCore.appVersion, pid: 1, machine: "7a7a", run: "51e2", mach: "org.lcbc.projecto.engine.51e2"))
            store.apply(catalog: try Self.load("catalog"))
            store.apply(media: try Self.load("media"))
            for name in ["list-42", "list-7", "list-local"] { store.apply(list: try Self.load(name)) }
            store.apply(state: try Self.load("state"), now: 0)
            resize(size)
        }

        func resize(_ size: NSSize) {
            view.frame = NSRect(origin: .zero, size: size)
            view.refreshAll()
            view.layoutSubtreeIfNeeded()
        }

        static func load(_ name: String) throws -> [String: JSONValue] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("fixtures/api-v1/\(name).json")
            return try XCTUnwrap(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)).objectValue)
        }

        /// The commands sent, in canonical text, one request each.
        var commands: [[String]] {
            sent.map { request in
                let values = request.fields["commands"]?.arrayValue ?? request.fields["command"].map { [$0] } ?? []
                return values.compactMap { (try? JSONCoding.decode(Command.self, from: $0)).flatMap(CommandText.print) }
            }
        }
    }

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    // MARK: - The regions (Spec 10 §4)

    func test_theWindowHasItsRegionsAtTheSpecsSizes() throws {
        let rig = try Rig()
        let view = rig.view
        // Spec 10 §4 as corrected 2026-11-24 — "Top bar ... 44 points high"; "Both modes draw their regions alike: each a
        // panel with a hairline outline and rounded corners, on the darker ground between panels, 4 points apart".
        XCTAssertEqual(view.topBar.frame.height, 44, "Top bar: 44 points high")
        XCTAssertEqual(view.left.frame.minX, 4, "4 points in from the window's edge")
        XCTAssertEqual(view.left.frame.minY, view.topBar.frame.maxY + 4)
        XCTAssertEqual(view.left.frame.width, 248 - 4 - 2, "Left column: 248 points wide by default, its panel inside the gaps")
        XCTAssertEqual(view.grid.frame.minX, 248 + 2, "4 points apart")
        XCTAssertEqual(view.bounds.width - view.grid.frame.maxX, 380 + 2, "Right column: 380 points wide by default")
        XCTAssertEqual(view.pool.frame.minX, view.grid.frame.minX, "the Media pool panel under the grid")
        XCTAssertEqual(view.pool.frame.minY, view.grid.frame.maxY + 4)
        XCTAssertEqual(view.pool.frame.maxY, view.bounds.height - 4)
        XCTAssertEqual(view.fill, Palette.gut, "the darker ground")
        for panel in [view.left, view.grid, view.pool] as [Surface] {
            XCTAssertEqual(panel.radius, 6)
            XCTAssertEqual(panel.layer?.cornerRadius, 6)
            XCTAssertNotNil(panel.outline, "a hairline outline")
        }
        XCTAssertEqual(view.grid.outline, Palette.hairline, "the grid's outline turns amber only while it browses")
        // Spec 10 §4 as rewritten 2026-12-05 — "The right column is four panels ..., each with its own edge, 4 points apart."
        XCTAssertEqual(view.preview.frame.minX, view.grid.frame.maxX + 4, "the right column's panels stand 4 points from the grid's")
        XCTAssertEqual(view.strip.frame.maxY, view.bounds.height - 4)
        XCTAssertLessThan(view.preview.frame.maxY, view.nextRow.frame.minY + 1, "Preview, next row, tabbed panel, channel strip")
        XCTAssertLessThan(view.nextRow.frame.maxY, view.tabs.frame.minY + 1)
        XCTAssertLessThan(view.tabs.frame.maxY, view.strip.frame.minY + 1)
        XCTAssertGreaterThan(view.strip.frame.height, 150)
    }

    func test_underAThousandPointsTheTabbedPanelIsItsBarAndTheStripTakesTheSpace() throws {
        let rig = try Rig()
        XCTAssertTrue(rig.view.tabs.isCollapsed, "900 points: collapsed whatever the setting says")
        XCTAssertEqual(rig.view.tabs.frame.height, TabsView.collapsedHeight)
        let shortStrip = rig.view.strip.frame.height
        rig.resize(NSSize(width: 1440, height: 1100))
        XCTAssertFalse(rig.view.tabs.isCollapsed, "above that, the setting applies")
        XCTAssertGreaterThan(rig.view.tabs.frame.height, TabsView.barHeight)
        rig.model.change { $0.tabbedPanelCollapsed = true }
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(rig.view.tabs.isCollapsed)
        XCTAssertGreaterThan(rig.view.strip.frame.height, shortStrip)
    }

    // MARK: - The top bar (Spec 10 §8)

    func test_theTopBarSaysWhatIsLiveItsOutputsAndItsTags() throws {
        let rig = try Rig()
        let bar = rig.view.topBar
        XCTAssertEqual(bar.position.stringValue, "Sunday · Great Is Thy Faithfulness · 1 Verse 1")
        XCTAssertEqual(bar.shownOutputs, ["1 Main · stack 1"])
        XCTAssertEqual(bar.shownTags, ["Audio lost", "Popup 1"],
                       "each shown only while it applies: the recorded engine has no audio device, so the output channel 1 routes to is silent")
        XCTAssertTrue(bar.backToLive.isHidden, "Back to Live only while browsing")
        XCTAssertTrue(bar.edit.isEnabled, "Edit in the top bar opens edit mode (Spec 11 §2)")
        XCTAssertTrue(bar.show.isOn)
        XCTAssertTrue(bar.pagePicker.isHidden, "the page picker is edit mode's")
        rig.model.browse(.list(Self.list7))
        XCTAssertFalse(bar.backToLive.isHidden)
        bar.backToLive.press()
        XCTAssertEqual(rig.model.browse.shown, .playlist(Self.sunday))
        bar.activeElsewhere = "Finder"
        XCTAssertEqual(bar.notActive.stringValue, "Project O isn’t the active app: keys are going to Finder. Click here to come back.")
        XCTAssertTrue(bar.position.isHidden, "the whole bar says so")
    }

    // MARK: - The left column (Spec 10 §5)

    func test_theTreesShowThePlaylistsAndTheLibraryAndAClickBrowses() throws {
        let rig = try Rig()
        let left = rig.view.left
        XCTAssertEqual(left.playlists.rows.map(\.title.stringValue), ["Sunday Night", "Sunday"])
        left.playlists.rows[0].onClick?(false)
        XCTAssertEqual(rig.model.browse.shown, .playlist("b1a70000-0000-4000-8000-000000000010"))
        XCTAssertEqual(left.playlists.rows.map(\.title.stringValue), ["Sunday Night", "EVENING", "Great Is Thy Faithfulness", "Doxology", "Great Is Thy Faithfulness",
                                                                    "Sunday"], "one playlist expanded at a time")
        XCTAssertEqual(left.library.rows.map(\.title.stringValue), ["Christmas", "Hymns", "Doxology"])
        left.library.rows[1].onClick?(false)
        XCTAssertEqual(left.library.rows.map(\.title.stringValue), ["Christmas", "Hymns", "Great Is Thy Faithfulness", "Doxology"])
        left.library.rows[3].onClick?(false)
        XCTAssertEqual(rig.model.browse.shown, .list(Self.list7))
        XCTAssertEqual(rig.view.grid.title.stringValue, "Doxology")
        XCTAssertEqual(rig.sent.count, 0, "browsing sends nothing")
    }

    // MARK: - The grid (Spec 10 §6)

    func test_theGridShowsTheLivePlaylistWithTheLiveCueOutlinedAndNoTag() throws {
        let rig = try Rig()
        let grid = rig.view.grid
        XCTAssertEqual(grid.title.stringValue, "Sunday")
        XCTAssertEqual(grid.detail.stringValue.hasSuffix("3 lists"), true)
        XCTAssertEqual(grid.document.cells.count, 9, "four, two and three cues")
        let live = grid.document.cells.filter { $0.outline != nil }
        XCTAssertEqual(live.map(\.cell.label), ["Verse 1"], "a red outline on the live cue")
        XCTAssertEqual(live.first?.outlineWidth, 3, "heavier than any other outline in the grid: Spec 10 §4's 3 points (Area 24)")
        XCTAssertEqual(live.first?.shownTags, [], "and no \"Live\" tag (Adam, 2026-11-17)")
        XCTAssertEqual(live.first?.accessibilityLabel()?.contains("live"), true, "the word is there for VoiceOver: color is never the only signal")
        XCTAssertEqual(grid.document.cells[2].triggerWords, "+8 s · adv 12 s")
        XCTAssertEqual(grid.document.cells[4].section.isLocal, true)
        XCTAssertEqual(Audit.all(ListHeaderView.self, in: grid).map(\.title.stringValue), ["Great Is Thy Faithfulness", "Great Is Thy Faithfulness (Manheim)", "Doxology"])
        XCTAssertEqual(Audit.all(ListHeaderView.self, in: grid)[1].shownTags, ["local"])
        XCTAssertEqual(grid.document.cells[6].shownTags, ["missing"], "mountains.mp4 is missing")
        grid.document.cells[0].layoutSubtreeIfNeeded()
        XCTAssertEqual(grid.document.cells[0].chipPlaces.count, 2, "a chip for each channel the cue changes, drawn by the cell (Areas 20 and 24)")
    }

    func test_aPressOnACueFiresItAndASecondPressDoesNot() throws {
        let rig = try Rig()
        let cell = rig.view.grid.document.cells[1]
        XCTAssertTrue(cell.accessibilityPerformPress())
        XCTAssertEqual(rig.commands, [["item 2 cue 2"]])
        XCTAssertFalse(cell.accessibilityPerformPress(), "within the double-click interval")
        XCTAssertEqual(rig.sent.count, 1)
    }

    func test_browsingTurnsTheGridsEdgeAmberAndItsHeaderSaysSo() throws {
        let rig = try Rig()
        XCTAssertEqual(rig.view.grid.outline, Palette.hairline, "the hairline every panel has (Spec 10 §4)")
        rig.model.browse(.list(Self.list7))
        XCTAssertEqual(rig.view.grid.outline, Palette.browsing)
        XCTAssertEqual(Audit.all(TagView.self, in: rig.view.grid).map(\.text).contains("Browsing"), true)
        XCTAssertEqual(rig.view.grid.detail.stringValue, "3 cues")
        XCTAssertFalse(rig.view.grid.fromLibrary.isHidden)
        XCTAssertEqual(rig.view.grid.fromLibrary.stringValue, "From the library: Next stops at its last cue")
    }

    func test_theViewMenusChoicesChangeWhatACellShows() throws {
        let rig = try Rig()
        let tall = rig.view.grid.document.cells[0].frame.height
        rig.model.change { $0.showsThumbnails = false }
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertLessThan(rig.view.grid.document.cells[0].frame.height, tall, "Compact drops the thumbnails")
        rig.model.change { $0.showsChips = false }
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.view.grid.document.cells.flatMap(\.chipPlaces).count, 0)
    }

    // MARK: - The right column (Spec 10 §7)

    func test_nextLastAndTheGoToFieldSendTheirCommands() throws {
        let rig = try Rig()
        let row = rig.view.nextRow
        XCTAssertTrue(row.next.isEnabled)
        row.next.press()
        row.last.press()
        row.go(to: "3")
        row.go(to: "")
        XCTAssertEqual(rig.commands, [["next"], ["previous"], ["cue 3"]], "Return on an empty field does nothing")
        XCTAssertTrue(row.hold.isHidden, "Hold only while a trigger is armed")
        rig.store.disconnected()
        XCTAssertFalse(row.next.isEnabled)
        XCTAssertEqual(row.next.reason, "The engine is away.")
    }

    func test_theClearsTilesSendTheirCommandsAndLightWhileOn() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        let tabs = rig.view.tabs
        tabs.show(.clears)
        XCTAssertEqual(tabs.controls.map(\.title), ["Clear All", "Blackout Stack 1", "Blackout All", "Mute All Audio", "Reset Channels", "Clear Popups"])
        XCTAssertEqual(tabs.controls.map(\.lit), [.off, .off, .some, .some, .off, .off], "stack 2 is blacked out and audio output 1 muted in the recorded state")
        tabs.controls[0].press()
        tabs.controls[3].press()
        XCTAssertEqual(rig.commands, [["system clearall"], ["audio all mute toggle"]])
    }

    func test_theTransportTabFollowsTheSelection() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        let tabs = rig.view.tabs
        tabs.show(.transport)
        // Spec 10 §7 as corrected 2026-12-06 — with nothing to play, the tab's rows show disabled under "No transport".
        XCTAssertEqual(tabs.labels.map(\.stringValue), ["No transport", "–:––", "–:––", "At the end"])
        rig.model.selectOnly(1)
        // Spec 10 §7 as corrected 2026-11-30 — "Start ..., Back 10 ..., Play or Pause ..., Ahead 10 ... and Stop; then
        // its end behavior as Loop, Hold and Clear".
        // Spec 10 §7 as corrected 2026-12-08 (Area 27) — then the clear's line, under Loop disabled, naming the clear kept.
        XCTAssertEqual(tabs.controls.map(\.title), ["Start", "Back 10 seconds", "Pause", "Ahead 10 seconds", "Stop", "Loop", "Hold", "Clear",
                                                    "Channel’s transition · from 0:01"])
        XCTAssertEqual(tabs.controls[5].isOn, true, "the recorded state's channel 1 loops")
        XCTAssertFalse(tabs.controls[8].isEnabled)
        XCTAssertEqual(tabs.controls[8].reason, "Only a clear has a transition and a start")
        tabs.controls[2].press()
        tabs.controls[6].press()
        tabs.controls[0].press()
        XCTAssertEqual(rig.commands, [["channel 1 pause"], ["channel 1 end hold"], ["channel 1 seek 0:00"]])
    }

    /// Spec 10 §7 as corrected 2026-11-30 — "The tab's controls are made once and updated in place as the engine
    /// reports and the position counts, so a press is never lost to a redraw." Adam's try of 2026-11-30: presses
    /// sometimes did nothing, the tab having been drawn anew four times a second while media played.
    func test_theTransportsControlsOutliveTheClockAndTheEnginesReports() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        let tabs = rig.view.tabs
        tabs.show(.transport)
        rig.model.selectOnly(1)
        let before = tabs.controls
        let scrubber = tabs.transport.scrubber
        for _ in 0..<4 {
            rig.view.tick()
            tabs.refresh()
            rig.view.drawPictures()
        }
        XCTAssertEqual(tabs.controls.count, before.count)
        XCTAssertTrue(zip(before, tabs.controls).allSatisfy { $0 === $1 }, "the same buttons, not new ones")
        XCTAssertTrue(before.allSatisfy { $0.window === rig.view.window }, "still in the window")
        XCTAssertTrue(scrubber === tabs.transport.scrubber)
    }

    /// Spec 10 §7 as corrected 2026-11-30 — "A click on the scrubber moves the head there and sends `channel N seek`;
    /// a drag moves the head and shows the time under it, and sends one seek where it is let go"; "To VoiceOver the
    /// scrubber is a slider, its arrow keys moving five seconds". Channel 1's media is 2000 ms in the recorded state.
    func test_theScrubberSeeksWhereItIsClickedOrLetGo() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        let tabs = rig.view.tabs
        tabs.show(.transport)
        rig.model.selectOnly(1)
        rig.view.layoutSubtreeIfNeeded()
        let scrubber = tabs.transport.scrubber
        XCTAssertGreaterThan(scrubber.bounds.width, 100)
        XCTAssertEqual(scrubber.accessibilityRole(), .slider)
        XCTAssertEqual(scrubber.accessibilityLabel(), "Position")

        scrubber.pressDown(atFraction: 0.5)
        scrubber.letGo(atFraction: 0.5)
        XCTAssertEqual(rig.commands, [["channel 1 seek 0:01"]], "a click")

        scrubber.pressDown(atFraction: 0.1)
        scrubber.drag(toFraction: 0.3)
        scrubber.drag(toFraction: 0.6)
        XCTAssertEqual(rig.commands.count, 1, "nothing sent while the head is held")
        XCTAssertEqual(tabs.transport.elapsed.stringValue, "0:01", "the time under the head shows while it is dragged")
        scrubber.letGo(atFraction: 0.75)
        XCTAssertEqual(rig.commands.last, ["channel 1 seek 0:01.5"], "one seek, where it is let go")

        XCTAssertTrue(scrubber.accessibilityPerformIncrement())
        XCTAssertEqual(rig.commands.last, ["channel 1 seek 0:01.999"], "five seconds on, held inside the media")
    }

    /// Adam's try of 2026-11-30 — presses on the strip's Play, Pause and Stop sometimes did nothing: each `channels`
    /// event, once a second while media plays, drew the strip anew, and a button taken away between its mouse-down and
    /// its mouse-up never saw the press end. While a press is held the redraw waits, and comes on the next tick after
    /// it. The Clears tiles the same.
    func test_aPressHeldAcrossAnEngineReportIsNotLost() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        rig.view.layoutSubtreeIfNeeded()
        let window = try XCTUnwrap(rig.view.window)
        func mouse(_ type: NSEvent.EventType, on button: FlatButton) throws -> NSEvent {
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        func report(state: String = "playing") throws {
            // Channel 1's `channels` event again, as the engine sends it once a second while its media plays.
            var channel = try XCTUnwrap(try Rig.load("state").items("events")?.compactMap(\.objectValue)
                .first { $0.text("topic") == "channels" && $0["channel"] == .number(1) })
            channel["state"] = .string(state)
            rig.store.apply(event: "channels", channel, now: rig.model.now)
        }

        let pause = try XCTUnwrap(rig.view.strip.cells[0].buttons.first { $0.title == "Pause" })
        pause.mouseDown(with: try mouse(.leftMouseDown, on: pause))
        // A report that changes the cell (Area 20: a cell otherwise the same keeps its buttons).
        try report(state: "paused")
        XCTAssertTrue(pause.window === window, "the held button is still there after the report")
        pause.mouseUp(with: try mouse(.leftMouseUp, on: pause))
        XCTAssertEqual(rig.commands, [["channel 1 pause"]], "the press went through")
        XCTAssertTrue(rig.view.strip.cells[0].buttons.contains { $0 === pause }, "the redraw waits for the next tick")
        rig.view.tick()
        XCTAssertTrue(rig.view.strip.cells[0].buttons.contains { $0.title == "Play" }, "the strip drew the report once the press was let go")

        rig.view.tabs.show(.clears)
        let clearAll = try XCTUnwrap(rig.view.tabs.controls.first)
        clearAll.mouseDown(with: try mouse(.leftMouseDown, on: clearAll))
        try report()
        XCTAssertTrue(clearAll.window === window)
        clearAll.mouseUp(with: try mouse(.leftMouseUp, on: clearAll))
        XCTAssertEqual(rig.commands.last, ["system clearall"])
    }

    /// The tab drawn, for a look at it: with one channel, and with the head held mid-drag. Written only with
    /// `O_RENDER_DIR` set.
    func test_theTransportTabDraws() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        let tabs = rig.view.tabs
        tabs.show(.transport)
        rig.model.selectOnly(1)
        rig.view.layoutSubtreeIfNeeded()
        func png(_ view: NSView) throws -> Data {
            let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: picture)
            return try XCTUnwrap(picture.representation(using: .png, properties: [:]))
        }
        let playing = try png(tabs)
        XCTAssertGreaterThan(playing.count, 4_000, "something was drawn")
        guard let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] else { return }
        try playing.write(to: URL(fileURLWithPath: folder).appendingPathComponent("transport-one.png"))
        tabs.transport.scrubber.pressDown(atFraction: 0.62)
        try png(tabs).write(to: URL(fileURLWithPath: folder).appendingPathComponent("transport-held.png"))
        tabs.transport.scrubber.letGo(atFraction: 0.62)
        rig.model.selectAll()
        rig.view.layoutSubtreeIfNeeded()
        try png(tabs).write(to: URL(fileURLWithPath: folder).appendingPathComponent("transport-several.png"))
        try png(rig.view).write(to: URL(fileURLWithPath: folder).appendingPathComponent("transport-window.png"))
    }

    func test_thePopupsTabSendsADraftAndClearsASlot() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        let tabs = rig.view.tabs
        tabs.show(.popups)
        let drafts = Audit.all(DraftField.self, in: tabs)
        XCTAssertEqual(drafts.count, 8, "four popup slots and four timers in the fixture")
        drafts[1].type("Car lights on")
        let send = try XCTUnwrap(tabs.controls.filter { $0.title == "Send" }.dropFirst().first)
        send.press()
        XCTAssertEqual(rig.commands, [["popup 2 set \"Car lights on\""]])
        XCTAssertEqual(drafts[1].stringValue, "", "Send empties the draft")
        drafts[4].type("5:00")
        try XCTUnwrap(tabs.controls.first { $0.title == "Set" }).press()
        XCTAssertEqual(rig.commands.last, ["timer 1 set 5:00"])
    }

    func test_theStripSelectsWithItsBadgesAndClearsInNumberOrder() throws {
        let rig = try Rig()
        let strip = rig.view.strip
        XCTAssertEqual(strip.cells.map(\.cell.number), [1, 2, 3])
        XCTAssertFalse(strip.clearSelected.isEnabled, "enabled only with a selection")
        strip.cells[1].badge.press()
        rig.view.strip.cells[0].badge.press()
        XCTAssertTrue(rig.view.strip.clearSelected.isEnabled)
        rig.view.strip.clearSelected.press()
        rig.view.strip.clearAll.press()
        XCTAssertEqual(rig.commands, [["channel 1 clear", "channel 2 clear"], ["system clearall"]])
        XCTAssertFalse(rig.view.strip.clearPopups.isHidden, "a popup slot is set, so Clear Popups shows beside Clear All")
        XCTAssertEqual(rig.view.strip.cells[0].buttons.map(\.title), ["Pause", "Stop", "Clear"])
        rig.view.strip.cells[0].dots[0].press()
        XCTAssertEqual(rig.commands.last, ["stack 1 mute 1 toggle"])
        XCTAssertFalse(rig.view.strip.cells[0].dots[1].isEnabled, "inert where the stack doesn't hold the channel")
    }

    func test_thePreviewShowsTheThumbnailStackAndTheMultiviewerEveryStack() throws {
        let rig = try Rig()
        XCTAssertEqual(rig.view.preview.shownStacks, [1])
        XCTAssertEqual(rig.view.preview.feeds.stringValue, "feeds 1 Main")
        rig.model.change { $0.multiviewer = true }
        XCTAssertEqual(rig.view.preview.shownStacks, [1, 2], "assigned or not, by stack number")
        XCTAssertEqual([1, 2, 4, 5, 9, 10].map(PreviewView.columns), [1, 2, 2, 3, 3, 4])
        rig.model.change { $0.previewStack = 2; $0.multiviewer = false }
        XCTAssertEqual(rig.view.preview.feeds.stringValue, "preview only")
    }

    // MARK: - The pool (Spec 10 §6)

    func test_thePoolShowsItsTilesAndADoubleClickGoesLive() throws {
        let rig = try Rig()
        let pool = rig.view.pool
        XCTAssertEqual(pool.tiles.map(\.name.stringValue), ["announcement.png", "cross.png", "dawn.mp4", "mountains.mp4", "welcome.oslide"])
        pool.tiles[2].onClick?(1, NSEvent())
        XCTAssertEqual(rig.sent.count, 0, "There is no single-click firing")
        XCTAssertEqual(rig.model.selectedMedia, pool.tiles[2].tile.id)
        rig.view.pool.tiles[2].onClick?(2, NSEvent())
        XCTAssertEqual(rig.commands.count, 1)
        XCTAssertEqual(rig.commands.first?.first?.hasPrefix("channel 1 write media sha256:55c8"), true)
        XCTAssertTrue(pool.importMedia.isEnabled, "Import… (⌘I, a file dialog)")
    }

    // MARK: - Dividers, an output's details, Show in Library (Spec 10 §4, §5, §6, §8)

    func test_theDividersResizeTheColumnsInsideTheirLimits() throws {
        let rig = try Rig()
        let view = rig.view
        view.leftDivider.drag(by: 60)
        view.layoutSubtreeIfNeeded()
        // A column's width counts its gaps: its panel is 6 points narrower, and the grid ends half a gap before the right column.
        XCTAssertEqual(view.left.frame.width, 308 - 6)
        view.leftDivider.drag(by: 400)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.left.frame.width, 360 - 6, "Left column: 200 to 360")
        view.rightDivider.drag(by: 30)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.bounds.width - view.grid.frame.maxX, 350 + 2, "dragged right, the right column narrows")
        view.rightDivider.drag(by: 500)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.bounds.width - view.grid.frame.maxX, 340 + 2, "Right column: 340 to 480")
        let before = rig.model.settings.leftSplit
        view.left.split.drag(by: 80)
        XCTAssertGreaterThan(rig.model.settings.leftSplit, before, "dragged down, the Playlists window grows")
        XCTAssertEqual(rig.sent.count, 0)
    }

    func test_thePoolsDividerSnapsToItsThreeStatesAndADoubleClickToggles() throws {
        let rig = try Rig()
        let view = rig.view
        XCTAssertEqual(rig.model.settings.panel, .default)
        let standard = view.pool.frame.height
        view.poolDivider.drag(by: 300)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.model.settings.panel, .collapsed, "dragged most of the way down, it snaps shut")
        XCTAssertEqual(view.pool.frame.height, PoolView.collapsedHeight, "its header and one strip of tiles")
        XCTAssertTrue(view.pool.rail.isHidden)
        view.poolDivider.onDoubleClick?()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.model.settings.panel, .default, "Double-click toggles collapsed and default")
        XCTAssertEqual(view.pool.frame.height, standard)
        view.poolDivider.drag(by: -20)
        XCTAssertEqual(rig.model.settings.panel, .default, "a small drag snaps back")
        view.poolDivider.drag(by: -260)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.model.settings.panel, .expanded)
        XCTAssertGreaterThan(view.grid.frame.height, GridView.headerHeight + 100, "the grid keeps at least its header and one row of cues")
    }

    func test_anOutputsDetailsShowItsDeviceItsFormatItsStateAndItsCountsWithAStackMenu() throws {
        let rig = try Rig()
        let dot = try XCTUnwrap(rig.model.outputDots.first)
        let details = try XCTUnwrap(rig.view.outputDetails(for: dot))
        details.layoutSubtreeIfNeeded()
        XCTAssertEqual(details.title.stringValue, "Output 1 Main")
        XCTAssertEqual(details.rows.map(\.name.stringValue), ["Device", "Format", "State", "Presented", "Late", "Dropped"])
        XCTAssertEqual(details.rows[2].value.stringValue, "presenting")
        XCTAssertEqual(details.rows[3].value.stringValue, "not yet", "no metrics event has come in this test")
        XCTAssertEqual(details.stack.selectedItem?.title, "Stack 1 Main")
        details.choose(stack: 2)
        XCTAssertEqual(rig.commands, [["output 1 stack 2"]])
        XCTAssertEqual(Audit.unlabeled(in: details), [])
        for row in details.rows { XCTAssertFalse(Audit.isCutOff(row.name), row.name.stringValue) }
        // Spec 10 §8 as corrected 2026-11-24 — "for an output on a screen, Release This Screen ... or Put Back on This
        // Screen while they are released".
        let screen = try XCTUnwrap(rig.model.store.catalog?.outputs.first?.device)
        var asked: [String] = []
        rig.view.onScreen = { asked.append(($1 ? "put back " : "release ") + $0) }
        let release = try XCTUnwrap(details.screenButton, "output 1 is on a screen")
        XCTAssertEqual(release.title, "Release This Screen")
        release.press()
        var released = dot
        released.state = .released
        let back = try XCTUnwrap(rig.view.outputDetails(for: released)?.screenButton)
        XCTAssertEqual(back.title, "Put Back on This Screen")
        back.press()
        XCTAssertEqual(asked, ["release " + screen, "put back " + screen])
    }

    func test_showInLibraryOpensTheFolderAndMarksTheListsRow() throws {
        let rig = try Rig()
        rig.model.showInLibrary(list: "a9f00000-0000-4000-8000-00000000002a")
        let rows = rig.view.left.library.rows
        XCTAssertEqual(rows.map(\.title.stringValue), ["Christmas", "Hymns", "Great Is Thy Faithfulness", "Doxology"])
        XCTAssertNotNil(rows[2].outline, "its row is marked")
        XCTAssertNil(rows[3].outline)
        XCTAssertEqual(rig.view.grid.title.stringValue, "Sunday", "and the grid stays where it was")
    }

    // MARK: - Accessibility and strings (Spec 10 §15, §18)

    func test_everyControlInEveryRegionHasALabel() throws {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        for tab in TabsView.Tab.allCases {
            rig.view.tabs.show(tab)
            XCTAssertEqual(Audit.unlabeled(in: rig.view), [], "Spec 10 §15: every control has a label (\(tab))")
        }
        rig.model.selectOnly(1)
        rig.view.tabs.show(.transport)
        rig.model.change { $0.multiviewer = true }
        rig.model.browse(.list(Self.list7))
        XCTAssertEqual(Audit.unlabeled(in: rig.view), [])
    }

    func test_nothingOfTheAppsOwnIsClippedAt1440By900UnderEitherPseudolanguage() throws {
        // Spec 10 §18 — "at 1440 by 900, under the accented pseudolanguage and one 40% longer, nothing is clipped".
        // Every button's title and every label of the app's own wording must show whole. A label that holds what the
        // operator or the library wrote (a title, a file's name) is marked, and may end in an ellipsis.
        let plain: (String) -> String = { $0 }
        for transform in [plain, Pseudolanguage.accented, Pseudolanguage.longer] {
            try ViewStrings.install(transform: transform)
            let rig = try Rig()
            func check(_ what: String) {
                rig.resize(NSSize(width: 1440, height: 900))
                for button in Audit.all(FlatButton.self, in: rig.view) where button.frame.width > 0 {
                    XCTAssertTrue(button.titleFits, "\"\(button.title)\" is clipped (\(what))")
                }
                for label in Audit.all(NSTextField.self, in: rig.view)
                where !label.isEditable && label.tag != Kit.mayTruncate && label.maximumNumberOfLines == 1 && label.frame.width > 0 {
                    XCTAssertFalse(Audit.isCutOff(label), "\"\(label.stringValue)\" is clipped: \(label.frame.width) of \(Kit.width(of: label)) points (\(what))")
                }
                // A cue cell draws its words itself (Area 20): the ones of the app's own wording say whether they fit.
                for cell in Audit.all(CueCellView.self, in: rig.view) where cell.frame.width > 0 {
                    XCTAssertEqual(cell.clippedWords, [], "cue \(cell.cell.number) (\(what))")
                }
            }
            for tab in TabsView.Tab.allCases {
                rig.view.tabs.isCollapsed = false
                rig.view.tabs.show(tab)
                check("\(tab)")
            }
            rig.model.selectOnly(1)
            rig.view.tabs.show(.transport)
            check("transport with a channel")
            rig.model.change { $0.multiviewer = true; $0.showsNotes = true }
            rig.model.browse(.list(Self.list7))
            check("browsing a library list, with the multiviewer")
            // Spec 10 §18 as corrected 2026-12-06 (Area 24) — "At the smallest size, under both pseudolanguages, nothing
            // is clipped": the cells at 160 points, with Changes Only's tag in the header, and Compact.
            rig.model.browse(.playlist(Self.sunday))
            rig.model.change { $0.showsNotes = false; $0.changesOnly = true }
            rig.model.setCueWidth(CueTileSize.least)
            check("the cells at their smallest, Changes Only")
            rig.model.change { $0.showsThumbnails = false }
            check("the cells at their smallest, Compact")
        }
        try ViewStrings.install()
    }

    /// Seen on Adam's first run against a real engine, 2026-11-17: the top
    /// bar's countdown read "…" at points. Spec 10 §8 — "the armed
    /// countdown, "Auto in 0:08", in amber": whole, at every second.
    func test_theArmedCountdownShowsWholeAtEverySecond() throws {
        let rig = try Rig()
        var live = try XCTUnwrap(try Rig.load("state").items("events")?.compactMap(\.objectValue).first { $0.text("topic") == "live" })
        var cut: [String] = []
        for seconds in Array(0...75) + [111, 600, 671, 3599, 3671] {
            live["armed"] = .object(["item": live["item"] ?? .null, "cue": .string("33cc0000-0000-4000-8000-000000000003"),
                                     "position": .object(["item": .number(2), "cue": .number(3)]), "inMs": .number(Double(seconds * 1000 + 600))])
            rig.store.apply(event: "live", live, now: rig.model.now)
            rig.view.topBar.refresh()
            rig.view.layoutSubtreeIfNeeded()
            let label = rig.view.topBar.countdown
            XCTAssertFalse(label.isHidden)
            if Audit.isCutOff(label) { cut.append(label.stringValue) }
            // The armed cue's own cell counts down too.
            for cell in rig.view.grid.document.cells where cell.cell.isArmed {
                cell.refreshTrigger()
                rig.view.layoutSubtreeIfNeeded()
                cut += cell.clippedWords.map { "cell: " + $0 }
            }
        }
        XCTAssertEqual(cut, [], "cut short with an ellipsis")
    }

    /// Seen on the same run: the window opened with the cursor in the
    /// library's search field, so no key could reach the show. Spec 10 §4,
    /// "Focus" — "The grid, the pool, the right column and the top bar never
    /// take typing; text fields do": a field has the keys only once the
    /// operator puts the cursor in it.
    func test_noFieldHasTheKeysWhenTheWindowOpens() throws {
        let rig = try Rig()
        let window = rig.window.window
        XCTAssertTrue(window.initialFirstResponder === rig.view, "the window opens with the keys on the window's regions, not on a field")
        XCTAssertTrue(rig.view.acceptsFirstResponder)
        XCTAssertTrue(window.makeFirstResponder(window.initialFirstResponder))
        XCTAssertFalse(window.firstResponder is NSText, "no field is being typed in")
    }

    /// Spec 10 §9, "A text field" — "Search fields and the command bar keep
    /// the focus until Escape or a click elsewhere."
    func test_aClickOutsideAFieldHandsTheKeysBack() throws {
        let rig = try Rig()
        let window = rig.window.window
        let search = rig.view.left.search
        XCTAssertTrue(window.makeFirstResponder(search))
        XCTAssertTrue(window.firstResponder is NSText, "the cursor is in the search field")
        let inside = search.convert(NSPoint(x: search.bounds.midX, y: search.bounds.midY), to: nil)
        window.handKeysBack(ifClickedOutsideAFieldAt: inside)
        XCTAssertTrue(window.firstResponder is NSText, "a click in the field itself leaves the cursor there")
        let elsewhere = rig.view.grid.convert(NSPoint(x: rig.view.grid.bounds.midX, y: rig.view.grid.bounds.midY), to: nil)
        window.handKeysBack(ifClickedOutsideAFieldAt: elsewhere)
        XCTAssertFalse(window.firstResponder is NSText, "a click elsewhere takes it out")
    }

    /// Draws the window into a picture, with no screen: what the stops' reports show Adam.
    func test_theWindowDrawsIntoAPicture() throws {
        let rig = try Rig()
        let view = rig.view
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        XCTAssertEqual(picture.pixelsWide >= 1440, true)
        let data = try XCTUnwrap(picture.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 20_000, "something was drawn")
        guard let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] else { return }
        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("show-window.png"))
        // A taller window, where the tabbed panel is open, browsing a list from the library with two channels selected.
        rig.resize(NSSize(width: 1440, height: 1100))
        rig.model.browse(.list(Self.list7))
        rig.model.toggleSelection(1)
        rig.model.toggleSelection(2)
        rig.view.tabs.show(.clears)
        rig.view.layoutSubtreeIfNeeded()
        let tall = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: tall)
        try XCTUnwrap(tall.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("show-window-browsing.png"))
        // The keys: the command bar on, digits waiting in the go-to field, and the overlay over it all (Spec 10 §9).
        let keys = try Rig()
        var catalog = try Rig.load("catalog")
        var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
        var settings = try XCTUnwrap(machine["settings"]?.objectValue)
        settings["commandBar"] = .bool(true)
        machine["settings"] = .object(settings)
        catalog["machine"] = .object(machine)
        keys.store.apply(catalog: catalog)
        keys.window.keys.typeInBar("Stack 1 Blackout TOGGLE")
        for digit in ["1", "4"] { keys.window.keys.press(try XCTUnwrap(KeyStroke(digit))) }
        func draw(_ rig: Rig, _ name: String) throws {
            rig.view.layoutSubtreeIfNeeded()
            let picture = try XCTUnwrap(rig.view.bitmapImageRepForCachingDisplay(in: rig.view.bounds))
            rig.view.cacheDisplay(in: rig.view.bounds, to: picture)
            try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        }
        try draw(keys, "show-window-command-bar.png")
        keys.view.layoutLabel = { _ in nil }
        keys.view.showKeys()
        try draw(keys, "show-window-keys.png")
    }
}
