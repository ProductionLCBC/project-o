import XCTest
import AVFoundation
import OCore
@testable import OEngine

/// Spec 4 §6 — the video file source: trims, loops, layouts, the queue, end
/// of media; Spec 4 §16, Frame selection — "a loop with a pre-rolled second
/// reader shows no gap". The clips are synthetic (FixtureMedia): every frame
/// carries its index in bars the test reads back from the decoded buffer.
final class VideoSourceTests: XCTestCase {
    func open(_ clip: FixtureMedia.Clip, inMs: Double = 0, outMs: Double? = nil, loop: Bool = false, device: Bool = false) throws -> VideoFileSource {
        let url = try ClipFixtures.url(for: clip)
        let source = VideoFileSource(url: url, inMs: inMs, outMs: outMs, loop: loop, device: device ? MTLCreateSystemDefaultDevice() : nil,
                                     log: EngineLog(category: "test-video"))
        source.start()
        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed }, "the first frame arrives")
        XCTAssertFalse(source.isFailed, "decoding started")
        return source
    }

    /// Pick at `ms` and read the frame index from the displayed buffer.
    func index(_ source: VideoFileSource, at ms: Double) -> (PickResult, Int?) {
        var picked = PickedFrame()
        let result = source.pick(mediaTimeMs: ms, into: &picked)
        guard let buffer = source.queue.displayedFrame?.pixelBuffer else { return (result, nil) }
        return (result, FixtureMedia.frameIndex(in: buffer))
    }

    func test_theFirstFrameIsFrameZeroAndFramesFollowMediaTime() throws {
        let source = try open(ClipFixtures.h264)
        defer { source.release() }
        XCTAssertEqual(source.layout, .nv12)
        XCTAssertEqual(source.size, PixelSize(width: 320, height: 180))
        XCTAssertEqual(index(source, at: 0).1, 0)
        // Half a second in at 30 fps is frame 15; let the decoder catch up as the queue drains.
        var seen: [Int] = []
        var repeats = 0
        for tick in 0...60 {
            let ms = Double(tick) * 1000 / 60
            _ = waitUntil(2) { source.queueDepth > 0 || source.queue.isEnded }
            let (result, frame) = index(source, at: ms)
            if result == .repeated { repeats += 1 }
            if let frame { seen.append(frame) }
        }
        XCTAssertEqual(seen.last, 30, "one second in is frame 30")
        XCTAssertEqual(seen, seen.sorted(), "frames never go backwards")
        XCTAssertGreaterThan(repeats, 20, "a 30 fps clip on a 60 Hz tick repeats about every other tick")
        XCTAssertEqual(source.decodeErrors, 0)
    }

    func test_inPointTrimDropsTheFramesBeforeIt() throws {
        let source = try open(ClipFixtures.h264LongGOP, inMs: 1500)
        defer { source.release() }
        XCTAssertEqual(index(source, at: 1500).1, 45, "the pre-roll decoded from the keyframe and dropped the frames before the in-point")
        XCTAssertGreaterThanOrEqual(source.queue.displayedFrame?.presentationMs ?? 0, 1500)
    }

    /// Spec 4 §6 as corrected 2026-12-07, Trims — "A write starts on the first frame that starts at or after its
    /// in-point and shows no frame that starts at or after its out-point, to the millisecond". At 30 fps frame 46 starts at 1533.33 ms and frame 47 at 1566.67 ms: an
    /// in-point at 1533, frame 46's start rounded down to the millisecond, starts on frame 46 and one at 1534 on 47;
    /// an out-point at 1566, frame 47's start rounded down, ends on frame 46 and one at 1567 on 47. Area 26's
    /// inspector stores In and Out so, as frame boundaries rounded down to the millisecond.
    func test_aTrimStartsOnTheFirstFrameAtOrAfterItsInAndShowsNoneFromItsOut() throws {
        for (inMs, first) in [(1533.0, 46), (1534.0, 47)] {
            let source = try open(ClipFixtures.h264LongGOP, inMs: inMs)
            let shown = indicesPerTick(source, ticks: 4, startMs: inMs)
            source.release()
            XCTAssertEqual(shown.compactMap { $0 }.first, first, "in \(Int(inMs)): \(shown)")
        }
        for (outMs, last) in [(1566.0, 46), (1567.0, 47)] {
            let source = try open(ClipFixtures.h264LongGOP, inMs: 1400, outMs: outMs)
            let shown = indicesPerTick(source, ticks: 20, startMs: 1400)
            source.release()
            XCTAssertEqual(shown.compactMap { $0 }.first, 42, "out \(Int(outMs)): in at frame 42's start")
            XCTAssertEqual(shown.compactMap { $0 }.max(), last, "out \(Int(outMs)): \(shown)")
            XCTAssertEqual(shown.last, last, "out \(Int(outMs)): the last frame holds")
        }
    }

    func test_outPointEndsTheStream() throws {
        let source = try open(ClipFixtures.h264, outMs: 500)
        defer { source.release() }
        var last: Int?
        for tick in 0...40 {
            _ = waitUntil(2) { source.queueDepth > 0 || source.queue.isEnded }
            if let f = index(source, at: Double(tick) * 1000 / 60).1 { last = f }
        }
        XCTAssertEqual(last, 14, "the last frame before the out-point holds")
        XCTAssertTrue(waitUntil(5) { source.queue.isEnded })
    }

    func test_loopShowsNoGap() throws {
        let source = try open(ClipFixtures.h264Loop, loop: true)
        defer { source.release() }
        var nothing = 0
        var indices: [Int] = []
        for tick in 0...150 {   // 2.5 s over a 1 s loop
            let ms = Double(tick) * 1000 / 60
            _ = waitUntil(2) { source.queueDepth > 0 }
            let (result, frame) = index(source, at: ms)
            if result == .nothing { nothing += 1 }
            if let frame { indices.append(frame) }
        }
        XCTAssertEqual(nothing, 0, "a looping clip always has a frame")
        XCTAssertGreaterThanOrEqual(source.loops, 2)
        XCTAssertEqual(indices.last, 15, "2.5 s into a 1 s loop is frame 15 of the third pass")
        XCTAssertTrue(indices.contains(29) && indices.contains(0), "the loop went through the out-point and back to the in-point")
    }

    /// Adam's try of 2026-11-24 — a clip looping back to an in point froze for about 0.2 s at every wrap: the reader
    /// waiting at the in point decoded its run from the keyframe only when the out point came, while the queue's six
    /// frames played out. Spec 4 §6 — "Seamless loops need the in-point ready before the out-point arrives." Read in
    /// real time, as the render thread reads, without waiting on the decoder.
    func test_aLoopBackToAnInPointMidGOPShowsNoFreeze() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["CI"] != nil, "read in real time: hosted CI's machines keep no time")
        let url = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        // In at 1.5 s, out at 2 s: each pass decodes 45 frames from the keyframe at 0 before its first, here 6 ms each.
        let source = VideoFileSource(url: url, inMs: 1500, outMs: 2000, loop: true, device: nil,
                                     demuxer: SlowPrerollDemuxer(msPerSample: 6), log: EngineLog(category: "test-video"))
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady }, "the first frame arrives")
        _ = waitUntil(5) { source.queueDepth >= 5 }
        var runs: [Int] = []   // how many ticks each frame stayed up
        var last: Int?
        var run = 0
        let start = Date()
        for tick in 0..<150 {
            let wait = start.addingTimeInterval(Double(tick) / 60).timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            let frame = index(source, at: 1500 + Double(tick) * 1000 / 60).1
            if frame == last {
                run += 1
            } else {
                if last != nil { runs.append(run) }
                run = 1
                last = frame
            }
        }
        XCTAssertGreaterThanOrEqual(source.loops, 4)
        XCTAssertLessThanOrEqual(runs.max() ?? 0, 3, "a 30 fps frame stays up two ticks, three at a clock's edge; a freeze stays longer: \(runs)")
    }

    func test_everyCodecDecodesToItsNativeLayout() throws {
        let expectations: [(FixtureMedia.Clip, SourceLayout)] = [
            (ClipFixtures.hevc, .nv12),
            (ClipFixtures.proRes, .yuv422p10),
            (ClipFixtures.proRes4444, .rgba16),
        ]
        for (clip, layout) in expectations {
            let source = try open(clip)
            XCTAssertEqual(source.layout, layout, clip.name)
            XCTAssertEqual(index(source, at: 0).1, 0, clip.name)
            source.release()
        }
    }

    func test_tenBitHEVCDecodesToP010() throws {
        let url: URL
        do {
            url = try ClipFixtures.url(for: ClipFixtures.hevc10)
        } catch {
            throw XCTSkip("this machine cannot encode HEVC Main 10: \(error)")
        }
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil)
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed })
        XCTAssertEqual(source.layout, .p010)
        XCTAssertEqual(index(source, at: 0).1, 0)
    }

    func test_metalTexturesWrapTheDecodedPlanes() throws {
        guard MetalBackend.isAvailable else { throw XCTSkip("no Metal device") }
        let source = try open(ClipFixtures.h264, device: true)
        defer { source.release() }
        var picked = PickedFrame()
        XCTAssertEqual(source.pick(mediaTimeMs: 0, into: &picked), .frame)
        XCTAssertNotNil(picked.plane0, "the luma plane as a Metal texture")
        XCTAssertNotNil(picked.plane1, "the chroma plane as a Metal texture")
        XCTAssertEqual(picked.layout, .nv12)
    }

    func test_releaseStopsTheDecoder() throws {
        let source = try open(ClipFixtures.h264)
        source.release()
        XCTAssertTrue(source.isReleased)
        let decoded = source.decodedFrames
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertLessThanOrEqual(source.decodedFrames, decoded + 8, "no more than what was already in flight")
    }

    /// The committed fixture clip of Spec 1 §9 decodes as well as the generated ones.
    func test_fixtureClipDecodes() throws {
        let url = EngineFixtures.mediaRoot.appendingPathComponent("backgrounds/dawn.mp4")
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: true, device: MTLCreateSystemDefaultDevice(), log: EngineLog(category: "test-video"))
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed })
        XCTAssertFalse(source.isFailed, "dawn.mp4 decodes; errors \(source.decodeErrors)")
        XCTAssertEqual(source.size, PixelSize(width: 64, height: 36))
        var picked = PickedFrame()
        XCTAssertEqual(source.pick(mediaTimeMs: 0, into: &picked), .frame)
    }

    func test_demuxerReportsTheStream() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.proRes)
        let session = try AVAssetReaderDemuxer().open(url, startMs: 0)
        XCTAssertEqual(session.description.size, PixelSize(width: 320, height: 180))
        XCTAssertEqual(session.description.durationMs, 2000, accuracy: 1)
        XCTAssertEqual(session.description.codec, "apco")
        XCTAssertFalse(session.description.hasAudio)
        let first = try XCTUnwrap(session.nextVideoSample())
        XCTAssertEqual(first.presentationMs, 0, accuracy: 0.01)
        XCTAssertTrue(first.isKeyframe)
        session.close()
    }

    // MARK: - B-frames and edit lists (the playback found 2026-11-30)

    /// Every sample's times as the demuxer gives them, in the order the file stores them.
    func samples(_ clip: FixtureMedia.Clip) throws -> [CompressedSample] {
        let session = try AVAssetReaderDemuxer().open(try ClipFixtures.url(for: clip), startMs: 0)
        defer { session.close() }
        var all: [CompressedSample] = []
        while let sample = session.nextVideoSample() { all.append(sample) }
        return all
    }

    /// The clip's file stores frames out of presentation order, or the tests below prove nothing.
    func requireBFrames(_ clip: FixtureMedia.Clip) throws {
        let times = try samples(clip).map(\.presentationMs)
        XCTAssertNotEqual(times, times.sorted(), "\(clip.name) has B-frames: the file stores a frame before frames shown ahead of it")
    }

    /// The frame index on screen at each tick of a 60 Hz tick from `startMs`. It waits on the decoder, which the render
    /// thread never does, so what is under test is which frame is picked, not how fast it decodes.
    func indicesPerTick(_ source: VideoFileSource, ticks: Int, startMs: Double = 0) -> [Int?] {
        (0..<ticks).map { tick in
            _ = waitUntil(2) { source.queueDepth > 0 || source.queue.isEnded }
            return index(source, at: startMs + Double(tick) * 1000 / 60 + 0.5).1
        }
    }

    /// Spec 4 §6, the frame queue — "the channel pass takes the newest frame at or before the instance's media time":
    /// a 60 fps clip on a 60 Hz tick shows frame N at tick N and never repeats one. Adam's message video (HEVC with
    /// B-frames, 59.94 fps) got a new frame on one tick in four, at uneven gaps: the decoder hands frames on in the
    /// order the file stores them, and the queue's pick stalled behind a frame shown later.
    func test_aClipWithBFramesShowsEveryFrameInOrder() throws {
        for clip in [ClipFixtures.h264BFrames, ClipFixtures.hevcBFrames] {
            try requireBFrames(clip)
            let source = try open(clip)
            defer { source.release() }
            let shown = indicesPerTick(source, ticks: 120)
            XCTAssertEqual(shown, (0..<120).map { $0 }, "\(clip.name): frame N at tick N")
            XCTAssertEqual(source.queue.repeats, 0, "\(clip.name): no frame repeated")
            XCTAssertEqual(source.decodeErrors, 0, clip.name)
        }
    }

    /// Spec 4 §6, Loops — "at the out-point the queue switches readers on the exact frame". With B-frames the file
    /// stores a frame shown after the out point before frames shown before it; every frame before it is still shown.
    func test_aLoopWithBFramesShowsEveryFrameUpToItsOutPoint() throws {
        try requireBFrames(ClipFixtures.h264BFrames)
        let source = try open(ClipFixtures.h264BFrames, outMs: 1000, loop: true)
        defer { source.release() }
        let shown = indicesPerTick(source, ticks: 150)
        XCTAssertEqual(shown, (0..<150).map { $0 % 60 }, "60 frames a pass, each once, through 2.5 passes")
        XCTAssertGreaterThanOrEqual(source.loops, 2)
    }

    /// Spec 4 §6, End of media — the last frame before the out point is the one that holds, B-frames or not.
    func test_anOutPointWithBFramesHoldsTheLastFrameBeforeIt() throws {
        try requireBFrames(ClipFixtures.h264BFrames)
        let source = try open(ClipFixtures.h264BFrames, outMs: 500)
        defer { source.release() }
        let shown = indicesPerTick(source, ticks: 45)
        XCTAssertEqual(shown, (0..<45).map { min($0, 29) }, "frames 0 to 29, then 29 holds")
        XCTAssertTrue(waitUntil(5) { source.queue.isEnded })
    }

    /// Spec 4 §6, the demuxer's samples carry their times on the file's timeline, where its edit list puts them (the
    /// decoder's frames carry the same), and their decode times. Adam's message video starts 333 ms into its media, his
    /// backgrounds 67 and 83 ms: on the media's own times the out point came that much early.
    func test_theDemuxersTimesAreOnTheFilesTimeline() throws {
        let leadIn = try samples(ClipFixtures.h264LeadIn)
        let media = try XCTUnwrap(rawMediaTimeOfFirstSample(ClipFixtures.h264LeadIn))
        XCTAssertEqual(media, 0, accuracy: 0.5, "the file's media starts with the 10 frames its edit list cuts")
        XCTAssertEqual(leadIn.first?.presentationMs ?? 0, -333.33, accuracy: 0.5,
                       "the first sample, the first frame cut, a third of a second before the timeline's start")
        XCTAssertEqual(leadIn.count, 40, "every sample, and no empty marker the reader puts at the edit")
        XCTAssertEqual(leadIn[10].presentationMs, 0, accuracy: 0.5, "the eleventh sample, the clip's frame 0, at the timeline's start")
        let reordered = try samples(ClipFixtures.h264BFrames)
        XCTAssertTrue(reordered.allSatisfy { $0.decodeMs != nil }, "every sample has its decode time")
        let decodeTimes = reordered.compactMap(\.decodeMs)
        XCTAssertEqual(decodeTimes, decodeTimes.sorted(), "decode times rise in the order the file stores the samples")
    }

    /// The first sample's own time in the media, before the file's edit list.
    func rawMediaTimeOfFirstSample(_ clip: FixtureMedia.Clip) throws -> Double? {
        let asset = try AssetLoading.loaded(try ClipFixtures.url(for: clip))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: asset.tracks(withMediaType: .video)[0], outputSettings: nil)
        reader.add(output)
        reader.startReading()
        defer { reader.cancelReading() }
        while let buffer = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(buffer) > 0 { return CMSampleBufferGetPresentationTimeStamp(buffer).seconds * 1000 }
        }
        return nil
    }

    /// Spec 4 §6, the frame queue — the demuxer reads a file's lead from its sample table: the most a sample is shown
    /// before its decode time. Apple's encoder writes B-frames shown up to two frames before their decode time.
    func test_theDemuxerReadsTheFilesLead() throws {
        let reordered = try AVAssetReaderDemuxer().open(try ClipFixtures.url(for: ClipFixtures.h264BFrames), startMs: 0)
        defer { reordered.close() }
        let all = try samples(ClipFixtures.h264BFrames)
        let lead = all.compactMap { sample in sample.decodeMs.map { $0 - sample.presentationMs } }.max() ?? 0
        XCTAssertGreaterThan(lead, 0, "some samples are shown before their decode time")
        XCTAssertEqual(reordered.description.leadMs ?? -1, lead, accuracy: 0.01, "the table's lead is what the samples show")
        let inOrder = try AVAssetReaderDemuxer().open(try ClipFixtures.url(for: ClipFixtures.proRes), startMs: 0)
        defer { inOrder.close() }
        XCTAssertEqual(inOrder.description.leadMs, 0, "a file without reordering has none")
    }

    /// Spec 4 §6, End of media and Loops — a file whose edit list cuts its first frames plays its timeline to the
    /// end: the out point is on the timeline, not on the media's own times, which run a third of a second ahead here.
    func test_aFileWithAnEditListPlaysToItsEndAndLoopsWhole() throws {
        let once = try open(ClipFixtures.h264LeadIn)
        let shown = indicesPerTick(once, ticks: 70)
        once.release()
        XCTAssertEqual(shown, (0..<70).map { min($0 / 2, 29) }, "frames 0 to 29 of a 30 fps clip, two ticks each, then 29 holds")
        let looping = try open(ClipFixtures.h264LeadIn, loop: true)
        defer { looping.release() }
        let loopShown = indicesPerTick(looping, ticks: 150)
        XCTAssertEqual(loopShown, (0..<150).map { ($0 / 2) % 30 }, "every pass whole, nothing the edit list cut")
    }

    /// The bench check, on a real file kept out of the repository (licensed media):
    /// `O_PLAYBACK_FILE=<path> swift test --filter VideoSourceTests/test_aRealFilePlaysEveryFrame`. Twenty seconds of
    /// a 60 Hz tick: every new frame the next one in presentation order, a new frame on as many ticks as the file's
    /// rate allows (59.94 fps: all but about one in a thousand), and no decode error.
    func test_aRealFilePlaysEveryFrame() throws {
        guard let path = ProcessInfo.processInfo.environment["O_PLAYBACK_FILE"] else {
            throw XCTSkip("set O_PLAYBACK_FILE to a video file to check its playback")
        }
        let url = URL(fileURLWithPath: path)
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: true, device: nil, log: EngineLog(category: "test-video"))
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(30) { source.isReady || source.isFailed })
        XCTAssertFalse(source.isFailed)
        let rate = try AssetLoading.loaded(url).tracks(withMediaType: .video).first.map { Double($0.nominalFrameRate) } ?? 0
        let ticks = 1200
        var newFrames = 0
        var times: [Double] = []
        for tick in 0..<ticks {
            _ = waitUntil(2) { source.queueDepth > 0 }
            var picked = PickedFrame()
            if source.pick(mediaTimeMs: Double(tick) * 1000 / 60 + 0.5, into: &picked) == .frame {
                newFrames += 1
                times.append(picked.presentationMs)
            }
        }
        let expected = Double(ticks) * min(1, rate / 60)
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        print("\(url.lastPathComponent): \(String(format: "%.3f", rate)) fps, new frames \(newFrames) of \(ticks) ticks (expected about " +
              "\(Int(expected))), gaps \(String(format: "%.2f", gaps.min() ?? 0)) to \(String(format: "%.2f", gaps.max() ?? 0)) ms, " +
              "decode errors \(source.decodeErrors)")
        XCTAssertEqual(Double(newFrames), expected, accuracy: max(3, expected * 0.01), "a new frame on every tick the rate allows")
        XCTAssertTrue(gaps.allSatisfy { $0 > 0 }, "frames only go forward")
        XCTAssertLessThan(gaps.max() ?? 0, 2.5 * 1000 / max(1, rate), "no frame skipped but at a loop's seam")
        XCTAssertEqual(source.decodeErrors, 0)
    }

    // MARK: - A start past the in-point (Spec 4 §6 as corrected 2026-11-30, Seeking)

    /// "The first frame the reader publishes is the one showing at the position, the latest at or before it": a
    /// reader started at 1.51 s of a 30 fps clip shows frame 45 there, then plays on.
    func test_aReaderStartedAtAPositionShowsTheFrameShowingThere() throws {
        for clip in [ClipFixtures.h264, ClipFixtures.h264BFrames] {
            let url = try ClipFixtures.url(for: clip)
            let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil, log: EngineLog(category: "test-video"),
                                         startMs: 1510)
            source.start()
            defer { source.release() }
            XCTAssertTrue(waitUntil(15) { source.isReady })
            let fps = Double(clip.fps)
            let expected = Int((1510 / (1000 / fps)).rounded(.down))
            XCTAssertEqual(index(source, at: 1510).1, expected, "\(clip.name): the frame showing at 1.51 s")
            let shown = indicesPerTick(source, ticks: 20, startMs: 1510 + 1000 / 60)
            XCTAssertEqual(shown.compactMap { $0 }, shown.compactMap { $0 }.sorted(), "\(clip.name): on in order")
            XCTAssertGreaterThan(shown.last.flatMap { $0 } ?? 0, expected, "\(clip.name): and on")
        }
    }

    /// A looping reader started past its in-point returns to the in-point at the out-point, its times rising on.
    func test_aLoopStartedPastItsInPointReturnsToTheInPoint() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.h264Loop)
        let source = VideoFileSource(url: url, inMs: 0, outMs: 1000, loop: true, device: nil, log: EngineLog(category: "test-video"), startMs: 700)
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady })
        let shown = indicesPerTick(source, ticks: 40, startMs: 700)
        XCTAssertEqual(shown.first, 21, "frame 21 shows at 0.7 s")
        XCTAssertTrue(shown.contains(29) && shown.contains(0), "through the out-point and back to the in-point: \(shown)")
        XCTAssertEqual(shown.last, 10, "1.35 s on the rising time is frame 10 of the second pass")
    }

    /// Both at once, as in Adam's message video: B-frames in a file whose edit list cuts its first frames.
    func test_aClipWithBFramesAndAnEditListShowsEveryFrameInOrder() throws {
        try requireBFrames(ClipFixtures.h264BFramesLeadIn)
        let source = try open(ClipFixtures.h264BFramesLeadIn)
        defer { source.release() }
        let shown = indicesPerTick(source, ticks: 125)
        XCTAssertEqual(shown, (0..<125).map { min($0, 119) }, "frame N at tick N, to the last")
    }
}

/// Spec 4 §6 — stills: "Decoded once with ImageIO off the render thread,
/// downsampled to the channel render size, converted to RGBA16Float linear".
final class StillSourceTests: XCTestCase {
    func test_decodeFitsWithinTheChannelAndIsLinear() throws {
        let url = EngineFixtures.mediaRoot.appendingPathComponent("backgrounds/cross.png")
        let frame = try StillSource.decode(url: url, fitWithin: PixelSize(width: 1920, height: 1080))
        XCTAssertEqual(frame.width, 64)
        XCTAssertEqual(frame.height, 36)
        XCTAssertTrue(frame.pixels.allSatisfy { $0.a == 1 }, "an opaque PNG")
        let small = try StillSource.decode(url: url, fitWithin: PixelSize(width: 32, height: 32))
        XCTAssertEqual(small.width, 32)
        XCTAssertEqual(small.height, 18)
    }

    func test_stillSourceBecomesReadyWithATexture() throws {
        let backend = try MetalHarness.backend()
        let url = EngineFixtures.mediaRoot.appendingPathComponent("backgrounds/cross.png")
        let still = StillSource(url: url, fitWithin: PixelSize(width: 1920, height: 1080), backend: backend)
        XCTAssertFalse(still.isReady)
        try still.load()
        XCTAssertTrue(still.isReady)
        XCTAssertEqual(still.size, PixelSize(width: 64, height: 36))
        var picked = PickedFrame()
        XCTAssertEqual(still.pick(mediaTimeMs: 0, into: &picked), .frame)
        XCTAssertNotNil(picked.plane0)
        XCTAssertEqual(picked.layout, .linearRGBA16)
        let back = try XCTUnwrap(backend.readback(still.handle))
        XCTAssertEqual(back.width, 64)
    }
}

/// Spec 4 §6 — the real source factory with prefetch.
final class MediaSourceFactoryTests: XCTestCase {
    func test_prefetchedSourceIsAdoptedOnceAndOpenedOtherwise() throws {
        let backend = try MetalHarness.backend()
        let factory = MediaSourceFactory(backend: backend, log: EngineLog(category: "test"))
        let url = try ClipFixtures.url(for: ClipFixtures.h264)
        let entry = MediaEntry(id: "sha256:test", path: "h264.mov", kind: .video, size: 1, durationMs: 2000, width: 320, height: 180, codec: "avc1")
        let request = SourceRequest(url: url, entry: entry, inMs: 0, outMs: nil, loop: false, handle: InstanceHandle(rawValue: 0))
        factory.prefetch(request)
        factory.prefetch(request)
        XCTAssertEqual(factory.openedCount, 1, "the same media and in-point is prefetched once")
        let adopted = try XCTUnwrap(factory.adoptPrefetched(request))
        XCTAssertNil(factory.adoptPrefetched(request), "adopted once")
        XCTAssertTrue(waitUntil(15) { adopted.isReady })
        adopted.release()
        let fresh = factory.open(request)
        XCTAssertEqual(factory.openedCount, 2)
        fresh.release()
    }
}

/// The synthetic clips themselves: what the generator wrote reads back as
/// described, which the bench's capture analysis relies on (Spec 4 §15).
final class FixtureMediaTests: XCTestCase {
    func test_clipHasTheRequestedShape() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.clapper)
        let asset = try AssetLoading.loaded(url)
        XCTAssertEqual(asset.duration.seconds, 3, accuracy: 0.05)
        XCTAssertEqual(asset.tracks(withMediaType: .video).count, 1)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).count, 1)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize.width, 320)
        XCTAssertEqual(track.nominalFrameRate, 30, accuracy: 0.01)
    }

    func test_barsReadBackFromARenderedFrame() {
        var frame = CapturedFrame(width: 120, height: 60)
        for y in 0..<60 {
            for x in 0..<120 {
                let l = Float(FixtureMedia.luma(frameIndex: 1234, x: x, y: y, width: 120, height: 60, flash: false))
                frame[x, y] = LinearPixel(r: l, g: l, b: l, a: 1)
            }
        }
        XCTAssertEqual(FixtureMedia.frameIndex(in: frame), 1234)
    }

    func test_clickSitsAtTheRequestedSample() {
        let samples = FixtureMedia.audioSamples(.click(atMs: 1000), seconds: 2)
        XCTAssertEqual(samples[Int(47_999) * 2], 0)
        XCTAssertNotEqual(samples[48_000 * 2], 0)
        XCTAssertEqual(samples.count, 2 * 48_000 * 2)
    }
}

/// A demuxer whose reader takes `msPerSample` over each sample before the point it was opened at: the run from the
/// keyframe that a long-GOP pre-roll decodes and drops (Spec 4 §6), made slow enough to outlast the frame queue.
final class SlowPrerollDemuxer: Demuxer, @unchecked Sendable {
    let name = "slow-preroll"
    private let inner = AVAssetReaderDemuxer()
    private let msPerSample: Double

    init(msPerSample: Double) { self.msPerSample = msPerSample }

    func open(_ url: URL, startMs: Double) throws -> any DemuxSession {
        Session(inner: try inner.open(url, startMs: startMs), startMs: startMs, msPerSample: msPerSample)
    }

    final class Session: DemuxSession, @unchecked Sendable {
        private let inner: any DemuxSession
        private let startMs: Double
        private let msPerSample: Double

        init(inner: any DemuxSession, startMs: Double, msPerSample: Double) {
            self.inner = inner
            self.startMs = startMs
            self.msPerSample = msPerSample
        }

        var description: DemuxedStream { inner.description }

        func nextVideoSample() -> CompressedSample? {
            let sample = inner.nextVideoSample()
            if let sample, sample.presentationMs < startMs - 0.5 { Thread.sleep(forTimeInterval: msPerSample / 1000) }
            return sample
        }

        func close() { inner.close() }
    }
}
