// OEngine — Spec 4 §14 and §16, the headless harness.

import Foundation
import OCore
import OFormats

/// Spec 4 §14 — "the engine is constructed with its backend, its clock and its
/// sinks injected, so tests can run it headless with a software clock and a
/// texture-capturing sink." The harness assembles an engine over the software
/// clock, one capturing sink per output, and either the fakes of `Fakes.swift`
/// or the real providers over a Metal backend, and drives it one tick at a
/// time on the test's thread.
public final class HeadlessEngine: @unchecked Sendable {
    public let clock = SoftwareClock()
    public let backend: any RenderBackend
    public let sourceFactory: any SourceFactory
    public let posters: any PosterProvider
    public let textProvider: any TextProvider
    public let variables: VariableProvider
    public let engine: Engine
    /// The capturing sinks by output number, as the outputs now stand: an
    /// edit that adds or remakes an output gets a new one between ticks
    /// (Spec 5 §2 as corrected 2026-11-28, Area 17).
    public var sinks: [Int: CapturingSink] { engine.outputSinks.all.compactMapValues { $0 as? CapturingSink } }
    /// Spec 5 §2 as corrected 2026-11-28 — the harness's sinks for the outputs an edit adds or remakes.
    public let sinkFactory: CapturingSinkFactory
    private var stallTicks = 0
    private var ticksRun = 0
    /// Spec 2 §3 as corrected 2026-12-08 (Area 28) — the frame on which
    /// `system crash engine` would have ended the process: the harness
    /// records the abort in its place, and the engine runs on.
    public private(set) var crashedAt: Int64?
    /// Spec 2 §3 as corrected 2026-12-08 — the frame on which `system hang
    /// engine` stopped the control side: from then on the harness builds no
    /// plan, and the render thread reuses the last (Spec 4 §12).
    public private(set) var hungAt: Int64?
    /// A build asked to run late, and the one in hand: its plan, the ticks the render thread still runs
    /// without it, and what to check before the render thread's next tick.
    private var lateRequested: (reuses: Int, check: () -> Void)?
    private var late: (plan: FramePlan, reuses: Int, check: () -> Void)?

    public var control: ControlLoop { engine.control }
    public var renderLoop: RenderLoop { engine.render }
    public var log: EngineLog { engine.log }
    /// The backend as the recording one, when the harness was built with it.
    public var recording: RecordingBackend? { backend as? RecordingBackend }
    public var metal: MetalBackend? { backend as? MetalBackend }
    /// The fakes, when the harness was built with them.
    public var fakeSources: FakeSourceFactory? { sourceFactory as? FakeSourceFactory }
    public var fakePosters: FakePosterProvider? { posters as? FakePosterProvider }
    public var fakeText: FakeTextProvider? { textProvider as? FakeTextProvider }
    public var textCache: TextCache? { textProvider as? TextCache }

    /// A fixed wall clock so `[Time]` resolves the same in every run.
    public static let fixedWallClock: @Sendable () -> Date = {
        Date(timeIntervalSince1970: 1_793_368_800)   // 2026-10-26, 10:00:00 America/New_York (14:00 UTC)
    }

    /// Spec 10 §12 — the harness's PBKDF2 count, low so the lock's tests are quick; the item records it, so it
    /// checks like any count.
    public static let quickIterations = 1_000

    /// The harness over the recording backend and the fakes: no GPU, no decoder.
    public convenience init(library: Library, machine: Machine, media: MediaFolders, backend: RecordingBackend = RecordingBackend(),
                            wallClock: @escaping @Sendable () -> Date = HeadlessEngine.fixedWallClock,
                            mediaCache: MediaCache = MediaCache()) throws {
        try self.init(library: library, machine: machine, media: media, backend: backend, sourceFactory: FakeSourceFactory(),
                      posters: FakePosterProvider(backend: backend), text: FakeTextProvider(backend: backend), wallClock: wallClock,
                      mediaCache: mediaCache)
    }

    /// The harness over a Metal backend with the real sources, posters and
    /// text cache (rasterizing synchronously), so a tick renders for real and
    /// the capturing sinks read the pixels back.
    public convenience init(library: Library, machine: Machine, media: MediaFolders, metal: MetalBackend,
                            wallClock: @escaping @Sendable () -> Date = HeadlessEngine.fixedWallClock, thumbnailFolder: URL? = nil) throws {
        let log = EngineLog(category: "harness")
        // Spec 6 §4 — the bundled fonts, registered before the first raster as the engine process does.
        FontLibrary.shared.register(log: log)
        let renderer = CoreTextLineRasterizer(fallbackFont: machine.settings.fallbackFont)
        // Spec 4 §11 — one graph per device: the software factory hands out a pullable
        // device per key; an `sdiEmbedded` output's feed has no card here and consumes silently.
        let factory = SoftwareAudioDeviceFactory()
        // Spec 4 §5 — posters at half the largest channel render size; the harness loads them in the lookup itself.
        let channels = library.channels.map { MachineGeometry(library: library, machine: machine).channelSize($0.number) }
        let posters = ImagePosterProvider(backend: metal, media: media, fit: ImagePosterProvider.fit(channels: channels), synchronous: true, log: log)
        try self.init(library: library, machine: machine, media: media, backend: metal,
                      sourceFactory: MediaSourceFactory(backend: metal, log: log), posters: posters,
                      text: TextCache(renderer: renderer, backend: metal, synchronous: true, log: log),
                      audio: AudioSystem(outputs: machine.audioOutputs, factory: factory, log: log), wallClock: wallClock, log: log)
        audioFactory = factory
        // Spec 4 §10 — the thumbnail job over the same posters and variables, its cache in a folder of the test's choosing.
        let folder = thumbnailFolder ?? FileManager.default.temporaryDirectory.appendingPathComponent("oengine-thumbnails-\(UUID().uuidString)")
        engine.thumbnails = try ThumbnailService(library: library, machine: machine, media: media, backend: metal, posters: posters,
                                                 variables: variables, cacheFolder: folder, log: log)
        engine.audio?.start()
        let configure: @Sendable (CapturingSink) -> Void = { [metal] sink in
            // The harness presents on the test's thread, so it can wait for the GPU here.
            sink.isComplete = { receipt in
                metal.waitForCompletion(of: receipt)
                return metal.completion(of: receipt).map { !$0.failed } ?? false
            }
            sink.capture = { _ in metal.readbackCapture(output: sink.output) }
        }
        sinkFactory.configure = configure
        for sink in sinks.values { configure(sink) }
    }

    public init(library: Library, machine: Machine, media: MediaFolders, backend: any RenderBackend, sourceFactory: any SourceFactory,
                posters: any PosterProvider, text: any TextProvider, audio: AudioSystem? = nil,
                wallClock: @escaping @Sendable () -> Date = HeadlessEngine.fixedWallClock, mediaCache: MediaCache = MediaCache(),
                log: EngineLog = EngineLog(category: "harness")) throws {
        self.backend = backend
        self.sourceFactory = sourceFactory
        self.posters = posters
        self.textProvider = text
        variables = VariableProvider(settings: machine.settings, wallClock: wallClock)
        let backendRef = backend
        let factory = CapturingSinkFactory(configure: { sink in
            // Spec 4 §12 — a frame whose GPU work failed is never presented; the previous one holds.
            sink.isComplete = { receipt in backendRef.completion(of: receipt).map { !$0.failed } ?? false }
        })
        sinkFactory = factory
        let made = machine.outputs.compactMap { factory.makeSink(for: $0, machine: machine) }
        engine = try Engine(library: library, machine: machine, media: media, backend: backend, clock: clock,
                            sinks: made, sourceFactory: sourceFactory, posters: posters, text: text,
                            variables: variables, audio: audio, mediaCache: mediaCache, log: log)
        engine.sinkFactory = factory
        // Spec 2 §3 as corrected 2026-12-08 (Area 28) — the crash and the hang are recorded, never done, in a test.
        engine.crashEngine = { [weak self] in
            guard let self, self.crashedAt == nil else { return }
            self.crashedAt = self.frame
        }
        engine.hangControl = { [weak self] in
            guard let self else { return }
            self.hungAt = self.frame
        }
        // Spec 10 §12 — a keeper of the passcode and the token in memory, with a fake administrator's check and a
        // quick PBKDF2 count: the lock works in the harness and nothing touches the Keychain. Read before the first
        // tick; a test may attach its own (`attachSecrets`).
        let keeper = SecretKeeper(store: MemorySecretStore(), machine: machine.settings.uuid, administrator: FakeAdministratorCheck(),
                                  log: log, iterations: HeadlessEngine.quickIterations)
        engine.attachSecrets(keeper)
        keeper.start()
        keeper.settle()
        clock.start(rate: engine.pacing.masterRate) { [weak self] time in self?.handleTick(time) }
    }

    private func handleTick(_ time: TickTime) {
        fakeSources?.advance()
        if let request = lateRequested {
            lateRequested = nil
            late = (engine.buildPlan(time), request.reuses, request.check)
        }
        if var held = late {
            if held.reuses > 0 {
                // The build is still running: the render thread reuses the plan it has.
                held.reuses -= 1
                late = held
                engine.runTick(time, buildPlan: false)
            } else {
                // The late plan is published; the control thread, behind, builds again at once; then the render thread's tick.
                late = nil
                engine.publish(held.plan)
                engine.publish(engine.buildPlan(time))
                held.check()
                engine.runTick(time, buildPlan: false)
            }
        } else {
            // A hung engine's control side builds nothing again; the render thread runs on its last plan.
            let build = stallTicks == 0 && !engine.isHung
            if stallTicks > 0 { stallTicks -= 1 }
            engine.runTick(time, buildPlan: build)
        }
        for sink in sinks.values { sink.present(now: time.wake) }
        ticksRun += 1
    }

    // MARK: - Driving

    /// Spec 2 §8 — a command in its text form, landing on the next tick.
    /// Rejections are kept, never trapped on (CLAUDE.md). Spec 5 §3 — the
    /// harness, like the command bar, expands an edit's short forms against
    /// the library as it is now; `client` names the sender for typing (§5).
    @discardableResult
    public func send(_ text: String, source: SourceKind = .osc, client: String? = nil) -> Rejection? {
        let ids = MediaResolver.knownIds(library: engine.library.mediaIndex, machine: engine.machine.mediaLocal)
        switch CommandText.parse(text, options: ParseOptions(mediaIDs: ids, library: engine.library, machine: engine.machine)) {
        case .success(let guarded):
            engine.enqueue(CommandGroup(id: GroupID.random(), source: CommandSource(kind: source), commands: [guarded], client: client))
            return nil
        case .failure(let rejection):
            log.warning("harness: could not parse '\(text)': \(rejection.message)")
            return rejection
        }
    }

    /// Several commands in their text forms as one group (Spec 2 §8, Spec 5 §5).
    @discardableResult
    public func send(group texts: [String], source: SourceKind = .osc, client: String? = nil) -> Rejection? {
        let ids = MediaResolver.knownIds(library: engine.library.mediaIndex, machine: engine.machine.mediaLocal)
        var commands: [GuardedCommand] = []
        for text in texts {
            switch CommandText.parse(text, options: ParseOptions(mediaIDs: ids, library: engine.library, machine: engine.machine)) {
            case .success(let guarded): commands.append(guarded)
            case .failure(let rejection):
                log.warning("harness: could not parse '\(text)': \(rejection.message)")
                return rejection
            }
        }
        engine.enqueue(CommandGroup(id: GroupID.random(), source: CommandSource(kind: source), commands: commands, client: client))
        return nil
    }

    public func send(_ group: CommandGroup) {
        engine.enqueue(group)
    }

    /// Spec 5 §2 — write edits to the roots on disk the library and machine
    /// were loaded from (`LoadedRoots`), as the engine process does. Spec 9
    /// §8 — through `disk`, the seam a test fills or fails.
    public func attachDocuments(_ roots: LoadedRoots, disk: Disk = .live) {
        control.attachDocuments(libraryRoot: roots.libraryRoot, machineRoot: roots.machineRoot,
                                librarySnapshot: roots.librarySnapshot, machineSnapshot: roots.machineSnapshot, disk: disk)
    }

    /// Spec 9 §4 — the launch order on roots on disk, as the engine process
    /// goes through it; the harness of a test that doesn't launch skips it.
    @discardableResult
    public func launch(machineRoot: URL, relaunch: Bool = false, bootedAtMs: Int64? = nil, disk: Disk = .live,
                       logMemory: (commands: Int, engine: Int)? = nil) -> LaunchReport {
        var options = LaunchOptions(machineRoot: machineRoot, relaunch: relaunch, bootedAtMs: bootedAtMs, disk: disk)
        if let logMemory { options.logMemory = logMemory }
        return engine.launch(options)
    }

    /// Spec 9 §4 — the engine stops on request: what is unwritten is
    /// written, the `stop` note ends the run's log, the logs are synced.
    @discardableResult
    public func stop() -> Engine.StopReport {
        engine.stop()
    }

    /// The log thread has written everything handed to it so far.
    public func settleLogs() {
        engine.logs?.waitUntilIdle()
    }

    /// Spec 9 §4 — every write of `state/last.json` handed over so far is on disk.
    public func settleState() {
        control.lastStateKeeper?.waitUntilIdle()
    }

    /// Spec 9 §3 and §6 — the snapshot worker has done everything asked of
    /// it; the next tick takes in what it reported.
    public func waitForSnapshots() {
        control.snapshots?.waitUntilIdle()
    }

    /// A tick runs what is queued (a `system snapshot`, a restore); the
    /// snapshot worker and the writer do what was asked; the next tick takes
    /// in what they reported, which can ask for more (an undo behind a
    /// restore, a restored list's save); until neither has anything left.
    public func settleSaving() {
        var rounds = 0
        repeat {
            tick()
            waitForSnapshots()
            waitForWrites()
            rounds += 1
        } while (control.snapshots?.hasReports == true || control.mediaPark != nil) && rounds < 12
        tick()
        waitForWrites()
    }

    /// The writer's queue has done everything queued so far; the next tick
    /// reads what it reported.
    public func waitForWrites() {
        control.documents?.writer.waitUntilIdle()
    }

    /// Spec 5 §10 — what the folder watcher does when a file changes: a scan
    /// after everything queued, then a tick that reloads what it found.
    public func scanDisk() {
        control.requestScan()
        waitForWrites()
        tick()
    }

    /// What the harness refuses.
    public enum HarnessError: Error, Equatable {
        /// Spec 8 §9 — a media worker on a fixture in the repository, which it would write.
        case fixtureInPlace(String)
    }

    /// Spec 8 §2 — the media worker, which walks and imports, as the engine
    /// process attaches it. Spec 8 §9 — "A launch on any fixture walks it and
    /// writes tiles and the cache, and can write the machine index, so every
    /// test that launches the engine on a fixture runs on a temporary copy":
    /// the harness refuses media folders inside the repository's fixtures.
    public func attachMediaWorker(machineRoot: URL, staging: URL? = nil, seams: MediaWorker.Seams) throws -> MediaWorker {
        let folders = control.media
        for folder in [folders.mediaRoot, folders.machineMedia, Optional(machineRoot)].compactMap({ $0 }) where
            folder.standardizedFileURL.path.contains("/tests/fixtures/") {
            throw HarnessError.fixtureInPlace(folder.path)
        }
        let worker = MediaWorker(folders: folders, machineRoot: machineRoot, staging: staging, seams: seams, log: log)
        control.attachMedia(worker)
        return worker
    }

    /// Spec 8 §4 — what the watcher does when a media folder changes: a walk,
    /// then the ticks that apply what it found.
    public func walkMedia() {
        guard let worker = control.mediaWorker else { return }
        worker.requestWalk()
        settleMedia()
    }

    /// A tick runs what is queued (a `media import` starts its job, a `media
    /// rebuild` its walk); the worker does everything asked; the next tick
    /// takes in what it reported, which can ask for more (a walk's new video
    /// asks for its poster, Spec 8 §5); and so on until the worker has
    /// nothing left to report; then the worker writes the cache it was
    /// handed, and the writer's queue the indexes.
    public func settleMedia() {
        tick()
        control.mediaWorker?.waitUntilIdle()
        var rounds = 0
        repeat {
            tick()
            control.mediaWorker?.waitUntilIdle()
            rounds += 1
        } while control.mediaWorker?.hasReports == true && rounds < 8
        waitForWrites()
    }

    /// One master tick.
    public func tick() {
        clock.advance()
    }

    public func tick(count: Int) {
        for _ in 0..<max(0, count) { clock.advance() }
    }

    /// Spec 4 §3 — the control thread stalls for the next `ticks` ticks.
    public func stallControl(ticks: Int) {
        stallTicks = max(0, ticks)
    }

    /// Spec 4 §3 — a build that takes longer than its tick, as the threaded
    /// engine runs it. The build for the next tick starts on it, and the
    /// render thread runs that tick and `ticks - 1` more on the plan it had.
    /// Then, before the render thread's next tick, the late plan is published
    /// and the control thread, behind, builds again at once. `check` runs at
    /// that moment: both builds done, the render thread still on its old
    /// plan. That tick's render then takes the newest plan. Runs `ticks + 1`
    /// ticks in all.
    public func tickWithLateBuild(reusing ticks: Int, beforeNextRender check: @escaping () -> Void = {}) {
        lateRequested = (max(1, ticks), check)
        tick(count: max(1, ticks) + 1)
    }

    // MARK: - Reading

    /// The frame of the last tick run, or -1 before the first.
    public var frame: Int64 { clock.currentTick }
    public var state: ShowState { control.model.state }
    public var lastPlan: FramePlan? { renderLoop.lastPlan }
    public var lastExecuted: [ExecutedCommand] { control.lastExecuted }
    public var rejections: [Rejection] { control.rejections }
    public var lastRejected: [RejectedGroup] { control.lastRejected }

    /// The metrics written since the last drain.
    public func drainMetrics() -> [TickRecord] {
        var records: [TickRecord] = []
        engine.metrics.drain { records.append($0) }
        return records
    }

    /// The poster a media ref shows, as the control thread looks it up.
    public func posterHandle(for ref: String) -> TextureHandle {
        guard let key = PosterKey.of(MediaResolver.resolve(ref, library: engine.library, machine: engine.machine)) else { return .none }
        return posters.poster(key)
    }

    public func sources(onChannel channel: Int) -> [InstanceHandle] {
        control.handles(onChannel: channel)
    }

    public func livenessReading() -> LivenessReading {
        engine.livenessReading(now: clock.now())
    }

    /// The last frame the capturing sink of `output` read back (Metal harness).
    public func captured(output: Int) -> CapturedFrame? {
        sinks[output]?.lastCaptured
    }

    /// The software device factory of the Metal harness: every device by key,
    /// and the keys a test marks absent (Spec 4 §12).
    public private(set) var audioFactory: SoftwareAudioDeviceFactory?

    /// The software audio device of the first graph of the Metal harness, for pulling sound.
    public var audioDevice: SoftwareAudioDevice? { engine.audio?.device as? SoftwareAudioDevice }

    /// Pull `frames` frames of the device mix (Metal harness).
    @discardableResult
    public func pullAudio(frames: Int) -> [Float] {
        audioDevice?.pull(frames: frames) ?? []
    }
}
