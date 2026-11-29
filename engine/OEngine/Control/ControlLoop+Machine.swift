// OEngine — Spec 5 §2 and Spec 4 §2 as corrected 2026-11-28: the machine's
// outputs and settings, as an edit, an undo, a redo or a restore leaves them,
// applied between ticks (Area 17).

import Foundation
import OCore
import OFormats

extension ControlLoop {
    /// What one build changed of the running outputs: for the engine, which
    /// makes and retires the sinks, for the log and for the tests. Numbers
    /// are the outputs' new ones, but for `removed`, which are the old.
    public struct OutputChange: Equatable, Sendable {
        public var frame: Int64
        /// Outputs a sink is wanted for: new ones, and ones whose device,
        /// kind, format or color range changed (`remade`), each as it runs now.
        public var wanted: [Output] = []
        public var added: [Int] = []
        public var remade: [Int] = []
        public var removed: [Int] = []
        /// Spec 5 §2 as corrected — renumbered or swapped, old number to new;
        /// the sink keeps running under the new number.
        public var renumbered: [Int: Int] = [:]
        /// Spec 4 §2 as corrected — the outputs whose edit waits for the next start.
        public var waiting: [Int] = []

        public init(frame: Int64) {
            self.frame = frame
        }

        public var isEmpty: Bool {
            wanted.isEmpty && removed.isEmpty && renumbered.isEmpty && waiting.isEmpty
        }
    }

    /// Spec 4 §10 as corrected 2026-11-28 — the screens' current modes, by
    /// device, from the process when the screens change. Any thread; the
    /// next build reads them, and a display output whose mode changed is
    /// rebuilt at its screen's size.
    /// Spec 4 §10 — the DeckLink sinks by SDI output number, after an edit
    /// made one again: the embedded audio feeds the new sink from the next
    /// build. Any thread.
    public func audioDestinationsChanged(_ destinations: [Int: any StreamAudioDestination]) {
        screenLock.lock()
        pendingAudioDestinations = destinations
        screenLock.unlock()
    }

    /// Spec 10 §11 — a new media root, from the process once an edit changed
    /// it; the next build resolves media from it. Any thread.
    public func mediaFoldersChanged(_ folders: MediaFolders) {
        screenLock.lock()
        pendingMedia = folders
        screenLock.unlock()
    }

    public func screensChanged(_ modes: [String: VideoFormat]) {
        screenLock.lock()
        pendingScreenModes = modes
        screenLock.unlock()
    }

    /// Spec 5 §2 as corrected 2026-11-28 — "An edit to an output, an audio
    /// output or a stack the engine is using takes effect between ticks";
    /// "The outputs follow `outputs.json` the same way"; Spec 4 §2 as
    /// corrected — "An edit of the outputs between ticks ... recomputes the
    /// pacing at the running tick: an output whose rate the running tick
    /// paces takes effect at once, and an edit that needs another tick ... is
    /// saved, its output keeps running as it was, and the `engine` topic
    /// reports a restart waiting".
    ///
    /// Once a build, after its commands have run and before the textures are
    /// made again, so the plan names the outputs as they now run. Costs
    /// nothing on a build where neither the roots nor the screens changed.
    func applyMachine(frame: Int64) {
        screenLock.lock()
        let modes = pendingScreenModes
        pendingScreenModes = nil
        let folders = pendingMedia
        pendingMedia = nil
        let destinations = pendingAudioDestinations
        pendingAudioDestinations = nil
        screenLock.unlock()
        // Spec 4 §10 — "embedded audio follows its SDI output when that output is remade" (the plan's reading).
        if let destinations, let audio {
            let replaced = audio.reconfigure(outputs: machine.audioOutputs, destinations: destinations)
            for channel in model.channels.keys.sorted() {
                guard var runtime = model.channels[channel], case .media(var m) = runtime.live, let attachment = m.audio,
                      attachment.members.contains(where: { member in replaced.contains { $0 === member.graph } }) else { continue }
                resumeAudio(&m, channel: channel, frame: frame)
                runtime.live = .media(m)
                model.channels[channel] = runtime
            }
            audio.retire(replaced)
        }
        // Spec 10 §11 — "Changing the media root ... saying that media not found there will show missing": the
        // control side resolves from the new folders now, and the walk the process asked for says what is there.
        if let folders {
            media = folders
            log.info("frame \(frame): the media root is \(folders.mediaRoot?.path ?? "not read here")")
        }
        if let modes { screenModes = modes }
        guard lastRootsChanged || modes != nil else { return }
        applySettings(frame: frame)
        applyOutputs(frame: frame)
        applyAudioOutputs(frame: frame)
    }

    /// Spec 5 §2 — "An edit to an output, an audio output or a stack the
    /// engine is using takes effect between ticks": the audio system takes
    /// the outputs as edited (`AudioSystem.reconfigure`), and each sound whose
    /// devices that changes moves to them, "re-attached at its current media
    /// time with a ramp, never from its in-point" (the plan's reading): a
    /// sound that reaches a device it didn't before starts on it there too.
    /// The graphs replaced stop once nothing plays on them.
    func applyAudioOutputs(frame: Int64) {
        guard machine.audioOutputs != appliedAudioOutputs else { return }
        appliedAudioOutputs = machine.audioOutputs
        guard let audio else { return }
        let replaced = audio.reconfigure(outputs: machine.audioOutputs)
        var moved: [Int] = []
        for channel in model.channels.keys.sorted() {
            guard var runtime = model.channels[channel], case .media(var m) = runtime.live, !m.missing, m.ready,
                  let entry = m.entry, entry.hasAudio, entry.kind != .image else { continue }
            let outputs = library.channel(channel)?.audioOutputs ?? []
            let reached = audio.graphsReached(byOutputs: outputs)
            if let attachment = m.audio {
                let same = reached.count == attachment.members.count
                    && zip(reached, attachment.members).allSatisfy { $0 === $1.graph }
                    && !attachment.members.contains { member in replaced.contains { $0 === member.graph } }
                if same { continue }
            } else if reached.isEmpty {
                continue
            }
            resumeAudio(&m, channel: channel, frame: frame)
            runtime.live = .media(m)
            model.channels[channel] = runtime
            moved.append(channel)
        }
        audio.retire(replaced)
        log.info("frame \(frame): the audio outputs changed" + (moved.isEmpty ? "" : "; the sound of channel \(moved.map(String.init).joined(separator: ", ")) moved with them"))
    }

    /// The outputs as they run: the documents' outputs with each display at
    /// its screen's current size (Spec 4 §10 as corrected), but for one the
    /// running tick can't pace, which keeps the configuration it runs with
    /// or, new, waits for the next start.
    func applyOutputs(frame: Int64) {
        let tick = pacing.masterRate
        let running = Dictionary(runningOutputs.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        var change = OutputChange(frame: frame)
        var effective: [Output] = []
        for document in machine.outputs {
            let output = sized(document)
            if (try? OutputPacing(outputs: [output], tick: tick)) != nil {
                effective.append(output)
                continue
            }
            change.waiting.append(document.number)
            guard var was = running[document.uuid] else { continue }
            was.number = document.number
            was.label = document.label
            was.defaultStack = document.defaultStack
            was.transitions = document.transitions
            effective.append(was)
        }
        let paced: Pacing
        do {
            paced = try Pacing(outputs: effective, tick: tick)
        } catch {
            // Each output alone paces at the tick, so together they do; were it otherwise, nothing changes.
            log.error("frame \(frame): the outputs as edited can't be paced at the running tick (\(error)); they run as they were")
            return
        }
        let waiting = !change.waiting.isEmpty
        if waiting != restartWaiting {
            restartWaiting = waiting
            if waiting {
                log.warning("frame \(frame): output \(change.waiting.map(String.init).joined(separator: ", ")) changed to a rate the running tick (\(OutputPacing.words(tick))) can't pace; saved, and waiting for the next start")
            }
        }

        let now = Dictionary(effective.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        for old in runningOutputs {
            guard let new = now[old.uuid] else {
                change.removed.append(old.number)
                continue
            }
            if new.number != old.number { change.renumbered[old.number] = new.number }
            if ControlLoop.remakes(old, new) {
                change.remade.append(new.number)
                change.wanted.append(new)
            }
        }
        for new in effective where running[new.uuid] == nil {
            change.added.append(new.number)
            change.wanted.append(new)
        }
        // Spec 4 §5 — the stacks are sized from the outputs as they run: any change to them is a reason to rebuild.
        if effective != runningOutputs { outputsResized = true }
        runningOutputs = effective
        pacing = paced
        model.syncOutputs(to: effective, renumbered: change.renumbered)
        change.added.sort()
        change.remade.sort()
        change.removed.sort()
        lastOutputChange = change.isEmpty ? nil : change
        guard !(change.wanted.isEmpty && change.removed.isEmpty && change.renumbered.isEmpty) else { return }
        log.info("frame \(frame): outputs changed: +\(change.added) -\(change.removed) ~\(change.remade)"
                 + (change.renumbered.isEmpty ? "" : " renumbered \(change.renumbered.sorted { $0.key < $1.key })"))
        if let outputSinks {
            // A renumber keeps the sink; a removed output's retires after the grace, as a texture does (Spec 4 §5).
            outputSinks.renumber(change.renumbered, frame: frame, grace: retireGraceFrames)
            for number in change.removed {
                if let old = outputSinks.remove(output: number, frame: frame, grace: retireGraceFrames) { old.stop() }
            }
        }
        outputsChanged?(change)
    }

    /// Spec 4 §10 — whether a change to an output remakes its sink: its
    /// device, kind, color range or genlock, or, for SDI, its format. A
    /// display's window is at its screen's mode whatever its size, so a new
    /// size alone (a mode change of its screen) only resizes the stack it shows.
    static func remakes(_ old: Output, _ new: Output) -> Bool {
        if new.kind != old.kind || new.device != old.device || new.colorRange != old.colorRange || new.genlock != old.genlock { return true }
        if new.kind == .display {
            return new.format.rate.reduced != old.format.rate.reduced || new.format.interlaced != old.format.interlaced
        }
        return new.format != old.format
    }

    /// Spec 4 §10 as corrected 2026-11-28 — "A display output's render size
    /// follows its screen's current mode": its format's size is the mode's,
    /// while the screen is there; its rate stays its format's, which the tick
    /// paces (Spec 4 §2).
    func sized(_ output: Output) -> Output {
        guard output.kind == .display, let mode = screenModes[output.device] else { return output }
        var sized = output
        sized.format.width = mode.width
        sized.format.height = mode.height
        return sized
    }

    /// Spec 10 §11 — "Each change ... applies at once (S12)": the settings an
    /// edit changed that the control loop reads itself (the time zone and
    /// format, the timer and popup counts), and the rest handed to the
    /// process (`settingsChanged`).
    func applySettings(frame: Int64) {
        let new = machine.settings
        let old = appliedSettings
        guard new != old else { return }
        appliedSettings = new
        // Spec 6 §5 — `[Time]` "in the machine's time zone", in "The machine's `timeFormat`".
        if new.timeZone != old.timeZone || new.timeFormat != old.timeFormat {
            variables.update(settings: new)
        }
        // Spec 5 §2 as corrected — "lowering one drops the slots above it, a running timer or a set popup with
        // them, and raising one adds empty slots".
        if new.timers != old.timers {
            timers.resize(to: new.timers)
            // `[Timer N]` resolves for the slots there are now, as `[Popup N]` does below.
            variables.update(settings: new)
            log.info("frame \(frame): \(new.timers) timer slot\(new.timers == 1 ? "" : "s")")
        }
        // Spec 10 §11 — the fallback font reaches the text cache at once; the thumbnail job's follows (`engineSettingsChanged`).
        if new.fallbackFont != old.fallbackFont {
            (text as? TextCache)?.fallbackFontChanged(to: new.fallbackFont)
            log.info("frame \(frame): the fallback font is \(new.fallbackFont)")
        }
        if new.popups != old.popups {
            variables.update(settings: new)
            log.info("frame \(frame): \(new.popups) popup slot\(new.popups == 1 ? "" : "s")")
        }
        engineSettingsChanged?(old, new)
        settingsChanged?(old, new)
    }
}

extension ControlModel {
    /// Spec 5 §2 as corrected 2026-11-28 — each running output's runtime (its
    /// switch and its blackout) under its number now: a renumbered one's moves
    /// with it, a removed one's goes, and a new one starts at rest.
    mutating func syncOutputs(to outputs: [Output], renumbered: [Int: Int]) {
        var moved: [Int: OutputRuntime] = [:]
        for (number, runtime) in self.outputs {
            let to = renumbered[number] ?? number
            if outputs.contains(where: { $0.number == to }) { moved[to] = runtime }
        }
        self.outputs = moved
    }
}
