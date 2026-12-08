import Foundation
import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §6 as corrected 2026-12-08 (Area 27), Loops — "The readers, picture and sound, read whether to loop at each
/// pass's switch, so `channel N end` takes effect in the pass that plays: Loop to Hold or Clear ends at the current
/// pass's out-point, picture and sound together ...; Hold to Loop goes on into the next pass, or, once held at the
/// out-point, plays again from the in-point." The sound decoder on its own, reading the clapper clip's first second as
/// a one-second loop and read from as fast as the test likes: 48,000 frames a pass.
final class EndActionAudioDecoderTests: XCTestCase {
    let pass = 48_000

    func decoder(loop: Bool) throws -> AudioFileDecoder {
        let clip = try ClipFixtures.url(for: ClipFixtures.clapper)
        let decoder = AudioFileDecoder(url: clip, inMs: 0, outMs: 1000, loop: loop)
        decoder.start()
        return decoder
    }

    /// Reads up to `count` frames, waiting for the decoder as it goes; stops early only when the sound has ended.
    func read(_ ring: AudioRing, upTo count: Int) -> (read: Int, ended: Bool) {
        var scratch = [Float](repeating: 0, count: 2)
        var read = 0
        let deadline = Date().addingTimeInterval(10)
        while read < count, Date() < deadline {
            if scratch.withUnsafeMutableBufferPointer({ ring.readFrame(into: $0.baseAddress!) }) {
                read += 1
            } else if ring.isEnded {
                return (read, true)
            } else {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        return (read, false)
    }

    /// Loop to Hold during a pass: that pass plays to its out-point, and the sound ends there.
    func test_loopToHoldEndsTheSoundAtThePassesEnd() throws {
        let decoder = try decoder(loop: true)
        defer { decoder.stop() }
        let ring = decoder.ring
        XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= AudioGraph.prerollFrames })
        decoder.setLoop(false)
        let heard = read(ring, upTo: pass * 3)
        XCTAssertTrue(heard.ended, "the sound ended")
        XCTAssertEqual(Double(heard.read), Double(pass), accuracy: 1100, "one pass")
    }

    /// Loop to Hold once the decoder has read into the next pass, its out-point not yet heard: the sound still ends at
    /// the out-point, on the frame; what was read ahead isn't heard.
    func test_loopToHoldAfterReadingAheadEndsAtTheOutPointHeard() throws {
        let decoder = try decoder(loop: true)
        defer { decoder.stop() }
        let ring = decoder.ring
        XCTAssertEqual(read(ring, upTo: pass - 6_000).read, pass - 6_000, "the device 875 ms into the first pass")
        XCTAssertTrue(waitUntil(5) { ring.framesWritten > Int64(pass + 2_000) }, "the decoder is into the second pass")
        decoder.setLoop(false)
        Thread.sleep(forTimeInterval: 0.05)
        let rest = read(ring, upTo: pass)
        XCTAssertTrue(rest.ended)
        let total = pass - 6_000 + rest.read
        XCTAssertEqual(Double(total), Double(pass), accuracy: 1100, "ended at the first pass's out-point")
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(ring.framesAvailable, 0, "and stays ended")
    }

    /// Hold back to Loop before that end is heard: the next pass, already read, plays on without a gap.
    func test_loopAgainBeforeTheEndIsHeardPlaysOn() throws {
        let decoder = try decoder(loop: true)
        defer { decoder.stop() }
        let ring = decoder.ring
        _ = read(ring, upTo: pass - 6_000)
        XCTAssertTrue(waitUntil(5) { ring.framesWritten > Int64(pass + 2_000) })
        decoder.setLoop(false)
        Thread.sleep(forTimeInterval: 0.05)
        decoder.setLoop(true)
        Thread.sleep(forTimeInterval: 0.05)
        let on = read(ring, upTo: pass + 6_000)
        XCTAssertFalse(on.ended, "never ended")
        XCTAssertEqual(on.read, pass + 6_000, "through the out-point and on through the next pass")
    }

    /// Hold to Loop after the sound's reader reached its end: samples come again, from the in-point.
    func test_holdToLoopAfterTheEndReadsTheNextPass() throws {
        let decoder = try decoder(loop: false)
        defer { decoder.stop() }
        let ring = decoder.ring
        let first = read(ring, upTo: pass * 2)
        XCTAssertTrue(first.ended)
        XCTAssertEqual(Double(first.read), Double(pass), accuracy: 1100)
        decoder.setLoop(true)
        XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= 4_800 }, "a next pass")
        XCTAssertFalse(ring.isEnded)
    }
}

/// The same for the picture, over Metal with the real decoder and the one-second synthetic clip, whose every frame
/// carries its index (0 to 29): what channel 1's texture shows.
final class EndActionPictureEngineTests: XCTestCase {
    static let id = "sha256:" + String(repeating: "e2d1a001", count: 8)

    func engine() throws -> (HeadlessEngine, MetalBackend) {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.url(for: ClipFixtures.h264Loop)
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: Self.id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: 1000,
                                          fps: FrameRate(num: 30), width: 320, height: 180, hasAudio: false, codec: "avc1"))
        let engine = try HeadlessEngine(library: library, machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
        return (engine, metal)
    }

    func shown(_ engine: HeadlessEngine, _ metal: MetalBackend) -> Int? {
        metal.readback(engine.control.channelTextures[1] ?? .none).flatMap { FixtureMedia.frameIndex(in: $0) }
    }

    @discardableResult
    func tick(_ engine: HeadlessEngine, until condition: () -> Bool, ticks: Int = 300) -> Bool {
        for _ in 0..<ticks {
            engine.tick()
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return false
    }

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

    /// Loop to Hold a few frames before the out-point, when the reader has decoded into the next pass: the next pass's
    /// first frame, already in the queue, never shows; the picture plays to the pass's last frame and holds it.
    func test_loopToHoldJustBeforeTheOutPointHoldsTheLastFrame() throws {
        let (engine, metal) = try engine()
        XCTAssertNil(engine.send("channel 1 write media \(Self.id) loop"))
        XCTAssertTrue(tick(engine, until: { isLive(engine) }))
        play(engine, ticks: 55)
        XCTAssertNil(engine.send("channel 1 end hold"))
        var seen: [Int] = []
        for _ in 0..<25 {
            play(engine, ticks: 1)
            if let index = shown(engine, metal) { seen.append(index) }
        }
        XCTAssertEqual(seen.last, 29, "held on the last frame: \(seen)")
        XCTAssertFalse(seen.drop(while: { $0 < 29 }).contains { $0 < 29 }, "and never past it into the next pass: \(seen)")
    }

    /// Hold to Loop a few frames before the out-point, when the reader has already reached its end: on into the next
    /// pass, without a stop.
    func test_holdToLoopJustBeforeTheOutPointGoesOn() throws {
        let (engine, metal) = try engine()
        XCTAssertNil(engine.send("channel 1 write media \(Self.id) end hold"))
        XCTAssertTrue(tick(engine, until: { isLive(engine) }))
        play(engine, ticks: 55)
        XCTAssertNil(engine.send("channel 1 end loop"))
        play(engine, ticks: 30)
        XCTAssertEqual(Double(shown(engine, metal) ?? 99), 13, accuracy: 3, "early in the second pass")
    }

    /// Spec 4 §6, End of media — a Clear "clears the channel before the out-point, so the picture goes while the media
    /// still plays": under the 500 ms dissolve, started at 500 ms, the outgoing reader shows its frames on up to the last.
    func test_anEarlyClearsOutgoingPlaysItsFramesUpToTheOutPoint() throws {
        let (engine, _) = try engine()
        XCTAssertNil(engine.send("channel 1 write media \(Self.id) end clear transition 2"))
        XCTAssertTrue(tick(engine, until: { isLive(engine) }))
        var shownMs: [Double] = []
        for _ in 0..<80 {
            play(engine, ticks: 1)
            guard case .content(.media(let m))? = engine.control.model.channels[1]?.outgoing,
                  let source = m.source as? VideoFileSource, let ms = source.queue.displayedFrame?.presentationMs else { continue }
            shownMs.append(ms)
        }
        XCTAssertGreaterThan(shownMs.count, 20, "the dissolve's frames: \(shownMs)")
        XCTAssertEqual(try XCTUnwrap(shownMs.first), 500, accuracy: 70, "from the start: \(shownMs)")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(shownMs.last), 933, "on to the last frames: \(shownMs)")
    }

    /// Hold to Loop once held at the out-point plays again from the in-point.
    func test_holdToLoopOnceHeldPlaysAgainFromTheStart() throws {
        let (engine, metal) = try engine()
        XCTAssertNil(engine.send("channel 1 write media \(Self.id) end hold"))
        XCTAssertTrue(tick(engine, until: { isLive(engine) }))
        play(engine, ticks: 66)
        XCTAssertEqual(shown(engine, metal), 29, "held")
        XCTAssertNil(engine.send("channel 1 end loop"))
        XCTAssertTrue(tick(engine, until: { (shown(engine, metal) ?? 99) < 5 }), "back at the start; frame \(shown(engine, metal) ?? -1) shows")
        play(engine, ticks: 12)
        XCTAssertEqual(Double(shown(engine, metal) ?? 0), 7, accuracy: 3, "and playing")
    }
}

/// Spec 4 §6 as corrected 2026-12-08 (Area 27), End of media — "The start is a media time, read on the picture's own
/// clock" (Spec 4 §2: the sound's, when the clip has sound), and "The sound follows the channel's audio transition"
/// (G-125). Over Metal with the software audio device, whose clock moves as the test pulls sound from it, and the
/// clapper clip (3000 ms, with sound) clearing over the 500 ms dissolve two seconds early: the start is 1000 ms on the
/// sound's clock.
final class EndActionSoundEngineTests: XCTestCase {
    static let id = "sha256:" + String(repeating: "c1a99e75", count: 8)

    func engine() throws -> HeadlessEngine {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.url(for: ClipFixtures.clapper)
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: Self.id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: 3000,
                                          fps: FrameRate(num: 30), width: 320, height: 180, hasAudio: true, codec: "avc1"))
        guard let index = library.channels.firstIndex(where: { $0.number == 1 }) else { throw XCTSkip("channel 1") }
        library.channels[index].audioOutputs = [1]
        var machine = try EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270))
        machine.audioOutputs = [AudioOutput(number: 1, label: "A", device: .uid("A"), channels: [0, 1])]
        return try HeadlessEngine(library: library, machine: machine, media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
    }

    func incomingMs(_ engine: HeadlessEngine) -> Double? {
        guard case .instance(_, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source else { return nil }
        return ms
    }

    func outgoingMs(_ engine: HeadlessEngine) -> Double? {
        guard case .instance(_, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.outgoing?.source else { return nil }
        return ms
    }

    func endCleared(_ engine: HeadlessEngine) -> Bool {
        engine.lastExecuted.contains { $0.source.kind == .engine && $0.command == .channelClear(channel: .number(1), transition: TransitionSetting(ref: 2)) }
    }

    func test_theStartIsReadOnTheSoundsClockAndTheSoundFollowsTheAudioTransition() throws {
        let engine = try engine()
        XCTAssertNil(engine.send("channel 1 audiotransition 2"))
        engine.tick()
        XCTAssertNil(engine.send("channel 1 write media \(Self.id) end clear transition 2 offset 2.0"))
        var live = false
        for _ in 0..<400 where !live {
            engine.tick()
            live = engine.control.model.channels[1]?.live.media?.ready == true
            if !live { Thread.sleep(forTimeInterval: 0.01) }
        }
        XCTAssertTrue(live, "the clip is live")
        let ring = try XCTUnwrap(engine.control.model.channels[1]?.live.media?.audioDecoder?.ring)
        XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= AudioGraph.prerollFrames })

        // A second and a quarter of ticks with no sound pulled: the sound's clock stands, so the start never comes,
        // though the tick's clock would have passed it.
        engine.tick(count: 75)
        XCTAssertFalse(endCleared(engine))
        XCTAssertNotNil(engine.control.model.channels[1]?.live.media, "still live")

        // A tick's sound before each build: the clear comes on the frame whose media time first reaches 1000 ms.
        var before: Double?
        var cleared: Int64?
        for _ in 0..<120 {
            XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= 800 || ring.isEnded })
            before = incomingMs(engine) ?? before
            _ = engine.pullAudio(frames: 800)
            engine.tick()
            if endCleared(engine) {
                cleared = engine.frame
                break
            }
        }
        let frame = try XCTUnwrap(cleared, "the clear came")
        XCTAssertLessThan(try XCTUnwrap(before), 1000, "not before the start")
        XCTAssertEqual(try XCTUnwrap(outgoingMs(engine)), 1000, accuracy: 1000.0 / 60 + 1, "on the frame that reached it")
        let channel = try XCTUnwrap(engine.control.model.channels[1])
        XCTAssertEqual(channel.outgoingSoundUntil, frame + engine.control.pacing.frames(forMs: 500),
                       "its sound fades over the channel's 500 ms audio transition, from the start")
    }
}
