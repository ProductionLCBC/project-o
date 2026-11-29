// OCore — Spec 4 §2, the rule that paces outputs from one tick: the family,
// the divisor and the master rate. The edit path checks an output edit with it
// (Spec 5 §6), the app tells an edit that needs another tick by it (Spec 10
// §11), and the engine's `Pacing` keeps its tick tables from it.

import Foundation

extension FrameRate {
    /// The rate with its numerator and denominator divided by their greatest
    /// common divisor, so 60000/1001 and 120000/2002 are one family.
    public var reduced: FrameRate {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let g = max(1, gcd(abs(num), abs(den)))
        return FrameRate(num: num / g, den: den / g)
    }

    /// Frames per second as a double, for comparisons only.
    public var perSecond: Double {
        guard den > 0 else { return 0 }
        return Double(num) / Double(den)
    }
}

/// Spec 4 §2 — why a set of outputs can't be paced.
public enum OutputPacingProblem: Error, Equatable, Sendable {
    /// "One rate family per machine. All outputs must share a family: integer
    /// (60, 30) or fractional (59.94, 29.97)." The outputs that disagree.
    case mixedRateFamily([Int])
    /// An output whose field rate does not divide the master rate (a 24p
    /// output on a 60 Hz tick): it "cannot be paced from one clock without
    /// periodic repeats".
    case rateNotADivisor(output: Int)
    /// Spec 4 §2 as corrected 2026-11-28 — "The tick is fixed for a run":
    /// the outputs can be paced, but not at the tick the engine runs at, so
    /// the edit "is saved ... and takes effect at the next start".
    case needsAnotherTick(FrameRate)

    /// The problem in a few words, for a rejection or a log line.
    public var words: String {
        switch self {
        case .mixedRateFamily(let outputs):
            return "outputs \(outputs.map(String.init).joined(separator: ", ")) are in two rate families (60 and 59.94 can't share one tick)"
        case .rateNotADivisor(let output):
            return "output \(output)'s rate doesn't divide the other outputs' tick"
        case .needsAnotherTick(let rate):
            return "the outputs need a \(OutputPacing.words(rate)) tick"
        }
    }
}

/// Spec 4 §2 — "One master tick. The engine runs on a single tick whose rate
/// is the highest output rate on the machine, counting fields for interlaced
/// outputs. With a 4K30 LED wall and 1080i60 sides the tick is 60 Hz; the wall
/// consumes every second tick, the sides consume two ticks per frame (one per
/// field)." What each output consumes of the tick: a stack frame every
/// `stackTicks` ticks (fields for interlaced) and a presented frame every
/// `sinkTicks`.
public struct OutputPacing: Equatable, Sendable {
    public let masterRate: FrameRate
    public let stackTicks: [Int: Int]
    public let sinkTicks: [Int: Int]
    public let interlaced: Set<Int>

    /// Spec 4 §2 as corrected 2026-11-28 — "A machine with no outputs runs
    /// at 60 Hz on a timer of its own, with the previews and thumbnails as
    /// its only consumers".
    public static let idleRate = FrameRate(num: 60, den: 1)

    /// The pacing the outputs launch with: the master is the highest field
    /// rate, every output in its family and dividing it; no outputs pace at
    /// `idleRate`.
    public init(outputs: [Output]) throws {
        guard let first = outputs.first else {
            self.init(master: OutputPacing.idleRate, outputs: [], ticks: [:])
            return
        }
        let family = first.format.rate.reduced.den
        let disagreeing = outputs.filter { $0.format.rate.reduced.den != family }.map(\.number)
        if !disagreeing.isEmpty {
            throw OutputPacingProblem.mixedRateFamily(Array(Set([first.number] + disagreeing)).sorted())
        }
        var master = first.format.rate.reduced
        for output in outputs {
            let field = OutputPacing.fieldRate(of: output)
            if field.perSecond > master.perSecond { master = field }
        }
        try self.init(outputs: outputs, master: master)
    }

    /// Spec 4 §2 as corrected 2026-11-28 — "An edit of the outputs between
    /// ticks ... recomputes the pacing at the running tick": the outputs
    /// paced at `tick`, or `needsAnotherTick` when they launch at another
    /// rate and the running tick can't take them, or the launch rule's own
    /// problem when no tick could.
    public init(outputs: [Output], tick: FrameRate) throws {
        let launch = try OutputPacing(outputs: outputs)
        do {
            try self.init(outputs: outputs, master: tick.reduced)
        } catch {
            throw OutputPacingProblem.needsAnotherTick(launch.masterRate)
        }
        // A tick in another family paces nothing exactly, even where the numbers divide (60 and 30/1.001).
        if !outputs.isEmpty, outputs.contains(where: { $0.format.rate.reduced.den != tick.reduced.den }) {
            throw OutputPacingProblem.needsAnotherTick(launch.masterRate)
        }
    }

    private init(outputs: [Output], master: FrameRate) throws {
        var ticks: [Int: (stack: Int, sink: Int)] = [:]
        for output in outputs {
            let field = OutputPacing.fieldRate(of: output)
            let frame = output.format.rate.reduced
            // master / field must be a whole number of ticks.
            let perField = master.num * field.den
            let fieldTicks = perField / max(1, field.num * master.den)
            guard fieldTicks >= 1, fieldTicks * field.num * master.den == perField else {
                throw OutputPacingProblem.rateNotADivisor(output: output.number)
            }
            let perFrame = master.num * frame.den
            let frameTicks = perFrame / max(1, frame.num * master.den)
            ticks[output.number] = (fieldTicks, frameTicks)
        }
        self.init(master: master, outputs: outputs, ticks: ticks)
    }

    private init(master: FrameRate, outputs: [Output], ticks: [Int: (stack: Int, sink: Int)]) {
        masterRate = master
        stackTicks = ticks.mapValues(\.stack)
        sinkTicks = ticks.mapValues(\.sink)
        interlaced = Set(outputs.filter(\.format.interlaced).map(\.number))
    }

    /// Spec 4 §2 — fields per second for an interlaced output, frames otherwise.
    public static func fieldRate(of output: Output) -> FrameRate {
        let rate = output.format.rate.reduced
        return output.format.interlaced ? FrameRate(num: rate.num * 2, den: rate.den).reduced : rate
    }

    /// Why `outputs` can't be paced from one clock, or nil: what Spec 5 §6
    /// refuses with `badValue`.
    public static func problem(_ outputs: [Output]) -> OutputPacingProblem? {
        do {
            _ = try OutputPacing(outputs: outputs)
            return nil
        } catch let problem as OutputPacingProblem {
            return problem
        } catch {
            return .rateNotADivisor(output: outputs.first?.number ?? 0)
        }
    }

    /// Spec 4 §2 as corrected 2026-11-28 — whether `outputs` need another
    /// tick than `running`, and which: what Spec 10 §11 asks about first.
    public static func restartTick(_ outputs: [Output], running: FrameRate) -> FrameRate? {
        do {
            _ = try OutputPacing(outputs: outputs, tick: running)
            return nil
        } catch OutputPacingProblem.needsAnotherTick(let rate) {
            return rate
        } catch {
            return nil
        }
    }

    /// A rate as a person reads it: "60 Hz", "59.94 Hz".
    public static func words(_ rate: FrameRate) -> String {
        let r = rate.reduced
        if r.den == 1 { return "\(r.num) Hz" }
        let hz = (r.perSecond * 100).rounded() / 100
        return "\(hz) Hz"
    }
}
