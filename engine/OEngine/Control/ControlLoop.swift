// OEngine — Spec 4 §3 and §4, the control thread: commands in, frame plans out.

import Foundation
import OCore
import OFormats
import Synchronization

/// Spec 7 §6 — what one build sends about the live position and the
/// countdown: the OSC messages in order, and the `live` event.
public struct LiveFeedback: Sendable {
    public var messages: [OSCMessage]
    public var event: JSONValue
}

/// Spec 2 §9 — a group that ran, for the answer to the request that sent it:
/// the id it was sent under and every line it logged, in order. The lines of
/// its own commands carry that id, or the id of the typing run they folded
/// into; a cue it fired logs under a group of its own (Spec 2 §9).
public struct GroupResult: Sendable {
    public var id: GroupID
    public var lines: [CommandLog.Logged]

    public init(id: GroupID, lines: [CommandLog.Logged]) {
        self.id = id
        self.lines = lines
    }
}

/// Spec 2 §8 — a group the runner rejected before anything ran: its id, its
/// source and "the rejection [that] names the command and the reason".
public struct RejectedGroup: Equatable, Sendable {
    public var id: GroupID
    public var source: CommandSource
    public var rejection: Rejection

    public init(id: GroupID, source: CommandSource, rejection: Rejection) {
        self.id = id
        self.source = source
        self.rejection = rejection
    }
}

/// Spec 4 §3 — the control thread "Owns: The live ShowState, the command
/// queue, the projection, timers, OSC and API I/O. Hands over: A new immutable
/// ShowState plus the frame plan for the next tick, via one atomic pointer
/// swap." Spec 4 §14 — "The control thread's frame-plan builder is the only
/// code that reads both ShowState and the library, and it lives in OEngine."
///
/// `build(for:now:)` is the whole job for one tick: engine-issued commands
/// (armed triggers, end-of-media clears), then the queued groups through the
/// runner (Spec 2 §8), then the effects applied to the runtimes, then the
/// plan. In production it runs on the control thread while the render thread
/// encodes the previous tick; the harness calls it synchronously.
public final class ControlLoop: @unchecked Sendable {
    /// Spec 5 §2 — "The engine holds the loaded documents of both roots ...
    /// An edit changes the document in memory". The control thread's own;
    /// other threads read `publishedRoots`.
    public internal(set) var library: Library
    public internal(set) var machine: Machine
    /// Spec 5 §2 — "The engine keeps one library revision per run. It starts
    /// at 1 at launch and goes up by one for every applied edit group, every
    /// reload from disk and every unlock".
    public internal(set) var revision = 1
    /// Spec 2 §9 — every executed command's line, in memory (Area 12 writes
    /// the day's file); Spec 5 §5 — typing's runs.
    public let commandLog = CommandLog()
    /// Each audio instance's underruns as last read, so a rise is said once.
    private var underrunsSeen: [ObjectIdentifier: Int64] = [:]
    /// Spec 4 §11 as corrected 2026-11-30 — each sounding instance's clock-device host time as read at a frame, which
    /// later frames advance one tick each; keyed by its clock instance, dropped with its sound and on a resume.
    var frameLocks: [ObjectIdentifier: FrameLock] = [:]
    /// Spec 5 §2 — the `library` events of this build, in order, for the
    /// engine to publish once the plan is built. Reset every build.
    public internal(set) var lastLibraryEvents: [LibraryEvent] = []
    /// Whether this build changed the roots: an edit, a reload, or a write
    /// that raised a list's version or renamed a file.
    public internal(set) var lastRootsChanged = false
    /// Spec 7 §4 — the kept copies of the live list and playlist, engine
    /// memory between builds: the runner takes them at fires and after
    /// groups, and a reload refreshes them.
    public private(set) var kept = KeptCopies()
    /// Spec 7 §6 — the live reading last sent, and what this build sends:
    /// the `/o/live/…` messages and the `live` event, or nil when nothing
    /// they carry changed.
    public private(set) var lastLive: LiveSnapshot
    public private(set) var lastLiveFeedback: LiveFeedback?
    /// Spec 5 §2 — writing, when the engine runs over roots on disk; nil for
    /// roots built in memory, whose edits are never written.
    internal(set) var documents: DocumentStore?
    /// Spec 4 §2 as corrected 2026-11-28 — "The tick is fixed for a run":
    /// what each running output consumes of it, recomputed at the running
    /// tick when an edit changes the outputs (`applyMachine`, Area 17).
    public internal(set) var pacing: Pacing
    /// Spec 5 §2 as corrected 2026-11-28 — the outputs the engine runs: the
    /// documents' outputs, but for an output whose edit needs another tick,
    /// which keeps running as it was (or, new, waits) until the next start.
    public internal(set) var runningOutputs: [Output]
    /// Spec 10 §3 as corrected 2026-11-28 — `restart`: "true while a saved
    /// output edit waits for the next start because the running tick can't pace it".
    public internal(set) var restartWaiting = false
    /// Spec 4 §10 — the sinks as they stand, which the engine owns; nil runs no sinks (a test of the control loop alone).
    var outputSinks: OutputSinks?
    /// Spec 5 §2 as corrected 2026-11-28 — asked for the sinks of the outputs an edit adds or remakes, and told of
    /// the ones it retires; the engine sets it from its `SinkFactory`.
    var outputsChanged: ((OutputChange) -> Void)?
    /// Told of the sinks whose grace has passed, which nothing presents through any more.
    var sinksRetired: (([any OutputSink]) -> Void)?
    /// What the last build changed of the running outputs, or nil.
    public internal(set) var lastOutputChange: OutputChange?
    /// Spec 4 §10 as corrected 2026-11-28 — "A display output's render size follows its screen's current mode": the
    /// current mode of each screen, by device, which the process hands over when the screens change.
    let screenLock = NSLock()
    var pendingScreenModes: [String: VideoFormat]?
    var screenModes: [String: VideoFormat] = [:]
    /// Spec 4 §5 — the running outputs changed since the textures were last sized (`applyOutputs`).
    var outputsResized = false
    /// The audio outputs the audio system was built with (`applyMachine`).
    var appliedAudioOutputs: [AudioOutput]
    /// The machine settings the engine last applied (`applyMachine`).
    var appliedSettings: MachineSettings
    /// Spec 10 §11 — told of the settings an edit changed that take effect at once outside the control loop: OSC,
    /// the LAN listener and Bonjour, the media root. The process sets it.
    public var settingsChanged: ((MachineSettings, MachineSettings) -> Void)?
    /// The same, for what the engine owns beside the control loop (the thumbnail job's text cache).
    var engineSettingsChanged: ((MachineSettings, MachineSettings) -> Void)?
    /// Spec 4 §5 — the sizes the textures below have, as the last rebuild left them (`rebuildResources`).
    public internal(set) var geometry: MachineGeometry
    let backend: any RenderBackend
    let sources: SourceTable
    let sourceFactory: any SourceFactory
    let posters: any PosterProvider
    let text: any TextProvider
    public let variables: VariableProvider
    /// Spec 4 §11 — the audio system, one mix graph per device; nil runs silent.
    public let audio: AudioSystem?
    let log: EngineLog
    let encodeKinds: [Int: EncodeKind]
    /// Spec 4 §15 — the SDI outputs whose frames carry the capture check's
    /// stamp (`--stamp-sdi`); set before the engine starts, empty in a show.
    public var stampedOutputs: Set<Int> = []
    /// Spec 8 §2 — the media root and `machine/media/`, which locations read against.
    /// Spec 8 §2 — the media root and `machine/media/`; Spec 10 §11, a new media root taken at once (Area 17,
    /// `mediaFoldersChanged`).
    var media: MediaFolders
    var pendingMedia: MediaFolders?
    /// Spec 4 §10 — the DeckLink sinks by SDI output number after one was made again, for the embedded audio.
    var pendingAudioDestinations: [Int: any StreamAudioDestination]?
    /// Spec 10 §11 — the devices and the fonts of this Mac as the process last read them, which an edit of the
    /// outputs, the audio outputs or the machine settings is checked against (`machineChecks`); nil until read,
    /// and the check is then left out. Under `screenLock`: any thread hands them in.
    var knownDevices: DetectedDevices?
    var knownFonts: Set<String>?
    /// The machine root's path, which `mediaRoot` is relative to (Spec 10 §11 as corrected 2026-11-28); nil
    /// until the documents are attached.
    var machineRootPath: String?
    /// Spec 10 §12 — what the engine's keeper knows of the passcode, which the lock edit is checked against; nil
    /// for an engine with no keeper, whose station never locks.
    var passcodeStanding: (@Sendable () -> PasscodeStanding)?
    /// Spec 10 §12 — the unlocks and resets the keeper passed, waiting for the next build (under `screenLock`).
    var pendingLock: [(LockAction, @Sendable (Bool) -> Void)] = []
    /// Their answers, run once the build's events have gone (`Engine.finishBuild`).
    public internal(set) var lastLockAnswers: [@Sendable () -> Void] = []
    /// Spec 3 §6 — "the set of media ids the resolver cannot find", as
    /// Spec 8 §2 works it out per location: "again after every walk and
    /// whenever either index reloads, not once at launch".
    public internal(set) var missing: Set<String>
    /// Spec 8 §2 — what is known of the file at each location: from the
    /// launch's look (`LocalFiles.mediaStates`), then from every walk.
    public internal(set) var mediaFiles: [MediaLocation: MediaFileState]
    /// Spec 8 §4 — "what it found last time, which the cache records".
    public internal(set) var mediaCache: MediaCache
    /// Spec 8 §2 — the worker that walks and imports; nil runs without one.
    public internal(set) var mediaWorker: MediaWorker?
    /// Spec 8 §7 — this build's `media` events, for the publisher. Reset every build.
    public internal(set) var lastMediaEvents: [JSONValue] = []
    /// Whether this build changed what is known of a location, so missing state is worked out again.
    var mediaFilesChanged = false
    /// Spec 8 §4 — "Only the launch walk prunes": done once, in the first build after the worker is attached.
    var mediaLaunchPending = false
    /// Spec 8 §3 — files imported where they lie, waiting for the walk that reads them.
    var waitingInPlace: [(job: String, file: String, location: MediaLocation)] = []
    /// Spec 8 §4 — the walk's notes, each logged once a run.
    var mediaNotesLogged: Set<MediaWalkNote> = []
    /// Spec 8 §5 — the poster files in each folder's `.posters/`: from a look
    /// at launch, then the walk's first look and the posters the worker made.
    /// The thumbnail versions note whether each poster was found.
    public internal(set) var posterFiles: Set<MediaLocation>
    /// Whether this build changed what is known of the poster files.
    var posterFilesChanged = false
    /// Spec 8 §5 — the pool tiles in `machine/thumbnails/pool/`, by name, as the worker last reported them.
    public internal(set) var mediaTiles: Set<String> = []
    /// Spec 8 §6 — a delete or undelete waiting for its files to move: one at a time.
    public internal(set) var mediaPark: MediaPark?
    /// Spec 8 §6 and Adam's answer of 2026-11-11 (7) — what waits behind it, in the order it arrived.
    var behindPark: [ParkWaiter] = []
    var nextParkID = 1
    /// Parks given up on, by id: when their moves report, the files go back.
    var abandonedParks: [Int: [MediaMove]] = [:]
    /// A park whose files are going back: parked opens wait for them.
    var reopenAfterUndo: Int?
    /// Spec 8 §6 — "The group's one `library` event waits for it": the
    /// applied edits of groups with a held delete parked.
    var heldEvents: [GroupID: HeldEvent] = [:]
    /// Spec 8 §6 (plan) — "no report within ten seconds puts every moved file back".
    public var mediaParkTimeout: Int64 = 10_000_000_000
    public internal(set) var model: ControlModel
    let queue = CommandQueue()
    private var handlePool: [Int32]
    var pendingSourceRemovals: [(handle: InstanceHandle, releasedAt: Int64)] = []
    /// Spec 4 §3 — the frame the newest plan the render thread has taken was
    /// built for; the engine sets it over its render loop. Nil (a control
    /// loop on its own, in a test) counts every published plan as taken.
    var planTaken: (@Sendable () -> Int64)?
    /// Spec 4 §5 — one texture and one snapshot per channel and three per stack, by number. The control thread's
    /// own, made again between ticks when a channel, a stack or a size changes (`rebuildResources`); other threads
    /// read `publishedSurfaces`.
    public internal(set) var channelTextures: [Int: TextureHandle] = [:]
    public internal(set) var channelSnapshots: [Int: TextureHandle] = [:]
    public internal(set) var stackRings: [Int: [TextureHandle]] = [:]
    /// Spec 10 §2 — "each stack's preview as three IOSurfaces": the three preview textures of each stack, by stack
    /// number, written in turn.
    public internal(set) var previewSurfaces: [Int: [TextureHandle]] = [:]
    /// Spec 10 §2 — "a live picture of each channel for the strip (§7), 256 by 144 pixels, as three IOSurfaces per
    /// channel": by channel number, written in turn.
    public internal(set) var pictureSurfaces: [Int: [TextureHandle]] = [:]
    /// Spec 4 §5 — what this build made again, or nil when it made nothing. Reset every build.
    public internal(set) var lastRebuild: Rebuild?
    /// Spec 4 §5 — "the old pools serve until the new ones exist", and for this many frames more: the sinks present
    /// a frame behind the tick, and the readback thread and the preview topic read on their own time. About two
    /// seconds; a test may shorten it.
    public var retireGraceFrames: Int64
    /// What the outputs showed, and the old stacks of the switches running, when the textures were last sized.
    var builtShowing: [Int: Int]?
    var builtSwitching: [Int: Int] = [:]
    /// Spec 4 §7 — the frozen picture a resized channel's transition is leaving, in the texture it was taken in.
    var heldSnapshots: [Int: (texture: TextureHandle, size: PixelSize)] = [:]
    /// Spec 4 §10 — the ring a stack had before the rebuild of `frame`: an interlaced output's first field on that tick.
    var retiredRings: [Int: (ring: [TextureHandle], frame: Int64)] = [:]
    /// Spec 4 §5 — "256 by 144 channel pictures".
    public static let pictureSize = PixelSize(width: 256, height: 144)
    /// Which of a stack's three preview surfaces the last planned preview writes, and of a channel's three the last
    /// planned picture; the next one takes the surface after it, "the oldest of the three".
    public internal(set) var previewSlots: [Int: Int] = [:]
    public internal(set) var pictureSlots: [Int: Int] = [:]
    /// How many previews have been planned for each stack: once it is three, every one of its surfaces has been
    /// asked for a frame.
    public internal(set) var previewsPlanned: [Int: Int] = [:]
    /// Spec 4 §2 — "While the operator app holds its Mach channel, the strip's channel pictures are a consumer at the
    /// preview rate too": set while a client holds the channel, read by each build. With no client no picture is
    /// planned and no channel pass is added for one.
    public let picturesWanted = Atomic<Bool>(false)
    /// The frame a stack pass last sampled each channel's texture at, for "a channel with pixel content that no stack
    /// pass has sampled since the last [preview tick]".
    var lastSampled: [Int: Int64] = [:]
    public private(set) var lastExecuted: [ExecutedCommand] = []
    /// Spec 2 §8 — the groups this build rejected, with their ids and
    /// sources, so OSC can answer whoever sent them (Spec 2 §6, "Errors go
    /// back to the sender"). Reset every build, like `lastExecuted`.
    public private(set) var lastRejected: [RejectedGroup] = []
    /// Spec 2 §9 — "A client sends a request and receives a response with
    /// the same `id`": the groups that ran in this build, each by the id it
    /// was sent under, with its lines as the log took them (their `seq`, and
    /// the group a typing run folded them into). A group the engine parked
    /// is here in the build it finishes in. Reset every build.
    public private(set) var lastResults: [GroupResult] = []
    /// Spec 2 §3 as corrected 2026-12-08 (Area 28) — `system crash engine`
    /// "answers `ok`, writes its line and sends it on the `commands` topic,
    /// and half a second later aborts on its control thread": when, on
    /// engine time. The engine ends the process once a build finishes past it.
    public private(set) var crashDue: MonotonicTime?
    /// Spec 2 §3 as corrected 2026-12-08 — `system crash app` ran in this
    /// build: "the engine sends `crash` to each connection that named the
    /// app". Reset every build.
    public private(set) var lastCrashApp = false
    /// Spec 2 §3 as corrected 2026-12-08 — `system hang engine` ran: once
    /// this build has answered and sent, "its control loop and its API stop
    /// for good".
    public private(set) var hangRequested = false
    /// Spec 10 §3 as corrected 2026-12-08 — whether a connection has named
    /// the app (`app`): `system crash app` is `noop` "when no app is
    /// connected". The engine sets it to its hub's.
    public var appConnected: (@Sendable () -> Bool)?
    public private(set) var lastPlan: FramePlan?
    public private(set) var rejections: [Rejection] = []
    public private(set) var textLateThisBuild = 0
    /// Spec 10 §3 as corrected 2026-11-25 — "for content a box draws, as text is, the picture's duration is that of the
    /// longest box transition the change started": this build's, by channel, in ms.
    public private(set) var boxTransitionsStarted: [Int: Int] = [:]
    private let builtAt = Atomic<Int64>(0)
    private var slideWarned = false
    /// Spec 2 §3 and Spec 4 §11 — the audio outputs `audio N mute` has muted.
    /// Engine state, not ShowState (Spec 3 §2); the control thread's own.
    public private(set) var mutedAudioOutputs: Set<Int> = []
    /// Spec 6 §6 — "Timers live in the engine, outside ShowState (Spec 3 §2),
    /// and run on its monotonic clock ... Nothing about them is saved": one
    /// slot per the machine's `timers`, counting the master tick's frames.
    public internal(set) var timers: TimerBank
    /// Spec 6 §7 — each popup slot's pending `clearafter`: the frame it is
    /// due. Engine memory, like the timers.
    public private(set) var pendingClears: [Int: Int64] = [:]
    /// Spec 6 §8 — what this build sends about timers, in order: after each
    /// timer command that changed one, and once a second while one runs.
    public private(set) var lastTimerFeedback: [TimerFeedback] = []
    /// Spec 2 §6 — this build's `/o/channel/N/remaining`, "Once a second while
    /// timed content plays, only to clients that subscribed".
    public private(set) var lastRemaining: [OSCMessage] = []
    /// The whole second each timer's and each channel's last feedback was in.
    private var timerSecondsSent: [Int: Int] = [:]
    private var remainingSent: [Int: (started: Int, second: Int)] = [:]
    /// The timers this build's commands changed, with their lines' `seq`.
    private var changedTimers: [(timer: Int, seq: Int)] = []
    /// Spec 9 §4 — the writer of `state/last.json`, once the engine has
    /// launched on roots on disk; nil for an engine that was only built.
    var lastStateKeeper: LastStateKeeper?
    /// Spec 3 §8 — the effects of a state replaced since the last build
    /// (restore-last-state): what feedback mirrors after this build, as it
    /// mirrors a command's effects. Reset every build.
    public private(set) var lastReplaced: [Effect] = []
    private var pendingReplacement: [Effect] = []
    /// Spec 9 §4 as corrected 2026-12-08 (G-170) — while a restore makes its
    /// runtimes, the playhead each channel's media picks up at; empty otherwise.
    private var restoreStarts: [Int: Int] = [:]
    /// Spec 5 §8 — "One linear stack per run": the applied edit groups of
    /// this run and the undone ones, which the runner changes as groups run.
    public internal(set) var history = UndoHistory()
    /// Spec 9 §5 — the `history` topic's event, when this build changed
    /// either stack. Reset every build.
    public internal(set) var lastHistoryEvent: JSONValue?
    var historySent = UndoHistory()
    /// Spec 9 §3 and §6 — the worker that writes snapshots and reads what a
    /// restore needs, once the engine has launched on roots on disk.
    public internal(set) var snapshots: SnapshotWorker?
    /// The snapshots asked of the worker and not yet reported, by token.
    var snapshotWaits: [Int: SnapshotWait] = [:]
    /// Spec 9 §3 — the worker's answer for a group whose `system snapshot` is
    /// written, when the group then had to wait behind a parked restore.
    var snapshotAnswers: [GroupID: SnapshotAnswer] = [:]
    var nextSnapshotToken = 1
    /// Spec 9 §3 — whether the roots changed since a snapshot was last asked
    /// for, so "the ten-minute timer writes one only when something has changed".
    var changedSinceSnapshot = false
    /// Spec 9 §3 — when the next timer snapshot is due, on engine time.
    var nextTimerSnapshot: MonotonicTime?
    /// Spec 9 §3 — "Every ten minutes (choice G-4)".
    public var snapshotInterval: Int64 = 600_000_000_000
    /// Spec 9 §6 (plan) — "No answer in thirty seconds is a failure (`conflict`)".
    public var restoreParkTimeout: Int64 = 30_000_000_000
    /// Spec 9 §3 — the id of the last snapshot written in this run.
    public internal(set) var lastSnapshot: String?
    /// Spec 9 §3 — this run's uuid, for a snapshot's manifest.
    var runID = UUID()
    /// Spec 9 §7 — what every writer of a launched engine knows of the disk.
    var diskStatus: DiskStatus?
    /// Spec 9 §7 — a write failed for want of space and none has succeeded
    /// since: "`system snapshot` and the restore commands are refused with `diskFull`".
    public var diskFull: Bool { diskStatus?.full ?? false }
    /// Spec 9 §2 — the logs on disk, to know when a full disk moves them to memory and back.
    var logWriter: LogWriter?
    var logInMemory = false
    /// Spec 9 §7 — the `saving` topic's event, when this build changed a value it carries. Reset every build.
    public internal(set) var lastSavingEvent: JSONValue?
    var savingSent = SavingStatus()

    public init(library: Library, machine: Machine, pacing: Pacing, media: MediaFolders, backend: any RenderBackend,
                sources: SourceTable, sourceFactory: any SourceFactory, posters: any PosterProvider, text: any TextProvider,
                variables: VariableProvider, encodeKinds: [Int: EncodeKind], audio: AudioSystem? = nil,
                mediaCache: MediaCache = MediaCache(), log: EngineLog) {
        self.library = library
        self.machine = machine
        self.pacing = pacing
        self.runningOutputs = machine.outputs.filter { pacing.outputs.contains($0.number) }
        self.appliedSettings = machine.settings
        self.appliedAudioOutputs = machine.audioOutputs
        self.geometry = MachineGeometry(library: library, machine: machine)
        self.backend = backend
        self.sources = sources
        self.sourceFactory = sourceFactory
        self.posters = posters
        self.text = text
        self.variables = variables
        self.audio = audio
        self.encodeKinds = encodeKinds
        self.media = media
        self.log = log
        // Spec 1 §7 — "Missing state is computed, never stored"; Spec 8 §9 — "worked out per
        // location", over the media root and `machine/media/`, a folder that can't be read counting absent.
        // Spec 8 §2 — before the walk has read anything: the launch's look at each location, with the cache.
        let files = LocalFiles.mediaStates(library: library, machine: machine, folders: media, cache: mediaCache)
        mediaFiles = files
        self.mediaCache = mediaCache
        posterFiles = LocalFiles.mediaPosters(folders: media)
        missing = MediaResolver.missingIds(library: library, machine: machine, state: { files[$0] ?? .absent })
        // Spec 3 §2 — "A fresh ShowState has every channel empty ... every output on its default stack".
        model = ControlModel(state: ShowState.fresh(library: library, machine: machine))
        // Spec 6 §6 — "after a relaunch every timer is unset".
        timers = TimerBank(count: machine.settings.timers)
        lastLive = LiveSnapshot.reading(state: model.state, library: library, machine: machine, kept: KeptCopies())
        handlePool = (0..<Int32(sources.capacity)).reversed()
        retireGraceFrames = max(Int64(PlanRing.depth + FrameRing.depth), pacing.frames(forMs: 2000))
        // Spec 4 §5 — allocation at show load: one texture and one snapshot per channel, three per stack, three
        // previews per stack and three pictures per channel. The same step that makes them again between ticks.
        rebuildResources(frame: 0, launching: true)
        lastRebuild = nil
        surfacesSnapshot = (previewSurfaces, pictureSurfaces)
    }

    /// Spec 4 §12 — for the watchdog: when a plan was last built.
    public var lastBuilt: MonotonicTime { MonotonicTime(nanoseconds: builtAt.load(ordering: .acquiring)) }

    private let stateLock = NSLock()
    private var surfacesSnapshot: (previews: [Int: [TextureHandle]], pictures: [Int: [TextureHandle]]) = ([:], [:])
    private var stateSnapshot = ShowState()
    private var rootsSnapshot: (library: Library, machine: Machine)?
    private var namedSnapshot: Set<String> = []
    private var publishedMediaState: (files: [MediaLocation: MediaFileState], tiles: Set<String>)?
    private var liveSnapshot: (live: LiveSnapshot, frame: Int)?
    private var timersSnapshot: [Int: TimerReading] = [:]
    private var remainingSnapshot: [Int: Int] = [:]

    /// Spec 2 §6 — "Any client may ask for a current value with `/o/query` ...
    /// and receives the feedback message once": `/o/timer/N` (an unset
    /// timer's `s:""` alone, Spec 6 §8), `/o/popup/N`, and
    /// `/o/channel/N/remaining` while timed content plays, as the last build
    /// left them; nil for any other address, or a slot outside the counts.
    public func answerVariables(query address: String) -> OSCMessage? {
        let parts = address.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "o", let number = Int(parts[2]) else { return nil }
        stateLock.lock()
        let (timers, remaining, popups) = (timersSnapshot, remainingSnapshot, stateSnapshot.popups)
        stateLock.unlock()
        switch (parts[1], parts.count > 3 ? parts[3] : "") {
        case ("timer", "") where parts.count == 3:
            guard number >= 1, number <= variables.timerSlots else { return nil }
            return (timers[number] ?? .unset).message(timer: number)
        case ("popup", "") where parts.count == 3:
            guard number >= 1, number <= variables.popupSlots else { return nil }
            return OSCFeedback.popup(number, text: popups[number] ?? "")
        case ("channel", "remaining") where parts.count == 4:
            return remaining[number].map { OSCFeedback.channelRemaining(number, ms: $0) }
        default:
            return nil
        }
    }

    /// Spec 2 §6 — "Any client may ask for a current value with `/o/query`":
    /// the live reading after the last build, and that build's frame, for
    /// readers on other threads.
    public var publishedLive: (live: LiveSnapshot, frame: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return liveSnapshot ?? (lastLive, 0)
    }

    /// The state after the last build, for readers on other threads (the OSC
    /// query reply, the process summary). `model.state` itself belongs to the
    /// control thread.
    public var publishedState: ShowState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stateSnapshot
    }

    /// Spec 10 §2 — each stack's three preview textures and each channel's
    /// three picture textures as the last build left them, for the Mach
    /// channel's thread: an edit or a stack switch can make them again.
    public var publishedSurfaces: (previews: [Int: [TextureHandle]], pictures: [Int: [TextureHandle]]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return surfacesSnapshot
    }

    /// The roots after the last build, for readers on other threads.
    public var publishedRoots: (library: Library, machine: Machine) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return rootsSnapshot ?? (library, machine)
    }

    /// Spec 8 §2 and §5 — what the last build knew of each location's file
    /// and of the pool tiles, for the `media` query (Spec 10 §3).
    public var publishedMedia: (files: [MediaLocation: MediaFileState], tiles: Set<String>) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return publishedMediaState ?? (mediaFiles, mediaTiles)
    }

    /// Spec 9 §7 — "A snapshot an undo or redo step names is kept until the
    /// run ends": the ids the steps named when a plan was last built, for
    /// the retention pass on the snapshot worker's thread.
    public var publishedNamedSnapshots: Set<String> {
        stateLock.lock()
        defer { stateLock.unlock() }
        return namedSnapshot
    }

    /// Spec 2 §8 — groups land on the next tick boundary.
    public func enqueue(_ group: CommandGroup) {
        queue.enqueue(group)
    }

    /// Spec 9 §2 — a note of the engine's own, "source `engine` (Spec 2 §5)":
    /// its `event`, the event's fields, and a line of words. Stamped and
    /// given the next `seq` like any line; "A note changes nothing and is
    /// never undone." Returns its `seq`.
    @discardableResult
    public func note(_ event: String, _ fields: [String: JSONValue] = [:], text: String) -> Int {
        var note = fields
        note["event"] = .string(event)
        return commandLog.note(note, text: text, source: CommandSource(kind: .engine), ts: variables.timestamp())
    }

    /// Spec 2 §3 as corrected 2026-12-08 (Area 28) — "half a second later".
    public static let crashDelayNanoseconds: Int64 = 500_000_000

    /// Spec 2 §8 as corrected 2026-12-08 (Area 28) — a command refused before
    /// it reached the queue (an OSC message that didn't parse): stamped now
    /// and sent on the `commands` topic after the lines before it, never
    /// written. Any thread.
    public func refuse(_ source: CommandSource, command: Command?, text: String, _ rejection: Rejection) {
        let ts = variables.timestamp()
        if let command {
            commandLog.refuse(CommandRefusal(ts: ts, source: source, command: command, rejection: rejection))
        } else {
            commandLog.refuse(CommandRefusal(ts: ts, source: source, text: text, rejection: rejection))
        }
    }

    /// Spec 5 §2 — "The engine writes a changed document": the roots the
    /// library and machine were loaded from, with the snapshots they were
    /// loaded from, so the writer knows what the files hold. Called once,
    /// before the engine starts.
    public func attachDocuments(libraryRoot: URL, machineRoot: URL, librarySnapshot: RootSnapshot, machineSnapshot: RootSnapshot,
                                disk: Disk = .live) {
        let variables = self.variables
        let writer = DocumentWriter(libraryRoot: libraryRoot, machineRoot: machineRoot, librarySnapshot: librarySnapshot,
                                    machineSnapshot: machineSnapshot, disk: disk, fileStamp: { variables.fileStamp() })
        let reload = ReloadState.loaded(library: library, machine: machine, librarySnapshot: librarySnapshot, machineSnapshot: machineSnapshot)
        machineRootPath = machineRoot.standardizedFileURL.path
        documents = DocumentStore(writer: writer, library: library, machine: machine, kept: KeptVersions.reading(librarySnapshot.versions),
                                  reload: reload, log: log, wallMilliseconds: { variables.wallMilliseconds })
    }

    /// Spec 5 §10 — look for changes that arrived on disk: the folder
    /// watcher asks, from its own thread, and so does the engine at start.
    public func requestScan() {
        documents?.writer.requestScan()
    }

    /// Spec 9 §4 — before the engine stops, every unwritten edit is written,
    /// and the writer finishes. On the control side, with the control thread
    /// stopped.
    public func flushDocuments(now: MonotonicTime) {
        guard let documents else { return }
        documents.writeDue(library: &library, machine: &machine, now: now, everything: true)
        documents.writer.waitUntilIdle()
        _ = documents.absorbReports(library: &library, machine: &machine, now: now)
    }

    /// Spec 9 §2 and §7 — the documents with edits that aren't on disk, each
    /// by its root and its path in it: after `flushDocuments`, the ones the
    /// engine "couldn't write". On the control side.
    public var unsavedDocuments: [String] {
        documents?.unsaved(library: library, machine: machine) ?? []
    }

    public var queuedGroups: Int { queue.count }

    /// The instance handles a channel holds: its live media and an outgoing one.
    public func handles(onChannel channel: Int) -> [InstanceHandle] {
        guard let rt = model.channels[channel] else { return [] }
        var out: [InstanceHandle] = []
        if let m = rt.live.media, m.source != nil { out.append(m.handle) }
        if case .content(let c)? = rt.outgoing, let m = c.media, m.source != nil { out.append(m.handle) }
        return out
    }

    // MARK: - One tick

    /// Spec 4 §3 — build the plan for `frame`: engine-issued commands, then the
    /// queued groups, then the runtimes advanced, then the plan.
    public func build(for frame: Int64, now: MonotonicTime) -> FramePlan {
        model.frame = frame
        // Spec 4 §3 — whatever this build's plan may name waits, when released, for a plan built after it.
        backend.resources.noteBuild(frame: frame)
        sweepReleases(before: frame)
        advanceRuntimes(frame)
        noteUnderruns(frame)
        var groups = engineGroups(frame)
        groups += queue.drain()
        lastExecuted = []
        lastReplaced = pendingReplacement
        pendingReplacement = []
        lastRejected = []
        lastResults = []
        lastCrashApp = false
        lastLibraryEvents = []
        lastLockAnswers = []
        lastMediaEvents = []
        lastHistoryEvent = nil
        lastSavingEvent = nil
        lastRootsChanged = false
        mediaFilesChanged = false
        posterFilesChanged = false
        changedTimers = []
        // Spec 5 §5 — a typing run "closes one second later": its one line.
        commandLog.closeRuns(now: now)
        // Spec 9 §6 (plan) — while a restore is read, "An arriving file is looked at after the restore applies".
        if let documents {
            let changes = documents.absorbReports(library: &library, machine: &machine, now: now, holdingScans: restoreIsParked)
            // Spec 9 §2 — `conflict`: "When a file arriving on disk loses to unwritten edits (Spec 5 §10)".
            for conflict in documents.takeKeptConflicts() {
                note("conflict", ["document": .string(conflict.document), "kept": .string(conflict.kept)],
                     text: "\(conflict.document) changed on disk while it had unwritten edits; the arriving file was kept as \(conflict.kept)")
            }
            if !changes.isEmpty {
                reloaded(changes)
                // Spec 7 §4 — "after every applied edit group, reload or library restore".
                kept = kept.refreshed(for: model.state.pointer, library: library, machine: machine)
            }
            // Spec 5 §8 — "A reload drops steps", with one `stepsDropped` note (Spec 9 §2).
            dropSteps(history.drop(touching: documents.takeReloaded()), cause: "file")
        }
        // Spec 9 §3 and §6 — what the snapshot worker wrote and read, before the queued groups.
        absorbSnapshots(frame: frame, now: now)
        // Spec 8 §2 — what the media worker found, "through the one queue", before the queued groups.
        absorbMedia(frame: frame, now: now)
        // Spec 8 §6 and Spec 9 §6 (plan) — a park neither worker has answered in time fails, whichever workers run here.
        checkParkTimeout(frame: frame, now: now)
        // Spec 10 §12 — an unlock or a reset the keeper passed, before the queued groups: a command sent after its
        // `ok` finds the station unlocked.
        absorbLock(frame: frame, now: now)
        for group in groups { run(group, frame: frame, now: now) }
        playPastEndStart(frame: frame, now: now)
        // Spec 5 §2 — the writes that are due, planned here and carried out on the writer's queue.
        if let documents, documents.writeDue(library: &library, machine: &machine, now: now) {
            lastRootsChanged = true
            kept = kept.refreshed(for: model.state.pointer, library: library, machine: machine)
        }
        // Spec 5 §2 and Spec 4 §2 as corrected 2026-11-28 — the outputs and settings an edit changed, applied
        // between ticks at the running tick, before the textures are sized from the outputs (Area 17).
        applyMachine(frame: frame)
        if let outputSinks {
            let due = outputSinks.sweep(frame: frame)
            if !due.isEmpty { sinksRetired?(due) }
        }
        // Spec 4 §5 and Spec 5 §2 — "A new channel or stack gets its textures before the tick that first draws
        // it": whatever this build's commands changed, the plan below names textures that exist, at their sizes.
        rebuildResources(frame: frame)
        // Spec 9 §3 — "Every ten minutes", when something changed.
        timerSnapshot(now: now)
        // Spec 9 §5 — the `history` topic follows "whenever either stack changes".
        var named: Set<String>?
        if history != historySent {
            historySent = history
            lastHistoryEvent = history.event(seq: commandLog.lastSeq)
            named = history.snapshotIDs
        }
        // Spec 9 §7 — the `saving` topic, and the notes of a full disk.
        updateSaving(now: now)
        // Spec 9 §4 — the last state: "After a runtime group, within a second ... At least once a minute".
        lastStateKeeper?.keep(state: model.state, pendingClears: pendingClears.keys.sorted(),
                              changed: !lastExecuted.isEmpty || !lastReplaced.isEmpty, now: now, playheads: { playheads(at: frame) })
        // Spec 8 §2 — missing state, worked out again when the indexes or what is known of the files changed.
        refreshMedia()
        updateLive(frame: frame)
        syncTransports(frame)
        reconcileGrades(frame)
        updateTimerFeedback(frame: frame)
        let remaining = updateRemaining(frame: frame)
        let plan = buildPlan(frame)
        backend.prepare(plan)
        for channel in model.channels.keys { model.channels[channel]?.snapshotPending = false }
        lastPlan = plan
        stateLock.lock()
        stateSnapshot = model.state
        if lastRebuild != nil { surfacesSnapshot = (previewSurfaces, pictureSurfaces) }
        if let named { namedSnapshot = named }
        if lastRootsChanged || rootsSnapshot == nil { rootsSnapshot = (library, machine) }
        publishedMediaState = (mediaFiles, mediaTiles)
        liveSnapshot = (lastLive, Int(frame))
        timersSnapshot = timerReadings(at: frame)
        remainingSnapshot = remaining
        stateLock.unlock()
        builtAt.store(now.nanoseconds, ordering: .releasing)
        return plan
    }

    /// Spec 4 §3 — a source's slot is reused only after every plan that could
    /// name it was consumed; two ticks is the plan ring's depth of slack. And
    /// only once the render thread has taken a plan built after the release:
    /// while the control thread is behind, the render thread reuses a plan
    /// from before it, and can still pick from the source. The control
    /// thread, catching up, can build twice for one frame, so "after" is a
    /// later frame.
    private func sweepReleases(before frame: Int64) {
        let taken = planTaken?() ?? Int64.max
        var keep: [(handle: InstanceHandle, releasedAt: Int64)] = []
        for entry in pendingSourceRemovals {
            if entry.releasedAt + 2 <= frame, taken > entry.releasedAt {
                sources.remove(entry.handle)
                handlePool.append(entry.handle.rawValue)
            } else {
                keep.append(entry)
            }
        }
        pendingSourceRemovals = keep
    }

    /// Found on the soak of 2026-11-27, which counted 94 underruns in one minute and could not say where: every half
    /// second, each channel's missed samples since the last look, in the log with the item and the device (Spec 4
    /// §13: "the log sees the detail").
    private func noteUnderruns(_ frame: Int64) {
        guard audio != nil, frame % 30 == 0 else { return }
        var seen: [ObjectIdentifier: Int64] = [:]
        for (channel, rt) in model.channels {
            var media: [MediaRuntime] = rt.soundTails.map(\.media)
            if case .media(let m) = rt.live { media.append(m) }
            if case .content(.media(let m))? = rt.outgoing { media.append(m) }
            for m in media {
                guard let attachment = m.audio else { continue }
                for member in attachment.members {
                    let key = ObjectIdentifier(member.instance)
                    let count = member.instance.underruns
                    seen[key] = count
                    let before = underrunsSeen[key] ?? 0
                    if count > before {
                        let name = m.entry.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? m.ref
                        log.warning("audio: channel \(channel) missed \(count - before) samples of \(name) on \(member.graph.key)")
                    }
                }
            }
        }
        underrunsSeen = seen
    }

    /// Spec 4 §6 — readiness of cold writes; Spec 4 §7 — transitions and grades ending.
    private func advanceRuntimes(_ frame: Int64) {
        for channel in model.channels.keys.sorted() {
            guard var rt = model.channels[channel] else { continue }
            // Spec 8 §9 — a stopped or not-yet-ready instance whose poster wasn't loaded when its write
            // landed takes it once it loads; one holding the previous picture for its transition keeps holding it.
            if case .media(var m) = rt.live, m.poster.isNone, !m.missing, let key = m.posterKey,
               !m.ready || m.transport == .stopped, rt.outgoing == nil {
                let poster = posters.poster(key)
                if !poster.isNone {
                    m.poster = poster
                    rt.live = .media(m)
                }
            }
            // Spec 4 §6 as corrected 2026-11-30, Seeking — a waiting seek's reader with its first frame: cut to it.
            if case .media(var m) = rt.live, m.pendingSeek?.source.isReady == true {
                completeSeek(&m, channel: channel, frame: frame)
                rt.live = .media(m)
            }
            // Spec 4 §12 as corrected 2026-11-30 — "A file's sound can't be read": the picture plays on, silent.
            if case .media(var m) = rt.live, m.audioDecoder?.isFailed == true {
                soundCantBeRead(&m, channel: channel, frame: frame)
                rt.live = .media(m)
            }
            if case .content(.media(var m))? = rt.outgoing, m.audioDecoder?.isFailed == true {
                soundCantBeRead(&m, channel: channel, frame: frame)
                rt.outgoing = .content(.media(m))
            }
            if case .media(var m) = rt.live, !m.missing, !m.ready, let source = m.source, source.isReady {
                m.ready = true
                m.clock = MediaClock(anchorFrame: frame, anchorMs: m.startMs ?? m.inMs, playing: m.transport == .playing)
                // The decoder knows the stream now: its layout and size replace the index's guess.
                m.layout = source.layout
                m.size = source.size.pixelCount > 0 ? source.size : m.size
                m.matrix = (m.size.width <= 720 && m.size.height <= 576) ? .bt601 : .bt709
                m.range = source.layout.isYCbCr ? .limited : .full
                rt.live = .media(m)
                if var t = rt.transition, t.startFrame == nil {
                    // Spec 4 §6 — "starts its transition when the first decoded frame arrives", from the previous
                    // picture it held while it waited; Spec 4 §11 as corrected 2026-11-27 — a J cut's no earlier
                    // than its delay.
                    t.startFrame = max(frame, t.notBefore ?? frame)
                    rt.transition = t
                }
            }
            if let t = rt.transition, t.isComplete(at: frame) {
                if case .content(let c)? = rt.outgoing { releasePicture(c, frame: frame, soundUntil: rt.outgoingSoundUntil, in: &rt) }
                rt.outgoing = nil
                rt.outgoingSoundUntil = nil
                rt.transition = nil
                rt.snapshotPending = false
            }
            // Spec 4 §11 as corrected 2026-11-27 — a tail's sound goes "when the fade ends".
            if rt.soundTails.contains(where: { $0.until <= frame }) {
                for tail in rt.soundTails where tail.until <= frame { release(.media(tail.media), frame: frame) }
                rt.soundTails.removeAll { $0.until <= frame }
            }
            if rt.grade.isComplete(at: frame), rt.grade.durationFrames > 0 {
                rt.grade = GradeRun(targetRef: rt.grade.targetRef, from: rt.grade.to, to: rt.grade.to, startFrame: frame, durationFrames: 0)
            }
            model.channels[channel] = rt
        }
        for output in model.outputs.keys {
            guard var ort = model.outputs[output] else { continue }
            if let run = ort.switchRun, run.isComplete(at: frame) { ort.switchRun = nil }
            if let run = ort.blackout, run.isComplete(at: frame) {
                ort.blackoutMix = run.toBlack ? 1 : 0
                ort.blackout = nil
            }
            model.outputs[output] = ort
        }
    }

    /// Spec 7 §4 — "When the engine clock reaches `atFrame`, the engine sends
    /// `next` if the trigger is live and `disarm` if it isn't, both with
    /// source `scheduler` ... the engine disarms it at its time with a log
    /// line, and the operator fires on by hand." Spec 4 §6 — end of media
    /// with `clear` "asks the control thread to issue `channel N clear` with
    /// source `engine`".
    ///
    /// Spec 4 §6 as corrected 2026-12-08 (Area 27), End of media — "A Clear starts at the out-point in force less its
    /// offset, never before the in-point." In the build for the first frame the picture's media time, read on its
    /// own clock, is at or past the start, before the queued groups: so a pause before the start puts it off, a
    /// seek's first frame past it while the media plays starts it on that frame, and a pause landing on the start's
    /// own frame comes after the clear and does nothing. While a seek's reader pre-rolls the check waits for its
    /// first frame. `play` while paused past the start is `playPastEndStart`'s, after the queued groups.
    private func engineGroups(_ frame: Int64) -> [CommandGroup] {
        var groups: [CommandGroup] = []
        if let armed = model.state.armed, Int64(armed.atFrame) <= frame {
            let live = model.state.liveArmed(library: library, machine: machine, kept: kept) != nil
            if !live {
                log.warning("the countdown to cue \(armed.cueUuid.uuidString.lowercased()) lapsed: an edit means it is no longer the cue next would fire, so it is disarmed and the operator fires on")
            }
            groups.append(CommandGroup(id: GroupID.random(), source: CommandSource(kind: .scheduler), commands: [live ? Command.next : Command.disarm]))
        }
        for channel in model.channels.keys.sorted() {
            guard var rt = model.channels[channel], case .media(var m) = rt.live, !m.missing, m.ready, m.pendingSeek == nil,
                  m.transport == .playing, m.endBehavior == .clear, !m.clearIssued, m.outMs.isFinite, !m.isStill,
                  let instance = model.state.channels[channel]?.content.media, instance.ref == m.ref,
                  let clear = EndClear.of(instance, channel: channel, in: model.state, library: library, machine: machine),
                  passTime(m, at: frame) >= clear.startMs(inMs: m.inMs, outMs: m.outMs) else { continue }
            m.clearIssued = true
            rt.live = .media(m)
            model.channels[channel] = rt
            // Spec 2 §3 — `channel N clear [transition R [DURATION]]`, the instance's own transition when it names one
            // that exists; the channel's otherwise (Spec 1 §8).
            groups.append(CommandGroup(id: GroupID.random(), source: CommandSource(kind: .engine),
                                       commands: [Command.channelClear(channel: .number(channel), transition: clear.own)]))
        }
        // Spec 6 §7 — "`clearafter` clears the slot that many seconds after the set ... The clear is logged as a
        // `popup N clear` from source `engine` (Spec 2 §5), so replaying the log reproduces it."
        for popup in pendingClears.keys.sorted() {
            guard let due = pendingClears[popup], due <= frame else { continue }
            pendingClears[popup] = nil
            groups.append(CommandGroup(id: GroupID.random(), source: CommandSource(kind: .engine), commands: [Command.popupClear(popup: popup)]))
        }
        return groups
    }

    /// Spec 4 §6 as corrected 2026-12-08 (Area 27), End of media, A pause, a seek or a scrub — "`play` ... starts the
    /// clear on that frame". A channel paused at or past its Clear's start that this build's queued groups set playing
    /// starts playing first, so the outgoing instance plays on under the clear's transition, then takes the engine's
    /// clear in the same build, logged after the `play` (G-168). `play` after `stop` is a seek to the in-point, which
    /// `engineGroups` waits for; a seek in the same group, still pre-rolling, waits too.
    private func playPastEndStart(frame: Int64, now: MonotonicTime) {
        for channel in model.channels.keys.sorted() {
            guard let rt = model.channels[channel], case .media(let m) = rt.live, !m.missing, m.ready, m.pendingSeek == nil,
                  m.transport == .paused, !m.clearIssued, m.outMs.isFinite, !m.isStill,
                  let instance = model.state.channels[channel]?.content.media, instance.ref == m.ref,
                  instance.transport == .playing, instance.endBehavior == .clear,
                  let clear = EndClear.of(instance, channel: channel, in: model.state, library: library, machine: machine),
                  passTime(m, at: frame) >= clear.startMs(inMs: m.inMs, outMs: m.outMs) else { continue }
            syncTransport(channel: channel, frame: frame)
            guard var played = model.channels[channel], case .media(var p) = played.live, p.transport == .playing else { continue }
            p.clearIssued = true
            played.live = .media(p)
            model.channels[channel] = played
            // Spec 2 §3 — as `engineGroups`' clear, source `engine`.
            run(CommandGroup(id: GroupID.random(), source: CommandSource(kind: .engine),
                             commands: [Command.channelClear(channel: .number(channel), transition: clear.own)]),
                frame: frame, now: now)
        }
    }

    func projectionContext(frame: Int64, source: CommandSource) -> ProjectionContext {
        let state = model.state
        let variables = self.variables
        let timers = timerReadings(at: frame)
        return ProjectionContext(frame: Int(frame), rate: pacing.masterRate, library: library, machine: machine, missing: missing,
                                 source: source, variables: { name in
                                     // Spec 6 §6 — "the v1.5 guard `when [Timer 1] is 0:00` holds": a timer reads as it shows.
                                     let words = name.split(separator: " ")
                                     if words.count == 2, words[0].lowercased() == "timer", let n = Int(words[1]) {
                                         return (timers[n] ?? .unset).text(format: VariableFormat.durations[0], overrun: false)
                                     }
                                     return variables.value(name, state: state)
                                 }, kept: kept)
    }

    /// Spec 7 §6 — "The engine sends them on a fire, a load, an arm and a
    /// disarm, and after any applied edit group or reload that changes what
    /// they carry". The reading after this build against the last one sent;
    /// a pointer effect is a fire, a load or a disarm.
    private func updateLive(frame: Int64) {
        lastLiveFeedback = nil
        guard !lastExecuted.isEmpty || lastRootsChanged || !lastReplaced.isEmpty else { return }
        let live = LiveSnapshot.reading(state: model.state, library: library, machine: machine, kept: kept)
        // Spec 3 §8 — a restore's `pointer` effect moves the live marker like a fire's.
        var moved = lastReplaced.contains { if case .pointer = $0 { return true } else { return false } }
        var boundary: Bool?
        for line in lastExecuted {
            for effect in line.effects {
                switch effect {
                case .pointer: moved = true
                case .boundary(_, let reset): boundary = reset
                default: break
                }
            }
        }
        let send = LiveSnapshot.feedback(from: lastLive, to: live, moved: moved, frame: Int(frame), rate: pacing.masterRate)
        lastLive = live
        guard send.event else { return }
        lastLiveFeedback = LiveFeedback(messages: send.messages,
                                        event: live.event(frame: Int(frame), rate: pacing.masterRate, seq: commandLog.lastSeq, boundary: boundary))
    }

    /// Spec 2 §8 — "parse, validate, execute, log": the runner validates and
    /// folds the group; every effect then reaches the runtimes. Spec 5 §2 —
    /// the edits it applied change the roots the next group reads, and each
    /// log group of applied edits raises the revision by one and makes one
    /// `library` event carrying the `seq` of its last line.
    func run(_ group: CommandGroup, frame: Int64, now: MonotonicTime) {
        // Spec 8 §6 and Adam's answer of 2026-11-11 (7) — behind a parked delete, a group holding an edit
        // or a media command waits, so every edit applies in the order it arrived; runtime commands run.
        if mediaPark != nil, Self.waitsBehindPark(group) {
            behindPark.append(.group(group))
            return
        }
        // Spec 9 §3 — its snapshot is written, and whatever it waited behind has applied.
        if let answer = snapshotAnswers.removeValue(forKey: group.id) {
            runNow(group, frame: frame, now: now, moved: nil, snapshot: answer)
            return
        }
        let commands = group.commands.map(\.command)
        // Spec 5 §5 — an undo reverses the step on top, which may be a run still open: "any other
        // command ... closes the run early", so every open run writes its line first.
        if commands.contains(where: { $0 == .undo || $0 == .redo }) { commandLog.flush() }
        if !group.source.kind.holdsEdits {
            // Spec 8 §6 — "A group that holds a `media delete` ... is validated whole; then every file it
            // deletes moves"; Spec 9 §6 — a restore, or an undo or redo of one, waits for its file the same way.
            if commands.contains(where: { $0.movesFiles }) || !gateWork(for: commands).isEmpty {
                parkDirect(group, frame: frame, now: now)
                return
            }
            // Spec 9 §3 — `system snapshot`: "its result arrives once the file is complete".
            if snapshots != nil, commands.contains(.systemSnapshot) {
                awaitSnapshot(for: group, frame: frame, now: now)
                return
            }
        }
        runNow(group, frame: frame, now: now, moved: nil)
    }

    /// Spec 8 §6 — the edit context: the day, and the time a delete applies. Spec 10 §11 — with the facts of this
    /// Mac an edit of the outputs, the audio outputs and the machine settings is checked against (Area 17 built
    /// the checks; Area 18 fills them, on Adam's answer to its plan).
    var editingContext: EditContext {
        EditContext(today: variables.today(), timestamp: variables.timestamp(), checks: machineChecks,
                    passcode: passcodeStanding?() ?? .unknown("this engine keeps no passcode"))
    }

    /// Spec 10 §11 and Spec 5 §6 as corrected 2026-11-28 — "what the engine knows of this Mac": the devices and the
    /// fonts as the process last read them, where media may live (Spec 8 §2, the process's `MediaPlaces`), the
    /// machine root `mediaRoot` is relative to, and the time zones this Mac knows. Each is nil while unknown, and
    /// its check is then left out, as the harness has it unless a test says otherwise.
    var machineChecks: MachineChecks {
        screenLock.lock()
        let devices = knownDevices
        let fonts = knownFonts
        screenLock.unlock()
        return MachineChecks(devices: devices, places: media.places, machineRoot: machineRootPath, fonts: fonts,
                             timeZones: Self.timeZones)
    }

    /// The time zones this Mac knows, by identifier: what `timeZone` may name.
    static let timeZones = Set(TimeZone.knownTimeZoneIdentifiers)

    /// Spec 10 §3 and §11 — the devices of this Mac as the process read them for the `devices` topic: an edit of the
    /// outputs and audio outputs is checked against them from the next group. Any thread.
    public func devicesRead(_ devices: DetectedDevices) {
        screenLock.lock()
        knownDevices = devices
        screenLock.unlock()
    }

    /// Spec 6 §4 and Spec 10 §3 — the PostScript names of the fonts the engine resolves, installed and bundled, as
    /// the `fonts` query lists them: what `fallbackFont` may name from the next group. Any thread.
    public func fontsRead(_ names: Set<String>) {
        screenLock.lock()
        knownFonts = names
        screenLock.unlock()
    }

    /// Runs a group now. `moved` is what the worker did for its deletes and
    /// undeletes (Spec 8 §6); true when the group applied.
    @discardableResult
    func runNow(_ group: CommandGroup, frame: Int64, now: MonotonicTime, moved: [String: Result<[MediaTrashedFile], Rejection>]?,
                materials: [RestoreKey: Result<RestoreMaterial, Rejection>] = [:], snapshot: SnapshotAnswer? = nil) -> Bool {
        let context = projectionContext(frame: frame, source: group.source)
        // Spec 7 §5 — archive's dated title is "the day it runs in the machine's time zone".
        let editing = editingContext
        // Spec 6 §6 and §7 — the timers and the pending clears, settled as the group runs, kept only if it does.
        let settler = GroupSettler(timers: timers, clears: pendingClears, frame: frame, rate: pacing.masterRate,
                                   popupSlots: variables.popupSlots)
        switch CommandRunner.run(group, state: model.state, context: context, editing: editing,
                                 settle: { [appConnected] command, _, result in
                                     // Spec 2 §3 as corrected 2026-12-08 (Area 28) — "`noop` when no app is connected".
                                     if case .systemCrash(.app) = command, appConnected?() != true { return .noop }
                                     return settler.settle(command, result: result)
                                 },
                                 media: { [unowned self] command, source in prepareMedia(command, source: source) },
                                 moved: moved, parking: mediaPark != nil, history: history, restores: restoreInputs(materials),
                                 snapshot: snapshot ?? (snapshots == nil ? .unavailable : .pending)) {
        case .failure(let rejection):
            reject(group, rejection)
            return false
        case .success(let outcome):
            model.state = outcome.state
            kept = outcome.kept
            timers = settler.timers
            pendingClears = settler.clears
            absorb(outcome, client: group.client, frame: frame, now: now)
            return true
        }
    }

    /// Spec 2 §8 — a rejected group: its rejection, answered to its sender.
    func reject(_ group: CommandGroup, _ rejection: Rejection) {
        // Spec 5 §5 — "any other command from that client closes the run early".
        if let client = group.client { commandLog.closeRun(of: client) }
        rejections.append(rejection)
        lastRejected.append(RejectedGroup(id: group.id, source: group.source, rejection: rejection))
        // Spec 2 §8 as corrected 2026-12-08 (Area 28) — sent on the `commands` topic, each of its commands, never written.
        let ts = variables.timestamp()
        for refusal in CommandRefusal.group(group, rejection, ts: ts) { commandLog.refuse(refusal) }
        log.warning("rejected \(group.source.kind.rawValue) group: \(rejection.message)")
    }

    /// What an applied run leaves: its lines logged, the roots its edits
    /// left, one `library` event per log group of applied edits (Spec 5 §2),
    /// and its effects reaching the runtimes. Spec 8 §6 — "The group's one
    /// `library` event waits for" a held delete still parked; held edits that
    /// wait behind one park, or queue behind the park already there.
    func absorb(_ outcome: RunOutcome, client: String?, frame: Int64, now: MonotonicTime) {
        lastExecuted.append(contentsOf: outcome.executed)
        let logged = commandLog.record(outcome.executed, client: client, now: now, ts: variables.timestamp())
        // Spec 2 §9 as corrected 2026-12-08 (Area 28) — a held edit of a fired cue is logged in a later run: its fire's
        // `by` is the firing line's `seq` in this one.
        var outcome = outcome
        if let first = logged.first, !first.folded {
            outcome.parked = outcome.parked.map { $0.resolvingFire(firstSeq: first.seq) }
            outcome.snapshots = outcome.snapshots.map { $0.resolvingFire(firstSeq: first.seq) }
        }
        // Spec 2 §9 — the result of the group as it was sent: its first line is the first command's, under the id it came with.
        if let sent = outcome.executed.first?.group { lastResults.append(GroupResult(id: sent, lines: logged)) }
        // Spec 5 §8 — the stacks as the run left them. Spec 5 §5 — a typing run is "one undo step, whose
        // inverse is the value from before the run": a later edit of a run folds into the run's step.
        history = outcome.history
        if let only = logged.first, logged.count == 1, only.folded, let sent = outcome.executed.first?.group, only.executed.group != sent {
            history.foldTop(intoRun: only.executed.group)
        }
        // Spec 6 §8 — "after every timer command that changes the timer", with that line's `seq` (Spec 2 §9).
        for line in logged where line.executed.result == .ok {
            switch line.executed.command {
            case .timerSet(let n, _, _), .timerStart(let n), .timerPause(let n), .timerReset(let n): changedTimers.append((n, line.seq))
            default: break
            }
        }
        let applied = AppliedEdits.groups(in: logged.map(\.executed))
        let waiting = Set(outcome.parked.map(\.group)).union(mediaPark?.groups ?? [])
        if !applied.isEmpty {
            let before = (library: library, machine: machine)
            library = outcome.library
            machine = outcome.machine
            lastRootsChanged = true
            documents?.noteEdits(before: before, library: library, machine: machine, executed: outcome.executed, now: now)
            for edits in applied {
                let seq = logged.filter { $0.executed.group == edits.group }.map(\.seq).max() ?? commandLog.lastSeq
                if waiting.contains(edits.group) || heldEvents[edits.group] != nil {
                    var stash = heldEvents[edits.group] ?? HeldEvent(source: edits.source, changed: [], seq: seq, cause: edits.cause)
                    stash.changed += edits.changed
                    stash.seq = max(stash.seq, seq)
                    if stash.cause == .edit { stash.cause = edits.cause }
                    heldEvents[edits.group] = stash
                } else {
                    revision += 1
                    lastLibraryEvents.append(LibraryEvent(rev: revision, cause: edits.cause, group: edits.group, source: edits.source,
                                                          changed: edits.changed, seq: seq))
                }
            }
        }
        // Spec 8 §6 — a held group whose delete resolved: its one event, now.
        for (group, stash) in heldEvents.sorted(by: { $0.value.seq < $1.value.seq }) where !waiting.contains(group) {
            heldEvents[group] = nil
            guard !stash.changed.isEmpty else { continue }
            revision += 1
            lastLibraryEvents.append(LibraryEvent(rev: revision, cause: stash.cause, group: group, source: stash.source,
                                                  changed: LibraryChange.merged(stash.changed), seq: stash.seq))
        }
        for executed in outcome.executed {
            for effect in executed.effects { apply(effect, frame: frame) }
            // Spec 2 §5 — a macro that cannot run whole "runs nothing and is logged `noop`";
            // the engine log says why (CLAUDE.md: unknown input is a noop and a log line).
            if case .macro(let number) = executed.command, let refusal = executed.refusal {
                log.warning("macro \(number) ran nothing: \(refusal.message)")
            }
            // Spec 8 §3 and §4 — an import's job and a rebuild's walk start once their group applied.
            if case .media(let media) = executed.command, executed.result == .ok { startMediaWork(media, job: executed.job) }
            // Spec 2 §3 as corrected 2026-12-08 (Area 28) — the crash commands act once their line is logged.
            if executed.result == .ok {
                switch executed.command {
                case .systemCrash(.engine):
                    crashDue = crashDue ?? now.advanced(by: Self.crashDelayNanoseconds)
                    log.error("system crash engine from \(executed.source.kind.rawValue): the engine ends by an abort in half a second")
                case .systemCrash(.app):
                    lastCrashApp = true
                    log.warning("system crash app from \(executed.source.kind.rawValue): crash sent to the app")
                case .systemHang:
                    hangRequested = true
                    log.error("system hang engine from \(executed.source.kind.rawValue): the control loop and the API stop after this build")
                default:
                    break
                }
            }
            // Spec 5 §2 — a held edit that was refused "yields `blocked` with its reason"; Spec 8 §2 —
            // "any refusal of a media command is `blocked` with its reason and logged".
            // Spec 9 §3 — "When a playlist is loaded (`playlist "TITLE"`, Spec 7 §3), the v1 stand-in for a service start".
            if case .playlistLoad = executed.command, executed.result == .ok { takeSnapshot(.playlist, now: now) }
            if executed.command.logKind == .edit || executed.command.cmd.hasPrefix("media.") || executed.command.isHistoryOrRestore
                || executed.command == .systemSnapshot,
               executed.result == .blocked, let refusal = executed.refusal {
                let text = CommandText.print(executed.command) ?? executed.command.cmd
                log.warning("blocked \(executed.source.kind.rawValue) edit \(text): \(refusal.reason.rawValue): \(refusal.message)")
            } else if case .historyJump = executed.command, executed.result == .blocked, let refusal = executed.refusal {
                // Spec 5 §8 — `history jump N` held by a cue, macro or key: `notInV1`, and the rest of its group ran.
                log.warning("blocked \(executed.source.kind.rawValue) history jump: \(refusal.reason.rawValue): \(refusal.message)")
            }
        }
        // Spec 9 §3 — a `system snapshot` whose file isn't written yet: its line follows the file.
        for wanted in outcome.snapshots { snapshotWaits[takeSnapshot(.command, now: now)] = .held(wanted) }
        // Spec 8 §6 — held edits behind a delete whose files must move first.
        if !outcome.parked.isEmpty {
            if mediaPark == nil {
                parkHeld(outcome.parked, frame: frame, now: now)
            } else {
                behindPark.append(.held(outcome.parked))
            }
        }
    }

    /// Spec 5 §2 — "goes up by one for every ... reload from disk", and one
    /// `library` event with cause `file`, no group and no source, carrying
    /// the `seq` of the last line logged before it (Spec 2 §9).
    private func reloaded(_ changes: [LibraryChange]) {
        revision += 1
        lastRootsChanged = true
        lastLibraryEvents.append(LibraryEvent(rev: revision, cause: .file, changed: changes, seq: commandLog.lastSeq))
        // Spec 8 §2 — an index that reloaded may name files no walk has looked at.
        if changes.contains(where: { $0.object == "media" }) { mediaWorker?.requestWalk() }
    }

    /// Spec 9 §4 — "When the engine stops on request ... writes the file at
    /// once with `clean: true`": the state and the pending clears as they
    /// are, on disk when this returns. Nothing to do for an engine that
    /// never launched on roots on disk. On the control side, the loop stopped.
    func endLastState(now: MonotonicTime) {
        lastStateKeeper?.end(state: model.state, pendingClears: pendingClears.keys.sorted(), playheads: playheads(at: model.frame), now: now)
    }

    // MARK: - Restores (Spec 3 §8)

    /// Spec 3 §8 — "Restores replace ShowState wholesale: in v1
    /// restore-last-state does, from `state/last.json` (Spec 9 §4), and in
    /// v1.5 runtime undo does ... the engine diffs old and new state and
    /// synthesizes `transition` effects as cuts, `attribute` effects for
    /// every changed attribute, and a `pointer` effect". Spec 9 §4 — "Every
    /// change is a cut ... and outgoing instances are dropped."
    ///
    /// `new` is the state to hold from `frame` on, already made for this
    /// library and machine (`LastState.restored`). Each channel whose
    /// content differs gets a new runtime, the old one released: from its
    /// in-point, or as corrected 2026-12-08 (Spec 9 §4, Area 28, G-170) at
    /// the playhead `playheads` gives for its channel, "as a seek puts them
    /// there (Spec 4 §6)". Each output lands on its stack with no switch or
    /// blackout running; pending popup clears go, since the state that set
    /// them is gone; and the kept copies are taken for the pointer (Spec 7
    /// §4: "at a launch or a state restore"). Timers aren't in ShowState and
    /// are left as they are. On the control side, between builds.
    public func replaceState(_ new: ShowState, frame: Int64, playheads: [Int: Int] = [:]) {
        let effects = StateReplacement.effects(from: model.state, to: new)
        model.state = new
        restoreStarts = playheads
        for effect in effects { apply(effect, frame: frame) }
        restoreStarts = [:]
        for output in runningOutputs {
            var runtime = model.outputs[output.number] ?? OutputRuntime()
            runtime.switchRun = nil
            runtime.blackout = nil
            let stack = new.outputs[output.number] ?? output.defaultStack
            runtime.blackoutMix = new.stacks[stack]?.blackout == true ? 1 : 0
            model.outputs[output.number] = runtime
        }
        // A box has no earlier text to dissolve from: what it shows next is a cut too.
        model.boxRuns.removeAll()
        pendingClears = [:]
        kept = KeptCopies().refreshed(for: new.pointer, library: library, machine: machine)
        pendingReplacement.append(contentsOf: effects)
    }

    // MARK: - Effects to runtimes (Spec 3 §6, "Who acts": the engine)

    private func apply(_ effect: Effect, frame: Int64) {
        switch effect {
        case .transition(let e):
            handleTransition(e, frame: frame)
        case .seek(let channel, let ms):
            seek(channel: channel, positionMs: Double(ms), frame: frame)
        case .steppedOn(let channel, let dropped):
            // Spec 3 §4 — "the engine cuts that content out immediately".
            guard var rt = model.channels[channel] else { return }
            if case .content(let c)? = rt.outgoing, c.media?.ref == dropped {
                release(c, frame: frame)
                rt.outgoing = nil
                model.channels[channel] = rt
            }
        case .attribute(let channel, let attribute, _, let new, let ms):
            switch (attribute, new) {
            case (.grade, .grade(let ref)):
                startGrade(channel: channel, ref: ref, ms: ms, frame: frame)
            case (.gain, .gain(let db)):
                // Spec 4 §11 — "the channel's tracked gain plus any override".
                model.channels[channel, default: ChannelRuntime()].gainDb = db
                if let audio, let m = model.channels[channel]?.live.media, let attachment = m.audio {
                    audio.setGain(db + (m.gainOverride ?? 0), for: attachment)
                }
            default:
                break
            }
        case .stackSwitch(let output, let old, let new, let transition):
            let object = transition.flatMap { library.transition($0) }
            let frames = object.map { pacing.frames(forMs: $0.ms) } ?? 0
            var ort = model.outputs[output] ?? OutputRuntime()
            ort.switchRun = frames > 0 && object?.type != .cut
                ? SwitchRun(oldStack: old, newStack: new, easing: object?.easing ?? .linear, startFrame: frame, durationFrames: frames)
                : nil
            model.outputs[output] = ort
        case .blackout(let stack, _, let new, let transition):
            let object = transition.flatMap { library.transition($0) }
            let frames = object.map { pacing.frames(forMs: $0.ms) } ?? 0
            for output in runningOutputs where (model.state.outputs[output.number] ?? output.defaultStack) == stack {
                var ort = model.outputs[output.number] ?? OutputRuntime()
                let from = ort.blackout.map { $0.mix(at: frame) } ?? ort.blackoutMix
                if frames > 0 {
                    ort.blackout = BlackoutRun(toBlack: new, easing: object?.easing ?? .linear, startFrame: frame, durationFrames: frames, fromMix: from)
                } else {
                    ort.blackout = nil
                    ort.blackoutMix = new ? 1 : 0
                }
                model.outputs[output.number] = ort
            }
        case .build:
            if !slideWarned {
                slideWarned = true
                log.warning("designed slides are v2; a slide write renders nothing")
            }
        case .passthrough(let command):
            switch command {
            case .audioMute(let target, let switchState):
                audioMute(target, switchState)
            case .timerSet, .timerStart, .timerPause, .timerReset:
                // Spec 6 §6 — run on the timers as the group settled (`GroupSettler`).
                break
            default:
                log.info("passthrough \(command.cmd) (handled outside the spike)")
            }
        case .mute, .variable, .boundary, .pointer, .blocked, .applied, .noop:
            break
        }
    }

    /// Spec 2 §3 — `audio N mute on | off | toggle`: "Mutes a numbered audio
    /// output; `audio all` for every one", and "With `all`, `toggle` turns
    /// every one on unless every one is already on, when it turns them all
    /// off" (Spec 10 §7). Spec 4 §11 — "`audio all mute` is one command over
    /// every device". A number that is not an audio output of this machine
    /// changes nothing; the muted set is kept with or without an audio system.
    private func audioMute(_ target: Target, _ switchState: SwitchState) {
        let numbers: [Int]
        let muted: Bool
        switch target {
        case .number(let n):
            guard machine.audioOutput(n) != nil else { return }
            numbers = [n]
            muted = switchState.resolve(current: mutedAudioOutputs.contains(n))
        case .all:
            numbers = machine.audioOutputs.map(\.number).sorted()
            muted = switchState.resolve(all: numbers.map { mutedAudioOutputs.contains($0) })
        }
        for number in numbers {
            if muted { mutedAudioOutputs.insert(number) } else { mutedAudioOutputs.remove(number) }
            audio?.setMuted(muted, output: number)
        }
    }

    /// Spec 3 §4 and Spec 4 §7 — a write: the new instance becomes the live
    /// runtime; the previous one becomes the outgoing of the transition, still
    /// playing, unless the transition was interrupted or the write restarts
    /// the same media, in which case the outgoing is a snapshot of the channel
    /// texture as it was. Text has no channel pass (Spec 4 §7), so a write to
    /// text replaces the picture at once and the boxes transition instead.
    private func handleTransition(_ e: TransitionEffect, frame: Int64) {
        let object = library.transition(e.transition)
        let type = object?.type ?? .cut
        let durationFrames = e.ms > 0 ? pacing.frames(forMs: e.ms) : 0
        let easing = object?.easing ?? .linear
        let color = object?.color.map(ColorValue.init)
        var rt = model.channels[e.channel] ?? ChannelRuntime()
        let previous = rt.live
        let interrupted = rt.transition.map { $0.isRunning(at: frame) } ?? false
        if case .content(let c)? = rt.outgoing { releasePicture(c, frame: frame, soundUntil: rt.outgoingSoundUntil, in: &rt) }
        rt.outgoing = nil
        rt.outgoingSoundUntil = nil
        rt.snapshotPending = false

        let incoming = makeRuntime(for: settledEnd(of: e.to, channel: e.channel), channel: e.channel, frame: frame)
        let previousHasPicture = previous.hasPixels
        // Spec 4 §11 as corrected 2026-11-27 — a J cut "starts it at the trigger and the channel's picture transition
        // that long after it, ..., the outgoing picture held until then" (the projection's `pictureDelayMs`).
        let delayFrames = e.pictureDelayMs > 0 ? pacing.frames(forMs: e.pictureDelayMs) : 0
        let cutLike = (type == .cut || durationFrames <= 0) && delayFrames == 0

        // Spec 4 §11 — the audio transition "between the outgoing and incoming instance of a channel, with its offset",
        // its gains following its easing; the outgoing's sound plays until its part of it ends.
        var soundUntil: Int64?
        if let audio, previous.media?.audio != nil || incoming.media?.audio != nil {
            let object = library.audioTransition(e.audioTransition)
            audio.startTransition(outgoing: previous.media?.audio, incoming: incoming.media?.audio, type: object?.type ?? .cut,
                                  ms: e.audioMs, offsetMs: e.audioOffsetMs, easing: object?.easing ?? .linear)
            if previous.media?.audio != nil {
                soundUntil = frame + pacing.frames(forMs: max(0, e.audioOffsetMs)) + pacing.frames(forMs: max(0, e.audioMs))
            }
        }

        if case .text = incoming {
            releasePicture(previous, frame: frame, soundUntil: soundUntil, in: &rt)
            rt.live = incoming
            rt.transition = nil
            model.channels[e.channel] = rt
            return
        }

        if case .media(let m) = incoming, !m.missing, !m.ready {
            // Spec 4 §6 as corrected 2026-11-24 and 25 — a cold write "starts its transition when the first decoded
            // frame arrives. Until then a cut shows the item's poster frame from the tick it lands; any other
            // transition holds what the channel showed, the previous content playing on with its sound, or nothing on
            // an empty channel, so the transition mixes the previous picture with the new item's frames ..., never
            // with its poster."
            if cutLike {
                releasePicture(previous, frame: frame, soundUntil: soundUntil, in: &rt)
            } else if previousHasPicture {
                rt.outgoing = .content(previous)
                rt.outgoingSoundUntil = soundUntil
            } else {
                releasePicture(previous, frame: frame, soundUntil: soundUntil, in: &rt)
                rt.outgoing = .nothing
            }
            rt.live = incoming
            let isCut = type == .cut || durationFrames <= 0
            rt.transition = TransitionRun(type: type, easing: easing, color: color, durationFrames: isCut ? 0 : durationFrames, startFrame: nil,
                                          notBefore: delayFrames > 0 ? frame + delayFrames : nil)
            model.channels[e.channel] = rt
            return
        }

        // Spec 4 §7 as corrected 2026-11-25 — "On a channel that held no picture the outgoing is transparent, so a
        // dissolve fades the new content in"; a transition from nothing to nothing (a clear of an empty channel) cuts.
        let fadesIn = !cutLike && !previousHasPicture && incoming.hasPixels
        if cutLike || !previousHasPicture {
            releasePicture(previous, frame: frame, soundUntil: soundUntil, in: &rt)
            if fadesIn { rt.outgoing = .nothing }
        } else if interrupted || e.restart {
            rt.outgoing = .snapshot
            rt.snapshotPending = true
            releasePicture(previous, frame: frame, soundUntil: soundUntil, in: &rt)
        } else {
            rt.outgoing = .content(previous)
            rt.outgoingSoundUntil = soundUntil
        }
        rt.live = incoming
        let isCut = type == .cut || durationFrames <= 0
        rt.transition = TransitionRun(type: type, easing: easing, color: color,
                                      durationFrames: isCut || (!previousHasPicture && !fadesIn) ? 0 : durationFrames, startFrame: frame + delayFrames,
                                      notBefore: delayFrames > 0 ? frame + delayFrames : nil)
        model.channels[e.channel] = rt
    }

    /// Spec 3 §4 — a grade write "carries an optional duration: with none it
    /// applies on the next frame; with one, the engine interpolates".
    private func startGrade(channel: Int, ref: Int, ms: Int?, frame: Int64) {
        var rt = model.channels[channel] ?? ChannelRuntime()
        let to = ref == 0 ? GradeParameters.identity : (library.grade(ref).map(GradeParameters.init) ?? .identity)
        let from = rt.grade.current(at: frame)
        rt.grade = GradeRun(targetRef: ref, from: from, to: to, startFrame: frame, durationFrames: ms.map { pacing.frames(forMs: $0) } ?? 0)
        model.channels[channel] = rt
    }

    /// Spec 3 §3 rule 4 and others reset attributes without an effect per
    /// channel; the runtime follows the state's grade whenever they differ.
    private func reconcileGrades(_ frame: Int64) {
        for (number, channel) in model.state.channels {
            let ref = channel.attributes.grade.value
            if (model.channels[number]?.grade.targetRef ?? 0) != ref {
                startGrade(channel: number, ref: ref, ms: nil, frame: frame)
            }
        }
    }

    /// Spec 3 §4 — transport: "`pause` stops consuming the ring and holds the
    /// media time; `stop` flushes the ring and resets to the in-point; `play`
    /// resumes." (Spec 4 §11.) The clock follows the state's transport.
    private func syncTransports(_ frame: Int64) {
        for channel in model.channels.keys { syncTransport(channel: channel, frame: frame) }
    }

    /// Spec 3 §4 — one channel's transport, as `syncTransports`.
    private func syncTransport(channel: Int, frame: Int64) {
        guard var rt = model.channels[channel], case .media(var m) = rt.live,
              let instance = model.state.channels[channel]?.content.media, instance.ref == m.ref else { return }
        var restart = false
        if instance.transport != m.transport {
            switch instance.transport {
            case .paused:
                m.clock.pause(at: frame, millisecondsPerTick: pacing.millisecondsPerTick)
                if let a = m.audio { audio?.setPlaying(false, for: a) }
            case .playing:
                if m.transport == .stopped {
                    m.clock = MediaClock(anchorFrame: frame, anchorMs: m.inMs, playing: true)
                    m.clearIssued = false
                    // Spec 4 §11 — after `stop`, play resumes from the in-point: a fresh decoder. Spec 4 §6 as
                    // corrected 2026-11-30 — "`play` after `stop` is a seek to the in-point: the reader starts
                    // there again, its sound with it", unless a seek in the same group already placed it.
                    releaseAudio(of: &m)
                    restart = m.pendingSeek == nil
                } else {
                    m.clock.resume(at: frame)
                    // While a seek waits, the sound comes back with its reader.
                    if let a = m.audio, m.pendingSeek == nil {
                        // Spec 4 §11 as corrected 2026-11-30 — the host time is read again after a pause.
                        forgetFrameLock(of: a)
                        audio?.setPlaying(true, for: a)
                    }
                }
            case .stopped:
                m.clock = MediaClock(anchorFrame: frame, anchorMs: m.inMs, playing: false)
                m.passOffsetMs = 0
                // Spec 4 §11 — "stop flushes the ring".
                releaseAudio(of: &m)
            }
            m.transport = instance.transport
        }
        let replay = changeEndAction(of: &m, to: instance.endBehavior, frame: frame)
        rt.live = .media(m)
        model.channels[channel] = rt
        // A reader that couldn't open leaves the instance as before 2026-11-30: its sound from the in-point now.
        if restart, !beginSeek(channel: channel, targetMs: m.inMs, holdsPoster: true, frame: frame),
           var rt = model.channels[channel], case .media(var m) = rt.live {
            attachAudio(to: &m, channel: channel, atMs: m.inMs)
            rt.live = .media(m)
            model.channels[channel] = rt
        }
        // Hold to Loop once held at the out-point: "plays again from the in-point", a seek there.
        if replay, !restart { beginSeek(channel: channel, targetMs: m.inMs, holdsPoster: false, frame: frame) }
    }

    /// Spec 4 §6 as corrected 2026-12-08 (Area 27), Loops — "The readers, picture and sound, read whether to loop at
    /// each pass's switch, so `channel N end` (Spec 3 §4) takes effect in the pass that plays: Loop to Hold or Clear
    /// ends at the current pass's out-point, picture and sound together, a Clear starting within that pass by its
    /// rule (End of media, below); Hold to Loop goes on into the next pass, or, once held at the out-point, plays
    /// again from the in-point." True when the instance is held at its out-point and now loops: the caller seeks.
    func changeEndAction(of m: inout MediaRuntime, to behavior: EndBehavior, frame: Int64) -> Bool {
        guard behavior != m.endBehavior else { return false }
        let wasLooping = m.loops
        let length = m.outMs - m.inMs
        let time = m.ready && m.pendingSeek == nil ? passTime(m, at: frame) : m.inMs
        if wasLooping, behavior != .loop, length > 0 {
            // The passes played before this one, whose frames the queue timed before it.
            m.passOffsetMs += max(0, ((time - m.inMs) / length).rounded(.down)) * length
        }
        m.endBehavior = behavior
        let loops = behavior == .loop
        m.source?.setLoop(loops)
        m.pendingSeek?.source.setLoop(loops)
        m.audioDecoder?.setLoop(loops)
        return !wasLooping && m.loops && m.ready && m.pendingSeek == nil && m.transport != .stopped && time >= m.outMs
    }

    // MARK: - Runtimes

    func allocateHandle() -> InstanceHandle? {
        guard let raw = handlePool.popLast() else { return nil }
        return InstanceHandle(rawValue: raw)
    }

    /// Spec 4 §6 as corrected 2026-12-08 (Area 27), Loops — "A write whose end action isn't Loop opens no looping reader":
    /// the write's instance with the end action its group left in force, so a `channel N end` later in the same group
    /// reaches the reader as it opens. The group has run when its effects apply; an instance the group replaced, or
    /// cleared, keeps its own.
    private func settledEnd(of content: ContentInstance, channel: Int) -> ContentInstance {
        guard case .media(var written) = content, let settled = model.state.channels[channel]?.content.media,
              settled.ref == written.ref, settled.inMs == written.inMs, settled.outMs == written.outMs,
              settled.startedAtFrame == written.startedAtFrame else { return content }
        written.endBehavior = settled.endBehavior
        return .media(written)
    }

    /// Spec 4 §6 — open the content's source: media through the factory
    /// (adopting a prefetched one), with its poster; missing media keeps its
    /// instance and renders nothing (Spec 3 §4).
    private func makeRuntime(for content: ContentInstance, channel: Int, frame: Int64) -> ContentRuntime {
        switch content {
        case .empty:
            return .empty
        case .text(let t):
            return .text(t.fields)
        case .slide(let s):
            return .slide(s.ref)
        case .input(let i):
            return .input(i.input)
        case .media(let m):
            let resolved = MediaResolver.resolve(m.ref, library: library, machine: machine)
            let entry = resolved?.entry
            // Spec 8 §9 — "video, stills and audio open at the resolved location, not under the media root alone".
            let url = resolved?.location.flatMap { media.url(for: $0) }
            let inMs = Double(m.inMs ?? 0)
            let duration = entry?.durationMs.map(Double.init) ?? .infinity
            let outMs = m.outMs.map(Double.init) ?? duration
            // Spec 9 §4 as corrected 2026-12-08 (G-170) — a restore's media picks up at its kept playhead, "as a seek
            // puts them there (Spec 4 §6)": "A position past the end is held a millisecond short of the out-point".
            // Stopped media shows its poster, and a still has no playhead.
            let start: Double? = restoreStarts[channel].flatMap { kept in
                guard m.transport != .stopped, entry?.kind != .image else { return nil }
                let offset = outMs.isFinite ? min(max(0, Double(kept)), max(0, outMs - inMs - 1)) : max(0, Double(kept))
                return inMs + offset
            }
            // Spec 8 §9 — the poster is looked up, never waited for: one not yet loaded is asked for now.
            let posterKey = PosterKey.of(resolved)
            var runtime = MediaRuntime(
                ref: m.ref, handle: InstanceHandle(rawValue: -1), source: nil,
                poster: posterKey.map(posters.poster) ?? .none, entry: entry,
                layout: .nv12, size: PixelSize(width: entry?.width ?? 0, height: entry?.height ?? 0), matrix: .bt709, range: .limited,
                // Spec 9 §4 — a restored instance's "transport is as it was": one that was paused or stopped doesn't play.
                inMs: inMs, outMs: outMs, clock: MediaClock(anchorFrame: frame, anchorMs: start ?? inMs, playing: m.transport == .playing),
                ready: false, missing: m.missing || url == nil, clearIssued: false,
                transport: m.transport, endBehavior: m.endBehavior, posterKey: posterKey)
            // Spec 4 §6 as corrected 2026-11-30, Seeking — "where the source's first pass starts, its media clock
            // anchored there at its first frame".
            runtime.startMs = start
            guard !runtime.missing, let entry, let url else { return .media(runtime) }
            // Spec 8 §6 (plan) — "A write of a parked item lands, but its file opens only when the park ends."
            if mediaPark?.ids.contains(entry.id) == true {
                runtime.parkedOpen = true
                return .media(runtime)
            }
            guard let handle = allocateHandle() else {
                log.error("no free instance slot for \(m.ref) on channel \(channel)")
                runtime.missing = true
                return .media(runtime)
            }
            let request = SourceRequest(url: url, entry: entry, inMs: inMs,
                                        outMs: outMs.isFinite ? outMs : nil, loop: m.endBehavior == .loop, handle: handle, startMs: start)
            // A prefetched reader starts at the in-point: one opened at a kept playhead is the restore's own.
            let source = (start == nil ? sourceFactory.adoptPrefetched(request) : nil) ?? sourceFactory.open(request)
            // A reader prefetched under another end action takes this write's (Spec 4 §6, Loops).
            source.setLoop(request.loop)
            sources.install(source, at: handle)
            runtime.handle = handle
            runtime.source = source
            runtime.layout = source.layout
            runtime.size = source.size
            runtime.matrix = (runtime.size.width <= 720 && runtime.size.height <= 576) ? .bt601 : .bt709
            runtime.range = source.layout.isYCbCr ? .limited : .full
            runtime.ready = source.isReady
            runtime.syncOffsetMs = m.syncOffsetMs ?? 0
            runtime.gainOverride = m.gainOverride
            if let start {
                // Its sound from the same playhead, "ramped in as a moved sound is" (Spec 4 §6, Seeking).
                attachAudio(to: &runtime, channel: channel, atMs: start)
            } else {
                attachAudio(to: &runtime, channel: channel, instance: m, url: url)
            }
            return .media(runtime)
        }
    }

    /// Spec 8 §6 (plan) — a park ended: each write that landed meanwhile
    /// opens its file now, from the in-point, or shows missing if its item
    /// was deleted.
    func openParked(frame: Int64) {
        for channel in model.channels.keys.sorted() {
            guard var rt = model.channels[channel], case .media(let m) = rt.live, m.parkedOpen,
                  let content = model.state.channels[channel]?.content, content.media?.ref == m.ref else { continue }
            var runtime = makeRuntime(for: content, channel: channel, frame: frame)
            if case .media(var fresh) = runtime, fresh.poster.isNone { fresh.poster = m.poster; runtime = .media(fresh) }
            rt.live = runtime
            model.channels[channel] = rt
        }
    }

    /// Spec 8 §9 — "video, stills and audio open at the resolved location,
    /// not under the media root alone": the file a media ref resolves to, or
    /// nil when it has no location or its folder isn't known.
    func mediaURL(for ref: String) -> URL? {
        MediaResolver.resolve(ref, library: library, machine: machine)?.location.flatMap { media.url(for: $0) }
    }

    /// Spec 4 §11 — "Each channel's content may carry sound; the engine
    /// decodes it, applies the channel's gain and audio transition, and routes
    /// it to the numbered audio outputs the channel names." One ring per
    /// device those outputs reach; a channel naming no output on this machine
    /// gets no decoder.
    private func attachAudio(to runtime: inout MediaRuntime, channel: Int, instance: MediaInstance, url: URL) {
        guard let audio, let entry = runtime.entry, entry.hasAudio, entry.kind != .image else { return }
        let outputs = library.channel(channel)?.audioOutputs ?? []
        let rings = audio.ringCount(forOutputs: outputs)
        guard rings > 0 else { return }
        let decoder = AudioFileDecoder(url: url, inMs: runtime.inMs,
                                       outMs: runtime.outMs.isFinite ? runtime.outMs : nil, loop: instance.endBehavior == .loop, channels: 2,
                                       ringCount: rings, log: log)
        decoder.start()
        let gain = (model.channels[channel]?.gainDb ?? model.state.channels[channel]?.attributes.gain.value ?? 0) + (instance.gainOverride ?? 0)
        guard let attachment = audio.attach(handle: runtime.handle, rings: decoder.rings, outputs: outputs, inMs: runtime.inMs,
                                            syncOffsetMs: instance.syncOffsetMs ?? 0, gainDb: gain, playing: instance.transport == .playing,
                                            channel: channel) else {
            decoder.stop()
            return
        }
        runtime.audio = attachment
        runtime.audioDecoder = decoder
    }

    /// Spec 5 §2 as corrected 2026-11-28 — a playing sound moved to its
    /// audio outputs as an edit left them: released from the graphs it was
    /// on, and attached again from where it is, its media time going on from
    /// the same moment, with a short ramp in so the move doesn't click.
    func resumeAudio(_ runtime: inout MediaRuntime, channel: Int, frame: Int64) {
        guard let audio, !runtime.soundFailed, let url = mediaURL(for: runtime.ref) else { return }
        let raw = runtime.audio.map { audioMediaTime($0, at: frame) } ?? mediaTime(runtime, at: frame)
        let position = mediaTime(runtime, at: frame)
        releaseAudio(of: &runtime)
        let outputs = library.channel(channel)?.audioOutputs ?? []
        let rings = audio.ringCount(forOutputs: outputs)
        guard rings > 0 else { return }
        let decoder = AudioFileDecoder(url: url, inMs: runtime.inMs, outMs: runtime.outMs.isFinite ? runtime.outMs : nil,
                                       loop: runtime.endBehavior == .loop, channels: 2, ringCount: rings, log: log, startMs: position)
        decoder.start()
        let gain = (model.channels[channel]?.gainDb ?? model.state.channels[channel]?.attributes.gain.value ?? 0) + (runtime.gainOverride ?? 0)
        guard let attachment = audio.attach(handle: runtime.handle, rings: decoder.rings, outputs: outputs, inMs: raw,
                                            syncOffsetMs: 0, gainDb: gain, playing: runtime.transport == .playing, channel: channel) else {
            decoder.stop()
            return
        }
        audio.startTransition(outgoing: nil, incoming: attachment, type: .crossfade, ms: ControlLoop.audioMoveRampMs, offsetMs: 0, easing: .linear)
        runtime.audio = attachment
        runtime.audioDecoder = decoder
    }

    /// The ramp a moved sound comes in with, in milliseconds: Spec 4 §11's mute ramp.
    static let audioMoveRampMs = 20

    /// Spec 4 §6 as corrected 2026-11-30, Seeking — the instance's sound attached again at a position (media time),
    /// "ramped in as a moved sound is (Spec 5 §2)": a decoder started there, a loop returning to the in-point.
    func attachAudio(to runtime: inout MediaRuntime, channel: Int, atMs position: Double) {
        releaseAudio(of: &runtime)
        // Spec 4 §12 as corrected 2026-11-30 — a sound that couldn't be read stays off for the write: "log once per write".
        guard let audio, !runtime.soundFailed, let entry = runtime.entry, entry.hasAudio, entry.kind != .image,
              let url = mediaURL(for: runtime.ref) else { return }
        let outputs = library.channel(channel)?.audioOutputs ?? []
        let rings = audio.ringCount(forOutputs: outputs)
        guard rings > 0 else { return }
        let decoder = AudioFileDecoder(url: url, inMs: runtime.inMs, outMs: runtime.outMs.isFinite ? runtime.outMs : nil,
                                       loop: runtime.endBehavior == .loop, channels: 2, ringCount: rings, log: log, startMs: position)
        decoder.start()
        let gain = (model.channels[channel]?.gainDb ?? model.state.channels[channel]?.attributes.gain.value ?? 0) + (runtime.gainOverride ?? 0)
        guard let attachment = audio.attach(handle: runtime.handle, rings: decoder.rings, outputs: outputs, inMs: position,
                                            syncOffsetMs: runtime.syncOffsetMs, gainDb: gain, playing: runtime.transport == .playing,
                                            channel: channel) else {
            decoder.stop()
            return
        }
        audio.startTransition(outgoing: nil, incoming: attachment, type: .crossfade, ms: ControlLoop.audioMoveRampMs, offsetMs: 0, easing: .linear)
        runtime.audio = attachment
        runtime.audioDecoder = decoder
    }

    /// Spec 4 §12 as corrected 2026-11-30 — "A file's sound can't be read | The audio reader refuses it | The picture
    /// plays on, silent, on the tick's media clock (§11); the channel reports `soundFailed` and the `errors` badge
    /// lists it (Spec 10 §3); log once per write". The tick's clock takes over at the time the picture was read at, so
    /// the picture goes on without a jump; with no sound a sync offset has nothing to align.
    func soundCantBeRead(_ m: inout MediaRuntime, channel: Int, frame: Int64) {
        let position = max(m.inMs, rawMediaTime(m, at: frame))
        releaseAudio(of: &m)
        if m.ready { m.clock = MediaClock(anchorFrame: frame, anchorMs: position, playing: m.transport == .playing) }
        m.soundFailed = true
        let name = m.entry.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? m.ref
        log.error("channel \(channel): the sound of \(name) can't be read, so it plays silent")
    }

    func releaseAudio(of runtime: inout MediaRuntime) {
        forgetFrameLock(of: runtime.audio)
        if let attachment = runtime.audio { audio?.detach(attachment) }
        runtime.audioDecoder?.stop()
        for ring in runtime.audioDecoder?.rings ?? [] { ring.flush() }
        runtime.audio = nil
        runtime.audioDecoder = nil
    }

    func release(_ content: ContentRuntime, frame: Int64) {
        guard case .media(var m) = content else { return }
        releaseAudio(of: &m)
        // Spec 4 §6 as corrected 2026-11-30 — "a write or a clear meanwhile drops it".
        dropPendingSeek(of: &m, frame: frame)
        guard let source = m.source else { return }
        source.release()
        pendingSourceRemovals.append((m.handle, frame))
    }

    /// Spec 4 §11 as corrected 2026-11-27 — "However its picture goes (at the end of a picture transition, at once for
    /// a cut, or snapshotted when interrupted), an outgoing item's sound plays until its part of the audio transition
    /// ends: its video decoder is released with its picture, and its sound when the fade ends." Content without sound,
    /// or whose fade has ended, is released whole.
    func releasePicture(_ content: ContentRuntime, frame: Int64, soundUntil: Int64?, in rt: inout ChannelRuntime) {
        guard case .media(var m) = content, m.audio != nil, let until = soundUntil, until > frame else {
            return release(content, frame: frame)
        }
        if let source = m.source {
            source.release()
            pendingSourceRemovals.append((m.handle, frame))
            m.source = nil
        }
        dropPendingSeek(of: &m, frame: frame)
        rt.soundTails.append(SoundTail(media: m, until: until))
    }

    // MARK: - Media time (Spec 4 §2, §6)

    /// Spec 4 §2 — "Instances without audio run a media clock derived from the
    /// tick"; Spec 4 §6 — loops wrap, `hold` keeps the last frame, `stop`
    /// shows the poster.
    /// The position, which wraps for a loop (Spec 4 §6 as corrected 2026-11-30); `sourceTime` is what the queue is read
    /// at. While a seek waits, the position is the one sought: "The `channels` topic reports the position sought from
    /// the tick the seek lands."
    func mediaTime(_ m: MediaRuntime, at frame: Int64) -> Double {
        if let pending = m.pendingSeek { return pending.targetMs }
        guard m.transport != .stopped, !m.isStill else { return m.inMs }
        // Before its first frame, where its first pass starts: the in-point, or a restore's kept playhead (Spec 9 §4).
        guard m.ready else { return m.startMs ?? m.inMs }
        let raw = rawMediaTime(m, at: frame)
        guard m.outMs.isFinite else { return raw }
        if m.loops {
            let length = m.outMs - m.inMs
            guard length > 0 else { return m.inMs }
            return m.inMs + (raw - m.inMs).truncatingRemainder(dividingBy: length)
        }
        // Spec 4 §6 as corrected 2026-12-08, Loops — a loop that became Hold or Clear plays out the pass it was in.
        return min(raw - m.passOffsetMs, m.outMs)
    }

    func binding(for content: ContentRuntime, at frame: Int64) -> SourceBinding? {
        guard case .media(let m) = content, !m.missing else { return nil }
        // Spec 4 §6 as corrected 2026-11-30, Seeking — "the channel keeps what it showed, the instance held at its
        // media time or a stopped one's poster, until the new reader's first frame".
        let holdsPoster = m.pendingSeek?.holdsPoster ?? false
        if m.transport == .stopped || !m.ready || holdsPoster {
            guard !m.poster.isNone else { return nil }
            let size = m.size.pixelCount > 0 ? m.size : PixelSize(.hd)
            return SourceBinding(source: .texture(m.poster), layout: .bgra8sRGB, matrix: .bt709, range: .full, size: size)
        }
        let time = m.pendingSeek?.heldMs ?? sourceTime(m, at: frame)
        return SourceBinding(source: .instance(m.handle, mediaTimeMs: time), layout: m.layout,
                             matrix: m.matrix, range: m.range, size: m.size)
    }

    // MARK: - The plan (Spec 4 §4)

    private struct BuildScratch {
        var channelPasses: [Int: ChannelPass?] = [:]
        /// The channels a stack that is not aux-only asked a pass for (Spec 4 §4 step 5).
        var liveChannels: Set<Int> = []
        /// Spec 3 §7 — the states after the next 1, 2, … cues, each folded from
        /// the one before; nil from the first step past the end.
        var lookahead: [ShowState?] = []
        var jobs: [TextJob] = []
        var dueStackSizes: [Int: [PixelSize]] = [:]
    }

    /// Spec 4 §2 — "Render only what is due"; Spec 4 §4 — the plan; Spec 4
    /// §10 — previews "at most 30 times a second". Area 5 reading, approved on
    /// 2026-11-03: the preview is a consumer at the preview rate, so a stack
    /// no output feeds renders on preview ticks as aux-only work, with the
    /// channels only it samples, all of it skipped first under pressure
    /// (Spec 4 §4 step 5).
    private func buildPlan(_ frame: Int64) -> FramePlan {
        textLateThisBuild = 0
        boxTransitionsStarted = [:]
        var scratch = BuildScratch()
        // Due outputs and the stacks they consume, including the old stack of a running switch.
        var dueStacks: Set<Int> = []
        var assignedStacks: Set<Int> = []
        for output in runningOutputs {
            let live = model.state.outputs[output.number] ?? output.defaultStack
            assignedStacks.insert(live)
            var switching: Int?
            if let run = model.outputs[output.number]?.switchRun, !run.isComplete(at: frame) {
                switching = run.oldStack
                assignedStacks.insert(run.oldStack)
            }
            guard pacing.isStackDue(output: output.number, tick: frame) else { continue }
            dueStacks.insert(live)
            if let switching { dueStacks.insert(switching) }
        }
        let previewEvery = max(1, Int64((pacing.masterRate.perSecond / 30).rounded()))
        let previewTick = frame % previewEvery == 0
        var auxOnlyStacks: Set<Int> = []
        if previewTick {
            for stack in machine.stacks where !assignedStacks.contains(stack.number) { auxOnlyStacks.insert(stack.number) }
        }
        let rendering = dueStacks.union(auxOnlyStacks)
        // Which stacks sample each channel, for mip generation below half scale: the slots whose
        // layout has a pixel box at offset 0, the only box that samples the channel texture (Spec 6 §3).
        for stack in machine.stacks where rendering.contains(stack.number) {
            let size = geometry.stackSize(stack.number)
            for slot in stack.effectiveSlots(library: library) {
                let layout = SlotResolver.layout(for: slot, stack: stack, library: library)
                guard layout?.boxes.contains(where: { $0.offset == 0 && !$0.binding.isText }) == true else { continue }
                scratch.dueStackSizes[slot.channel, default: []].append(size)
            }
        }

        // Spec 6 §5 — "[Time], [Date], [Timer N] and [Service In] read the same in every state": read once per
        // build, with [Service In] from the live playlist; the thumbnail job reads what this build publishes.
        let livePlaylist = model.state.livePlaylist(library: library, machine: machine, kept: kept)
        let timers = timerReadings(at: frame)
        let readings = variables.readings(livePlaylist: livePlaylist, timers: timers)
        let resolving = Resolving(roots: VariableRoots(library: library, machine: machine, kept: kept), clock: readings.clock,
                                  second: readings.second)
        variables.publish(livePlaylist: livePlaylist, timers: timers)

        var plan = FramePlan(frame: frame)
        for stack in machine.stacks where rendering.contains(stack.number) {
            plan.stackPasses.append(stackPass(stack, frame: frame, auxOnly: auxOnlyStacks.contains(stack.number), resolving: resolving,
                                              scratch: &scratch))
        }
        // Spec 10 §2, choice U-3 — the channel pictures, while a client holds the Mach channel, on preview ticks:
        // "a channel with pixel content that no stack pass has sampled since the last one runs its channel pass as aux
        // work"; "A channel whose media is missing gets a black picture"; "Text gets no picture".
        var pictures: [AuxPass] = []
        if previewTick, picturesWanted.load(ordering: .relaxed) {
            for channel in library.channels.map(\.number).sorted() {
                guard let targets = pictureSurfaces[channel], targets.count == FrameRing.depth, let texture = channelTextures[channel] else { continue }
                // Spec 10 §18 — "text and audio alone get none": sound with no picture has nothing to show, missing or not.
                if let kind = model.channels[channel]?.live.media?.entry?.kind, kind == .audio || kind == .audioSet { continue }
                let missing = model.state.channels[channel]?.content.media?.missing == true
                var drawn = false
                if !missing {
                    if let asked = scratch.channelPasses[channel] {
                        drawn = asked != nil                       // a stack samples it on this tick
                    } else if let sampled = lastSampled[channel], frame - sampled < previewEvery {
                        // A stack sampled it since the last preview tick: its texture is current, if it has a picture at all.
                        drawn = makeChannelPass(channel, frame: frame, dueStackSizes: []) != nil
                    } else {
                        drawn = channelPass(channel, frame: frame, auxOnly: true, scratch: &scratch) != nil
                    }
                }
                guard missing || drawn else { continue }
                let slot = ((pictureSlots[channel] ?? -1) + 1) % FrameRing.depth
                pictureSlots[channel] = slot
                pictures.append(AuxPass(kind: .picture, stack: 0, source: texture, target: targets[slot], slot: slot, channel: channel, clear: missing))
            }
        }
        for (channel, pass) in scratch.channelPasses where pass != nil { lastSampled[channel] = frame }
        plan.channelPasses = scratch.channelPasses.keys.sorted().compactMap { channel in
            guard var pass = scratch.channelPasses[channel] ?? nil else { return nil }
            pass.auxOnly = !scratch.liveChannels.contains(channel)
            return pass
        }
        plan.textJobs = scratch.jobs
        for output in runningOutputs where pacing.isSinkDue(output: output.number, tick: frame) {
            if let pass = sinkPass(output, frame: frame) { plan.sinkPasses.append(pass) }
        }
        // Spec 4 §10 — previews "at most 30 times a second": this tick's stack texture into the stack's preview texture.
        // Spec 10 §2 — "the engine writes the next frame into the oldest of the three, so the app reads only finished
        // frames": each planned preview takes the surface after the last one's.
        if previewTick {
            for stack in machine.stacks where rendering.contains(stack.number) {
                guard let targets = previewSurfaces[stack.number], targets.count == FrameRing.depth, let ring = stackRings[stack.number] else { continue }
                let slot = ((previewSlots[stack.number] ?? -1) + 1) % FrameRing.depth
                previewSlots[stack.number] = slot
                previewsPlanned[stack.number, default: 0] += 1
                plan.auxPasses.append(AuxPass(kind: .preview, stack: stack.number, source: ring[Int(frame % Int64(FrameRing.depth))],
                                              target: targets[slot], slot: slot))
            }
        }
        plan.auxPasses += pictures
        return plan
    }

    /// Spec 4 §7 — the channel pass, once per channel per tick, or nil when the
    /// channel has nothing to draw (text, empty, missing media). A stack that
    /// is not aux-only asking for it makes it live work.
    private func channelPass(_ channel: Int, frame: Int64, auxOnly: Bool, scratch: inout BuildScratch) -> ChannelPass? {
        if !auxOnly { scratch.liveChannels.insert(channel) }
        if let cached = scratch.channelPasses[channel] { return cached }
        let pass = makeChannelPass(channel, frame: frame, dueStackSizes: scratch.dueStackSizes[channel] ?? [])
        scratch.channelPasses[channel] = pass
        return pass
    }

    private func makeChannelPass(_ channel: Int, frame: Int64, dueStackSizes: [PixelSize]) -> ChannelPass? {
        guard let rt = model.channels[channel], let target = channelTextures[channel] else { return nil }
        let size = geometry.channelSize(channel)
        var incoming = binding(for: rt.live, at: frame)
        var outgoing: SourceBinding?
        switch rt.outgoing {
        case .content(let c)?:
            outgoing = binding(for: c, at: frame)
        case .nothing?:
            // "the outgoing is transparent": the shader's own empty outgoing.
            outgoing = SourceBinding(source: .none, layout: .linearRGBA16, matrix: .bt709, range: .full, size: size)
        case .snapshot?:
            if let held = heldSnapshots[channel] {
                // The channel changed size while this transition ran: its frozen picture is in the texture it was taken in.
                outgoing = SourceBinding(source: .texture(held.texture), layout: .finished, matrix: .bt709, range: .full, size: held.size)
            } else if let snapshot = channelSnapshots[channel] {
                outgoing = SourceBinding(source: .texture(snapshot), layout: .finished, matrix: .bt709, range: .full, size: size)
            }
        case nil:
            break
        }
        let transition = rt.transition?.state(at: frame)
        if transition == nil {
            // Not running. A transition waiting on a cold write's first frame holds the previous picture, never the new
            // item's poster (Spec 4 §6 as corrected 2026-11-24); otherwise the previous picture holds only while there
            // is nothing new.
            let waiting = rt.transition.map { $0.isWaiting(at: frame) } ?? false
            if let held = outgoing, waiting || incoming == nil { incoming = held }
            outgoing = nil
        } else if transition?.type == .cut {
            outgoing = nil
        }
        guard incoming != nil || outgoing != nil else { return nil }
        let mips = dueStackSizes.contains { $0.height * 2 < size.height }
        return ChannelPass(channel: channel, target: target, size: size,
                           incoming: incoming ?? SourceBinding(source: .none, layout: .linearRGBA16, matrix: .bt709, range: .full, size: size),
                           outgoing: outgoing, transition: transition, grade: rt.grade.current(at: frame),
                           generateMips: mips, snapshotOutgoing: rt.snapshotPending)
    }

    /// Spec 4 §7 — "The source is drawn into the channel's render size
    /// preserving its aspect ratio, letterboxed with transparent pixels": the
    /// part of the channel texture the content occupies, normalized.
    static func contentRect(source: PixelSize, channel: PixelSize) -> UVRect {
        guard source.width > 0, source.height > 0, channel.width > 0, channel.height > 0 else { return .full }
        let scale = min(Double(channel.width) / Double(source.width), Double(channel.height) / Double(source.height))
        let w = Double(source.width) * scale / Double(channel.width)
        let h = Double(source.height) * scale / Double(channel.height)
        return UVRect(u: Float((1 - w) / 2), v: Float((1 - h) / 2), width: Float(w), height: Float(h))
    }

    /// Spec 4 §9 — "A quad placing the channel texture in the box frame by fit
    /// mode: `fit` letterboxes, `fill` crops to cover, `stretch` ignores aspect,
    /// `crop` centers at 1:1". The modes act on the content inside the texture
    /// (Area 4 reading), so a 4:3 clip with `fill` really fills.
    static func fitQuad(texture: TextureHandle, content: UVRect, contentPixels: PixelSize, into frame: PixelRect, fit: PixelFit,
                        mips: Bool = false) -> PixelQuad {
        let aspect = contentPixels.height > 0 ? Float(contentPixels.width) / Float(contentPixels.height) : 1
        let frameAspect = frame.height > 0 ? frame.width / frame.height : 1
        switch fit {
        case .stretch:
            return PixelQuad(texture: texture, frame: frame, uv: content, mips: mips)
        case .fit:
            var w = frame.width
            var h = frame.height
            if aspect > frameAspect { h = frame.width / aspect } else { w = frame.height * aspect }
            let rect = PixelRect(x: frame.x + (frame.width - w) / 2, y: frame.y + (frame.height - h) / 2, width: w, height: h)
            return PixelQuad(texture: texture, frame: rect, uv: content, mips: mips)
        case .fill:
            var uv = content
            if aspect > frameAspect {
                let keep = frameAspect / aspect
                uv = UVRect(u: content.u + content.width * (1 - keep) / 2, v: content.v, width: content.width * keep, height: content.height)
            } else {
                let keep = aspect / frameAspect
                uv = UVRect(u: content.u, v: content.v + content.height * (1 - keep) / 2, width: content.width, height: content.height * keep)
            }
            return PixelQuad(texture: texture, frame: frame, uv: uv, mips: mips)
        case .crop:
            let cw = Float(contentPixels.width)
            let ch = Float(contentPixels.height)
            let w = min(cw, frame.width)
            let h = min(ch, frame.height)
            let rect = PixelRect(x: frame.x + (frame.width - w) / 2, y: frame.y + (frame.height - h) / 2, width: w, height: h)
            let uv = UVRect(u: content.u + content.width * (cw - w) / (2 * max(1, cw)), v: content.v + content.height * (ch - h) / (2 * max(1, ch)),
                            width: content.width * w / max(1, cw), height: content.height * h / max(1, ch))
            return PixelQuad(texture: texture, frame: rect, uv: uv, mips: mips)
        }
    }

    /// Spec 3 §7 — "Lookahead for offset boxes. Start from the live ShowState
    /// and fold the next K cues from the pointer": the state a box at +K
    /// draws, nil past the end of the playlist. Folded once per build, each
    /// step from the one before, only as far as a due box asks (+3, and +4 for
    /// the text one cue beyond, Spec 6 §3).
    private func lookaheadState(_ steps: Int, frame: Int64, scratch: inout BuildScratch) -> ShowState? {
        guard steps > 0 else { return model.state }
        if steps <= scratch.lookahead.count { return scratch.lookahead[steps - 1] }
        let context = projectionContext(frame: frame, source: CommandSource(kind: .engine))
        while scratch.lookahead.count < steps {
            let previous: ShowState? = scratch.lookahead.isEmpty ? model.state : scratch.lookahead[scratch.lookahead.count - 1]
            scratch.lookahead.append(previous.flatMap { lookahead($0, steps: 1, context: context) })
        }
        return scratch.lookahead[steps - 1]
    }

    /// Spec 6 §5 — what one build resolves variables with: the roots a
    /// context value is read through, and the readings that "read the same in
    /// every state".
    struct Resolving {
        var roots: VariableRoots
        var clock: VariableClock
        /// The wall-clock second `clock` reads.
        var second: Int64
    }

    /// Spec 6 §6 — the timers as they read at `frame`.
    func timerReadings(at frame: Int64) -> [Int: TimerReading] {
        timers.readings(frame: frame, rate: pacing.masterRate)
    }

    /// Spec 6 §8 — "`/o/timer/N` ... It is sent once a second while the timer
    /// runs, and after every timer command that changes the timer"; "The
    /// `timers` topic sends one event per timer on the same cadence". After a
    /// command, with its line's `seq`; while it runs, when the whole second
    /// its value is in changes, on the timer's own second (Adam's answer to
    /// the plan, 2026-11-11), past zero too, with the last line logged.
    private func updateTimerFeedback(frame: Int64) {
        lastTimerFeedback = []
        var sent: Set<Int> = []
        var seqs: [Int: Int] = [:]
        for change in changedTimers { seqs[change.timer] = change.seq }
        for timer in seqs.keys.sorted() {
            let reading = timers.reading(timer, frame: frame, rate: pacing.masterRate)
            lastTimerFeedback.append(TimerFeedback(timer: timer, reading: reading, seq: seqs[timer] ?? commandLog.lastSeq))
            timerSecondsSent[timer] = reading.second
            sent.insert(timer)
        }
        for timer in 1...max(1, timers.count) where timer <= timers.count && !sent.contains(timer) {
            let reading = timers.reading(timer, frame: frame, rate: pacing.masterRate)
            guard reading.state == .running, let second = reading.second, timerSecondsSent[timer] != second else { continue }
            timerSecondsSent[timer] = second
            lastTimerFeedback.append(TimerFeedback(timer: timer, reading: reading, seq: commandLog.lastSeq))
        }
    }

    /// Spec 2 §6 — "`/o/channel/N/remaining` `i:ms` Once a second while timed
    /// content plays": a channel whose media plays, ready, with an out point
    /// or a known duration, sends its time to the out point when the whole
    /// second it is in changes, and at once when the clip starts again; a
    /// loop, the time left in the pass it is in (Adam's answer to the plan,
    /// 2026-11-11). Paused, stopped, held at its end or untimed content sends
    /// nothing more. The time left by channel, for `/o/query`.
    private func updateRemaining(frame: Int64) -> [Int: Int] {
        lastRemaining = []
        var remaining: [Int: Int] = [:]
        for channel in model.channels.keys.sorted() {
            guard let rt = model.channels[channel], case .media(let m) = rt.live, !m.missing, m.ready, m.transport == .playing,
                  !m.isStill, m.outMs.isFinite else { continue }
            let ms = max(0, Int((m.outMs - mediaTime(m, at: frame)).rounded()))
            remaining[channel] = ms
            let started = model.state.channels[channel]?.content.media?.startedAtFrame ?? 0
            let second = (ms + 999) / 1000
            if let last = remainingSent[channel], last.started == started, last.second == second { continue }
            remainingSent[channel] = (started, second)
            lastRemaining.append(OSCFeedback.channelRemaining(channel, ms: ms))
        }
        remainingSent = remainingSent.filter { remaining[$0.key] != nil }
        return remaining
    }

    /// Spec 10 §3, the `channels` topic — "for timed media its duration,
    /// position, loop and end behavior"; "Timed media's duration and
    /// position count within its in and out points". By channel, for media
    /// that has a length: not a still, and with an out point or a known
    /// duration. Paused or held media reads where it stands. Control side.
    func mediaTimings(at frame: Int64) -> [Int: MediaTiming] {
        var timings: [Int: MediaTiming] = [:]
        for (channel, runtime) in model.channels {
            guard case .media(let m) = runtime.live, !m.missing, !m.isStill, m.outMs.isFinite else { continue }
            let duration = max(0, Int((m.outMs - m.inMs).rounded()))
            let position = self.position(m, at: frame)
            // Spec 10 §3 as corrected 2026-12-08 — where its clear starts, or would start, past the in-point.
            let endStart = model.state.channels[channel]?.content.media.flatMap { instance in
                instance.ref == m.ref ? EndClear.wouldBe(instance, channel: channel, in: model.state, library: library, machine: machine) : nil
            }.map { Int(($0.startMs(inMs: m.inMs, outMs: m.outMs) - m.inMs).rounded()) }
            timings[channel] = MediaTiming(durationMs: duration, positionMs: position, playing: m.ready && m.transport == .playing,
                                           soundFailed: m.soundFailed, endStartMs: endStart)
        }
        return timings
    }

    /// Spec 10 §3 — "Timed media's duration and position count within its in
    /// and out points": where timed media stands, in whole milliseconds past
    /// its in-point.
    private func position(_ m: MediaRuntime, at frame: Int64) -> Int {
        let duration = max(0, Int((m.outMs - m.inMs).rounded()))
        return min(duration, max(0, Int((mediaTime(m, at: frame) - m.inMs).rounded())))
    }

    /// Spec 9 §4 as corrected 2026-12-08 (Area 28, G-170) — "`playheads`
    /// gives, by channel, where its timed media stood when the file was
    /// written, in milliseconds within its in and out points as the
    /// `channels` topic counts them (Spec 10 §3), whether playing, paused or
    /// held at its end. A still has none." The channels `mediaTimings` gives a
    /// position, with the same position. Control side.
    func playheads(at frame: Int64) -> [Int: Int] {
        var out: [Int: Int] = [:]
        for (channel, runtime) in model.channels {
            guard case .media(let m) = runtime.live, !m.missing, !m.isStill, m.outMs.isFinite else { continue }
            out[channel] = position(m, at: frame)
        }
        return out
    }

    /// Spec 6 §5 — a text box's variables resolved in the state being drawn,
    /// each format outside the set logged once per box.
    private func resolveText(_ template: SlotResolver.BoxTemplate, key: BoxKey, state: ShowState, resolving: Resolving) -> ResolvedText {
        let resolved = variables.resolve(template.raw, state: state, scope: template.scope, roots: resolving.roots, clock: resolving.clock)
        if !resolved.issues.isEmpty { variables.log(resolved.issues, box: key, to: log) }
        return resolved
    }

    /// Spec 4 §9 — one stack pass: "compositing its slots bottom to top". The
    /// slots resolve through `SlotResolver`, shared with the thumbnail job;
    /// the box transitions, the variable gate and the lookahead are the live
    /// plan's own.
    private func stackPass(_ stack: Stack, frame: Int64, auxOnly: Bool, resolving: Resolving, scratch: inout BuildScratch) -> StackPass {
        let size = geometry.stackSize(stack.number)
        let target = stackRings[stack.number]?[Int(frame % Int64(FrameRing.depth))] ?? .none
        let inputs = SlotResolver.Inputs(library: library, machine: machine, kept: kept, stack: stack, size: size,
                                         muted: model.state.stacks[stack.number]?.muted ?? [], text: text)
        var boxes: [ResolvedBox] = []
        for slot in stack.effectiveSlots(library: library) {
            claimBoxRuns(slot: slot, inputs: inputs, frame: frame)
            // Spec 4 §8 — "Lookahead pre-rasterizes, for every due stack, the next cue's text and, for each
            // offset box, the text one cue beyond its offset".
            for offset in SlotResolver.offsets(of: inputs.layout(for: slot)) where Box.drawnOffsets.contains(offset) {
                if let after = lookaheadState(offset + 1, frame: frame, scratch: &scratch) {
                    prefetchText(inputs: inputs, slot: slot, offset: offset, state: after, resolving: resolving)
                    prefetchPosters(inputs: inputs, slot: slot, offset: offset, state: after)
                }
            }
            let results = SlotResolver.resolve(
                inputs, slot: slot,
                // Spec 6 §3 — "At 0 the box draws its slot's channel as it is now. At +K it draws the channel as
                // it will be once the next K cues have fired"; the resolver draws nothing outside 0 to +3.
                state: { offset in lookaheadState(offset, frame: frame, scratch: &scratch) },
                pixels: { slot, offset, content in pixelSource(for: slot, offset: offset, content: content, frame: frame, auxOnly: auxOnly, scratch: &scratch) },
                text: { key, box, template, shown in
                    // Spec 6 §5 — the values read the state being drawn: the live state, or the lookahead state
                    // of an offset box. Spec 6 §4 — tabular digits for a clock, a timer or a popup that names one.
                    let resolved = resolveText(template, key: key, state: shown, resolving: resolving)
                    return adopt(key, template: template.raw, resolved: resolved, box: box, frame: frame, second: resolving.second,
                                 frameRect: PixelRect(box.frame, in: size), size: size)
                },
                onTextMiss: { job in scratch.jobs.append(job) })
            for result in results {
                guard var box = result.resolved else {
                    // Spec 6 §5 — a box hidden by a value going empty swaps unless it asks to transition.
                    let allowed = result.hiddenByValue ? result.box.transitionOnVariableChange : result.transitionAllowed
                    endBox(result.key, frame: frame, box: result.box, allowed: allowed, slot: slot, inputs: inputs, into: &boxes)
                    continue
                }
                if result.textMissed {
                    // Spec 4 §9 — "When the box has been drawing this text and only its raster is missing, the box
                    // keeps drawing its previous lines until the new raster is ready and counts nothing late": after
                    // a look edit, a change of the stack's size, or a variable's new value. Its transition, if the
                    // change runs one, starts when the raster arrives, so what the run remembers stays as it is.
                    if let run = model.boxRuns[result.key], run.sameTextAsBefore, let previous = run.previousContent, !previous.isEmpty {
                        box.content = previous
                        box.transition = run.state(at: frame)
                        boxes.append(box)
                        continue
                    }
                    // "a missing cache entry draws nothing this tick and counts `textLate`".
                    textLateThisBuild += 1
                } else if box.binding.isText {
                    settleReplaced(result.key, box: result.box, frame: frame)
                }
                // Spec 6 §5 — "A box with `transitionOnVariableChange` runs its box transition between the old text
                // and the new; the rest swap": a value's change asks the box, new text transitions as any write.
                let valueChange = model.boxRuns[result.key]?.valueChange ?? false
                let allowed = box.binding.isText ? (valueChange ? result.box.transitionOnVariableChange : true) : result.transitionAllowed
                box.transition = boxTransition(result.key, content: box.content, text: box.text, box: result.box, offset: result.box.offset,
                                               allowed: allowed, frame: frame)
                boxes.append(box)
            }
        }
        return StackPass(stack: stack.number, target: target, size: size, base: stack.base, gammaBlend: stack.gammaBlend, boxes: boxes, auxOnly: auxOnly)
    }

    /// Spec 4 §9 — what a pixel box draws: at offset 0 the channel texture
    /// through its pass; for an offset box "a pixel box points at the pool
    /// item's poster frame texture" (Spec 6 §3, "An offset box shows a still").
    private func pixelSource(for slot: StackSlot, offset: Int, content: ContentInstance?, frame: Int64, auxOnly: Bool,
                             scratch: inout BuildScratch) -> SlotResolver.PixelSource? {
        if offset == 0 {
            guard let pass = channelPass(slot.channel, frame: frame, auxOnly: auxOnly, scratch: &scratch) else { return nil }
            let bound = pass.incoming.source == .none ? (pass.outgoing ?? pass.incoming) : pass.incoming
            return SlotResolver.PixelSource(texture: pass.target, content: ControlLoop.contentRect(source: bound.size, channel: pass.size),
                                            contentPixels: bound.size, mips: pass.generateMips)
        }
        guard let media = content?.media, !media.missing,
              let resolved = MediaResolver.resolve(media.ref, library: library, machine: machine),
              let key = PosterKey.of(resolved) else { return nil }
        let entry = resolved.entry
        // Spec 8 §9 — looked up, never waited for: a poster still loading draws from the next build.
        let poster = posters.poster(key)
        guard !poster.isNone else { return nil }
        return SlotResolver.PixelSource(texture: poster, content: .full, contentPixels: PixelSize(width: entry.width ?? 16, height: entry.height ?? 9))
    }

    /// Spec 4 §8 and Spec 8 §9 — the lookahead warms posters beside the text
    /// it pre-rasterizes: what the pixel boxes at `offset` will draw one cue
    /// later, the next cue's media for a box at 0, so a fire or an offset box
    /// rarely finds its poster still loading.
    private func prefetchPosters(inputs: SlotResolver.Inputs, slot: StackSlot, offset: Int, state: ShowState) {
        guard let layout = inputs.layout(for: slot), layout.boxes.contains(where: { $0.offset == offset && !$0.binding.isText }),
              let media = state.channels[slot.channel]?.content.media, !media.missing,
              let key = PosterKey.of(MediaResolver.resolve(media.ref, library: library, machine: machine)) else { return }
        _ = posters.poster(key)
    }

    /// Spec 6 §3 — "The engine rasterizes the text one cue beyond each offset
    /// box ahead of time ... so a `next` never waits on text": the text boxes
    /// at `offset` with the text they will draw one cue later, in `state`, its
    /// variables resolved there (Spec 6 §5). A static box without variables
    /// draws the same text in every state, already cached.
    private func prefetchText(inputs: SlotResolver.Inputs, slot: StackSlot, offset: Int, state: ShowState, resolving: Resolving) {
        guard let layout = inputs.layout(for: slot) else { return }
        for box in layout.boxes where box.offset == offset {
            let template: SlotResolver.BoxTemplate
            switch box.binding.kind {
            case .field(let name):
                guard let raw = SlotResolver.fieldValue(name, channel: slot.channel, state: state, inputs: inputs), !raw.isEmpty else { continue }
                template = SlotResolver.BoxTemplate(raw: raw, scope: .content(channel: slot.channel))
            case .static(let raw):
                guard VariableText.parse(raw).hasVariables else { continue }
                template = SlotResolver.BoxTemplate(raw: raw, scope: .pointer)
            case .pixels:
                continue
            }
            // The box logs its own formats outside the set when it draws (Spec 6 §5).
            let resolved = variables.resolve(template.raw, state: state, scope: template.scope, roots: resolving.roots, clock: resolving.clock)
            guard !resolved.text.isEmpty else { continue }
            let job = SlotResolver.textJob(resolved.text, box: box, frame: PixelRect(box.frame, in: inputs.size), outputHeight: inputs.size.height,
                                           tabular: resolved.tabular)
            if text.entry(for: job) == nil { text.request(job) }
        }
    }

    /// Spec 6 §5 — "When a box adopts a new value. A box whose text names
    /// variables is laid out again only when its resolved text changes (Spec 4
    /// §8). How soon depends on what changed:
    ///
    /// - A context value changed by a fire shows at once (choice T-5). A
    ///   change to the list's metadata, sections or notes by an edit already
    ///   shows from the next frame (Spec 5 §2).
    /// - A popup also shows at once, but at most ten times a second. A new
    ///   value is adopted on the first frame at least 100 ms after the box's
    ///   previous adoption, and the value adopted then is the newest (P10).
    /// - The clock, a timer or `[Service In]` alone changes the box at most
    ///   once per wall-clock second, the gate `main` has used since Area 5.
    /// - A box's first value, and a value going empty, show at once, as on
    ///   `main`."
    ///
    /// Every text box comes through here, at every offset: new text (a write,
    /// an edit of the box) shows at once and is not a value's change. A value
    /// going empty is any value turning empty, or the whole text. With the
    /// clock, a timer or `[Service In]`, a box takes their change at once
    /// unless it already took one in this wall-clock second, so a timer's box
    /// moves on the timer's own second (Adam's answer to the plan, 2026-11-11)
    /// and a box with `[Time]` beside it still moves at most once a second. A
    /// popup's pending change holds the clock's to its 100 ms too. Whatever
    /// adopts takes every value at its newest. The raster a value's change
    /// replaces goes, its textures freed once any box transition between the
    /// two has run; new text's stays in the cache, where a `previous` finds it.
    /// Spec 4 §9 — the replaced raster stays while the new value's is missing
    /// and the box draws the old lines; it goes when the new one has drawn.
    private func adopt(_ key: BoxKey, template: String, resolved: ResolvedText, box: Box, frame: Int64, second: Int64,
                       frameRect: PixelRect, size: PixelSize) -> SlotResolver.BoxText {
        var run = model.boxRuns[key] ?? BoxRun()
        defer { model.boxRuns[key] = run }
        // Spec 4 §9 — the text the box was drawing, or new text: only the first keeps its previous lines on a miss.
        run.sameTextAsBefore = run.adoptedText != nil && run.adoptedTemplate == template
        let now = SlotResolver.BoxText(text: resolved.text, tabular: resolved.tabular)
        func take(valueChange: Bool, clocked: Bool) -> SlotResolver.BoxText {
            // Spec 6 §4 — the flag goes with the text it was adopted with, so the raster drawn and the one released
            // are the ones the cache holds. Spec 4 §9 — the box may go on drawing the old value's lines until the
            // new raster is ready, so the old raster is released once the new one has drawn (`settleReplaced`).
            if valueChange, let old = run.adoptedText, !old.isEmpty, old != now.text || run.adoptedTabular != now.tabular {
                run.replaced.append(SlotResolver.textJob(old, box: box, frame: frameRect, outputHeight: size.height, tabular: run.adoptedTabular).key)
            }
            run.adoptedTemplate = template
            run.adoptedText = now.text
            run.adoptedTabular = now.tabular
            run.adoptedValues = resolved.values
            run.adoptedFrame = frame
            if clocked { run.clockedSecond = second }
            run.valueChange = valueChange
            return now
        }
        let hasClock = resolved.values.contains { $0.pacing == .clocked }
        // "A box's first value ... show[s] at once"; so does new text, which is no value's change.
        guard let adopted = run.adoptedText, run.adoptedTemplate == template else {
            return take(valueChange: false, clocked: hasClock)
        }
        let held = SlotResolver.BoxText(text: adopted, tabular: run.adoptedTabular)
        guard held != now else {
            run.adoptedValues = resolved.values
            return held
        }
        // What changed, value by value; a different list of values means a popup's text changed.
        var changed: Set<VariablePacing> = []
        var wentEmpty = now.text.isEmpty
        let old = run.adoptedValues
        let new = resolved.values
        for index in 0..<max(old.count, new.count) {
            guard index < old.count, index < new.count, old[index].written == new[index].written else {
                changed.insert(.popup)
                continue
            }
            guard old[index].value != new[index].value else { continue }
            changed.insert(new[index].pacing)
            if !old[index].value.isEmpty, new[index].value.isEmpty { wentEmpty = true }
        }
        if adopted.isEmpty || wentEmpty || changed.isEmpty || changed.contains(.context) {
            return take(valueChange: true, clocked: changed.contains(.clocked))
        }
        if changed.contains(.popup) {
            guard let last = run.adoptedFrame, frame - last < popupSpacingFrames else {
                return take(valueChange: true, clocked: changed.contains(.clocked))
            }
            return held
        }
        guard second != run.clockedSecond else { return held }
        return take(valueChange: true, clocked: true)
    }

    /// Spec 4 §9 — each box of a slot claims the run kept under its key: a run
    /// of another box (`BoxIdentity`) is dropped, so this box starts afresh,
    /// its first text showing at once with nothing to dissolve from and no
    /// previous lines to keep.
    private func claimBoxRuns(slot: StackSlot, inputs: SlotResolver.Inputs, frame: Int64) {
        let preset = inputs.preset(for: slot)
        let stack = inputs.stack.number
        let layout: LayoutKey = preset.layouts[.stack(stack)] != nil ? .stack(stack) : .any
        for (index, box) in (preset.layout(for: stack)?.boxes ?? []).enumerated() {
            let key = BoxKey(stack: stack, slot: slot.channel, box: index)
            let identity = BoxIdentity(preset: preset.uuid, layout: layout, bound: BoxIdentity.Bound(box.binding.kind), offset: box.offset)
            if let run = model.boxRuns[key] {
                guard run.identity != identity else { continue }
                releaseReplaced(run, afterTick: frame + Int64(PlanRing.depth))
            }
            var fresh = BoxRun()
            fresh.identity = identity
            model.boxRuns[key] = fresh
        }
    }

    /// Spec 4 §8 — "the result replaces the cache entry": a text box drew
    /// from the cache, so the rasters its value changes replaced go, their
    /// textures freed once any box transition between old and new has run.
    private func settleReplaced(_ key: BoxKey, box: Box, frame: Int64) {
        guard var run = model.boxRuns[key], !run.replaced.isEmpty else { return }
        let ms = boxTransitionMs(box, channel: key.slot)
        releaseReplaced(run, afterTick: frame + pacing.frames(forMs: ms) + Int64(PlanRing.depth))
        run.replaced = []
        model.boxRuns[key] = run
    }

    /// Spec 6 §5 — "at most ten times a second": the frames of the master tick
    /// that make at least 100 ms (six at 60 Hz and at 59.94).
    private var popupSpacingFrames: Int64 {
        let rate = pacing.masterRate
        let num = Int64(max(1, rate.num))
        let den = Int64(max(1, rate.den))
        return max(1, (100 * num + 1000 * den - 1) / (1000 * den))
    }

    /// Spec 4 §9 — box transitions; "Offset boxes ... cut rather than
    /// transition" (Spec 6 §3, "the box cuts rather than transitions").
    private func boxTransition(_ key: BoxKey, content: BoxContent, text: String?, box: Box, offset: Int, allowed: Bool,
                               frame: Int64) -> BoxTransitionState? {
        var run = model.boxRuns[key] ?? BoxRun()
        defer { model.boxRuns[key] = run }
        guard offset == 0 else {
            run.previousContent = content
            run.previousText = text
            run.outgoing = nil
            return nil
        }
        // Spec 4 §9 as corrected 2026-11-25 — "A box whose content appears from nothing mixes from transparent, so a
        // dissolve fades it in": a box that drew nothing since it was claimed, now drawing text.
        let appears = run.previousText == nil && run.wasEmpty && text != nil
        if (run.previousText != nil && run.previousText != text) || appears {
            startBoxRun(&run, from: run.previousContent ?? .lines([]), box: box, channel: key.slot, allowed: allowed, frame: frame)
        }
        if text != nil { run.wasEmpty = false }
        run.previousContent = content
        run.previousText = text
        return run.state(at: frame)
    }

    /// Spec 4 §9 as corrected 2026-11-25 — the transition a box draws a change with: "the write's `once` rider, else
    /// the channel's tracked transition, else the box's own transition when it sets one, else the channel's default".
    /// A pixel box's own is never read (Spec 1 §2: "a pixel box always takes the channel's").
    func boxTransitionSetting(_ box: Box, channel: Int) -> TransitionSetting {
        let attribute = model.state.channels[channel]?.attributes.transition
        if let attribute, attribute.origin != .default { return attribute.value }
        if box.binding.isText, let own = box.transition { return TransitionSetting(ref: own.ref, ms: own.ms) }
        if let attribute { return attribute.value }
        return TransitionSetting(ref: library.channels.first { $0.number == channel }?.defaults.transition ?? 1)
    }

    /// The chosen transition's length in ms: its own duration, else the transition object's.
    func boxTransitionMs(_ box: Box, channel: Int) -> Int {
        let setting = boxTransitionSetting(box, channel: channel)
        return setting.ms ?? library.transition(setting.ref)?.ms ?? 0
    }

    private func startBoxRun(_ run: inout BoxRun, from previous: BoxContent?, box: Box, channel: Int, allowed: Bool, frame: Int64) {
        let setting = boxTransitionSetting(box, channel: channel)
        let object = library.transition(setting.ref)
        let ms = setting.ms ?? object?.ms ?? 0
        let type = object?.type ?? .cut
        // A box mixes from what it drew, or from transparent when it drew nothing (Spec 4 §9 as corrected 2026-11-25).
        if allowed, type != .cut, ms > 0, let previous {
            run.type = type
            run.easing = object?.easing ?? .linear
            run.startFrame = frame
            run.durationFrames = pacing.frames(forMs: ms)
            run.outgoing = previous
            boxTransitionsStarted[channel] = max(boxTransitionsStarted[channel] ?? 0, ms)
        } else {
            run.outgoing = nil
            run.durationFrames = 0
        }
    }

    /// A box that no longer draws: if it drew before, its content transitions
    /// out, unless a value going empty hid it and the box has no
    /// `transitionOnVariableChange` (Spec 4 §8: "the rest swap"); `allowed`
    /// says which.
    private func endBox(_ key: BoxKey, frame: Int64, box: Box, allowed: Bool, slot: StackSlot, inputs: SlotResolver.Inputs,
                        into boxes: inout [ResolvedBox]) {
        guard var run = model.boxRuns[key] else { return }
        defer { model.boxRuns[key] = run }
        run.wasEmpty = true
        if !run.replaced.isEmpty {
            // The box draws no text now: the rasters its values replaced go once its way out has run.
            let ms = boxTransitionMs(box, channel: key.slot)
            releaseReplaced(run, afterTick: frame + pacing.frames(forMs: ms) + Int64(PlanRing.depth))
            run.replaced = []
        }
        if run.previousText != nil {
            startBoxRun(&run, from: run.previousContent, box: box, channel: key.slot, allowed: box.offset == 0 && allowed, frame: frame)
            run.previousContent = nil
            run.previousText = nil
        }
        if let state = run.state(at: frame) {
            let opacity = Float(slot.opacity) * (inputs.muted.contains(slot.channel) ? 0 : 1)
            boxes.append(ResolvedBox(channel: slot.channel, frame: PixelRect(box.frame, in: inputs.size), content: .lines([]), opacity: opacity,
                                     transition: state, grade: SlotResolver.boxGrade(box, library: library), offset: box.offset, binding: box.binding))
        }
    }

    /// Spec 4 §10 — the sink pass with its output transition: "the previous
    /// stack for a switch, black for blackout". An interlaced output's pass
    /// also names the previous tick's stack texture as the first field (and
    /// the old stack's texture of that tick during a switch), with this
    /// tick's mix for both fields (Area 5 reading, approved 2026-11-03). On
    /// the tick a stack's ring is made again (Spec 4 §5), the previous
    /// tick's picture is in the ring it had, and the first field reads that.
    private func sinkPass(_ output: Output, frame: Int64) -> SinkPass? {
        let live = model.state.outputs[output.number] ?? output.defaultStack
        guard let ring = stackRings[live], ring.count == FrameRing.depth else { return nil }
        let slot = Int(frame % Int64(FrameRing.depth))
        let previousSlot = Int((frame + Int64(FrameRing.depth) - 1) % Int64(FrameRing.depth))
        // The ring `stack` wrote on the tick before this one.
        func before(_ stack: Int, _ current: [TextureHandle]) -> [TextureHandle] {
            guard let retired = retiredRings[stack], retired.frame == frame, retired.ring.count == FrameRing.depth else { return current }
            return retired.ring
        }
        var second: SecondTexture = .none
        var firstFieldSecond: SecondTexture = .none
        var mix: Float = 0
        let ort = model.outputs[output.number] ?? OutputRuntime()
        if let run = ort.switchRun, !run.isComplete(at: frame), let oldRing = stackRings[run.oldStack], oldRing.count == FrameRing.depth {
            second = .stack(oldRing[slot])
            firstFieldSecond = .stack(before(run.oldStack, oldRing)[previousSlot])
            mix = run.oldMix(at: frame)
        }
        let black = ort.blackout.map { $0.mix(at: frame) } ?? ort.blackoutMix
        if black > 0 {
            second = .black
            firstFieldSecond = .black
            mix = black
        }
        let interlaced = pacing.isInterlaced(output: output.number)
        // Spec 4 §10 — the encode the output's sink wants; a sink an edit made since launch is the table's (Area 17).
        var encode = outputSinks?[output.number]?.encode ?? encodeKinds[output.number] ?? (output.kind == .sdi ? .v210 : .display10Bit)
        if interlaced, encode == .v210 { encode = .v210Interlaced }
        let firstField = interlaced && frame > 0 ? FieldSources(stack: before(live, ring)[previousSlot], second: firstFieldSecond) : nil
        // Spec 4 §15 — each field's tick for the capture check: the woven frame's first field is the previous tick's.
        // Only the v210 encode writes it; the process names only SDI outputs.
        let stamp = stampedOutputs.contains(output.number) ? SinkStamp(firstField: firstField == nil ? frame : frame - 1, secondField: frame) : nil
        return SinkPass(output: output.number, stack: ring[slot], second: second, mix: mix, encode: encode, destination: slot, firstField: firstField,
                        limited: output.colorRange == .limited, stamp: stamp)
    }
}
