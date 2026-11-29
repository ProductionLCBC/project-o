// OEngine — Spec 4 §2, the master clock adopted again when the DeckLink sink
// that gives it is made again (Area 17).

import Foundation
import OCore

/// Spec 4 §2 — "A DeckLink output, no reference: The DeckLink hardware clock,
/// free-running"; Spec 5 §2 as corrected 2026-11-28 — an output edit takes
/// effect between ticks, and a change of a DeckLink output's device, format
/// or color range remakes its sink. The card's clock belongs to the sink, so
/// the engine's master is this stand-in, which passes the ticks of the clock
/// it follows to the scheduler and moves to the new sink's clock, at the same
/// rate, when the sink is made again. Were the old clock gone longer than the
/// scheduler waits (Spec 4 §2, "within one second"), the scheduler has fallen
/// back meanwhile and returns to this clock (`TickScheduler.returnToFirst`).
public final class AdoptableClock: MasterClock, @unchecked Sendable {
    private let lock = NSLock()
    private var underlying: any MasterClock
    private var rate: FrameRate?
    private var handler: (@Sendable (TickTime) -> Void)?
    /// The output whose sink's clock this follows, by uuid, so a renumber doesn't lose it.
    public let output: UUID?

    public init(_ clock: any MasterClock, output: UUID? = nil) {
        underlying = clock
        self.output = output
    }

    /// The clock the ticks come from now.
    public var current: any MasterClock {
        lock.lock()
        defer { lock.unlock() }
        return underlying
    }

    public var name: String { current.name }

    public func now() -> MonotonicTime { current.now() }

    public func start(rate: FrameRate, handler: @escaping @Sendable (TickTime) -> Void) {
        lock.lock()
        self.rate = rate
        self.handler = handler
        let clock = underlying
        lock.unlock()
        clock.start(rate: rate, handler: handler)
    }

    public func stop() {
        lock.lock()
        rate = nil
        handler = nil
        let clock = underlying
        lock.unlock()
        clock.stop()
    }

    /// Spec 4 §2 — "the master clock is adopted again at the same rate": the
    /// ticks come from `clock` from now on; the clock followed before stops.
    /// Off the render thread.
    public func adopt(_ clock: any MasterClock) {
        lock.lock()
        let old = underlying
        underlying = clock
        let running = rate.map { ($0, handler) }
        lock.unlock()
        guard old !== clock else { return }
        old.stop()
        if let (rate, handler) = running, let handler { clock.start(rate: rate, handler: handler) }
    }
}
