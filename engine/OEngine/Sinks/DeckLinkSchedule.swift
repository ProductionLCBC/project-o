// OEngine — Spec 4 §10, what the DeckLink sink sends each time it looks at the
// card: the rule the loopback runs of 2026-11-22 showed the sink needs (Area 7).

import Foundation
import OCore

/// A frame the render thread has published for the sink, as the sink sees it
/// when it looks: its tick and how its GPU work stands.
public struct DeckLinkCandidate: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Its GPU work has finished: the v210 buffer holds the frame.
        case ready
        /// Its GPU work hasn't finished yet.
        case pending
        /// Its GPU work failed (Spec 4 §12): it never goes out.
        case failed
    }

    public var tick: Int64
    public var state: State

    public init(tick: Int64, state: State) {
        self.tick = tick
        self.state = state
    }
}

/// Spec 4 §10 — the sink's step after a look at the card.
public enum DeckLinkStep: Equatable, Sendable {
    /// Nothing to send now: look again shortly.
    case wait
    /// Send the frame of this tick into the next slot.
    case schedule(tick: Int64)
    /// Send the last frame again into the next slot, so the card never starves.
    case resend
}

/// Spec 4 §10 — "Frames are scheduled two to three ahead on the card's stream
/// time ... If the render thread misses a tick, the sink re-schedules the
/// previous frame so the card never starves."
///
/// Each frame the render thread publishes goes out once and in tick order.
/// With three queued the sink waits. With two queued and the next frame still
/// on the GPU (or not drawn yet) it waits too: the card has a frame of slack,
/// and sending the previous frame again would show it twice and skip the new
/// one, as the run of 2026-11-22 did six times in ten minutes. Only with one
/// left does the previous frame go again.
public enum DeckLinkSchedule {
    /// Frames the sink keeps queued on the card: "two to three ahead".
    public static let depth = 3
    /// Below this many queued, the previous frame goes again rather than wait.
    public static let floor = 2

    /// The step for a card holding `buffered` frames, the last tick sent
    /// (nil before the first), and the frames published since, in any order.
    public static func next(buffered: Int, lastTick: Int64?, candidates: [DeckLinkCandidate]) -> DeckLinkStep {
        if buffered >= depth { return .wait }
        let fresh = candidates.filter { candidate in lastTick.map { candidate.tick > $0 } ?? true }.sorted { $0.tick < $1.tick }
        // GPU work ends in the order it was sent, so an older frame not done while a newer one is has gone
        // (its GPU work failed, or the sink fell so far behind that its receipt was reused): the newer one goes.
        if let ready = fresh.first(where: { $0.state == .ready }) { return .schedule(tick: ready.tick) }
        if buffered >= floor { return .wait }
        return lastTick == nil ? .wait : .resend
    }

    /// Spec 4 §10 — a frame scheduled for a stream time already past is
    /// dropped or shown late by the card: the first slot number from `frame`
    /// on whose stream time is at least a frame ahead of `streamNow`, moved to
    /// two frames ahead when it wasn't. At the start of a run the first frame
    /// is drawn after playback has begun (fault 7 of the loopback runs: the
    /// card dropped or showed late the run's first seven frames).
    public static func catchUp(frame: Int64, start: Int64, streamNow: Int64, rate: FrameRate) -> Int64 {
        let period = DeckLinkSink.frameDuration(frame: 0, rate: rate)
        guard DeckLinkSink.streamTime(start: start, frame: frame, rate: rate) < streamNow + period else { return frame }
        let target = streamNow + 2 * period
        // An estimate in floating point (days of nanoseconds times the rate overflow 64 bits), then exact steps.
        let perSecond = Double(max(1, rate.num)) / Double(max(1, rate.den))
        var moved = max(frame, Int64((Double(target - start) / 1_000_000_000 * perSecond).rounded(.down)) - 1)
        while DeckLinkSink.streamTime(start: start, frame: moved, rate: rate) < target { moved += 1 }
        while moved > frame, DeckLinkSink.streamTime(start: start, frame: moved - 1, rate: rate) >= target { moved -= 1 }
        return moved
    }
}
