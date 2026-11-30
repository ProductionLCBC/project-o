import XCTest
import OCore
import ODeckLink
@testable import OEngine

/// Spec 4 §10 — "Frames are scheduled two to three ahead on the card's stream
/// time"; Spec 1 §3 — an output's `format` names `rate: {num, den}`, the frame
/// rate, with `interlaced` beside it (Spec 4 §2 counts an interlaced output's
/// fields as twice that rate). The loopback test of 2026-11-22 showed a 1080i
/// output scheduled for two frame periods per frame: every frame shown twice,
/// at half rate.
/// The ticks a clock handed over, with the Mac time each arrived at.
final class TickLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(TickTime, MonotonicTime)] = []

    func add(_ time: TickTime, at: MonotonicTime) {
        lock.lock()
        entries.append((time, at))
        lock.unlock()
    }

    var all: [(TickTime, MonotonicTime)] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

final class DeckLinkScheduleTests: XCTestCase {
    private func format(_ width: Int, _ height: Int, _ num: Int, _ den: Int, interlaced: Bool) -> VideoFormat {
        VideoFormat(width: width, height: height, rate: FrameRate(num: num, den: den), interlaced: interlaced)
    }

    func testAnInterlacedFrameLastsOneFrameOfItsRate() {
        // 1080i59.94 is 30000/1001 frames a second, 60000/1001 fields.
        let i5994 = format(1920, 1080, 30000, 1001, interlaced: true)
        XCTAssertEqual(DeckLinkSink.streamTime(start: 0, frame: 1, rate: i5994.rate), 33_366_667)
        XCTAssertEqual(DeckLinkSink.frameDuration(frame: 0, rate: i5994.rate), 33_366_667)
        let i60 = format(1920, 1080, 30, 1, interlaced: true)
        XCTAssertEqual(DeckLinkSink.frameDuration(frame: 0, rate: i60.rate), 33_333_333)
        XCTAssertEqual(DeckLinkSink.streamTime(start: 0, frame: 30, rate: i60.rate), 1_000_000_000, "thirty frames of 1080i60 are one second")
    }

    func testAProgressiveFrameLastsOneFrame() {
        let p60 = format(1920, 1080, 60, 1, interlaced: false)
        XCTAssertEqual(DeckLinkSink.streamTime(start: 0, frame: 60, rate: p60.rate), 1_000_000_000)
        let p2997 = format(3840, 2160, 30000, 1001, interlaced: false)
        XCTAssertEqual(DeckLinkSink.streamTime(start: 0, frame: 30000, rate: p2997.rate), 1_001_000_000_000)
    }

    /// The stream times are computed from the frame count, so three hours (or
    /// three days) of 59.94 never drift off the card's frame grid.
    func testStreamTimesNeverDrift() {
        let rate = FrameRate(num: 60000, den: 1001)
        let start: Int64 = 123_456_789
        // Every 60000 frames is exactly 1001 seconds.
        for blocks in [1, 10, 648, 5_184] {
            let frame = Int64(blocks) * 60000
            XCTAssertEqual(DeckLinkSink.streamTime(start: start, frame: frame, rate: rate), start + Int64(blocks) * 1_001_000_000_000)
        }
        // Consecutive durations add up to the whole: no frame gained or lost.
        var sum: Int64 = 0
        for frame in Int64(0)..<60000 { sum += DeckLinkSink.frameDuration(frame: frame, rate: rate) }
        XCTAssertEqual(sum, 1_001_000_000_000)
        // Each duration is within a nanosecond of the exact 16 683 333.33.
        XCTAssertTrue((16_683_333...16_683_334).contains(DeckLinkSink.frameDuration(frame: 1, rate: rate)))
    }

    /// Spec 4 §10 — embedded audio "scheduled against the same stream time as
    /// the video": the audio lead is the video's, three frames, not six fields.
    func testTheAudioLeadIsThreeFramesInterlacedOrNot() {
        XCTAssertEqual(DeckLinkSink.audioLead(rate: FrameRate(num: 30000, den: 1001)), 100_100_000)
        XCTAssertEqual(DeckLinkSink.audioLead(rate: FrameRate(num: 60, den: 1)), 50_000_000)
    }

    // MARK: - What the sink sends each time it looks (the loopback runs of 2026-11-22)

    private func frame(_ tick: Int64, _ state: DeckLinkCandidate.State = .ready) -> DeckLinkCandidate {
        DeckLinkCandidate(tick: tick, state: state)
    }

    private let frameNs: Int64 = 16_666_667
    private func next(_ buffered: Int, slack: Int64? = 40_000_000, last: Int64?, _ candidates: [DeckLinkCandidate]) -> DeckLinkStep {
        DeckLinkSchedule.next(buffered: buffered, slackNs: slack, periodNs: frameNs, lastTick: last, candidates: candidates)
    }

    /// Spec 4 §10 — "scheduled two to three ahead": with three queued the sink waits.
    func testWithThreeQueuedTheSinkWaits() {
        XCTAssertEqual(next(3, last: 10, [frame(11)]), .wait)
    }

    func testTheNextFrameGoesOutOnceAndInTickOrder() {
        XCTAssertEqual(next(2, last: 10, [frame(11), frame(12)]), .schedule(tick: 11), "the older of two new frames first: none is skipped")
        XCTAssertEqual(next(2, last: 11, [frame(11), frame(12)]), .schedule(tick: 12))
        XCTAssertEqual(next(0, last: nil, [frame(4)]), .schedule(tick: 4), "the first frame")
        XCTAssertEqual(next(2, last: 20, [frame(22), frame(24)]), .schedule(tick: 22), "an output on every second tick")
    }

    /// The fault of the run of 2026-11-22: tick 6527 was drawn on time, its GPU
    /// work four milliseconds from done when the card took a frame, and the
    /// sink sent 6526 again, then went on to 6528. While the next empty slot
    /// is a frame or more away the sink waits for it.
    func testWhileTheNextSlotIsAFrameAwayTheSinkWaitsForAFrameStillOnTheGPU() {
        XCTAssertEqual(next(2, slack: 30_000_000, last: 6526, [frame(6526), frame(6527, .pending)]), .wait)
        XCTAssertEqual(next(2, slack: 30_000_000, last: 6526, [frame(6526)]), .wait, "nothing new yet, and the card has slack")
    }

    /// The runs of 2026-11-30 each began with their first frame shown twice:
    /// the card held one frame, two frames ahead, and the count alone said
    /// it was about to starve. Time says it isn't.
    func testAtTheStartOneFrameQueuedTwoAheadIsSlackEnough() {
        XCTAssertEqual(next(1, slack: 50_000_000, last: 0, [frame(0), frame(1, .pending)]), .wait)
    }

    /// Spec 4 §10 — "If the render thread misses a tick, the sink re-schedules
    /// the previous frame so the card never starves": only once the next empty
    /// slot is less than a frame away.
    func testWithLessThanAFrameLeftThePreviousFrameGoesAgain() {
        XCTAssertEqual(next(1, slack: 10_000_000, last: 6526, [frame(6526), frame(6527, .pending)]), .resend)
        XCTAssertEqual(next(2, slack: 16_000_000, last: 6526, [frame(6526)]), .resend, "two queued, but the next slot is under a frame away")
        XCTAssertEqual(next(0, slack: 2_000_000, last: 6526, [frame(6526)]), .resend)
        XCTAssertEqual(next(0, slack: 2_000_000, last: nil, [frame(0, .pending)]), .wait, "nothing to send again yet")
    }

    /// Without a reading of the stream clock the count stands in: two queued is slack.
    func testWithoutTheStreamClockTheCountDecides() {
        XCTAssertEqual(next(2, slack: nil, last: 10, [frame(11, .pending)]), .wait)
        XCTAssertEqual(next(1, slack: nil, last: 10, [frame(11, .pending)]), .resend)
    }

    /// A frame whose GPU work failed never goes out (Spec 4 §12); GPU work ends
    /// in order, so an older frame not done while a newer one is has gone.
    func testAFailedOrVanishedFrameIsPassedOver() {
        XCTAssertEqual(next(2, last: 10, [frame(11, .failed), frame(12)]), .schedule(tick: 12))
        XCTAssertEqual(next(2, last: 10, [frame(11, .pending), frame(12)]), .schedule(tick: 12))
        XCTAssertEqual(next(1, slack: 10_000_000, last: 10, [frame(11, .failed)]), .resend)
    }

    /// Spec 4 §2 — "a ring of three completed frames": the sink reads the two
    /// newest, older first, so a frame published while it waited isn't skipped.
    func testTheRingGivesItsTwoNewestFramesOlderFirst() {
        let ring = FrameRing()
        func publish(_ tick: Int64) {
            ring.publish(CompletedFrame(tick: tick, stack: TextureHandle(rawValue: 1), second: .none, mix: 0, destination: Int(tick % 3),
                                        receipt: EncodeReceipt(tick: tick, token: tick)))
        }
        XCTAssertNil(ring.newestTwo.newer)
        publish(0)
        XCTAssertNil(ring.newestTwo.older)
        XCTAssertEqual(ring.newestTwo.newer?.tick, 0)
        publish(1)
        publish(2)
        XCTAssertEqual(ring.newestTwo.older?.tick, 1)
        XCTAssertEqual(ring.newestTwo.newer?.tick, 2)
        publish(4)
        publish(6)
        XCTAssertEqual(ring.newestTwo.older?.tick, 4, "an output on every second tick")
        XCTAssertEqual(ring.newestTwo.newer?.tick, 6)
    }

    // MARK: - Never a slot in the stream's past (fault 7: the card dropped or showed late the run's first seven frames)

    func testASlotPastOrUnderHalfAFrameAwayMovesOnToTwoFramesAhead() {
        let rate = FrameRate(num: 60, den: 1)
        // Playback started at stream time 1 s; the first frame is ready 120 ms later.
        let start: Int64 = 1_000_000_000
        let now: Int64 = 1_120_000_000
        let moved = DeckLinkSchedule.catchUp(frame: 0, start: start, streamNow: now, rate: rate)
        XCTAssertGreaterThanOrEqual(DeckLinkSink.streamTime(start: start, frame: moved, rate: rate), now + 2 * 16_666_667 - 1)
        XCTAssertLessThan(DeckLinkSink.streamTime(start: start, frame: moved - 1, rate: rate), now + 2 * 16_666_667)
        XCTAssertEqual(moved, 10)
    }

    func testASlotStillAheadStays() {
        let rate = FrameRate(num: 30000, den: 1001)
        let start: Int64 = 0
        let slot = DeckLinkSink.streamTime(start: start, frame: 500, rate: rate)
        XCTAssertEqual(DeckLinkSchedule.catchUp(frame: 500, start: start, streamNow: slot - 40_000_000, rate: rate), 500, "more than a frame ahead")
        XCTAssertEqual(DeckLinkSchedule.catchUp(frame: 500, start: start, streamNow: slot - 20_000_000, rate: rate), 500,
                       "under a frame ahead: the slot the previous frame is sent again into")
        XCTAssertEqual(DeckLinkSchedule.catchUp(frame: 500, start: start, streamNow: slot - 16_683_334, rate: rate), 500, "half a frame ahead")
        XCTAssertGreaterThan(DeckLinkSchedule.catchUp(frame: 500, start: start, streamNow: slot - 10_000_000, rate: rate), 500, "under half a frame")
    }

    func testCatchingUpAfterDaysStaysExact() {
        let rate = FrameRate(num: 60000, den: 1001)
        let threeDays: Int64 = 3 * 86_400 * 1_000_000_000
        let moved = DeckLinkSchedule.catchUp(frame: 0, start: 0, streamNow: threeDays, rate: rate)
        XCTAssertGreaterThanOrEqual(DeckLinkSink.streamTime(start: 0, frame: moved, rate: rate), threeDays + 2 * 16_683_333)
        XCTAssertLessThan(DeckLinkSink.streamTime(start: 0, frame: moved - 1, rate: rate), threeDays + 2 * 16_683_334)
    }

    // MARK: - Engine time stays the Mac's (fault 6)

    /// Spec 4 §2 — "All engine time is monotonic (mach absolute time)": the
    /// card's clock paces the ticks, and each tick's reference is the Mac time
    /// of the card's frame boundary, not the card's own count. In the run of
    /// 2026-11-22 the card's time stood in for it, and the watchdog read the
    /// Mac's uptime as a stall of the control thread 1,863 times.
    func testTheCardsTicksCarryMacTime() throws {
        let offset: Int64 = 500_000_000_000   // the card's clock reads 500 s behind the Mac's
        let clock = DeckLinkClock(device: nil, cardTime: { MonotonicClock.now().nanoseconds - offset })
        XCTAssertLessThan(abs(clock.now().nanoseconds - MonotonicClock.now().nanoseconds), 50_000_000)
        let got = expectation(description: "five ticks")
        got.expectedFulfillmentCount = 5
        let ticks = TickLog()
        clock.start(rate: FrameRate(num: 60, den: 1)) { time in
            ticks.add(time, at: MonotonicClock.now())
            got.fulfill()
        }
        wait(for: [got], timeout: 5)
        clock.stop()
        for (time, at) in ticks.all.prefix(5) {
            XCTAssertLessThan(abs(at.nanoseconds - time.reference.nanoseconds), 100_000_000, "tick \(time.tick)'s reference is Mac time")
        }
    }

    func testACardBoundaryMapsToTheMacTimeItFellOn() {
        XCTAssertEqual(DeckLinkClock.macTime(ofCard: 1_000, cardNow: 1_300, macNow: 9_000_300), 9_000_000)
    }

    /// Spec 4 §13 — "present latency (tick to ... scheduled slot)", on one
    /// axis: from the tick's reference to now on the Mac's clock, then from
    /// now to the slot on the card's stream clock. Never negative.
    func testTheLatencyRunsFromTheTickToTheSlot() {
        XCTAssertEqual(DeckLinkSink.presentLatency(slotNs: 5_050_000_000, streamNowNs: 5_030_000_000, macNowNs: 70_005_000_000, referenceNs: 70_000_000_000),
                       25_000_000)
        XCTAssertEqual(DeckLinkSink.presentLatency(slotNs: 5_050_000_000, streamNowNs: 5_030_000_000, macNowNs: 70_005_000_000, referenceNs: 0),
                       20_000_000, "no reference: from now")
        XCTAssertEqual(DeckLinkSink.presentLatency(slotNs: 100, streamNowNs: 500, macNowNs: 10, referenceNs: 10), 0)
    }

    /// Spec 4 §11 — "SDI embedded audio ... scheduled against the DeckLink
    /// stream time ... so embedded audio and the picture share one clock":
    /// the feed renders as far ahead as the picture is, the sink's measured
    /// tick-to-slot latency and the tick a plan is built ahead of its frame,
    /// so the sound of a media time plays as the frame showing it does. The
    /// clapper runs of 2026-11-30 had the sound late by up to 55 ms when the
    /// feed kept a fixed three frames.
    func testTheAudioLeadFollowsThePicturesLatency() {
        let p60 = FrameRate(num: 60, den: 1)
        XCTAssertEqual(DeckLinkSink.audioLead(measuredLatencyNs: 0, masterTickNs: 16_666_667, rate: p60), 50_000_000,
                       "before a frame has gone out: three frames")
        XCTAssertEqual(DeckLinkSink.audioLead(measuredLatencyNs: 28_870_000, masterTickNs: 16_666_667, rate: p60), 45_536_667)
        let p30 = FrameRate(num: 30, den: 1)
        XCTAssertEqual(DeckLinkSink.audioLead(measuredLatencyNs: 56_390_000, masterTickNs: 16_666_667, rate: p30), 73_056_667,
                       "a 30p output on a 60 Hz tick: one tick, not one frame")
        XCTAssertEqual(DeckLinkSink.audioLead(measuredLatencyNs: 900_000_000, masterTickNs: 16_666_667, rate: p60), 100_000_000,
                       "never more than six frames")
        let i60 = FrameRate(num: 30, den: 1)
        XCTAssertEqual(DeckLinkSink.audioLead(measuredLatencyNs: 60_400_000, masterTickNs: 16_666_667, rate: i60, interlaced: true), 93_733_333,
                       "1080i60: a field more, for the first field woven from the tick before")
    }

    /// Spec 10 §3, the `devices` query — a port's modes as `{num, den}` in
    /// lowest terms, the form outputs.json holds (`{num: 30, den: 1}`), not the
    /// card's own `30000/1000`.
    func testAPortsModesAreInLowestTerms() {
        let mode = odl_mode_t(width: 1920, height: 1080, rate_num: 30000, rate_den: 1000, interlaced: true)
        XCTAssertEqual(SystemDevices.format(of: mode), VideoFormat(width: 1920, height: 1080, rate: FrameRate(num: 30, den: 1), interlaced: true))
        let fractional = odl_mode_t(width: 3840, height: 2160, rate_num: 30000, rate_den: 1001, interlaced: false)
        XCTAssertEqual(SystemDevices.format(of: fractional).rate, FrameRate(num: 30000, den: 1001))
        let p60 = odl_mode_t(width: 1920, height: 1080, rate_num: 60000, rate_den: 1000, interlaced: false)
        XCTAssertEqual(SystemDevices.format(of: p60).rate, FrameRate(num: 60, den: 1))
    }
}
