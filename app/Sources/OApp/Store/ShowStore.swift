// OApp — Spec 10 §1 and §3, what the app shows: the engine's reports, kept in one place on the main thread.

import Foundation
import OCore

/// What part of the store a change touched, so a view redraws only for its own.
public enum StoreChange: Hashable, Sendable {
    case connection
    case live
    case channels
    case outputs
    case stacks
    case audio
    case popups
    case timers
    case history
    case saving
    case engine
    case devices
    case metrics
    case catalog
    case lists
    case media
    case thumbnails
    /// Spec 10 §9 as corrected 2026-12-08 (Area 28) — the command log's lines.
    case commandLog
}

/// Something that happened once and is no state: the store hands it on and keeps none of it.
public enum StoreMoment: Equatable, Sendable {
    /// Spec 10 §7 — a fire entered another list; the strip shows "reset" where attributes went back to their defaults.
    case boundary(reset: Bool)
    /// Spec 10 §7 — a transition starting, a channel stepped on, a write a lock blocked.
    case channel(ChannelMoment)
    /// Spec 10 §8 — the remote dot: commands arrived from outside the app.
    case remote([String])
    /// Spec 8 §7 — a job's progress, an outcome, an item's missing state changing.
    case media(MediaEvent)
    /// Spec 5 §2 — the library changed; the connection asks again for what it holds (Spec 10 §3).
    case library(LibraryChangeEvent)
    /// Spec 2 §9, the `commands` topic — an executed command, which gives a live change its source (Spec 10 §15).
    case command([String: JSONValue])
    /// Spec 10 §3, the `thumbnails` topic — one cue's thumbnail written, said just before the store's `thumbnails`
    /// change, so the grid can change that one cell (Spec 10 §18 as corrected 2026-12-05, Area 20); `changes` for a
    /// changes-only one (Area 24).
    case thumbnail(list: String, cue: String, file: String, changes: Bool)
    /// Spec 10 §15 — a `live` report as it came, so "every change of the live cue is announced" with the source of the
    /// command just before it, though a burst's changes are told once (Adam's order of 2026-12-05, Area 20).
    /// `standing` is the `state` answer's: where things stand at a connection, not a change.
    case live(LiveStatus, standing: Bool)
}

/// Spec 10 §1 — "What the app shows comes from the engine's events and
/// queries (§3). It keeps no state of its own apart from its view settings
/// (§4) and the operator's selection." This is where what the engine
/// reported is kept, on the main thread, for every view to read.
///
/// Spec 10 §3, "Connecting" — "an answer reflects every event sent before
/// it: the app applies the events that arrive after an answer and drops
/// those that came before it." The store holds that rule: an event of a
/// topic the `state` query answers for is dropped until that answer has been
/// applied on this connection, and a `library` event is dropped unless its
/// revision is past the catalog's.
@MainActor
public final class ShowStore {
    /// The topics whose standing the `state` query answers with (Spec 10 §3).
    static let stateTopics: Set<String> = ["live", "channels", "outputs", "audio", "popups", "timers"]

    // MARK: What the engine reported

    /// The engine this was read from; nil until a `hello`, and kept while the engine is away.
    public private(set) var hello: Hello?
    /// Spec 10 §2 — "While it's away, the library stays browsable as the app
    /// last read it, every control that sends something is disabled".
    public private(set) var isConnected = false
    public private(set) var live = LiveStatus()
    public private(set) var channels: [Int: ChannelStatus] = [:]
    public private(set) var outputs: [Int: OutputStatus] = [:]
    public private(set) var stacks: [Int: StackStatus] = [:]
    public private(set) var audio: [Int: AudioStatus] = [:]
    public private(set) var popups: [Int: PopupStatus] = [:]
    public private(set) var timers: [Int: TimerStatus] = [:]
    public private(set) var history = HistoryStatus()
    public private(set) var saving = SavingStatus()
    public private(set) var engine = EngineStatus()
    public private(set) var devices: DetectedDevices?
    /// Spec 4 §13 — the last `MetricsSnapshot`, as it came; the output details read their counts from it (Spec 10 §8).
    public private(set) var metrics: [String: JSONValue]?
    public private(set) var catalog: Catalog?
    /// The lists the app holds whole, by uuid: those of the browsed and the live contexts (Area 13 reading of §3).
    public private(set) var lists: [String: ListDocument] = [:]
    /// Both indexes' entries, in the engine's order.
    public private(set) var media: [MediaItem] = []
    /// Cue thumbnails' files, relative to the machine root, by list uuid and cue uuid.
    public private(set) var thumbnails: [String: [String: String]] = [:]
    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — the changes-only thumbnails' files, kept apart from the full
    /// ones, which edit mode shows whatever the grid does.
    public private(set) var changesThumbnails: [String: [String: String]] = [:]
    /// What couldn't be read, newest last, for the log; never shown as a failure of the show.
    public private(set) var issues: [String] = []
    /// Spec 10 §9 as corrected 2026-12-08 (Area 28) — the command log's lines, "whether the bar is on or not".
    public private(set) var commandLog = CommandLogModel()

    // MARK: When it arrived

    /// When the live status arrived, on the app's clock: the armed countdown counts from here (Spec 7 §6).
    public private(set) var liveAt: TimeInterval = 0
    /// When each channel's status arrived: remaining time counts from here between the once-a-second events (Spec 10 §3).
    public private(set) var channelAt: [Int: TimeInterval] = [:]
    public private(set) var popupAt: [Int: TimeInterval] = [:]
    public private(set) var timerAt: [Int: TimeInterval] = [:]

    // MARK: In step with the connection

    /// Whether the `state` answer of this connection has been applied.
    public private(set) var hasState = false
    public private(set) var hasMedia = false

    private var observers: [Int: (Set<StoreChange>) -> Void] = [:]
    private var momentObservers: [Int: (StoreMoment) -> Void] = [:]
    private var nextObserver = 0

    public init() {}

    // MARK: - Observing

    /// Calls `handler` after every change, with what changed. The returned number ends it.
    @discardableResult
    public func observe(_ handler: @escaping (Set<StoreChange>) -> Void) -> Int {
        nextObserver += 1
        observers[nextObserver] = handler
        return nextObserver
    }

    /// Calls `handler` with each moment as it happens.
    @discardableResult
    public func observeMoments(_ handler: @escaping (StoreMoment) -> Void) -> Int {
        nextObserver += 1
        momentObservers[nextObserver] = handler
        return nextObserver
    }

    /// Calls `handler` at the end of each burst, after what it changed has been told.
    @discardableResult
    public func observeBatchEnd(_ handler: @escaping () -> Void) -> Int {
        nextObserver += 1
        batchEndObservers[nextObserver] = handler
        return nextObserver
    }

    public func stopObserving(_ token: Int) {
        observers[token] = nil
        momentObservers[token] = nil
        batchEndObservers[token] = nil
    }

    private var batchEndObservers: [Int: () -> Void] = [:]
    private var batchDepth = 0
    private var isTelling = false
    private var pending: Set<StoreChange> = []

    /// Whether a burst is being applied or told: an observer that collects what it does until the burst's end
    /// (`observeBatchEnd`) reads this.
    public var isBatching: Bool { batchDepth > 0 || isTelling }

    /// Adam's order of 2026-12-05 (Area 20) — "Messages that arrive together are applied together, and each region
    /// refreshes once. Their order and Spec 10 §3's rule about answers and events stay as they are."
    ///
    /// `body` applies a burst of messages, each at once and in its turn, so every rule that reads the store (§3's
    /// answers and events among them) reads it as before. What they changed is told once, at the end, with all of it;
    /// what an observer changes while it is told is told after, still within the burst; then the burst's end is said.
    /// A moment is said as it happens. A burst inside a burst is part of it.
    public func batch(_ body: () throws -> Void) rethrows {
        batchDepth += 1
        defer { batchEnded() }
        try body()
    }

    private func batchEnded() {
        batchDepth -= 1
        guard batchDepth == 0, !isTelling else { return }
        isTelling = true
        while !pending.isEmpty {
            let changes = pending
            pending = []
            tell(changes)
        }
        isTelling = false
        for key in batchEndObservers.keys.sorted() { batchEndObservers[key]?() }
    }

    private func changed(_ changes: Set<StoreChange>) {
        guard !changes.isEmpty else { return }
        if isBatching {
            pending.formUnion(changes)
            return
        }
        tell(changes)
    }

    private func tell(_ changes: Set<StoreChange>) {
        for key in observers.keys.sorted() { observers[key]?(changes) }
    }

    private func happened(_ moment: StoreMoment) {
        for key in momentObservers.keys.sorted() { momentObservers[key]?(moment) }
    }

    private func note(_ issue: String) {
        issues.append(issue)
        if issues.count > 200 { issues.removeFirst(issues.count - 200) }
    }

    // MARK: - The connection

    /// A connection to an engine opened with this `hello`. Nothing it sent
    /// before its `state` answer counts, so the store is out of step until
    /// that answer; what the last engine reported stays on show meanwhile.
    public func connected(_ hello: Hello) {
        self.hello = hello
        isConnected = true
        isSilent = false
        hasState = false
        hasMedia = false
        // Spec 10 §9 as corrected 2026-12-08 (Area 28) — "From the moment it connects the app keeps the last 500 lines";
        // "When the app connects to another run of the engine, the lines it holds stay above a mark".
        commandLog.connected(run: hello.run)
        changed([.connection])
    }

    /// The engine has gone. What it last reported stays, so "the library
    /// stays browsable as the app last read it" (Spec 10 §2).
    public func disconnected() {
        guard isConnected else { return }
        isConnected = false
        isSilent = false
        hasState = false
        hasMedia = false
        changed(commandLog.disconnected() ? [.connection, .commandLog] : [.connection])
    }

    // MARK: - Events (Spec 10 §3, "Topics")

    /// Applies one event that arrived at `now` on the app's clock.
    public func apply(event topic: String, _ fields: [String: JSONValue], now: TimeInterval) {
        if Self.stateTopics.contains(topic), !hasState { return }
        switch topic {
        case "live":
            guard let status = LiveStatus(event: fields) else { return note("a live event couldn't be read") }
            applyLive(status, now: now)
            happened(.live(status, standing: false))
            if let reset = LiveStatus.boundaryReset(in: fields) { happened(.boundary(reset: reset)) }
        case "channels":
            guard let status = ChannelStatus(event: fields) else { return note("a channels event couldn't be read") }
            channels[status.number] = status
            channelAt[status.number] = now
            changed([.channels])
            if let moment = ChannelMoment(event: fields) { happened(.channel(moment)) }
        case "outputs":
            if let output = OutputStatus(event: fields) {
                outputs[output.number] = output
                changed([.outputs])
            } else if let stack = StackStatus(event: fields) {
                stacks[stack.number] = stack
                changed([.stacks])
            } else {
                note("an outputs event couldn't be read")
            }
        case "audio":
            guard let status = AudioStatus(event: fields) else { return note("an audio event couldn't be read") }
            audio[status.number] = status
            changed([.audio])
        case "popups":
            guard let status = PopupStatus(event: fields) else { return note("a popups event couldn't be read") }
            popups[status.slot] = status
            popupAt[status.slot] = now
            changed([.popups])
        case "timers":
            guard let status = TimerStatus(event: fields) else { return note("a timers event couldn't be read") }
            timers[status.slot] = status
            timerAt[status.slot] = now
            changed([.timers])
        case "history":
            guard let status = HistoryStatus(event: fields) else { return note("a history event couldn't be read") }
            history = status
            changed([.history])
        case "saving":
            guard let status = SavingStatus(event: fields) else { return note("a saving event couldn't be read") }
            saving = status
            changed([.saving])
        case "engine":
            if let remote = EngineStatus.remoteSources(in: fields) {
                happened(.remote(remote))
            } else if let status = EngineStatus(event: fields) {
                engine = status
                changed([.engine])
            } else {
                note("an engine event couldn't be read")
            }
        case "devices":
            guard let found = try? JSONCoding.decode(DetectedDevices.self, from: .object(fields)) else { return note("a devices event couldn't be read") }
            devices = found
            changed([.devices])
        case "metrics":
            metrics = fields
            changed([.metrics])
        case "library":
            guard let event = LibraryChangeEvent(event: fields) else { return note("a library event couldn't be read") }
            // The catalog the app holds already reflects every revision up to its own.
            if let catalog, event.rev <= catalog.rev { return }
            happened(.library(event))
        case "media":
            guard let event = MediaEvent(event: fields) else { return note("a media event couldn't be read") }
            if event.op == "missing", hasMedia, let id = event.id, let missing = event.missing, let index = media.firstIndex(where: { $0.id == id }) {
                // A deleted item stays deleted; its file coming or going is what this says.
                if !media[index].isDeleted {
                    media[index].presence = missing ? "missing" : "ok"
                    changed([.media])
                }
            }
            happened(.media(event))
        case "thumbnails":
            guard let event = ThumbnailEvent(event: fields) else { return note("a thumbnails event couldn't be read") }
            switch event {
            case .cue(_, let list, let cue, let file, let changes):
                // A changes-only file never takes a full one's place (Area 24).
                if changes { changesThumbnails[list, default: [:]][cue] = file } else { thumbnails[list, default: [:]][cue] = file }
                happened(.thumbnail(list: list, cue: cue, file: file, changes: changes))
                changed([.thumbnails])
            case .tile(let id, let file):
                if let index = media.firstIndex(where: { $0.id == id }) {
                    media[index].tile = file
                    changed([.media])
                }
            }
        case "commands":
            happened(.command(fields))
            // Spec 10 §9 as corrected 2026-12-08 (Area 28) — "each line of its command log as the `commands` topic sends
            // it ... and each refusal, from any source, as it happens".
            if commandLog.received(fields) { changed([.commandLog]) }
        default:
            note("an event of the unknown topic \(topic)")
        }
    }

    private func applyLive(_ status: LiveStatus, now: TimeInterval) {
        live = status
        liveAt = now
        changed([.live])
    }

    // MARK: - Answers (Spec 10 §3, "Queries")

    /// Spec 10 §3 as corrected 2026-12-08 (Area 28) — "The `commands` answer is merged with the topic's events by `seq`".
    /// Nil when the query was refused or the connection closed first: what arrived meanwhile shows as it came.
    public func apply(commands answer: [String: JSONValue]?) {
        commandLog.answered(answer)
        changed([.commandLog])
    }

    /// Spec 10 §3, `state` — "the timers, and the `live`, `channels`,
    /// `popups`, `outputs` and `audio` events as their topics would send them
    /// now". From here on this connection's events of those topics count.
    public func apply(state answer: [String: JSONValue], now: TimeInterval) {
        hasState = true
        channels = [:]
        outputs = [:]
        stacks = [:]
        audio = [:]
        popups = [:]
        timers = [:]
        live = LiveStatus()
        channelAt = [:]
        popupAt = [:]
        timerAt = [:]
        for value in (answer.items("events") ?? []) + (answer.items("timers") ?? []) {
            guard let fields = value.objectValue, let topic = fields.text("topic") else { continue }
            // The standing alone: nothing in an answer is a moment, apart from the standing live report (below).
            switch topic {
            case "live": if let status = LiveStatus(event: fields) { live = status; liveAt = now }
            case "channels": if let status = ChannelStatus(event: fields) { channels[status.number] = status; channelAt[status.number] = now }
            case "outputs":
                if let output = OutputStatus(event: fields) { outputs[output.number] = output }
                else if let stack = StackStatus(event: fields) { stacks[stack.number] = stack }
            case "audio": if let status = AudioStatus(event: fields) { audio[status.number] = status }
            case "popups": if let status = PopupStatus(event: fields) { popups[status.slot] = status; popupAt[status.slot] = now }
            case "timers": if let status = TimerStatus(event: fields) { timers[status.slot] = status; timerAt[status.slot] = now }
            default: break
            }
        }
        happened(.live(live, standing: true))
        changed([.live, .channels, .outputs, .stacks, .audio, .popups, .timers])
    }

    /// Spec 10 §3, `catalog`.
    public func apply(catalog answer: [String: JSONValue]) {
        guard let read = Catalog(answer: answer) else { return note("the catalog couldn't be read") }
        for issue in read.issues { note(issue) }
        catalog = read
        // A list the library no longer has isn't held any more.
        let known = Set(read.lists.map(\.uuid))
        lists = lists.filter { known.contains($0.key) }
        thumbnails = thumbnails.filter { known.contains($0.key) }
        changesThumbnails = changesThumbnails.filter { known.contains($0.key) }
        changed([.catalog, .lists])
    }

    /// Spec 10 §3, `list` — one list whole, held from here on.
    public func apply(list answer: [String: JSONValue]) {
        guard let document = ListDocument(answer: answer) else { return note("a list couldn't be read") }
        lists[document.uuid] = document
        changed([.lists])
    }

    /// The app no longer shows this list, so it needn't be held.
    public func drop(list uuid: String) {
        guard lists.removeValue(forKey: uuid) != nil else { return }
        thumbnails[uuid] = nil
        changesThumbnails[uuid] = nil
        changed([.lists])
    }

    /// Spec 10 §3, `media`.
    public func apply(media answer: [String: JSONValue]) {
        let read = MediaItem.items(answer: answer)
        for issue in read.issues { note(issue) }
        media = read.items
        hasMedia = true
        changed([.media])
    }

    /// Spec 10 §3, `thumbnails` — a list's cue thumbnails as they stand; a
    /// `thumbnails` event follows each one the engine still has to draw. As
    /// corrected 2026-12-06 (Area 24), an answer that echoes `changes` is of
    /// changes-only thumbnails and never takes the full ones' place.
    public func apply(thumbnails answer: [String: JSONValue], list uuid: String) {
        let read = CueThumbnails(answer: answer)
        if read.changes { changesThumbnails[uuid] = read.files } else { thumbnails[uuid] = read.files }
        changed([.thumbnails])
    }

    // MARK: - What a view asks

    /// Spec 10 §1 — "An action the app can't take now, because the engine is
    /// away, the lock is on or the library is read-only, shows disabled with
    /// the reason." Why nothing can be sent, or nil when it can.
    public var cannotSend: Unavailable? {
        guard isConnected && hasState else { return .engineAway }
        return isSilent ? .engineSilent : nil
    }

    /// Spec 10 §2, "When it doesn't answer" — the engine is connected and
    /// has stopped answering. While it is, "every control that sends
    /// something is disabled with the reason, and a press or a key is
    /// dropped", so nothing lands in a burst when it answers again (Adam's
    /// answer at Area 13's third stop, 2026-11-17).
    public private(set) var isSilent = false

    /// The supervisor's word that the engine has stopped answering, or answers again.
    public func silent(_ silent: Bool) {
        guard silent != isSilent else { return }
        isSilent = silent
        changed([.connection])
    }

    /// Why the library can't be edited, or nil when it can (Spec 10 §10):
    /// "All of them are refused under the lock (§12), and edits to masters on
    /// a `readOnlyMasters` machine (Spec 5 §7); the app disables them in both
    /// cases with the reason."
    public func cannotEdit(master: Bool) -> Unavailable? {
        if let away = cannotSend { return away }
        if engine.lock { return .locked }
        if master, catalog?.mastersAreReadOnly == true { return .readOnlyMasters }
        return nil
    }
}

/// Spec 10 §1 — why a control is disabled; each has one sentence in the string catalog.
public enum Unavailable: String, Equatable, Sendable {
    case engineAway
    /// Connected, and not answering (Spec 10 §2, "When it doesn't answer").
    case engineSilent
    case locked
    case readOnlyMasters
}
