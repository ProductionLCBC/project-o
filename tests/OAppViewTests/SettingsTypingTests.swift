import AppKit
import SwiftUI
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §11 — "Fields commit on Return or when they lose focus", and §9's key recorder, as the Settings window
/// takes them while the engine keeps talking: Adam's try of 2026-11-29 found the fields losing their focus so
/// nothing could be typed, and a new key binding removed every time he tried, both because the page was drawn
/// afresh after every change the show model reported.
@MainActor
final class SettingsTypingTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// The window on a page, in a real (unshown) window so a field can hold the focus.
    private func open(_ observer: SettingsObserver, page: SettingsPage) -> (NSWindow, NSHostingView<SettingsView>) {
        observer.page = page
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: SettingsView(observer: observer))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { sub -> [NSTextField] in
            if let field = sub as? NSTextField, field.isEditable { return [field] }
            return textFields(in: sub)
        }
    }

    private func settle(_ host: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
    }

    /// What the engine says many times a second while a show runs, then a change Settings shows.
    private func engineTalks(_ rig: DropsViewTests.Rig) throws {
        let events = try ShowWindowTests.Rig.load("events")
        for name in ["channels.media", "outputs.output", "audio.muted", "timers.set", "engine", "saving"] {
            guard let fields = events[name]?.objectValue, let topic = name.split(separator: ".").first.map(String.init) else { continue }
            rig.store.apply(event: topic, fields, now: rig.clock.now)
        }
        rig.store.apply(catalog: try ShowWindowTests.Rig.load("catalog"))
    }

    func test_aFieldKeepsItsFocusAndWhatIsTypedWhileTheEngineTalks() throws {
        let rig = try DropsViewTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: rig.clock)
        let (window, host) = open(observer, page: .network)
        let field = try XCTUnwrap(textFields(in: host).first, "the campus name's field")
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("North Campus", replacementRange: editor.selectedRange())
        settle(host)

        try engineTalks(rig)
        settle(host)

        XCTAssertNotNil(field.currentEditor(), "the same field still has the focus")
        XCTAssertTrue(textFields(in: host).contains { $0 === field }, "and it is still on the page")
        XCTAssertEqual((window.firstResponder as? NSTextView)?.string, "North Campus", "what was typed stays")
        XCTAssertFalse(rig.commands.contains { $0.contains { $0.hasPrefix("edit machine campusName") } }, "nothing sent until it commits")

        // Closing the window is losing the focus: what was typed is sent.
        close(window, host)
        XCTAssertTrue(rig.commands.contains(["edit machine campusName \"North Campus\""]), "\(rig.commands)")
    }

    /// The window taken down while the test's rig still answers what it sends.
    private func close(_ window: NSWindow, _ host: NSView) {
        window.makeFirstResponder(nil)
        window.contentView = nil
        window.orderOut(nil)
        settle(host)
    }

    /// Only what the window shows redraws it: the catalog, devices, the engine, saving, outputs and the connection.
    func test_settingsRedrawOnlyForWhatTheyShow() throws {
        let rig = try DropsViewTests.Rig()
        var heard = 0
        rig.model.onSettingsChange = { heard += 1 }
        let events = try ShowWindowTests.Rig.load("events")
        for name in ["channels.media", "audio.muted", "timers.set", "popups.set", "live.fired"] {
            guard let fields = events[name]?.objectValue, let topic = name.split(separator: ".").first.map(String.init) else { continue }
            rig.store.apply(event: topic, fields, now: rig.clock.now)
        }
        XCTAssertEqual(heard, 0, "a channel's position, the meters, timers, popups and the pointer leave Settings alone")
        rig.store.apply(event: "engine", try XCTUnwrap(events["engine"]?.objectValue), now: rig.clock.now)
        XCTAssertGreaterThan(heard, 0, "the engine topic is Settings' own")
        let before = heard
        rig.store.apply(catalog: try ShowWindowTests.Rig.load("catalog"))
        XCTAssertGreaterThan(heard, before, "and so is the catalog")
    }

    /// Spec 10 §11 as corrected 2026-11-29, Key bindings — New Binding: the command picked in the browser, then the
    /// key pressed, then the row is sent; the engine talking in between loses nothing.
    func test_aNewBindingIsPickedThenItsKeyPressedThenSent() throws {
        let rig = try DropsViewTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: rig.clock)
        var picked: ((Command) -> Void)?
        observer.chooseCommand = { _, done in picked = done }
        let (window, host) = open(observer, page: .keyBindings)
        defer { close(window, host) }
        observer.startNewBinding()
        let pick = try XCTUnwrap(picked, "New Binding opens the browser")
        try engineTalks(rig)
        settle(host)
        XCTAssertNil(observer.newBinding, "nothing listens until a command is picked")

        pick(.systemClearAll)
        XCTAssertEqual(observer.newBinding, .systemClearAll, "the recorder listens for its key")
        try engineTalks(rig)
        settle(host)
        XCTAssertNotNil(observer.newBinding)

        let f6 = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0x61))
        observer.press(f6)
        let sent = try XCTUnwrap(rig.commands.last?.first)
        XCTAssertTrue(sent.hasPrefix("edit keys insert bindings "), sent)
        XCTAssertTrue(sent.contains("\"f6\""), sent)
        XCTAssertNil(observer.newBinding)
    }

    /// Spec 10 §11 as corrected 2026-11-29 — "a row's Change Command… opens it again": the row's command replaced; as
    /// corrected 2026-12-08 (G-190), the browser opens at the row's command, filled in.
    func test_changeCommandReplacesARowsCommand() throws {
        let rig = try DropsViewTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: rig.clock)
        var opened: Command?
        observer.chooseCommand = { opening, done in
            opened = opening
            done(.previous)
        }
        observer.changeCommand(key: "space", from: .next)
        XCTAssertEqual(opened, .next, "the browser opens at the row's command")
        let sent = try XCTUnwrap(rig.commands.last?.first)
        XCTAssertTrue(sent.hasPrefix("edit keys keyboard \"space\" command "), sent)
        XCTAssertTrue(sent.contains("previous"), sent)
    }

    /// The Settings window's Change Command… opens the sheet at the binding's command: its form filled in and Save.
    func test_changeCommandOpensTheSheetFilledIn() throws {
        let rig = try DropsViewTests.Rig()
        let controller = SettingsWindowController(model: rig.model, clock: rig.clock)
        let window = try XCTUnwrap(controller.window)
        controller.observer.changeCommand(key: "space", from: .cue(3, state: false))
        let sheet = try XCTUnwrap(window.attachedSheet)
        let panel = try XCTUnwrap(sheet.contentViewController?.view as? PromptView)
        let browser = try XCTUnwrap(panel.subviews.compactMap { $0 as? CommandBrowserView }.first)
        XCTAssertEqual(panel.save.title, "Save")
        XCTAssertEqual(browser.state?.leaf, .cue)
        XCTAssertEqual(browser.command, .cue(3, state: false))
        panel.cancel.onPress?()
        settle(window.contentView ?? NSView())
    }

    /// "as a sheet on this window": the Settings window's New Binding… opens the browser over it, and Cancel closes it.
    func test_newBindingOpensTheBrowserAsASheetOnTheSettingsWindow() throws {
        let rig = try DropsViewTests.Rig()
        let controller = SettingsWindowController(model: rig.model, clock: rig.clock)
        let window = try XCTUnwrap(controller.window)
        controller.observer.startNewBinding()
        let sheet = try XCTUnwrap(window.attachedSheet, "the browser is a sheet on the Settings window")
        let panel = try XCTUnwrap(sheet.contentViewController?.view as? PromptView)
        XCTAssertEqual(panel.heading.stringValue, "Command for the Key")
        panel.cancel.onPress?()
        settle(window.contentView ?? NSView())
        XCTAssertNil(window.attachedSheet, "Cancel closes it")
        XCTAssertNil(controller.observer.newBinding, "and nothing listens")
    }

    /// The browser as Key bindings opens it: the binding's tree, Channels in it, and what is picked handed back.
    func test_theBindingBrowserHandsBackThePickedCommand() throws {
        let rig = try DropsViewTests.Rig()
        var got: [Command] = []
        let (panel, browser) = CommandBrowser.panel(model: rig.model, scope: .keyBinding, action: Strings.text(.settingsUseCommand)) { got.append($0) }
        XCTAssertTrue(browser.nodes.contains { $0.title == "Channels" })
        XCTAssertEqual(panel.save.title, "Use Command")
        XCTAssertTrue(browser.select("Clear All"))
        XCTAssertNil(panel.onSave?())
        XCTAssertEqual(got, [.systemClearAll])

        // The sheet as it looks with a command's form open, for the review (`O_RENDER_DIR` keeps it).
        if let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] {
            XCTAssertTrue(browser.select("Go to Cue…"))
            panel.finish()
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
            panel.cacheDisplay(in: panel.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-binding-browser.png"))
        }
    }

    /// Spec 10 §9 — "for up to ten seconds": it counts down, and with no key it stops listening on its own.
    func test_theRecorderStopsListeningAfterTenSeconds() throws {
        let rig = try DropsViewTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: rig.clock)
        observer.bind(.systemClearAll)
        XCTAssertEqual(observer.secondsLeft, 10)
        rig.clock.advance(by: 4)
        XCTAssertEqual(observer.secondsLeft, 6)
        rig.clock.advance(by: 6)
        XCTAssertNil(observer.recorder, "ten seconds without a key")
        XCTAssertNil(observer.newBinding)
        XCTAssertTrue(rig.commands.isEmpty, "nothing was sent")
    }

    /// A refused or cancelled value springs back: the field shows the document's value again.
    func test_aCancelledQuestionPutsTheFieldBack() throws {
        let rig = try DropsViewTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: rig.clock)
        let before = observer.resets
        observer.commit("mediaRoot", SettingsEdits.machine("mediaRoot", .string("../Media")), asking: .mediaRoot)
        observer.cancelQuestion()
        XCTAssertNil(observer.question)
        XCTAssertGreaterThan(observer.resets, before, "the fields put back what they hold")
        XCTAssertTrue(rig.commands.isEmpty)
    }
}
