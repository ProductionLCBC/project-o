import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §6 as corrected 2026-11-30, Seeking — "A `seek` ... opens a new reader at the position ... beside the
/// instance that plays ...; the channel keeps what it showed, the instance held at its media time or a stopped one's
/// poster, until the new reader's first frame, then cuts to it, its media clock anchored at the position". Loops —
/// "the media time it is read at keeps rising ...; only the position the app and OSC are told wraps". And `play`
/// after `stop` "is a seek to the in-point".
///
/// The control side over the fakes: `dawn` is 2000 ms and loops by its pool default; a new fake source is ready
/// after `readyAfterTicks` ticks, as a real decoder is a few ticks after it opens.
final class SeekEngineTests: XCTestCase {
    typealias E = EngineFixtures
    let tickMs = 1000.0 / 60

    func makeEngine() throws -> (HeadlessEngine, FakeSourceFactory) {
        let engine = try HeadlessEngine(library: E.library(), machine: E.spikeMachine(), media: E.media)
        return (engine, try XCTUnwrap(engine.fakeSources))
    }

    /// What channel 1's pass draws: the instance and its media time, or nil for a texture (a poster) or nothing.
    func drawn(_ engine: HeadlessEngine) -> (handle: InstanceHandle, ms: Double)? {
        guard case .instance(let handle, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source else { return nil }
        return (handle, ms)
    }

    func drawsPoster(_ engine: HeadlessEngine) -> Bool {
        guard case .texture(let t)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source else { return false }
        return t == engine.posterHandle(for: E.dawn)
    }

    func position(_ engine: HeadlessEngine) -> Int? {
        engine.control.mediaTimings(at: engine.frame)[1]?.positionMs
    }

    /// dawn live on channel 1 and 30 ticks in, its first source ready at once.
    func playing(_ engine: HeadlessEngine) throws -> (InstanceHandle, FakeSource) {
        XCTAssertNil(engine.send("channel 1 write media \(E.dawn)"))
        engine.tick()
        engine.tick(count: 30)
        let first = try XCTUnwrap(drawn(engine), "dawn is live")
        let source = try XCTUnwrap(engine.fakeSources?.opened.last)
        return (first.handle, source)
    }

    func test_aSeekOpensAReaderAtThePositionAndHoldsThePictureUntilItsFirstFrame() throws {
        let (engine, sources) = try makeEngine()
        let (old, oldSource) = try playing(engine)
        let before = try XCTUnwrap(drawn(engine)).ms
        sources.readyAfterTicks = 3

        XCTAssertNil(engine.send("channel 1 seek 1.25"))
        engine.tick()
        let seekSource = try XCTUnwrap(sources.opened.last)
        XCTAssertFalse(seekSource === oldSource, "a new reader")
        XCTAssertEqual(seekSource.request.startMs, 1250, "opened at the position, past the in-point")
        XCTAssertEqual(seekSource.request.inMs, 0, "a loop still returns to the in-point")
        XCTAssertEqual(position(engine), 1250, "the channels topic reports the position sought from the tick it lands")
        // While the reader pre-rolls the channel holds what it showed: the old instance, still, at its media time.
        for _ in 0..<2 {
            let held = try XCTUnwrap(drawn(engine))
            XCTAssertEqual(held.handle, old)
            XCTAssertEqual(held.ms, before + tickMs, accuracy: 0.01, "held at the media time of the tick the seek landed")
            engine.tick()
        }
        engine.tick(count: 2)
        let after = try XCTUnwrap(drawn(engine))
        XCTAssertNotEqual(after.handle, old, "cut to the new reader at its first frame")
        XCTAssertTrue(oldSource.released, "the old reader released")
        engine.tick(count: 6)
        let later = try XCTUnwrap(drawn(engine))
        XCTAssertEqual(later.ms, after.ms + 6 * tickMs, accuracy: 0.01, "and plays on from there")
        XCTAssertEqual(after.ms, 1250, accuracy: tickMs + 0.01, "from the position sought")
    }

    func test_aPausedInstanceStaysPausedAtThePosition() throws {
        let (engine, sources) = try makeEngine()
        _ = try playing(engine)
        XCTAssertNil(engine.send("channel 1 pause"))
        engine.tick()
        sources.readyAfterTicks = 2
        XCTAssertNil(engine.send("channel 1 seek 0.5"))
        engine.tick(count: 5)
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, 500, accuracy: 0.01)
        engine.tick(count: 10)
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, 500, accuracy: 0.01, "still paused")
        XCTAssertEqual(engine.state.channels[1]?.content.media?.transport, .paused)
        XCTAssertEqual(position(engine), 500)
    }

    func test_aStoppedInstanceShowsItsPosterUntilTheFrameSoughtThenPausesThere() throws {
        let (engine, sources) = try makeEngine()
        _ = try playing(engine)
        XCTAssertNil(engine.send("channel 1 stop"))
        engine.tick()
        XCTAssertTrue(drawsPoster(engine))
        sources.readyAfterTicks = 3
        XCTAssertNil(engine.send("channel 1 seek 1.2"))
        engine.tick()
        XCTAssertTrue(drawsPoster(engine), "the poster holds while the reader pre-rolls")
        engine.tick(count: 4)
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, 1200, accuracy: 0.01)
        XCTAssertEqual(engine.state.channels[1]?.content.media?.transport, .paused)
        engine.tick(count: 5)
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, 1200, accuracy: 0.01, "paused there")
    }

    func test_aPositionPastTheEndIsHeldInsideTheMedia() throws {
        let (engine, sources) = try makeEngine()
        _ = try playing(engine)
        XCTAssertNil(engine.send("channel 1 seek 10:00"))
        engine.tick()
        XCTAssertEqual(try XCTUnwrap(sources.opened.last).request.startMs, 1999, "a millisecond short of the out-point")
    }

    func test_aSecondSeekDuringTheWaitReplacesTheFirst() throws {
        let (engine, sources) = try makeEngine()
        _ = try playing(engine)
        sources.readyAfterTicks = 3
        XCTAssertNil(engine.send("channel 1 seek 0.5"))
        engine.tick()
        let first = try XCTUnwrap(sources.opened.last)
        XCTAssertNil(engine.send("channel 1 seek 1.5"))
        engine.tick()
        XCTAssertTrue(first.released, "the first seek's reader released")
        engine.tick(count: 4)
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, 1500, accuracy: tickMs + 0.01)
    }

    func test_aWriteDuringTheWaitDropsTheSeek() throws {
        let (engine, sources) = try makeEngine()
        _ = try playing(engine)
        sources.readyAfterTicks = 3
        XCTAssertNil(engine.send("channel 1 seek 0.5"))
        engine.tick()
        let pending = try XCTUnwrap(sources.opened.last)
        XCTAssertNil(engine.send("channel 1 write media \(E.cross)"))
        engine.tick(count: 6)
        XCTAssertTrue(pending.released, "the waiting reader goes with the instance")
    }

    /// Spec 4 §6 as corrected 2026-11-30 — "`play` after `stop` is a seek to the in-point: the reader starts there
    /// again". Before, the clock went back to the in-point and the reader stayed where it stopped, so the picture held
    /// the frame it stopped on until the clock caught up.
    func test_playAfterStopStartsTheReaderAgainAtTheInPoint() throws {
        let (engine, sources) = try makeEngine()
        let (_, oldSource) = try playing(engine)
        XCTAssertNil(engine.send("channel 1 stop"))
        engine.tick()
        sources.readyAfterTicks = 3
        XCTAssertNil(engine.send("channel 1 play"))
        engine.tick()
        let restarted = try XCTUnwrap(sources.opened.last)
        XCTAssertFalse(restarted === oldSource, "a new reader")
        XCTAssertEqual(restarted.request.startMs, 0)
        XCTAssertTrue(drawsPoster(engine), "the poster until its first frame")
        engine.tick(count: 4)
        let first = try XCTUnwrap(drawn(engine))
        XCTAssertEqual(first.ms, 0, accuracy: tickMs + 0.01)
        engine.tick(count: 6)
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, first.ms + 6 * tickMs, accuracy: 0.01, "playing")
    }

    /// Spec 4 §6 as corrected 2026-11-30, Loops — the source is read at a time that keeps rising past the out-point;
    /// the position the app is told wraps.
    func test_aLoopsSourceIsReadAtATimeThatKeepsRisingAndItsPositionWraps() throws {
        let (engine, _) = try makeEngine()
        XCTAssertNil(engine.send("channel 1 write media \(E.dawn)"))
        engine.tick()
        engine.tick(count: 150)   // 2500 ms into a 2000 ms loop
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, 2500, accuracy: 0.01)
        XCTAssertEqual(position(engine), 500)
    }

    /// A seek in a loop's second pass: the reader starts at the position, and the time it is read at starts there.
    func test_aSeekInALoopStartsAtThePositionInItsPass() throws {
        let (engine, sources) = try makeEngine()
        XCTAssertNil(engine.send("channel 1 write media \(E.dawn)"))
        engine.tick()
        engine.tick(count: 150)
        XCTAssertNil(engine.send("channel 1 seek 0.25"))
        engine.tick(count: 2)
        XCTAssertEqual(try XCTUnwrap(sources.opened.last).request.startMs, 250)
        let after = try XCTUnwrap(drawn(engine)).ms
        XCTAssertEqual(after, 250, accuracy: tickMs + 0.01)
        engine.tick(count: 120)   // past the out-point again
        XCTAssertEqual(try XCTUnwrap(drawn(engine)).ms, after + 120 * tickMs, accuracy: 0.01)
        XCTAssertEqual(position(engine), Int((after + 120 * tickMs - 2000).rounded()))
    }

    func test_aSeekOnTextOrAnEmptyChannelDoesNothing() throws {
        let (engine, sources) = try makeEngine()
        XCTAssertNil(engine.send("channel 2 write text \"There is no shadow\""))
        engine.tick()
        let opened = sources.opened.count
        XCTAssertNil(engine.send("channel 2 seek 0:10"))
        XCTAssertNil(engine.send("channel 3 seek 0:10"))
        engine.tick(count: 3)
        XCTAssertEqual(sources.opened.count, opened, "no reader opened")
    }
}

/// The same over Metal with the real decoder and the synthetic clips, whose every frame carries its index: what the
/// channel's texture shows.
final class SeekDecoderEngineTests: XCTestCase {
    func engine(with clip: FixtureMedia.Clip, durationMs: Int, fps: Int) throws -> (HeadlessEngine, MetalBackend, String) {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.url(for: clip)
        var library = try EngineFixtures.library()
        let id = "sha256:" + String(repeating: durationMs == 1000 ? "5eec1001" : "5eec2002", count: 8)
        library.mediaIndex.add(MediaEntry(id: id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: durationMs, fps: FrameRate(num: fps),
                                          width: 320, height: 180, hasAudio: false, codec: "avc1"))
        let engine = try HeadlessEngine(library: library, machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
        return (engine, metal, id)
    }

    /// The frame index channel 1's texture shows now.
    func shown(_ engine: HeadlessEngine, _ metal: MetalBackend) -> Int? {
        metal.readback(engine.control.channelTextures[1] ?? .none).flatMap { FixtureMedia.frameIndex(in: $0) }
    }

    /// Tick, giving the decoder time between ticks, until `condition` holds.
    @discardableResult
    func tick(_ engine: HeadlessEngine, until condition: () -> Bool, ticks: Int = 300) -> Bool {
        for _ in 0..<ticks {
            engine.tick()
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return false
    }

    /// Tick `count` times, each after the decoder has had time for it.
    func play(_ engine: HeadlessEngine, ticks count: Int) {
        for _ in 0..<count {
            Thread.sleep(forTimeInterval: 0.004)
            engine.tick()
        }
    }

    func isLive(_ engine: HeadlessEngine) -> Bool {
        if case .instance? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source { return true }
        return false
    }

    /// Spec 4 §6 as corrected 2026-11-30, Loops — a one-second loop, a second and a half in, shows frame 15 of its
    /// second pass. The queue had been read at the wrapped time and held frame 29, the first pass's last, for good.
    func test_aLoopingVideoPlaysOnPastItsOutPoint() throws {
        let (engine, metal, id) = try engine(with: ClipFixtures.h264Loop, durationMs: 1000, fps: 30)
        XCTAssertNil(engine.send("channel 1 write media \(id) loop"))
        XCTAssertTrue(tick(engine, until: { isLive(engine) }), "the clip is live")
        play(engine, ticks: 90)
        let index = try XCTUnwrap(shown(engine, metal))
        XCTAssertEqual(Double(index), 15, accuracy: 2, "frame 15 of the second pass, a second and a half in; frame \(index) shows")
    }

    /// Spec 4 §6 as corrected 2026-11-30, Seeking — "the frame sought shows": a paused two-second clip sought to 1.5 s
    /// shows frame 45.
    func test_aSeekShowsTheFrameAtThePosition() throws {
        let (engine, metal, id) = try engine(with: ClipFixtures.h264, durationMs: 2000, fps: 30)
        XCTAssertNil(engine.send("channel 1 write media \(id)"))
        XCTAssertTrue(tick(engine, until: { isLive(engine) }))
        XCTAssertNil(engine.send("channel 1 pause"))
        engine.tick()
        XCTAssertNil(engine.send("channel 1 seek 0:01.51"))
        XCTAssertTrue(tick(engine, until: { shown(engine, metal) == 45 }), "frame 45 (1.5 s) shows; frame \(shown(engine, metal) ?? -1) does")
        play(engine, ticks: 10)
        XCTAssertEqual(shown(engine, metal), 45, "and stays, paused")
        XCTAssertNil(engine.send("channel 1 play"))
        play(engine, ticks: 12)
        XCTAssertEqual(Double(shown(engine, metal) ?? 0), 51, accuracy: 2, "then plays on from there")
    }

    /// Spec 4 §6 as corrected 2026-11-30 — `play` after `stop` starts the picture again at the in-point. Before, it
    /// stayed on the frame it stopped on until the clock caught up.
    func test_playAfterStopShowsTheClipFromItsStartAgain() throws {
        let (engine, metal, id) = try engine(with: ClipFixtures.h264, durationMs: 2000, fps: 30)
        XCTAssertNil(engine.send("channel 1 write media \(id)"))
        XCTAssertTrue(tick(engine, until: { isLive(engine) }))
        play(engine, ticks: 60)
        XCTAssertGreaterThan(shown(engine, metal) ?? 0, 20, "a second in")
        XCTAssertNil(engine.send("channel 1 stop"))
        play(engine, ticks: 3)
        XCTAssertNil(engine.send("channel 1 play"))
        XCTAssertTrue(tick(engine, until: { (shown(engine, metal) ?? 99) < 5 }), "back at the start; frame \(shown(engine, metal) ?? -1) shows")
        play(engine, ticks: 12)
        XCTAssertEqual(Double(shown(engine, metal) ?? 0), 7, accuracy: 3, "and playing")
    }
}
