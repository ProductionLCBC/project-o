import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 11 §13, "Area 22, the look" — "The Objects page's stage: the transition's, the audio transition's and the grade's
/// scrubbers each move the playhead where clicked and as dragged, the audio transition's included, and take the arrow
/// keys; the transition's and the audio transition's heads sit over the curve and the lanes at the same fraction as the
/// scrubber's; while playing they move on the window's display tick, not a timer; to VoiceOver each is a slider with a
/// current value."
@MainActor
final class ObjectStageLookTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// Edit mode on the Objects page with an object selected. The rig is returned and must be held: its closures hold it
    /// unowned.
    private func open(_ key: ObjectKey) throws -> Rig {
        let rig = try Rig()
        rig.view.enterEdit()
        rig.model.editing.show(page: .objects)
        rig.model.editing.selectObject(key)
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
        return rig
    }

    private func arrow(_ code: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                       characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    }

    /// A rectangle of a view in the stage's space.
    private func inStage(_ rect: NSRect, of view: NSView, _ stage: ObjectStageView) -> NSRect { view.convert(rect, to: stage) }

    // MARK: - The transition

    /// Spec 11 §9 — "a scrub bar over the easing curve drawn across the duration: the bar is Spec 10 §4's scrubber, spanning
    /// exactly the curve's width, and its head runs over the curve as a line in the text color with a dot where it crosses".
    func test_theTransitionsScrubberSpansTheCurveAndMovesItsHead() throws {
        let rig = try open(ObjectKey(.transition, 2))
        let stage = rig.view.workspace.objects.stage
        let scrub = stage.scrub
        XCTAssertFalse(scrub.isHidden)
        XCTAssertFalse(stage.curve.isHidden)
        let track = inStage(scrub.track, of: scrub, stage)
        let plot = inStage(stage.curve.plotFrame, of: stage.curve, stage)
        XCTAssertEqual(track.minX, plot.minX, accuracy: 0.5, "spanning exactly the curve's width")
        XCTAssertEqual(track.width, plot.width, accuracy: 0.5)
        XCTAssertGreaterThan(track.width, 100)
        let ms = try XCTUnwrap(rig.model.editing.selectedTransition?.ms)
        XCTAssertEqual(scrub.durationMs, ms, "across the duration")

        // Where clicked, and as dragged.
        scrub.pressDown(atFraction: 0.25)
        XCTAssertEqual(stage.curve.playhead ?? -1, 0.25, accuracy: 0.01)
        scrub.drag(toFraction: 0.6)
        XCTAssertEqual(stage.curve.playhead ?? -1, 0.6, accuracy: 0.01, "as dragged")
        let transition = try XCTUnwrap(rig.model.editing.selectedTransition)
        XCTAssertEqual(stage.player.mix.incoming, TransitionMix.weights(transition.type, easing: transition.easing, at: stage.curve.playhead ?? 0).incoming,
                       accuracy: 1e-9, "the picture follows the head")
        scrub.letGo(atFraction: 0.6)
        XCTAssertEqual(stage.curve.playhead ?? -1, 0.6, accuracy: 0.01)
        // The head over the curve at the scrubber's fraction.
        let head = scrub.convert(scrub.headCenter, to: stage).x
        XCTAssertEqual(stage.curve.convert(NSPoint(x: stage.curve.headX ?? -1, y: 0), to: stage).x, head, accuracy: 0.5, "at the same fraction")
        // A click on the curve moves the scrubber's head with it: one head.
        stage.curve.onScrub?(0.3)
        XCTAssertEqual(Double(scrub.positionMs), 0.3 * Double(ms), accuracy: 1)
        XCTAssertEqual(stage.time.stringValue, SecondsText.text(ms: scrub.positionMs) + " s", "the time played with it")
        // The end of the transition can be reached: it isn't media, whose last frame is the end.
        scrub.pressDown(atFraction: 1)
        scrub.letGo(atFraction: 1)
        XCTAssertEqual(stage.curve.playhead ?? -1, 1, accuracy: 1e-9)

        // The arrow keys.
        XCTAssertTrue(rig.view.window?.makeFirstResponder(scrub) ?? false)
        scrub.pressDown(atFraction: 0.5)
        scrub.letGo(atFraction: 0.5)
        let before = scrub.positionMs
        scrub.keyDown(with: try arrow(124))
        XCTAssertEqual(scrub.positionMs, before + scrub.stepMs)
        XCTAssertEqual(stage.curve.playhead ?? -1, Double(scrub.positionMs) / Double(ms), accuracy: 1e-9, "the head follows the keys")
        scrub.keyDown(with: try arrow(123))
        XCTAssertEqual(scrub.positionMs, before)

        // To VoiceOver, a slider with its value.
        XCTAssertEqual(scrub.accessibilityRole(), .slider)
        XCTAssertEqual(scrub.accessibilityLabel(), Strings.text(.editObjectPosition))
        let spoken = scrub.accessibilityValue() as? String
        scrub.pressDown(atFraction: 0.1)
        scrub.letGo(atFraction: 0.1)
        XCTAssertNotEqual(scrub.accessibilityValue() as? String, spoken, "current after a seek")
        withExtendedLifetime(rig) {}
    }

    // MARK: - The audio transition

    /// Spec 11 §9 — "The playhead is Spec 10 §4's scrubber under the lanes, its head running through both as on the
    /// transition's curve, and it can be dragged and clicked as the transition's and the grade's can (Adam, 2026-12-05)".
    func test_theAudioTransitionsPlayheadDragsThroughTheLanes() throws {
        let rig = try open(ObjectKey(.audioTransition, 2))
        let stage = rig.view.workspace.objects.stage
        let scrub = stage.scrub
        let lanes = stage.lanes
        XCTAssertFalse(scrub.isHidden)
        XCTAssertGreaterThan(scrub.frame.minY, lanes.frame.minY, "under the lanes")
        let track = inStage(scrub.track, of: scrub, stage)
        let plot = inStage(lanes.plotFrame, of: lanes, stage)
        XCTAssertEqual(track.minX, plot.minX, accuracy: 0.5)
        XCTAssertEqual(track.width, plot.width, accuracy: 0.5)
        let span = lanes.span
        XCTAssertEqual(scrub.durationMs, Int((span.upperBound - span.lowerBound).rounded()))
        XCTAssertNil(lanes.playhead, "no playhead before a run or a press")

        scrub.pressDown(atFraction: 0.3)
        let pressed = try XCTUnwrap(lanes.playhead, "a click puts the playhead there")
        XCTAssertEqual(pressed, span.lowerBound + Double(scrub.shownMs), accuracy: 0.5)
        scrub.drag(toFraction: 0.7)
        XCTAssertEqual(lanes.playhead ?? 0, span.lowerBound + Double(scrub.shownMs), accuracy: 0.5, "and a drag moves it")
        scrub.letGo(atFraction: 0.7)
        let head = scrub.convert(scrub.headCenter, to: stage).x
        XCTAssertEqual(lanes.convert(NSPoint(x: lanes.headX ?? -1, y: 0), to: stage).x, head, accuracy: 0.5, "through both lanes, at the scrubber's fraction")

        XCTAssertTrue(rig.view.window?.makeFirstResponder(scrub) ?? false)
        let before = scrub.positionMs
        scrub.keyDown(with: try arrow(123))
        XCTAssertEqual(scrub.positionMs, before - scrub.stepMs, "the arrow keys")
        XCTAssertEqual(lanes.playhead ?? 0, span.lowerBound + Double(scrub.positionMs), accuracy: 0.5)
        XCTAssertEqual(scrub.accessibilityRole(), .slider)
        XCTAssertFalse((scrub.accessibilityValue() as? String ?? "").isEmpty)
        withExtendedLifetime(rig) {}
    }

    // MARK: - The grade's video

    /// Spec 11 §9 — "For a video it has Play, a loop switch and a scrub bar over the item's length, Spec 10 §4's scrubber
    /// with the time played as a clock in tabular digits"; "stopped, both pictures are of the scrub bar's time".
    func test_theGradesScrubBarIsTheScrubberWithAClock() throws {
        let rig = try open(ObjectKey(.grade, 1))
        let editing = rig.model.editing
        let video = try XCTUnwrap(editing.gradeMediaChoices.first { $0.entry.kind == .video })
        editing.setGradeMedia(video.id)
        rig.view.layoutSubtreeIfNeeded()
        let stage = rig.view.workspace.objects.stage
        let scrub = stage.scrub
        XCTAssertFalse(scrub.isHidden)
        let length = try XCTUnwrap(video.entry.durationMs)
        XCTAssertEqual(scrub.durationMs, length, "over the item's length")
        XCTAssertEqual(stage.time.stringValue, "0:00", "the time played as a clock")
        XCTAssertEqual(stage.length.stringValue, TimeText.clock(ms: length))
        let digits = try XCTUnwrap(stage.time.font)
        XCTAssertEqual((("0:11" as NSString).size(withAttributes: [.font: digits]).width), (("0:88" as NSString).size(withAttributes: [.font: digits]).width),
                       accuracy: 0.01, "in tabular digits")
        XCTAssertEqual(digits.pointSize, AppFonts.Size.secondary.points, "the scrubber's times at secondary size")

        func askedAt() -> JSONValue? { rig.sent.last { $0.fields["what"] == .string("render") }?.fields["subject"]?.objectValue?["atMs"] }
        let half = Double(length) / 2
        scrub.pressDown(atFraction: 0.5)
        XCTAssertEqual(askedAt(), .number(Double(TransportPanel.position(atFraction: 0.5, durationMs: length))), "both pictures of the time under the head")
        scrub.drag(toFraction: 0.25)
        XCTAssertEqual(askedAt(), .number(Double(TransportPanel.position(atFraction: 0.25, durationMs: length))), "as it is dragged")
        scrub.letGo(atFraction: 0.5)
        XCTAssertEqual(askedAt(), .number(Double(TransportPanel.position(atFraction: 0.5, durationMs: length))))
        XCTAssertEqual(Double(scrub.positionMs), half, accuracy: 1)
        XCTAssertTrue(rig.view.window?.makeFirstResponder(scrub) ?? false)
        scrub.keyDown(with: try arrow(124))
        XCTAssertEqual(askedAt(), .number(Double(scrub.positionMs)), "the arrow keys")
        XCTAssertEqual(scrub.accessibilityRole(), .slider)
        withExtendedLifetime(rig) {}
    }

    // MARK: - Playing

    /// Spec 11 §13, Area 22 — "while playing they move on the window's display tick, not a timer".
    func test_playingMovesTheHeadOnTheDisplayTick() throws {
        let rig = try open(ObjectKey(.transition, 2))
        let stage = rig.view.workspace.objects.stage
        let ms = try XCTUnwrap(rig.model.editing.selectedTransition?.ms)
        XCTAssertFalse(stage.isPlaying)
        stage.play.onPress?()
        XCTAssertTrue(stage.isPlaying)
        XCTAssertTrue(stage.movesOnDisplayTick, "the window's display tick drives the run")
        let started = try XCTUnwrap(stage.startedAt)
        stage.tick(now: started + (ObjectStageView.holdMs + Double(ms) / 2) / 1000)
        XCTAssertEqual(stage.curve.playhead ?? -1, 0.5, accuracy: 0.01, "half way through")
        XCTAssertEqual(Double(stage.scrub.positionMs), Double(ms) / 2, accuracy: 1, "the scrubber's head with it")
        // A press on the scrubber stops the run.
        stage.scrub.pressDown(atFraction: 0.2)
        XCTAssertFalse(stage.isPlaying)
        XCTAssertFalse(stage.movesOnDisplayTick, "the tick let go")
        stage.scrub.letGo(atFraction: 0.2)
        // The audio transition's run too.
        rig.model.editing.selectObject(ObjectKey(.audioTransition, 2))
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
        stage.play.onPress?()
        XCTAssertTrue(stage.movesOnDisplayTick)
        let audioStart = try XCTUnwrap(stage.startedAt)
        stage.tick(now: audioStart + 0.1)
        XCTAssertEqual(stage.lanes.playhead ?? 0, stage.lanes.span.lowerBound + 100, accuracy: 1)
        XCTAssertEqual(stage.scrub.positionMs, 100, "the scrubber's head with it")
        stage.play.onPress?()
        XCTAssertFalse(stage.movesOnDisplayTick)
        withExtendedLifetime(rig) {}
    }
}
