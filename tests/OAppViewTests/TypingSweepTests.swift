import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §10 — "Text fields ... each send one edit when they commit, never while typing", and §7's "a text field
/// that no event changes": a field keeps the keyboard and what is typed while the engine talks. Adam's tries of
/// 2026-11-29 found fields that lost the caret every time the engine said something (the Settings window, then the
/// Popups tab's timers and popups), because a region drew its controls again on every change. This sweeps every
/// editable field the app shows, in show mode, on each edit page and on each Settings page: focused and typed into,
/// then the engine talks as it does during a show; the field must still hold the focus and what was typed, and
/// nothing may have been sent. A field added to any of these later is swept with them.
@MainActor
final class TypingSweepTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// Digits, which every field takes: the go-to field keeps only digits (Area 13 reading).
    private static let marker = "47"

    /// The catalog the engine sends again as it talks: the fixture's, or the one a test set up.
    private var catalog: [String: JSONValue] = [:]
    /// How many fields were typed into, so a sweep that found none can't pass.
    private var tried = 0

    /// The main window, tall enough that no panel folds away (Spec 10 §4's collapse rule), so every field shows.
    private func window(_ rig: Rig) -> NSWindow {
        let size = NSSize(width: 1600, height: 1400)
        if rig.view.frame.size != size {
            rig.view.frame = NSRect(origin: .zero, size: size)
            rig.view.refreshAll()
            rig.view.layoutSubtreeIfNeeded()
        }
        if let window = rig.view.window { return window }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = rig.view
        return window
    }

    private func settle(_ view: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        view.layoutSubtreeIfNeeded()
    }

    /// Every region drawn for the page and selection now, as the window draws them after a change.
    private func redrawAll(_ rig: Rig) {
        rig.view.refresh([.grid, .left, .right, .strip, .top, .pool, .layout, .edit, .stage])
        rig.view.layoutSubtreeIfNeeded()
        settle(rig.view)
    }

    /// What the engine sends many times a second while a show runs, a second passing, and the catalog again.
    private func engineTalks(_ rig: Rig) throws {
        let events = try ShowWindowTests.Rig.load("events")
        for name in ["channels.media", "timers.set", "timers.up", "popups.set", "outputs.output", "audio.muted", "engine", "saving"] {
            guard let fields = events[name]?.objectValue, let topic = name.split(separator: ".").first.map(String.init) else { continue }
            rig.store.apply(event: topic, fields, now: rig.clock.now)
        }
        rig.clock.advance(by: 1.1)
        rig.store.apply(catalog: catalog.isEmpty ? try ShowWindowTests.Rig.load("catalog") : catalog)
    }

    /// The editable fields showing now: text fields and text views a person can type in.
    private func fields(in root: NSView) -> [NSView] {
        var found: [NSView] = []
        func walk(_ view: NSView) {
            guard !view.isHiddenOrHasHiddenAncestor else { return }
            if let field = view as? NSTextField, field.isEditable, field.isEnabled, field.bounds.width > 4 { found.append(field); return }
            if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor, text.bounds.width > 4 { found.append(text); return }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        return found
    }

    /// Where a field is, for the report: its kind, its label, and the regions around it.
    private func name(_ view: NSView) -> String {
        var regions: [String] = []
        var at = view.superview
        while let parent = at {
            let kind = String(describing: type(of: parent))
            if kind.hasSuffix("View") && !kind.hasPrefix("NS") && !kind.hasPrefix("_") && regions.last != kind { regions.append(kind) }
            at = parent.superview
        }
        let label = view.accessibilityLabel() ?? (view as? NSTextField)?.placeholderString ?? ""
        return "\(type(of: view)) “\(label)” in \(regions.prefix(3).joined(separator: " < "))"
    }

    /// Types into each field under `root` in turn while the engine talks; what went wrong, a line each.
    private func sweep(_ rig: Rig, _ place: String, in root: NSView, window: NSWindow) throws -> [String] {
        settle(root)
        var problems: [String] = []
        // Each field is found again by its name before it is tried: a region that drew itself again for the last
        // field's test holds new fields, and the old ones are off the window.
        let names = fields(in: root).map { name($0) }
        if ProcessInfo.processInfo.environment["O_SWEEP_LIST"] != nil { print("SWEEP", place, names) }
        var seen: [String: Int] = [:]
        for wanted in names {
            let nth = seen[wanted, default: 0]
            seen[wanted] = nth + 1
            guard let field = fields(in: root).filter({ name($0) == wanted }).dropFirst(nth).first, field.window === window else {
                problems.append("\(place): \(wanted) was gone when its turn came")
                continue
            }
            let before = rig.commands.filter { !$0.isEmpty }.count
            guard window.makeFirstResponder(field) else {
                problems.append("\(place): \(name(field)) could not be given the focus")
                continue
            }
            let editor: NSTextView?
            if let text = field as? NSTextField { editor = text.currentEditor() as? NSTextView } else { editor = field as? NSTextView }
            guard let editor else {
                problems.append("\(place): \(name(field)) took the focus but no editor")
                continue
            }
            editor.insertText(Self.marker, replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
            tried += 1
            settle(root)
            try engineTalks(rig)
            settle(root)
            let still: Bool
            if let text = field as? NSTextField {
                still = text.window === window && text.currentEditor() != nil
            } else {
                // The text editor's caret may go on in another chunk as it types (the first character in an empty
                // list makes a cue, Spec 11 §5): the focus is kept while a chunk holds the caret with what was typed.
                still = (window.firstResponder as? ChunkTextView)?.string.contains(Self.marker) ?? (window.firstResponder === field)
            }
            let kept = (window.firstResponder as? NSTextView)?.string.contains(Self.marker) ?? false
            let sent = rig.commands.filter { !$0.isEmpty }.count - before
            if !still {
                problems.append("\(place): \(name(field)) lost the focus")
            } else if !kept, !(field is NSTextView) {
                problems.append("\(place): \(name(field)) lost what was typed")
            }
            // The text editor sends its typing as edits, as Spec 11 §5 says; any other field sends only when it commits.
            if sent > 0, !(field is NSTextView) { problems.append("\(place): \(name(field)) sent \(sent) command(s) while typing: \(rig.commands.suffix(sent))") }
            // Leave it as it was: Escape, the typing taken back, nothing committed.
            (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            if let text = field as? NSTextField, text.currentEditor() != nil { text.abortEditing() }
            window.makeFirstResponder(nil)
            settle(root)
        }
        return problems
    }

    func test_everyFieldInShowModeKeepsItsTypingWhileTheEngineTalks() throws {
        let rig = try Rig()
        catalog = try ShowWindowTests.Rig.load("catalog")
        if var machine = catalog["machine"]?.objectValue, var settings = machine["settings"]?.objectValue {
            settings["commandBar"] = .bool(true)
            machine["settings"] = .object(settings)
            catalog["machine"] = .object(machine)
        }
        rig.store.apply(catalog: catalog)
        let window = window(rig)
        var problems: [String] = []
        for tab in TabsView.Tab.allCases {
            rig.view.tabs.show(tab)
            problems += try sweep(rig, "show mode, \(tab) tab", in: rig.view, window: window)
        }
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
        // The search fields, the command bar and the go-to field on each tab, and the Popups tab's eight drafts.
        XCTAssertGreaterThanOrEqual(tried, 28)
    }

    func test_everyFieldInEditModeKeepsItsTypingWhileTheEngineTalks() throws {
        let rig = try Rig()
        let window = window(rig)
        rig.view.enterEdit()
        let editing = rig.model.editing
        var problems: [String] = []
        for page in EditPage.allCases {
            editing.show(page: page)
            switch page {
            case .stacks: editing.selectStack(1)
            case .channels: editing.selectChannel(1)
            case .presets: editing.selectPreset(1); editing.selectBox(0)
            case .cues: editing.select(row: .channel(1))
            case .text, .objects: break
            }
            redrawAll(rig)
            if page == .objects {
                for kind in ObjectKind.allCases {
                    editing.selectObject(ObjectKey(kind, 1))
                    redrawAll(rig)
                    problems += try sweep(rig, "edit mode, objects, \(kind) 1", in: rig.view, window: window)
                }
            } else {
                problems += try sweep(rig, "edit mode, \(page)", in: rig.view, window: window)
            }
        }
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(tried, 50, "the pages' editors, the inspector, the fields column and the lyrics")
    }

    /// Spec 10 §10 — a field in place (a cue's text, a rename): it sits on the window's own view, over the regions,
    /// so their drawing again leaves it be.
    func test_aFieldInPlaceKeepsItsTypingWhileTheEngineTalks() throws {
        let rig = try Rig()
        let window = window(rig)
        rig.view.editInPlace(over: rig.view.grid, text: "Great is Thy faithfulness", kind: .inPlaceText, label: "Text of cue 1") { _ in nil }
        settle(rig.view)
        let before = tried
        let problems = try sweep(rig, "show mode, a field in place", in: rig.view, window: window)
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
        XCTAssertGreaterThan(tried, before)
    }

    /// The Text page on an empty list: the first character makes a cue and the caret goes on in it (Spec 11 §5).
    func test_anEmptyListsFirstWordsKeepTheCaretWhileTheEngineTalks() throws {
        let rig = try Rig()
        let window = window(rig)
        rig.view.enterEdit()
        rig.model.editing.show(page: .text)
        var answer = try ShowWindowTests.Rig.load("list-42")
        var list = try XCTUnwrap(ListDocument(answer: answer)).list
        list.cues = []
        answer["list"] = try JSONCoding.encode(list)
        rig.store.apply(list: answer)
        redrawAll(rig)
        let problems = try sweep(rig, "edit mode, text, an empty list", in: rig.view, window: window)
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
    }

    func test_everySettingsFieldKeepsItsTypingWhileTheEngineTalks() throws {
        let rig = try Rig()
        let controller = SettingsWindowController(model: rig.model, clock: rig.clock)
        let window = try XCTUnwrap(controller.window)
        let root = try XCTUnwrap(window.contentView)
        var problems: [String] = []
        for page in SettingsPage.allCases {
            controller.observer.page = page
            settle(root)
            problems += try sweep(rig, "Settings, \(page.rawValue)", in: root, window: window)
        }
        window.contentView = nil
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(tried, 15, "labels, ports, paths, delays, slot labels")
    }
}
