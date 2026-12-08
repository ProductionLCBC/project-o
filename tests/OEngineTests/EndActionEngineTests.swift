import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §6 as corrected 2026-12-08 (Area 27), End of media — "A Clear starts at the out-point in force less its
/// offset, never before the in-point. The start is a media time, read on the picture's own clock: a pause holds it off,
/// a seek moves the picture to or past it ... the engine issues `channel N clear [transition R [DURATION]]` with source
/// `engine` in the build for the first frame whose media time is at or past the start, before the queued groups." And
/// Loops — "The readers, picture and sound, read whether to loop at each pass's switch, so `channel N end` takes effect
/// in the pass that plays".
///
/// The control side over the fakes, at 60 frames a second: `dawn` is 2000 ms with no sound and loops by its pool
/// default; `dawnSound` is the same file listed with sound, for the J cut. W is the frame the write lands on: dawn's
/// clock reads 0 there, so frame W + k reads k × 16.7 ms. Transition 2 dissolves in 500 ms (30 frames), 3 fades through
/// a color in 1000 ms; audio transition 3 fades through silence with a −200 ms offset. Channel 1's transition is 1, a cut.
final class EndActionEngineTests: XCTestCase {
    typealias E = EngineFixtures
    let tickMs = 1000.0 / 60
    static let dawnSound = "sha256:" + String(repeating: "da55", count: 16)

    func makeEngine() throws -> (HeadlessEngine, FakeSourceFactory) {
        var library = try E.library()
        var sound = try XCTUnwrap(library.mediaIndex.entry(E.dawn))
        sound.id = Self.dawnSound
        sound.hasAudio = true
        XCTAssertTrue(library.mediaIndex.add(sound))
        let engine = try HeadlessEngine(library: library, machine: E.spikeMachine(), media: E.media)
        return (engine, try XCTUnwrap(engine.fakeSources))
    }

    /// Sends the commands and runs the tick they land on; that frame.
    @discardableResult
    func land(_ engine: HeadlessEngine, _ texts: String...) -> Int64 {
        for text in texts { XCTAssertNil(engine.send(text), text) }
        engine.tick()
        return engine.frame
    }

    /// The engine's own clear of channel 1, if this tick's build issued one.
    func endClear(_ engine: HeadlessEngine) -> ExecutedCommand? {
        engine.lastExecuted.first { executed in
            guard executed.source.kind == .engine, case .channelClear(.number(1), _) = executed.command else { return false }
            return true
        }
    }

    /// Ticks until the engine clears channel 1; the frame and the command, or nil after `limit` ticks.
    func tickUntilEndClear(_ engine: HeadlessEngine, limit: Int = 400) -> (frame: Int64, executed: ExecutedCommand)? {
        for _ in 0..<limit {
            engine.tick()
            if let executed = endClear(engine) { return (engine.frame, executed) }
        }
        return nil
    }

    func pass(_ engine: HeadlessEngine) -> ChannelPass? {
        engine.lastPlan?.channelPasses.first { $0.channel == 1 }
    }

    /// What channel 1 draws coming in: its instance's media time, or nil.
    func drawnMs(_ engine: HeadlessEngine) -> Double? {
        guard case .instance(_, let ms)? = pass(engine)?.incoming.source else { return nil }
        return ms
    }

    /// What channel 1 draws going out, under a transition: its instance's media time, or nil.
    func outgoingMs(_ engine: HeadlessEngine) -> Double? {
        guard case .instance(_, let ms)? = pass(engine)?.outgoing?.source else { return nil }
        return ms
    }

    func position(_ engine: HeadlessEngine) -> Int? {
        engine.control.mediaTimings(at: engine.frame)[1]?.positionMs
    }

    func runtime(_ engine: HeadlessEngine) -> MediaRuntime? {
        guard case .media(let m)? = engine.control.model.channels[1]?.live else { return nil }
        return m
    }

    // MARK: - The start

    /// "the offset is the instance's `endOffsetMs`, else the length of the clear's transition": a 500 ms dissolve
    /// starts 500 ms before the out-point, so its outgoing picture plays to the out-point and the dissolve ends there.
    func test_aClearStartsItsTransitionsLengthBeforeTheOutPointAndFinishesOnIt() throws {
        let (engine, _) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        let (frame, executed) = try XCTUnwrap(tickUntilEndClear(engine))
        XCTAssertEqual(frame, w + 90, "1500 ms in")
        XCTAssertEqual(executed.command, .channelClear(channel: .number(1), transition: TransitionSetting(ref: 2)),
                       "the instance's own transition, named in the command the log keeps")
        XCTAssertEqual(executed.result, .ok)
        XCTAssertEqual(engine.state.channels[1]?.content, .empty)
        XCTAssertEqual(pass(engine)?.transition?.type, .dissolve)
        engine.tick(count: 29)
        XCTAssertEqual(try XCTUnwrap(outgoingMs(engine)), 1983.33, accuracy: 0.01, "still playing on its last frame")
        engine.tick(count: 2)
        XCTAssertNil(outgoingMs(engine), "and gone by the out-point")
        engine.tick(count: 120)
        XCTAssertTrue(engine.rejections.isEmpty)
    }

    /// "The clear's transition is the instance's `endTransition`, else the channel's transition attribute at the
    /// start": the command names none, and the clear runs the channel's 1000 ms fade, which sets the start.
    func test_withNoTransitionItTakesTheChannelsAtTheStart() throws {
        let (engine, _) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear")
        land(engine, "channel 1 transition 3")
        let (frame, executed) = try XCTUnwrap(tickUntilEndClear(engine))
        XCTAssertEqual(frame, w + 60)
        XCTAssertEqual(executed.command, .channelClear(channel: .number(1)))
        XCTAssertEqual(pass(engine)?.transition?.type, .fadeThroughColor)
        engine.tick(count: 59)
        XCTAssertEqual(try XCTUnwrap(outgoingMs(engine)), 1983.33, accuracy: 0.01)
    }

    /// A cut clears on the out-point itself.
    func test_aCutClearsOnTheOutPoint() throws {
        let (engine, _) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 120)
    }

    /// An offset sets the start whatever the transition's length: none runs the dissolve to the last frame, a second
    /// clears with half a second of the clip still to play.
    func test_anOffsetSetsTheStart() throws {
        let (engine, _) = try makeEngine()
        var w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2 offset 0")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 120)
        engine.tick(count: 40)

        w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2 offset 1.0")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 60)
        engine.tick(count: 30)
        XCTAssertNil(outgoingMs(engine), "the dissolve over by 1500 ms")
    }

    /// "never before the in-point": an offset as long as the clip clears as soon as its reader has a frame.
    func test_anOffsetAsLongAsTheClipClearsOnTheReadersFirstFrame() throws {
        let (engine, sources) = try makeEngine()
        sources.readyAfterTicks = 3
        let w = land(engine, "channel 1 write media \(E.dawn) end clear offset 5.0")
        var wasReady = false
        var cleared: Int64?
        for _ in 0..<20 {
            wasReady = runtime(engine)?.ready ?? false
            engine.tick()
            if endClear(engine) != nil {
                cleared = engine.frame
                break
            }
        }
        let frame = try XCTUnwrap(cleared)
        XCTAssertFalse(wasReady, "not before the reader's first frame")
        XCTAssertLessThanOrEqual(frame, w + 4, "and on it")
    }

    /// "When the clip has sound and the channel's audio transition starts the picture's transition after the trigger
    /// (a J cut, §11), the start comes that much earlier" (G-121): 200 ms more, for the clip with sound only.
    func test_aJCutStartsTheClearThatMuchEarlierWhenTheClipHasSound() throws {
        let (engine, _) = try makeEngine()
        land(engine, "channel 1 audiotransition 3")
        var w = land(engine, "channel 1 write media \(Self.dawnSound) end clear transition 2")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 78, "700 ms before the out-point")
        engine.tick(count: 60)

        w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 90, "no sound, no J cut")
    }

    // MARK: - The picture's own clock

    /// "a pause holds it off": paused for a second, the clear comes a second later.
    func test_aPauseHoldsTheStartOff() throws {
        let (engine, _) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        engine.tick(count: 29)
        land(engine, "channel 1 pause")
        engine.tick(count: 59)
        XCTAssertNil(endClear(engine))
        land(engine, "channel 1 play")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 150)
    }

    /// The clear comes before the queued groups: a pause landing on the start's own frame finds the channel cleared and
    /// does nothing.
    func test_aPauseOnTheStartsFrameComesAfterTheClear() throws {
        let (engine, _) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        engine.tick(count: 89)
        let frame = land(engine, "channel 1 pause")
        XCTAssertEqual(frame, w + 90)
        XCTAssertEqual(engine.lastExecuted.map(\.source.kind), [.engine, .osc], "the engine's group first")
        XCTAssertEqual(engine.lastExecuted.map(\.result), [.ok, .noop])
    }

    /// "a seek moves the picture to or past it": playing, the clear comes on the seek's first frame.
    func test_aSeekPastTheStartClearsOnItsFirstFrame() throws {
        let (engine, sources) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        engine.tick(count: 9)
        sources.readyAfterTicks = 3
        land(engine, "channel 1 seek 1.8")
        var firstFrame: Int64?
        var cleared: Int64?
        for _ in 0..<10 {
            engine.tick()
            if firstFrame == nil, runtime(engine)?.pendingSeek == nil { firstFrame = engine.frame }
            if endClear(engine) != nil {
                cleared = engine.frame
                break
            }
        }
        XCTAssertLessThan(try XCTUnwrap(cleared), w + 90, "well before the clip would have reached the start")
        XCTAssertEqual(cleared, firstFrame, "on the seek's first frame")
        XCTAssertEqual(try XCTUnwrap(outgoingMs(engine)), 1800, accuracy: 0.01, "from the position sought")
    }

    /// "`play` ... starts the clear on that frame" (G-168): paused past the start, the clear comes in `play`'s own
    /// build, logged after it, and the outgoing instance plays on from where it was paused under the transition.
    func test_pausedPastTheStartTheClearComesWithPlay() throws {
        let (engine, _) = try makeEngine()
        land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        engine.tick(count: 9)
        land(engine, "channel 1 pause")
        land(engine, "channel 1 seek 1.8")
        engine.tick(count: 60)
        XCTAssertEqual(engine.state.channels[1]?.content.media?.transport, .paused)
        XCTAssertNil(endClear(engine))
        land(engine, "channel 1 play")
        XCTAssertNotNil(endClear(engine), "the clear lands in play's own build")
        XCTAssertEqual(engine.lastExecuted.map(\.source.kind), [.osc, .engine])
        XCTAssertEqual(engine.lastExecuted.map(\.result), [.ok, .ok])
        XCTAssertNil(engine.state.channels[1]?.content.media)
        let first = try XCTUnwrap(outgoingMs(engine))
        engine.tick(count: 6)
        let later = try XCTUnwrap(outgoingMs(engine))
        XCTAssertEqual(later - first, 100, accuracy: 1, "the outgoing plays, not held where it was paused")
        // No second clear.
        XCTAssertNil(tickUntilEndClear(engine, limit: 60))
    }

    /// "While a seek's reader pre-rolls the check waits for its first frame": the old picture passing the start while
    /// it waits clears nothing, and the clip clears at the start again, timed from the position sought.
    func test_aPreRollingSeekPutsTheCheckOff() throws {
        let (engine, sources) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        engine.tick(count: 79)
        sources.readyAfterTicks = 20
        land(engine, "channel 1 seek 0.5")
        var firstFrame: Int64?
        var cleared: Int64?
        for _ in 0..<200 {
            engine.tick()
            if firstFrame == nil, runtime(engine)?.pendingSeek == nil { firstFrame = engine.frame }
            if endClear(engine) != nil {
                cleared = engine.frame
                break
            }
        }
        let first = try XCTUnwrap(firstFrame)
        XCTAssertGreaterThan(first, w + 90, "the reader pre-rolled across the old start")
        XCTAssertEqual(cleared, first + 60, "a second on from 500 ms")
    }

    // MARK: - `channel N end`

    /// `end clear` set before the start clears at it; set past it, at once (on the next frame); set on a clip held at its
    /// out-point, at once too.
    func test_endClearClearsAtTheStartOrAtOnceWhenPastIt() throws {
        let (engine, _) = try makeEngine()
        var w = land(engine, "channel 1 write media \(E.dawn)")
        engine.tick(count: 9)
        land(engine, "channel 1 end clear transition 2")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 90)
        engine.tick(count: 40)

        w = land(engine, "channel 1 write media \(E.dawn) end hold")
        engine.tick(count: 99)
        let late = land(engine, "channel 1 end clear transition 2")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, late + 1)
        engine.tick(count: 40)

        w = land(engine, "channel 1 write media \(E.dawn) end hold")
        engine.tick(count: 200)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 2000, accuracy: 0.01, "held at the out-point")
        let held = land(engine, "channel 1 end clear")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, held + 1)
        XCTAssertGreaterThan(held, w)
    }

    /// "Loop to Hold or Clear ends at the current pass's out-point": a Clear set in the second pass starts by its rule
    /// within that pass, at 1500 ms into it.
    func test_loopToClearClearsWithinThePassThatPlays() throws {
        let (engine, sources) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn)")
        let source = try XCTUnwrap(sources.opened.last)
        XCTAssertTrue(source.loops)
        engine.tick(count: 149)
        land(engine, "channel 1 end clear transition 2")
        XCTAssertFalse(source.loops, "the reader told at once")
        XCTAssertEqual(position(engine), 500, "still 500 ms into the pass")
        XCTAssertEqual(try XCTUnwrap(tickUntilEndClear(engine)).frame, w + 210)
        engine.tick(count: 29)
        XCTAssertEqual(try XCTUnwrap(outgoingMs(engine)), 3983.33, accuracy: 0.01, "the pass's last frame, timed after the first pass")
    }

    /// Loop to Hold: the pass that plays ends at its out-point and holds there; the position stays in the pass.
    func test_loopToHoldHoldsAtTheOutPointOfThePassThatPlays() throws {
        let (engine, sources) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn)")
        let source = try XCTUnwrap(sources.opened.last)
        engine.tick(count: 149)
        XCTAssertEqual(land(engine, "channel 1 end hold"), w + 150)
        XCTAssertFalse(source.loops)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 2500, accuracy: 0.01, "read on in the second pass")
        XCTAssertEqual(position(engine), 500)
        engine.tick(count: 100)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 4000, accuracy: 0.01, "held at the second pass's out-point")
        XCTAssertEqual(position(engine), 2000)
        engine.tick(count: 60)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 4000, accuracy: 0.01)
        XCTAssertNil(endClear(engine))
        XCTAssertEqual(engine.state.channels[1]?.content.media?.ref, E.dawn, "held, not cleared")
    }

    /// Hold to Loop before the out-point goes on into the next pass on the same reader.
    func test_holdToLoopBeforeTheEndGoesOnIntoTheNextPass() throws {
        let (engine, sources) = try makeEngine()
        land(engine, "channel 1 write media \(E.dawn) end hold")
        let source = try XCTUnwrap(sources.opened.last)
        XCTAssertFalse(source.loops, "a write that holds opens a reader that doesn't loop")
        engine.tick(count: 59)
        land(engine, "channel 1 end loop")
        XCTAssertTrue(source.loops)
        let opened = sources.opened.count
        engine.tick(count: 90)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 2500, accuracy: 0.01)
        XCTAssertEqual(position(engine), 500)
        XCTAssertEqual(sources.opened.count, opened, "the same reader")
    }

    /// "or, once held at the out-point, plays again from the in-point": a seek there.
    func test_holdToLoopOnceHeldPlaysAgainFromTheInPoint() throws {
        let (engine, sources) = try makeEngine()
        land(engine, "channel 1 write media \(E.dawn) end hold")
        let held = try XCTUnwrap(sources.opened.last)
        engine.tick(count: 180)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 2000, accuracy: 0.01)
        land(engine, "channel 1 end loop")
        let again = try XCTUnwrap(sources.opened.last)
        XCTAssertFalse(again === held, "a new reader")
        XCTAssertEqual(again.request.startMs, 0)
        XCTAssertTrue(again.loops)
        engine.tick(count: 30)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 500, accuracy: tickMs + 0.01, "playing again from the start")
        XCTAssertTrue(held.released)
        engine.tick(count: 120)
        XCTAssertEqual(position(engine), Int(((try XCTUnwrap(drawnMs(engine))) - 2000).rounded()), "and looping")
    }

    /// "A write whose end action isn't Loop opens no looping reader": `end hold` in one group with the write is in force
    /// when the reader opens; the clip holds at its out-point.
    func test_anEndInTheWritesGroupOpensNoLoopingReader() throws {
        let (engine, sources) = try makeEngine()
        XCTAssertNil(engine.send(group: ["channel 1 write media \(E.dawn)", "channel 1 end hold"]))
        engine.tick()
        let source = try XCTUnwrap(sources.opened.last)
        XCTAssertFalse(source.request.loop)
        XCTAssertFalse(source.loops)
        engine.tick(count: 200)
        XCTAssertEqual(try XCTUnwrap(drawnMs(engine)), 2000, accuracy: 0.01, "held at the out-point")
        XCTAssertEqual(position(engine), 2000)
        land(engine, "channel 1 write media \(E.dawn)")
        XCTAssertTrue(try XCTUnwrap(sources.opened.last).request.loop, "the pool's default loops")
    }

    // MARK: - Around the clear

    /// Spec 3 §8 — the lock holds back a cue's clear, not the engine's.
    func test_theLockLetsTheEnginesClearThrough() throws {
        let (engine, _) = try makeEngine()
        let w = land(engine, "channel 1 write media \(E.dawn) end clear transition 2", "channel 1 lock")
        XCTAssertEqual(engine.state.channels[1]?.lock, true)
        let (frame, executed) = try XCTUnwrap(tickUntilEndClear(engine))
        XCTAssertEqual(frame, w + 90)
        XCTAssertEqual(executed.result, .ok)
        XCTAssertEqual(engine.state.channels[1]?.content, .empty)
    }

    /// A write during the clear's transition takes the channel as any write does, and nothing clears it after.
    func test_aWriteDuringTheClearTakesTheChannel() throws {
        let (engine, _) = try makeEngine()
        land(engine, "channel 1 write media \(E.dawn) end clear transition 2")
        _ = try XCTUnwrap(tickUntilEndClear(engine))
        engine.tick(count: 10)
        land(engine, "channel 1 write media \(E.cross)")
        engine.tick(count: 200)
        XCTAssertEqual(engine.state.channels[1]?.content.media?.ref, E.cross)
        XCTAssertNil(tickUntilEndClear(engine, limit: 120), "one clear, the clip's")
    }

    // MARK: - The channels topic's start

    /// Spec 10 §3 as corrected 2026-12-08 — `endStartMs`, where the clear starts or would start: a looping clip's at the
    /// channel's cut, the out-point; its own settings move it; a still has none.
    func test_theTimingsSayWhereTheClearStarts() throws {
        let (engine, _) = try makeEngine()
        land(engine, "channel 1 write media \(E.dawn)")
        XCTAssertEqual(engine.control.mediaTimings(at: engine.frame)[1]?.endStartMs, 2000, "would start, were Clear its end action")
        land(engine, "channel 1 end clear transition 2")
        XCTAssertEqual(engine.control.mediaTimings(at: engine.frame)[1]?.endStartMs, 1500)
        land(engine, "channel 1 end clear transition 2 offset 0.25")
        XCTAssertEqual(engine.control.mediaTimings(at: engine.frame)[1]?.endStartMs, 1750)
        land(engine, "channel 1 audiotransition 3")
        XCTAssertEqual(engine.control.mediaTimings(at: engine.frame)[1]?.endStartMs, 1750, "dawn has no sound")
        land(engine, "channel 1 write media \(Self.dawnSound) end clear transition 2")
        XCTAssertEqual(engine.control.mediaTimings(at: engine.frame)[1]?.endStartMs, 1300, "the J cut's earlier start included")
        land(engine, "channel 1 write media \(E.cross)")
        XCTAssertNil(engine.control.mediaTimings(at: engine.frame)[1], "a still has no timing")
    }
}

/// Spec 10 §3 as corrected 2026-12-08 (Area 27) — the `channels` topic's media content carries "its clear's settings:
/// `endTransition` (`{ref, ms}`, or null for the channel's transition), `endOffsetMs` (or null for the transition's
/// length) and `endStartMs` ... null where the media has no length".
final class EndActionTopicTests: XCTestCase {
    func test_theChannelsTopicCarriesTheClearsSettingsAndItsStart() throws {
        let api = try ApiFixture()
        let client = api.local()
        client.send("subscribe", ["topics": .array([.string("channels")])])
        api.tick()
        _ = client.next()

        func event(_ text: String) throws -> [String: JSONValue] {
            try api.engine.send(text, source: .ui).map { throw $0 }
            api.tick()
            let events = client.next().events("channels").filter { $0["channel"] == .number(1) }
            XCTAssertEqual(events.count, 1, text)
            return try XCTUnwrap(events.last?["content"]?.objectValue, text)
        }

        var content = try event("channel 1 write media \(EngineFixtures.dawn)")
        XCTAssertEqual(content["endBehavior"], .string("loop"))
        XCTAssertEqual(content["endTransition"], .null)
        XCTAssertEqual(content["endOffsetMs"], .null)
        XCTAssertEqual(content["endStartMs"], .number(2000))

        content = try event("channel 1 end clear transition 2 offset 0.25")
        XCTAssertEqual(content["endBehavior"], .string("clear"))
        XCTAssertEqual(content["endTransition"], .object(["ref": .number(2), "ms": .null]))
        XCTAssertEqual(content["endOffsetMs"], .number(250))
        XCTAssertEqual(content["endStartMs"], .number(1750))

        content = try event("channel 1 end clear transition 2 0.75")
        XCTAssertEqual(content["endTransition"], .object(["ref": .number(2), "ms": .number(750)]))
        XCTAssertEqual(content["endOffsetMs"], .null, "`end clear` sets the settings whole")
        XCTAssertEqual(content["endStartMs"], .number(1250))

        content = try event("channel 1 end hold")
        XCTAssertEqual(content["endBehavior"], .string("hold"))
        XCTAssertEqual(content["endTransition"], .object(["ref": .number(2), "ms": .number(750)]), "kept for a Clear again")
        XCTAssertEqual(content["endStartMs"], .number(1250), "where it would start")

        content = try event("channel 1 write media \(EngineFixtures.cross)")
        XCTAssertEqual(content["endStartMs"], .null, "a still has no length")
    }
}
