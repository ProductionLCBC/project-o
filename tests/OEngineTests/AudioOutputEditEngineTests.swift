import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 5 §2 — "An edit to an output, an audio output or a stack the engine
/// is using takes effect between ticks"; Spec 10 §11, the Audio outputs page.
/// On the software devices: a device whose outputs change gets a new graph,
/// and a sound playing on it moves there at its media time, never from its
/// in-point (the plan's reading); a device whose outputs didn't change keeps
/// its graph and its sound.
final class AudioOutputEditEngineTests: XCTestCase {
    static let clip = "sha256:" + String(repeating: "c1a99e73", count: 8)

    func engine() throws -> HeadlessEngine {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.url(for: ClipFixtures.clapper)
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: Self.clip, path: url.lastPathComponent, kind: .video, size: 1, durationMs: 3000, fps: FrameRate(num: 30),
                                          width: 320, height: 180, hasAudio: true, codec: "avc1"))
        guard let index = library.channels.firstIndex(where: { $0.number == 1 }) else { throw XCTSkip("channel 1") }
        library.channels[index].audioOutputs = [1]
        var machine = try EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270))
        machine.settings.libraryMode = .writable
        machine.audioOutputs = [AudioOutput(number: 1, label: "A", device: .uid("A"), channels: [0, 1]),
                                AudioOutput(number: 2, label: "B", device: .uid("B"), channels: [0, 1])]
        return try HeadlessEngine(library: library, machine: machine, media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
    }

    private func untilLive(_ engine: HeadlessEngine, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<400 {
            engine.tick()
            if let m = engine.control.model.channels[1]?.live.media, m.ready, m.audio != nil { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTFail("the clip never sounded", file: file, line: line)
    }

    func test_aPlayingSoundMovesWithItsAudioOutputAtItsMediaTime() throws {
        let engine = try engine()
        let audio = try XCTUnwrap(engine.engine.audio)
        XCTAssertNil(engine.send("channel 1 write media \(Self.clip)"))
        untilLive(engine)
        // The software device plays as the test pulls it: half a second of sound.
        for _ in 0..<30 {
            engine.tick()
            engine.pullAudio(frames: 800)
            Thread.sleep(forTimeInterval: 0.01)
        }
        let before = try XCTUnwrap(engine.control.model.channels[1]?.live.media?.audio)
        let graphA = try XCTUnwrap(audio.graph(forOutput: 1))
        let graphB = try XCTUnwrap(audio.graph(forOutput: 2))
        let timeBefore = audio.mediaTimeMs(of: before)
        XCTAssertGreaterThan(timeBefore, 0)

        XCTAssertNil(engine.send("edit audiooutput 1 delayMs 40", source: .ui))
        engine.tick()
        let after = try XCTUnwrap(engine.control.model.channels[1]?.live.media?.audio)
        XCTAssertFalse(after === before, "the sound moved")
        XCTAssertFalse(audio.graph(forOutput: 1) === graphA, "the device whose output changed has a new graph")
        XCTAssertTrue(audio.graph(forOutput: 2) === graphB, "the other device keeps its graph")
        XCTAssertTrue(after.members.first?.graph === audio.graph(forOutput: 1))
        XCTAssertGreaterThanOrEqual(audio.mediaTimeMs(of: after), timeBefore, "at its media time, never from its in-point")
        XCTAssertEqual(audio.outputs.first?.delayMs, 40)
    }

    func test_anEditThatChangesNoDeviceLeavesTheSoundWhereItIs() throws {
        let engine = try engine()
        XCTAssertNil(engine.send("channel 1 write media \(Self.clip)"))
        untilLive(engine)
        let before = try XCTUnwrap(engine.control.model.channels[1]?.live.media?.audio)
        XCTAssertNil(engine.send("edit audiooutput 2 delayMs 60", source: .ui))
        engine.tick()
        XCTAssertTrue(engine.control.model.channels[1]?.live.media?.audio === before, "audio output 2 isn't channel 1's")
    }

    func test_aChannelGainsTheDeviceOfANewAudioOutput() throws {
        let engine = try engine()
        guard let index = engine.engine.library.channels.firstIndex(where: { $0.number == 1 }) else { throw XCTSkip("channel 1") }
        XCTAssertNil(engine.send("edit channel 1 audioOutputs [1, 3]", source: .ui))
        engine.tick()
        _ = index
        XCTAssertNil(engine.send("channel 1 write media \(Self.clip)"))
        untilLive(engine)
        XCTAssertEqual(engine.control.model.channels[1]?.live.media?.audio?.members.count, 1, "audio output 3 isn't there yet")
        XCTAssertNil(engine.send("edit audiooutput 3 create {\"device\": \"C\"}", source: .ui))
        engine.tick()
        XCTAssertEqual(engine.control.model.channels[1]?.live.media?.audio?.members.count, 2, "it sounds on the new device too")
    }
}
