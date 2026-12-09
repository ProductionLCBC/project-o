import AppKit
import SwiftUI
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Area 22, stage 1 — every region and state of the app drawn into a picture, offscreen, so the look can be judged
/// region by region before and after it moves onto Spec 10 §4's design reference. `O_RENDER_DIR=<folder>` keeps the
/// pictures, each under a name of its own, with `frames.txt` beside them: where the strip, the next row and the
/// tabbed panel stand in each state, so a region that moves under the pointer shows as a number. Without the
/// variable each test only checks that something was drawn.
@MainActor
final class LookRenderTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private var folder: URL? { ProcessInfo.processInfo.environment["O_RENDER_DIR"].map { URL(fileURLWithPath: $0) } }

    /// Draws `rect` of `view` (all of it when nil) into a PNG called `name`.
    @discardableResult
    private func shoot(_ view: NSView, _ name: String, rect: NSRect? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        view.layoutSubtreeIfNeeded()
        let area = (rect ?? view.bounds).integral
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: area), name, file: file, line: line)
        view.cacheDisplay(in: area, to: picture)
        let data = try XCTUnwrap(picture.representation(using: .png, properties: [:]), name, file: file, line: line)
        XCTAssertGreaterThan(data.count, 300, "\(name): something was drawn", file: file, line: line)
        if let folder { try data.write(to: folder.appendingPathComponent(name + ".png")) }
        return data
    }

    /// A region as it sits in the window: drawn from the window's view, so its ground and edges show as they do there.
    private func region(_ root: NSView, _ part: NSView, _ name: String, pad: CGFloat = 4, file: StaticString = #filePath, line: UInt = #line) throws {
        root.layoutSubtreeIfNeeded()
        guard !part.isHidden, part.window === root.window else { return XCTFail("\(name) isn't shown", file: file, line: line) }
        let frame = part.convert(part.bounds, to: root).insetBy(dx: -pad, dy: -pad).intersection(root.bounds)
        try shoot(root, name, rect: frame, file: file, line: line)
    }

    /// A view that stands on its own (a popover's panel, a sheet), drawn in the dark appearance the window has.
    private func alone(_ view: NSView, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        view.appearance = NSAppearance(named: .darkAqua)
        try shoot(view, name, file: file, line: line)
    }

    /// A SwiftUI view at `size`, as the Settings window and the SwiftUI sheets draw.
    private func swiftUI<V: View>(_ view: V, size: NSSize, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: size)
        try shoot(host, name, file: file, line: line)
    }

    private var frames: [String] = []

    /// Where the right column's parts stand, in window points from the top.
    private func note(_ rig: Rig, _ state: String) {
        let view = rig.view
        view.layoutSubtreeIfNeeded()
        func top(_ part: NSView) -> String {
            let frame = part.convert(part.bounds, to: view)
            return String(format: "%6.1f", view.isFlipped ? frame.minY : view.bounds.height - frame.maxY)
        }
        let tabs = view.tabs.convert(view.tabs.bounds, to: view).height
        frames.append("\(state.padding(toLength: 34, withPad: " ", startingAt: 0)) next row top \(top(view.nextRow))  tabs top \(top(view.tabs))  tabs height \(String(format: "%6.1f", tabs))  strip top \(top(view.strip))")
    }

    private func writeFrames(_ name: String) throws {
        guard let folder else { return }
        try (frames.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        frames = []
    }

    private func engine(_ rig: Rig, _ change: (inout [String: JSONValue]) -> Void) throws {
        var event = try XCTUnwrap(try ShowWindowTests.Rig.load("events")["engine"]?.objectValue)
        event["run"] = .string("51e2")
        change(&event)
        rig.store.apply(event: "engine", event, now: rig.clock.now)
    }

    private func refreshed(_ rig: Rig) {
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
    }

    // MARK: - Show mode: the window and its regions (Spec 10 §4–§8)

    func test_theShowWindowAndEachRegionDraw() throws {
        let rig = try Rig()
        let view = rig.view
        try shoot(view, "show-window-1440x900")
        try region(view, view.topBar, "region-top-bar", pad: 0)
        try region(view, view.left, "region-left-column")
        try region(view, view.grid, "region-grid")
        try region(view, view.pool, "region-pool")
        try region(view, view.preview, "region-preview")
        try region(view, view.nextRow, "region-next-row")
        try region(view, view.tabs, "region-tabs-collapsed")
        try region(view, view.strip, "region-strip")

        // Taller, where the tabbed panel is open (Spec 10 §4, at 1000 points and over).
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        refreshed(rig)
        try shoot(view, "show-window-1440x1100")
        let right = NSRect(x: view.preview.convert(view.preview.bounds, to: view).minX - 4, y: 0,
                           width: view.bounds.width - view.preview.convert(view.preview.bounds, to: view).minX + 4, height: view.bounds.height)

        // Each tab, and the Transport tab in its three states: the strip's place in each goes into frames.txt.
        rig.model.selectNone()
        for tab in [TabsView.Tab.clears, .macros, .popups, .transport] {
            view.tabs.show(tab)
            refreshed(rig)
            let name = tab == .transport ? "transport-none" : "\(tab)"
            try shoot(view, "right-column-\(name)", rect: right)
            note(rig, "tab \(name)")
        }
        rig.model.selectOnly(1)
        refreshed(rig)
        try shoot(view, "right-column-transport-one", rect: right)
        try region(view, view.tabs, "region-transport-one")
        note(rig, "tab transport, one channel")
        view.tabs.transport.scrubber.pressDown(atFraction: 0.62)
        try region(view, view.tabs, "region-transport-one-held")
        view.tabs.transport.scrubber.letGo(atFraction: 0.62)
        rig.model.selectAll()
        refreshed(rig)
        try shoot(view, "right-column-transport-several", rect: right)
        try region(view, view.tabs, "region-transport-several")
        note(rig, "tab transport, several channels")
        try shoot(view, "show-window-1440x1100-transport-several")

        // What appears in the next row and the strip's header: Hold while a trigger is armed, and the "why" line.
        view.tabs.show(.clears)
        rig.model.selectNone()
        refreshed(rig)
        note(rig, "tab clears, at rest")
        var live = try XCTUnwrap(try ShowWindowTests.Rig.load("state").items("events")?.compactMap(\.objectValue).first { $0.text("topic") == "live" })
        live["armed"] = .object(["item": live["item"] ?? .null, "cue": .string("33cc0000-0000-4000-8000-000000000003"),
                                 "position": .object(["item": .number(2), "cue": .number(3)]), "inMs": .number(8_600)])
        rig.store.apply(event: "live", live, now: rig.clock.now)
        refreshed(rig)
        try shoot(view, "right-column-armed", rect: right)
        try region(view, view.topBar, "top-bar-armed", pad: 0)
        note(rig, "tab clears, armed (Hold shows)")
        view.nextRow.next.press()
        rig.answers.last?(.result(CommandOutcome(kind: .noop)))
        refreshed(rig)
        try region(view, view.nextRow, "region-next-row-why")
        note(rig, "tab clears, the why line shows")
        try writeFrames("frames-right-column.txt")

        // The multiviewer, and the panel folded to its bar.
        rig.model.change { $0.multiviewer = true }
        refreshed(rig)
        try region(view, view.preview, "region-preview-multiviewer")
        rig.model.change { $0.multiviewer = false; $0.tabbedPanelCollapsed = true }
        refreshed(rig)
        try shoot(view, "right-column-collapsed", rect: right)
    }

    /// Spec 10 §9 as corrected 2026-12-08 (Area 28) — the command log over the bar, as `docs/mockups/command-log.mockup.html`
    /// draws it: a key's `next` with its cue's lines and a macro's under it, a fader's burst folded, a refusal, a line
    /// stepped on and one blocked, a note, a new run's mark; selected; collapsed; and the bar with its line.
    func test_theCommandLogAndTheBarDraw() throws {
        let rig = try Rig()
        let view = rig.view
        var catalog = try ShowWindowTests.Rig.load("catalog")
        var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
        var settings = try XCTUnwrap(machine["settings"]?.objectValue)
        settings["commandBar"] = .bool(true)
        machine["settings"] = .object(settings)
        catalog["machine"] = .object(machine)
        rig.store.apply(catalog: catalog)
        rig.store.apply(commands: ["run": .string("51e2"), "lines": .array([])])
        rig.model.setCommandLogFilter { $0.notes = true }
        func add(_ fields: [String: JSONValue]) { rig.store.apply(event: "commands", fields, now: rig.clock.now) }
        let hash = "sha256:" + String(repeating: "5e1f0a9c", count: 8)
        add(LogLines.note(1, "Engine started", source: "engine", at: 840_000))
        add(LogLines.line(2, "next", source: "key", at: 843_000, group: "g1"))
        add(LogLines.line(3, "channel 2 text \"Holy, holy, holy! Lord God Almighty!\"", source: "cue", at: 843_001, group: "g1", fire: (2, 3, "Verse 1")))
        add(LogLines.line(4, "channel 1 media \(hash)", source: "cue", at: 843_002, group: "g1", fire: (2, 3, "Verse 1")))
        add(LogLines.line(5, "macro 4", source: "cue", at: 843_003, group: "g1", fire: (2, 3, "Verse 1"), macro: 4))
        add(LogLines.line(6, "stack 1 blackout off", source: "macro", at: 843_004, group: "g1", result: "noop", inMacro: 4))
        for (index, db) in (-96 ... -12).enumerated() {
            add(LogLines.line(7 + index, "channel 1 gain \(db)", source: "osc", at: 850_000 + index * 33))
        }
        add(LogLines.refusal(after: 91, "/o/chanel/2/clear", at: 856_000, reason: "badAddress: no such address /o/chanel/2/clear"))
        add(LogLines.line(92, "channel 3 clear", source: "commandbar", at: 858_000, result: "stepped"))
        add(LogLines.line(93, "cue 5", source: "api", at: 859_000, result: "blocked"))
        add(LogLines.note(94, "Screen released: Main", at: 860_000))
        // The bar sends while the engine's state is in hand; a new run's hello waits on its state again.
        rig.view.commandBar.enter("channel 2 clear")
        rig.answers.last?(.result(CommandOutcome(kind: .ok)))
        rig.store.connected(Hello(api: Hello.api, engine: OCore.appVersion, pid: 2, machine: "7a7a", run: "9c0d", mach: "org.lcbc.projecto.engine.9c0d"))
        var first = LogLines.line(1, "stack 1 blackout on", source: "startup", at: 1_211_000)
        first["type"] = nil
        first["topic"] = nil
        rig.store.apply(commands: ["run": .string("9c0d"), "lines": .array([.object(first)])])
        rig.view.keys.typeInBar("stack 1 blackout toggle")
        refreshed(rig)
        // Dragged from its five lines to thirteen, so the render holds every line.
        rig.view.logDivider.drag(by: 8 * 26)
        refreshed(rig)
        try shoot(view, "command-log-window-1440x900")
        try region(view, view.commandLog, "command-log")
        try region(view, view.commandBar, "command-bar")
        let log = view.commandLog
        log.click(row: 3, modifiers: .command)
        log.click(row: 5, modifiers: .command)
        try region(view, view.commandLog, "command-log-selected")
        rig.model.setCommandLogOpen(false)
        refreshed(rig)
        try shoot(view, "command-log-window-collapsed")
        try region(view, view.commandLog, "command-log-collapsed")
        rig.model.setCommandLogOpen(true)
        rig.view.keys.typeInBar("nonsense")
        refreshed(rig)
        try region(view, view.commandBar, "command-bar-error")
    }

    func test_theTopBarsStatesDraw() throws {
        let rig = try Rig()
        let bar = rig.view.topBar
        try region(rig.view, bar, "top-bar-rest", pad: 0)
        rig.model.browse(.list(ShowWindowTests.list7))
        refreshed(rig)
        try region(rig.view, bar, "top-bar-browsing", pad: 0)
        rig.model.browse(.playlist(ShowWindowTests.sunday))
        try engine(rig) {
            $0["badges"] = .array([.object(["kind": .string("thermal"), "level": .string("serious")]),
                                   .object(["kind": .string("errors"), "count": .number(3),
                                            "recent": .array([.object(["at": .string("2026-11-30T19:02:10Z"), "text": .string("an error")])])])])
        }
        var saving = try XCTUnwrap(try ShowWindowTests.Rig.load("events")["saving"]?.objectValue)
        saving["unsaved"] = .number(3)
        rig.store.apply(event: "saving", saving, now: rig.clock.now)
        rig.clock.advance(by: 5.1)
        refreshed(rig)
        try region(rig.view, bar, "top-bar-tags", pad: 0)
        try rig.lock()
        refreshed(rig)
        try region(rig.view, bar, "top-bar-locked", pad: 0)
        try rig.lock(false)
        bar.activeElsewhere = "Finder"
        refreshed(rig)
        try region(rig.view, bar, "top-bar-inactive", pad: 0)
        bar.activeElsewhere = nil
        // An output's details, the dot's popover.
        if let dot = rig.model.outputDots.first, let details = rig.view.outputDetails(for: dot) {
            try alone(details, "popover-output-details")
        }
    }

    func test_theTreesTheGridThePoolAndTheStripDraw() throws {
        let rig = try Rig()
        let view = rig.view
        // The grid: live and armed cells, the browsing edge, Compact, notes; a search.
        var live = try XCTUnwrap(try ShowWindowTests.Rig.load("state").items("events")?.compactMap(\.objectValue).first { $0.text("topic") == "live" })
        live["armed"] = .object(["item": live["item"] ?? .null, "cue": .string("33cc0000-0000-4000-8000-000000000003"),
                                 "position": .object(["item": .number(2), "cue": .number(3)]), "inMs": .number(8_600)])
        rig.store.apply(event: "live", live, now: rig.clock.now)
        refreshed(rig)
        try region(view, view.grid, "grid-live-and-armed")
        if let cell = view.grid.document.cells.first(where: { $0.cell.isLive }) { try region(view, cell, "cell-live", pad: 6) }
        if let cell = view.grid.document.cells.first(where: { $0.cell.isArmed }) { try region(view, cell, "cell-armed", pad: 6) }
        if let header = view.grid.document.headers.first?.view { try region(view, header, "grid-list-header", pad: 2) }
        rig.model.change { $0.showsNotes = true }
        refreshed(rig)
        try region(view, view.grid, "grid-notes")
        rig.model.change { $0.showsNotes = false; $0.showsThumbnails = false }
        refreshed(rig)
        try region(view, view.grid, "grid-compact")
        rig.model.change { $0.showsThumbnails = true }
        rig.model.search(grid: "grace")
        refreshed(rig)
        try region(view, view.grid, "grid-search")
        rig.model.search(grid: "")
        rig.model.browse(.list(ShowWindowTests.list7))
        refreshed(rig)
        try region(view, view.grid, "grid-browsing")
        try region(view, view.left, "left-column-browsing")
        rig.model.browse(.playlist(ShowWindowTests.sunday))
        rig.model.search(library: "faith")
        refreshed(rig)
        try region(view, view.left, "left-column-search")
        rig.model.search(library: "")

        // Area 24 — the cells at their sizes, Changes Only's tag, Compact at the smallest, and a line that ends in "+N".
        for (width, name) in [(180.0, "180"), (320, "320"), (CueTileSize.ceiling, "largest")] {
            rig.model.setCueWidth(width)
            refreshed(rig)
            try region(view, view.grid, "grid-size-\(name)")
        }
        rig.model.setCueWidth(CueTileSize.standard)
        rig.model.change { $0.changesOnly = true }
        refreshed(rig)
        try region(view, view.grid, "grid-changes-only")
        rig.model.change { $0.showsThumbnails = false }
        rig.model.setCueWidth(180)
        refreshed(rig)
        try region(view, view.grid, "grid-compact-180")
        rig.model.change { $0.showsThumbnails = true; $0.changesOnly = false }
        rig.model.setCueWidth(CueTileSize.standard)
        refreshed(rig)
        let base = try rig.cell("Verse 1", at: 1)
        var twelve = base.cell
        twelve.chips = (1...12).map { CueChip(channel: $0, state: $0 == 7 ? .clear : $0 == 5 ? .redundant : .new) }
        for width in [180.0, 212, 320] {
            let cell = CueCellView(cell: twelve, section: base.section, model: rig.model, machineRoot: nil)
            cell.frame = NSRect(x: 0, y: 0, width: width, height: Double(CueCellView.height(cellWidth: width, settings: rig.model.settings)))
            try alone(cell, "cell-twelve-\(Int(width))")
        }

        // The pool: a tile selected, its details in the header; an import under way.
        try rig.tile("dawn.mp4").onClick?(1, NSEvent())
        rig.media("j1", file: "/staging/Ocean loop.mov", state: "running", progress: 0.4)
        refreshed(rig)
        try region(view, view.pool, "pool-selected-importing")

        // The strip: two channels selected, a drop held over a cell, a clip that plays silent.
        rig.model.toggleSelection(1)
        rig.model.toggleSelection(2)
        let id = try rig.tile("dawn.mp4").tile.id
        view.strip.dragOver(.media(id), channel: 3)
        rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(1), "state": .string("playing"),
                                            "content": .object(["kind": .string("media"), "ref": .string("sha256:a"), "label": .string("baptism.mov"),
                                                                "missing": .bool(false), "hasPicture": .bool(true), "hasAudio": .bool(true),
                                                                "loop": .bool(false), "endBehavior": .string("hold"), "durationMs": .number(30_030),
                                                                "positionMs": .number(1_000), "soundFailed": .bool(true)])],
                        now: rig.clock.now)
        refreshed(rig)
        try region(view, view.strip, "strip-selected-drop-nosound")
        if let cell = view.strip.cells.first { try region(view, cell, "strip-cell-media", pad: 4) }
        if let cell = view.strip.cells.first(where: { $0.cell.number == 2 }) { try region(view, cell, "strip-cell-text", pad: 4) }
    }

    // MARK: - Banners, overlays, sheets and popovers (Spec 10 §2, §9, §10, §12–§14)

    func test_theBannersTheOverlaysAndTheSheetsDraw() throws {
        // The engine's banner in its states, over the window.
        let window = MainWindowController()
        let phases: [(String, EngineSupervisor.Phase)] = [("starting", .starting), ("not-responding", .notResponding),
                                                          ("restarting", .restarting(ends: 3, console: ["line one", "line two"]))]
        for (name, phase) in phases {
            window.show(phase)
            window.regions.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
            window.regions.layoutSubtreeIfNeeded()
            try region(window.regions, window.banner, "banner-\(name)", pad: 0)
        }
        window.show(.connected, anotherBuild: AnotherBuild(engine: "0.9.0", app: "1.0.0"))
        window.regions.layoutSubtreeIfNeeded()
        try region(window.regions, window.banner, "banner-another-build", pad: 0)

        // The last state's line over the grid.
        let rig = try Rig()
        rig.store.disconnected()
        rig.store.connected(Hello(api: Hello.api, engine: OCore.appVersion, pid: 2, machine: "7a7a", run: "51e2", mach: "org.lcbc.projecto.engine.51e2"))
        rig.store.apply(state: try ShowWindowTests.Rig.load("state"), now: rig.clock.now)
        try engine(rig) {
            $0["lastState"] = .object(["restored": .bool(true), "writtenAt": .null,
                                       "left": .array([.object(["kind": .string("channel"), "number": .number(4), "why": .string("gone")])])])
        }
        refreshed(rig)
        try region(rig.view, rig.view.grid, "grid-restore-line")

        // The keys overlay and the command bar (Spec 10 §9).
        var catalog = try ShowWindowTests.Rig.load("catalog")
        var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
        var settings = try XCTUnwrap(machine["settings"]?.objectValue)
        settings["commandBar"] = .bool(true)
        machine["settings"] = .object(settings)
        catalog["machine"] = .object(machine)
        rig.store.apply(catalog: catalog)
        rig.window.keys.typeInBar("Stack 1 Blackout TOGGLE")
        refreshed(rig)
        try shoot(rig.view, "show-window-command-bar")
        rig.view.layoutLabel = { _ in nil }
        rig.view.showKeys()
        try shoot(rig.view, "show-window-keys-overlay")
        rig.view.hideKeys()

        // The sheets: snapshots and kept versions.
        let sheets = try Rig()
        sheets.view.restoreSnapshot()
        sheets.answers.last?(.answer(try ShowWindowTests.Rig.load("snapshots")))
        if let sheet = sheets.view.sheetView { try alone(sheet, "sheet-snapshots") }
        sheets.view.closeSheet()
        let header = try XCTUnwrap(sheets.view.grid.document.headers.compactMap { $0.view as? ListHeaderView }.first)
        try XCTUnwrap(header.menuNow?.entry("Restore a Version…")).choose()
        var answer = try ShowWindowTests.Rig.load("versions-42")
        answer["versions"] = .array([.object(["version": .number(16), "keptAt": .string("2026-11-01T09:12:00Z"), "title": .string("Great Is Thy Faithfulness"), "cues": .number(14)]),
                                     .object(["version": .number(15), "keptAt": .string("2026-10-25T08:40:00Z"), "title": .string("Great Is Thy Faithfulness"), "cues": .number(12)])])
        sheets.answers.last?(.answer(answer))
        if let sheet = sheets.view.sheetView { try alone(sheet, "sheet-versions") }
        sheets.view.closeSheet()

        // The popovers: a cue's note, its time trigger, a tile's defaults, the channels a drop on a cue offers.
        let cell = try sheets.cell("Verse 1", at: 1)
        let menu = sheets.view.grid.cueMenu(for: cell)
        try XCTUnwrap(menu.entry("Note…")).choose()
        if let prompt = sheets.view.prompt { try alone(prompt, "popover-note") }
        sheets.view.closePrompt()
        try XCTUnwrap(menu.entry("Time after Previous…")).choose()
        if let prompt = sheets.view.prompt { try alone(prompt, "popover-time-after") }
        sheets.view.closePrompt()
        try XCTUnwrap(try sheets.tile("dawn.mp4").menuNow?.entry("Defaults…")).choose()
        if let made = sheets.view.defaultsPanel { try alone(made.panel, "popover-media-defaults") }
        sheets.view.closePrompt()
        // Area 26 — Defaults… on the media inspector: a video with its own points, a still.
        try XCTUnwrap(try sheets.tile("mountains.mp4").menuNow?.entry("Defaults…")).choose()
        if let made = sheets.view.defaultsPanel { try alone(made.panel, "popover-media-defaults-video") }
        sheets.view.closePrompt()
        try XCTUnwrap(try sheets.tile("cross.png").menuNow?.entry("Defaults…")).choose()
        if let made = sheets.view.defaultsPanel { try alone(made.panel, "popover-media-defaults-still") }
        sheets.view.closePrompt()
        // G-114 — a cue's content popover on a video: the same Thumbnail row.
        let mountains = try sheets.tile("mountains.mp4").tile.id
        try alone(EditPopovers.content(model: sheets.model, machineRoot: sheets.view.machineRoot,
                                       draft: ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: mountains, inMs: 5_005))),
                  "popover-media-write-video")
        XCTAssertTrue(try sheets.cell("Verse 1").accept(.media(try sheets.tile("dawn.mp4").tile.id)))
        if let picker = sheets.view.picker { try alone(picker, "popover-channel-picker") }
        sheets.view.closePrompt()
        if let playlist = sheets.model.store.catalog?.playlist(uuid: ShowWindowTests.sunday)?.playlist {
            let schedule = Prompts.schedule(playlist, model: sheets.model)
            schedule.panel.finish()
            try alone(schedule.panel, "popover-playlist-date")
        }

        // The first-run sheet, the lock's sheets and the output confirmation (Spec 10 §11–§13).
        let home = URL(fileURLWithPath: "/Users/operator")
        let first = FirstRunModel(home: home, places: MediaPlaces(home: home.path, isOnStartupVolume: { _ in true }), contents: { _ in nil })
        try swiftUI(FirstRunSheet(model: first, start: { _ in }), size: NSSize(width: 520, height: 420), "sheet-first-run")
        let lock = sheets.model.lock
        let observer = LockObserver(lock: lock, reducesMotion: { false })
        try engine(sheets) { $0["lock"] = .bool(true); $0["passcode"] = .bool(true) }
        lock.openUnlock(from: .window)
        try swiftUI(LockSheetView(observer: observer), size: NSSize(width: 420, height: 190), "sheet-lock-unlock")
        try engine(sheets) { $0["lock"] = .bool(false); $0["passcode"] = .bool(true) }
        lock.openPasscode(from: .window)
        try swiftUI(LockSheetView(observer: observer), size: NSSize(width: 420, height: 260), "sheet-lock-change")
        lock.close()
        if let screen = NSScreen.screens.first {
            let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
            let device = try JSONCoding.encode(GuardedCommand(.edit(EditCommand(.numbered(.output, 2), .set(path: "device", value: .string("display:AB"))))))
            let confirmation = OutputConfirmation(output: 2, applied: [AppliedEdit(command: device, inverse: nil)], now: 0)
            let panel = OutputConfirmationPanel(confirmation: confirmation, screen: screen, clock: StepClock()) { _, _, _ in }
            if let made = NSApplication.shared.windows.first(where: { !before.contains(ObjectIdentifier($0)) }), let content = made.contentView {
                try alone(content, "panel-output-confirmation")
            }
            _ = panel
        }
    }

    // MARK: - Area 27, the end action (Spec 10 §7, Spec 11 §4)

    /// Drawn as `docs/mockups/end-actions.mockup.html` has them: the Transport tab under Clear (its line and ramp), under
    /// Hold, and with several channels; the clear's form; Defaults… and a cue's content popover with Clear chosen.
    func test_theEndActionsDraw() throws {
        let rig = try Rig()
        let view = rig.view
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        view.tabs.show(.transport)
        rig.model.selectOnly(1)
        func channel1(_ end: String, offsetMs: JSONValue) {
            rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(1), "state": .string("playing"),
                                                "content": .object(["kind": .string("media"), "ref": .string("sha256:a"), "label": .string("long.mov"),
                                                                    "missing": .bool(false), "hasPicture": .bool(true), "hasAudio": .bool(false),
                                                                    "loop": .bool(false), "endBehavior": .string(end), "durationMs": .number(120_000),
                                                                    "positionMs": .number(70_000), "endTransition": .object(["ref": .number(2), "ms": .number(5_000)]),
                                                                    "endOffsetMs": offsetMs, "endStartMs": .number(85_000)])],
                            now: rig.clock.now)
            refreshed(rig)
        }
        channel1("clear", offsetMs: .null)
        try region(view, view.tabs, "region-transport-clear")
        if let form = view.tabs.transport.openClearForm() {
            form.panel.finish()
            try alone(form.panel, "popover-clear-form")
        }
        view.closePrompt()
        channel1("hold", offsetMs: .number(3_000))
        try region(view, view.tabs, "region-transport-hold")
        rig.model.selectAll()
        refreshed(rig)
        try region(view, view.tabs, "region-transport-several-line")

        // Defaults… with Clear chosen and a transition of its own.
        try XCTUnwrap(try rig.tile("mountains.mp4").menuNow?.entry("Defaults…")).choose()
        if let made = view.defaultsPanel {
            let inspector = made.inspector
            inspector.endAction.selectItem(withTitle: "Clear")
            _ = inspector.endAction.sendAction(inspector.endAction.action, to: inspector.endAction.target)
            inspector.clearTransition.selectItem(withTitle: "3 Fade through black")
            _ = inspector.clearTransition.sendAction(inspector.clearTransition.action, to: inspector.clearTransition.target)
            inspector.startsField.stringValue = "4"
            inspector.applyClear(inspector.startsField)
            try alone(made.panel, "popover-media-defaults-clear")
        }
        view.closePrompt()
        // A cue's content popover: Item's Default, then Clear with the item's transition drawn dim.
        let mountains = try rig.tile("mountains.mp4").tile.id
        let content = EditPopovers.content(model: rig.model, machineRoot: view.machineRoot,
                                           draft: ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: mountains)))
        try alone(content, "popover-media-write-end-default")
        if let inspector = content.subviews.compactMap({ $0 as? MediaInspectorView }).first {
            inspector.endAction.selectItem(withTitle: "Clear")
            _ = inspector.endAction.sendAction(inspector.endAction.action, to: inspector.endAction.target)
            try alone(content, "popover-media-write-end-clear")
        }
    }

    // MARK: - Edit mode (Spec 11 §2–§9)

    /// Spec 10 §6 and Spec 11 §4–§5 as corrected 2026-12-07 (Area 25), drawn as `docs/mockups/sections.mockup.html`
    /// has them: list 42 with its Chorus duplicated, so a Chorus and its copy stand side by side, each with its start;
    /// in the show grid (pictures, Compact, Compact without chips), on the cue grid's band, with the inspector's color
    /// button, and in the text editor's document and sheet view.
    func test_sectionsDraw() throws {
        let rig = try Rig()
        let view = rig.view
        var answer = try ShowWindowTests.Rig.load("list-42")
        var list = try XCTUnwrap(ListDocument(answer: answer)).list
        var copy = list.cues[3]
        copy.uuid = UUID(uuidString: "5ec70000-0000-4000-8000-000000000099") ?? UUID()
        copy.sectionUuid = UUID(uuidString: "5ec70000-0000-4000-8000-000000000001")
        list.cues.append(copy)
        answer["list"] = try JSONCoding.encode(list)
        rig.store.apply(list: answer)
        refreshed(rig)
        try region(view, view.grid, "sections-grid")
        if let cell = view.grid.document.cells.first(where: { $0.cell.startsSection && $0.cell.number == 5 }) { try region(view, cell, "sections-cell-start", pad: 6) }
        rig.model.change { $0.showsThumbnails = false }
        refreshed(rig)
        try region(view, view.grid, "sections-grid-compact")
        rig.model.change { $0.showsChips = false }
        refreshed(rig)
        try region(view, view.grid, "sections-grid-compact-nochips")
        rig.model.change { $0.showsChips = true; $0.showsThumbnails = true }

        rig.view.enterEdit()
        rig.model.editing.click(cue: 4, row: .header)
        refreshed(rig)
        try region(view, view.workspace, "sections-band")
        try region(view, view.inspector, "sections-inspector")
        rig.model.editing.show(page: .text)
        refreshed(rig)
        try shoot(view, "sections-text")
        try region(view, view.workspace, "sections-text-document")
        rig.model.editing.text.setSheet(true)
        refreshed(rig)
        try region(view, view.workspace, "sections-sheet")
        rig.model.editing.text.setSheet(false)
    }

    func test_editModesPagesAndPopoversDraw() throws {
        let rig = try Rig()
        rig.view.enterEdit()
        rig.model.editing.click(cue: 2, row: .channel(2))
        refreshed(rig)
        let view = rig.view
        try shoot(view, "edit-cues")
        try region(view, view.topBar, "edit-top-bar", pad: 0)
        try region(view, view.browser, "edit-browser-playlists")
        try region(view, view.workspace, "edit-cue-grid")
        try region(view, view.previewPanel, "edit-preview")
        try region(view, view.programPanel, "edit-program")
        try region(view, view.inspector, "edit-inspector")
        // Spec 11 §4, "Attributes" (Area 23): channel 1's lanes open, channel 2's open and hidden from the Preview,
        // and the folded clock's toggle on, its lanes waiting for the row to open.
        for row in [0, 1, 2] { rig.model.editing.toggleLanes(row: row) }
        rig.model.editing.toggleHidden(row: 1)
        refreshed(rig)
        try region(view, view.workspace, "edit-cue-grid-lanes")
        try shoot(view, "edit-cues-lanes")
        // G-62 and G-65: channel 1 showing its transition lane alone, the grid zoomed in and scrolled right, cue 1's
        // dissolve pinned at the lanes' left edge while it still tracks.
        rig.model.editing.toggleHidden(row: 1)
        for kind in [CueAttribute.Kind.audioTransition, .grade] { rig.model.editing.toggleLaneKind(row: 0, kind) }
        rig.model.editing.zoom(to: 300)
        refreshed(rig)
        view.workspace.grid.scroll(toX: 420)
        try region(view, view.workspace, "edit-cue-grid-lanes-pinned")
        rig.model.editing.zoom(to: CueGridZoom.standard)
        for kind in [CueAttribute.Kind.audioTransition, .grade] { rig.model.editing.toggleLaneKind(row: 0, kind) }
        for row in [0, 1, 2] { rig.model.editing.toggleLanes(row: row) }
        rig.model.editing.show(tab: .media)
        refreshed(rig)
        try region(view, view.browser, "edit-browser-media")
        rig.model.editing.show(tab: .library)
        refreshed(rig)
        try region(view, view.browser, "edit-browser-library")

        // The content popover and a chip's form, from the inspector (Spec 11 §4).
        rig.model.editing.click(cue: 1, row: .channel(1))
        refreshed(rig)
        view.inspector.stateControl.segments[0].press()
        if let prompt = view.prompt { try alone(prompt, "popover-edit-content") }
        // Area 26 — the chooser's Choose opens the content popover on the item, with the media inspector.
        if let chooser = view.prompt, let picker = chooser.subviews.compactMap({ $0 as? MediaPickerView }).first,
           let mountains = rig.model.store.media.first(where: { $0.entry.path.hasSuffix("mountains.mp4") })?.id {
            picker.pick(mountains)
            chooser.commit()
            if let prompt = view.prompt { try alone(prompt, "popover-edit-content-media") }
        }
        view.closePrompt()
        if view.inspector.chipButtons.count > 2 {
            view.inspector.chipButtons[2].press()
            if let prompt = view.prompt { try alone(prompt, "popover-edit-chip") }
            view.closePrompt()
        }
        let (browser, _) = CommandBrowser.panel(model: rig.model, macro: nil) { _ in }
        browser.finish()
        try alone(browser, "popover-command-browser")
        // Area 29 — a macro's browser with a write's form, a field set on an object, and a command with no form.
        let (macroPanel, macroBrowser) = CommandBrowser.panel(model: rig.model, scope: .macro(99), action: "Add") { _ in }
        macroPanel.finish()
        _ = macroBrowser.select(.write)
        macroBrowser.set("rider.transition", .bool(true))
        try alone(macroPanel, "popover-command-browser-write")
        macroBrowser.search.stringValue = "operator lock"
        macroBrowser.filter("operator lock")
        _ = macroBrowser.select(.object(.settings), field: "operatorLock.enabled")
        try alone(macroPanel, "popover-command-browser-field")
        if case .success(let entry) = CommandText.parse("channel 1 freeze on") {
            let (later, _) = CommandBrowser.panel(model: rig.model, scope: .macro(99), action: "Add", opening: entry.command) { _ in }
            later.finish()
            try alone(later, "popover-command-browser-later")
        }

        for page in [EditPage.text, .stacks, .channels, .presets] {
            rig.model.editing.show(page: page)
            refreshed(rig)
            try shoot(view, "edit-\(page)")
        }
        rig.model.editing.show(page: .objects)
        for (key, name) in [(ObjectKey(.grade, 1), "grade"), (ObjectKey(.transition, 3), "transition"), (ObjectKey(.audioTransition, 2), "audio-transition"),
                            (ObjectKey(.textStyle, 1), "text-style"), (ObjectKey(.macro, 2), "macro")] {
            rig.model.editing.selectObject(key)
            refreshed(rig)
            try shoot(view, "edit-objects-\(name)")
            try region(view, view.workspace, "stage-\(name)")
        }
        // The playheads on the stage, mid-run (Spec 11 §9): the transition's over its curve, the audio transition's on
        // its lanes, as Play draws them.
        let stage = view.workspace.objects.stage
        rig.model.editing.selectObject(ObjectKey(.transition, 3))
        refreshed(rig)
        stage.seek(toMs: Int(Double(stage.scrub.durationMs) * 0.4))
        try region(view, view.workspace, "stage-transition-playhead")
        rig.model.editing.selectObject(ObjectKey(.audioTransition, 2))
        refreshed(rig)
        stage.seek(toMs: Int(Double(stage.scrub.durationMs) * 0.4))
        refreshed(rig)
        try region(view, view.workspace, "stage-audio-transition-playhead")
        stage.lanes.playhead = nil
    }

    // MARK: - The Settings window (Spec 10 §11)

    func test_everySettingsPageAndQuestionDraws() throws {
        let rig = try ShowWindowTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: SystemAppClock())
        for page in SettingsPage.allCases {
            observer.page = page
            try swiftUI(SettingsView(observer: observer), size: NSSize(width: 920, height: 640), "settings-\(page.rawValue)")
        }
        let questions: [(String, SettingsQuestion)] = [
            ("output-presenting", .outputPresenting(output: 1, removing: false)),
            ("needs-restart", .needsRestart(rate: FrameRate(num: 30, den: 1))),
            ("audio-output-in-use", .audioOutputInUse(audioOutput: 1, removing: true)),
            ("replace-keys", .replaceKeys(count: 4)),
            ("media-root", .mediaRoot),
            ("library-mode", .libraryMode),
            ("lower-count", .lowerCount(timers: true, losing: [3])),
            ("osc-in-use", .oscInUse),
            ("lan-clients", .lanClients(2)),
        ]
        for (name, question) in questions {
            try swiftUI(QuestionSheet(question: question, observer: observer), size: NSSize(width: 460, height: 220), "settings-question-\(name)")
        }
    }
}
