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
