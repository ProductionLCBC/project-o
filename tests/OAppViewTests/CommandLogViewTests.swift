import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// The `commands` topic's events, as the engine sends them (Spec 2 §9; tests/fixtures/api-v1/events.json).
enum LogLines {
    static func ts(_ ms: Int) -> String {
        String(format: "2026-12-08T%02d:%02d:%02d.%03d-05:00", 9 + ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    static func line(_ seq: Int, _ text: String, source: String = "key", at ms: Int = 0, group: String? = nil, result: String = "ok",
                     fire: (by: Int, cue: Int, label: String?)? = nil, macro: Int? = nil, inMacro: Int? = nil) -> [String: JSONValue] {
        var from: [String: JSONValue] = ["kind": .string(source)]
        if let inMacro { from["macro"] = .number(Double(inMacro)) }
        var command: [String: JSONValue] = ["cmd": .string(String(text.split(separator: " ").first ?? ""))]
        if let macro { command = ["cmd": .string("macro.run"), "macro": .number(Double(macro))] }
        var fields: [String: JSONValue] = ["type": .string("event"), "topic": .string("commands"), "seq": .number(Double(seq)),
                                           "ts": .string(ts(ms)), "source": .object(from), "text": .string(text), "result": .string(result),
                                           "kind": .string("runtime"), "undo": .string("runtime"), "command": .object(command),
                                           "group": .string(group ?? "g-\(seq)")]
        if let fire {
            var record: [String: JSONValue] = ["by": .number(Double(fire.by)), "cue": .number(Double(fire.cue)), "listTitle": .string("Doxology")]
            if let label = fire.label { record["label"] = .string(label) }
            fields["fire"] = .object(record)
        }
        return fields
    }

    static func refusal(after seq: Int, _ text: String, source: String = "osc", at ms: Int = 0, reason: String) -> [String: JSONValue] {
        ["type": .string("event"), "topic": .string("commands"), "seq": .number(Double(seq)), "ts": .string(ts(ms)),
         "source": .object(["kind": .string(source)]), "text": .string(text), "result": .string("rejected"), "reason": .string(reason)]
    }

    static func note(_ seq: Int, _ text: String, source: String = "ui", at ms: Int = 0) -> [String: JSONValue] {
        ["type": .string("event"), "topic": .string("commands"), "seq": .number(Double(seq)), "ts": .string(ts(ms)), "kind": .string("note"),
         "source": .object(["kind": .string(source)]), "text": .string(text), "note": .object(["event": .string("browse")])]
    }
}

/// Spec 10 §9 as corrected 2026-12-08 and §18, "Area 28, the command log" — "The views: the click and the copy; collapse
/// and the divider, its height kept; following, and holding while scrolled back or under the pointer; the bar and the
/// log on the spacing rule; the audits and the renders; at 1440 by 900, under both pseudolanguages, nothing clipped."
@MainActor
final class CommandLogViewTests: XCTestCase {
    @MainActor
    final class Rig {
        let clock = StepClock()
        let store = ShowStore()
        let model: ShowModel
        let window: MainWindowController
        var sent: [EngineRequest] = []
        let board = NSPasteboard(name: NSPasteboard.Name("org.lcbc.projecto.tests.log.\(UUID().uuidString)"))
        var menus: [NSMenu] = []
        var view: ShowWindowView { window.regions }
        var log: CommandLogView { view.commandLog }

        init(size: NSSize = NSSize(width: 1440, height: 900), bar: Bool = true) throws {
            model = ShowModel(store: store, clock: clock)
            window = MainWindowController(model: model, mach: nil, clock: clock)
            model.transmit = { [unowned self] request, _ in self.sent.append(request) }
            store.connected(Hello(api: Hello.api, engine: OCore.appVersion, pid: 1, machine: "7a7a", run: "51e2", mach: "org.lcbc.projecto.engine.51e2"))
            var catalog = try ShowWindowTests.Rig.load("catalog")
            var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
            var settings = try XCTUnwrap(machine["settings"]?.objectValue)
            settings["commandBar"] = .bool(bar)
            machine["settings"] = .object(settings)
            catalog["machine"] = .object(machine)
            store.apply(catalog: catalog)
            store.apply(media: try ShowWindowTests.Rig.load("media"))
            for name in ["list-42", "list-7", "list-local"] { store.apply(list: try ShowWindowTests.Rig.load(name)) }
            store.apply(state: try ShowWindowTests.Rig.load("state"), now: clock.now)
            // The `commands` answer: nothing before this connection.
            store.apply(commands: ["run": .string("51e2"), "lines": .array([])])
            log.pasteboard = { [board] in board }
            log.showMenu = { [unowned self] menu, _, _ in self.menus.append(menu) }
            resize(size)
        }

        func resize(_ size: NSSize) {
            view.frame = NSRect(origin: .zero, size: size)
            view.refreshAll()
            view.layoutSubtreeIfNeeded()
        }

        func add(_ fields: [String: JSONValue]) {
            store.apply(event: "commands", fields, now: clock.now)
            view.layoutSubtreeIfNeeded()
        }

        /// `count` lines that don't fold, two seconds apart.
        func addLines(_ count: Int, from first: Int = 1) {
            for seq in first..<(first + count) { add(LogLines.line(seq, "channel \(seq) clear", at: seq * 2000)) }
        }

        /// The words each row shows: its command, in order.
        var commands: [String] { log.rows.map { $0.entry.isMark ? "—" : CommandLogWording.command($0.entry.line) } }

        func line(_ row: Int, file: StaticString = #filePath, line: UInt = #line) throws -> CommandLogLineView {
            try XCTUnwrap(log.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandLogLineView, "row \(row)", file: file, line: line)
        }

        /// The row at the top of the lines' area, by what it holds.
        var topRow: Int? {
            let range = log.table.rows(in: log.scroll.contentView.bounds)
            return range.length > 0 ? log.rows[range.location].id : nil
        }

        func scrollLines(to y: CGFloat) {
            let clip = log.scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: y))
            log.scroll.reflectScrolledClipView(clip)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: log.scroll)
        }
    }

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// A key-down as the system would hand it over.
    private func event(_ key: String, command: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws -> NSEvent {
        let stroke = try XCTUnwrap(KeyStroke(key, command: command), "\(key) is not a key name", file: file, line: line)
        var flags: NSEvent.ModifierFlags = []
        if stroke.ctrl { flags.insert(.control) }
        if stroke.alt { flags.insert(.option) }
        if stroke.shift { flags.insert(.shift) }
        if stroke.command { flags.insert(.command) }
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                              characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: stroke.code),
                             file: file, line: line)
    }

    // MARK: - Where it stands (Spec 10 §4, §9)

    /// "While the command bar is on, in show mode, a panel at the top of the center, over the bar"; "While the bar is
    /// off, and in edit mode, the panel isn't there and the grid takes its place."
    func test_theLogStandsOverTheBarAtTheTopOfTheCenterWhileTheBarIsOn() throws {
        let off = try Rig(bar: false)
        XCTAssertTrue(off.log.isHidden)
        XCTAssertTrue(off.view.logDivider.isHidden)
        let centerTop = off.view.grid.frame.minY
        let rig = try Rig()
        let log = rig.log
        let bar = rig.view.commandBar
        let grid = rig.view.grid
        XCTAssertFalse(log.isHidden)
        XCTAssertEqual(log.frame.minY, centerTop, "at the top of the center")
        XCTAssertEqual(log.frame.minX, grid.frame.minX)
        XCTAssertEqual(log.frame.width, grid.frame.width)
        XCTAssertEqual(log.frame.height, 194, "it starts at its first row and five lines, 194 points (G-152)")
        XCTAssertEqual(bar.frame.minY, log.frame.maxY + 4, "the bar under it, a gap apart")
        XCTAssertEqual(bar.frame.height, 76, "So the bar is 76 points high (G-155)")
        XCTAssertEqual(grid.frame.minY, bar.frame.maxY + 4)
        XCTAssertEqual(log.layer?.cornerRadius, 6, "a panel")
        XCTAssertNotNil(log.outline)
        XCTAssertFalse(rig.view.logDivider.isHidden)
        XCTAssertEqual(rig.view.logDivider.frame.midY, log.frame.maxY + 2, "A divider under the log, in the gap")
        // Edit mode has no place for it.
        rig.view.enterEdit()
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(log.isHidden)
        XCTAssertTrue(rig.view.logDivider.isHidden)
        rig.view.leaveEdit()
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(log.isHidden)
        XCTAssertEqual(log.frame.height, 194)
    }

    /// Spec 10 §9 on §4's spacing rule — "Its first row, 12 points from its top and sides ...; then, at the right, Sources
    /// (a picker button), a search field and the – button"; the lines "12 under it as list rows of 26, ending 12 above the
    /// panel's foot"; the bar's "regular field 12 points from its top and sides ... and under it, 8 points below the field
    /// and 12 above the panel's foot, one line at secondary size".
    func test_theFirstRowTheLinesAndTheBarStandOnTheSpacingRule() throws {
        let rig = try Rig()
        let log = rig.log
        let w = log.bounds.width
        XCTAssertEqual(log.collapse.frame, NSRect(x: w - 12 - 28, y: 12, width: 28, height: 28), "the – button at the far 12")
        XCTAssertEqual(log.search.frame.maxX, log.collapse.frame.minX - 8, "controls 8 apart")
        XCTAssertEqual(log.search.frame.width, 200)
        XCTAssertEqual(log.sources.frame.maxX, log.search.frame.minX - 8)
        XCTAssertGreaterThanOrEqual(log.sources.frame.width, 112)
        for control in [log.search, log.sources, log.collapse] as [NSView] {
            XCTAssertEqual(control.frame.minY, 12, "\(type(of: control)) 12 from the top")
            XCTAssertEqual(control.frame.height, 28, "regular")
        }
        XCTAssertEqual(log.title.frame.minX, 12)
        XCTAssertEqual(log.title.frame.midY, 26, accuracy: 0.5, "on the first row's middle")
        XCTAssertEqual(log.count.frame.minX, log.title.frame.maxX + 8)
        XCTAssertEqual(log.count.frame.midY, 26, accuracy: 0.5)
        XCTAssertEqual(log.scroll.frame, NSRect(x: 4, y: 52, width: w - 8, height: 194 - 52 - 12), "the lines 12 under the row, 4 in, 12 above the foot")
        XCTAssertEqual(log.scroll.frame.height, 5 * 26, "five lines")
        XCTAssertEqual(log.table.rowHeight, 26)
        let bar = rig.view.commandBar
        XCTAssertEqual(bar.field.frame, NSRect(x: 12, y: 12, width: bar.bounds.width - 24, height: 28))
        XCTAssertEqual(bar.preview.frame.minX, 12)
        XCTAssertEqual(bar.preview.frame.minY, bar.field.frame.maxY + 8)
        XCTAssertEqual(bar.preview.frame.height, 16)
        XCTAssertEqual(bar.bounds.height - bar.preview.frame.maxY, 12)
        // A line's words at the panel's 12: the list 4 in, the row's words 8 in.
        rig.addLines(1)
        let places = try rig.line(0).places
        XCTAssertEqual(log.scroll.frame.minX + places.time.minX, 12)
    }

    // MARK: - A line (Spec 10 §4's Log line, §9 "A line" and "Under what ran it")

    func test_aLineShowsItsTimeSourceCommandAndResultUnderWhatRanIt() throws {
        let rig = try Rig()
        rig.add(LogLines.line(1, "next", source: "key", at: 3_000, group: "g1"))
        rig.add(LogLines.line(2, "channel 2 text \"Holy, holy, holy\"", source: "cue", at: 3_001, group: "g1", fire: (1, 3, "Verse 1")))
        rig.add(LogLines.line(3, "macro 4", source: "cue", at: 3_002, group: "g1", fire: (1, 3, "Verse 1"), macro: 4))
        rig.add(LogLines.line(4, "stack 1 blackout off", source: "macro", at: 3_003, group: "g1", result: "noop", inMacro: 4))
        rig.add(LogLines.refusal(after: 4, "/o/chanel/2/clear", at: 9_000, reason: "badAddress: no such address"))
        XCTAssertEqual(rig.commands, ["next", "channel 2 text \"Holy, holy, holy\"", "macro 4", "stack 1 blackout off", "/o/chanel/2/clear"])
        XCTAssertEqual(rig.log.rows.map(\.depth), [0, 1, 1, 2, 0], "a cue's lines under the line that fired it, a macro's under its line")
        let next = try rig.line(0).words
        XCTAssertEqual(next.time, CommandLogWording.time(LogLines.ts(3_000)))
        XCTAssertEqual(next.source, "Key")
        XCTAssertEqual(next.extras, ["→ cue 3 · Verse 1"], "that line names the cue after its command")
        XCTAssertEqual(next.result, "done")
        let inCue = try rig.line(1).words
        XCTAssertEqual(inCue.source, "", "The source is its words (§15), on a line that sits under no other (G-143)")
        let inMacro = try rig.line(3)
        XCTAssertEqual(inMacro.words.result, "no change")
        XCTAssertEqual(inMacro.places.command.minX - (try rig.line(0).places.command.minX), 32, "indented 16 points a level")
        let refused = try rig.line(4).words
        XCTAssertEqual(refused.source, "OSC")
        XCTAssertEqual(refused.result, "refused: no such address")
        XCTAssertEqual(refused.tone, .red)
        // "each column as wide as its longest words, 12 apart".
        let places = try rig.line(0).places
        XCTAssertEqual(places.source.minX, places.time.maxX + 12)
        XCTAssertEqual(places.command.minX, places.source.maxX + 12)
        XCTAssertEqual(places.result.maxX, try rig.line(0).bounds.width - 8, "the result ending at the far 12")
        XCTAssertFalse(places.commandCut)
        XCTAssertFalse(places.resultCut)
        // VoiceOver: its time, source, command and result, and what it sits under.
        XCTAssertEqual(try rig.line(1).accessibilityLabel(),
                       CommandLogWording.voice(rig.log.rows[1], parent: rig.store.commandLog.entry(rig.log.rows[0].id)))
        XCTAssertTrue(try rig.line(1).accessibilityLabel()?.hasSuffix("in cue 3, Verse 1") ?? false)
        // The count: "312 lines".
        XCTAssertEqual(rig.log.count.stringValue, "5 lines")
    }

    /// "A line too long for its row cuts its command short with "…" first, down to a third of the row, then the reason;
    /// its tooltip gives it whole."
    func test_aLongLineCutsItsCommandFirstThenTheReasonAndItsTooltipGivesItWhole() throws {
        var words = CommandLogLineView.Words()
        words.time = "9:14:03 AM"
        words.source = "OSC"
        words.command = String(repeating: "channel 1 text \"long\" ", count: 20)
        words.result = "refused: " + String(repeating: "a reason ", count: 30)
        let columns = CommandLogLineView.Columns(time: 70, source: 30)
        let places = CommandLogLineView.places(words, columns: columns, width: 900, height: 26)
        XCTAssertTrue(places.commandCut)
        XCTAssertTrue(places.resultCut)
        XCTAssertEqual(places.commandArea.width, 300, accuracy: 0.5, "down to a third of the row")
        XCTAssertEqual(places.result.maxX, 892)
        XCTAssertEqual(places.result.minX, places.commandArea.maxX + 12)
        // A short reason with a long command: the command alone gives way.
        words.result = "refused: onAir"
        let shortReason = CommandLogLineView.places(words, columns: columns, width: 900, height: 26)
        XCTAssertTrue(shortReason.commandCut)
        XCTAssertFalse(shortReason.resultCut)
        XCTAssertEqual(shortReason.result.minX, shortReason.commandArea.maxX + 12)
        // The tooltips.
        let rig = try Rig()
        rig.add(LogLines.line(1, "next", at: 3_482))
        let line = try rig.line(0)
        line.frame = NSRect(x: 0, y: 0, width: 900, height: 26)
        XCTAssertEqual(line.tooltip(at: NSPoint(x: line.places.time.midX, y: 13)), CommandLogWording.timeToTheMillisecond(LogLines.ts(3_482)),
                       "its tooltip to the millisecond (G-142)")
        XCTAssertEqual(line.tooltip(at: NSPoint(x: line.places.command.midX, y: 13)), "next")
        XCTAssertEqual(line.tooltip(at: NSPoint(x: line.places.result.midX, y: 13)), "done")
    }

    /// "A note's words are dim, in SF Pro"; "a new run's mark is its words, dim at small size, centered on a hairline".
    func test_aNoteAndANewRunsMark() throws {
        let rig = try Rig()
        rig.model.setCommandLogFilter { $0.notes = true }
        rig.add(LogLines.note(1, "Engine started"))
        rig.add(LogLines.line(2, "next", at: 1_000))
        XCTAssertTrue(try rig.line(0).words.isNote)
        XCTAssertNil(try rig.line(0).words.result, "a note has no result")
        // Another run of the engine.
        rig.store.connected(Hello(api: Hello.api, engine: OCore.appVersion, pid: 2, machine: "7a7a", run: "9c0d", mach: "org.lcbc.projecto.engine.9c0d"))
        rig.store.apply(commands: ["run": .string("9c0d"), "lines": .array([.object(LogLines.line(1, "previous", at: 20_000).filter { $0.key != "type" && $0.key != "topic" })])])
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.commands, ["Engine started", "next", "—", "previous"])
        let mark = try rig.line(2)
        XCTAssertEqual(mark.words.mark, CommandLogWording.mark(rig.log.rows[2].entry))
        XCTAssertFalse(rig.log.tableView(rig.log.table, shouldSelectRow: 2), "a mark is no line")
        XCTAssertNil(mark.tooltip(at: NSPoint(x: 100, y: 13)))
    }

    // MARK: - A click, the selection, the menu and the copy (G-146, G-147)

    /// "A click on a line selects it and puts its command in the bar, unsent, the bar taking the focus with the caret at
    /// the end, so Return sends it and Escape leaves it; a note puts nothing there. What a click puts in the bar doesn't
    /// join ↑ and ↓'s commands, which are those sent. ⇧-click and ⌘-click select lines without touching the bar, the log
    /// taking the focus."
    func test_aClickPutsTheCommandInTheBarUnsentWithTheCaretAtTheEnd() throws {
        let rig = try Rig()
        rig.model.setCommandLogFilter { $0.notes = true }
        rig.add(LogLines.line(1, "channel 2 clear", at: 1_000))
        rig.add(LogLines.line(2, "stack 1 blackout toggle", at: 3_000))
        rig.add(LogLines.note(3, "Screen released", at: 5_000))
        let window = rig.window.window
        rig.log.click(row: 1)
        XCTAssertEqual(rig.log.selected, [rig.log.rows[1].id])
        let field = rig.view.commandBar.field
        XCTAssertEqual(field.stringValue, "stack 1 blackout toggle")
        XCTAssertEqual(rig.view.keys.bar.text, "stack 1 blackout toggle")
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "the bar takes the focus")
        XCTAssertTrue(editor.delegate === field)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 23, length: 0), "the caret at the end")
        XCTAssertEqual(rig.sent.count, 0, "unsent")
        // ↑ recalls only what was sent: nothing yet.
        rig.view.commandBar.recall(earlier: true)
        XCTAssertNotEqual(rig.view.commandBar.field.stringValue, "channel 2 clear")
        // ⇧-click and ⌘-click select lines, the log taking the focus, the bar untouched.
        rig.view.putInCommandBar("")
        rig.log.click(row: 0, modifiers: .shift)
        XCTAssertEqual(rig.log.selected, Set(rig.log.rows[0...1].map(\.id)))
        XCTAssertTrue(window.firstResponder === rig.log.table)
        XCTAssertEqual(rig.view.keys.bar.text, "")
        rig.log.click(row: 1, modifiers: .command)
        XCTAssertEqual(rig.log.selected, [rig.log.rows[0].id])
        // A note puts nothing there.
        rig.log.click(row: 2)
        XCTAssertEqual(rig.view.keys.bar.text, "")
        XCTAssertTrue(window.firstResponder === rig.log.table)
    }

    /// "⌘C copies the selected lines as they are shown, one a row, a tab between the columns and two spaces a level before
    /// a command (G-147)"; "A line's menu, on a secondary click or ⌃Return, holds Copy and Put in Command Bar"; "⌥Return
    /// puts the focused line's command in the bar" (§15).
    func test_theCopyTheLinesMenuAndTheKeys() throws {
        let rig = try Rig()
        rig.add(LogLines.line(1, "next", at: 1_000, group: "g1"))
        rig.add(LogLines.line(2, "channel 2 clear", source: "cue", at: 1_001, group: "g1", fire: (1, 3, "Verse 1")))
        rig.window.window.makeFirstResponder(rig.log.table)
        rig.log.click(row: 0, modifiers: .command)
        rig.log.click(row: 1, modifiers: .command)
        XCTAssertTrue(rig.log.handle(try event("c", command: true)))
        let time1 = CommandLogWording.time(LogLines.ts(1_000))
        let time2 = CommandLogWording.time(LogLines.ts(1_001))
        XCTAssertEqual(rig.board.string(forType: .string), "\(time1)\tKey\tnext → cue 3 · Verse 1\tdone\n\(time2)\t\t  channel 2 clear\tdone")
        XCTAssertTrue(rig.log.table.validateUserInterfaceItem(NSMenuItem(title: "Copy", action: #selector(CommandLogTable.copy(_:)), keyEquivalent: "c")),
                      "Edit ▸ Copy is enabled while lines are selected")
        // The line's menu: two selected, so Put in Command Bar waits for one.
        let menu = try XCTUnwrap(rig.log.menu(forRow: 1))
        XCTAssertEqual(menu.items.map(\.title), ["Copy", "Put in Command Bar"])
        XCTAssertEqual(menu.items.map(\.isEnabled), [true, false])
        XCTAssertEqual(menu.items.map(\.keyEquivalent), ["c", "\r"])
        // A secondary click on a row not selected selects it alone.
        rig.log.click(row: 1)
        rig.window.window.makeFirstResponder(rig.log.table)
        XCTAssertEqual(rig.log.menu(forRow: 0)?.items.map(\.isEnabled), [true, true])
        XCTAssertEqual(rig.log.selected, [rig.log.rows[0].id])
        // ⌃Return opens the focused line's menu.
        XCTAssertTrue(rig.log.handle(try event("ctrl+return")))
        XCTAssertEqual(rig.menus.last?.items.map(\.title), ["Copy", "Put in Command Bar"])
        // ⌥↓ moves the selection; ⌥Return puts the focused line in the bar.
        XCTAssertTrue(rig.log.handle(try event("alt+down")))
        XCTAssertEqual(rig.log.selected, [rig.log.rows[1].id])
        XCTAssertTrue(rig.log.handle(try event("alt+return")))
        XCTAssertEqual(rig.view.keys.bar.text, "channel 2 clear")
        XCTAssertEqual(rig.sent.count, 0)
        // The arrows alone are the show keys', never the log's.
        XCTAssertFalse(rig.log.handle(try event("down")))
    }

    // MARK: - Collapse and the divider (G-150, G-152)

    /// "The – button collapses the log to its first row and + opens it again, so the button never moves; collapsed,
    /// Sources and the search are disabled and keep what they hold"; "View ▸ Command Log, checked while the command log is
    /// open, which opens or collapses it, disabled while the command bar is off and in edit mode".
    func test_collapseAndViewCommandLog() throws {
        let rig = try Rig()
        let log = rig.log
        log.search.stringValue = "clear"
        rig.model.searchCommandLog("clear")
        rig.model.setCommandLogFilter { $0.toggle("osc") }
        let button = log.collapse.frame
        XCTAssertEqual(log.collapse.symbol, "minus")
        XCTAssertEqual(log.collapse.title, "Collapse the command log")
        log.collapse.press()
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(rig.model.settings.commandLogOpen)
        XCTAssertEqual(log.frame.height, 52, "its first row: 12, the row, 12")
        XCTAssertEqual(log.collapse.frame, button, "the button never moves")
        XCTAssertEqual(log.collapse.symbol, "plus")
        XCTAssertEqual(log.collapse.title, "Open the command log")
        XCTAssertFalse(log.sources.isEnabled)
        XCTAssertFalse(log.search.isEnabled)
        XCTAssertEqual(log.search.stringValue, "clear", "keep what they hold")
        XCTAssertEqual(log.sources.itemArray.first?.title, "10 Sources")
        XCTAssertTrue(log.scroll.isHidden)
        XCTAssertTrue(rig.view.logDivider.isHidden, "collapsed, the log has no height of its own to set")
        XCTAssertEqual(rig.view.commandBar.frame.minY, log.frame.maxY + 4)
        // Lines that come while it is collapsed count on in its first row, and show as it opens.
        let counted = log.count.stringValue
        rig.addLines(2, from: 50)
        XCTAssertNotEqual(log.count.stringValue, counted, "the count goes on")
        log.collapse.press()
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(log.frame.height, 194, "the height set comes back")
        XCTAssertTrue(log.sources.isEnabled)
        XCTAssertTrue(log.search.isEnabled)
        XCTAssertFalse(log.scroll.isHidden)
        XCTAssertEqual(rig.commands.suffix(2), ["channel 50 clear", "channel 51 clear"], "what came while collapsed")
        XCTAssertEqual(try rig.line(log.rows.count - 1).words.command, "channel 51 clear")
    }

    /// Spec 10 §4 as corrected 2026-12-08 — "Command Log, checked while the command log is open, which opens or collapses
    /// it, disabled while the command bar is off and in edit mode (§9, Area 28)".
    func test_viewCommandLogIsCheckedWhileOpenAndDisabledWhileTheBarIsOffOrInEditMode() throws {
        let controller = AppController(rootsStore: MemoryRootsStore(), launcher: NoLauncher(), connector: NoConnector(),
                                       executable: URL(fileURLWithPath: "/nowhere/oengine"), releaseKey: FakeReleaseKey())
        let delegate = AppDelegate()
        delegate.openMainWindow(show: false, controller: controller)
        let store = controller.store
        store.connected(Hello(api: Hello.api, engine: OCore.appVersion, pid: 1, machine: "7a7a", run: "51e2", mach: "org.lcbc.projecto.engine.51e2"))
        var catalog = try ShowWindowTests.Rig.load("catalog")
        store.apply(catalog: catalog)
        let bar = try XCTUnwrap(delegate.menuBar)
        func item() throws -> ClosureMenuItem {
            bar.refresh()
            return try XCTUnwrap(bar.entries(of: "View").first { $0.title == "Command Log" } as? ClosureMenuItem)
        }
        XCTAssertEqual(bar.entries(of: "View").map(\.title).firstIndex(of: "Command Log"),
                       bar.entries(of: "View").map(\.title).firstIndex(of: "Collapse Panel").map { $0 + 1 }, "after Collapse Panel")
        XCTAssertFalse(try item().isEnabled, "disabled while the command bar is off")
        var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
        var settings = try XCTUnwrap(machine["settings"]?.objectValue)
        settings["commandBar"] = .bool(true)
        machine["settings"] = .object(settings)
        catalog["machine"] = .object(machine)
        store.apply(catalog: catalog)
        XCTAssertTrue(try item().isEnabled)
        XCTAssertEqual(try item().state, .on, "checked while the command log is open")
        try item().choose()
        XCTAssertFalse(controller.model.settings.commandLogOpen, "it collapses it")
        XCTAssertEqual(try item().state, .off)
        try item().choose()
        XCTAssertTrue(controller.model.settings.commandLogOpen, "and opens it")
        controller.windowController.regions.enterEdit()
        XCTAssertFalse(try item().isEnabled, "disabled in edit mode")
    }

    /// "A divider under the log sets its height, from its first row and two lines to leaving the grid its header and one
    /// row of cells"; "`view.json` keeps the height".
    func test_theDividerSetsTheHeightBetweenTwoLinesAndTheGridsLeast() throws {
        let rig = try Rig()
        let divider = rig.view.logDivider
        divider.drag(by: 52)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.log.frame.height, 246, "two lines more")
        XCTAssertEqual(rig.model.settings.commandLogHeight, 246, "view.json keeps it")
        XCTAssertEqual(rig.view.commandBar.frame.minY, rig.log.frame.maxY + 4, "the bar follows the divider")
        divider.drag(by: -500)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.log.frame.height, 116, "its first row and two lines")
        XCTAssertEqual(rig.model.settings.commandLogHeight, 116)
        divider.drag(by: 2000)
        rig.view.layoutSubtreeIfNeeded()
        let grid = rig.view.grid
        let least = GridView.leastHeight(cellHeight: CueCellView.height(cellWidth: rig.model.shownCueWidth, settings: rig.model.settings))
        XCTAssertEqual(grid.frame.height, least, accuracy: 0.5, "leaving the grid its header and one row of cells")
        XCTAssertEqual(rig.view.pool.frame.height, PoolView.headerHeight, accuracy: 0.5, "the pool gave way first")
        // The fixture's first list has a section's name over it: its first row of cells still shows whole, 12 over the foot.
        let first = try XCTUnwrap(grid.document.cells.first)
        let shown = first.convert(first.bounds, to: grid)
        XCTAssertGreaterThanOrEqual(shown.minY, GridView.headerHeight)
        XCTAssertEqual(shown.maxY, grid.bounds.height - 12, accuracy: 0.5, "the row whole, 12 above the grid's foot")
        // Reset Layout puts the log's height and state back, and keeps its filter (G-151).
        rig.model.setCommandLogFilter { $0.notes = true }
        rig.model.resetLayout()
        XCTAssertEqual(rig.model.settings.commandLogHeight, 194)
        XCTAssertTrue(rig.model.settings.commandLogOpen)
        XCTAssertTrue(rig.model.settings.commandLogFilter.notes)
    }

    /// "When the window is too short for both, the pool gives way first, then the log, down to its first row and two
    /// lines, so the grid keeps its header and one row of cells; the height set comes back as the room does (G-150)."
    func test_aShortWindowTakesThePoolFirstThenTheLogAndGivesThemBack() throws {
        let rig = try Rig()
        rig.view.logDivider.drag(by: 104)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.log.frame.height, 298)
        let pool = rig.view.pool.frame.height
        // A little shorter: the pool gives way, the log keeps its height.
        rig.resize(NSSize(width: 1440, height: 820))
        XCTAssertEqual(rig.log.frame.height, 298)
        XCTAssertLessThan(rig.view.pool.frame.height, pool)
        // Much shorter: the pool at its header, then the log, down to two lines.
        rig.resize(NSSize(width: 1440, height: 640))
        XCTAssertEqual(rig.view.pool.frame.height, PoolView.headerHeight, accuracy: 0.5)
        XCTAssertLessThan(rig.log.frame.height, 298)
        XCTAssertGreaterThanOrEqual(rig.log.frame.height, 116)
        rig.resize(NSSize(width: 1440, height: 400))
        XCTAssertEqual(rig.log.frame.height, 116, "down to its first row and two lines")
        XCTAssertEqual(rig.model.settings.commandLogHeight, 298, "the height set is kept")
        rig.resize(NSSize(width: 1440, height: 900))
        XCTAssertEqual(rig.log.frame.height, 298, "and comes back as the room does")
    }

    // MARK: - Following (G-148)

    /// "The log follows the newest line, unless it has been scrolled back from its foot or the pointer has moved over it
    /// in the last second: then it holds still and catches up when the pointer leaves or rests"; "Its lines come at its
    /// foot and leave at its top without moving the lines shown while it is scrolled back or under the pointer, and the
    /// bar and the grid never move as lines come" (§4).
    func test_theLogFollowsTheNewestLineAndHoldsWhileScrolledBackOrUnderThePointer() throws {
        let rig = try Rig()
        let log = rig.log
        let barFrame = rig.view.commandBar.frame
        let gridFrame = rig.view.grid.frame
        rig.addLines(20)
        XCTAssertTrue(log.isAtFoot, "following the newest line")
        XCTAssertEqual(log.rows.last.map { CommandLogWording.command($0.entry.line) }, "channel 20 clear")
        XCTAssertEqual(rig.view.commandBar.frame, barFrame, "the bar never moves as lines come")
        XCTAssertEqual(rig.view.grid.frame, gridFrame, "nor the grid")
        // Scrolled back: the lines shown stay where they stand.
        rig.scrollLines(to: 5 * 26)
        XCTAssertFalse(log.isPinned)
        let top = rig.topRow
        rig.addLines(3, from: 21)
        XCTAssertEqual(rig.topRow, top, "a line that comes moves nothing shown")
        XCTAssertFalse(log.isAtFoot)
        // Back at the foot: following again.
        rig.scrollLines(to: 10_000)
        XCTAssertTrue(log.isPinned)
        rig.addLines(1, from: 24)
        XCTAssertTrue(log.isAtFoot)
        // The pointer moved over it: it holds for a second, then catches up.
        log.pointerMoved()
        let held = rig.topRow
        rig.addLines(2, from: 25)
        XCTAssertEqual(rig.topRow, held, "under the pointer, it holds still")
        rig.clock.advance(by: 0.5)
        XCTAssertEqual(rig.topRow, held)
        rig.clock.advance(by: 0.6)
        XCTAssertTrue(log.isAtFoot, "it catches up when the pointer rests")
        log.pointerMoved()
        rig.addLines(1, from: 27)
        XCTAssertFalse(log.isAtFoot)
        log.pointerLeft()
        XCTAssertTrue(log.isAtFoot, "and when it leaves")
    }

    /// A burst folds into one line that counts (G-149), and the log draws that row again alone.
    func test_aBurstCountsOnOneRow() throws {
        let rig = try Rig()
        rig.addLines(3)
        for (index, db) in (-30 ... -1).enumerated() {
            rig.add(LogLines.line(10 + index, "channel 1 gain \(db)", source: "osc", at: 10_000 + index * 33))
        }
        XCTAssertEqual(rig.log.rows.count, 4)
        let fold = try rig.line(3).words
        XCTAssertEqual(fold.command, "channel 1 gain -1")
        XCTAssertEqual(fold.extras, ["×30"])
        XCTAssertEqual(rig.log.count.stringValue, "4 lines")
        XCTAssertTrue(rig.log.isAtFoot)
    }

    // MARK: - Sources and the search (G-144, G-145)

    /// "Sources opens a menu of checkable items: Show All, then Cue, Macro, Key, OSC, API, Command Bar, App, Auto, Startup
    /// and Shutdown, Restore and Engine, then Notes; every source checked at first, Notes not. Its button reads "All
    /// Sources", one source's words, or "4 Sources"." "The search field keeps the lines whose words hold what is typed,
    /// case and accents aside, with the lines they sit under, dim; Escape clears it."
    func test_sourcesAndTheSearch() throws {
        let rig = try Rig()
        let log = rig.log
        rig.add(LogLines.line(1, "next", source: "key", at: 1_000, group: "g1"))
        rig.add(LogLines.line(2, "channel 2 text \"Café\"", source: "cue", at: 1_001, group: "g1", fire: (1, 3, "Verse 1")))
        rig.add(LogLines.line(3, "channel 1 gain -6", source: "osc", at: 5_000))
        let menu = try XCTUnwrap(log.sources.menu)
        XCTAssertEqual(menu.items.dropFirst().filter { !$0.isSeparatorItem }.map(\.title),
                       ["Show All", "Cue", "Macro", "Key", "OSC", "API", "Command Bar", "App", "Auto", "Startup and Shutdown", "Restore", "Engine", "Notes"])
        XCTAssertEqual(menu.items.dropFirst().filter { !$0.isSeparatorItem }.map { $0.state == .on },
                       [true, true, true, true, true, true, true, true, true, true, true, true, false])
        XCTAssertEqual(log.sources.itemArray.first?.title, "All Sources")
        // Key unchecked: the cue's line shows with its `next`, dim.
        log.choose(try XCTUnwrap(log.sourcesItem("Key")))
        XCTAssertEqual(rig.commands, ["next", "channel 2 text \"Café\"", "channel 1 gain -6"])
        XCTAssertEqual(log.rows.map(\.isContext), [true, false, false])
        XCTAssertEqual(log.sources.itemArray.first?.title, "10 Sources", "eleven items, one unchecked")
        XCTAssertEqual(log.sourcesItem("Key")?.state, .off)
        XCTAssertEqual(log.sourcesItem("Show All")?.state, .off)
        // Only OSC.
        log.choose(try XCTUnwrap(log.sourcesItem("Show All")))
        for item in ["Cue", "Macro", "Key", "API", "Command Bar", "App", "Auto", "Startup and Shutdown", "Restore", "Engine"] {
            log.choose(try XCTUnwrap(log.sourcesItem(item)))
        }
        XCTAssertEqual(log.sources.itemArray.first?.title, "OSC")
        XCTAssertEqual(rig.commands, ["channel 1 gain -6"])
        XCTAssertEqual(log.count.stringValue, "1 of 3 lines")
        log.choose(try XCTUnwrap(log.sourcesItem("Show All")))
        // The search, accents aside.
        log.search.stringValue = "cafe"
        NSApplication.shared.sendAction(try XCTUnwrap(log.search.action), to: log.search.target, from: log.search)
        XCTAssertEqual(rig.commands, ["next", "channel 2 text \"Café\""])
        XCTAssertEqual(log.rows.map(\.isContext), [true, false], "with the lines they sit under, dim")
        // Escape clears it.
        rig.window.window.makeFirstResponder(log.search)
        XCTAssertTrue(rig.window.keyTap.take(try event("escape")))
        XCTAssertEqual(log.search.stringValue, "")
        XCTAssertEqual(rig.model.commandLogSearch, "")
        XCTAssertEqual(log.rows.count, 3)
    }

    // MARK: - The audits (Spec 10 §15, §18)

    /// "Every control has a label and its state"; "at 1440 by 900, under the accented pseudolanguage and one 40% longer,
    /// nothing is clipped".
    func test_theLogAndTheBarAreLabeledAndClipNothingUnderEitherPseudolanguage() throws {
        let plain: (String) -> String = { $0 }
        for transform in [plain, Pseudolanguage.accented, Pseudolanguage.longer] {
            try ViewStrings.install(transform: transform)
            let rig = try Rig()
            rig.model.setCommandLogFilter { $0.notes = true }
            rig.add(LogLines.line(1, "next", at: 1_000, group: "g1"))
            rig.add(LogLines.line(2, "channel 2 clear", source: "cue", at: 1_001, group: "g1", result: "stepped", fire: (1, 3, "Verse 1")))
            rig.add(LogLines.line(3, "stack 1 blackout on", source: "commandbar", at: 2_000, result: "blocked"))
            rig.add(LogLines.note(4, "Screen released", at: 3_000))
            rig.add(LogLines.refusal(after: 4, "/o/chanel/2/clear", at: 4_000, reason: "badAddress"))
            for open in [true, false] {
                rig.model.setCommandLogOpen(open)
                rig.view.layoutSubtreeIfNeeded()
                for view in [rig.log, rig.view.commandBar] as [NSView] {
                    XCTAssertEqual(Audit.unlabeled(in: view), [], "\(type(of: view)), open: \(open)")
                    for label in Audit.all(NSTextField.self, in: view) where !label.isEditable && label.tag != Kit.mayTruncate && label.frame.width > 0 {
                        XCTAssertFalse(Audit.isCutOff(label), "\"\(label.stringValue)\" is clipped")
                    }
                }
                XCTAssertTrue(rig.log.collapse.titleFits)
                XCTAssertGreaterThanOrEqual(rig.log.sources.frame.width, rig.log.sources.fitting.width - 0.5, "Sources shows its words whole")
            }
            for row in rig.log.rows.indices {
                let places = try rig.line(row).places
                XCTAssertFalse(places.resultCut, "row \(row)'s result")
                XCTAssertFalse(places.commandCut, "row \(row)'s command")
            }
        }
        try ViewStrings.install()
    }
}
