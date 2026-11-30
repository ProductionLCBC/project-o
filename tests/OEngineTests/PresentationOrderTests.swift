import XCTest
@testable import OEngine

/// Spec 4 §6, the frame queue — decoded frames go to the queue in presentation
/// order whatever order the file stores them in. No decoder here: each sample
/// is "decoded" into its own presentation time, as VideoToolbox does, in the
/// file's order. Runs everywhere, hosted CI included.
final class PresentationOrderTests: XCTestCase {
    /// A sample as the demuxer gives it: shown at `pts`, decoded at `dts` (ms).
    typealias Sample = (pts: Double, dts: Double?)

    /// Feed `samples` in order, as the decode loop does, and return what is handed on, the most held at once and the drops.
    func run(_ samples: [Sample], leadMs: Double = 0) -> (handedOn: [Double], mostHeld: Int, dropped: Int) {
        var order = PresentationOrder<Double>(leadMs: leadMs)
        var handedOn: [Double] = []
        var mostHeld = 0
        for sample in samples {
            order.read(presentationMs: sample.pts, decodeMs: sample.dts)
            order.hold(sample.pts, at: sample.pts)
            mostHeld = max(mostHeld, order.heldCount)
            while let frame = order.next() { handedOn.append(frame) }
        }
        while let frame = order.drain() { handedOn.append(frame) }
        return (handedOn, mostHeld, order.dropped)
    }

    /// An I P B B pattern: each P stored before the two B-frames shown ahead of it, at 30 fps, decode times one frame
    /// behind (the usual non-negative composition offsets, as in Adam's backgrounds and the test clips).
    func ibbp(gops: Int) -> [Sample] {
        let frame = 1000.0 / 30
        var samples: [Sample] = [(0, -frame)]
        var dts = 0.0
        for group in 0..<gops {
            let p = Double(group * 3 + 3) * frame
            for pts in [p, p - 2 * frame, p - frame] {
                samples.append((pts, dts))
                dts += frame
            }
        }
        return samples
    }

    func test_framesStoredOutOfOrderAreHandedOnInPresentationOrder() {
        let samples = ibbp(gops: 20)
        XCTAssertNotEqual(samples.map(\.pts), samples.map(\.pts).sorted(), "the file stores them out of order")
        let (handedOn, mostHeld, dropped) = run(samples)
        XCTAssertEqual(handedOn, samples.map(\.pts).sorted())
        XCTAssertEqual(dropped, 0)
        XCTAssertLessThanOrEqual(mostHeld, 3, "a P-frame and its two B-frames at most")
    }

    /// Adam's message video (HEVC, 59.94 fps), its first 25 samples as AVAssetReader gives them, on the media's own
    /// times: some are shown up to two frames before their decode time (sample 14: shown at 367.03, decoded at 400.40).
    func test_aFileWhoseSamplesShowBeforeTheirDecodeTimeStaysInOrder() {
        let mvf: [Sample] = [
            (16.68, 0.00), (83.42, 33.37), (50.05, 50.05), (150.15, 100.10), (116.78, 116.78), (216.88, 166.83),
            (183.52, 183.52), (283.62, 233.57), (250.25, 250.25), (350.35, 300.30), (316.98, 316.98), (333.67, 350.35),
            (417.08, 367.03), (383.72, 383.72), (367.03, 400.40), (400.40, 417.08), (483.82, 433.77), (450.45, 450.45),
            (433.77, 467.13), (467.13, 483.82), (517.18, 500.50), (500.50, 517.18), (583.92, 533.87), (550.55, 550.55),
            (533.87, 567.23),
        ]
        let (handedOn, mostHeld, dropped) = run(mvf)
        XCTAssertEqual(dropped, 0, "nothing lost")
        XCTAssertEqual(handedOn, mvf.map(\.pts).sorted(), "every frame, in presentation order")
        XCTAssertLessThanOrEqual(mostHeld, 4)
    }

    /// What Apple's encoder writes with B-frames (the 60 fps test clip, its first samples): the fourth is shown two
    /// frames before its decode time, in the first group of frames. Learned only on the way, the lead comes too late
    /// for it; the file's lead, read from its sample table before the first sample, keeps every frame.
    func test_theFilesLeadKeepsAFrameShownBeforeItsDecodeTimeInTheFirstGroup() {
        let frame = 1000.0 / 60
        let apple: [Sample] = [(0, 0), (4 * frame, frame), (2 * frame, 2 * frame), (frame, 3 * frame), (3 * frame, 4 * frame),
                               (6 * frame, 5 * frame), (5 * frame, 6 * frame), (8 * frame, 7 * frame), (7 * frame, 8 * frame)]
        let learned = run(apple)
        XCTAssertEqual(learned.dropped, 1, "learned on the way, the lead arrives a sample late and frame 1 is dropped")
        XCTAssertEqual(learned.handedOn, learned.handedOn.sorted(), "even then, nothing goes out of order")
        let known = run(apple, leadMs: 2 * frame)
        XCTAssertEqual(known.dropped, 0)
        XCTAssertEqual(known.handedOn, apple.map(\.pts).sorted())
    }

    func test_aFrameIsHeldUntilNothingStillToComeIsShownBeforeIt() {
        var order = PresentationOrder<Double>()
        let frame = 1000.0 / 30
        // I at 0, then P at 3, stored before the B-frames at 1 and 2.
        order.read(presentationMs: 0, decodeMs: -frame)
        order.hold(0, at: 0)
        XCTAssertNil(order.next(), "the decoder has read no further than a frame before the I-frame's time")
        order.read(presentationMs: 3 * frame, decodeMs: 0)
        order.hold(3 * frame, at: 3 * frame)
        XCTAssertEqual(order.next(), 0, "decoded through 0: nothing still to come is shown before the I-frame")
        XCTAssertNil(order.next(), "the P-frame waits: B-frames shown before it are still to come")
        order.read(presentationMs: frame, decodeMs: frame)
        order.hold(frame, at: frame)
        XCTAssertEqual(order.next(), frame)
        XCTAssertNil(order.next())
        order.read(presentationMs: 2 * frame, decodeMs: 2 * frame)
        order.hold(2 * frame, at: 2 * frame)
        XCTAssertEqual(order.next(), 2 * frame)
        XCTAssertNil(order.next(), "the P-frame still waits for a decode time at its own")
        XCTAssertEqual(order.drain(), 3 * frame, "at the end of the reader it goes on")
        XCTAssertNil(order.drain())
    }

    func test_withoutDecodeTimesFramesGoOnAsTheyCome() {
        let inOrder: [Sample] = (0..<10).map { (Double($0) * 40, nil) }
        let (handedOn, mostHeld, dropped) = run(inOrder)
        XCTAssertEqual(handedOn, inOrder.map(\.pts))
        XCTAssertEqual(mostHeld, 1, "nothing held back")
        XCTAssertEqual(dropped, 0)
    }

    /// A guard, whatever a file does: a frame shown before one already handed on is dropped and counted, never pushed
    /// out of order (here, B-frames in a file that gives no decode times).
    func test_aFrameEarlierThanOneHandedOnIsDropped() {
        let samples: [Sample] = [(0, nil), (100, nil), (33, nil), (67, nil), (133, nil)]
        let (handedOn, _, dropped) = run(samples)
        XCTAssertEqual(handedOn, [0, 100, 133])
        XCTAssertEqual(dropped, 2)
    }

    func test_noMoreThanSixteenFramesAreHeld() {
        // Decode times that never catch up: the guard hands the earliest on past sixteen held.
        let samples: [Sample] = (0..<40).map { (Double($0) * 10, -1000) }
        let (handedOn, mostHeld, dropped) = run(samples)
        XCTAssertEqual(mostHeld, PresentationOrder<Double>.mostHeld + 1)
        XCTAssertEqual(handedOn, samples.map(\.pts))
        XCTAssertEqual(dropped, 0)
    }

    /// Spec 4 §6, Loops and End of media — the reader may stop at the out point only once nothing still to come is shown
    /// before it; frames it held are drained then, in order.
    func test_theReaderStopsAtAnOutPointOnlyOnceNothingBeforeItIsStillToCome() {
        let frame = 1000.0 / 30
        var order = PresentationOrder<Double>()
        let out = 3 * frame
        order.read(presentationMs: 3 * frame, decodeMs: 0)   // the P-frame at the out point, stored before its B-frames
        XCTAssertFalse(order.nothingStillToComeBefore(out), "the B-frames before the out point are still to come")
        order.read(presentationMs: frame, decodeMs: frame)
        order.read(presentationMs: 2 * frame, decodeMs: 2 * frame)
        XCTAssertFalse(order.nothingStillToComeBefore(out))
        order.read(presentationMs: 6 * frame, decodeMs: 3 * frame)
        XCTAssertTrue(order.nothingStillToComeBefore(out), "decoded through the out point: all that is left is shown after it")
    }

    /// Spec 4 §6, Loops — a new pass's reader starts its decode times again.
    func test_aNewReaderStartsItsDecodeTimesAgain() {
        var order = PresentationOrder<Double>()
        order.read(presentationMs: 2000, decodeMs: 2000)
        XCTAssertTrue(order.nothingStillToComeBefore(1500))
        order.newReader()
        XCTAssertFalse(order.nothingStillToComeBefore(1500), "the next pass has read nothing yet")
    }
}
