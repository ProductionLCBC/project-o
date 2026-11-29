// OEngine — Spec 4 §10 and §5, Spec 5 §2 as corrected 2026-11-28: the sinks as
// they stand, which an edit of the outputs changes between ticks (Area 17).

import Foundation
import OCore

/// Spec 4 §3 — the rings the render thread publishes completed frames into,
/// by output number, handed over with each plan (`PlanRing`), so the render
/// thread reaches a sink only through what the plan it renders was built
/// for. A value: the render thread copies it and allocates nothing.
public struct SinkSet: Sendable {
    public var rings: [Int: FrameRing]

    public init(rings: [Int: FrameRing] = [:]) {
        self.rings = rings
    }

    public static let empty = SinkSet()
}

/// Spec 4 §10 and Spec 5 §2 as corrected 2026-11-28 — what makes a sink for
/// an output an edit adds or remakes: a display sink with a window on its
/// screen, a DeckLink sink enabled in its mode, or the harness's capturing
/// sink. Off the render thread.
public protocol SinkFactory: AnyObject, Sendable {
    /// A sink for `output`, made and not yet started, or nil when none can be
    /// made for it (a kind v1 doesn't present, Spec 10 §11).
    func makeSink(for output: Output, machine: Machine) -> (any OutputSink)?
    /// A sink that no output uses any more, stopped: whatever it holds beside
    /// its frames (a window, a card's output) goes.
    func retire(_ sink: any OutputSink)
}

/// Spec 4 §5 — "Nothing allocates ... on the render thread"; Spec 4 §10 — a
/// sink per output. The control side's table of sinks: what each output
/// presents through, the `SinkSet` handed to the render thread with each plan,
/// and what was removed, kept for `retireGraceFrames` as textures are, so the
/// render thread never drops a last reference to a ring or a set it read.
/// Read from the API's, the watchdog's and the readback thread too, so every
/// read takes the lock; the render thread never does.
public final class OutputSinks: @unchecked Sendable {
    private let lock = NSLock()
    private var current: [Int: any OutputSink]
    private var published: SinkSet
    private var retired: [(sink: any OutputSink, until: Int64)] = []
    private var retiredSets: [(set: SinkSet, until: Int64)] = []

    public init(_ sinks: [any OutputSink] = []) {
        var byOutput: [Int: any OutputSink] = [:]
        for sink in sinks { byOutput[sink.output] = sink }
        current = byOutput
        published = SinkSet(rings: byOutput.mapValues(\.ring))
    }

    /// The sinks by output number, as they stand.
    public var all: [Int: any OutputSink] {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public subscript(output: Int) -> (any OutputSink)? {
        lock.lock()
        defer { lock.unlock() }
        return current[output]
    }

    public var outputs: [Int] { all.keys.sorted() }

    /// What the next published plan carries to the render thread.
    public var set: SinkSet {
        lock.lock()
        defer { lock.unlock() }
        return published
    }

    /// Spec 5 §2 as corrected — an output's sink, new or remade: the one it
    /// replaces retires after `grace` frames from `frame`, and is returned so
    /// the caller stops it.
    @discardableResult
    public func install(_ sink: any OutputSink, for output: Int, frame: Int64, grace: Int64) -> (any OutputSink)? {
        lock.lock()
        defer { lock.unlock() }
        let old = current[output]
        current[output] = sink
        if let old { retired.append((old, frame + grace)) }
        republish(frame: frame, grace: grace)
        return old
    }

    /// Spec 5 §2 as corrected — "a deleted one's entry goes": its sink
    /// retires, and is returned so the caller stops it.
    @discardableResult
    public func remove(output: Int, frame: Int64, grace: Int64) -> (any OutputSink)? {
        lock.lock()
        defer { lock.unlock() }
        guard let old = current.removeValue(forKey: output) else { return nil }
        retired.append((old, frame + grace))
        republish(frame: frame, grace: grace)
        return old
    }

    /// Spec 5 §2 as corrected — "a renumbered or swapped output keeps the
    /// stack it shows, under its new number, and its sink keeps running":
    /// the sinks move to their new numbers, `map` from old to new.
    public func renumber(_ map: [Int: Int], frame: Int64, grace: Int64) {
        guard !map.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var moved = current
        for old in map.keys { moved[old] = nil }
        for (old, new) in map { if let sink = current[old] { moved[new] = sink } }
        current = moved
        republish(frame: frame, grace: grace)
    }

    /// The sinks whose grace has passed, dropped from the table and returned:
    /// nothing the render thread can still name. Control side, once a build.
    public func sweep(frame: Int64) -> [any OutputSink] {
        lock.lock()
        defer { lock.unlock() }
        retiredSets.removeAll { $0.until <= frame }
        let due = retired.filter { $0.until <= frame }.map(\.sink)
        retired.removeAll { $0.until <= frame }
        return due
    }

    /// The sinks still waiting out their grace, which nothing presents
    /// through: for the tests.
    public var retiring: Int {
        lock.lock()
        defer { lock.unlock() }
        return retired.count
    }

    private func republish(frame: Int64, grace: Int64) {
        retiredSets.append((published, frame + grace))
        published = SinkSet(rings: current.mapValues(\.ring))
    }
}
