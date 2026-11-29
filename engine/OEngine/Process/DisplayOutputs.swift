// OEngine — Spec 10 §2, the display outputs and the screens they wait for.

import AppKit
import Foundation
import OCore

/// Spec 10 §2 — "A display output whose screen isn't there stays `absent` and
/// opens when a screen with its id appears; it never falls back to another
/// screen." Spec 10 §9 — `releaseScreen` "takes every output off the named
/// screen" until `retakeScreen` puts them back. One place watches the Mac's screens and
/// gives each display sink the screen `OutputPlacement` says is its own, at
/// launch and at every change of screens.
@MainActor
public final class DisplayOutputs {
    private var sinks: [Int: DisplaySink]
    private var outputs: [Output]
    private let devices: SystemDevices
    private let log: EngineLog
    /// The screens released this run, by uuid in capitals: from `--released` and from `releaseScreen`.
    public private(set) var released: Set<String>
    private var observer: NSObjectProtocol?
    /// Called on the main actor after the screens changed and the sinks were placed.
    public var onChange: (() -> Void)?

    public init(sinks: [DisplaySink], outputs: [Output], devices: SystemDevices, released: Set<String> = [], log: EngineLog) {
        self.sinks = Dictionary(sinks.map { ($0.output, $0) }, uniquingKeysWith: { first, _ in first })
        self.outputs = outputs
        self.devices = devices
        self.released = Set(released.map { $0.uppercased() })
        self.log = log
    }

    /// Reads the screens and gives each sink its own, or none; a sink whose
    /// screen was released is closed for the rest of the run.
    public func reconcile() {
        devices.refreshScreens()
        let places = OutputPlacement.places(outputs: outputs, screens: devices.keptScreens, released: released)
        for number in sinks.keys.sorted() {
            guard let sink = sinks[number] else { continue }
            switch places[number] ?? .absent {
            case .screen(let uuid):
                sink.place(on: SystemDevices.screen(uuid: uuid))
            case .absent:
                sink.place(on: nil)
            case .released:
                if sink.currentState.phase != .released { sink.release() }
            }
        }
    }

    /// Spec 5 §2 as corrected 2026-11-28 — the outputs as the engine now
    /// runs them, after an edit: a renumbered output's sink keeps its window
    /// under its new number, a removed one's is forgotten (the engine stops
    /// it), and every sink is placed again.
    public func update(outputs: [Output], renumbered: [Int: Int], removed: [Int]) {
        var moved = sinks
        for number in removed { moved[number] = nil }
        for old in renumbered.keys { moved[old] = nil }
        for (old, new) in renumbered { if let sink = sinks[old] { moved[new] = sink } }
        sinks = moved
        self.outputs = outputs
        reconcile()
    }

    /// Spec 5 §2 as corrected 2026-11-28 — the sink of an output an edit
    /// added or remade, placed on its own screen at once; the one it replaces
    /// is the engine's to stop.
    public func add(_ sink: DisplaySink) {
        sinks[sink.output] = sink
        reconcile()
    }

    /// A retired sink, if it is still the one held for its number.
    public func forget(_ sink: DisplaySink) {
        for (number, held) in sinks where held === sink { sinks[number] = nil }
    }

    /// Spec 4 §10 as corrected 2026-11-28 — each kept screen's current mode,
    /// by its output device (`display:<uuid>`), which a display output's
    /// render size follows.
    public var screenModes: [String: VideoFormat] {
        Dictionary(devices.keptScreens.map { ($0.device, $0.mode) }, uniquingKeysWith: { first, _ in first })
    }

    /// Reconciles again at every change of screens, until `stopWatching()`.
    public func watch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcile()
                self?.onChange?()
            }
        }
    }

    public func stopWatching() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    /// Spec 10 §9 — "the engine closes those outputs' windows, reports them
    /// `released`": every display output on the screen with this uuid, now
    /// and for the rest of the run. The outputs released, in number order.
    @discardableResult
    public func release(screen uuid: String) -> [Int] {
        released.insert(uuid.uppercased())
        reconcile()
        let numbers = OutputPlacement.outputs(onScreen: uuid, of: outputs)
        log.info("released screen \(uuid.uppercased()): outputs \(numbers)")
        return numbers
    }

    /// Spec 10 §9 — "Put Back on This Screen sends `retakeScreen` with it:
    /// the engine opens those outputs' windows again, reports them
    /// `presenting`" (corrected 2026-11-24). The screen is no longer
    /// released; its outputs wait for it again and open on it at once if it
    /// is there. The outputs put back, in number order: those on the screen
    /// that were released.
    @discardableResult
    public func retake(screen uuid: String) -> [Int] {
        let key = uuid.uppercased()
        guard released.remove(key) != nil else { return [] }
        let numbers = OutputPlacement.outputs(onScreen: uuid, of: outputs)
        for number in numbers { sinks[number]?.retake() }
        reconcile()
        onChange?()
        log.info("put screen \(key) back: outputs \(numbers)")
        return numbers
    }
}
