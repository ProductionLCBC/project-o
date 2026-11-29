// OEngine — Spec 4 §2, clocks and frame pacing: the master rate and what is due.

import Foundation
import OCore

/// Spec 4 §2 — why a machine cannot be paced.
public enum PacingError: Error, Equatable, Sendable {
    /// "One rate family per machine. All outputs must share a family: integer
    /// (60, 30) or fractional (59.94, 29.97)." The outputs that disagree.
    case mixedRateFamily([Int])
    /// An output whose field rate does not divide the master rate (a 24p
    /// output on a 60 Hz tick): it "cannot be paced from one clock without
    /// periodic repeats".
    case rateNotADivisor(output: Int)
    /// Spec 4 §2 as corrected 2026-11-28 — the outputs can be paced, but not
    /// at the running tick: "an edit that needs another tick ... is saved ...
    /// so the edit takes effect at the next start".
    case needsAnotherTick(FrameRate)

    init(_ problem: OutputPacingProblem) {
        switch problem {
        case .mixedRateFamily(let outputs): self = .mixedRateFamily(outputs)
        case .rateNotADivisor(let output): self = .rateNotADivisor(output: output)
        case .needsAnotherTick(let rate): self = .needsAnotherTick(rate)
        }
    }
}

/// Spec 4 §2 — "One master tick. The engine runs on a single tick whose rate
/// is the highest output rate on the machine, counting fields for interlaced
/// outputs. With a 4K30 LED wall and 1080i60 sides the tick is 60 Hz; the wall
/// consumes every second tick, the sides consume two ticks per frame (one per
/// field)." "Render only what is due." The rule is OCore's `OutputPacing`,
/// which the edit path shares (Area 17); this keeps the tick tables the
/// render thread reads.
public struct Pacing: Equatable, Sendable {
    public let masterRate: FrameRate
    public let tickNanoseconds: Int64
    private let stackTicks: [Int: Int]
    private let sinkTicks: [Int: Int]
    private let interlaced: Set<Int>

    public init(machine: Machine) throws {
        try self.init(outputs: machine.outputs)
    }

    /// The pacing a run launches with. Spec 4 §2 as corrected 2026-11-28 —
    /// "A machine with no outputs runs at 60 Hz on a timer of its own ... and
    /// starts that way rather than refusing."
    public init(outputs: [Output]) throws {
        do {
            self.init(try OutputPacing(outputs: outputs))
        } catch let problem as OutputPacingProblem {
            throw PacingError(problem)
        }
    }

    /// Spec 4 §2 as corrected 2026-11-28 — "An edit of the outputs between
    /// ticks (Spec 5 §2) recomputes the pacing at the running tick".
    public init(outputs: [Output], tick: FrameRate) throws {
        do {
            self.init(try OutputPacing(outputs: outputs, tick: tick))
        } catch let problem as OutputPacingProblem {
            throw PacingError(problem)
        }
    }

    init(_ pacing: OutputPacing) {
        masterRate = pacing.masterRate
        tickNanoseconds = pacing.masterRate.nanosecondsPerFrame
        stackTicks = pacing.stackTicks
        sinkTicks = pacing.sinkTicks
        interlaced = pacing.interlaced
    }

    /// Spec 4 §2 — fields per second for an interlaced output, frames otherwise.
    static func fieldRate(of output: Output) -> FrameRate { OutputPacing.fieldRate(of: output) }

    /// The outputs this pacing has tick tables for.
    public var outputs: Set<Int> { Set(sinkTicks.keys) }

    /// Spec 4 §2 — "A stack pass runs on a tick only if an output that
    /// consumes it is due that tick": for an interlaced output, every field.
    public func isStackDue(output: Int, tick: Int64) -> Bool {
        guard let ticks = stackTicks[output] else { return false }
        return tick % Int64(ticks) == 0
    }

    /// Whether the output's sink encodes and presents or schedules on this
    /// tick. Spec 4 §10 — an interlaced frame "takes two consecutive stack
    /// frames", so its sink is due on the second field's tick, the earliest
    /// tick at which both fields exist (Area 5 reading, approved 2026-11-03).
    public func isSinkDue(output: Int, tick: Int64) -> Bool {
        guard let ticks = sinkTicks[output] else { return false }
        if interlaced.contains(output) { return tick % Int64(ticks) == Int64(ticks) - 1 }
        return tick % Int64(ticks) == 0
    }

    /// Spec 4 §10 — whether the output weaves two stack frames into each of its frames.
    public func isInterlaced(output: Int) -> Bool { interlaced.contains(output) }

    /// Ticks per presented frame of the output.
    public func ticksPerFrame(output: Int) -> Int { sinkTicks[output] ?? 0 }

    /// Ticks per stack frame the output consumes (fields for interlaced).
    public func ticksPerStackFrame(output: Int) -> Int { stackTicks[output] ?? 0 }

    /// Spec 3 §6 — milliseconds as whole ticks, rounded to the nearest.
    public func frames(forMs ms: Int) -> Int64 {
        Int64(masterRate.frames(forMs: ms))
    }

    /// Milliseconds of media per tick.
    public var millisecondsPerTick: Double {
        1000 / masterRate.perSecond
    }

    /// Spec 4 §2 — "Budget. At 60 Hz the tick is 16.7 ms. Targets: ... GPU
    /// time under 8 ms (half the tick)".
    public var gpuBudgetNanoseconds: Int64 { tickNanoseconds / 2 }
}
