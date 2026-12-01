import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §11 as corrected 2026-11-30 — "The video pass reads that clock at the time of the frame it draws, not at
/// whatever moment the plan is built", and "An instance whose sound can't be read plays on silent, on a media clock
/// derived from the tick". Adam's baptism clip (ProRes 4444 with sound, 2026-11-30): its frames held one tick and
/// three by turns near each frame boundary, and its sound never opened. Over Metal with the software audio device,
/// whose host time moves as the test pulls audio from it, as a real device's moves while the engine builds.
final class AVClockEngineTests: XCTestCase {
    let tickMs = 1000.0 / 60

    func engine(clip: FixtureMedia.Clip, id: String, hasAudio: Bool) throws -> (HeadlessEngine, String) {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.url(for: clip)
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: Int(clip.seconds * 1000),
                                          fps: FrameRate(num: clip.fps), width: 320, height: 180, hasAudio: hasAudio, codec: "avc1"))
        let engine = try HeadlessEngine(library: library, machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
        return (engine, id)
    }

    func mediaTime(_ engine: HeadlessEngine) -> Double? {
        guard case .instance(_, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source else { return nil }
        return ms
    }

    func tickUntilLive(_ engine: HeadlessEngine) -> Bool {
        for _ in 0..<300 {
            engine.tick()
            if mediaTime(engine) != nil { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return false
    }

    /// The device's clock moves by an uneven amount between builds, as the moment of a real build wanders by a few
    /// milliseconds from tick to tick; the frames' media times still step one tick each.
    func test_aClipWithSoundStepsItsMediaTimeOneTickPerFrameWhateverTheBuildsTiming() throws {
        let (engine, id) = try engine(clip: ClipFixtures.clapper, id: "sha256:" + String(repeating: "c1a99e72", count: 8), hasAudio: true)
        XCTAssertNil(engine.send("channel 1 write media \(id)"))
        XCTAssertTrue(tickUntilLive(engine), "the clip is live")
        let ring = try XCTUnwrap(engine.control.model.channels[1]?.live.media?.audioDecoder?.ring)
        XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= AudioGraph.prerollFrames })
        // About a tick of sound before each build (800 frames at 48 kHz), off by up to ±6 ms, never more than 6 ms
        // ahead or behind in all: the build's own moment wandering.
        let pulls = [500, 1100, 600, 1000, 700, 900, 800, 1050, 550, 800]
        var times: [Double] = []
        for round in 0..<60 {
            let frames = pulls[round % pulls.count]
            XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= frames || ring.isEnded })
            _ = engine.pullAudio(frames: frames)
            engine.tick()
            if let ms = mediaTime(engine) { times.append(ms) }
        }
        let steps = zip(times.dropFirst(), times).map { $0 - $1 }
        let uneven = steps.filter { abs($0 - tickMs) > 0.01 }
        XCTAssertEqual(uneven, [], "each frame's media time one tick after the last; the build's moment leaks in: \(steps.map { Int($0.rounded()) })")
    }

    /// Spec 4 §12 as corrected 2026-11-30, "A file's sound can't be read": the picture plays on, silent, on the tick's
    /// media clock; the channel reports `soundFailed`; the log says so in words, once. Here the index says the clip has
    /// sound and its file has none, so its sound can't be read. Before, the instance rode a sound clock with nothing
    /// behind it: here, with no audio pulled, its picture never moved.
    func test_aClipWhoseSoundCantBeReadPlaysOnTheTickClockAndSaysSo() throws {
        let (engine, id) = try engine(clip: ClipFixtures.h264, id: "sha256:" + String(repeating: "c1a99e73", count: 8), hasAudio: true)
        // Spec 10 §3 — a client of the `channels` and `engine` topics from the start: channels change, the engine stands.
        let client = ApiTestClient(hub: engine.engine.api, origin: .local)
        client.send("subscribe", ["topics": .array([.string("channels"), .string("engine")])])
        engine.tick()
        XCTAssertNil(engine.send("channel 1 write media \(id)"))
        XCTAssertTrue(tickUntilLive(engine))
        XCTAssertTrue(waitUntil(5) { engine.control.model.channels[1]?.live.media?.audioDecoder?.isFailed ?? true }, "its sound can't be read")
        engine.tick(count: 2)
        let start = try XCTUnwrap(mediaTime(engine))
        engine.tick(count: 30)
        let later = try XCTUnwrap(mediaTime(engine))
        XCTAssertEqual(later - start, 30 * tickMs, accuracy: 0.01, "the picture plays on, on the tick")
        let media = try XCTUnwrap(engine.control.model.channels[1]?.live.media)
        XCTAssertNil(media.audio, "the sound is off the graph")
        XCTAssertTrue(media.soundFailed)
        XCTAssertEqual(engine.control.mediaTimings(at: engine.frame)[1]?.soundFailed, true, "the channels topic says so")
        let lines = engine.log.recent.filter { $0.level == .error && $0.message.contains("channel 1") && $0.message.contains("plays silent") }
        XCTAssertEqual(lines.count, 1, "one line in words: \(engine.log.recent.filter { $0.level == .error }.map(\.message))")

        // Spec 10 §3 — the `channels` topic's `soundFailed`, and the `errors` badge listing the line.
        let messages = client.messages()
        let channel = messages.events("channels").last { $0["channel"] == .number(1) }
        XCTAssertEqual(channel?["content"]?.objectValue?["soundFailed"], .bool(true), "\(String(describing: channel?["content"]))")
        let badge = messages.events("engine").last?["badges"]?.arrayValue?.first { $0.objectValue?["kind"] == .string("errors") }?.objectValue
        let recent = badge?["recent"]?.arrayValue?.compactMap { $0.objectValue?["text"]?.stringValue } ?? []
        XCTAssertTrue(recent.contains { $0.contains("plays silent") }, "the errors badge lists it: \(recent)")
    }

    /// Spec 4 §11 as corrected 2026-11-30 — "read again ... after a seek or a pause": a paused clip's media time stands,
    /// and when it plays again it goes on from there. Before, the first frames after `play` read ahead by the length of
    /// the pause, until the device's next buffer.
    func test_aClipWithSoundGoesOnFromWhereItPausedWhenItPlaysAgain() throws {
        let (engine, id) = try engine(clip: ClipFixtures.clapper, id: "sha256:" + String(repeating: "c1a99e74", count: 8), hasAudio: true)
        XCTAssertNil(engine.send("channel 1 write media \(id)"))
        XCTAssertTrue(tickUntilLive(engine), "the clip is live")
        let ring = try XCTUnwrap(engine.control.model.channels[1]?.live.media?.audioDecoder?.ring)
        XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= AudioGraph.prerollFrames })
        func round() {
            XCTAssertTrue(waitUntil(5) { ring.framesAvailable >= 800 || ring.isEnded })
            _ = engine.pullAudio(frames: 800)
            engine.tick()
        }
        for _ in 0..<10 { round() }
        XCTAssertNil(engine.send("channel 1 pause"))
        for _ in 0..<3 { round() }
        let paused = try XCTUnwrap(mediaTime(engine))
        // Half a second paused: the device goes on taking buffers, of silence for this instance.
        for _ in 0..<30 {
            _ = engine.pullAudio(frames: 800)
            engine.tick()
        }
        XCTAssertEqual(try XCTUnwrap(mediaTime(engine)), paused, accuracy: 0.01, "held while paused")
        XCTAssertNil(engine.send("channel 1 play"))
        engine.tick()
        let resumed = try XCTUnwrap(mediaTime(engine))
        XCTAssertLessThanOrEqual(resumed - paused, 2 * tickMs + 0.01, "goes on from where it paused, not half a second on")
        round()
        let next = try XCTUnwrap(mediaTime(engine))
        XCTAssertLessThanOrEqual(next - paused, 3 * tickMs + 0.01)
        XCTAssertGreaterThan(next, paused, "and plays")
    }
}
