import XCTest
import OCore
@testable import OApp

/// Spec 11 §4 as corrected 2026-12-07 (Area 26) — the media inspector as a value, with no view: its frames, its
/// points, its checks and the edit it makes.
final class InOutInspectorTests: XCTestCase {
    static let ntsc = FrameRate(num: 30000, den: 1001)

    func entry(_ kind: MediaKind = .video, lengthMs: Int? = 62_563, fps: FrameRate? = ntsc, defaults: MediaDefaults = MediaDefaults()) -> MediaEntry {
        var entry = MediaEntry(id: "sha256:aa", path: "dawn.mov", kind: kind, size: 1, durationMs: lengthMs, width: 1920, height: 1080, codec: "avc1")
        entry.fps = fps
        entry.defaults = defaults
        return entry
    }

    func write(_ media: MediaContent = MediaContent(ref: "sha256:aa"), _ entry: MediaEntry? = nil) -> InOutInspector {
        InOutInspector(write: media, entry: entry ?? self.entry())
    }

    // MARK: - Frames

    /// "In and Out are frame boundaries, each stored as its time rounded down to the millisecond ... the head ... asked
    /// for at its start rounded up". At 23.976, 25, 29.97 and 59.94 frames a second.
    func test_theGridsBoundariesAndAsks() {
        let cases: [(FrameRate, Int, Int, Int)] = [   // rate, frame, its start rounded down, its start rounded up
            (FrameRate(num: 24000, den: 1001), 10, 417, 418),
            (FrameRate(num: 25, den: 1), 10, 400, 400),
            (Self.ntsc, 371, 12_379, 12_380),
            (FrameRate(num: 60000, den: 1001), 7, 116, 117),
        ]
        for (rate, frame, down, up) in cases {
            let grid = FrameGrid(rate: rate)
            XCTAssertEqual(grid.stored(frame), down, "\(rate)")
            XCTAssertEqual(grid.askAt(frame), up, "\(rate)")
            XCTAssertEqual(grid.showing(at: Double(up)), frame, "\(rate): render shows the frame asked for")
            XCTAssertEqual(grid.firstAtOrAfter(Double(down)), frame, "\(rate): a write from the boundary starts on it")
            XCTAssertEqual(grid.showing(at: Double(down)), down == up ? frame : frame - 1, "\(rate)")
        }
        XCTAssertEqual(FrameGrid(rate: Self.ntsc).count(lengthMs: 62_563), 1875)
    }

    /// The head stands on frames: a click and the keys move it frame by frame, asking at each frame's start rounded up.
    func test_theHeadStandsOnFramesAndStepsAFrameOrASecond() {
        var inspector = write()
        XCTAssertEqual(inspector.headMs, 0, "at the In in force, the start")
        inspector.moveHead(to: 12_390)
        XCTAssertEqual(inspector.headMs, 12_380, "frame 371, asked at its start rounded up")
        XCTAssertEqual(inspector.shownMs, 12_379.03, accuracy: 0.01)
        inspector.step(frames: 1)
        XCTAssertEqual(inspector.headMs, 12_413, "frame 372")
        inspector.step(frames: -2)
        XCTAssertEqual(inspector.headMs, 12_346, "frame 370")
        inspector.step(seconds: 1)
        XCTAssertEqual(inspector.headMs, 13_314, "a second on from frame 370: frame 399, 29.97 frames on")
        inspector.moveHead(to: -50)
        XCTAssertEqual(inspector.headMs, 0)
        inspector.step(frames: -1)
        XCTAssertEqual(inspector.headMs, 0, "never before the start")
        inspector.moveHead(to: 900_000)
        XCTAssertEqual(inspector.headMs, 62_530, "the last frame, 1874")
        inspector.step(frames: 1)
        XCTAssertEqual(inspector.headMs, 62_530, "never past the last frame")
    }

    /// Spec 11 §4 (G-106) — "`render` says where the frame it drew starts and where the next one starts, so Set In stores
    /// the head frame's start and Set Out the next frame's ...; → asks for the next frame at its start rounded up, and ←
    /// for the one before at a millisecond under the head frame's start rounded up." A file whose frames are off its
    /// nominal grid lands on the frame shown.
    func test_theEnginesFrameTimesMakeSetInSetOutAndTheStepsExact() {
        var inspector = write()
        inspector.moveHead(to: 12_390)
        inspector.answered(atMs: inspector.headMs, frameMs: 12_360.5, nextFrameMs: 12_401.25, poster: false)
        XCTAssertEqual(inspector.shownMs, 12_360.5)
        XCTAssertNil(inspector.setIn())
        XCTAssertEqual(inspector.inMs, 12_360)
        XCTAssertNil(inspector.setOut())
        XCTAssertEqual(inspector.outMs, 12_401)
        inspector.step(frames: 1)
        XCTAssertEqual(inspector.headMs, 12_402, "the next frame's start rounded up")
        inspector.answered(atMs: 12_402, frameMs: 12_401.25, nextFrameMs: 12_440, poster: false)
        inspector.step(frames: -1)
        XCTAssertEqual(inspector.headMs, 12_401, "a millisecond under this frame's start rounded up")
        // An answer for a time the head has left names nothing.
        inspector.answered(atMs: 12_402, frameMs: 12_401.25, nextFrameMs: 12_440, poster: false)
        XCTAssertNil(inspector.frame)
        // The last frame has no next: Out at the end, which with no default writes nothing.
        inspector.moveHead(to: 62_540)
        inspector.answered(atMs: inspector.headMs, frameMs: 62_529.2, nextFrameMs: nil, poster: false)
        XCTAssertNil(inspector.setOut())
        XCTAssertNil(inspector.outMs, "the end: no trim")
        // The poster stood in: the nominal frames serve.
        inspector.moveHead(to: 12_390)
        inspector.answered(atMs: inspector.headMs, frameMs: nil, nextFrameMs: nil, poster: true)
        XCTAssertTrue(inspector.posterStoodIn)
        XCTAssertNil(inspector.frame)
        XCTAssertNil(inspector.setIn())
        XCTAssertEqual(inspector.inMs, 12_379)
    }

    /// "Set In makes the frame at the head the first shown, and Set Out the last shown ... at most the item's length."
    func test_setInAndSetOutOnTheNominalFrames() {
        var inspector = write()
        inspector.moveHead(to: 12_390)
        XCTAssertNil(inspector.setIn())
        XCTAssertEqual(inspector.inMs, 12_379, "frame 371's start, rounded down")
        inspector.moveHead(to: 48_050)
        XCTAssertNil(inspector.setOut())
        XCTAssertEqual(inspector.outMs, 48_081, "frame 1441's start: frame 1440, the head's, the last shown")
        XCTAssertEqual(inspector.lengthBetween, 48_081 - 12_379)
    }

    /// "A typed time goes to the nearest frame boundary, so a time shown and typed back means the same frame".
    func test_aTypedTimeGoesToTheNearestBoundaryAndComesBackTheSame() {
        var inspector = write()
        XCTAssertNil(inspector.type(.in, "12.5"))
        XCTAssertEqual(inspector.inMs, 12_512, "frame 375")
        let shown = TrimClock.text(ms: inspector.inMs ?? 0)
        XCTAssertEqual(shown, "0:12.51")
        XCTAssertNil(inspector.type(.in, shown))
        XCTAssertEqual(inspector.inMs, 12_512, "typed back, the same frame")
        XCTAssertNil(inspector.type(.out, "0:48.05"))
        XCTAssertEqual(inspector.outMs, 48_048)
        XCTAssertNil(inspector.type(.out, ""))
        XCTAssertNil(inspector.outMs, "empty: no override")
        XCTAssertEqual(inspector.type(.in, "twelve"), .notATime)
        XCTAssertEqual(inspector.type(.out, "2:00"), .pastEnd(62_563))
        XCTAssertEqual(inspector.type(.out, "0:05"), .outAtOrBeforeIn(12_512))
        XCTAssertEqual(inspector.outMs, nil, "a refusal changes nothing")
        for (text, ms) in [("5", 5_000), ("0:05", 5_000), ("1:02.5", 62_500), ("12,5", 12_500)] {
            XCTAssertEqual(TrimClock.ms(text), ms, text)
        }
        XCTAssertNil(TrimClock.ms("1:75"))
        XCTAssertEqual(TrimClock.text(ms: 62_563), "1:02.56")
    }

    /// "a drag on a handle moves its point, the head following so the frame it makes first or last shows; a handle
    /// stops a frame short of the other".
    func test_aHandleDraggedMovesItsPointAndTheHeadAndStopsAFrameShort() {
        var inspector = write(MediaContent(ref: "sha256:aa", inMs: 12_378, outMs: 48_081))
        inspector.drag(.in, to: 20_000)
        XCTAssertEqual(inspector.inMs, 19_986, "frame 599, the nearest boundary")
        XCTAssertEqual(inspector.headMs, 19_987, "the head on it")
        inspector.drag(.in, to: 60_000)
        XCTAssertEqual(inspector.inMs, 48_048, "a frame short of Out (frame 1441's start): frame 1440")
        inspector.drag(.out, to: 1_000)
        XCTAssertEqual(inspector.outMs, 48_081, "a frame after In")
        XCTAssertEqual(inspector.headMs, 48_048, "the head on the last frame shown")
        inspector.drag(.in, to: 0)
        XCTAssertNil(inspector.inMs, "at the start, with no default: no trim")
        inspector.drag(.out, to: 70_000)
        XCTAssertNil(inspector.outMs, "at the end: no trim")
    }

    /// "⌥I and ⌥O clear them": a write falls back to the item's default, an item's default goes.
    func test_clearingFallsBackOnAWriteAndRemovesADefault() {
        var inspector = write(MediaContent(ref: "sha256:aa", inMs: 5_000, outMs: 9_000), entry(defaults: MediaDefaults(trimInMs: 2_002, trimOutMs: 57_991)))
        inspector.clear(.in)
        inspector.clear(.out)
        XCTAssertNil(inspector.inMs)
        XCTAssertEqual(inspector.inForce, 2_002, "the item's default")
        XCTAssertEqual(inspector.outForce, 57_991)
        XCTAssertEqual(inspector.placeholder(.in), "0:02.00")
        XCTAssertEqual(inspector.placeholder(.out), "0:57.99")
        var defaults = InOutInspector(defaults: entry(defaults: MediaDefaults(trimInMs: 2_002)))
        XCTAssertEqual(defaults.inMs, 2_002)
        defaults.clear(.in)
        XCTAssertNil(defaults.inMs)
        XCTAssertEqual(defaults.inForce, 0, "no default: the start")
        XCTAssertEqual(defaults.placeholder(.in), "0:00.00")
        XCTAssertEqual(defaults.placeholder(.out), "1:02.56")
    }

    /// "In at the start, or Out at the end, writes nothing where nothing else is in force there" (G-96); on a write whose
    /// item has a default, the start is written, overriding it.
    func test_theStartAndTheEndWriteNothingWhereNothingElseIsInForce() {
        var plain = write(MediaContent(ref: "sha256:aa", inMs: 5_000))
        plain.moveHead(to: 0)
        XCTAssertNil(plain.setIn())
        XCTAssertNil(plain.inMs)
        var trimmed = write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(trimInMs: 2_002)))
        trimmed.moveHead(to: 0)
        XCTAssertNil(trimmed.setIn())
        XCTAssertEqual(trimmed.inMs, 0, "the start, over the item's default")
    }

    /// "The points in force keep 0 ≤ In < Out ≤ the item's length ... refused in place"; "A pair a later edit of the
    /// item's defaults broke opens with both fields outlined in red".
    func test_aBrokenPairIsRefusedAndOneOpenedBrokenSaysSo() {
        var inspector = write(MediaContent(ref: "sha256:aa", outMs: 20_000))
        inspector.moveHead(to: 30_000)
        XCTAssertEqual(inspector.setIn(), .inAtOrAfterOut(20_000))
        XCTAssertNil(inspector.inMs)
        let broken = write(MediaContent(ref: "sha256:aa", inMs: 50_016), entry(defaults: MediaDefaults(trimOutMs: 40_007)))
        XCTAssertTrue(broken.isBroken)
        XCTAssertEqual(broken.saveRefusal, .inAtOrAfterOut(40_007))
        XCTAssertFalse(write().isBroken)
        XCTAssertNil(write().saveRefusal)
    }

    /// "An item with no frame rate, audio or a video whose file gives none, has its head and points on any
    /// millisecond, the arrows stepping a hundredth of a second" (G-93); no length leaves the length unchecked.
    func test_audioAndAVideoWithNoFrameRateStandOnAnyMillisecond() {
        var audio = InOutInspector(write: MediaContent(ref: "sha256:aa"), entry: entry(.audio, lengthMs: 192_400, fps: nil))
        XCTAssertEqual(audio.kind, .audio)
        XCTAssertNil(audio.askAtMs, "no picture to ask for")
        audio.moveHead(to: 61_873)
        XCTAssertEqual(audio.headMs, 61_873)
        audio.step(frames: 1)
        XCTAssertEqual(audio.headMs, 61_883)
        XCTAssertNil(audio.setIn())
        XCTAssertEqual(audio.inMs, 61_883)
        XCTAssertNil(audio.type(.out, "1:30.125"))
        XCTAssertEqual(audio.outMs, 90_125)
        var unknown = write(MediaContent(ref: "sha256:aa"), entry(lengthMs: nil, fps: nil))
        XCTAssertFalse(unknown.hasLength)
        XCTAssertNil(unknown.type(.out, "5:00"))
        XCTAssertEqual(unknown.outMs, 300_000)
    }

    /// "A still shows itself, asked for once" with its controls disabled (G-104); "Loop ... on an item that loops by
    /// default it shows checked and disabled" (G-105).
    func test_aStillHasNoPointsAndAnItemThatLoopsByDefaultShowsLoopChecked() {
        var still = InOutInspector(write: MediaContent(ref: "sha256:aa"), entry: entry(.image, lengthMs: nil, fps: nil))
        XCTAssertEqual(still.kind, .still)
        XCTAssertFalse(still.isTimed)
        XCTAssertNil(still.askAtMs)
        XCTAssertTrue(still.asksPicture)
        XCTAssertEqual(still.setIn(), .still)
        let looping = write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(loop: true)))
        XCTAssertTrue(looping.loopsByDefault)
        XCTAssertTrue(looping.showsLoop)
        XCTAssertFalse(InOutInspector(defaults: entry(defaults: MediaDefaults(loop: true))).loopsByDefault, "an item's own defaults: its own checkbox")
    }

    // MARK: - The edit

    /// "Save sends one `edit.cueChannel` with the item and its `in`, `out` and `loop`": a point left as it was stays as
    /// it was, 1250 staying 1250; another item picked starts without the last one's trim.
    func test_theWriteKeepsWhatWasNotChangedAndAnotherItemStartsClean() {
        var inspector = write(MediaContent(ref: "sha256:aa", inMs: 1_250, outMs: 9_000, loop: true, gain: -6))
        XCTAssertEqual(inspector.media.inMs, 1_250)
        XCTAssertEqual(inspector.media.gain, -6, "what the inspector doesn't show is kept")
        XCTAssertNil(inspector.type(.out, TrimClock.text(ms: 9_000)))
        XCTAssertEqual(inspector.media.outMs, 9_000, "typed back unchanged")
        inspector.loop = false
        XCTAssertFalse(inspector.media.loop)
        let other = inspector.picking(entry: { var e = self.entry(); e.id = "sha256:bb"; return e }())
        XCTAssertEqual(other.media, MediaContent(ref: "sha256:bb"))
    }

    /// The edit of a write whose item loops by default leaves the write's own loop as it was (G-105).
    func test_aWriteWhoseItemLoopsByDefaultKeepsItsOwnLoop() {
        var inspector = write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(loop: true)))
        inspector.loop = true
        XCTAssertFalse(inspector.media.loop, "the checkbox is disabled: the write is left as it was")
    }

    /// Spec 11 §4 as corrected 2026-12-07 (G-108 to G-113) — "Thumbnail ...: the field, as In's and Out's, empty for the
    /// poster's frame with that time as its placeholder, then Set Thumbnail, which makes the frame at the head the item's
    /// thumbnail frame ..., stored as that frame's start rounded down to the millisecond, any frame of the item"; T and ⌥T.
    func test_theThumbnailFrameIsSetFromTheHeadAnyFrame() {
        var defaults = InOutInspector(defaults: entry(defaults: MediaDefaults(trimInMs: 2_002, trimOutMs: 10_010)))
        XCTAssertNil(defaults.thumbnailMs)
        XCTAssertEqual(defaults.thumbnailPlaceholder, "0:02.00", "the poster's frame, the In's")
        defaults.moveHead(to: 30_000)
        XCTAssertNil(defaults.setThumbnail())
        XCTAssertEqual(defaults.thumbnailMs, 29_996, "frame 899's start, outside In and Out")
        XCTAssertEqual(defaults.scrubberThumbnailMs, 29_996)
        XCTAssertNil(defaults.type(thumbnail: "12.5"))
        XCTAssertEqual(defaults.thumbnailMs, 12_512, "the nearest boundary")
        XCTAssertEqual(defaults.type(thumbnail: "2:00"), .pastEnd(62_563))
        XCTAssertEqual(defaults.type(thumbnail: "soon"), .notATime)
        defaults.clearThumbnail()
        XCTAssertNil(defaults.thumbnailMs)
        XCTAssertEqual(defaults.scrubberThumbnailMs, nil)
        defaults.moveHead(to: 1_000)
        XCTAssertNil(defaults.setThumbnail())
        XCTAssertEqual(defaults.defaults(from: MediaDefaults(trimInMs: 2_002, trimOutMs: 10_010)).thumbnailMs, 967, "frame 29's start, sent with the rest")
        // Not on a still or audio.
        var still = InOutInspector(defaults: entry(.image, lengthMs: nil, fps: nil))
        XCTAssertFalse(still.takesThumbnail)
        XCTAssertEqual(still.setThumbnail(), .notVideo)
        var audio = InOutInspector(defaults: entry(.audio, lengthMs: 30_000, fps: nil))
        XCTAssertEqual(audio.setThumbnail(), .notVideo)
        // An item's own thumbnail frame comes in with it, and a typed-back time is kept as it was.
        var own = InOutInspector(defaults: entry(defaults: MediaDefaults(thumbnailMs: 4_250)))
        XCTAssertEqual(own.thumbnailMs, 4_250)
        XCTAssertNil(own.type(thumbnail: TrimClock.text(ms: 4_250)))
        XCTAssertEqual(own.thumbnailMs, 4_250)
    }

    /// Spec 11 §4 as corrected 2026-12-08 (G-114) — the Thumbnail row "in Defaults… and in the content popover ...
    /// empty for the poster's frame with that time as its placeholder (the item's own in-point, whatever a write's In)
    /// ... It is the item's thumbnail frame wherever it is set".
    func test_aWritesInspectorSetsItsItemsThumbnailFrameAndLeavesTheWrite() {
        let item = entry(defaults: MediaDefaults(trimInMs: 2_002, thumbnailMs: 4_250))
        var inspector = write(MediaContent(ref: "sha256:aa", inMs: 5_005), item)
        XCTAssertTrue(inspector.takesThumbnail)
        XCTAssertEqual(inspector.thumbnailMs, 4_250, "the item's own, not the write's")
        XCTAssertEqual(inspector.scrubberThumbnailMs, 4_250)
        XCTAssertEqual(inspector.thumbnailPlaceholder, "0:02.00", "the poster's frame, the item's In, not the write's 0:05.00")
        XCTAssertFalse(inspector.thumbnailChanged)
        inspector.moveHead(to: 30_000)
        XCTAssertNil(inspector.setThumbnail())
        XCTAssertEqual(inspector.thumbnailMs, 29_996)
        XCTAssertTrue(inspector.thumbnailChanged)
        XCTAssertEqual(inspector.media, MediaContent(ref: "sha256:aa", inMs: 5_005), "the write is left as it was")
        XCTAssertEqual(inspector.thumbnail(on: MediaDefaults(trimInMs: 2_002, loop: true, thumbnailMs: 4_250)),
                       MediaDefaults(trimInMs: 2_002, loop: true, thumbnailMs: 29_996), "the item's defaults, the thumbnail frame alone changed")
        inspector.clearThumbnail()
        XCTAssertNil(inspector.thumbnailMs)
        XCTAssertTrue(inspector.thumbnailChanged, "the poster's back")
        // The item's own time typed back unchanged is no change.
        var typedBack = write(MediaContent(ref: "sha256:aa"), item)
        XCTAssertNil(typedBack.type(thumbnail: "0:04.25"))
        XCTAssertFalse(typedBack.thumbnailChanged)
        // An item with no thumbnail frame of its own, and a still.
        XCTAssertNil(write().thumbnailMs)
        XCTAssertEqual(write().thumbnailPlaceholder, "0:00.00")
        var still = write(MediaContent(ref: "sha256:aa"), entry(.image, lengthMs: nil, fps: nil))
        XCTAssertEqual(still.setThumbnail(), .notVideo)
        XCTAssertFalse(still.thumbnailChanged)
    }

    /// Defaults…'s points are the item's defaults, the rest kept.
    func test_theDefaultsKeepEverythingButThePointsAndLoop() {
        var inspector = InOutInspector(defaults: entry(defaults: MediaDefaults(trimInMs: 2_002, gain: -3, grade: 2)))
        XCTAssertNil(inspector.type(.out, "40"))
        inspector.loop = true
        let made = inspector.defaults(from: MediaDefaults(trimInMs: 2_002, gain: -3, grade: 2))
        XCTAssertEqual(made, MediaDefaults(trimInMs: 2_002, trimOutMs: 40_006, loop: true, gain: -3, grade: 2))
    }
}
