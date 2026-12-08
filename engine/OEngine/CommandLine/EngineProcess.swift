// OEngine — Spec 4 §15, "a headless OEngine process driven over OSC, with
// the fixture library from Spec 1 on disk": the engine assembled from a
// library root and a machine root over the real backend, clocks, sinks and
// devices.

import AppKit
import Foundation
import OCore
import OMach
import OFormats
import Synchronization

public enum ProcessError: Error, CustomStringConvertible {
    case missingArgument(String)
    case badArgument(String, String)

    public var description: String {
        switch self {
        case .missingArgument(let name): return "missing \(name)"
        case .badArgument(let name, let value): return "bad value for \(name): \(value)"
        }
    }
}

/// Spec 1 §2 — the two roots loaded through OFormats, with their reports and
/// the snapshots they were loaded from, which the writer starts from (Spec 5 §2).
public struct LoadedRoots: Sendable {
    public var library: Library
    public var machine: Machine
    public var libraryRoot: URL
    public var machineRoot: URL
    public var mediaRoot: URL
    /// Spec 8 §2 — the media root and `machine/media/`, which locations read against.
    public var media: MediaFolders
    public var libraryReport: ValidationReport
    public var machineReport: ValidationReport
    public var librarySnapshot: RootSnapshot
    public var machineSnapshot: RootSnapshot

    /// Spec 1 §5 — both roots read; Spec 8 §2 — with `places`, a media root
    /// where media may not live isn't read (the engine process gives this
    /// Mac's; tests read media wherever their copies are).
    public static func load(libraryRoot: URL, machineRoot: URL, places: MediaPlaces? = nil) throws -> LoadedRoots {
        let librarySnapshot = try LocalFiles.snapshot(ofRoot: libraryRoot)
        let machineSnapshot = try LocalFiles.snapshot(ofRoot: machineRoot)
        let (library, libraryReport) = Loader.library(from: librarySnapshot)
        let (machine, machineReport) = Loader.machine(from: machineSnapshot)
        let media = MediaFolders.of(machineRoot: machineRoot, settings: machine.settings, places: places)
        let mediaRoot = media.mediaRoot ?? URL(fileURLWithPath: machine.settings.mediaRoot, relativeTo: machineRoot).standardizedFileURL
        return LoadedRoots(library: library, machine: machine, libraryRoot: libraryRoot, machineRoot: machineRoot, mediaRoot: mediaRoot, media: media,
                           libraryReport: libraryReport, machineReport: machineReport,
                           librarySnapshot: librarySnapshot, machineSnapshot: machineSnapshot)
    }

    public var issueLines: [String] { libraryReport.lines + machineReport.lines }
    public var hasErrors: Bool { (libraryReport.issues + machineReport.issues).contains { $0.severity == .error } }
    /// Spec 2 §2 — the ids an abbreviated hash expands against: every id the
    /// two indexes name, their `replaced` maps included (Spec 8 §2).
    public var mediaIDs: Set<String> { MediaResolver.knownIds(library: library.mediaIndex, machine: machine.mediaLocal) }
}

/// Spec 4 §15 — the `oengine` process: the Metal backend, a display sink per
/// display output, on its own screen or waiting for it (Spec 10 §2), a
/// DeckLink sink per SDI output, the master clock (the DeckLink clock when
/// the card is there, else the display link of the first display output with
/// a screen, with the timer as the last fallback, Spec 4 §2), the real
/// sources, posters and text cache, the audio graph on the machine's device,
/// the OSC server on the machine's port with feedback to its targets, and the
/// black box.
public final class EngineProcess: @unchecked Sendable {
    public struct Options: Sendable {
        public var oscPort: Int?
        public var blackBoxFolder: URL?
        public var audio = true
        /// Spec 10 §2 — whether this launch is a relaunch; Area 19 sets it
        /// from `--relaunch` and from how the last run ended in this boot.
        public var relaunch = false
        /// Spec 10 §2 — when the Mac started, in milliseconds since 1970: a run
        /// that "ended without a stop in this boot of the Mac" makes the next
        /// launch a relaunch without the flag. Nil when it isn't known.
        public var bootedAtMs: Int64?
        /// Spec 10 §2 — "`--released display:<uuid>` for each screen [the
        /// app] has released while it runs": screens whose outputs stay
        /// closed from the start of this run.
        public var released: [String] = []
        /// Spec 10 §2 — the LAN API's wire; nil opens no listener, which is what a test or a run with `--no-lan`
        /// wants.
        public var lan: LanOptions?
        /// Spec 10 §12 — where the passcode and the API token live: the login keychain for the app's engines; nil
        /// keeps both in memory for the run and never touches the Keychain, as a test or a run with `--no-lan`
        /// wants (Area 18 reading).
        public var secrets: (any SecretStore)?
        /// Spec 10 §12 — what checks an administrator's authorization for `resetPasscode`.
        public var administrator: any AdministratorCheck = SystemAdministratorCheck()
        /// Spec 4 §15 — whether each SDI frame carries the frame stamp the
        /// capture check reads (`--stamp-sdi`); never in a show.
        public var stampSDI = false

        public init() {}
    }

    /// Spec 10 §2, "The LAN API" — what the listener runs on, a seam (Spec 4 §14). The token it checks comes from
    /// the engine's keeper of secrets (Area 18).
    public struct LanOptions: Sendable {
        public var server: any LanServer

        public init(server: any LanServer) {
            self.server = server
        }
    }

    public let roots: LoadedRoots
    public let options: Options
    public let log: EngineLog
    public let backend: MetalBackend
    public let engine: Engine
    public let osc: OSCServer?
    public let blackBox: BlackBox?
    public let textCache: TextCache
    public let audio: AudioSystem?
    public let displaySinks: [DisplaySink]
    public let deckLinkSinks: [DeckLinkSink]
    /// Spec 10 §3 — the devices this Mac has, for the `devices` query and topic.
    public let devices: SystemDevices
    /// Spec 10 §2 — the display outputs and the screens they wait for.
    public let displayOutputs: DisplayOutputs
    /// Spec 10 §2 — the activity and the sleep assertion.
    public let power = SystemPower()
    /// Spec 10 §2 — the local socket, once the engine takes commands.
    public private(set) var socket: LocalSocket?
    /// Spec 10 §2 — the LAN API's listener, when this run has one.
    public private(set) var lan: LanListener?
    /// Spec 10 §11 — where the settings an edit changed are applied, off the control thread.
    private let settingsQueue = DispatchQueue(label: "o.engine.settings", qos: .userInitiated)
    /// Spec 1 §8 — documents that change on disk under the engine are reloaded.
    public private(set) var watcher: DiskWatcher
    /// Spec 8 §2 — the media worker and the poster loader, which a new media root reaches (Spec 10 §11).
    public private(set) var mediaWorker: MediaWorker?
    private var posters: ImagePosterProvider?
    private let startedAt = MonotonicClock.now()

    @MainActor
    public init(roots: LoadedRoots, options: Options = Options(), log: EngineLog = EngineLog(category: "process")) throws {
        self.roots = roots
        self.options = options
        self.log = log
        let library = roots.library
        let machine = roots.machine
        backend = try MetalBackend(log: log)
        // Spec 4 §7 — the pipeline cache is built at launch, not on a tick.
        let warmStart = MonotonicClock.now()
        let pipelines = backend.warmUp()
        log.info("warm-up: \(pipelines) channel pipelines in \((MonotonicClock.now() - warmStart) / 1_000_000) ms")

        // Sinks, one per output (Spec 4 §10). Spec 10 §2 — a display output is given its own screen or none:
        // "it never falls back to another screen".
        let devices = SystemDevices()
        self.devices = devices
        let released = Set(options.released.compactMap { DetectedScreen.uuid(ofDevice: $0) })
        var sinks: [any OutputSink] = []
        var displays: [DisplaySink] = []
        var deckLinks: [DeckLinkSink] = []
        for output in machine.outputs.sorted(by: { $0.number < $1.number }) {
            switch output.kind {
            case .display:
                let sink = DisplaySink(output: output.number, device: output.device, backend: backend, log: log,
                                       limited: output.colorRange == .limited)
                displays.append(sink)
                sinks.append(sink)
            case .sdi:
                let id = output.device.hasPrefix("decklink:") ? String(output.device.dropFirst("decklink:".count)) : output.device
                // Spec 4 §10 — the card's embedded channel count from the Audio Outputs on this SDI output.
                let embedded = machine.audioOutputs.filter { $0.device == .sdiOutput(output.number) }.flatMap(\.channels)
                let sink = DeckLinkSink(output: output.number, persistentID: id, format: output.format,
                                        audioChannels: DeckLinkSink.embeddedChannelCount(for: embedded.isEmpty ? [0, 1] : embedded), backend: backend, log: log)
                deckLinks.append(sink)
                sinks.append(sink)
            case .ndi, .multiviewer:
                log.warning("output \(output.number) is \(output.kind.rawValue): not in the spike, skipped")
            }
        }
        displaySinks = displays
        deckLinkSinks = deckLinks
        // Spec 10 §2 — each display sink gets the screen its output names, or stays absent; the screens named
        // by `--released` keep their outputs closed. The same rule runs again at every change of screens.
        displayOutputs = DisplayOutputs(sinks: displays, outputs: machine.outputs, devices: devices, released: released, log: log)
        displayOutputs.reconcile()
        displayOutputs.watch()
        for (number, place) in OutputPlacement.places(outputs: machine.outputs, screens: devices.keptScreens, released: released).sorted(by: { $0.key < $1.key }) {
            log.info("output \(number): \(place)")
        }

        // Clocks (Spec 4 §2): DeckLink hardware when present, else the display link of the first display output
        // that has its screen, then the timer. With no output on a screen the engine runs on the timer.
        let timer = TimerClock()
        var master: any MasterClock = timer
        var fallbacks: [any MasterClock] = []
        var displayLink: DisplayLinkClock?
        if let uuid = OutputPlacement.clockScreen(outputs: machine.outputs, screens: devices.keptScreens, released: released),
           let screen = SystemDevices.screen(uuid: uuid) {
            let link = DisplayLinkClock(screen: screen)
            displayLink = link
            master = link
            fallbacks = [timer]
        }
        if DeckLinkSink.sdkAvailable, let first = deckLinks.first {
            try first.start()
            if let clock = first.clock {
                // Spec 4 §2 — through a stand-in, so a remade sink's card clock is adopted again (Area 17).
                master = AdoptableClock(clock, output: machine.outputs.first { $0.number == first.output }?.uuid)
                fallbacks = displayLink.map { [$0 as any MasterClock, timer] } ?? [timer]
            }
        }

        // Sources, posters, text, variables (Spec 4 §6, §8). Spec 6 §4 — the bundled fonts are registered "at
        // launch and before the first raster".
        let sourceFactory = MediaSourceFactory(backend: backend, log: log)
        // Spec 4 §5 — "Half the channel render size": half the largest channel's, loaded off the control thread.
        let geometry = MachineGeometry(library: library, machine: machine)
        let posters = ImagePosterProvider(backend: backend, media: roots.media,
                                          fit: ImagePosterProvider.fit(channels: library.channels.map { geometry.channelSize($0.number) }), log: log)
        self.posters = posters
        FontLibrary.shared.register(log: log)
        textCache = TextCache(renderer: CoreTextLineRasterizer(fallbackFont: machine.settings.fallbackFont), backend: backend, log: log)
        let variables = VariableProvider(settings: machine.settings)

        // Audio (Spec 4 §11): one graph per distinct device over the HAL factory, and one per SDI-embedded
        // output over its DeckLink sink; a device absent at launch gets its fallback or silence (Spec 4 §12).
        var system: AudioSystem?
        if options.audio, !machine.audioOutputs.isEmpty {
            var destinations: [Int: any StreamAudioDestination] = [:]
            for sink in deckLinks { destinations[sink.output] = sink }
            system = AudioSystem(outputs: machine.audioOutputs, factory: HALAudioDeviceFactory(log: log), destinations: destinations, log: log)
        }
        audio = system

        // Spec 8 §4 — the machine's hash cache, which the launch's look at each location reads.
        let mediaCache = LocalFiles.mediaCache(machineRoot: roots.machineRoot)
        engine = try Engine(library: library, machine: machine, media: roots.media, backend: backend, clock: master,
                            fallbackClocks: fallbacks, sinks: sinks, sourceFactory: sourceFactory, posters: posters, text: textCache,
                            variables: variables, audio: system, mediaCache: mediaCache, log: log)
        // Spec 5 §2 — edits are written to the roots they were loaded from.
        engine.control.attachDocuments(libraryRoot: roots.libraryRoot, machineRoot: roots.machineRoot,
                                       librarySnapshot: roots.librarySnapshot, machineSnapshot: roots.machineSnapshot)
        // Spec 4 §15 — a capture run's SDI frames carry the stamp the capture check reads; a show's never do.
        if options.stampSDI {
            engine.control.stampedOutputs = Set(machine.outputs.filter { $0.kind == .sdi }.map(\.number))
            log.info("SDI frames carry the capture stamp: outputs \(engine.control.stampedOutputs.sorted())")
        }
        let control = engine.control
        // Spec 8 §2 — the media worker; Spec 8 §3 — the app's staging folder, which the engine empties at launch.
        let staging = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Project O/Staging", isDirectory: true)
        let render = engine.render
        let worker = MediaWorker(folders: roots.media, machineRoot: roots.machineRoot, staging: staging,
                                 seams: .live(blocked: { render.isSkippingAux }), log: log)
        mediaWorker = worker
        control.attachMedia(worker)
        let mediaFolders = [roots.media.mediaRoot, roots.media.machineMedia].compactMap { $0 }
        watcher = DiskWatcher(libraryRoot: roots.libraryRoot, machineRoot: roots.machineRoot, media: mediaFolders,
                              onChange: { control.requestScan() }, onMedia: { worker.requestWalk() })
        // Spec 4 §10 — the thumbnail job, its PNGs under the machine root (Area 5 reading: `thumbnails/`).
        do {
            engine.thumbnails = try ThumbnailService(library: library, machine: machine, media: roots.media, backend: backend, posters: posters,
                                                     variables: variables, cacheFolder: roots.machineRoot.appendingPathComponent("thumbnails"), log: log)
        } catch {
            log.error("thumbnails are off: \(error)")
        }

        // OSC (Spec 2 §6) and the black box (Spec 4 §13).
        let port = options.oscPort ?? machine.settings.network.oscInPort
        let engine = self.engine
        let server = OSCServer(port: UInt16(clamping: port), targets: machine.settings.network.oscOutTargets, mediaIDs: roots.mediaIDs,
                               log: log) { group in engine.enqueue(group) }
        osc = server
        blackBox = options.blackBoxFolder.map { BlackBox(folder: $0) }
        // Spec 9 §7 — the black box pauses its tick and present lines on a low disk and stops on a full one.
        blackBox?.status = engine.diskStatus

        server.queryHandler = { [weak self] address in self?.answer(query: address) }
        // Spec 2 §8 as corrected 2026-12-08 (Area 28) — a message that didn't parse, on the `commands` topic.
        server.refused = { [control = engine.control] command, text, rejection in
            control.refuse(CommandSource(kind: .osc), command: command, text: text, rejection)
        }
        // Spec 5 §2 — feedback reads the roots as the edits left them.
        engine.afterBuild = { [server] control in
            server.afterBuild(control, library: control.library, machine: control.machine)
        }
    }

    // MARK: - Lifecycle

    public func start() {
        // Spec 10 §2 — "At launch the engine reads its two Keychain items, the token and the passcode (§12), on a
        // background thread, and makes the token if there is none, so a Keychain prompt after an update comes when
        // the app first starts the new build, while someone is there, and never holds back the outputs (R2)."
        let keeper = SecretKeeper(store: options.secrets ?? MemorySecretStore(), machine: roots.machine.settings.uuid,
                                  administrator: options.administrator, log: log)
        if options.secrets == nil { log.info("the passcode and the API token are kept in memory for this run: the Keychain is left alone") }
        engine.attachSecrets(keeper)
        keeper.start()
        // Spec 10 §2 — "It holds a latency-critical activity so macOS never naps or throttles it, and while any
        // output presents it keeps the displays and the system from sleeping."
        let outputPower = OutputPower(power: power)
        outputPower.begin()
        engine.power = outputPower
        // Spec 9 §4 — the launch order, on the roots this process loaded: the logs open and the run's `start`
        // note is written before anything can send a command ("The engine takes commands from step 5 on").
        engine.launch(LaunchOptions(machineRoot: roots.machineRoot, relaunch: options.relaunch, bootedAtMs: options.bootedAtMs))
        // Spec 10 §3 — the `devices` topic, "On subscribe and when a screen, a card or an audio device comes or goes",
        // and the `metrics` topic's summary (Spec 4 §13), which is the process's to give.
        let listed = engine
        listed.deviceLister = devices
        listed.metricsSource = { [weak self] in self?.metricsSnapshot() ?? MetricsSnapshot(tickNanoseconds: listed.pacing.tickNanoseconds) }
        let outputs = displayOutputs
        // Spec 4 §10 as corrected 2026-11-28 — "A display output's render size follows its screen's current mode, at
        // launch and whenever the mode changes".
        let control = engine.control
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                control.screensChanged(outputs.screenModes)
                outputs.onChange = {
                    control.screensChanged(outputs.screenModes)
                    listed.devicesChanged()
                }
            }
        }
        // Spec 5 §2 as corrected 2026-11-28 — the outputs an edit adds, remakes or removes, made between ticks (Area 17).
        listed.sinkFactory = ProcessSinkFactory(backend: backend, displays: displayOutputs, log: log)
        listed.sinksInline = false
        listed.outputsDidChange = { change, running in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { outputs.update(outputs: running, renumbered: change.renumbered, removed: change.removed) }
            }
        }
        // Spec 10 §11 — the settings that take effect outside the control loop, "at once (S12)".
        control.settingsChanged = { [weak self] old, new in
            self?.settingsQueue.async { self?.apply(settings: new, from: old) }
        }
        devices.watchAudio { listed.devicesChanged() }
        listed.devicesChanged()
        // Spec 10 §11 — the fonts `fallbackFont` may name, read once now and again at each `fonts` query (Area 18).
        listed.fontsChanged()
        // Spec 10 §2 — "The engine registers a Mach service in the user's bootstrap namespace under the name `hello`
        // gives". "If the Mach channel fails, the preview tiles and the strip's pictures say so, and everything else works."
        do { try engine.openMachChannel() } catch { log.error("the Mach channel did not open: \(error)") }
        // Spec 10 §2 — "opens its local socket ... at that list's step 5, when it takes commands, so `hello` means it
        // is ready."
        openSocket()
        openLan()
        if let osc {
            do { try osc.start() } catch { log.error("OSC did not start: \(error)") }
            // Spec 10 §2 — a refused OSC send shows on the `engine` topic as the LAN waiting.
            engine.oscRefused = { osc.sendsRefused }
        }
        // Spec 1 §8 — the watcher, and one scan for anything that changed between the load and the watch.
        if !watcher.start() { log.error("the folder watcher did not start: changes on disk are read at the next launch") }
        engine.control.requestScan()
        let engine = self.engine
        let textCache = self.textCache
        let audio = self.audio
        let deckLinks = deckLinkSinks
        // Spec 4 §13 — the minute record's breakdown: "the resource table's texture bytes, the decoder pools' bytes,
        // the text cache's bytes and the readback buffers' bytes".
        let sources = BlackBoxRecorder.MinuteSources(
            decoderSessions: { engine.sources.liveCount },
            textCacheHitRate: { textCache.statistics.hitRate },
            audioUnderruns: { Int(audio?.underruns ?? 0) },
            watchdogEvents: { engine.watchdog.events },
            watchdogRecoveries: { engine.watchdog.recoveries },
            textureBytes: { Int(engine.backend.resources.allocatedBytes) },
            decoderPoolBytes: { engine.sources.poolBytes },
            textCacheBytes: { textCache.statistics.bytes },
            readbackBytes: { ((engine.backend as? MetalBackend)?.lastGoodStagingBytes ?? 0) + deckLinks.reduce(0) { $0 + $1.readbackBytes } },
            // Spec 4 §12, §13 (Area 5) — the thumbnail cache's hit rate, the substitutions, the thermal and memory-pressure states.
            thumbnailCacheHitRate: { engine.thumbnails?.statistics.hitRate ?? 1 },
            fontSubstitutions: { textCache.statistics.substitutedFonts },
            thermalState: { engine.thermal.level },
            memoryPressure: { engine.pressure.level },
            // Spec 4 §13 (Area 16) — "audio underruns per device" and the devices' standings (Spec 4 §12).
            audioUnderrunsByDevice: { audio?.underrunsByDevice.mapValues { Int($0) } ?? [:] },
            audioDevices: { audio?.deviceStates ?? [] })
        engine.start(blackBox: blackBox, minuteSources: sources)
    }

    /// Spec 10 §2 — the local socket: each connection that passes the peer check joins the API's hub, which greets
    /// it with `hello`. Spec 10 §3 — the requests that reach past the engine: `stop`, `releaseScreen` and `retakeScreen`.
    private func openSocket() {
        let hub = engine.api
        hub.identify(ApiHub.Identity(machine: roots.machine.settings.uuid, run: engine.run, mach: MachServiceName.engine(run: engine.run)))
        hub.stopEngine = { [weak self] in self?.stop() ?? Engine.StopReport() }
        let outputs = displayOutputs
        hub.releaseScreen = { uuid, done in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(outputs.release(screen: uuid)) } }
        }
        // Spec 10 §9 — "Put Back on This Screen sends `retakeScreen` with it".
        hub.retakeScreen = { uuid, done in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(outputs.retake(screen: uuid)) } }
        }
        // Spec 10 §12 — a new token opens a listener that stayed closed because the old one couldn't be read.
        hub.tokenRenewed = { [weak self] in self?.lan?.tokenRenewed() }
        // Spec 10 §2 as corrected 2026-12-08 (Area 28) — "the engine opens it again from the path it gave".
        engine.openApp = { path, done in Self.openApp(at: path, done: done) }
        // Spec 10 §2 as corrected 2026-12-08 after Adam's try — "as soon as macOS has let the ended app go".
        engine.reopener.running = { path, answer in Self.stillRunning(path, answer: answer) }
        let socket = LocalSocket(url: LocalSocket.url(machineRoot: roots.machineRoot), log: log) { transport in
            let connection = hub.accept(transport, origin: .local)
            transport.read(onLine: { [weak connection] line in
                if let connection { hub.receive(line, from: connection) }
            }, onClose: { [weak connection] in
                connection?.close()
            })
        }
        do {
            try socket.start()
            self.socket = socket
        } catch {
            log.error("the local socket did not open: \(error)")
        }
    }

    /// Spec 10 §2 as corrected 2026-12-08 (Area 28) — "the engine opens it
    /// again from the path it gave": once, through the system's workspace on
    /// the main thread, as the Finder opens an app; the reopener tries again
    /// while macOS refuses, and logs the failure. The system answers on a
    /// queue of its own, so the answer is a `@Sendable` closure: one that took
    /// the main actor from where it is written is checked for the main thread
    /// when it runs, and that check ended the engine as it opened the app
    /// (Adam's try of 2026-12-08), taking the outputs with it.
    static func openApp(at path: String, done: @escaping @Sendable (_ refused: String?) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration) { @Sendable app, error in
                    if let error { done(error.localizedDescription) } else if app == nil { done("macOS opened nothing") } else { done(nil) }
                }
            }
        }
    }

    /// Spec 10 §2 as corrected 2026-12-08 after Adam's try — "as soon as
    /// macOS has let the ended app go, since it won't open an app it still
    /// counts as running": whether an app macOS hasn't seen end runs from the
    /// bundle at `path`, as its workspace lists them on the main thread. In
    /// that try the engine asked to open the app five milliseconds after its
    /// connection closed, and macOS, still holding the crashed one, refused.
    static func stillRunning(_ path: String, answer: @escaping @Sendable (Bool) -> Void) {
        let bundle = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let running = NSWorkspace.shared.runningApplications.contains { app in
                    !app.isTerminated && app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == bundle
                }
                answer(running)
            }
        }
    }

    /// Spec 10 §2 — "opens its local socket and its LAN listener at that list's step 5": the listener starts here
    /// and opens once the keeper has read the token on its own thread, so a Keychain prompt "never holds back the
    /// outputs".
    private func openLan(_ given: MachineSettings? = nil) {
        guard let wire = options.lan, let keeper = engine.secrets else {
            log.info("the LAN API is off for this run")
            return
        }
        let settings = given ?? roots.machine.settings
        let listener = LanListener(hub: engine.api, server: wire.server, keeper: keeper,
                                   port: settings.network.apiPort, campus: settings.campusName, log: log)
        listener.start()
        lan = listener
    }

    /// Spec 10 §11 — "Each change is an edit of a machine object or the
    /// machine settings (C1), sent when the control commits, and applies at
    /// once (S12)": OSC rebinds its in-port and sends its feedback to the new
    /// targets; a new API port or campus name reopens the LAN listener, which
    /// closes the LAN connections, and registers Bonjour again under the new
    /// name; a new media root is swapped in everywhere media is read
    /// (`changeMediaRoot`). On the settings queue. The fallback font is the
    /// control loop's (`applySettings`).
    func apply(settings new: MachineSettings, from old: MachineSettings) {
        if let osc, new.network.oscInPort != old.network.oscInPort || new.network.oscOutTargets != old.network.oscOutTargets {
            let port = options.oscPort ?? new.network.oscInPort
            do {
                try osc.rebind(port: UInt16(clamping: port), targets: new.network.oscOutTargets)
                log.info("OSC: in-port \(osc.boundPort), \(new.network.oscOutTargets.count) target(s)")
            } catch {
                log.error("OSC could not listen on port \(port): \(error)")
            }
        }
        if new.network.apiPort != old.network.apiPort || new.campusName != old.campusName, let old = lan {
            old.stop()
            lan = nil
            // Spec 10 §11 as corrected 2026-11-29 — the reopened listener "closes every LAN connection, as New Token…
            // does".
            engine.api.closeLanConnections()
            openLan(new)
            log.info("the LAN listener reopened on port \(new.network.apiPort) as \(new.campusName)")
        }
        if new.mediaRoot != old.mediaRoot { changeMediaRoot(to: new) }
    }

    /// Spec 10 §11 — "Changing the media root, saying that media not found
    /// there will show missing": the worker, the thumbnail job, the posters,
    /// the folder watcher and the control loop take the new folders, then the
    /// media is walked, so each item reads present or missing as the new root
    /// has it. A root where media may not live was refused by the edit
    /// (Spec 8 §2); one that is gone reads every item missing.
    func changeMediaRoot(to settings: MachineSettings) {
        let folders = MediaFolders.of(machineRoot: roots.machineRoot, settings: settings, places: roots.media.places)
        engine.control.mediaFoldersChanged(folders)
        mediaWorker?.setFolders(folders)
        engine.thumbnails?.setMediaFolders(folders)
        posters?.setMedia(folders)
        let control = engine.control
        let worker = mediaWorker
        watcher.stop()
        watcher = DiskWatcher(libraryRoot: roots.libraryRoot, machineRoot: roots.machineRoot,
                              media: [folders.mediaRoot, folders.machineMedia].compactMap { $0 },
                              onChange: { control.requestScan() }, onMedia: { worker?.requestWalk() })
        if !watcher.start() { log.error("the folder watcher did not start on the new media root") }
        worker?.requestWalk()
        log.info("the media root is now \(folders.mediaRoot?.path ?? settings.mediaRoot); the media is walked again")
    }

    /// Spec 4 §13 — the live summary, now; empty before the black box starts.
    public func metricsSnapshot() -> MetricsSnapshot {
        let uptime = Int((MonotonicClock.now().nanoseconds - startedAt.nanoseconds) / 1_000_000_000)
        return engine.recorder?.snapshot(uptimeSeconds: uptime) ?? MetricsSnapshot(tickNanoseconds: engine.pacing.tickNanoseconds)
    }

    /// Spec 9 §4 — the stop on request, with what it couldn't write: the
    /// answer to the request that stopped the engine (Spec 10 §3's `stop`).
    @discardableResult
    public func stop() -> Engine.StopReport {
        watcher.stop()
        let outputs = displayOutputs
        if Thread.isMainThread {
            MainActor.assumeIsolated { outputs.stopWatching() }
        } else {
            DispatchQueue.main.sync { MainActor.assumeIsolated { outputs.stopWatching() } }
        }
        // No new connection once the stop has begun; the ones open stay, for the answer to the request that stopped it.
        socket?.stop()
        lan?.stop()
        let report = engine.stop()
        osc?.stop()
        return report
    }

    /// Spec 2 §6 — "/o/query with an address": the current value of a feedback
    /// address; Spec 4 §13 — the `metrics` summary at `/o/metrics` (Area 5
    /// reading) until the API carries the topic.
    func answer(query address: String) -> OSCMessage? {
        if address == MetricsQuery.address { return MetricsQuery.answer(address, snapshot: metricsSnapshot()) }
        // Spec 7 §6 — the live position and the countdown, as the last build read them.
        let published = engine.control.publishedLive
        if let live = published.live.answer(query: address, frame: published.frame, rate: engine.pacing.masterRate) { return live }
        // Spec 6 §8 — the timers, the popups and a channel's remaining time.
        if let variable = engine.control.answerVariables(query: address) { return variable }
        let state = engine.control.publishedState
        let parts = address.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "o", let number = Int(parts[2]) else { return nil }
        switch (parts[1], parts.count > 3 ? parts[3] : "") {
        case ("output", "stack"):
            return state.outputs[number].map { OSCFeedback.outputStack(number, stack: $0) }
        case ("stack", "blackout"):
            return state.stacks[number].map { OSCFeedback.stackBlackout(number, on: $0.blackout) }
        case ("channel", "state"):
            return state.channels[number].map { OSCFeedback.channelState(number, OSCFeedbackDeriver.feedbackState(of: $0.content)) }
        case ("channel", "content"):
            let roots = engine.control.publishedRoots
            return state.channels[number].map {
                OSCFeedback.channelContent(number, kind: $0.content.kind, label: OSCFeedbackDeriver.label(of: $0.content, library: roots.library, machine: roots.machine))
            }
        case ("lock", ""):
            return state.channels[number].map { OSCFeedback.lock(number, locked: $0.lock) }
        default:
            return nil
        }
    }

    // MARK: - Reporting

    /// What the run did, in lines: the clock, the tick totals and GPU p99, each
    /// sink, audio, the watchdog, the text cache and OSC.
    public func summary() -> String {
        var lines: [String] = []
        let seconds = Double(MonotonicClock.now().nanoseconds - startedAt.nanoseconds) / 1e9
        let rate = engine.pacing.masterRate
        lines.append("ran \(String(format: "%.0f", seconds)) s on the \(engine.scheduler?.activeClock.name ?? engine.clock.name) clock at \(rate.num)/\(rate.den)")
        if let recorder = engine.recorder {
            let s = recorder.liveSummary
            lines.append("ticks \(s.ticks), plan reused \(s.planReused), text late \(s.textLate), aux skipped \(s.auxSkipped), video repeats \(s.videoRepeats), GPU failures \(s.gpuFailures), GPU p99 \(String(format: "%.2f", Double(s.p99GPUNanoseconds) / 1e6)) ms (\(String(format: "%.0f", s.p99Fraction * 100))% of the tick), CPU encode p99 \(String(format: "%.2f", Double(s.cpuP99Nanoseconds) / 1e6)) ms")
            for output in s.outputs {
                lines.append("output \(output.output): presented \(output.presented), re-presented \(output.rePresented), dropped \(output.dropped), displayed late \(output.displayedLate), present latency p50 \(String(format: "%.2f", Double(output.latencyP50Ns) / 1e6)) ms, p99 \(String(format: "%.2f", Double(output.latencyP99Ns) / 1e6)) ms")
            }
        } else {
            lines.append("ticks \(engine.render.totalTicks), video repeats \(engine.render.totalRepeats), GPU failures \(engine.render.gpuFailures)")
        }
        // The sinks as they stand at the end, by output number now: an edit may have made, remade or removed some (Area 17).
        let current = engine.sinks.sorted { $0.key < $1.key }
        for (number, held) in current {
            guard let sink = held as? DisplaySink else { continue }
            let state = sink.currentState
            lines.append("display output \(number): \(state.phase), presented \(state.presented), re-presented \(state.rePresented), dropped \(state.drops)\(sink.usesEightBitFallback ? ", 8-bit fallback" : "")")
        }
        for (number, held) in current {
            guard let sink = held as? DeckLinkSink else { continue }
            lines.append("DeckLink output \(number) (\(sink.persistentID)): \(sink.currentPhase)")
        }
        if let audio {
            for state in audio.deviceStates {
                let standing = state.standing == .primary ? "" : (state.standIn.map { " on fallback \($0)" } ?? " silent")
                lines.append("audio device \(state.device) (outputs \(state.outputs.map(String.init).joined(separator: ", "))): \(state.standing.rawValue)\(standing), underruns \(state.underruns)")
            }
            if audio.deviceStates.isEmpty { lines.append("audio: no outputs") }
        } else {
            lines.append("audio: off")
        }
        lines.append("watchdog: events \(engine.watchdog.events), recoveries \(engine.watchdog.recoveries + Int(engine.recoveries)); clock fallbacks \(engine.scheduler?.fallbacks ?? 0), free-run ticks \(engine.scheduler?.freeRunTicks ?? 0)")
        let text = textCache.statistics
        lines.append("text cache: hit rate \(String(format: "%.3f", text.hitRate)), rasterized \(text.rasterized), evicted \(text.evicted), failed \(text.failed), shrunk \(text.shrinks) times, \(text.bytes / 1_048_576) MB" + (textCache.fontSubstitutions.isEmpty ? "" : "; font substitutions: \(textCache.fontSubstitutions.map(\.description).joined(separator: ", "))"))
        lines.append("pressure: memory \(engine.pressure.level.rawValue) (\(engine.pressure.changes) changes), thermal \(engine.thermal.level.rawValue) (\(engine.thermal.changes) changes)")
        if let thumbnails = engine.thumbnails {
            let t = thumbnails.statistics
            lines.append("thumbnails: rendered \(t.rendered), served \(t.hits) from memory and \(t.diskHits) from disk, failed \(t.failed), \(thumbnails.bytesInUse / 1_048_576) MB in memory")
        }
        if let osc {
            lines.append("osc: port \(osc.boundPort), received \(osc.received), rejected \(osc.rejected), sent \(osc.sent)")
        }
        let errors = log.recent.filter { $0.level == .error || $0.level == .severe }
        if !errors.isEmpty {
            lines.append("errors logged: \(errors.count); the last: \(errors.suffix(3).map(\.message).joined(separator: " | "))")
        }
        return lines.joined(separator: "\n")
    }
}
