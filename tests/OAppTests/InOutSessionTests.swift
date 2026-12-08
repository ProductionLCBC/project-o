import XCTest
import OCore
@testable import OApp

/// Spec 11 §4 as corrected 2026-12-07 (Area 26), "Frames from the engine" — "`render` (§3) with `subject.kind` `grade`,
/// `grade` null and `atMs`, on the canvas `trim`, at the picture's width in pixels ... One request is out at a time:
/// while it is, the newest head position waits and goes when it comes back, so a drag queues nothing ...; an answer for
/// an older position than the one shown is dropped."
@MainActor
final class InOutSessionTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig
    static let mountains = "sha256:" + String(repeating: "9f2c6a1b", count: 8)
    static let cross = "sha256:eb6384847a49f7a4ef82aedb9e2019080777b8be748690c33d91bba67c32a3d2"

    func session(_ rig: Rig, _ ref: String, defaults: Bool = false) throws -> InOutSession {
        let entry = try XCTUnwrap(rig.store.media.first { $0.id == ref }?.entry)
        let inspector = defaults ? InOutInspector(defaults: entry) : InOutInspector(write: MediaContent(ref: ref), entry: entry)
        return InOutSession(inspector: inspector, model: rig.model, pixels: 960)
    }

    func asked(_ rig: Rig) -> [[String: JSONValue]] {
        rig.sent.filter { $0.fields["what"] == .string("render") }.map(\.fields)
    }

    func lastAsk(_ rig: Rig) throws -> Int {
        try XCTUnwrap(rig.sent.lastIndex { $0.fields["what"] == .string("render") })
    }

    func test_aVideosFrameIsAskedOneAtATimeTheNewestWaiting() throws {
        let rig = try Rig()
        let session = try session(rig, Self.mountains)
        session.start()
        // Mountains: 29.97 frames a second, its default In 1.5 s: the head on frame 45, which starts at 1501.5 ms.
        XCTAssertEqual(asked(rig).count, 1)
        let first = try XCTUnwrap(asked(rig).first)
        XCTAssertEqual(first["canvas"], .string("trim"))
        XCTAssertEqual(first["width"], .number(960))
        XCTAssertEqual(first["subject"], .object(["kind": .string("grade"), "grade": .null, "media": .string(Self.mountains), "atMs": .number(1_502)]))
        // A drag while it is out: nothing more is sent.
        _ = session.change { $0.moveHead(to: 10_000); return nil }
        _ = session.change { $0.moveHead(to: 20_000); return nil }
        XCTAssertEqual(asked(rig).count, 1, "one out at a time")
        rig.answers[try lastAsk(rig)](.answer(["file": .string("thumbnails/render/c1-trim-1.png"), "width": .number(960), "height": .number(540),
                                               "frameMs": .number(1501.5), "nextFrameMs": .number(1535.0)]))
        XCTAssertEqual(session.picture?.file, "thumbnails/render/c1-trim-1.png", "the picture as it comes, though the head has moved on")
        XCTAssertNil(session.inspector.frame, "its times are the old position's")
        XCTAssertEqual(asked(rig).count, 2, "the newest position goes")
        XCTAssertEqual(asked(rig).last?["subject"]?.objectValue?["atMs"], .number(Double(session.inspector.headMs)))
        rig.answers[try lastAsk(rig)](.answer(["file": .string("thumbnails/render/c1-trim-2.png"), "width": .number(960), "height": .number(540),
                                               "frameMs": .number(19_986.633), "nextFrameMs": .number(20_020.0)]))
        XCTAssertEqual(session.inspector.frame, InOutInspector.Span(startMs: 19_986.633, nextMs: 20_020))
        XCTAssertEqual(asked(rig).count, 2, "nothing waits")
        // A superseded answer leaves the picture as it was.
        _ = session.change { $0.step(frames: 1); return nil }
        rig.answers[try lastAsk(rig)](.answer(["superseded": .bool(true)]))
        XCTAssertEqual(session.picture?.file, "thumbnails/render/c1-trim-2.png")
    }

    /// "A still shows itself, asked for once"; audio asks nothing; Defaults… asks as the content popover does.
    func test_aStillIsAskedOnceAndAudioNever() throws {
        let rig = try Rig()
        let still = try session(rig, Self.cross, defaults: true)
        still.start()
        still.start()
        XCTAssertEqual(asked(rig).count, 1)
        XCTAssertEqual(asked(rig).first?["subject"], .object(["kind": .string("grade"), "grade": .null, "media": .string(Self.cross)]))
        var audioEntry = try XCTUnwrap(rig.store.media.first { $0.id == Self.cross }?.entry)
        audioEntry.kind = .audio
        audioEntry.durationMs = 30_000
        let audio = InOutSession(inspector: InOutInspector(write: MediaContent(ref: Self.cross), entry: audioEntry), model: rig.model, pixels: 960)
        audio.start()
        _ = audio.change { $0.moveHead(to: 5_000); return nil }
        XCTAssertEqual(asked(rig).count, 1, "no picture for audio")
    }

    /// "another item picked starting without the last one's trim"; an answer for the item before is dropped.
    func test_anotherItemStartsCleanAndTheLastOnesAnswerIsDropped() throws {
        let rig = try Rig()
        let session = try session(rig, Self.mountains)
        session.start()
        let index = try lastAsk(rig)
        let cross = try XCTUnwrap(rig.store.media.first { $0.id == Self.cross }?.entry)
        session.pick(cross)
        XCTAssertEqual(session.inspector.media, MediaContent(ref: Self.cross))
        XCTAssertNil(session.picture)
        rig.answers[index](.answer(["file": .string("thumbnails/render/c1-trim-1.png"), "width": .number(960), "height": .number(540)]))
        XCTAssertNil(session.picture, "the mountains' frame isn't the cross's")
        XCTAssertEqual(asked(rig).count, 2, "the cross asked for once its turn came")
        XCTAssertEqual(asked(rig).last?["subject"]?.objectValue?["media"], .string(Self.cross))
    }
}
