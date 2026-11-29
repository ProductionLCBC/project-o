// OEngine — Spec 4 §14, "a texture-capturing sink".

import Foundation
import OCore
import Synchronization

/// Spec 4 §14 — the harness's sink: presents on the software clock's cadence
/// and keeps what it presented. With the recording backend it keeps the
/// completed-frame records; with the Metal backend the harness reads the
/// stack texture back into a `CapturedFrame` for golden comparison.
public final class CapturingSink: OutputSink, @unchecked Sendable {
    public let output: Int
    public let encode: EncodeKind = .capture
    public let ring = FrameRing()
    public let presents = PresentRing()
    private let lastPresentNs = Atomic<Int64>(0)
    private let lock = NSLock()
    private var presented: [CompletedFrame] = []
    private var rePresented: Int64 = 0
    private var lastPresentedTick: Int64 = -1
    /// Set by the harness: whether a receipt's work has completed.
    public var isComplete: @Sendable (EncodeReceipt) -> Bool = { _ in true }
    /// Set by the harness with a Metal backend: read the frame back.
    public var capture: (@Sendable (CompletedFrame) -> CapturedFrame?)?
    private var captured: CapturedFrame?

    public init(output: Int) {
        self.output = output
    }

    public var lastPresent: MonotonicTime { MonotonicTime(nanoseconds: lastPresentNs.load(ordering: .acquiring)) }

    public func start() throws {}
    public func stop() {}

    /// Spec 4 §2 — "presents the newest one on its own cadence": take the
    /// newest completed frame; re-present and count a drop when none is new.
    public func present(now: MonotonicTime) {
        lock.lock()
        defer { lock.unlock() }
        if let newest = ring.newest, isComplete(newest.receipt), newest.tick != lastPresentedTick {
            presented.append(newest)
            lastPresentedTick = newest.tick
            if let capture { captured = capture(newest) }
            // Spec 4 §13 — "present latency (tick to vsync ...)": the present time minus the tick's reference.
            presents.write(PresentRecord(output: output, frame: newest.tick, rePresented: false,
                                         latencyNs: max(0, now.nanoseconds - newest.referenceNs), completion: .completed, dropsSinceStart: rePresented))
        } else if lastPresentedTick >= 0 {
            rePresented += 1
            presents.write(PresentRecord(output: output, frame: lastPresentedTick, rePresented: true, latencyNs: 0,
                                         completion: nil, dropsSinceStart: rePresented))
        }
        lastPresentNs.store(now.nanoseconds, ordering: .releasing)
    }

    /// Every frame presented so far, oldest first.
    public var presentedFrames: [CompletedFrame] {
        lock.lock()
        defer { lock.unlock() }
        return presented
    }

    public var rePresentCount: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return rePresented
    }

    /// The last frame read back, when a capture closure is set.
    public var lastCaptured: CapturedFrame? {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }
}

/// Spec 5 §2 and Spec 4 §10 as corrected 2026-11-28 — the harness's
/// `SinkFactory`: a capturing sink for each display or SDI output, at launch
/// and for every output an edit adds or remakes, set up as the harness's own
/// (`configure`); and a count of the ones it retired.
public final class CapturingSinkFactory: SinkFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var configureSink: @Sendable (CapturingSink) -> Void
    private var retiredOutputs: [Int] = []
    private var madeOutputs: [Int] = []

    public init(configure: @escaping @Sendable (CapturingSink) -> Void = { _ in }) {
        configureSink = configure
    }

    /// How each new sink is set up.
    public var configure: @Sendable (CapturingSink) -> Void {
        get { lock.withLock { configureSink } }
        set { lock.withLock { configureSink = newValue } }
    }

    /// The outputs a sink was made for, in order, launch's included.
    public var made: [Int] { lock.withLock { madeOutputs } }
    /// The outputs whose retired sinks were let go, in order.
    public var retired: [Int] { lock.withLock { retiredOutputs } }

    public func makeSink(for output: Output, machine: Machine) -> (any OutputSink)? {
        guard output.kind == .display || output.kind == .sdi else { return nil }
        let sink = CapturingSink(output: output.number)
        configure(sink)
        lock.withLock { madeOutputs.append(output.number) }
        return sink
    }

    public func retire(_ sink: any OutputSink) {
        lock.withLock { retiredOutputs.append(sink.output) }
    }
}
