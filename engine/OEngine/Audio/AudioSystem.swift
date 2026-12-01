// OEngine — Spec 4 §11, one mix graph per audio output device, and Spec 4
// §12, the audio row: the audio system that owns the graphs (Area 16).

import Foundation
import OCore
import OMach

/// Spec 4 §11 — one media instance's sound across the devices its channel's
/// outputs reach: one `AudioInstance` per graph, each on its own ring, in
/// output-number order. "When a channel is routed to more than one device,
/// the first-numbered device is the clock" (Area 16 reading, approved
/// 2026-11-03: the device of the lowest-numbered Audio Output the channel
/// names), so the first member is the clock.
public final class AudioAttachment: @unchecked Sendable {
    public struct Member: Sendable {
        public let graph: AudioGraph
        public let instance: AudioInstance
    }

    public let handle: InstanceHandle
    public let members: [Member]

    init(handle: InstanceHandle, members: [Member]) {
        self.handle = handle
        self.members = members
    }

    public var clock: Member? { members.first }

    func instance(on graph: AudioGraph) -> AudioInstance? {
        members.first { $0.graph === graph }?.instance
    }
}

/// Spec 4 §11 — "One Core Audio output unit (the HAL output AudioUnit) per
/// distinct device, each with its own render callback"; "SDI embedded audio
/// is an Audio Output whose device is a DeckLink output. Its mix is produced
/// by the same graph on a timer thread". The system builds one graph per
/// distinct device among the machine's Audio Outputs (Spec 1 §3) and one per
/// SDI-embedded output, and is the one face the control loop uses: attach an
/// instance to the outputs its channel names, gain, transport, transitions,
/// mute by output, and the media time from the clock device.
///
/// Spec 4 §12 — "Audio device vanishes: Switch to the Audio Output's
/// configured fallback device if one is set; otherwise drop that output's
/// audio (silence, with a badge) rather than guessing; return when the device
/// reappears." A graph whose device is absent swaps to the fallback of its
/// lowest-numbered output that has one, silencing the outputs on it whose
/// fallback differs; with no fallback present it runs on a silence stand-in
/// that keeps consuming, so the clock and the picture go on. A device absent
/// at launch gets the same rule. The badge is `deviceStates`, carried by the
/// metrics snapshot (Spec 4 §13).
public final class AudioSystem: @unchecked Sendable {
    /// One graph and its standing.
    final class Slot {
        enum Kind {
            case device
            case embedded(sdi: Int)
        }

        let key: String
        let kind: Kind
        let outputs: [AudioOutput]
        let channelCount: Int
        let graph: AudioGraph
        /// The paced feed of an embedded output: its primary device.
        let feed: PacedAudioDevice?
        var standing: AudioDeviceStanding = .silent
        var standIn: String?

        init(key: String, kind: Kind, outputs: [AudioOutput], channelCount: Int, graph: AudioGraph, feed: PacedAudioDevice?) {
            self.key = key
            self.kind = kind
            self.outputs = outputs
            self.channelCount = channelCount
            self.graph = graph
            self.feed = feed
        }

        /// Spec 4 §12 — the fallback the graph follows: the lowest-numbered output's.
        var fallbackKey: String? { outputs.first { $0.fallbackDevice != nil }?.fallbackDevice }
    }

    /// The audio outputs and their graphs as they stand: Spec 5 §2, an edit of
    /// the audio outputs takes effect between ticks (`reconfigure`, Area 17).
    /// Under `lock`; read as a copy.
    public var outputs: [AudioOutput] { lock.withLock { outputTable } }
    public var graphs: [AudioGraph] { slots.map(\.graph) }
    private var slots: [Slot] { lock.withLock { slotTable } }
    private var outputTable: [AudioOutput]
    private var slotTable: [Slot]
    private let factory: any AudioDeviceFactory
    private var destinations: [Int: any StreamAudioDestination]
    private let log: EngineLog
    /// Guards the small state other threads read: whether the system is started, each slot's standing and
    /// stand-in, the channels already noted. Held for a few lines at a time and never while a device opens.
    private let lock = NSLock()
    /// One settle at a time. Held while a device is made and started, which Core Audio can take seconds over
    /// (fourteen, on the dev Mac on 2026-11-16), so only the opening thread and the device-list recheck take it:
    /// never the control thread, the meters, a badge's reader or a stop.
    private let settleLock = NSLock()
    private var started = false
    private var notedChannels: Set<Int> = []
    /// Spec 10 §2 — the instances the meters read: one per attached sound, on its clock device.
    /// Guarded by `meterLock` alone, never by `lock`.
    private var metered: [ObjectIdentifier: AudioInstance] = [:]
    private let meterLock = NSLock()
    /// Spec 4 §12 and §13 — a loss while running is a recovery the soak counts.
    public var onRecovery: (@Sendable (WatchdogRecovery) -> Void)?

    /// `destinations` are the DeckLink sinks by SDI output number, for the
    /// `sdiEmbedded` outputs (Spec 1 §3: `device` is "the SDI output number").
    public init(outputs: [AudioOutput], factory: any AudioDeviceFactory, destinations: [Int: any StreamAudioDestination] = [:], log: EngineLog) {
        outputTable = outputs.sorted { $0.number < $1.number }
        self.factory = factory
        self.destinations = destinations
        self.log = log
        slotTable = AudioSystem.makeSlots(outputs: outputTable, factory: factory, destinations: destinations, log: log)
    }

    /// Spec 4 §11 — one graph per distinct device among the outputs, and one
    /// per SDI-embedded output, each on its silence stand-in until it opens.
    private static func makeSlots(outputs: [AudioOutput], factory: any AudioDeviceFactory,
                                  destinations: [Int: any StreamAudioDestination], log: EngineLog) -> [Slot] {
        var slots: [Slot] = []
        var byKey: [String: [AudioOutput]] = [:]
        var order: [String] = []
        for output in outputs {
            if case .uid = output.device, output.kind == .sdiEmbedded {
                log.warning("audio output \(output.number) is sdiEmbedded but names a Core Audio device; treated as a device output")
            }
            if case .sdiOutput = output.device, output.kind == .device {
                log.warning("audio output \(output.number) is a device output but names an SDI output; treated as embedded")
            }
            let key = AudioDeviceKey.key(for: output)
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(output)
        }
        for key in order {
            let group = byKey[key] ?? []
            let indices = group.flatMap(\.channels)
            if case .sdiOutput(let number)? = group.first?.device {
                // Spec 4 §10 — the card takes 2, 8 or 16 embedded channels.
                let channelCount = DeckLinkSink.embeddedChannelCount(for: indices)
                let destination = destinations[number]
                if destination == nil { log.warning("audio output \(group.map(\.number).map(String.init).joined(separator: ", ")): no SDI output \(number) on this machine; embedded audio goes nowhere") }
                let feed = PacedAudioDevice(name: key, channelCount: channelCount, destination: destination, threaded: true, log: log)
                let graph = AudioGraph(device: feed, outputs: group, key: key, log: log)
                slots.append(Slot(key: key, kind: .embedded(sdi: number), outputs: group, channelCount: channelCount, graph: graph, feed: feed))
            } else {
                let channelCount = max(2, (indices.max() ?? 1) + 1)
                let graph = AudioGraph(device: factory.makeSilenceDevice(name: key, channelCount: channelCount), outputs: group, key: key, log: log)
                slots.append(Slot(key: key, kind: .device, outputs: group, channelCount: channelCount, graph: graph, feed: nil))
            }
        }
        return slots
    }

    /// Spec 5 §2 — "An edit to an output, an audio output or a stack the
    /// engine is using takes effect between ticks"; Spec 10 §11 — the audio
    /// outputs' "label, kind (a device or an SDI output's embedded audio),
    /// device, channels, delay (0 to 1000 ms) and fallback device". The graphs
    /// for the outputs as edited, made at a buffer boundary: a device whose
    /// outputs didn't change keeps its graph and what plays on it; one whose
    /// outputs, channels, delay or fallback changed gets a new graph, which
    /// opens its device as at launch (its silence stand-in until then, Spec 4
    /// §12). The graphs replaced are returned, still running, so the control
    /// loop moves the sound on them first and then hands them to `retire`.
    /// `destinations` are the DeckLink sinks by SDI output number, when they
    /// changed (an SDI output remade). The control thread.
    public func reconfigure(outputs: [AudioOutput], destinations given: [Int: any StreamAudioDestination]? = nil) -> [AudioGraph] {
        let sorted = outputs.sorted { $0.number < $1.number }
        let (old, sinks, wasStarted) = lock.withLock { (slotTable, given ?? destinations, started) }
        let made = AudioSystem.makeSlots(outputs: sorted, factory: factory, destinations: sinks, log: log)
        var next: [Slot] = []
        var fresh: [Slot] = []
        for slot in made {
            let feedSame: Bool
            if case .embedded(let sdi) = slot.kind {
                feedSame = (given == nil) || ((given?[sdi] as AnyObject?) === (destinations[sdi] as AnyObject?))
            } else {
                feedSame = true
            }
            if feedSame, let kept = old.first(where: { $0.key == slot.key && $0.outputs == slot.outputs }) {
                next.append(kept)
            } else {
                next.append(slot)
                fresh.append(slot)
            }
        }
        let replaced = old.filter { slot in !next.contains { $0 === slot } }.map(\.graph)
        lock.withLock {
            slotTable = next
            outputTable = sorted
            destinations = sinks
        }
        guard wasStarted, !fresh.isEmpty else { return replaced }
        for slot in fresh {
            if case .device = slot.kind {
                do { try slot.graph.swapDevice(to: slot.graph.device) } catch { log.error("audio device \(slot.key): its silence stand-in did not start (\(error))") }
            }
        }
        // Spec 4 §12 — each new graph's device opens, or its fallback, or silence, off the control thread.
        let thread = Thread { [self] in
            settleLock.lock()
            defer { settleLock.unlock() }
            guard isStarted else { return }
            for slot in fresh { settle(slot, atStartup: true) }
        }
        thread.name = "o.engine.audio.reslot"
        thread.qualityOfService = .userInitiated
        thread.start()
        log.info("audio outputs changed: \(fresh.map(\.key)) made, \(replaced.map(\.key)) replaced")
        return replaced
    }

    /// The graphs `reconfigure` replaced, stopped once nothing plays on them.
    public func retire(_ graphs: [AudioGraph]) {
        for graph in graphs { graph.stop() }
    }

    /// Spec 4 §11 — the graphs an instance routed to `numbers` would play on,
    /// the clock's first: what tells the control loop a sound must move.
    public func graphsReached(byOutputs numbers: [Int]) -> [AudioGraph] {
        slotsReached(by: numbers).map(\.graph)
    }

    /// The first graph's device, for the harness and the process summary.
    public var device: (any AudioDevice)? { graphs.first?.device }

    public func graph(forOutput number: Int) -> AudioGraph? {
        slots.first { $0.outputs.contains { $0.number == number } }?.graph
    }

    // MARK: - Lifecycle

    /// Spec 4 §11 — open every device; Spec 4 §12 — a device absent at launch
    /// gets its fallback or silence, never a guess; then watch the device list.
    ///
    /// With `openingInBackground` the call returns at once (Adam's answer at
    /// Area 19's third stop, 2026-11-16: the frame clock first, the audio
    /// devices on a thread of their own). Every device's graph runs from that
    /// moment on its silence stand-in, so a channel's clock and its picture go
    /// on, and "an output is silent until its device has opened, as it is for
    /// a device that is absent"; the embedded feeds, which open nothing slow,
    /// start before the call returns. Without it the devices are open when the
    /// call returns, as the harness wants.
    public func start(openingInBackground: Bool = false) {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        if openingInBackground {
            for slot in slots {
                guard case .device = slot.kind else { continue }
                // The stand-in the graph was made with: starting it is quick, and opens nothing.
                do { try slot.graph.swapDevice(to: slot.graph.device) } catch { log.error("audio device \(slot.key): its silence stand-in did not start (\(error))") }
            }
            settleLock.lock()
            for slot in slots {
                if case .embedded = slot.kind { settle(slot, atStartup: true) }
            }
            settleLock.unlock()
        }
        for (_, destination) in destinations {
            destination.observeStream { [weak self] in self?.recheckDevices() }
        }
        let open: @Sendable () -> Void = { [self] in
            settleLock.lock()
            defer { settleLock.unlock() }
            guard isStarted else { return }
            for slot in slots {
                if openingInBackground, case .embedded = slot.kind { continue }
                settle(slot, atStartup: true)
            }
            guard isStarted else { return }
            factory.observeDeviceList { [weak self] in self?.recheckDevices() }
        }
        guard openingInBackground else {
            open()
            return
        }
        let thread = Thread(block: open)
        thread.name = "o.engine.audio.open"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Stops every graph. It doesn't wait for a device that is still opening:
    /// that device is stopped again as soon as it has opened.
    public func stop() {
        lock.lock()
        guard started else {
            lock.unlock()
            return
        }
        started = false
        lock.unlock()
        factory.stopObserving()
        for slot in slots { slot.graph.stop() }
    }

    private var isStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    /// Spec 4 §12 — "Core Audio device notification": every graph checks its
    /// device and moves per the rule. Called by the factory's listener, by a
    /// card starting or stopping, and by the tests after they mark a device
    /// absent or back.
    public func recheckDevices() {
        settleLock.lock()
        defer { settleLock.unlock() }
        guard isStarted else { return }
        for slot in slots { settle(slot, atStartup: false) }
    }

    /// A slot's standing and stand-in, read and written under the state's lock.
    private func standing(of slot: Slot) -> (standing: AudioDeviceStanding, standIn: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (slot.standing, slot.standIn)
    }

    private func set(_ slot: Slot, standing: AudioDeviceStanding, standIn: String?) {
        lock.lock()
        slot.standing = standing
        slot.standIn = standIn
        lock.unlock()
    }

    /// With the settle lock held: moves the graph to `device`. A system that
    /// was stopped while the device opened doesn't keep it running.
    private func move(_ slot: Slot, to device: any AudioDevice) throws {
        try slot.graph.swapDevice(to: device)
        if !isStarted { slot.graph.stop() }
    }

    private func isPrimaryPresent(_ slot: Slot) -> Bool {
        switch slot.kind {
        case .device: return factory.isPresent(key: slot.key)
        case .embedded(let sdi): return destinations[sdi]?.streamTimeNowNs != nil
        }
    }

    private func primaryDevice(for slot: Slot) -> (any AudioDevice)? {
        switch slot.kind {
        case .device: return factory.makeDevice(key: slot.key, channelCount: slot.channelCount)
        case .embedded: return slot.feed
        }
    }

    /// Spec 4 §12 — the rule, in order: the primary when present, else the
    /// fallback when configured and present, else silence. Every change logs
    /// one line per output; a loss while running is a recovery.
    private func settle(_ slot: Slot, atStartup: Bool) {
        let (previous, previousStandIn) = standing(of: slot)
        let numbers = slot.outputs.map(\.number)
        if isPrimaryPresent(slot) {
            if previous == .primary, slot.graph.device.isRunning { return }
            if let device = primaryDevice(for: slot) {
                do {
                    try move(slot, to: device)
                    set(slot, standing: .primary, standIn: nil)
                    for number in numbers {
                        slot.graph.setSilenced(false, output: number)
                        if !atStartup { log.info("audio output \(number): device \(slot.key) back") }
                    }
                    return
                } catch {
                    log.error("audio output \(numbers.map(String.init).joined(separator: ", ")): device \(slot.key) refused to start (\(error)); treating it as absent")
                }
            }
        }
        let wording = previous == .primary && !atStartup ? "lost" : "absent"
        if let fallback = slot.fallbackKey, factory.isPresent(key: fallback) {
            if previous == .fallback, previousStandIn == fallback, slot.graph.device.isRunning { return }
            if let device = factory.makeDevice(key: fallback, channelCount: slot.channelCount) {
                do {
                    try move(slot, to: device)
                    for output in slot.outputs {
                        if output.fallbackDevice == fallback {
                            slot.graph.setSilenced(false, output: output.number)
                            log.warning("audio output \(output.number): device \(slot.key) \(wording); on fallback \(fallback)")
                        } else {
                            slot.graph.setSilenced(true, output: output.number)
                            log.warning("audio output \(output.number): device \(slot.key) \(wording); silent until it returns")
                        }
                    }
                    set(slot, standing: .fallback, standIn: fallback)
                    if previous == .primary, !atStartup { onRecovery?(.audioDeviceLost(slot.key)) }
                    return
                } catch {
                    log.error("audio output \(numbers.map(String.init).joined(separator: ", ")): fallback device \(fallback) refused to start (\(error))")
                }
            }
        }
        // Already silent and running: nothing to do, except at launch, where a graph opened in the background runs on
        // its stand-in from the start and the absence still has to be said.
        if previous == .silent, slot.graph.device.isRunning, !atStartup { return }
        for number in numbers {
            slot.graph.setSilenced(false, output: number)
            if previous == .fallback, let standIn = previousStandIn {
                log.warning("audio output \(number): fallback device \(standIn) lost; silent until a device returns")
            } else {
                log.warning("audio output \(number): device \(slot.key) \(wording); silent until it returns")
            }
        }
        let lostKey = previous == .fallback ? (previousStandIn ?? slot.key) : slot.key
        // A graph already on a silence stand-in, as one opened in the background is from the start, keeps it.
        let current = slot.graph.device as? PacedAudioDevice
        let standIn: any AudioDevice = slot.feed ?? (current?.destination == nil ? current : nil) ?? factory.makeSilenceDevice(name: slot.key, channelCount: slot.channelCount)
        do {
            try move(slot, to: standIn)
        } catch {
            log.error("audio output \(numbers.map(String.init).joined(separator: ", ")): the silence stand-in did not start (\(error))")
        }
        set(slot, standing: .silent, standIn: nil)
        if previous != .silent, !atStartup { onRecovery?(.audioDeviceLost(lostKey)) }
    }

    // MARK: - Attachments (the control thread)

    /// The slots a channel's outputs reach, ordered by the lowest named output on each.
    private func slotsReached(by numbers: [Int]) -> [Slot] {
        var reached: [(slot: Slot, lowest: Int)] = []
        for slot in slots {
            let named = slot.outputs.map(\.number).filter { numbers.contains($0) }
            if let lowest = named.min() { reached.append((slot, lowest)) }
        }
        return reached.sorted { $0.lowest < $1.lowest }.map(\.slot)
    }

    /// How many rings an instance routed to `numbers` needs: one per device reached.
    public func ringCount(forOutputs numbers: [Int]) -> Int {
        slotsReached(by: numbers).count
    }

    /// Spec 4 §11 — "routes it to the numbered audio outputs the channel
    /// names": one instance per device reached, each on its own ring, the
    /// lowest-numbered output's device first as the clock. Nil when no named
    /// output exists on this machine or a graph is full.
    public func attach(handle: InstanceHandle, rings: [AudioRing], outputs numbers: [Int], inMs: Double, syncOffsetMs: Int, gainDb: Double,
                       playing: Bool, channel: Int) -> AudioAttachment? {
        let reached = slotsReached(by: numbers)
        guard !reached.isEmpty else { return nil }
        guard rings.count >= reached.count else {
            log.error("audio: channel \(channel) reaches \(reached.count) devices but has \(rings.count) rings")
            return nil
        }
        var members: [AudioAttachment.Member] = []
        for (i, slot) in reached.enumerated() {
            let ring = rings[i]
            // Spec 10 §2 — a channel's level is measured once, on the first device it reaches, which is its clock.
            let instance = AudioInstance(handle: handle, ring: ring, inMs: inMs, syncOffsetMs: syncOffsetMs,
                                         routing: slot.graph.routing(forAudioOutputs: numbers, instanceChannels: ring.channels),
                                         meterChannel: i == 0 ? channel : 0)
            guard slot.graph.add(instance, gainDb: gainDb) else {
                for member in members { member.graph.remove(member.instance) }
                return nil
            }
            slot.graph.setPlaying(playing, for: instance)
            members.append(AudioAttachment.Member(graph: slot.graph, instance: instance))
        }
        if reached.count > 1 {
            lock.lock()
            let first = notedChannels.insert(channel).inserted
            lock.unlock()
            if first, let clock = reached.first {
                // Spec 4 §11 — "pre-flight notes multi-device routing for that reason": the note, until pre-flight exists.
                log.info("channel \(channel) routes to audio outputs on more than one device; device \(clock.key) (output \(clock.outputs.map(\.number).filter { numbers.contains($0) }.min() ?? 0)) is its clock and the others may drift")
            }
        }
        if let first = members.first {
            meterLock.lock()
            metered[ObjectIdentifier(first.instance)] = first.instance
            meterLock.unlock()
        }
        return AudioAttachment(handle: handle, members: members)
    }

    public func detach(_ attachment: AudioAttachment) {
        meterLock.lock()
        for member in attachment.members { metered[ObjectIdentifier(member.instance)] = nil }
        meterLock.unlock()
        for member in attachment.members { member.graph.remove(member.instance) }
    }

    /// Spec 10 §2 — "Meters: 15 times a second, for each channel whose
    /// content has sound, the peak and RMS level in dBFS since the last
    /// frame, after gain, of its loudest audio channel." The levels since the
    /// last call, one reading per channel that has sound attached now; a
    /// channel crossing from one instance to the next reads both. Called
    /// from the Mach channel's sender, never the audio callback.
    public func takeMeters() -> [MeterReading] {
        // One reader at a time: each instance keeps where its last take stood. The meters have a lock of their own,
        // held for a few atomic reads and never while a device opens: the system's lock is held through a device's
        // start, which can take seconds, and neither the Mach channel's sender nor an attach may wait on that.
        meterLock.lock()
        defer { meterLock.unlock() }
        let instances = Array(metered.values)
        var levels: [Int: (peak: Float, square: Double, frames: Int64)] = [:]
        for instance in instances {
            let taken = instance.takeMeter()
            let so = levels[instance.meterChannel] ?? (0, 0, 0)
            levels[instance.meterChannel] = (max(so.peak, taken.peak), so.square + taken.square, max(so.frames, taken.frames))
        }
        return levels.keys.sorted().compactMap { channel in
            guard let level = levels[channel] else { return nil }
            let rms = level.frames > 0 ? Float((level.square / Double(level.frames)).squareRoot()) : 0
            return MeterReading(channel: channel, peak: MeterReading.decibels(level.peak), rms: MeterReading.decibels(rms))
        }
    }

    /// Spec 4 §11 — "per-instance gain ... with a 50 ms ramp on change", on every device.
    public func setGain(_ db: Double, for attachment: AudioAttachment) {
        for member in attachment.members { member.graph.setGain(db, for: member.instance) }
    }

    public func setPlaying(_ playing: Bool, for attachment: AudioAttachment) {
        for member in attachment.members { member.graph.setPlaying(playing, for: member.instance) }
    }

    /// Spec 4 §11 — the audio transition between a channel's outgoing and
    /// incoming instance, on every device either reaches.
    public func startTransition(outgoing: AudioAttachment?, incoming: AudioAttachment?, type: AudioTransitionType, ms: Int, offsetMs: Int,
                                easing: Easing = .linear) {
        var graphs: [AudioGraph] = []
        for member in (outgoing?.members ?? []) + (incoming?.members ?? []) where !graphs.contains(where: { $0 === member.graph }) {
            graphs.append(member.graph)
        }
        for graph in graphs {
            graph.startTransition(outgoing: outgoing?.instance(on: graph), incoming: incoming?.instance(on: graph), type: type, ms: ms, offsetMs: offsetMs,
                                  easing: easing)
        }
    }

    /// Spec 4 §11 — "Mute of an audio output zeroes that device's mix with a 20 ms ramp".
    public func setMuted(_ muted: Bool, output number: Int) {
        graph(forOutput: number)?.setMuted(muted, output: number)
    }

    /// Spec 4 §2 and §11 — the instance's media time on its clock device.
    public func mediaTimeMs(of attachment: AudioAttachment) -> Double {
        guard let clock = attachment.clock else { return 0 }
        return clock.graph.mediaTimeMs(of: clock.instance)
    }

    /// Spec 4 §11 as corrected 2026-11-30 — the clock device's host time now, nil with no clock device.
    public func hostTimeNowNs(of attachment: AudioAttachment) -> Int64? {
        attachment.clock?.graph.hostTimeNowNs
    }

    /// Spec 4 §11 as corrected 2026-11-30 — the instance's media time at a host time on its clock device: "The video
    /// pass reads that clock at the time of the frame it draws".
    public func mediaTimeMs(of attachment: AudioAttachment, atHostNs hostNs: Int64) -> Double {
        guard let clock = attachment.clock else { return 0 }
        return clock.instance.mediaTimeMs(atHostNs: hostNs)
    }

    // MARK: - Measurement (Spec 4 §13)

    public var underruns: Int64 { graphs.reduce(0) { $0 + $1.underruns } }

    /// "audio underruns per device", keyed by the graph's primary device.
    public var underrunsByDevice: [String: Int64] {
        var out: [String: Int64] = [:]
        for graph in graphs { out[graph.key] = graph.underruns }
        return out
    }

    /// Spec 4 §12 — the badge: each device's standing, its outputs and its underruns.
    public var deviceStates: [AudioDeviceSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return slotTable.map {
            AudioDeviceSnapshot(device: $0.key, outputs: $0.outputs.map(\.number), standing: $0.standing, standIn: $0.standIn, underruns: Int($0.graph.underruns))
        }
    }
}
