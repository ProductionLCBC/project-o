// OEngine — Spec 5 §2 and Spec 4 §10 as corrected 2026-11-28: the sinks of the
// outputs an edit adds, remakes or removes, made off the render thread (Area 17).

import Foundation
import OCore

extension Engine {
    /// Spec 5 §2 as corrected 2026-11-28 — wires the control loop's output
    /// changes to the sinks: once, at construction.
    func attachOutputChanges() {
        control.outputsChanged = { [weak self] change in self?.outputsChanged(change) }
        // Spec 10 §11 — the thumbnail job draws with the same fallback font as the outputs.
        control.engineSettingsChanged = { [weak self] old, new in
            guard let self, new.fallbackFont != old.fallbackFont else { return }
            self.thumbnails?.textCache.fallbackFontChanged(to: new.fallbackFont)
        }
        control.sinksRetired = { [weak self] sinks in
            guard let self else { return }
            for sink in sinks { self.sinkFactory?.retire(sink) }
        }
    }

    /// Spec 4 §10 — "A change of device, kind, format or color range remakes
    /// the sink" (the plan's reading, Spec 5 §2 as corrected): each output a
    /// sink is wanted for gets one from the factory, started and installed in
    /// the table, which hands it to the render thread with the next plan; the
    /// sink it replaces goes on presenting until then, and stops after. On the
    /// control thread when `sinksInline` (the harness), else on a queue of its
    /// own, since a display's window is made on the main thread and a card
    /// takes its time to enable a mode.
    func outputsChanged(_ change: ControlLoop.OutputChange) {
        outputsDidChange?(change, control.runningOutputs)
        guard !change.wanted.isEmpty, let factory = sinkFactory else {
            if !change.wanted.isEmpty {
                log.warning("output \(change.wanted.map(\.number)) changed, and this engine makes no sinks while it runs; they wait for the next start")
            }
            return
        }
        let machine = control.machine
        let pacing = control.pacing
        let grace = control.retireGraceFrames
        let frame = change.frame
        let work: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            for output in change.wanted {
                guard let sink = factory.makeSink(for: output, machine: machine) else {
                    self.log.warning("output \(output.number) is \(output.kind.rawValue): no sink is made for it in v1")
                    continue
                }
                // Spec 4 §10 — a display sink refreshes one frame behind the master tick it can name.
                (sink as? DisplaySink)?.configure(masterRate: pacing.masterRate, ticksPerFrame: pacing.ticksPerFrame(output: output.number))
                // Spec 4 §11 — the embedded audio's lead counts the tick a plan is built ahead of its frame.
                (sink as? DeckLinkSink)?.masterTickNs = pacing.tickNanoseconds
                // A card's port takes one output at a time: the DeckLink sink it replaces lets the port go first, and
                // the card holds its last frame meanwhile. A display's goes on presenting until the new window is up.
                if sink is DeckLinkSink, let held = self.outputSinks[output.number], held is DeckLinkSink { held.stop() }
                if self.isRunning {
                    do { try sink.start() } catch { self.log.error("output \(output.number) did not start: \(error)") }
                }
                // Installed after a slower make, the old sink's grace counts from the frame the change was made at,
                // so it is doubled: nothing the render thread holds is let go early.
                // Spec 4 §2 — "the master clock is adopted again at the same rate" when its card's sink is made again.
                if let master = self.clock as? AdoptableClock, master.output == output.uuid, let deckLink = sink as? DeckLinkSink,
                   let cardClock = deckLink.clock {
                    master.adopt(cardClock)
                    self.scheduler?.returnToFirst()
                    self.log.info("output \(output.number): the master clock follows its new sink's card clock")
                }
                let old = self.outputSinks.install(sink, for: output.number, frame: frame, grace: self.sinksInline ? grace : grace * 2)
                old?.stop()
                // Spec 4 §10 — the embedded audio follows a remade SDI output to its new sink.
                if sink is DeckLinkSink {
                    var feeds: [Int: any StreamAudioDestination] = [:]
                    for (number, held) in self.outputSinks.all { if let card = held as? DeckLinkSink { feeds[number] = card } }
                    self.control.audioDestinationsChanged(feeds)
                }
                self.log.info("output \(output.number): \(old == nil ? "sink made" : "sink made again") (\(output.kind.rawValue) \(output.device))")
            }
        }
        if sinksInline { work() } else { sinkQueue.async(execute: work) }
    }
}
