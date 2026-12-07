import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §18, Area 22 — "The Transport tab: keyboard focus survives the position's counting; VoiceOver's value is
/// current after a seek; the head's ends take clicks; the times change once a second, not every frame"; and Spec 10
/// §4's scrubber.
@MainActor
final class TransportLookTests: XCTestCase {
    typealias Rig = ShowWindowTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// The rig, held for the test's length: the window's closures hold it unowned.
    private var held: Rig?

    private func transport() throws -> (Rig, TransportView) {
        let rig = try Rig(size: NSSize(width: 1440, height: 1100))
        held = rig
        rig.view.tabs.show(.transport)
        rig.model.selectOnly(1)
        rig.view.layoutSubtreeIfNeeded()
        return (rig, rig.view.tabs.transport)
    }

    override func tearDown() async throws {
        await MainActor.run { held = nil }
    }

    // MARK: - Area 26, the seek step (Spec 10 §7 as corrected 2026-12-07)

    private func click(_ type: NSEvent.EventType, on button: FlatButton, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let window = try XCTUnwrap(button.window)
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func controlReturn() throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    /// Channel 1 playing two minutes of media, 70 seconds in.
    private func longMedia(_ rig: Rig) {
        rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(1), "state": .string("paused"),
                                            "content": .object(["kind": .string("media"), "ref": .string("sha256:a"), "label": .string("long.mov"),
                                                                "missing": .bool(false), "hasPicture": .bool(true), "hasAudio": .bool(false),
                                                                "loop": .bool(false), "endBehavior": .string("hold"), "durationMs": .number(120_000),
                                                                "positionMs": .number(70_000)])],
                        now: rig.model.now)
        rig.view.tabs.refresh()
    }

    /// "A secondary click on either (the right button, two fingers, ⌃-click) opens a menu of the five, "5 Seconds" to
    /// "60 Seconds", the one in force checked, and presses nothing; ⌃Return on the focused button and VoiceOver's menu
    /// action open it too (§15). It opens while the buttons are disabled".
    func test_aSecondaryClickOnBackOrAheadListsTheStepsAndPressesNothing() throws {
        let (rig, transport) = try transport()
        var shown: [NSMenu] = []
        let real = FlatButton.showMenu
        FlatButton.showMenu = { menu, _, _ in shown.append(menu) }
        defer { FlatButton.showMenu = real }
        for button in [transport.back, transport.ahead] {
            button.rightMouseDown(with: try click(.rightMouseDown, on: button))
            button.mouseDown(with: try click(.leftMouseDown, on: button, flags: .control))
            button.mouseUp(with: try click(.leftMouseUp, on: button, flags: .control))
            XCTAssertTrue(rig.view.window?.makeFirstResponder(button) ?? false)
            button.keyDown(with: try controlReturn())
            XCTAssertTrue(button.accessibilityPerformShowMenu())
        }
        XCTAssertEqual(shown.count, 8, "a right-click, a ⌃-click, ⌃Return and VoiceOver's action, on each")
        for menu in shown {
            XCTAssertEqual(menu.items.map(\.title), ["5 Seconds", "10 Seconds", "15 Seconds", "30 Seconds", "60 Seconds"])
            XCTAssertEqual(menu.items.map(\.state), [.off, .on, .off, .off, .off], "the step in force checked")
        }
        XCTAssertEqual(rig.commands, [], "nothing pressed")
        // Disabled, with the engine away: the step is the station's, so its menu still opens.
        rig.store.disconnected()
        rig.view.tabs.refresh()
        XCTAssertFalse(transport.back.isEnabled)
        transport.back.rightMouseDown(with: try click(.rightMouseDown, on: transport.back))
        XCTAssertEqual(shown.count, 9)
    }

    /// "Choosing one sets the step for both buttons at once, in place ... Each button draws the step in its symbol
    /// (`gobackward.30`, `goforward.30`), and its tooltip and VoiceOver say it"; "A press steps from the position".
    func test_choosingAStepChangesBothButtonsInPlaceAndTheirSeeks() throws {
        let (rig, transport) = try transport()
        longMedia(rig)
        var shown: [NSMenu] = []
        let real = FlatButton.showMenu
        FlatButton.showMenu = { menu, _, _ in shown.append(menu) }
        defer { FlatButton.showMenu = real }
        let (back, ahead) = (transport.back, transport.ahead)
        XCTAssertEqual([back.symbol, ahead.symbol], ["gobackward.10", "goforward.10"])
        // A press held on Ahead while the step is chosen from Back's menu.
        ahead.mouseDown(with: try click(.leftMouseDown, on: ahead))
        back.rightMouseDown(with: try click(.rightMouseDown, on: back))
        let menu = try XCTUnwrap(shown.last)
        menu.performActionForItem(at: 3)
        XCTAssertEqual(rig.model.settings.seekStepMs, 30_000)
        XCTAssertTrue(back === transport.back && ahead === transport.ahead, "the same buttons")
        XCTAssertEqual([back.symbol, ahead.symbol], ["gobackward.30", "goforward.30"])
        XCTAssertEqual([back.title, ahead.title], ["Back 30 seconds", "Ahead 30 seconds"])
        XCTAssertEqual([back.toolTip, ahead.toolTip], ["Back 30 seconds", "Ahead 30 seconds"])
        XCTAssertEqual([back.accessibilityLabel(), ahead.accessibilityLabel()], ["Back 30 seconds", "Ahead 30 seconds"])
        ahead.mouseUp(with: try click(.leftMouseUp, on: ahead))
        XCTAssertEqual(rig.commands.last, ["channel 1 seek 1:40"], "the held press, at the new step")
        back.press()
        XCTAssertEqual(rig.commands.last, ["channel 1 seek 1:10"], "from the position sought, where the head stands")
        // Then five seconds.
        back.rightMouseDown(with: try click(.rightMouseDown, on: back))
        try XCTUnwrap(shown.last).performActionForItem(at: 0)
        XCTAssertEqual(try XCTUnwrap(shown.last).items.map(\.state), [.off, .off, .off, .on, .off], "the menu as it stood when shown")
        ahead.press()
        XCTAssertEqual(rig.commands.last, ["channel 1 seek 1:15"])
        XCTAssertEqual([back.symbol, ahead.symbol], ["gobackward.5", "goforward.5"])
    }

    /// Spec 10 §4 as corrected 2026-12-07 (Area 26), "Icon" — "its name its tooltip and VoiceOver's label, or while it is
    /// disabled the reason": the name came back no more once the button had been disabled.
    func test_aSymbolButtonsTooltipIsItsNameWheneverItIsEnabled() {
        let button = FlatButton("Back 10 seconds")
        button.symbol = "gobackward.10"
        XCTAssertEqual(button.toolTip, "Back 10 seconds")
        button.reason = "The engine isn’t running"
        button.isEnabled = false
        XCTAssertEqual(button.toolTip, "The engine isn’t running")
        button.isEnabled = true
        XCTAssertEqual(button.toolTip, "Back 10 seconds")
        button.title = "Back 30 seconds"
        XCTAssertEqual(button.toolTip, "Back 30 seconds")
    }

    func test_theKeyboardsFocusSurvivesTheClocksTicks() throws {
        let (rig, transport) = try transport()
        let window = try XCTUnwrap(rig.view.window)
        XCTAssertTrue(window.makeFirstResponder(transport.scrubber))
        for _ in 0..<8 {
            rig.view.tick()
            rig.view.tabs.refresh()
            rig.view.drawPictures()
        }
        XCTAssertTrue(window.firstResponder === transport.scrubber, "the scrubber keeps the focus")
        XCTAssertTrue(window.makeFirstResponder(transport.playPause))
        for _ in 0..<8 { rig.view.tick() }
        XCTAssertTrue(window.firstResponder === transport.playPause, "and so does Play")
    }

    func test_voiceOversValueIsCurrentAfterASeek() throws {
        let (_, transport) = try transport()
        let scrubber = transport.scrubber
        XCTAssertEqual(scrubber.accessibilityRole(), .slider)
        scrubber.pressDown(atFraction: 0.5)
        scrubber.letGo(atFraction: 0.5)
        XCTAssertEqual(scrubber.accessibilityValue() as? String, Strings.text(.transportPosition, TimeText.clock(ms: 1_000), TimeText.clock(ms: 2_000)))
        XCTAssertTrue(scrubber.accessibilityPerformDecrement())
        XCTAssertEqual(scrubber.accessibilityValue() as? String, Strings.text(.transportPosition, TimeText.clock(ms: 0), TimeText.clock(ms: 2_000)),
                       "a step is said at once")
    }

    func test_theWholeRowTakesClicksTheHeadsEndsToo() throws {
        let (_, transport) = try transport()
        let scrubber = transport.scrubber
        XCTAssertEqual(scrubber.fraction(atX: 0), 0, "left of the track: its start")
        XCTAssertEqual(scrubber.fraction(atX: scrubber.bounds.width), 1, "right of it: its end")
        XCTAssertEqual(scrubber.frame.height, ScrubberView.height)
        XCTAssertGreaterThanOrEqual(scrubber.track.minX, ScrubberView.headLarge / 2 + Kit.focusRingGap + Kit.focusRingWidth,
                                    "the larger head and its ring are whole at either end")
    }

    func test_theTimesAreWrittenOnceASecondNotEveryFrame() throws {
        let (rig, transport) = try transport()
        let written = transport.timesWritten
        for _ in 0..<30 { transport.stepHead() }
        rig.view.tabs.refreshTransport()
        XCTAssertEqual(transport.timesWritten, written, "the same second: the labels are left alone")
    }

    /// Spec 10 §4 — the scrubber's track, played part and head.
    func test_theScrubberDrawsAsTheReferenceSays() throws {
        let (_, transport) = try transport()
        let scrubber = transport.scrubber
        XCTAssertEqual(scrubber.track.height, 4)
        XCTAssertEqual(scrubber.headDiameter, ScrubberView.headRest)
        scrubber.pressDown(atFraction: 0.3)
        XCTAssertEqual(scrubber.headDiameter, ScrubberView.headLarge, "18 points while held")
        scrubber.letGo(atFraction: 0.3)
        XCTAssertEqual([ScrubberView.headRest, ScrubberView.headLarge], [14, 18])
        XCTAssertEqual(transport.playPause.style, .strong, "Play is the strong button, not blue")
        XCTAssertEqual(transport.playPause.frame.height, Kit.Height.large)
        XCTAssertEqual(transport.ending.segments.map(\.title), ["Loop", "Hold", "Clear"])
        XCTAssertEqual(transport.ending.selected, 0, "the recorded state's channel 1 loops: Loop is chosen")
        XCTAssertLessThan(transport.elapsed.frame.maxX, transport.scrubber.frame.minX + ScrubberView.inset, "the time played at the bar's left end")
        XCTAssertGreaterThan(transport.remaining.frame.minX, transport.scrubber.frame.maxX - ScrubberView.inset, "the time left at its right")
    }
}
