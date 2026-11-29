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

    /// Spec 10 §11, Key bindings — New Binding: the command typed, then the key pressed, then the row is sent.
    func test_aNewBindingSurvivesTheEngineTalkingAndIsSentWithItsKey() throws {
        let rig = try DropsViewTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: rig.clock)
        let (window, host) = open(observer, page: .keyBindings)
        defer { close(window, host) }
        observer.newBindingRow()
        observer.draftCommand = "system clearall"
        try engineTalks(rig)
        settle(host)
        XCTAssertTrue(observer.drafting, "the new row stays while the engine talks")
        XCTAssertEqual(observer.draftCommand, "system clearall")

        observer.submitDraft()
        XCTAssertFalse(observer.drafting)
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
