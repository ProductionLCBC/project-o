import CoreVideo
import Foundation
import OCore
import XCTest
@testable import OEngine

/// Spec 11 §3 as corrected 2026-11-26 (G-43) — "for a video with `atMs`, its frame at that time from the item's
/// start, its last frame past its end"; "A grade's video frames come from one reader the job keeps open, reading
/// forward: pictures of the same time share its frame, a time before the last one read, more than two seconds after
/// it, or another item starts it again, and it closes after ten seconds unused." The fixture clips carry their frame
/// number in bars along the top (`FixtureMedia`); at 30 fps frame 45 starts at 1500 ms. AVFoundation runs on the
/// bench Mac, not the hosted runner.
final class GradeFrameReaderTests: XCTestCase {
    func index(_ reader: GradeFrameReader, _ url: URL, _ ms: Int, file: StaticString = #filePath, line: UInt = #line) throws -> Int? {
        let buffer = try XCTUnwrap(reader.frame(of: url, atMs: ms), "a frame at \(ms) ms", file: file, line: line)
        return FixtureMedia.frameIndex(in: buffer)
    }

    /// "its frame at that time": the frame showing then, the last to start at or before it.
    func test_theFrameShowingAtEachTimeReadingForwardOnOneReader() throws {
        let clip = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        let reader = GradeFrameReader()
        for (ms, expected) in [(0, 0), (1500, 45), (1510, 45), (1999, 59), (2000, 60), (2100, 63)] {
            XCTAssertEqual(try index(reader, clip, ms), expected, "at \(ms) ms")
        }
        XCTAssertEqual(reader.opened, 1, "every time later than the last, and within two seconds of it")
        XCTAssertEqual(try index(reader, clip, 2100), 63, "the same time again")
        XCTAssertEqual(reader.opened, 1)
    }

    /// "a time before the last one read, more than two seconds after it, or another item starts it again".
    func test_anEarlierTimeAJumpOrAnotherItemStartsAgain() throws {
        let clip = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        let other = try ClipFixtures.url(for: ClipFixtures.h264)
        let reader = GradeFrameReader()
        XCTAssertEqual(try index(reader, clip, 2000), 60)
        XCTAssertEqual(try index(reader, clip, 500), 15)
        XCTAssertEqual(reader.opened, 2, "earlier")
        XCTAssertEqual(try index(reader, clip, 3000), 90)
        XCTAssertEqual(reader.opened, 3, "more than two seconds on")
        XCTAssertEqual(try index(reader, other, 1000), 30)
        XCTAssertEqual(reader.opened, 4, "another item")
    }

    /// "its last frame past its end": a four-second clip at 30 fps ends on frame 119.
    func test_pastItsEndItsLastFrame() throws {
        let clip = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        let reader = GradeFrameReader()
        XCTAssertEqual(try index(reader, clip, 600_000), 119)
        XCTAssertEqual(try index(reader, clip, 3990), 119)
        XCTAssertEqual(try index(reader, clip, 3900), 117, "an earlier time, read again")
    }

    /// Spec 4 §6 as corrected 2026-12-07 — "`render`'s frame at a time (Spec 11 §3) is the one showing then, the last
    /// to start at or before it". Area 26's inspector shows the frame at its head through `render`. On a file whose edit list cuts its first
    /// frames, as every one of Adam's files has (the decoder fix, 2026-11-30), "its frame at that time" is on the
    /// file's timeline, as playback's is: the frame a reader started there shows first (Spec 4 §6 as corrected
    /// 2026-11-30, Seeking, "the one showing at the position, the latest at or before it"). The frames the edit list
    /// cuts carry 4000 and up (`FixtureMedia.leadInIndex`), so one of them shown reads as such.
    func test_onAFileWithAnEditListTheFrameAtATimeIsPlaybacksFrameThere() throws {
        for clip in [ClipFixtures.h264LeadIn, ClipFixtures.h264BFramesLeadIn] {
            let url = try ClipFixtures.url(for: clip)
            let frameMs = 1000 / Double(clip.fps)
            let lastFrame = clip.frameCount - 1
            let durationMs = clip.durationMs
            let reader = GradeFrameReader()
            for ms in [0, 1, 17, 34, 334, 500, 667, durationMs - 1, durationMs + 500] {
                let expected = min(lastFrame, Int((Double(ms) / frameMs + 1e-9).rounded(.down)))
                XCTAssertEqual(try index(reader, url, ms), expected, "\(clip.name): render's frame at \(ms) ms")
                guard ms < durationMs else { continue }
                XCTAssertEqual(try playbackStartsOn(url, at: ms), expected, "\(clip.name): playback started at \(ms) ms")
            }
        }
    }

    /// Spec 11 §3 as corrected 2026-12-07 (G-107) — a reader opened again starts "a quarter of a second before the
    /// time, or two of the video's frames where they are longer", never before the item's start; its frame is the one
    /// a reader from the item's start shows.
    func test_aReaderStartsAQuarterSecondBeforeTheTime() throws {
        let clip = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        let reader = GradeFrameReader()
        XCTAssertEqual(try index(reader, clip, 2000), 60)
        XCTAssertEqual(reader.startedAtMs, 1750)
        XCTAssertEqual(try index(reader, clip, 110), 3, "an earlier time starts again")
        XCTAssertEqual(reader.startedAtMs, 0, "never before the item's start")
        XCTAssertEqual(try index(reader, clip, 3990), 119, "more than two seconds on")
        XCTAssertEqual(reader.startedAtMs, 3740)
        XCTAssertEqual(reader.opened, 3)
    }

    /// Spec 11 §3 as corrected 2026-12-07 (G-106) — "the answer then also gives that frame's start and the next frame's
    /// on the item's timeline, `frameMs` and `nextFrameMs` (null past the last frame), in milliseconds with their
    /// fractions". At 30 fps frame 45 starts at 1500 and frame 46 at 1533.33; the four-second clip's last, 119, at 3966.67.
    func test_itSaysWhereItsFrameAndTheNextOneStart() throws {
        let clip = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        let reader = GradeFrameReader()
        let middle = try XCTUnwrap(reader.read(clip, atMs: 1510))
        XCTAssertEqual(middle.startMs, 1500, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(middle.nextMs), 1533.33, accuracy: 0.01)
        let last = try XCTUnwrap(reader.read(clip, atMs: 3990))
        XCTAssertEqual(last.startMs, 3966.67, accuracy: 0.01)
        XCTAssertNil(last.nextMs, "nothing after the last frame")
        XCTAssertNil(try XCTUnwrap(reader.read(clip, atMs: 600_000)).nextMs, "past the end")
        // On a 60 fps clip with B-frames whose edit list cuts its first frames, read again from a quarter second before.
        let reordered = try ClipFixtures.url(for: ClipFixtures.h264BFramesLeadIn)
        for (ms, start) in [(500, 500.0), (1009, 1000.0)] {
            let read = try XCTUnwrap(reader.read(reordered, atMs: ms))
            XCTAssertEqual(read.startMs, start, accuracy: 0.01, "at \(ms)")
            XCTAssertEqual(try XCTUnwrap(read.nextMs), start + 1000.0 / 60, accuracy: 0.01, "at \(ms)")
            XCTAssertEqual(FixtureMedia.frameIndex(in: read.buffer), Int(start * 60 / 1000 + 0.5))
        }
    }

    /// The first frame a playback reader started at `ms` shows (`VideoFileSource` with `startMs`).
    func playbackStartsOn(_ url: URL, at ms: Int) throws -> Int? {
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil, log: EngineLog(category: "test-video"),
                                     startMs: Double(ms))
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed }, "the first frame arrives")
        var picked = PickedFrame()
        _ = source.pick(mediaTimeMs: Double(ms) + 0.001, into: &picked)
        guard let buffer = source.queue.displayedFrame?.pixelBuffer else { return nil }
        return FixtureMedia.frameIndex(in: buffer)
    }

    /// "it closes after ten seconds unused".
    func test_itClosesAfterTenSecondsUnused() throws {
        let clip = try ClipFixtures.url(for: ClipFixtures.h264)
        let reader = GradeFrameReader()
        XCTAssertNotNil(reader.frame(of: clip, atMs: 0))
        XCTAssertTrue(reader.isOpen)
        let used = reader.lastUsedNs
        reader.closeIfIdle(nowNs: used + 9_000_000_000)
        XCTAssertTrue(reader.isOpen)
        reader.closeIfIdle(nowNs: used + 10_000_000_000)
        XCTAssertFalse(reader.isOpen)
        XCTAssertEqual(try index(reader, clip, 0), 0, "and opens again when asked")
        XCTAssertEqual(reader.opened, 2)
    }

    /// A file that isn't a video gives no frame, and no trap.
    func test_noFrameFromAFileThatIsNotAVideo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-gradeframes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("not-a-video.mp4")
        try Data("not a video".utf8).write(to: file)
        let reader = GradeFrameReader()
        XCTAssertNil(reader.frame(of: file, atMs: 0))
        XCTAssertNil(reader.frame(of: folder.appendingPathComponent("gone.mp4"), atMs: 0))
    }
}
