// OEngine — Spec 4 §15, the pass criteria the capture rig judges: "Zero
// dropped and zero displayedLate on the DeckLink output", "The DeckLink output
// is frame-accurate against the capture; the 1080i weave ... is verified
// field-correct", and "A/V sync within one frame on a clapper fixture,
// measured on the capture" (Area 7, from the loopback of 2026-11-22).

import Foundation
import OCore

/// One frame as the card's input delivered it, read for the check: the
/// stamps of the first line of each field (FrameStamp), the picture's mean
/// luma, and channel 0 of the audio that came with it.
public struct CaptureReading: Equatable, Sendable {
    /// False when the card reported no input source for this frame.
    public var signal: Bool
    /// Row 0's stamp, the first field's tick; nil when the line isn't a stamp.
    public var firstField: UInt32?
    /// Row 1's stamp, the second field's tick.
    public var secondField: UInt32?
    /// The mean luma code (64 black to 940 white) over a sparse grid below the stamps.
    public var meanLuma: Int
    /// Channel 0 of the frame's embedded audio, 24 bits in 32 (Spec 4 §10).
    public var audio: [Int32]
    /// Spec 4 §16, Colour — whether the frame is the bars still, and how close.
    public var bars: BarsReading

    public init(signal: Bool = true, firstField: UInt32? = nil, secondField: UInt32? = nil, meanLuma: Int = 64, audio: [Int32] = [],
                bars: BarsReading = .notBars) {
        self.signal = signal
        self.firstField = firstField
        self.secondField = secondField
        self.meanLuma = meanLuma
        self.audio = audio
        self.bars = bars
    }

    /// Reads a v210 frame (Spec 4 §10: four words for six pixels, rows padded
    /// to 128 bytes) and its interleaved audio.
    public static func read(v210 bytes: UnsafeRawPointer, rowBytes: Int, width: Int, height: Int,
                            audio: UnsafePointer<Int32>?, audioFrames: Int, audioChannels: Int, limited: Bool = true) -> CaptureReading {
        let words = bytes.assumingMemoryBound(to: UInt32.self)
        let rowWords = rowBytes / 4
        let stampable = width >= 18 && height >= 2
        let first = stampable ? FrameStamp.read(words) : nil
        let second = stampable ? FrameStamp.read(words + rowWords) : nil
        // Every eighth row from row 8 and every fourth group: the first pixel's Y, the middle ten bits of a group's first word.
        var sum = 0
        var count = 0
        let groups = width / 6
        var y = min(8, max(0, height - 1))
        while y < height {
            var group = 0
            while group < groups {
                sum += Int((words[y * rowWords + group * 4] >> 10) & 0x3FF)
                count += 1
                group += 4
            }
            y += 8
        }
        var channel0: [Int32] = []
        if let audio, audioChannels > 0, audioFrames > 0 {
            channel0.reserveCapacity(audioFrames)
            for frame in 0..<audioFrames { channel0.append(audio[frame * audioChannels]) }
        }
        let bars = width >= 48 && height >= 8 ? BarsReading.read(words, rowWords: rowWords, width: width, height: height, limited: limited) : .notBars
        return CaptureReading(signal: true, firstField: first, secondField: second, meanLuma: count > 0 ? sum / count : 64, audio: channel0,
                              bars: bars)
    }
}

/// What the check expects of the run it watches.
public struct CaptureExpectation: Equatable, Sendable {
    /// Master ticks from one output frame to the next: 1 for 1080p60 on a 60 Hz
    /// tick, 2 for 2160p30 or 1080i60 (Spec 4 §2).
    public var tickStep: Int64
    /// Ticks from a frame's first field to its second: 0 progressive, 1 for
    /// 1080i60 on a 60 Hz tick (Spec 4 §10, the weave).
    public var fieldStep: Int64
    /// One output frame, in nanoseconds: the A/V limit (Spec 4 §15, "within one frame").
    public var frameNs: Int64
    /// A frame whose mean luma reaches this is a flash.
    public var flashLuma: Int = 800
    /// A channel-0 sample this loud (24 bits in 32) is a click: half of full scale.
    public var clickLevel: Int32 = 1 << 30
    /// The quiet a click needs before it, in samples, to count as a new one.
    public var quietSamples: Int = 9_600
    /// How far apart a flash and a click may be and still be one clap, in samples.
    public var pairSamples: Int = 24_000
    /// Spec 4 §16, Colour — a run that shows the bars still must capture them.
    public var expectBars = false

    public init(tickStep: Int64, fieldStep: Int64, frameNs: Int64) {
        self.tickStep = tickStep
        self.fieldStep = fieldStep
        self.frameNs = frameNs
    }

    /// The expectation for an output of `rate` (its frame rate, Spec 1 §3) on a
    /// master tick of `tickRate` (Spec 4 §2: the highest output rate, fields counted).
    public static func of(rate: FrameRate, interlaced: Bool, tickRate: FrameRate) -> CaptureExpectation {
        // ticks per frame = tickRate / rate
        let step = max(1, Int64(tickRate.num) * Int64(rate.den) / max(1, Int64(tickRate.den) * Int64(rate.num)))
        return CaptureExpectation(tickStep: step, fieldStep: interlaced ? step / 2 : 0,
                                  frameNs: DeckLinkSink.frameDuration(frame: 0, rate: rate))
    }
}

/// Spec 4 §15 — the capture's judgement of a run, frame by frame: every
/// stamped frame once and in order, both fields from the same pair, nothing
/// unstamped between the first stamp and the last, and each clap's click
/// within one frame of its flash. Frames before the first stamp (the engine
/// not yet running) and from the first arrival of the run's highest tick on
/// (the engine stopped, the card holding what it had: its last frame, or at
/// 1080i its last two fields in turn, as the runs of 2026-11-30 showed) are
/// not judged: a problem counts once a higher tick has followed it.
public struct CaptureCheck: Sendable {
    public let expect: CaptureExpectation

    /// Problems, counted and described.
    struct Tally: Sendable {
        var repeats: Int64 = 0
        var skips: Int64 = 0
        var missingFrames: Int64 = 0
        var offStep: Int64 = 0
        var backwards: Int64 = 0
        var fieldErrors: Int64 = 0
        var unstampedInside: Int64 = 0
        var events: [String] = []

        mutating func add(_ other: Tally) {
            repeats += other.repeats
            skips += other.skips
            missingFrames += other.missingFrames
            offStep += other.offStep
            backwards += other.backwards
            fieldErrors += other.fieldErrors
            unstampedInside += other.unstampedInside
            for line in other.events where events.count < 500 { events.append(line) }
        }
    }

    public private(set) var frames: Int64 = 0
    public private(set) var noSignal: Int64 = 0
    public private(set) var stamped: Int64 = 0
    public private(set) var firstTick: UInt32?
    /// The highest tick captured: where the run ended.
    public private(set) var lastTick: UInt32?
    /// The problems inside the run, and those after its highest tick so far,
    /// which count only if a higher one follows.
    private var confirmed = Tally()
    private var pending = Tally()
    private var previousTick: UInt32?
    /// The ticks of frames with one tick in both fields since the last woven frame.
    private var heldTicks: Set<UInt32> = []
    public var repeats: Int64 { confirmed.repeats }
    public var skips: Int64 { confirmed.skips }
    public var missingFrames: Int64 { confirmed.missingFrames }
    public var offStep: Int64 { confirmed.offStep }
    public var backwards: Int64 { confirmed.backwards }
    public var fieldErrors: Int64 { confirmed.fieldErrors }
    public var unstampedInside: Int64 { confirmed.unstampedInside }
    /// Spec 4 §16, Colour — frames taken for the bars, those off by more than
    /// the tolerance, and the largest difference seen, in codes.
    public private(set) var barsFrames: Int64 = 0
    public private(set) var barsOff: Int64 = 0
    public private(set) var barsWorst = 0
    /// Each problem as a line, the first few hundred: when (the capture frame and the tick) and what.
    public var events: [String] { confirmed.events + barsEvents }
    private var barsEvents: [String] = []

    // Held until the next stamped frame says whether they were inside the run.
    private var pendingRepeats: Int64 = 0
    private var pendingUnstamped: Int64 = 0

    // A/V, on the capture's own sample count.
    public private(set) var samples: Int64 = 0
    public private(set) var flashes: [Int64] = []
    public private(set) var clicks: [Int64] = []
    private var lastLoud: Int64 = Int64.min / 2
    private var previousLuma = 0

    public init(expect: CaptureExpectation) {
        self.expect = expect
    }


    public mutating func observe(_ reading: CaptureReading) {
        let index = frames
        frames += 1
        let frameStart = samples
        defer { samples += Int64(reading.audio.count) }
        // Claps: a flash is the first frame at the flash luma; a click the first loud sample after a quiet.
        if reading.signal {
            if reading.meanLuma >= expect.flashLuma, previousLuma < expect.flashLuma { flashes.append(frameStart) }
            previousLuma = reading.meanLuma
        }
        for (offset, sample) in reading.audio.enumerated() where sample.magnitude >= UInt32(expect.clickLevel) {
            let at = frameStart + Int64(offset)
            if at - lastLoud >= Int64(expect.quietSamples) { clicks.append(at) }
            lastLoud = at
        }
        guard reading.signal else {
            noSignal += 1
            if firstTick != nil { pendingUnstamped += 1 }
            return
        }
        if case .bars(let worst) = reading.bars {
            barsFrames += 1
            barsWorst = max(barsWorst, worst)
            if worst > BarsReading.tolerance {
                barsOff += 1
                if barsEvents.count < 100 { barsEvents.append("frame \(index): the bars \(worst) codes off") }
            }
        }
        guard let first = reading.firstField, let second = reading.secondField else {
            if firstTick != nil { pendingUnstamped += 1 }
            return
        }
        stamped += 1
        // At 1080i the engine weaves two ticks into every frame but the first; a frame of one tick in both fields is
        // the card holding a frame's fields (as it does once the engine stops: two ticks, in turn). It never extends
        // the run, and counts as a fault once a woven frame of a higher tick follows it, or once such frames carry a
        // third tick, which no held frame has: an engine that doesn't weave.
        if expect.fieldStep > 0, first == second, previousTick != nil {
            var held = Tally()
            held.fieldErrors = 1
            held.events.append("frame \(index): both fields from tick \(second)")
            pending.add(held)
            heldTicks.insert(second)
            if heldTicks.count > 2 {
                confirmed.add(pending)
                pending = Tally()
            }
            return
        }
        var found = Tally()
        if Int64(Int32(bitPattern: second &- first)) != expect.fieldStep {
            found.fieldErrors += 1
            found.events.append("frame \(index): fields from ticks \(first) and \(second), want \(expect.fieldStep) apart")
        }
        defer {
            // A frame past the highest tick so far confirms everything before it; any other waits for one.
            if let highest = lastTick, Int32(bitPattern: second &- highest) <= 0 {
                pending.add(found)
            } else {
                confirmed.add(pending)
                confirmed.add(found)
                pending = Tally()
                heldTicks = []
                lastTick = second
            }
        }
        guard let last = previousTick else {
            firstTick = second
            previousTick = second
            return
        }
        let delta = Int64(Int32(bitPattern: second &- last))
        if delta == 0 {
            pendingRepeats += 1
            return
        }
        // A new tick: whatever was held was inside the run, as far as this frame goes.
        if pendingRepeats > 0 {
            found.repeats += pendingRepeats
            found.events.append("frame \(index): tick \(last) shown \(pendingRepeats + 1) times")
        }
        if pendingUnstamped > 0 {
            found.unstampedInside += pendingUnstamped
            found.events.append("frame \(index): \(pendingUnstamped) frames without a stamp before tick \(second)")
        }
        pendingRepeats = 0
        pendingUnstamped = 0
        if delta < 0 {
            found.backwards += 1
            found.events.append("frame \(index): tick \(second) after \(last)")
        } else if delta != expect.tickStep {
            if delta % expect.tickStep == 0 {
                found.skips += 1
                found.missingFrames += delta / expect.tickStep - 1
                found.events.append("frame \(index): tick \(second) after \(last), \(delta / expect.tickStep - 1) frames missing")
            } else {
                found.offStep += 1
                found.events.append("frame \(index): tick \(second) after \(last), not a multiple of \(expect.tickStep)")
            }
        }
        previousTick = second
    }

    /// One clap: the click's offset from the start of its flash frame, in
    /// samples at 48 kHz; negative when the sound leads the picture.
    public var claps: [Int64] {
        var offsets: [Int64] = []
        var used = Set<Int>()
        for flash in flashes {
            var best: (index: Int, distance: Int64)?
            for (index, click) in clicks.enumerated() where !used.contains(index) {
                let distance = abs(click - flash)
                if distance <= Int64(expect.pairSamples), distance < (best?.distance ?? .max) { best = (index, distance) }
            }
            if let best {
                used.insert(best.index)
                offsets.append(clicks[best.index] - flash)
            }
        }
        return offsets
    }

    /// One frame at 48 kHz: the A/V limit in samples.
    public var frameSamples: Int64 { expect.frameNs * 48_000 / 1_000_000_000 }

    /// The failures, each a line; empty when the run passed.
    public var failures: [String] {
        var out: [String] = []
        if stamped == 0 { out.append("no stamped frame was captured") }
        if repeats > 0 { out.append("\(repeats) frames shown again") }
        if skips > 0 { out.append("\(skips) skips, \(missingFrames) frames missing") }
        if offStep > 0 { out.append("\(offStep) frames off the output's step") }
        if backwards > 0 { out.append("\(backwards) frames out of order") }
        if fieldErrors > 0 { out.append("\(fieldErrors) frames with fields from the wrong pair") }
        if unstampedInside > 0 { out.append("\(unstampedInside) frames without a stamp inside the run") }
        if barsOff > 0 { out.append("\(barsOff) of \(barsFrames) frames of bars more than \(BarsReading.tolerance) codes off (worst \(barsWorst))") }
        if expect.expectBars, barsFrames == 0 { out.append("no frame of bars was captured") }
        let late = claps.filter { abs($0) >= frameSamples }
        if !late.isEmpty { out.append("\(late.count) of \(claps.count) claps a frame or more apart: \(late.prefix(5).map(CaptureCheck.ms).joined(separator: ", "))") }
        return out
    }

    static func ms(_ samples: Int64) -> String { String(format: "%+.1f ms", Double(samples) / 48.0) }

    /// The report, a line each.
    public var lines: [String] {
        var out = ["capture: \(frames) frames, \(noSignal) without a signal, \(stamped) stamped from tick \(firstTick.map(String.init) ?? "-") to \(lastTick.map(String.init) ?? "-")",
                   "capture: \(repeats) shown again, \(skips) skips (\(missingFrames) missing), \(offStep) off step, \(backwards) out of order, \(fieldErrors) field errors, \(unstampedInside) unstamped inside"]
        if barsFrames > 0 || expect.expectBars {
            out.append("capture: \(barsFrames) frames of bars, \(barsOff) more than \(BarsReading.tolerance) codes off, worst \(barsWorst) codes")
        }
        let offsets = claps.sorted()
        if offsets.isEmpty {
            out.append("capture: no clap (\(flashes.count) flashes, \(clicks.count) clicks)")
        } else {
            let median = offsets[offsets.count / 2]
            out.append("capture: \(offsets.count) claps, click minus flash \(CaptureCheck.ms(offsets.first ?? 0)) to \(CaptureCheck.ms(offsets.last ?? 0)), median \(CaptureCheck.ms(median)); limit one frame, \(CaptureCheck.ms(frameSamples)) (\(flashes.count) flashes, \(clicks.count) clicks)")
        }
        return out
    }
}
