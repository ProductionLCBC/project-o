import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Area 20 — the UI benchmark: the moments Adam named as slow on 2026-12-02
/// (switching playlists or lists, opening and leaving edit mode, selecting
/// cues in edit mode, dragging, typing; the text editor, an edit that
/// refreshes thumbnails, the preset editor's boxes, the right column) and the
/// rest of a show's moments, on the long Sunday, at 1440 by 900 points.
///
/// What each moment shows is Spec 10 §3–§8 and §10's and Spec 11 §2–§4's;
/// only its cost on the main thread is measured. Run with `O_BENCH=1` for the
/// numbers (`Bench`); without it each moment runs once and nothing is timed
/// against a limit.
@MainActor
final class UIBenchmarkTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    // MARK: - Show mode

    func test_showMode() throws {
        let bench = try Bench()
        defer {
            bench.report(suite: "show")
            bench.stop()
        }
        let sunday = bench.engine.sunday

        // A playlist's first thumbnails: the long Sunday browsed from Sunday Night before anything of it is live, its
        // twelve lists asked for, every thumbnail drawn afresh and announced one event each (250).
        try bench.moment("first thumbnails of the long Sunday (250 events)", group: "show", setUp: {
            bench.model.choose(playlist: LongSunday.sundayNight, option: false)
        }) { m in
            bench.engine.coldThumbnails = true
            m.act { bench.model.choose(playlist: LongSunday.sunday, option: false) }
            m.converse(rounds: 20)
            bench.engine.coldThumbnails = false
        }

        try bench.goLive()

        try bench.moment("fire: Next, whole round trip", group: "show") { m in
            m.act { bench.model.send(Actions.next()) }
            m.converse()
        }
        try bench.moment("fire: the live event alone", group: "show", setUp: { bench.capture(.next) }) { m in
            m.deliver(bench.captured.filter { $0.topic == "live" })
            m.frame()
        }
        try bench.moment("fire: the live event with its channels events", group: "show", setUp: { bench.capture(.next) }) { m in
            m.deliver(bench.captured.filter { $0.topic == "live" || $0.topic == "channels" })
            m.frame()
        }
        try bench.moment("ten Nexts in a row", group: "show") { m in
            for _ in 0..<10 {
                m.act { bench.model.send(Actions.next()) }
                m.converse()
            }
        }
        try bench.moment("fire into the next list (a transition starts)", group: "show", setUp: { try bench.fireLastCue(ofList: 4) }) { m in
            m.act { bench.model.send(Actions.next()) }
            m.converse()
        }
        try bench.moment("switch playlists: to Sunday Night", group: "show", setUp: {
            bench.model.backToLive()
        }) { m in
            m.act { bench.model.choose(playlist: LongSunday.sundayNight, option: false) }
            m.converse()
        }
        try bench.moment("switch playlists: back to the long Sunday", group: "show", setUp: {
            bench.model.choose(playlist: LongSunday.sundayNight, option: false)
        }) { m in
            m.act { bench.model.choose(playlist: LongSunday.sunday, option: false) }
            m.converse()
        }
        try bench.moment("open a library list (51 cues)", group: "show", setUp: { bench.model.backToLive() }) { m in
            m.act { bench.model.browse(.list(sunday.longest)) }
            m.converse()
        }
        try bench.moment("Back to Live", group: "show", setUp: { bench.model.browse(.list(sunday.longest)) }) { m in
            m.act { bench.model.backToLive() }
            m.converse()
        }
        try bench.moment("a list edit's round trip (a cue's label)", group: "show", setUp: { bench.model.backToLive() }) { m in
            let sending = try bench.labelEdit(list: 10, cue: 8)
            m.act { bench.model.send(sending) }
            m.converse(rounds: 20)
        }
        try bench.moment("an edit's thumbnails (12 events)", group: "show", setUp: {
            // The edit and its answers apply untimed; the thumbnails drawn after it wait for the moment.
            bench.engine.holdDrawn = true
            bench.model.send(try bench.labelEdit(list: 11, cue: 8))
        }) { m in
            bench.engine.holdDrawn = false
            m.converse()
        }
        try bench.moment("a channels event while a clip plays", group: "show", setUp: { bench.captureSecond() }) { m in
            m.deliver(bench.captured.filter { $0.topic == "channels" }.prefix(1).map { $0 })
            m.frame()
        }
        try bench.moment("a channels event that starts a transition", group: "show", setUp: {
            try bench.fireLastCue(ofList: 5)
            bench.capture(.next)
        }) { m in
            m.deliver(bench.captured.filter { $0.topic == "channels" && $0.startsTransition }.prefix(1).map { $0 })
            m.frame()
        }
        try bench.moment("metrics", group: "show", setUp: { bench.captureSecond() }) { m in
            m.deliver(bench.captured.filter { $0.topic == "metrics" }.prefix(1).map { $0 })
            m.frame()
        }
        try bench.moment("scroll the grid by a page", group: "show", setUp: { bench.scrollGrid(to: 0) }) { m in
            m.act { bench.scrollGrid(by: 1) }
            m.frame()
        }
        try bench.moment("strip: select a channel", group: "show", setUp: { bench.model.selectNone() }) { m in
            m.act { bench.model.toggleSelection(2) }
            m.frame()
        }
        try bench.moment("drag the right column's divider 20 steps", group: "show") { m in
            let divider = bench.view.rightDivider
            m.act { divider.onBegin?() }
            for step in 1...20 {
                m.step { divider.onDrag?(CGFloat(-step * 3)) }
            }
            m.act { divider.onEnd?() }
            m.frame()
            bench.model.resize { $0.rightColumnWidth = 380 }
        }
        // Spec 10 §18 as corrected 2026-12-06 (Area 24) — "The benchmark times twenty steps of the size slider, and
        // Changes Only turned on and off", against Area 20's 16 ms a step.
        try bench.moment("cue size slider 20 steps", group: "show", setUp: { bench.model.setCueWidth(CueTileSize.standard) }) { m in
            let slider = bench.view.grid.size
            for step in 1...20 {
                m.step {
                    slider.doubleValue = CueTileSize.standard + Double(step * 6)
                    _ = NSApplication.shared.sendAction(slider.action!, to: slider.target, from: slider)
                }
            }
            bench.model.setCueWidth(CueTileSize.standard)
        }
        try bench.moment("Changes Only on and off", group: "show", setUp: { bench.model.change { $0.changesOnly = false } }) { m in
            m.act { bench.model.change { $0.changesOnly = true } }
            m.converse()
            m.act { bench.model.change { $0.changesOnly = false } }
            m.frame()
        }

        // Spec 10 §7 — "While it is less than 1000 points high the tabbed panel collapses to its tab bar": at 1440 by
        // 900 the tabs show nothing to press, so their moments run in a window 1080 points high.
        bench.resize(height: 1080)
        try bench.moment("tabs: switch to Macros and back (1080 high)", group: "show") { m in
            m.act { bench.view.tabs.show(.macros) }
            m.frame()
            m.act { bench.view.tabs.show(.transport) }
            m.frame()
        }
        try bench.moment("transport: Pause and Play, round trips (1080 high)", group: "show", setUp: {
            bench.model.selectOnly(1)
            bench.view.tabs.show(.transport)
        }) { m in
            m.act { bench.view.tabs.transport.playPause.press() }
            m.converse()
            m.act { bench.view.tabs.transport.playPause.press() }
            m.converse()
        }
        try bench.moment("a channels event while a clip plays (1080 high)", group: "show", setUp: { bench.captureSecond() }) { m in
            m.deliver(bench.captured.filter { $0.topic == "channels" }.prefix(1).map { $0 })
            m.frame()
        }
        bench.resize(height: 900)
    }

    // MARK: - Edit mode

    func test_editMode() throws {
        let bench = try Bench()
        defer {
            bench.report(suite: "edit")
            bench.stop()
        }
        try bench.goLive()

        try bench.moment("open edit mode", group: "edit", setUp: { bench.leaveEdit() }) { m in
            m.act { bench.view.enterEdit() }
            m.converse()
        }
        try bench.moment("leave edit mode", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
            m.act { bench.view.leaveEdit() }
            m.converse()
        }
        var flip = false
        try bench.moment("select a cue by click", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
            let grid = bench.view.workspace.grid
            flip.toggle()
            m.act { bench.click(grid, cue: flip ? 3 : 1, row: nil) }
            m.converse()
        }
        try bench.moment("select a cue by arrow", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
            m.act { bench.view.workspace.grid.keyDown(with: Bench.key(124)) }
            m.converse()
        }
        try bench.moment("a cue edit from the inspector (its note), round trip", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
            m.act { bench.model.editing.setNote("Lights " + UUID().uuidString.prefix(4)) }
            m.converse(rounds: 20)
        }
        try bench.moment("type ten characters on the Text page (51 cues)", group: "edit", setUp: { try bench.openText() }) { m in
            let chunk = try bench.focusedChunk()
            for character in "abcdefghij" {
                m.act { chunk.text.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
                m.frame()
                // Typing's sends go at four a second (Spec 11 §5): the app's clock moves a tenth of a second a key.
                m.act { bench.advance(0.1) }
                m.converse()
            }
            m.act { bench.advance(1) }
            m.converse()
        }
        try bench.moment("drag a preset box 20 steps", group: "edit", setUp: {
            bench.enterEdit(.presets)
            bench.model.editing.selectPreset(1)
        }) { m in
            let canvas = bench.view.workspace.presets.canvas
            let middle = canvas.rect(of: Frame(x: 0.5, y: 0.5, w: 0, h: 0)).origin
            m.act { canvas.press(at: middle) }
            m.frame()
            for step in 1...20 {
                m.step { canvas.drag(to: NSPoint(x: middle.x + CGFloat(step), y: middle.y + CGFloat(step) / 2), snapping: true) }
            }
            m.act { canvas.release() }
            m.converse()
        }
        try bench.moment("drag a cue header two places", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
            let grid = bench.view.workspace.grid
            let last = max(0, bench.editedCueCount - 1)
            m.act { bench.drag(grid, fromCue: min(1, last), toCue: min(3, last)) }
            m.converse(rounds: 20)
        }
        try bench.moment("zoom slider 20 steps", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
            let slider = bench.view.workspace.zoom
            for step in 1...20 {
                m.step {
                    slider.doubleValue = CueGridZoom.standard + Double(step * 6)
                    _ = NSApplication.shared.sendAction(slider.action!, to: slider.target, from: slider)
                }
            }
            bench.model.editing.zoom(to: CueGridZoom.standard)
        }
        try bench.moment("drag the monitors' divider 20 steps", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
            let divider = bench.view.monitorsDivider
            m.act { divider.onBegin?() }
            for step in 1...20 {
                m.step { divider.onDrag?(CGFloat(-step * 2)) }
            }
            m.act { divider.onEnd?() }
            m.converse()
            bench.model.resize { $0.editMonitorsWidth = 360 }
        }
        try bench.moment("a channels event while edit mode is open", group: "edit", setUp: {
            bench.enterEdit(.cues)
            bench.captureSecond()
        }) { m in
            m.deliver(bench.captured.filter { $0.topic == "channels" }.prefix(1).map { $0 })
            m.frame()
        }
        try bench.moment("metrics while edit mode is open", group: "edit", setUp: {
            bench.enterEdit(.cues)
            bench.captureSecond()
        }) { m in
            m.deliver(bench.captured.filter { $0.topic == "metrics" }.prefix(1).map { $0 })
            m.frame()
        }
        for page in [EditPage.stacks, .channels, .presets, .objects] {
            try bench.moment("open the \(page) page", group: "edit", setUp: { bench.enterEdit(.cues) }) { m in
                m.act { bench.view.enterEdit(page: page) }
                m.converse()
            }
        }
        try bench.moment("the Browser's Media tab", group: "edit", setUp: {
            bench.enterEdit(.cues)
            bench.model.editing.show(tab: .playlists)
        }) { m in
            m.act { bench.model.editing.show(tab: .media) }
            m.converse()
            bench.model.editing.show(tab: .playlists)
        }
    }

    // MARK: - The idle second

    /// "The idle second while a clip with sound plays: four ticks, one `channels` event, one `metrics` event and 60
    /// display steps" — what the main thread spends while nobody touches anything; its total over 1000 ms is the share.
    func test_idleSecond() throws {
        let bench = try Bench()
        defer {
            bench.report(suite: "idle")
            bench.stop()
        }
        try bench.goLive()
        for mode in ["show", "edit"] {
            try bench.moment("the idle second (\(mode) mode)", group: "idle", setUp: {
                if mode == "edit" { bench.enterEdit(.cues) } else { bench.leaveEdit() }
                bench.captureSecond()
            }) { m in
                let events = bench.captured.filter { $0.topic == "channels" || $0.topic == "metrics" }
                for step in 0..<60 {
                    m.act { bench.view.drawPictures() }
                    if step % 15 == 0 { m.act { bench.view.tick() } }
                    if step == 30 { m.deliver(events) }
                    m.frame()
                }
            }
        }
    }

    // MARK: - Each region on its own

    func test_regions() throws {
        let bench = try Bench()
        defer {
            bench.report(suite: "regions")
            bench.stop()
        }
        try bench.goLive()
        let view = bench.view
        let show: [(String, () -> Void)] = [
            ("grid", { view.grid.refresh() }), ("pool", { view.pool.refresh() }), ("strip", { view.strip.refresh() }),
            ("tabs", { view.tabs.refresh() }), ("preview", { view.preview.refresh() }), ("next row", { view.nextRow.refresh() }),
            ("top bar", { view.topBar.refresh() }), ("left column", { view.left.refresh() }),
        ]
        // The model alone, without a view: what a pass spends folding the grid's lists (`GridModel.make`, Spec 10 §6) before
        // any view is touched. xctrace couldn't run on this Mac, so this split stands in for the profile.
        try bench.moment("model only: the grid's model (GridModel.make)", group: "regions") { m in
            m.act { _ = bench.model.gridModel(for: bench.model.grid.context) }
        }
        for (name, refresh) in show {
            try bench.moment("refresh: \(name)", group: "regions") { m in
                m.act(refresh)
                m.frame()
            }
        }
        bench.enterEdit(.cues)
        try bench.moment("model only: edit mode's rebuild (Cues page)", group: "regions (edit)") { m in
            m.act { bench.model.editing.rebuild() }
        }
        let edit: [(String, () -> Void)] = [
            ("Browser", { view.browser.refresh() }), ("left column (edit)", { view.left.refresh() }), ("workspace", { view.workspace.refresh() }),
            ("Preview monitor", { view.previewPanel.refresh() }), ("Program monitor", { view.programPanel.refresh() }),
            ("inspector", { view.inspector.refresh() }), ("preset inspector (hidden)", { view.presetInspector.refresh() }),
            ("page list (hidden)", { view.pageList.refresh() }),
        ]
        for (name, refresh) in edit {
            try bench.moment("refresh: \(name)", group: "regions (edit)") { m in
                m.act(refresh)
                m.frame()
            }
        }
    }
}

// MARK: - The moments' helpers

extension Bench {
    /// One message as the app received it, with what the benchmark picks it by.
    struct Captured {
        var incoming: Incoming
        var topic: String? {
            if case .event(let topic, _) = incoming { return topic }
            return nil
        }
        var startsTransition: Bool {
            if case .event("channels", let fields) = incoming { return fields["transition"] != nil }
            return false
        }
    }

    enum Capture {
        case next
    }

    /// The long Sunday made live: its fourth list's first cue fired, from the grid.
    func goLive() throws {
        model.choose(playlist: LongSunday.sunday, option: false)
        settle()
        let section = try XCTUnwrap(model.grid.sections.first { $0.listUuid == engine.sunday.lists[3] }, "the fourth list in the grid")
        let cell = try XCTUnwrap(section.cells.first, "its cues held")
        model.send(try XCTUnwrap(model.fire(cell, in: section)))
        settle()
        XCTAssertNotNil(model.grid.liveCell, "a cue is live")
    }

    /// The last cue of a list fired, so the next Next enters the next list.
    func fireLastCue(ofList index: Int) throws {
        model.backToLive()
        settle()
        let section = try XCTUnwrap(model.grid.sections.first { $0.listUuid == engine.sunday.lists[index] })
        let cell = try XCTUnwrap(section.cells.last)
        model.send(try XCTUnwrap(model.fire(cell, in: section)))
        settle()
    }

    /// What the engine sends back for an action, captured and not applied: the moment applies it. Sends a Next.
    func capture(_ what: Capture) {
        switch what {
        case .next: model.send(Actions.next())
        }
        engine.exchange()
        captured = engine.takeArrived().map(Captured.init)
        warm(captured.map(\.incoming))
    }

    /// A second of the engine's builds with nothing asked, captured: the `channels` events of what plays, `metrics`.
    func captureSecond() {
        engine.exchange(ticks: 60)
        captured = engine.takeArrived().map(Captured.init)
        warm(captured.map(\.incoming))
    }

    /// `edit list N cue <uuid> label "…"`, a cue's label renamed in place in the grid (Spec 10 §10); the cue is the
    /// list's last when it has fewer (the small Sunday).
    func labelEdit(list index: Int, cue: Int) throws -> Sending {
        let uuid = LongSunday.cue(list: index, min(cue, engine.sunday.counts[index] - 1))
        let text = "edit list \(101 + index) cue \(uuid) label \"Words \(UUID().uuidString.prefix(4))\""
        let command = try CommandText.parse(text, options: ParseOptions()).get().command
        return Sending([command])
    }

    /// The window at another height, laid out and drawn, untimed.
    func resize(height: CGFloat) {
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: height)
        view.refreshAll()
        settle()
    }

    /// How many cues the Cues page's list has.
    var editedCueCount: Int {
        model.editing.listUuid.flatMap { store.lists[$0]?.list.cues.count } ?? 0
    }

    func scrollGrid(to y: CGFloat) {
        let clip = view.grid.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        view.grid.scroll.reflectScrolledClipView(clip)
    }

    func scrollGrid(by pages: CGFloat) {
        let clip = view.grid.scroll.contentView
        scrollGrid(to: clip.bounds.origin.y + clip.bounds.height * pages)
    }

    // MARK: Edit mode

    func enterEdit(_ page: EditPage) {
        if model.mode != .edit { view.enterEdit() }
        if model.editing.page != page { view.enterEdit(page: page) }
    }

    func leaveEdit() {
        if model.mode == .edit { view.leaveEdit() }
    }

    /// The Text page on the long Sunday's 51-cue list.
    func openText() throws {
        leaveEdit()
        let section = try XCTUnwrap(model.grid.sections.first { $0.listUuid == engine.sunday.longest })
        _ = model.editing.openText(list: engine.sunday.longest, from: .playlist(LongSunday.sunday), item: section.itemUuid)
        settle()
        let chunk = try focusedChunk()
        _ = chunk
    }

    /// The caret in the 25th chunk, at its end, as a click would put it.
    func focusedChunk() throws -> ChunkView {
        let chunks = view.workspace.text.document.chunkViews
        let chunk = try XCTUnwrap(chunks.indices.contains(24) ? chunks[24] : chunks.last, "the Text page's chunks")
        if window.window.firstResponder !== chunk.text {
            XCTAssertTrue(window.window.makeFirstResponder(chunk.text))
            chunk.text.placeCaret(at: (chunk.text.string as NSString).length)
        }
        return chunk
    }

    static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) ?? NSEvent()
    }

    private func mouse(_ type: NSEvent.EventType, _ grid: CueGridView, _ point: (x: Double, y: Double)) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: grid.convert(NSPoint(x: point.x, y: point.y), to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: grid.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) ?? NSEvent()
    }

    /// The middle of a cell, or of a cue's header for a nil row.
    func middle(_ grid: CueGridView, cue: Int, row: Int?) -> (x: Double, y: Double) {
        let g = grid.geometry
        let x = g.x(cue: cue) + g.column / 2
        guard let row else { return (x, CueGridGeometry.band + g.header / 2) }
        return (x, g.y(row: row) + g.rowHeight(row) / 2)
    }

    func click(_ grid: CueGridView, cue: Int, row: Int?) {
        let at = middle(grid, cue: cue, row: row)
        grid.mouseDown(with: mouse(.leftMouseDown, grid, at))
        grid.mouseUp(with: mouse(.leftMouseUp, grid, at))
    }

    func drag(_ grid: CueGridView, fromCue: Int, toCue: Int) {
        let from = middle(grid, cue: fromCue, row: nil)
        let to = middle(grid, cue: toCue, row: nil)
        grid.mouseDown(with: mouse(.leftMouseDown, grid, from))
        grid.mouseDragged(with: mouse(.leftMouseDragged, grid, ((from.x + to.x) / 2, to.y)))
        grid.mouseDragged(with: mouse(.leftMouseDragged, grid, to))
        grid.mouseUp(with: mouse(.leftMouseUp, grid, to))
    }
}
