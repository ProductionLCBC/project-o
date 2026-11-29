// OEngine — Spec 5 §2 and Spec 4 §10 as corrected 2026-11-28: the engine
// process's sinks for the outputs an edit adds or remakes (Area 17).

import AppKit
import Foundation
import OCore

/// Spec 4 §10 — "Display sink. One borderless, opaque window per screen" and
/// "DeckLink sink. The output is enabled in the configured mode"; Spec 5 §2 as
/// corrected 2026-11-28 — an output an edit adds or remakes gets its sink
/// between ticks. A display's sink is made on the main thread and placed on
/// the screen its device names (Spec 10 §2), never another; a DeckLink sink
/// is made for its port in its mode, with the embedded audio channels its
/// audio outputs name. Called on the engine's sink queue.
public final class ProcessSinkFactory: SinkFactory, @unchecked Sendable {
    private let backend: MetalBackend
    private let displays: DisplayOutputs
    private let log: EngineLog

    public init(backend: MetalBackend, displays: DisplayOutputs, log: EngineLog) {
        self.backend = backend
        self.displays = displays
        self.log = log
    }

    public func makeSink(for output: Output, machine: Machine) -> (any OutputSink)? {
        switch output.kind {
        case .display:
            let backend = self.backend
            let log = self.log
            let displays = self.displays
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    let sink = DisplaySink(output: output.number, device: output.device, backend: backend, log: log,
                                           limited: output.colorRange == .limited)
                    displays.add(sink)
                    return sink
                }
            }
        case .sdi:
            let id = output.device.hasPrefix(DetectedPort.devicePrefix) ? String(output.device.dropFirst(DetectedPort.devicePrefix.count)) : output.device
            // Spec 4 §10 — the card's embedded channel count from the Audio Outputs on this SDI output.
            let embedded = machine.audioOutputs.filter { $0.device == .sdiOutput(output.number) }.flatMap(\.channels)
            return DeckLinkSink(output: output.number, persistentID: id, format: output.format,
                                audioChannels: DeckLinkSink.embeddedChannelCount(for: embedded.isEmpty ? [0, 1] : embedded),
                                backend: backend, log: log)
        case .ndi, .multiviewer:
            return nil
        }
    }

    public func retire(_ sink: any OutputSink) {
        guard let display = sink as? DisplaySink else { return }
        let displays = self.displays
        DispatchQueue.main.async { MainActor.assumeIsolated { displays.forget(display) } }
    }
}
