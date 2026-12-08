import XCTest
@testable import OCore

/// Spec 3 §9 — the test table, one test per row, named after its row number.
/// Frames are at 60 fps; channel defaults are transition 1 (cut), no grade,
/// gain 0; `A`, `B`, `C` are media ids; `S` is a slide.
final class ProjectionTableTests: XCTestCase {
    typealias F = Fixtures

    // MARK: - Helpers

    private func run(_ state: ShowState, _ commands: [Command], frame: Int, source: SourceKind = .ui,
                     library: Library = F.library, machine: Machine = F.machine) -> (ShowState, [Effect]) {
        project(state, commands, context: F.context(frame: frame, source: source, library: library, machine: machine))
    }

    private func media(_ ref: String, startedAt frame: Int, transport: Transport = .playing) -> ContentInstance {
        .media(MediaInstance(ref: ref, startedAtFrame: frame, transport: transport))
    }

    private func text(_ body: String) -> ContentInstance {
        .text(TextInstance(fields: ["body": body]))
    }

    private func channel(_ n: Int, in state: ShowState, file: StaticString = #filePath, line: UInt = #line) -> ChannelState {
        guard let ch = state.channels[n] else {
            XCTFail("channel \(n) missing", file: file, line: line)
            return ChannelState(attributes: .defaults(for: ChannelDefaults()))
        }
        return ch
    }

    private func transitions(in effects: [Effect]) -> [TransitionEffect] {
        effects.compactMap(\.transitionEffect)
    }

    private var defaultAttributes: ChannelAttributes {
        .defaults(for: ChannelDefaults(transition: 1, audioTransition: 1, gain: 0))
    }

    /// Row 1's resulting state, reused by row 2.
    private func stateAfterRow1() -> ShowState {
        run(F.fresh(), [F.write(1, media: F.mediaA)], frame: 100).0
    }

    /// Row 4's resulting state, reused by row 5.
    private func stateAfterRow4() -> ShowState {
        run(F.fresh(), [.channelGrade(channel: .number(2), ref: 5, ms: nil), F.write(2, text: "y")], frame: 100).0
    }

    // MARK: - Rows

    /// Row 1 — Fresh state, frame 100: `channel 1 write media A`.
    /// Content A, `startedAtFrame` 100, playing; one `transition` effect
    /// empty to A, ref 1, 0 ms.
    func test_row01_writeMediaOnFreshState() {
        let (state, effects) = run(F.fresh(), [F.write(1, media: F.mediaA)], frame: 100)
        let expected = media(F.mediaA, startedAt: 100)
        XCTAssertEqual(channel(1, in: state).content, expected)
        XCTAssertEqual(channel(1, in: state).provenance, .source(.ui))
        XCTAssertEqual(effects, [.transition(TransitionEffect(
            channel: 1, from: .empty, to: expected, transition: 1, ms: 0, audioTransition: 1, audioMs: 0))])
    }

    /// Row 2 — After 1, frame 400: `channel 1 write media A`.
    /// Same ref, `startedAtFrame` 400; `transition` effect marked restart
    /// from current frame.
    func test_row02_rewriteSameMediaRestarts() {
        let before = stateAfterRow1()
        let (state, effects) = run(before, [F.write(1, media: F.mediaA)], frame: 400)
        XCTAssertEqual(channel(1, in: state).content, media(F.mediaA, startedAt: 400))
        XCTAssertEqual(channel(1, in: state).outgoing, [], "a restart keeps one decoder; nothing goes outgoing")
        XCTAssertEqual(effects, [.transition(TransitionEffect(
            channel: 1, from: media(F.mediaA, startedAt: 100), to: media(F.mediaA, startedAt: 400),
            transition: 1, ms: 0, audioTransition: 1, audioMs: 0, restart: true))])
    }

    /// Row 3 — Fresh: `channel 2 write text "x"` twice.
    /// Second command yields `noop`; one state change total.
    func test_row03_identicalTextIsNoop() {
        let write = F.write(2, text: "x")
        let (afterOne, _) = run(F.fresh(), [write], frame: 100)
        let (afterTwo, effects) = run(F.fresh(), [write, write], frame: 100)
        XCTAssertEqual(effects.count, 2)
        XCTAssertEqual(effects.last, .noop(write))
        XCTAssertNotNil(effects.first?.transitionEffect)
        XCTAssertEqual(afterTwo, afterOne, "one state change total")
        XCTAssertEqual(channel(2, in: afterTwo).content, text("x"))
    }

    /// Row 4 — Fresh: `channel 2 grade 5 track`, then `channel 2 write text "y"`.
    /// Grade 5 with origin `tracked` after both; content y.
    func test_row04_trackedGradeSurvivesContentWrite() {
        let grade = Command.channelGrade(channel: .number(2), ref: 5, ms: nil)
        let (afterGrade, gradeEffects) = run(F.fresh(), [grade], frame: 100)
        XCTAssertEqual(channel(2, in: afterGrade).attributes.grade, Tracked(value: 5, origin: .tracked, shadow: nil))
        XCTAssertEqual(gradeEffects, [.attribute(channel: 2, attribute: .grade, old: .grade(0), new: .grade(5), ms: nil)])

        let (afterWrite, _) = run(afterGrade, [F.write(2, text: "y")], frame: 101)
        XCTAssertEqual(channel(2, in: afterWrite).attributes.grade, Tracked(value: 5, origin: .tracked, shadow: nil))
        XCTAssertEqual(channel(2, in: afterWrite).content, text("y"))
    }

    /// Row 5 — After 4: `channel 2 write text "y" grade 6 once`, then
    /// `channel 2 write text "z"`. Grade 6 (`once`, shadow 5) after the
    /// first; grade 5 (`tracked`) after the second.
    func test_row05_onceGradeFallsBackToShadow() {
        let before = stateAfterRow4()
        let once = F.write(2, text: "y", riders: Riders(grade: GradeRider(ref: 6, scope: .once)))
        let (afterOnce, onceEffects) = run(before, [once], frame: 200)
        XCTAssertEqual(channel(2, in: afterOnce).attributes.grade, Tracked(value: 6, origin: .once, shadow: 5))
        XCTAssertEqual(channel(2, in: afterOnce).content, text("y"))
        XCTAssertTrue(onceEffects.contains(.attribute(channel: 2, attribute: .grade, old: .grade(5), new: .grade(6), ms: nil)))

        let (afterNext, nextEffects) = run(afterOnce, [F.write(2, text: "z")], frame: 300)
        XCTAssertEqual(channel(2, in: afterNext).attributes.grade, Tracked(value: 5, origin: .tracked, shadow: nil))
        XCTAssertEqual(channel(2, in: afterNext).content, text("z"))
        XCTAssertTrue(nextEffects.contains(.attribute(channel: 2, attribute: .grade, old: .grade(6), new: .grade(5), ms: nil)))
    }

    /// Row 6 — Fresh: `channel 2 write text "y" transition 2 500 once`, then
    /// `channel 2 write text "z"`. First effect uses ref 2, 500 ms; second
    /// effect uses ref 1, 0 ms; attribute ends at default.
    func test_row06_onceTransitionAppliesThenFallsBackToDefault() {
        let once = F.write(2, text: "y", riders: Riders(transition: TransitionRider(ref: 2, ms: 500, scope: .once)))
        let (afterOnce, onceEffects) = run(F.fresh(), [once], frame: 100)
        let first = transitions(in: onceEffects)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.transition, 2)
        XCTAssertEqual(first.first?.ms, 500)
        XCTAssertEqual(channel(2, in: afterOnce).attributes.transition,
                       Tracked(value: TransitionSetting(ref: 2, ms: 500), origin: .once, shadow: nil))

        let (afterNext, nextEffects) = run(afterOnce, [F.write(2, text: "z")], frame: 200)
        let second = transitions(in: nextEffects)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second.first?.transition, 1)
        XCTAssertEqual(second.first?.ms, 0)
        XCTAssertEqual(channel(2, in: afterNext).attributes.transition, .defaulted(TransitionSetting(ref: 1)))
    }

    /// Row 7 — Pointer in list L1, grade 5 tracked on channel 2. Fire a cue
    /// in list L2 (`trackThrough` false). `boundary` effect; grade default;
    /// content unchanged.
    func test_row07_listBoundaryResetsTrackedAttributes() {
        var before = F.fresh()
        before.pointer = F.pointer(list: 1, cue: 1)
        before.channels[2]?.content = text("verse 1")
        before.channels[2]?.attributes.grade = Tracked(value: 5, origin: .tracked)

        let (state, effects) = run(before, [.listCue(list: 2, cue: 2)], frame: 100)
        XCTAssertTrue(effects.contains(.boundary(list: F.listUuid(2), reset: true)), "\(effects)")
        XCTAssertEqual(channel(2, in: state).attributes.grade, .defaulted(0))
        XCTAssertEqual(channel(2, in: state).content, text("verse 1"))
        XCTAssertEqual(state.pointer, F.pointer(list: 2, cue: 2))
    }

    /// Row 8 — As 7 but L2 has `trackThrough`. Fire a cue in L2.
    /// No reset; grade 5 remains; no `boundary` reset list.
    func test_row08_trackThroughKeepsAttributesAcrossBoundary() {
        var before = F.fresh()
        before.pointer = F.pointer(list: 1, cue: 1)
        before.channels[2]?.content = text("verse 1")
        before.channels[2]?.attributes.grade = Tracked(value: 5, origin: .tracked)

        let (state, effects) = run(before, [.listCue(list: 6, cue: 2)], frame: 100)
        XCTAssertFalse(effects.contains(.boundary(list: F.listUuid(6), reset: true)))
        XCTAssertEqual(channel(2, in: state).attributes.grade, Tracked(value: 5, origin: .tracked))
        XCTAssertEqual(channel(2, in: state).content, text("verse 1"))
        XCTAssertEqual(state.pointer, F.pointer(list: 6, cue: 2))
    }

    /// Row 9 — Channel 1 playing A, grade 5 tracked: `channel 1 clear`.
    /// Content empty; grade still 5; `transition` effect to empty with the
    /// current transition.
    func test_row09_clearIsContentOnly() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 10)
        before.channels[1]?.attributes.grade = Tracked(value: 5, origin: .tracked)
        before.channels[1]?.attributes.transition = Tracked(value: TransitionSetting(ref: 2), origin: .tracked)

        let clear = Command.channelClear(channel: .number(1))
        let (state, effects) = run(before, [clear], frame: 100)
        XCTAssertEqual(channel(1, in: state).content, .empty)
        XCTAssertEqual(channel(1, in: state).attributes.grade, Tracked(value: 5, origin: .tracked))
        XCTAssertEqual(channel(1, in: state).attributes.transition,
                       Tracked(value: TransitionSetting(ref: 2), origin: .tracked))
        XCTAssertEqual(effects, [.transition(TransitionEffect(
            channel: 1, from: media(F.mediaA, startedAt: 10), to: .empty, transition: 2, ms: 500,
            audioTransition: 1, audioMs: 0))])
    }

    /// Row 10 — Several channels with content and tracked attributes:
    /// `system clearall`. Every channel empty, every attribute `{default, default}`.
    func test_row10_clearAllResetsEverything() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 10)
        before.channels[1]?.attributes.grade = Tracked(value: 5, origin: .tracked)
        before.channels[2]?.content = text("verse")
        before.channels[2]?.attributes.transition = Tracked(value: TransitionSetting(ref: 2, ms: 250), origin: .once, shadow: nil)
        before.channels[3]?.content = .slide(SlideInstance(ref: F.slideS, build: 2))
        before.channels[3]?.attributes.gain = Tracked(value: -6, origin: .tracked)

        let (state, effects) = run(before, [.systemClearAll], frame: 100)
        for n in 1...3 {
            XCTAssertEqual(channel(n, in: state).content, .empty, "channel \(n)")
            XCTAssertEqual(channel(n, in: state).attributes, defaultAttributes, "channel \(n)")
        }
        XCTAssertEqual(channel(1, in: state).outgoing, [OutgoingInstance(instance: MediaInstance(ref: F.mediaA, startedAtFrame: 10), endsAtFrame: 100)],
                       "the clear is a write of empty, so A goes outgoing until its (cut) transition ends")
        XCTAssertEqual(transitions(in: effects).map(\.channel), [1, 2, 3])
        XCTAssertFalse(effects.contains(.noop(.systemClearAll)))
    }

    /// Row 11 — Channel 1 playing A, grade 5 tracked: `channel 1 reset`.
    /// Grade default; content A unchanged, `startedAtFrame` unchanged.
    func test_row11_resetIsAttributesOnly() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 10)
        before.channels[1]?.attributes.grade = Tracked(value: 5, origin: .tracked)

        let (state, effects) = run(before, [.channelReset(channel: .number(1))], frame: 100)
        XCTAssertEqual(channel(1, in: state).attributes, defaultAttributes)
        XCTAssertEqual(channel(1, in: state).content, media(F.mediaA, startedAt: 10))
        XCTAssertEqual(effects, [.attribute(channel: 1, attribute: .grade, old: .grade(5), new: .grade(0), ms: nil)])
    }

    /// Row 12 — Channel 2 locked. Cue group writes channel 2.
    /// `blocked` effect; channel 2 unchanged; other channels in the group written.
    func test_row12_lockBlocksCueWrites() {
        var before = F.fresh()
        before.channels[2]?.lock = true
        before.channels[2]?.content = text("held")
        let writeTwo = F.write(2, text: "new")
        let writeThree = F.write(3, text: "also new")

        let (state, effects) = run(before, [writeTwo, writeThree], frame: 100, source: .cue)
        XCTAssertEqual(channel(2, in: state), channel(2, in: before))
        XCTAssertEqual(channel(3, in: state).content, text("also new"))
        XCTAssertEqual(effects.first, .blocked(channel: 2, command: writeTwo))
        XCTAssertEqual(transitions(in: effects).map(\.channel), [3])
    }

    /// Row 13 — Channel 2 locked. Same write with source `osc`. Write applies.
    func test_row13_lockIgnoresOtherSources() {
        var before = F.fresh()
        before.channels[2]?.lock = true
        before.channels[2]?.content = text("held")

        let (state, effects) = run(before, [F.write(2, text: "new")], frame: 100, source: .osc)
        XCTAssertEqual(channel(2, in: state).content, text("new"))
        XCTAssertTrue(channel(2, in: state).lock)
        XCTAssertEqual(transitions(in: effects).map(\.channel), [2])
    }

    /// Row 14 — Cap 2; A playing; frame 100: `write B transition 2 1000 once`
    /// at frame 100, then `write C` at frame 110. After B: outgoing A ends at
    /// frame 160. After C: `steppedOn` A; outgoing is B; content C.
    func test_row14_decoderBudgetStepsOnOldestOutgoing() {
        var before = F.fresh()
        let a = MediaInstance(ref: F.mediaA, startedAtFrame: 50)
        before.channels[1]?.content = .media(a)

        let writeB = F.write(1, media: F.mediaB, riders: Riders(transition: TransitionRider(ref: 2, ms: 1000, scope: .once)))
        let (afterB, bEffects) = run(before, [writeB], frame: 100)
        XCTAssertEqual(channel(1, in: afterB).outgoing, [OutgoingInstance(instance: a, endsAtFrame: 160)])
        XCTAssertEqual(channel(1, in: afterB).content, media(F.mediaB, startedAt: 100))
        XCTAssertFalse(bEffects.contains { if case .steppedOn = $0 { return true } else { return false } })

        let (afterC, cEffects) = run(afterB, [F.write(1, media: F.mediaC)], frame: 110)
        XCTAssertTrue(cEffects.contains(.steppedOn(channel: 1, dropped: F.mediaA)), "\(cEffects)")
        XCTAssertEqual(channel(1, in: afterC).outgoing,
                       [OutgoingInstance(instance: MediaInstance(ref: F.mediaB, startedAtFrame: 100), endsAtFrame: 110)])
        XCTAssertEqual(channel(1, in: afterC).content, media(F.mediaC, startedAt: 110))
    }

    /// Spec 3 §4 as corrected 2026-11-27 — the outgoing ends "after the delay a J cut puts before the picture's
    /// transition when the outgoing or incoming item has sound (Spec 4 §11)". At the fixture's 60 fps: a 1000 ms dissolve
    /// from frame 100 ends at 160, as in row 14; a J cut of 500 ms puts it at 190, but only when A or B has sound.
    func test_aJCutsDelayKeepsTheOutgoingWhenEitherSideHasSound() {
        var library = F.library
        library.audioTransitions.append(AudioTransition(number: 3, type: .crossfade, ms: 400, offsetMs: -500))
        library.audioTransitions.append(AudioTransition(number: 4, type: .crossfade, ms: 400, offsetMs: 300))
        var before = F.fresh()
        let a = MediaInstance(ref: F.mediaA, startedAtFrame: 50)
        before.channels[1]?.content = .media(a)
        func written(_ audio: Int, sound: Bool) -> [OutgoingInstance] {
            var lib = library
            lib.mediaIndex = MediaIndex(entries: [F.mediaA, F.mediaB].map {
                MediaEntry(id: $0, path: "\($0).mov", kind: .video, size: 1, durationMs: 10_000, hasAudio: sound)
            })
            let write = F.write(1, media: F.mediaB, riders: Riders(transition: TransitionRider(ref: 2, ms: 1000, scope: .once),
                                                                   audioTransition: TransitionRider(ref: audio, scope: .once)))
            return channel(1, in: run(before, [write], frame: 100, library: lib).0).outgoing
        }
        XCTAssertEqual(written(3, sound: true), [OutgoingInstance(instance: a, endsAtFrame: 190)], "the picture starts 500 ms late")
        XCTAssertEqual(written(3, sound: false), [OutgoingInstance(instance: a, endsAtFrame: 160)], "no sound: the offset changes nothing")
        XCTAssertEqual(written(4, sound: true), [OutgoingInstance(instance: a, endsAtFrame: 160)],
                       "an L cut's sound outlives its picture with its video decoder released, so it doesn't count")
    }

    /// Row 15 — Tracking switch for grade off: `channel 2 grade 5`, then
    /// `channel 2 write text "y"`. Grade 5 (`once`) after the first; default
    /// after the second.
    func test_row15_trackingSwitchOffMakesWritesOnce() {
        var machine = F.machine
        machine.tracking.grade = false

        let (afterGrade, _) = run(F.fresh(), [.channelGrade(channel: .number(2), ref: 5, ms: nil)], frame: 100, machine: machine)
        XCTAssertEqual(channel(2, in: afterGrade).attributes.grade, Tracked(value: 5, origin: .once, shadow: nil))

        let (afterWrite, _) = run(afterGrade, [F.write(2, text: "y")], frame: 101, machine: machine)
        XCTAssertEqual(channel(2, in: afterWrite).attributes.grade, .defaulted(0))
    }

    /// Row 16 — Pointer on the last cue of the last item: `next`.
    /// `noop`; pointer unchanged; nothing armed.
    func test_row16_nextPastTheEndIsNoop() {
        var before = F.fresh()
        before.pointer = F.pointer(item: 5, list: 3, cue: 2)

        let (state, effects) = run(before, [.next], frame: 100)
        XCTAssertEqual(effects, [.noop(.next)])
        XCTAssertEqual(state.pointer, before.pointer)
        XCTAssertNil(state.armed)
        XCTAssertEqual(state, before)
    }

    /// Row 17 — Pointer on the last cue of item 3; item 4 is a header, item 5
    /// a different list: `next`. Pointer on item 5 cue 1; `boundary` effect;
    /// header skipped.
    func test_row17_nextCrossesItemsAndSkipsHeaders() {
        var before = F.fresh()
        before.pointer = F.pointer(item: 3, list: 2, cue: 2)
        before.channels[2]?.attributes.grade = Tracked(value: 5, origin: .tracked)

        let (state, effects) = run(before, [.next], frame: 100)
        XCTAssertEqual(state.pointer, F.pointer(item: 5, list: 3, cue: 1))
        XCTAssertTrue(effects.contains(.boundary(list: F.listUuid(3), reset: true)), "\(effects)")
        XCTAssertEqual(channel(1, in: state).content, media(F.mediaC, startedAt: 100))
        XCTAssertEqual(channel(2, in: state).attributes.grade, .defaulted(0))
        XCTAssertEqual(effects.last, .pointer(old: before.pointer, new: state.pointer, armed: nil))
    }

    /// Row 18 — Live: channel 2 text y; next two cues write channel 2 z then
    /// nothing. Lookahead +1, +2: both resolve to z; +3 past the end resolves
    /// to empty.
    func test_row18_lookaheadHoldsAndEndsEmpty() {
        var live = F.fresh()
        live.pointer = F.pointer(list: 5, cue: 1)
        live.channels[2]?.content = text("y")
        let context = F.context(frame: 1000, source: .engine)

        let plusOne = lookahead(live, steps: 1, context: context)
        XCTAssertEqual(plusOne.map { channel(2, in: $0).content }, text("z"))
        let plusTwo = lookahead(live, steps: 2, context: context)
        XCTAssertEqual(plusTwo.map { channel(2, in: $0).content }, text("z"))
        XCTAssertEqual(plusTwo.map { channel(1, in: $0).content }, media(F.mediaA, startedAt: 1000),
                       "frame held at the current frame so nothing appears to play")
        XCTAssertNil(lookahead(live, steps: 3, context: context), "past the end the slot is empty")
    }

    /// Row 19 — Fresh: `write slide S build 2`, then `write slide S build 3`,
    /// then `write slide S build 3`. `transition` then `build` 2 to 3 then `noop`.
    func test_row19_sameSlideDifferentBuildAnimates() {
        let build2 = F.write(1, slide: F.slideS, build: 2)
        let build3 = F.write(1, slide: F.slideS, build: 3)
        let (state, effects) = run(F.fresh(), [build2, build3, build3], frame: 100)
        XCTAssertEqual(effects.count, 3)
        XCTAssertEqual(effects[0].transitionEffect?.to, .slide(SlideInstance(ref: F.slideS, build: 2)))
        XCTAssertEqual(effects[1], .build(channel: 1, from: 2, to: 3))
        XCTAssertEqual(effects[2], .noop(build3))
        XCTAssertEqual(channel(1, in: state).content, .slide(SlideInstance(ref: F.slideS, build: 3)))
    }

    /// Row 20 — Cue 1 fired at frame 100; cue 2 has Time 5 s: fire cue 1,
    /// then `cue 7` manually at frame 200. After fire: `armed` {cue 2, frame
    /// 400}. After manual fire: `armed` cleared.
    func test_row20_timeTriggerArmsAndManualFireDisarms() {
        let (afterOne, oneEffects) = run(F.fresh(), [.listCue(list: 4, cue: 1)], frame: 100)
        let expectedArmed = ArmedTrigger(itemUuid: nil, cueUuid: F.cueUuid(list: 4, cue: 2), atFrame: 400)
        XCTAssertEqual(afterOne.armed, expectedArmed)
        XCTAssertEqual(afterOne.pointer, F.pointer(list: 4, cue: 1))
        XCTAssertEqual(oneEffects.last, .pointer(old: nil, new: afterOne.pointer, armed: expectedArmed))

        let (afterSeven, sevenEffects) = run(afterOne, [.cue(7)], frame: 200)
        XCTAssertNil(afterSeven.armed)
        XCTAssertEqual(afterSeven.pointer, F.pointer(list: 4, cue: 7))
        XCTAssertEqual(sevenEffects.last, .pointer(old: afterOne.pointer, new: afterSeven.pointer, armed: nil))
    }

    /// Row 21 — Cue 1 has advance-after 8 s; cue 2 has Time 5 s: fire cue 1
    /// at frame 100. `armed` at frame 400 (the shorter wins).
    func test_row21_shorterOfAdvanceAfterAndTimeWins() {
        var library = F.library
        library.lists = library.lists.map { $0.number == 4 ? F.triggerList(advanceAfterMs: 8000) : $0 }
        let (state, _) = run(F.fresh(), [.listCue(list: 4, cue: 1)], frame: 100, library: library)
        XCTAssertEqual(state.armed, ArmedTrigger(itemUuid: nil, cueUuid: F.cueUuid(list: 4, cue: 2), atFrame: 400))

        // And the other way round: advance-after shorter than Time.
        library.lists = library.lists.map { $0.number == 4 ? F.triggerList(advanceAfterMs: 2000) : $0 }
        let (state2, _) = run(F.fresh(), [.listCue(list: 4, cue: 1)], frame: 100, library: library)
        XCTAssertEqual(state2.armed, ArmedTrigger(itemUuid: nil, cueUuid: F.cueUuid(list: 4, cue: 2), atFrame: 220))
    }

    /// Row 22 — Channel 1 playing A: `channel 1 stop`. `transport: stopped`,
    /// `startedAtFrame` = landing frame; a text channel given `stop` yields `noop`.
    func test_row22_stopRewindsAndIsNoopOnText() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 100)
        before.channels[2]?.content = text("y")

        let stopOne = Command.channelTransport(channel: .number(1), mode: .stop)
        let stopTwo = Command.channelTransport(channel: .number(2), mode: .stop)
        let (state, effects) = run(before, [stopOne, stopTwo], frame: 300)
        XCTAssertEqual(channel(1, in: state).content, media(F.mediaA, startedAt: 300, transport: .stopped))
        XCTAssertEqual(channel(2, in: state).content, text("y"))
        XCTAssertEqual(effects, [.applied(stopOne), .noop(stopTwo)])
    }

    /// Row 23 — Any state: `timer 1 set 5:00`. `passthrough` effect; state unchanged.
    func test_row23_timerCommandsPassThrough() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 100)
        let timer = Command.timerSet(timer: 1, ms: 300_000)
        let (state, effects) = run(before, [timer], frame: 500)
        XCTAssertEqual(state, before)
        XCTAssertEqual(effects, [.passthrough(timer)])
        // Spec 6 §6 — "Every timer command is logged with `undo: none`, and the
        // projection passes it through (Spec 3 §6)": a count-up too.
        let up = Command.timerSet(timer: 1, ms: 0, up: true)
        let (after, upEffects) = run(before, [up], frame: 500)
        XCTAssertEqual(after, before)
        XCTAssertEqual(upEffects, [.passthrough(up)])
        XCTAssertEqual(up.undoClass, .none)
    }

    /// Row 25 (Spec 3 §9 as corrected 2026-11-30) — Channel 1 playing video A: `channel 1 seek 1:00`. `seek` effect {1,
    /// 60000}; state unchanged; a text channel, an empty one, missing media or a still given `seek` yields `noop`.
    func test_row25_seekMovesTheEnginesPlayheadAndIsNoopWithoutVideo() {
        let still = "sha256:" + String(repeating: "5e", count: 32)
        var library = F.library
        library.mediaIndex.add(MediaEntry(id: still, path: "still.png", kind: .image, size: 1))
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 100)
        before.channels[2]?.content = text("y")
        before.channels[4]?.content = .media(MediaInstance(ref: F.mediaB, startedAtFrame: 100, missing: true))
        before.channels[5]?.content = media(still, startedAt: 100)

        let seeks = [1, 2, 3, 4, 5].map { Command.channelSeek(channel: .number($0), ms: 60_000) }
        let (state, effects) = run(before, seeks, frame: 300, library: library)
        XCTAssertEqual(state, before, "a seek changes nothing in the state of a playing instance")
        XCTAssertEqual(effects, [.seek(channel: 1, ms: 60_000)] + seeks.dropFirst().map { Effect.noop($0) })

        // Paused stays paused; the lock never applies (Spec 2 §3, `passes`); the class is runtime.
        before.channels[1]?.content = media(F.mediaA, startedAt: 100, transport: .paused)
        before.channels[1]?.lock = true
        let (paused, pausedEffects) = run(before, [seeks[0]], frame: 300, source: .cue)
        XCTAssertEqual(paused.channels[1]?.content, media(F.mediaA, startedAt: 100, transport: .paused))
        XCTAssertEqual(pausedEffects, [.seek(channel: 1, ms: 60_000)])
        XCTAssertEqual(seeks[0].lockClass, .passes)
        XCTAssertEqual(seeks[0].undoClass, .runtime)
    }

    /// Row 26 (Spec 3 §9 as corrected 2026-11-30) — Channel 1 stopped video A: `channel 1 seek 0:30`.
    /// `transport: paused`, `startedAtFrame` unchanged; `seek` effect {1, 30000}. With `all`, each media channel.
    func test_row26_aSeekLeavesAStoppedInstancePausedThere() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 100, transport: .stopped)
        before.channels[3]?.content = media(F.mediaB, startedAt: 120)
        let seek = Command.channelSeek(channel: .number(1), ms: 30_000)
        let (state, effects) = run(before, [seek], frame: 300)
        XCTAssertEqual(channel(1, in: state).content, media(F.mediaA, startedAt: 100, transport: .paused))
        XCTAssertEqual(effects, [.seek(channel: 1, ms: 30_000)])

        let (_, all) = run(before, [.channelSeek(channel: .all, ms: 0)], frame: 300)
        XCTAssertEqual(all.filter { if case .seek = $0 { return true } else { return false } }, [.seek(channel: 1, ms: 0), .seek(channel: 3, ms: 0)])
    }

    // MARK: - Rows 27 to 38 (Spec 3 §9 as corrected 2026-12-08, Area 27: end actions)

    /// A pool item with its defaults, in a copy of the library (Spec 8 §2: a write falls back to them).
    private static let itemA = "sha256:" + String(repeating: "a1", count: 32)

    private func library(itemDefaults defaults: MediaDefaults) -> Library {
        var library = F.library
        _ = library.mediaIndex.add(MediaEntry(id: Self.itemA, path: "a.mp4", kind: .video, size: 1, durationMs: 60_000, defaults: defaults))
        return library
    }

    private func writeA(_ end: EndAction? = nil, loop: Bool = false) -> Command {
        write(Self.itemA, end: end, loop: loop)
    }

    private func write(_ ref: String, end: EndAction?, loop: Bool = false) -> Command {
        .channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: ref, loop: loop, end: end))))
    }

    /// Row 27 — Fresh, frame 100: `channel 1 write media A end clear transition 2 5.0 offset 3.0`. Content A;
    /// `endBehavior` clear, `endTransition` {2, 5000}, `endOffsetMs` 3000, `loop` false; `transition` effect as in row 1.
    func test_row27_aWriteNamesItsClear() {
        let end = EndAction(action: .clear, transition: TransitionSetting(ref: 2, ms: 5000), offsetMs: 3000)
        let (state, effects) = run(F.fresh(), [write(F.mediaA, end: end)], frame: 100)
        let expected = ContentInstance.media(MediaInstance(ref: F.mediaA, startedAtFrame: 100, endBehavior: .clear,
                                                           endTransition: TransitionSetting(ref: 2, ms: 5000), endOffsetMs: 3000))
        XCTAssertEqual(channel(1, in: state).content, expected)
        XCTAssertEqual(channel(1, in: state).content.media?.loop, false)
        XCTAssertEqual(effects, [.transition(TransitionEffect(
            channel: 1, from: .empty, to: expected, transition: 1, ms: 0, audioTransition: 1, audioMs: 0))])
    }

    /// Row 28 — Item A loops by default: `channel 1 write media A end hold`. `endBehavior` hold, `loop` false.
    func test_row28_aWritesHoldRefusesTheItemsLoop() {
        let (state, _) = run(F.fresh(), [writeA(EndAction(action: .hold))], frame: 100, library: library(itemDefaults: MediaDefaults(loop: true)))
        XCTAssertEqual(channel(1, in: state).content.media?.endBehavior, .hold)
        XCTAssertEqual(channel(1, in: state).content.media?.loop, false)
    }

    /// Row 29 — Item A's `defaults.end` is clear, transition 2, `offsetMs` 2000: `channel 1 write media A`.
    /// `endBehavior` clear, `endTransition` {2, none}, `endOffsetMs` 2000.
    func test_row29_aWriteTakesTheItemsEnd() {
        let item = library(itemDefaults: MediaDefaults(end: EndAction(action: .clear, transition: TransitionSetting(ref: 2), offsetMs: 2000)))
        let (state, _) = run(F.fresh(), [writeA()], frame: 100, library: item)
        let media = channel(1, in: state).content.media
        XCTAssertEqual(media?.endBehavior, .clear)
        XCTAssertEqual(media?.endTransition, TransitionSetting(ref: 2))
        XCTAssertEqual(media?.endOffsetMs, 2000)
        XCTAssertEqual(media?.loop, false)
    }

    /// Row 30 — As 29: `channel 1 write media A end clear offset 1.0`. `endTransition` {2, none} (the item's),
    /// `endOffsetMs` 1000: a Clear's settings fall back part by part (G-123).
    func test_row30_aClearsSettingsFallBackPartByPart() {
        let item = library(itemDefaults: MediaDefaults(end: EndAction(action: .clear, transition: TransitionSetting(ref: 2), offsetMs: 2000)))
        let (state, _) = run(F.fresh(), [writeA(EndAction(action: .clear, offsetMs: 1000))], frame: 100, library: item)
        XCTAssertEqual(channel(1, in: state).content.media?.endTransition, TransitionSetting(ref: 2))
        XCTAssertEqual(channel(1, in: state).content.media?.endOffsetMs, 1000)
    }

    /// Row 31 — Item A loops by default and has a `defaults.end`: `channel 1 write media A`. `endBehavior` loop,
    /// `loop` true: the item's loop wins.
    func test_row31_theItemsLoopWinsOverItsEnd() {
        let item = library(itemDefaults: MediaDefaults(loop: true, end: EndAction(action: .clear, offsetMs: 2000)))
        let (state, _) = run(F.fresh(), [writeA()], frame: 100, library: item)
        XCTAssertEqual(channel(1, in: state).content.media?.endBehavior, .loop)
        XCTAssertEqual(channel(1, in: state).content.media?.loop, true)
    }

    /// Row 32 — Any: `channel 1 write media A loop end hold`. Rejected `badValue` by validation (Spec 2 §8); nothing
    /// changes.
    func test_row32_loopAndEndAreRefused() {
        let command = writeA(EndAction(action: .hold), loop: true)
        let rejection = CommandValidator.validate(command, context: ValidationContext(library: library(itemDefaults: MediaDefaults()),
                                                                                      machine: F.machine))
        XCTAssertEqual(rejection?.reason, .badValue)
    }

    /// Row 33 — Channel 1 playing A; transition 1 tracked; audio transition 3 `once` with shadow 1; grade 5 tracked:
    /// `channel 1 clear transition 2 5.0`. Content empty; `transition` effect to empty with ref 2, 5000 ms, audio
    /// transition 3; every attribute unchanged, the `once` audio transition and its shadow included. (The fixture's audio
    /// transitions are 1 and 2, so 2 stands for the table's 3.)
    func test_row33_aClearWithItsOwnTransitionChangesNoAttribute() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 100)
        before.channels[1]?.attributes.transition = Tracked(value: TransitionSetting(ref: 1), origin: .tracked)
        before.channels[1]?.attributes.audioTransition = Tracked(value: TransitionSetting(ref: 2), origin: .once,
                                                                  shadow: TransitionSetting(ref: 1))
        before.channels[1]?.attributes.grade = Tracked(value: 5, origin: .tracked)
        let attributes = before.channels[1]?.attributes
        let (state, effects) = run(before, [.channelClear(channel: .number(1), transition: TransitionSetting(ref: 2, ms: 5000))], frame: 300)
        XCTAssertEqual(channel(1, in: state).content, .empty)
        XCTAssertEqual(channel(1, in: state).attributes, attributes)
        XCTAssertEqual(transitions(in: effects).map(\.transition), [2])
        XCTAssertEqual(transitions(in: effects).map(\.ms), [5000])
        XCTAssertEqual(transitions(in: effects).map(\.audioTransition), [2])
        XCTAssertEqual(transitions(in: effects).map(\.to), [.empty])
        // At its own length when it names none; a clear of an empty channel is a noop as before.
        let (_, ownLength) = run(before, [.channelClear(channel: .number(1), transition: TransitionSetting(ref: 3))], frame: 300)
        XCTAssertEqual(transitions(in: ownLength).map(\.ms), [1000])
        let (_, none) = run(F.fresh(), [.channelClear(channel: .number(1), transition: TransitionSetting(ref: 2))], frame: 300)
        XCTAssertEqual(none, [.noop(.channelClear(channel: .number(1), transition: TransitionSetting(ref: 2)))])
    }

    /// Row 34 — Channel 1 playing A, `endBehavior` hold: `channel 1 end clear`. `endBehavior` clear, `endTransition`
    /// none, `endOffsetMs` none; `applied`.
    func test_row34_endClearAloneTakesTheChannelsTransition() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 100)
        let command = Command.channelEndBehavior(channel: .number(1), mode: .clear)
        let (state, effects) = run(before, [command], frame: 300)
        XCTAssertEqual(channel(1, in: state).content, .media(MediaInstance(ref: F.mediaA, startedAtFrame: 100, endBehavior: .clear)))
        XCTAssertEqual(effects, [.applied(command)])
    }

    /// Row 35 — Channel 1 playing A after `channel 1 end clear transition 2 5.0 offset 3.0`: `channel 1 end hold`, then
    /// `channel 1 end clear transition 3`. After the first: `endBehavior` hold, `endTransition` {2, 5000} and
    /// `endOffsetMs` 3000 kept. After the second: `endBehavior` clear, `endTransition` {3, none}, `endOffsetMs` none.
    func test_row35_holdKeepsTheSettingsAndClearSetsThemWhole() {
        var before = F.fresh()
        before.channels[1]?.content = media(F.mediaA, startedAt: 100)
        let (cleared, _) = run(before, [.channelEndBehavior(channel: .number(1), mode: .clear, transition: TransitionSetting(ref: 2, ms: 5000),
                                                            offsetMs: 3000)], frame: 300)
        let (held, _) = run(cleared, [.channelEndBehavior(channel: .number(1), mode: .hold)], frame: 310)
        XCTAssertEqual(channel(1, in: held).content.media?.endBehavior, .hold)
        XCTAssertEqual(channel(1, in: held).content.media?.endTransition, TransitionSetting(ref: 2, ms: 5000))
        XCTAssertEqual(channel(1, in: held).content.media?.endOffsetMs, 3000)
        let (again, _) = run(held, [.channelEndBehavior(channel: .number(1), mode: .clear, transition: TransitionSetting(ref: 3))], frame: 320)
        XCTAssertEqual(channel(1, in: again).content.media?.endBehavior, .clear)
        XCTAssertEqual(channel(1, in: again).content.media?.endTransition, TransitionSetting(ref: 3))
        XCTAssertNil(channel(1, in: again).content.media?.endOffsetMs)
    }

    /// Row 36 — As 35's end; a text channel; an empty channel: `channel 1 end clear transition 3`; the same to the
    /// other two. `noop` each.
    func test_row36_endIsNoopWhenItChangesNothing() {
        var before = F.fresh()
        before.channels[1]?.content = .media(MediaInstance(ref: F.mediaA, startedAtFrame: 100, endBehavior: .clear,
                                                           endTransition: TransitionSetting(ref: 3)))
        before.channels[2]?.content = text("y")
        let commands = (1...3).map { Command.channelEndBehavior(channel: .number($0), mode: .clear, transition: TransitionSetting(ref: 3)) }
        let (state, effects) = run(before, commands, frame: 300)
        XCTAssertEqual(state, before)
        XCTAssertEqual(effects, commands.map { Effect.noop($0) })
    }

    /// Row 37 — Channel 1 playing A with `endBehavior` hold, set live; the write's own was clear: `channel 1 write media
    /// A`. Restarts A; `endBehavior` from the write: the item's, else hold.
    func test_row37_aRewriteTakesItsWritesEndAction() {
        let (playing, _) = run(F.fresh(), [writeA(EndAction(action: .clear)), .channelEndBehavior(channel: .number(1), mode: .hold)],
                               frame: 100, library: library(itemDefaults: MediaDefaults()))
        XCTAssertEqual(channel(1, in: playing).content.media?.endBehavior, .hold)
        let (plain, _) = run(playing, [writeA()], frame: 400, library: library(itemDefaults: MediaDefaults()))
        XCTAssertEqual(channel(1, in: plain).content.media?.startedAtFrame, 400)
        XCTAssertEqual(channel(1, in: plain).content.media?.endBehavior, .hold, "no item default: hold")
        let (fromItem, _) = run(playing, [writeA()], frame: 400,
                                library: library(itemDefaults: MediaDefaults(end: EndAction(action: .clear))))
        XCTAssertEqual(channel(1, in: fromItem).content.media?.endBehavior, .clear, "the item's")
    }

    /// Row 38 — Cue 1 writes A on channel 1 with `end clear transition 2`; channel 1 plays A (same in and out) with
    /// `endBehavior` hold: `cue 2 state`. Channel 1 keeps playing A with no transition, and takes `endBehavior` clear and
    /// `endTransition` {2, none}; `applied` (G-120).
    func test_row38_firingWithStateKeepsTheClipAndTakesItsEndAction() {
        let list = List(uuid: F.listUuid(9), number: 9, title: "Ends", cues: [
            F.cue(list: 9, 1, commands: [write(F.mediaA, end: EndAction(action: .clear, transition: TransitionSetting(ref: 2)))]),
            F.cue(list: 9, 2, commands: [F.write(2, text: "y")]),
        ])
        var library = F.library
        library.lists.append(list)
        let (fired, _) = run(F.fresh(), [.listCue(list: 9, cue: 1), .channelEndBehavior(channel: .number(1), mode: .hold)],
                             frame: 100, library: library)
        XCTAssertEqual(channel(1, in: fired).content.media?.endBehavior, .hold)
        let (state, effects) = run(fired, [.listCue(list: 9, cue: 2, state: true)], frame: 400, library: library)
        let media = channel(1, in: state).content.media
        XCTAssertEqual(media?.startedAtFrame, 100, "keeps playing")
        XCTAssertEqual(media?.endBehavior, .clear)
        XCTAssertEqual(media?.endTransition, TransitionSetting(ref: 2))
        XCTAssertEqual(transitions(in: effects).filter { $0.channel == 1 }, [], "no transition")
        XCTAssertTrue(effects.contains(.applied(.channelEndBehavior(channel: .number(1), mode: .clear, transition: TransitionSetting(ref: 2)))))
    }

    /// Row 24 — Any state and context: same inputs twice. Identical outputs.
    func test_row24_determinism() {
        var before = F.fresh()
        before.pointer = F.pointer(item: 2, list: 1, cue: 1)
        before.channels[1]?.content = media(F.mediaA, startedAt: 10)
        before.channels[2]?.attributes.grade = Tracked(value: 5, origin: .tracked)
        let commands: [Command] = [
            F.write(1, media: F.mediaB, riders: Riders(transition: TransitionRider(ref: 2, ms: nil, scope: .once))),
            .channelGrade(channel: .number(2), ref: 6, ms: 1000),
            .next,
            .stackBlackout(stack: .number(1), state: .toggle),
            .popupSet(popup: 1, text: "Nursery", clearAfterMs: 30_000),
            .timerSet(timer: 1, ms: 1000),
            .next,
            .macro(1),
        ]
        let first = run(before, commands, frame: 777, source: .osc)
        let second = run(before, commands, frame: 777, source: .osc)
        XCTAssertEqual(first.0, second.0)
        XCTAssertEqual(first.1, second.1)
    }
}
