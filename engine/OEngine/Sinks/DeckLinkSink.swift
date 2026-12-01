// OEngine — Spec 4 §10, the DeckLink sink; Spec 4 §2, the DeckLink clock.
// Both talk to the card only through the C face of the ODeckLink module.

import Foundation
import Metal
import ODeckLink
import OCore
import Synchronization

/// Spec 4 §10 — the v210 frame ring the card reads by DMA: "an MTLBuffer with
/// shared storage that the card reads by DMA through a custom frame buffer
/// object, so the only CPU involvement is scheduling." Three buffers, one per
/// slot of the output's ring.
public final class V210Buffers: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let rowBytes: Int
    public let buffers: [MTLBuffer]

    public init?(device: MTLDevice, width: Int, height: Int) {
        self.width = width
        self.height = height
        rowBytes = ((width + 47) / 48) * 128
        var buffers: [MTLBuffer] = []
        for slot in 0..<FrameRing.depth {
            guard let buffer = device.makeBuffer(length: rowBytes * height, options: .storageModeShared) else { return nil }
            buffer.label = "v210 slot \(slot)"
            buffers.append(buffer)
        }
        self.buffers = buffers
    }

    public func buffer(forSlot slot: Int) -> MTLBuffer { buffers[((slot % FrameRing.depth) + FrameRing.depth) % FrameRing.depth] }
}

/// Spec 4 §2 — "The DeckLink hardware clock, locked to reference" or
/// "free-running". A timer thread paces itself on the card's hardware clock;
/// "All engine time is monotonic (mach absolute time)", so each tick's
/// reference is the Mac time of the card's frame boundary, as the display
/// link's is its vsync's (the loopback run of 2026-11-22 found the card's own
/// count standing in for it, and the watchdog reading the Mac's uptime as a
/// stall).
public final class DeckLinkClock: MasterClock, @unchecked Sendable {
    public let name = "decklink"
    public static let timeScale: Int64 = 1_000_000_000
    private let device: OpaquePointer?
    private let cardTime: (@Sendable () -> Int64?)?
    private var thread: Thread?
    private let running = Atomic<Bool>(false)

    /// `cardTime` stands in for the card's hardware clock in the tests.
    init(device: OpaquePointer?, cardTime: (@Sendable () -> Int64?)? = nil) {
        self.device = device
        self.cardTime = cardTime
    }

    /// Spec 4 §2 — engine time, the Mac's monotonic clock.
    public func now() -> MonotonicTime { MonotonicClock.now() }

    /// The card's hardware reference time in nanoseconds, or nil when the
    /// card does not answer; the stream time embedded audio is scheduled on.
    public func hardwareNow() -> Int64? {
        if let cardTime { return cardTime() }
        var time: Int64 = 0
        var ticksPerFrame: Int64 = 0
        guard let device, odl_hardware_time(device, DeckLinkClock.timeScale, &time, &ticksPerFrame) == ODL_OK else { return nil }
        return time
    }

    /// The Mac time a card time `cardTarget` fell on, from a reading of both
    /// clocks taken together.
    public static func macTime(ofCard cardTarget: Int64, cardNow: Int64, macNow: Int64) -> Int64 {
        macNow - (cardNow - cardTarget)
    }

    /// Spec 4 §10 — "Reference lock status is read from the card and reported".
    public var referenceLocked: Bool {
        var locked = false
        guard let device, odl_reference_locked(device, &locked) == ODL_OK else { return false }
        return locked
    }

    public func start(rate: FrameRate, handler: @escaping @Sendable (TickTime) -> Void) {
        guard let first = hardwareNow(), !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let period = rate.nanosecondsPerFrame
        let thread = Thread { [self] in
            RealtimeThread.promote(periodNs: period)
            var tick: Int64 = 0
            var target = first + period
            while running.load(ordering: .relaxed) {
                // Sleep on the Mac's clock until the card's next frame boundary, then read the card.
                guard let card = hardwareNow() else {
                    // Spec 4 §2 — no reading, no tick: the scheduler falls back within a second.
                    RealtimeThread.sleep(until: MonotonicClock.now().nanoseconds + period)
                    continue
                }
                RealtimeThread.sleep(until: MonotonicClock.now().nanoseconds + max(0, target - card))
                guard running.load(ordering: .relaxed), let cardAt = hardwareNow() else { continue }
                let macAt = MonotonicClock.now()
                let reference = MonotonicTime(nanoseconds: DeckLinkClock.macTime(ofCard: target, cardNow: cardAt, macNow: macAt.nanoseconds))
                autoreleasepool { handler(TickTime(tick: tick, reference: reference, wake: macAt)) }
                tick += 1
                target += period
                if cardAt > target + period { target = cardAt + period }
            }
        }
        thread.name = "o.engine.clock.decklink"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    public func stop() {
        running.store(false, ordering: .releasing)
        thread = nil
    }
}

/// Spec 4 §10 — "DeckLink sink. The output is enabled in the configured mode
/// with 10-bit YUV (v210) frames, in the output's color range (limited by
/// default, Spec 1 §3), Rec.709. ... Frames are
/// scheduled two to three ahead on the card's stream time; the completion
/// callback reports completed, displayedLate, dropped or flushed per frame
/// and those feed the metrics. If the render thread misses a tick, the sink
/// re-schedules the previous frame so the card never starves."
///
/// Spec 4 §12 — "DeckLink card unplugged or mode unsupported: Pause that sink;
/// if it was the master clock, fall back per section 2 within one second;
/// resume when available." Without the SDK (the stub) the card is
/// unavailable from the start and the sink stays paused.
public final class DeckLinkSink: OutputSink, @unchecked Sendable {
    public enum Phase: Equatable, Sendable { case stopped, unavailable, running, paused }

    public let output: Int
    /// Spec 4 §10 — v210, woven when the mode is interlaced.
    public var encode: EncodeKind { format.interlaced ? .v210Interlaced : .v210 }
    public let ring = FrameRing()
    public let presents = PresentRing()
    public let persistentID: String
    public let format: VideoFormat
    public let audioChannels: Int
    private let backend: MetalBackend
    private let log: EngineLog
    private let lastPresentNs = Atomic<Int64>(0)
    private let lock = NSLock()
    private var phase = Phase.stopped
    private var device: OpaquePointer?
    private var thread: Thread?
    private let running = Atomic<Bool>(false)
    public private(set) var buffers: V210Buffers?

    /// Spec 4 §13 — "the readback buffers' bytes": the v210 ring the card
    /// reads, once the output is running; zero before.
    public var readbackBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return buffers?.buffers.reduce(0) { $0 + $1.length } ?? 0
    }

    private var streamTime: Int64 = 0
    private var dropsSinceStart: Int64 = 0
    /// Spec 4 §13 — the latest tick-to-slot latency of a new frame, for the embedded audio's lead.
    private let measuredLatencyNs = Atomic<Int64>(0)
    private let masterTick = Atomic<Int64>(FrameRate(num: 60, den: 1).nanosecondsPerFrame)
    /// Spec 4 §2 — the engine's master tick, set by the engine before the sink starts.
    public var masterTickNs: Int64 {
        get { masterTick.load(ordering: .relaxed) }
        set { masterTick.store(newValue, ordering: .relaxed) }
    }
    public private(set) var clock: DeckLinkClock?

    /// Spec 4 §13 — "present latency (tick to ... scheduled slot)": from the
    /// tick's reference to now on the Mac's clock (every tick's reference is
    /// Mac time, Spec 4 §2), then from now to the slot on the card's stream
    /// clock. Without a reference, from now. Never negative.
    public static func presentLatency(slotNs: Int64, streamNowNs: Int64, macNowNs: Int64, referenceNs: Int64) -> Int64 {
        let sinceTick = referenceNs > 0 ? max(0, macNowNs - referenceNs) : 0
        return max(0, slotNs - streamNowNs + sinceTick)
    }

    /// Spec 4 §10 — where playback is on the card's stream clock; nil while it isn't running.
    func streamNow() -> Int64? {
        guard let device else { return nil }
        var time: Int64 = 0
        return odl_stream_time(device, DeckLinkClock.timeScale, &time) == ODL_OK ? time : nil
    }

    public init(output: Int, persistentID: String, format: VideoFormat, audioChannels: Int, backend: MetalBackend, log: EngineLog) {
        self.output = output
        self.persistentID = persistentID
        self.format = format
        self.audioChannels = audioChannels
        self.backend = backend
        self.log = log
    }

    public var lastPresent: MonotonicTime { MonotonicTime(nanoseconds: lastPresentNs.load(ordering: .acquiring)) }

    public var currentPhase: Phase {
        lock.lock()
        defer { lock.unlock() }
        return phase
    }

    /// Spec 10 §3 — the output's state as the `outputs` topic reports it: a
    /// card that was never there is `absent`, one that went is `paused`.
    public var standing: OutputStanding {
        switch currentPhase {
        case .running: return .presenting
        case .paused: return .paused
        case .stopped, .unavailable: return .absent
        }
    }

    public static var sdkAvailable: Bool { odl_sdk_available() }

    // MARK: - Stream times (Spec 4 §10)

    /// Spec 4 §10 — "Frames are scheduled two to three ahead on the card's
    /// stream time": the stream time of the output's frame number `frame`,
    /// `start` plus that many frames of `rate`, in nanoseconds. Spec 1 §3 — an
    /// output's `rate` is its frame rate, interlaced or not (Spec 4 §2 counts
    /// an interlaced output's fields at twice it), so a 1080i frame lasts one
    /// frame of its rate, not two. Computed from the frame count and rounded
    /// once, so a long run never drifts off the card's frame grid.
    public static func streamTime(start: Int64, frame: Int64, rate: FrameRate) -> Int64 {
        let num = Int64(max(1, rate.num))
        let den = Int64(max(1, rate.den))
        let whole = frame / num
        let part = frame % num
        return start + whole * 1_000_000_000 * den + (part * 1_000_000_000 * den + num / 2) / num
    }

    /// Spec 4 §10 — how long the card shows the output's frame `frame`: the
    /// gap to the next frame's stream time, so consecutive frames tile the
    /// stream exactly.
    public static func frameDuration(frame: Int64, rate: FrameRate) -> Int64 {
        streamTime(start: 0, frame: frame + 1, rate: rate) - streamTime(start: 0, frame: frame, rate: rate)
    }

    /// Spec 4 §10 — embedded audio "scheduled against the same stream time as
    /// the video": three frames, the depth the sink schedules video ahead,
    /// before the sink has measured the picture's latency.
    public static func audioLead(rate: FrameRate) -> Int64 {
        streamTime(start: 0, frame: 3, rate: rate)
    }

    /// Spec 4 §11 — "so embedded audio and the picture share one clock": how
    /// far ahead of the stream's now the feed renders. An instance's media time
    /// is that of the samples rendered (Spec 4 §11), and the frame built from
    /// it goes out a tick later (the plan for tick N + 1 is built at tick N,
    /// Spec 4 §3) and `measuredLatencyNs` after its tick (Spec 4 §13), so the
    /// sound of a media time plays as the frame showing it does when the feed
    /// is that far ahead. A woven frame (Spec 4 §10) goes out first field
    /// first, and that field is the previous tick's, a field older than the
    /// frame's tick: one field more (the 1080i clapper run of 2026-11-30 had
    /// the sound 23 ms early without it). Three frames until measured; one
    /// frame to six.
    public static func audioLead(measuredLatencyNs: Int64, masterTickNs: Int64, rate: FrameRate, interlaced: Bool = false) -> Int64 {
        guard measuredLatencyNs > 0 else { return audioLead(rate: rate) }
        let frame = frameDuration(frame: 0, rate: rate)
        let firstField = interlaced ? frame / 2 : 0
        return min(max(measuredLatencyNs + masterTickNs + firstField, frame), streamTime(start: 0, frame: 6, rate: rate))
    }

    // MARK: - Lifecycle

    /// Opens the card. An unavailable card does not throw: the sink pauses
    /// and the engine runs on (Spec 4 §12).
    public func start() throws {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        var opened: OpaquePointer?
        let status = odl_open(persistentID, &opened)
        guard status == ODL_OK, let opened else {
            setPhase(.unavailable)
            log.error("DeckLink output \(output) (\(persistentID)) unavailable: \(DeckLinkSink.describe(status)); the sink is paused")
            return
        }
        device = opened
        let mode = odl_mode_t(width: Int32(format.width), height: Int32(format.height), rate_num: Int32(format.rate.num),
                              rate_den: Int32(format.rate.den), interlaced: format.interlaced)
        let enabled = odl_enable_output(opened, mode, ODL_PIXEL_V210, odl_audio_config_t(channel_count: Int32(audioChannels)))
        guard enabled == ODL_OK else {
            setPhase(.unavailable)
            log.error("DeckLink output \(output): mode \(format.width)x\(format.height) refused: \(DeckLinkSink.describe(enabled))")
            return
        }
        guard let buffers = V210Buffers(device: backend.device, width: format.width, height: format.height) else {
            setPhase(.unavailable)
            log.error("DeckLink output \(output): cannot allocate the v210 ring")
            return
        }
        self.buffers = buffers
        backend.registerV210(output: output, buffers: buffers, encode: encode)
        let context = Unmanaged.passUnretained(self).toOpaque()
        odl_set_callbacks(opened, { context, frameContext, result in
            guard let context else { return }
            Unmanaged<DeckLinkSink>.fromOpaque(context).takeUnretainedValue().frameCompleted(frameContext, result)
        }, { context in
            guard let context else { return }
            Unmanaged<DeckLinkSink>.fromOpaque(context).takeUnretainedValue().playbackStopped()
        }, context)
        clock = DeckLinkClock(device: opened)
        // Stream time starts at the card's hardware time, the axis the embedded audio is scheduled on (Spec 4 §11).
        streamTime = clock?.hardwareNow() ?? 0
        guard odl_start_playback(opened, streamTime, DeckLinkClock.timeScale) == ODL_OK else {
            setPhase(.unavailable)
            log.error("DeckLink output \(output): playback did not start")
            return
        }
        setPhase(.running)
        let thread = Thread { [self] in self.scheduleLoop() }
        thread.name = "o.engine.sink.decklink.\(output)"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        log.info("DeckLink output \(output) running at \(format.width)x\(format.height)\(format.interlaced ? "i" : "p") \(format.rate.num)/\(format.rate.den)")
    }

    public func stop() {
        running.store(false, ordering: .releasing)
        clock?.stop()
        if let device {
            odl_stop_playback(device)
            odl_disable_output(device)
            odl_close(device)
        }
        device = nil
        setPhase(.stopped)
    }

    private func setPhase(_ new: Phase) {
        lock.lock()
        let wasRunning = phase == .running
        phase = new
        let observers = streamObservers
        lock.unlock()
        // Spec 4 §11 — the embedded feed joins or leaves the card's stream time with the sink.
        if wasRunning != (new == .running) {
            for observer in observers { observer() }
        }
    }

    private var streamObservers: [@Sendable () -> Void] = []

    /// Spec 4 §10 — "Embedded audio ... 24-bit in 32-bit words": the card
    /// takes 2, 8 or 16 channels; the Audio Output's channel indices (Spec 1
    /// §3) say how many it must take.
    public static func embeddedChannelCount(for channels: [Int]) -> Int {
        let needed = (channels.max() ?? 1) + 1
        if needed <= 2 { return 2 }
        if needed <= 8 { return 8 }
        return 16
    }

    static func describe(_ status: odl_status_t) -> String {
        switch status {
        case ODL_OK: return "ok"
        case ODL_ERR_UNAVAILABLE: return "no SDK, driver or card"
        case ODL_ERR_NOT_FOUND: return "no card with that id"
        case ODL_ERR_MODE: return "mode not supported"
        case ODL_ERR_STATE: return "wrong state"
        case ODL_ERR_SCHEDULE: return "scheduling refused"
        default: return "internal error \(status.rawValue)"
        }
    }

    // MARK: - Scheduling (the sink's own thread)

    /// Spec 4 §10 — "Frames are scheduled two to three ahead on the card's
    /// stream time ... If the render thread misses a tick, the sink
    /// re-schedules the previous frame so the card never starves": each
    /// published frame once and in tick order, waiting while the card has
    /// slack, the previous one again only when one is left
    /// (`DeckLinkSchedule.next`), and never into a slot the stream has passed
    /// (`DeckLinkSchedule.catchUp`).
    private func scheduleLoop() {
        let rate = format.rate
        let start = streamTime
        let period = DeckLinkSink.frameDuration(frame: 0, rate: rate)
        let quarterFrame = Double(period) / 4_000_000_000
        var frame: Int64 = 0
        var last: (tick: Int64, slot: Int, referenceNs: Int64)?
        while running.load(ordering: .relaxed), currentPhase == .running {
            guard let device, let buffers else { break }
            var buffered: UInt32 = 0
            _ = odl_buffered_video_frames(device, &buffered)
            if buffered >= UInt32(DeckLinkSchedule.depth) {
                Thread.sleep(forTimeInterval: quarterFrame)
                continue
            }
            // Spec 4 §10 — the time until the next empty slot begins, on the card's stream clock.
            let streamNow = streamNow()
            let slack = streamNow.map { DeckLinkSink.streamTime(start: start, frame: frame, rate: rate) - $0 }
            let (older, newer) = ring.newestTwo
            let published = [older, newer].compactMap { $0 }
            let candidates = published.map { frame -> DeckLinkCandidate in
                // The receipt answers only once the tick's GPU work has ended (Spec 4 §4 step 4).
                guard let completion = backend.completion(of: frame.receipt) else { return DeckLinkCandidate(tick: frame.tick, state: .pending) }
                return DeckLinkCandidate(tick: frame.tick, state: completion.failed ? .failed : .ready)
            }
            let chosen: (tick: Int64, slot: Int, referenceNs: Int64)
            let rePresented: Bool
            switch DeckLinkSchedule.next(buffered: Int(buffered), slackNs: slack, periodNs: period, lastTick: last?.tick, candidates: candidates) {
            case .wait:
                Thread.sleep(forTimeInterval: 0.0005)
                continue
            case .schedule(let tick):
                guard let picked = published.first(where: { $0.tick == tick }) else { continue }
                chosen = (picked.tick, picked.destination, picked.referenceNs)
                rePresented = false
            case .resend:
                guard let last else { continue }
                chosen = last
                rePresented = true
                dropsSinceStart += 1
            }
            if let streamNow { frame = DeckLinkSchedule.catchUp(frame: frame, start: start, streamNow: streamNow, rate: rate) }
            let buffer = buffers.buffer(forSlot: chosen.slot)
            let due = DeckLinkSink.streamTime(start: start, frame: frame, rate: rate)
            let duration = DeckLinkSink.frameDuration(frame: frame, rate: rate)
            let status = odl_schedule_video(device, buffer.contents(), Int32(buffers.rowBytes), due, duration, DeckLinkClock.timeScale,
                                            UnsafeMutableRawPointer(bitPattern: Int(chosen.tick + 1)))
            if status != ODL_OK {
                log.error("DeckLink output \(output): schedule refused (\(DeckLinkSink.describe(status))); pausing")
                setPhase(.paused)
                break
            }
            last = chosen
            let macNow = MonotonicClock.now().nanoseconds
            let latency = DeckLinkSink.presentLatency(slotNs: due, streamNowNs: streamNow ?? due, macNowNs: macNow, referenceNs: chosen.referenceNs)
            if !rePresented, streamNow != nil, chosen.referenceNs > 0 { measuredLatencyNs.store(latency, ordering: .relaxed) }
            frame += 1
            presents.write(PresentRecord(output: output, frame: chosen.tick, rePresented: rePresented, latencyNs: latency,
                                         completion: nil, dropsSinceStart: dropsSinceStart))
            lastPresentNs.store(macNow, ordering: .releasing)
        }
    }

    private func frameCompleted(_ frameContext: UnsafeMutableRawPointer?, _ result: odl_completion_t) {
        let tick = Int64(Int(bitPattern: frameContext)) - 1
        let completion: SinkCompletion
        switch result {
        case ODL_COMPLETED: completion = .completed
        case ODL_DISPLAYED_LATE: completion = .displayedLate
        case ODL_DROPPED: completion = .dropped
        default: completion = .flushed
        }
        if completion == .dropped { dropsSinceStart += 1 }
        presents.write(PresentRecord(output: output, frame: tick, rePresented: false, latencyNs: 0, completion: completion, dropsSinceStart: dropsSinceStart))
    }

    private func playbackStopped() {
        // A stop the sink asked for is not the card stopping (Spec 4 §12's row is for the card's own).
        guard running.load(ordering: .acquiring) else { return }
        log.error("DeckLink output \(output): playback stopped by the card; pausing")
        setPhase(.paused)
    }

    // MARK: - Embedded audio (Spec 4 §10, §11)

    /// Spec 4 §10 — "Embedded audio is enabled on the same output at 48 kHz,
    /// 24-bit in 32-bit words, scheduled against the same stream time as the
    /// video." Returns how many frames the card took.
    public func scheduleAudio(_ samples: [Int32], frames: Int, streamTime: Int64) -> Int {
        samples.withUnsafeBufferPointer { scheduleAudio($0, frames: frames, streamTime: streamTime) }
    }
}

/// Spec 4 §11 — "SDI embedded audio ... scheduled against the DeckLink stream
/// time as section 10 describes, so embedded audio and the picture share one
/// clock": the sink as the paced device's destination.
extension DeckLinkSink: StreamAudioDestination {
    /// The card's stream time while playback runs, the clock the picture is
    /// scheduled on (the loopback test of 2026-11-22 found the feed on the
    /// card's hardware clock, a part of a frame from it that changed with each
    /// start); nil otherwise, and the feed consumes on the machine clock instead.
    public var streamTimeNowNs: Int64? {
        guard currentPhase == .running else { return nil }
        return streamNow()
    }

    /// As far ahead as the picture is (`audioLead(measuredLatencyNs:...)`).
    public var audioLeadNs: Int64 {
        DeckLinkSink.audioLead(measuredLatencyNs: measuredLatencyNs.load(ordering: .relaxed), masterTickNs: masterTickNs, rate: format.rate,
                               interlaced: format.interlaced)
    }

    public func scheduleAudio(_ samples: UnsafeBufferPointer<Int32>, frames: Int, streamTime: Int64) -> Int {
        guard let device, currentPhase == .running else { return 0 }
        var written: UInt32 = 0
        let status = odl_schedule_audio(device, samples.baseAddress, UInt32(frames), streamTime, DeckLinkClock.timeScale, &written)
        return status == ODL_OK ? Int(written) : 0
    }

    public func observeStream(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        streamObservers.append(handler)
        lock.unlock()
    }
}
