import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 11 §4 as corrected 2026-12-08 for Area 29 — the command browser as drawn (G-203): the tree and the form, the
/// canonical text under the form, the line at the foot, the warning, and Add; Edit… opening it filled in (G-190).
@MainActor
final class CommandBrowserViewTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func typedLine(_ panel: PromptView) throws -> ShowField {
        try XCTUnwrap(panel.subviews.compactMap { $0 as? ShowField }.first { $0.identifier?.rawValue == CommandBrowserView.typedLineKey })
    }

    private func type(_ text: String, in panel: PromptView, _ browser: CommandBrowserView) throws {
        let line = try typedLine(panel)
        line.stringValue = text
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: line))
    }

    /// G-203 — 760 by 560 on Spec 10 §4's rule: 12 from every edge, rows 12 apart; the tree 240 wide beside the form, the
    /// canonical text under the form, the typed line across the foot, Cancel and Add 8 apart at the bottom right.
    func test_thePanelIsLaidOutAsDrawn() throws {
        let rig = try Rig()
        let (panel, browser) = CommandBrowser.panel(model: rig.model, macro: nil) { _ in }
        panel.finish()
        panel.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.frame.size, NSSize(width: 760, height: 560))
        XCTAssertEqual(panel.heading.stringValue, "Add Command")
        XCTAssertEqual(panel.heading.frame.minY, 12)
        XCTAssertEqual(browser.frame, NSRect(x: 12, y: 44, width: 736, height: 424))
        XCTAssertEqual(try typedLine(panel).frame, NSRect(x: 12, y: 480, width: 736, height: 28))
        XCTAssertEqual(try typedLine(panel).placeholderAttributedString?.string ?? typedLine(panel).placeholderString, "Or type a command")
        XCTAssertEqual(panel.save.frame.minY, 520)
        XCTAssertEqual(panel.save.frame.maxX, 748)
        XCTAssertEqual(panel.cancel.frame.maxX + 8, panel.save.frame.minX)
        browser.layoutSubtreeIfNeeded()
        XCTAssertEqual(browser.search.frame, NSRect(x: 0, y: 0, width: 240, height: 28))
        XCTAssertEqual(browser.outline.enclosingScrollView?.superview?.frame, NSRect(x: 0, y: 40, width: 240, height: 384))
        XCTAssertEqual(browser.canon.superview?.frame, NSRect(x: 252, y: 380, width: 484, height: 44))
        XCTAssertEqual(browser.formTitle.frame.minX, 252)
        XCTAssertEqual(browser.canon.stringValue, "Pick a command in the tree.")
    }

    /// "Add is disabled until there is a command": picked, its canonical text under the form, and Add sends it.
    func test_addWaitsForACommandAndSendsIt() throws {
        let rig = try Rig()
        var got: [Command] = []
        let (panel, browser) = CommandBrowser.panel(model: rig.model, macro: nil) { got.append($0) }
        XCTAssertFalse(panel.save.isEnabled)
        XCTAssertTrue(browser.select(.next))
        XCTAssertEqual(browser.canon.stringValue, "next")
        XCTAssertTrue(panel.save.isEnabled)
        XCTAssertEqual(browser.formRows, [], "Next has nothing to set")
        panel.commit()
        XCTAssertEqual(got, [.next])
        // A form that needs a value says so under the form, and Add waits.
        XCTAssertTrue(browser.select(.timerSet))
        XCTAssertEqual(browser.canon.stringValue, "Duration is needed.")
        XCTAssertFalse(panel.save.isEnabled)
        browser.type("5:00", into: "duration")
        XCTAssertTrue(browser.canon.stringValue.hasPrefix("timer 1 set 5:00"), browser.canon.stringValue)
        XCTAssertTrue(panel.save.isEnabled)
    }

    /// The search narrows the tree, says when nothing matches, and Escape empties it.
    func test_theSearchNarrowsTheTreeAndEscapeEmptiesIt() throws {
        let rig = try Rig()
        let (_, browser) = CommandBrowser.panel(model: rig.model, macro: nil) { _ in }
        let all = browser.nodes.map(\.title)
        browser.search.stringValue = "timer"
        browser.filter("timer")
        XCTAssertEqual(browser.nodes.map(\.title), ["Timers"])
        browser.search.stringValue = "qqqq"
        browser.filter("qqqq")
        XCTAssertEqual(browser.nodes.count, 0)
        XCTAssertFalse(browser.noMatch.isHidden)
        XCTAssertEqual(browser.noMatch.stringValue, "No command matches “qqqq”.")
        XCTAssertTrue(browser.control(browser.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(browser.search.stringValue, "")
        XCTAssertEqual(browser.nodes.map(\.title), all)
        XCTAssertTrue(browser.noMatch.isHidden)
    }

    /// G-193 — a field found by its words shows under its object; picking it opens that object's Set a Field at it.
    func test_aFieldFoundBySearchOpensItsSetAField() throws {
        let rig = try Rig()
        let (_, browser) = CommandBrowser.panel(model: rig.model, scope: .macro(99), action: "Add") { _ in }
        browser.filter("operator lock")
        let settings = try XCTUnwrap(browser.nodes.flatMap(\.children).first { $0.leaf?.kind == .object(.settings) })
        XCTAssertEqual(settings.children.map { $0.hit?.path }, ["operatorLock.enabled"])
        XCTAssertTrue(browser.select(.object(.settings), field: "operatorLock.enabled"))
        XCTAssertEqual(browser.state?.values["action"], .text("set"))
        XCTAssertEqual(browser.state?.values["field"], .text("operatorLock.enabled"))
    }

    /// G-190 — Edit… opens the browser at the command's form, filled in, with Save; the command it makes is the one it
    /// opened, until something is changed.
    func test_editOpensTheFormFilledInWithSave() throws {
        let rig = try Rig()
        guard case .success(let entry) = CommandText.parse("stack 1 blackout on") else { return XCTFail("doesn't parse") }
        var saved: [Command] = []
        let (panel, browser) = CommandBrowser.panel(model: rig.model, macro: nil, opening: entry.command) { saved.append($0) }
        XCTAssertEqual(panel.heading.stringValue, "Edit Command")
        XCTAssertEqual(panel.save.title, "Save")
        XCTAssertEqual(browser.state?.leaf, .blackout)
        XCTAssertEqual(browser.leaf?.kind, .blackout, "picked in the tree")
        XCTAssertEqual(browser.command, entry.command)
        XCTAssertEqual(try typedLine(panel).stringValue, "")
        XCTAssertTrue(browser.firstFocus === browser.search)
        browser.set("state", .text("off"))
        panel.commit()
        XCTAssertEqual(saved.compactMap { CommandText.print($0) }, ["stack 1 blackout off"])
    }

    /// G-207 — a command with no form opens with nothing picked and its canonical text in the line at the foot, which
    /// has the focus.
    func test_aCommandWithNoFormOpensWithItsTextAtTheFoot() throws {
        let rig = try Rig()
        guard case .success(let entry) = CommandText.parse("channel 1 freeze on") else { return XCTFail("doesn't parse") }
        let (panel, browser) = CommandBrowser.panel(model: rig.model, scope: .macro(99), action: "Add", opening: entry.command) { _ in }
        XCTAssertNil(browser.state)
        XCTAssertEqual(try typedLine(panel).stringValue, "channel 1 freeze on")
        XCTAssertTrue(browser.firstFocus === (try typedLine(panel)))
        XCTAssertEqual(browser.command, entry.command)
        XCTAssertTrue(panel.save.isEnabled)
    }

    /// G-205 — a cue's command that changes the library is typed at the foot, with the warning beside the buttons; what
    /// doesn't parse says why under the form.
    func test_aCuesCommandThatChangesTheLibraryShowsTheWarning() throws {
        let rig = try Rig()
        let (panel, browser) = CommandBrowser.panel(model: rig.model, macro: nil) { _ in }
        let warning = try XCTUnwrap(panel.foot as? NSTextField)
        XCTAssertTrue(warning.isHidden)
        try type(CommandText.print(.systemRestoreList(list: 42, version: 16)) ?? "", in: panel, browser)
        XCTAssertFalse(warning.isHidden)
        XCTAssertEqual(warning.stringValue, "⚠ Changes the library when fired")
        XCTAssertTrue(panel.save.isEnabled)
        try type("timer 1 start", in: panel, browser)
        XCTAssertTrue(warning.isHidden)
        try type("macro banana", in: panel, browser)
        guard case .problem = browser.canonical else { return XCTFail("a line that doesn't parse says why") }
        XCTAssertFalse(panel.save.isEnabled)
        // A macro's browser offers edits in its tree: no warning there.
        let (macroPanel, macroBrowser) = CommandBrowser.panel(model: rig.model, macro: 1) { _ in }
        try type(CommandText.print(.systemRestoreList(list: 42, version: 16)) ?? "", in: macroPanel, macroBrowser)
        XCTAssertEqual((macroPanel.foot as? NSTextField)?.isHidden, true)
    }

    /// Import's Choose… opens the file dialog and puts the path picked in the form.
    func test_importsChooseFillsThePath() throws {
        let rig = try Rig()
        let (_, browser) = CommandBrowser.panel(model: rig.model, macro: nil) { _ in }
        browser.choosePath = { "/Users/Shared/Welcome.mov" }
        XCTAssertTrue(browser.select(.mediaImport))
        let choose = try XCTUnwrap(browser.controls["path"]?.compactMap { $0 as? FlatButton }.first)
        XCTAssertEqual(choose.title, "Choose…")
        choose.onPress?()
        XCTAssertEqual(browser.canon.stringValue, #"media import "/Users/Shared/Welcome.mov""#)
    }

    /// Spec 10 §4's rule inside the form: every form of a macro's browser keeps its controls in the form's column, the
    /// labels' 128 points then 8, and nothing past its right edge.
    func test_everyFormKeepsToItsColumn() throws {
        let rig = try Rig()
        let (panel, browser) = CommandBrowser.panel(model: rig.model, scope: .macro(99), action: "Add") { _ in }
        panel.finish()
        panel.layoutSubtreeIfNeeded()
        var found: [String] = []
        for leaf in browser.nodes.flatMap(\.children).compactMap(\.leaf) where leaf.canPick {
            XCTAssertTrue(browser.select(leaf.kind), leaf.title)
            browser.layoutSubtreeIfNeeded()
            for (key, views) in browser.controls {
                for view in views where !(view is KitToggle && view.frame.minX == 0) {
                    if view.frame.minX < 136 { found.append("\(leaf.title) \(key): starts at \(view.frame.minX)") }
                    if view.frame.maxX > 484.5 { found.append("\(leaf.title) \(key): ends at \(view.frame.maxX)") }
                    if view.frame.height != 28, !(view is TagView) { found.append("\(leaf.title) \(key): \(view.frame.height) high") }
                }
            }
        }
        XCTAssertEqual(found, [], "\n" + found.joined(separator: "\n"))
    }
}
