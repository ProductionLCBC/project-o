// OApp — Spec 10 §4–§8, the show-mode window's model: what the operator chose, what each region shows, what each action sends.

import Foundation
import OCore

/// Spec 10 §1 — "What the app shows comes from the engine's events and
/// queries (§3). It keeps no state of its own apart from its view settings
/// (§4) and the operator's selection." This holds that state — what the grid
/// browses, the strip's selection, the view settings, the search fields —
/// builds each region's model from the store, and sends each action through
/// the session. The views draw what it holds and call its functions; no view
/// composes a command.
@MainActor
public final class ShowModel {
    /// What changed, so a region redraws only for its own.
    public enum Change: Hashable, Sendable {
        case grid, left, right, strip, top, pool
        /// Only where the regions sit: a divider moved.
        case layout
        /// Only what a cue's cell or a strip's cell says about a drop: an import's progress, or why nothing was sent.
        case dropNotes
        /// Edit mode's regions: its Browser, workspace, monitors and inspector (Spec 11 §2).
        case edit
        /// Only the Objects page's stage: a grade's pictures as they come, while a video plays (Spec 11 §9, G-43).
        case stage
        /// Only the cue grid's zoom (Spec 11 §4): edit mode's grid and its slider (Area 20: "zoom and dividers redraw
        /// only what they move").
        case gridZoom
        /// Only the show grid's cells' size (Spec 10 §6 as corrected 2026-12-06, Area 24): the grid places its cells
        /// again and its slider follows; nothing is built again.
        case cueSize
        /// Only the Transport tab's seek step (Spec 10 §7 as corrected 2026-12-07, G-88): Back and Ahead take it in place.
        case seekStep
        /// Only the command log (Spec 10 §9 as corrected 2026-12-08, Area 28): its lines, its filter, its search or
        /// whether it is open. Nothing else is drawn again for a line that comes.
        case commandLog
    }

    /// Spec 10 §4, the Mode menu — "Show ⌘1; Edit ⌘2". Edit mode's own model
    /// opens and closes it (Spec 11 §2).
    public internal(set) var mode = WindowMode.show
    /// Spec 11 — edit mode, beside this model.
    public private(set) lazy var editing = EditModel(model: self)
    /// Spec 10 §12 — the operator lock: Lock Station, its sheets, the passcode and the token (Area 18).
    public private(set) lazy var lock = LockModel(model: self)
    /// Leaving edit mode: "the grid browses where its list came from ... and
    /// scrolls to it, firing nothing" (Spec 11 §2). The playlist's item, or
    /// nil from the Library window; the list; the cue.
    public var onRevealCue: ((_ item: String?, _ list: String, _ cue: String) -> Void)?

    public let store: ShowStore
    private let clock: any AppClock

    /// How a request reaches the engine: the session's `send`. Nil while no engine is connected.
    public var transmit: ((EngineRequest, @escaping (Reply?) -> Void) -> Void)?
    /// Spec 10 §11 — edits sent from Settings or the command bar whose result hasn't come back: while any waits,
    /// the windows aren't moved, so the confirmation of an output put on the app's own screen can show first.
    public internal(set) var editsAwaitingResult = 0
    /// Which lists the session should hold whole (Spec 10 §3).
    public var hold: ((Set<String>) -> Void)?
    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — whether the grid shows changes-only pictures, which the session
    /// then asks for "beside the full one": told at once when it changes.
    public var showsChangesOnly: ((Bool) -> Void)?
    /// The system's double-click interval (Spec 10 §6).
    public var doubleClickInterval: () -> TimeInterval = { 0.5 }
    /// Called after a change, with the regions it touches.
    public var onChange: ((Set<Change>) -> Void)?
    /// Spec 10 §11 — the Settings window reads what the window reads, and redraws after any change (Area 17).
    public var onSettingsChange: (() -> Void)?
    /// Called when the grid should bring the live cue into view (Spec 10 §6, "Following the live cue").
    public var onFollowLive: (() -> Void)?
    /// How the window asks before a delete or a restore: a sheet with
    /// Cancel and the button that does it (Spec 10 §4, §9). With no window
    /// to ask, nothing that needs asking is done.
    public var confirm: ((Confirmation, @escaping @MainActor (Bool) -> Void) -> Void)?
    /// Spec 11 §5, "No breaks" — how the window asks how to break a long
    /// paste, given its number of lines: Every Line a Cue, Two Lines per Cue
    /// or Keep in This Cue, or nil for Cancel. With no window, nothing is pasted.
    public var askBreaks: ((_ lines: Int, @escaping @MainActor (PasteBreaks?) -> Void) -> Void)?
    /// How a note reaches the engine's command log (Spec 10 §3, "Notes"):
    /// the session's `note` request. Nil while no engine is connected, and
    /// then nothing is noted and nothing kept to note later.
    public var note: ((_ fields: [String: JSONValue], _ text: String) -> Void)?
    /// Called when a view setting changed, with the settings as they stand: what writes `view.json` (Spec 10 §4).
    public var onSettings: ((ViewSettings) -> Void)?
    /// Called with what VoiceOver should be told as the show moves (Spec 10 §15).
    public var onAnnounce: ((Announcement) -> Void)?
    /// Spec 10 §15, "Reduce Motion" — the system's setting, which the window keeps this at.
    public var reducesMotion = false

    // MARK: What the operator chose

    public private(set) var browse = BrowseState()
    public private(set) var selection = StripSelection()
    public internal(set) var settings = ViewSettings() {
        didSet {
            if settings != oldValue, !isLoadingSettings { onSettings?(settings) }
            if settings.showsChangesOnly != oldValue.showsChangesOnly { showsChangesOnly?(settings.showsChangesOnly) }
        }
    }
    private var isLoadingSettings = false
    public private(set) var expandedPlaylists: Set<String> = []
    public private(set) var gridSearch = ""
    public private(set) var librarySearch = ""
    public private(set) var poolFilter = MediaPool.Filter()
    public private(set) var selectedMedia: String?
    /// Spec 10 §13 — whether this run made the machine's outputs, and whether the first window's line was dismissed.
    public var isFirstRun = false
    public private(set) var firstLineDismissed = false

    // MARK: What happened lately

    /// Spec 10 §7 — "the row says why for three seconds".
    public private(set) var why: WhyNothing?
    private var whyTask: (any ClockTask)?
    public private(set) var remote = RemoteDot()
    /// Spec 10 §6 — lists whose master reloaded from disk and haven't been fired since.
    public private(set) var updated: Set<String> = []
    /// Spec 10 §7 — a transition under way on a channel: when it started, on the app's clock, and its length.
    public private(set) var transitions: [Int: (startedAt: TimeInterval, ms: Int)] = [:]
    /// Spec 10 §7 — "Stepped on, it flashes red; a write blocked by the channel's lock makes the lock tag flash": until when.
    public private(set) var steppedOnUntil: [Int: TimeInterval] = [:]
    public private(set) var blockedUntil: [Int: TimeInterval] = [:]
    /// Spec 10 §7 — "For three seconds after a fire enters another list, a "reset" mark shows".
    public private(set) var resetUntil: TimeInterval?
    public var follow = FollowLive()
    private var gate = CuePressGate()
    private var removed: (index: Int, section: GridSection)?
    /// Spec 10 §10 — the short messages standing now, each beside what was tried, and when each goes.
    public internal(set) var notices: [NoticePlace: Notice] = [:]
    var noticeTasks: [NoticePlace: any ClockTask] = [:]
    /// Spec 10 §6, "Importing" — the files on their way in, and what waits on each.
    public private(set) lazy var imports = MediaImports(model: self)
    /// Spec 10 §14 — what the app saw of the engine that ended: its last `live` event and its timers.
    public internal(set) var lastSeen: RestoreBanner.LastSeen?
    /// Spec 10 §14 — since when, on the app's clock, the engine has counted documents waiting to be written.
    private var unsavedSince: TimeInterval?
    private var unsavedTask: (any ClockTask)?
    private var announcer = LiveAnnouncer()

    /// The grid as it stands; rebuilt when what it shows changes.
    public private(set) var grid = GridModel()
    /// Spec 10 §18 as corrected 2026-12-05 (Area 20) — the lists' folds, kept for the show grid, edit mode's grid and
    /// the Cues and Text pages alike.
    public let folds = FoldCache()

    public init(store: ShowStore, clock: any AppClock) {
        self.store = store
        self.clock = clock
        store.observe { [weak self] changes in self?.storeChanged(changes) }
        store.observeMoments { [weak self] moment in self?.happened(moment) }
        store.observeBatchEnd { [weak self] in self?.burstEnded() }
    }

    func changed(_ changes: Set<Change>) {
        // Adam's order of 2026-12-05 (Area 20) — "each region refreshes once" for messages that arrive together.
        if store.isBatching {
            burstChanges.formUnion(changes)
            return
        }
        onChange?(changes)
    }

    /// The regions a burst's changes and moments touched, refreshed once at its end.
    private var burstChanges: Set<Change> = []

    private func burstEnded() {
        let changes = burstChanges
        burstChanges = []
        if !changes.isEmpty { onChange?(changes) }
    }

    /// Spec 10 §11 — what the Settings window shows: the catalog's outputs, audio outputs, keys and settings, the
    /// devices, the `engine` topic (the lock, the tick, the LAN), saving, the outputs' states and the connection. A
    /// channel's position, the meters, timers, popups and the pointer leave it alone, so it isn't drawn again many
    /// times a second while a show runs (Adam's try of 2026-11-29).
    static let settingsChanges: Set<StoreChange> = [.connection, .catalog, .devices, .engine, .saving, .outputs]

    /// The app's clock, for a view that times something of its own.
    public var now: TimeInterval { clock.now }

    /// The clock itself, for a model that paces what it sends (Spec 11 §5's typing).
    var appClock: any AppClock { clock }

    /// Runs `work` on the app's clock, `seconds` from now.
    @discardableResult
    public func later(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> any ClockTask {
        clock.after(seconds, work)
    }

    /// A channel's label, for a chip's words.
    public func channelLabel(_ number: Int) -> String {
        store.catalog?.channels.first { $0.number == number }?.label ?? ""
    }

    // MARK: - The store

    private func storeChanged(_ changes: Set<StoreChange>) {
        var out: Set<Change> = []
        if changes.contains(.connection) {
            // What is live at a connection is where things stand, not a change to announce (Spec 10 §15).
            announcer.reset()
            out.formUnion([.grid, .left, .right, .strip, .top, .pool])
            // "the engine ending drops it too and may lose the import" (Spec 10 §6).
            if !store.isConnected {
                imports.engineEnded()
                // What the next engine's banner may offer again (Spec 10 §14): the store still holds what it last heard.
                if store.catalog != nil { lastSeen = RestoreBanner.LastSeen(live: store.live, timers: Array(store.timers.values)) }
                unsavedSince = nil
            }
        }
        if changes.contains(.saving) { savingChanged() }
        if changes.contains(.live) {
            // Each live report was announced as it came (`happened`).
            if store.hasState { browse.connected(live: store.live, lastBrowsed: knownLastBrowsed) }
            // "until the list is next fired": the list the pointer is in has been fired.
            if let list = store.live.listUuid, store.live.cue != nil { updated.remove(list) }
            if !store.live.gone.contains("item") { removed = nil }
            holdLists()
            out.formUnion([.grid, .left, .right, .top])
        }
        if !changes.isDisjoint(with: [.catalog, .lists]) {
            // With nothing live, the grid opens on "the last thing browsed" once the catalog says it is still there.
            if store.hasState { browse.connected(live: store.live, lastBrowsed: knownLastBrowsed) }
            selection.keep(only: stripChannels)
            holdLists()
            // The pool shows what the media say, not the catalog or the lists (Area 20, stage 3): it isn't drawn again.
            out.formUnion([.grid, .left, .right, .strip, .top])
        }
        // A cue's thumbnail with nothing else the grid is built from: the grid's model has that one cell changed already
        // (`happened`), or doesn't show it, and isn't built again (Spec 10 §18 as corrected 2026-12-05, Area 20: "a
        // `thumbnails` event updates its one cell"), whatever else came in the same burst.
        let thumbnailOnly = changes.contains(.thumbnails) && changes.isDisjoint(with: Self.gridChanges) ? thumbnailPatch : nil
        thumbnailPatch = nil
        if changes.contains(.thumbnails), thumbnailOnly != false { out.insert(.grid) }
        if changes.contains(.media) { out.formUnion([.grid, .pool, .strip]) }
        if !changes.isDisjoint(with: [.channels, .stacks]) { out.formUnion([.strip, .right, .top]) }
        // "an output that stops presenting" is announced (Spec 10 §15).
        if !changes.isDisjoint(with: [.outputs, .stacks, .catalog]), store.hasState, store.catalog != nil {
            announcer.outputs(outputDots).forEach { onAnnounce?($0) }
        }
        if !changes.isDisjoint(with: [.outputs, .audio, .popups, .timers, .engine, .saving, .history, .devices]) { out.formUnion([.right, .top]) }
        // Spec 10 §9 as corrected 2026-12-08 (Area 28) — the log's lines, kept whether the bar is on or not.
        if changes.contains(.commandLog) { out.insert(.commandLog) }
        // The lock comes on or off: the buttons that edit show enabled or disabled with the reason (Spec 10 §10); and
        // the engine says what became of the last state, which the banner over the grid shows (§14).
        if changes.contains(.engine) { out.formUnion([.left, .pool, .grid]) }
        // Spec 10 §12 — the lock's sheets follow the lock (Area 18).
        lock.storeChanged(changes)
        if out.contains(.grid), thumbnailOnly == nil { rebuildGrid() }
        if changes.contains(.live), grid.liveCell != nil { followLiveSoon() }
        // What edit mode shows of the channels, kept in either mode so it is never compared with a stale one.
        var channelsShownChanged = false
        if changes.contains(.channels) {
            let shown = store.channels.compactMapValues { $0.content.map { ShownContent(kind: $0.kind, label: $0.label) } }
            channelsShownChanged = shown != channelsShown
            channelsShown = shown
        }
        // Spec 11 §2 — edit mode follows the store too, and the lock closes it. Adam's order of 2026-12-05 (Area 20):
        // "Edit mode refreshes only the regions a change touches", so nothing it doesn't show refreshes it.
        if mode == .edit {
            editing.storeChanged(changes)
            if !changes.isDisjoint(with: Self.editChanges) || channelsShownChanged { out.insert(.edit) }
        }
        changed(out)
        if !changes.isDisjoint(with: Self.settingsChanges) { onSettingsChange?() }
    }

    private func happened(_ moment: StoreMoment) {
        let now = clock.now
        switch moment {
        case .boundary(let reset):
            guard reset else { return }
            resetUntil = now + 3
            after(3) { [weak self] in self?.changed([.strip]) }
            changed([.strip])
        case .channel(let moment):
            if let transition = moment.transition, transition.ms > 0 {
                transitions[moment.channel] = (now, transition.ms)
                after(Double(transition.ms) / 1000) { [weak self] in
                    self?.transitions[moment.channel] = nil
                    self?.changed([.strip])
                }
            }
            if moment.steppedOn { steppedOnUntil[moment.channel] = now + 1 }
            if moment.blocked { blockedUntil[moment.channel] = now + 1 }
            if moment.steppedOn || moment.blocked { after(1) { [weak self] in self?.changed([.strip]) } }
            // "a write a lock blocked or that stepped on a transition" (Spec 10 §15).
            announcer.channel(moment).forEach { onAnnounce?($0) }
            changed([.strip])
        case .remote(let sources):
            remote.arrived(from: sources, at: now)
            after(RemoteDot.glow) { [weak self] in self?.changed([.top]) }
            changed([.top])
        case .library(let event):
            // Spec 11 §5 — the Text page reads each event for its caret's chunk.
            if mode == .edit { editing.libraryChanged(event) }
            // Spec 5 §2 — cause `file`: a master reloaded from disk (Spec 1 §8).
            guard event.cause == "file" else { return }
            for change in event.changed where change.object == "list" || change.object == "cue" {
                if let uuid = change.address.text("listUuid") { updated.insert(uuid) }
            }
        case .media(let event):
            // Spec 8 §7 — an import's progress and its outcome, by its job.
            imports.event(event)
        case .command(let event):
            // Spec 10 §15 — the command that moves the pointer gives the next `live` change its source.
            announcer.command(event)
        case .live(let status, let standing):
            // Spec 10 §15 — "Every change of the live cue is announced", each report in its turn, though a burst's
            // changes are told once. What is live in the `state` answer is where things stand, not a change.
            if standing { announcer.reset() }
            announcer.live(status).forEach { onAnnounce?($0) }
            // Spec 10 §6 — "until the list is next fired", by any fire of the burst.
            if let list = status.listUuid, status.cue != nil { updated.remove(list) }
        case .thumbnail(let list, let cue, let file, let changes):
            // The store's `thumbnails` change follows at once: the one cell, in every section showing that list; a
            // changes-only file goes in its own place (Area 24).
            var shown = false
            for s in grid.sections.indices where grid.sections[s].listUuid == list {
                for c in grid.sections[s].cells.indices where grid.sections[s].cells[c].uuid == cue {
                    if changes { grid.sections[s].cells[c].changesThumbnail = file } else { grid.sections[s].cells[c].thumbnail = file }
                    shown = true
                }
            }
            // In a burst, several may come before the store's change: the grid's region refreshes if any was shown.
            thumbnailPatch = (thumbnailPatch ?? false) || shown
        }
    }

    /// Whether a cue a `thumbnail` moment named is in the grid (its cell changed) or not; nil when none came.
    private var thumbnailPatch: Bool?

    /// What the grid's model is built from, apart from the thumbnails (`storeChanged`).
    private static let gridChanges: Set<StoreChange> = [.connection, .live, .catalog, .lists, .media, .engine]

    /// What edit mode's regions show of the store (Spec 11 §2): the library and what is live, the lock, the outputs
    /// and stacks (the monitors, the Channels page's on-air marks, the Text page's chunks), the devices (the Stack
    /// page) and the history (a deleted list's Undo). Not the metrics, the audio, the popups, the timers or saving. A
    /// channel counts when its content comes, goes or changes (`channelsShown`), not when it plays on.
    private static let editChanges: Set<StoreChange> = [.connection, .catalog, .lists, .live, .thumbnails, .media, .engine, .outputs, .stacks,
                                                        .devices, .history]

    /// What edit mode shows of a channel's content: the Channels page marks a channel with content, and the monitors
    /// show a text channel's words or say an empty one is empty.
    private struct ShownContent: Equatable {
        var kind: ChannelContent.Kind
        var label: String
    }

    private var channelsShown: [Int: ShownContent] = [:]

    @discardableResult
    private func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> any ClockTask {
        clock.after(seconds, work)
    }

    private func holdLists() {
        var needed = GridModel.listsNeeded(shown: browse.shown, live: store.live, catalog: store.catalog)
        // Spec 11 §4 — the list the Cues page edits, and its playlist's, are held while edit mode is open.
        if mode == .edit {
            needed.formUnion(GridModel.listsNeeded(shown: editing.source, live: store.live, catalog: store.catalog))
            if let list = editing.listUuid { needed.insert(list) }
        }
        hold?(needed)
    }

    /// Edit mode chose another list: the app holds it.
    func holdEditLists() {
        holdLists()
    }

    /// The grid's model for a context other than the one the show grid
    /// browses: edit mode's list, where it came from (Spec 11 §4).
    func gridModel(for context: GridContext?) -> GridModel {
        var inputs = GridInputs(context: context, catalog: store.catalog)
        inputs.lists = store.lists
        inputs.thumbnails = store.thumbnails
        inputs.media = store.media
        inputs.live = store.live
        inputs.updated = updated
        inputs.folds = folds
        return GridModel.make(inputs)
    }

    /// How many times the grid's model has been built, for the tests that prove a change built none.
    private(set) var gridBuilds = 0

    private func rebuildGrid() {
        gridBuilds += 1
        var inputs = GridInputs(context: browse.shown, catalog: store.catalog)
        inputs.lists = store.lists
        inputs.thumbnails = store.thumbnails
        inputs.changesThumbnails = store.changesThumbnails
        inputs.media = store.media
        inputs.live = store.live
        inputs.search = gridSearch
        inputs.updated = updated
        inputs.removed = removed
        inputs.folds = folds
        let before = grid
        grid = GridModel.make(inputs)
        // Spec 7 §4 — remember the live item's section, so it can stay at its place if the item is removed.
        if !store.live.gone.contains("item"), let index = grid.sections.firstIndex(where: { $0.isLive && $0.kind == .list }) {
            removed = (index, grid.sections[index])
        } else if removed == nil, let index = before.sections.firstIndex(where: { $0.isLive && $0.kind == .list }) {
            removed = (index, before.sections[index])
        }
    }

    // MARK: - Following the live cue (Spec 10 §6)

    private var followTask: (any ClockTask)?

    private func followLiveSoon() {
        let now = clock.now
        if follow.mayScroll(at: now) {
            onFollowLive?()
        } else if let at = follow.catchUpAt(now: now) {
            followTask?.cancel()
            followTask = after(max(0, at - now)) { [weak self] in self?.followLiveSoon() }
        }
        // Held back by a button or a drag: `pointerRested` asks again when it ends.
    }

    /// The pointer left the grid, a button came up or a drag ended: "it catches up".
    public func pointerRested() {
        if grid.liveCell != nil { followLiveSoon() }
    }

    // MARK: - Browsing (Spec 10 §5, §6)

    public var isBrowsing: Bool { browse.isBrowsing(live: store.live) }

    /// "Click a playlist to browse it"; "Click a list to browse it in the grid".
    public func browse(_ context: GridContext) {
        let before = browse.shown
        browse.browse(context)
        if case .list = context { revealedList = nil }
        settings.lastBrowsed = context
        holdLists()
        rebuildGrid()
        changed([.grid, .left, .top])
        if context != before { noteBrowse(context) }
    }

    /// "the last thing browsed", when the catalog still has it.
    private var knownLastBrowsed: GridContext? {
        guard let catalog = store.catalog else { return nil }
        switch settings.lastBrowsed {
        case .playlist(let uuid)?: return catalog.playlist(uuid: uuid) == nil ? nil : .playlist(uuid)
        case .list(let uuid)?: return catalog.list(uuid: uuid) == nil ? nil : .list(uuid)
        case nil: return nil
        }
    }

    /// Spec 10 §3, "Notes" — `browse`: "The grid shows another playlist or
    /// list", with "`playlist` (uuid) or `list` (number)".
    private func noteBrowse(_ context: GridContext) {
        guard let catalog = store.catalog else { return }
        switch context {
        case .playlist(let uuid):
            guard let playlist = catalog.playlist(uuid: uuid)?.playlist else { return }
            note?(["event": .string("browse"), "playlist": .string(uuid)], "The grid shows the playlist \"" + playlist.title + "\"")
        case .list(let uuid):
            guard let list = catalog.list(uuid: uuid) else { return }
            note?(["event": .string("browse"), "list": .number(Double(list.number))], "The grid shows list \(list.number), \"" + list.title + "\"")
        }
    }

    /// "Back to Live (⌘L, or the button) returns the grid to the live
    /// context and scrolls to the live cue; ⌘L also scrolls to the live cue
    /// when it is out of view without browsing."
    public func backToLive() {
        let wasBrowsing = isBrowsing
        browse.backToLive(live: store.live)
        holdLists()
        rebuildGrid()
        changed([.grid, .left, .top])
        onFollowLive?()
        // Spec 10 §3, "Notes" — `backToLive`: noted when it brought the grid back, not when ⌘L only scrolled.
        if wasBrowsing { note?(["event": .string("backToLive")], "Back to live") }
    }

    /// A click on a playlist in the tree: it is browsed, and expanded by §5's rule.
    public func choose(playlist uuid: String, option: Bool) {
        expandedPlaylists = PlaylistTree.expanding(uuid, in: expandedPlaylists, option: option)
        browse(.playlist(uuid))
    }

    /// Spec 11 §2 — in edit mode's Browser a click on a playlist opens it
    /// to its items by §5's rule, and the show grid stays on what it browses.
    public func expand(playlist uuid: String, option: Bool) {
        expandedPlaylists = PlaylistTree.expanding(uuid, in: expandedPlaylists, option: option)
        changed([.left])
    }

    /// Edit mode's list came from this playlist: the Browser's tree opens it
    /// to its items, so the row of the list being edited shows (Spec 11 §2).
    func showItems(ofPlaylist uuid: String) {
        guard !expandedPlaylists.contains(uuid) else { return }
        expandedPlaylists = [uuid]
        changed([.left])
    }

    public func toggle(folder path: String) {
        var open = Set(settings.openFolders)
        if open.contains(path) { open.remove(path) } else { open.insert(path) }
        settings.openFolders = open.sorted()
        changed([.left])
    }

    public func search(grid text: String) {
        gridSearch = text
        rebuildGrid()
        changed([.grid])
    }

    public func search(library text: String) {
        librarySearch = text
        if !text.isEmpty { revealedList = nil }
        changed([.left])
    }

    // MARK: - Regions' models

    public var playlistRows: [PlaylistRow] {
        guard let catalog = store.catalog else { return [] }
        return PlaylistTree.rows(catalog: catalog, live: store.live, expanded: expandedPlaylists, shown: browse.shown,
                                 showArchived: settings.showsArchivedPlaylists)
    }

    public var libraryRows: [LibraryRow] {
        guard let catalog = store.catalog else { return [] }
        return LibraryTree.rows(catalog: catalog, open: Set(settings.openFolders), search: librarySearch)
    }

    public var nextRow: NextRow { NextRow.make(live: store.live, cannotSend: store.cannotSend) }

    public var livePosition: LivePosition { LivePosition.make(live: store.live, shown: browse.shown) }

    /// The armed countdown's milliseconds left, now.
    public var countdownMs: Int? {
        Countdown.remainingMs(store.live.armed, elapsedMs: Int((clock.now - store.liveAt) * 1000))
    }

    public var outputDots: [OutputDot] {
        OutputDot.all(outputs: store.catalog?.outputs ?? [], status: store.outputs, stackStatus: store.stacks)
    }

    public var tags: [TopBarTag] {
        TopBarTag.all(channels: store.catalog?.channels ?? [], audio: store.audio, popups: store.popups, engine: store.engine, saving: savingTag)
    }

    /// Spec 10 §14, "The saving tag".
    public var savingTag: SavingTag? {
        SavingTag.make(store.saving, unsavedFor: unsavedSince.map { clock.now - $0 })
    }

    /// The engine's count of documents waiting changed: the tag shows once
    /// they "have waited more than five seconds", so the top bar is asked
    /// again then.
    private func savingChanged() {
        if store.saving.unsaved > 0 {
            guard unsavedSince == nil else { return }
            unsavedSince = clock.now
            unsavedTask?.cancel()
            unsavedTask = after(SavingTag.wait + 0.05) { [weak self] in self?.changed([.top]) }
        } else {
            unsavedSince = nil
            unsavedTask?.cancel()
            unsavedTask = nil
        }
    }

    public var isRemoteLit: Bool { remote.isLit(at: clock.now) }

    /// Spec 10 §7 — "The preview shows the selected stack's surface (§2), starting from the thumbnail stack".
    public var previewStack: Int {
        settings.previewStack ?? store.catalog?.settings?.thumbnailStack ?? store.catalog?.stacks.map(\.number).min() ?? 1
    }

    private var stripView: StripView { settings.stripStack.map(StripView.stack) ?? .all }

    private var stripChannels: [Int] {
        stripView.channels(store.catalog?.channels ?? [], stacks: store.catalog?.stacks ?? [])
    }

    private func elapsedMs(channel: Int) -> Int {
        store.channelAt[channel].map { Int((clock.now - $0) * 1000) } ?? 0
    }

    public var stripCells: [StripCell] {
        guard let catalog = store.catalog else { return [] }
        return StripCell.cells(view: stripView, selection: selection, catalog: catalog, channels: store.channels, stackStatus: store.stacks,
                               media: store.media, lists: store.lists, elapsedMs: elapsedMs)
    }

    public var transport: TransportPanel {
        let panel = TransportPanel.make(selection: selection.channels, channels: store.channels, elapsedMs: elapsedMs)
        // Spec 10 §7 as corrected 2026-11-30 — a seek sent holds the head at the position sought, counting on while the
        // media plays, until the engine reports the channel after it, so it doesn't fall back meanwhile.
        guard case .one(let channel, _, let duration, let playing, let end) = panel, let seek = sought[channel],
              (store.channelAt[channel] ?? 0) <= seek.at else { return panel }
        var position = seek.ms + (playing ? Int(((clock.now - seek.at) * 1000).rounded()) : 0)
        position = end == "loop" && duration > 0 ? position % duration : min(position, duration)
        return .one(channel: channel, positionMs: position, durationMs: duration, isPlaying: playing, endBehavior: end)
    }

    /// The seeks sent, by channel, with when on the app's clock (Spec 10 §7 as corrected 2026-11-30).
    private var sought: [Int: (ms: Int, at: TimeInterval)] = [:]

    public var clearsTiles: [ClearsTile] {
        let catalog = store.catalog
        return ClearsTile.all(previewStack: previewStack, stacks: catalog?.stacks ?? [], stackStatus: store.stacks, audioOutputs: catalog?.audioOutputs ?? [],
                              audio: store.audio, channels: catalog?.channels.count ?? 0, popupSlots: catalog?.settings?.popups ?? 0,
                              cannotSend: store.cannotSend)
    }

    public var poolTiles: [PoolTile] { MediaPool.tiles(store.media, filter: poolFilter) }

    public var recentTiles: [PoolTile] { MediaPool.recents(store.media, recent: settings.recentMedia) }

    public var firstWindowLine: FirstWindowLine? {
        FirstWindowLine.make(firstRun: isFirstRun, dismissed: firstLineDismissed, outputs: store.catalog?.outputs ?? [])
    }

    /// Whether the "reset" mark shows on the strip now (Spec 10 §7).
    public var showsReset: Bool { resetUntil.map { clock.now < $0 } ?? false }

    /// How far a channel's transition bar has run, 0 to 1, or nil with none under way.
    public func transitionProgress(channel: Int) -> Double? {
        guard let running = transitions[channel], running.ms > 0 else { return nil }
        // Spec 10 §15 — Reduce Motion "shows the transition bar's end state instead of running it".
        if reducesMotion { return 1 }
        return min(1, max(0, (clock.now - running.startedAt) * 1000 / Double(running.ms)))
    }

    public func isSteppedOn(_ channel: Int) -> Bool { steppedOnUntil[channel].map { clock.now < $0 } ?? false }
    public func isBlocked(_ channel: Int) -> Bool { blockedUntil[channel].map { clock.now < $0 } ?? false }

    // MARK: - Sending (Spec 10 §1, §2)

    /// Sends an action's commands. Spec 10 §2 — while the engine is away
    /// "every control that sends something is disabled, and a key that would
    /// send a command is dropped, never queued": with no engine to take it,
    /// nothing is sent and nothing is kept. Returns whether it went.
    @discardableResult
    public func send(_ sending: Sending) -> Bool {
        guard store.cannotSend == nil, let transmit, let request = sending.request else { return false }
        let commands = sending.commands
        for case .channelSeek(.number(let channel), let ms) in commands { sought[channel] = (ms, clock.now) }
        transmit(request) { [weak self] reply in
            guard let self, case .result(let outcome)? = reply, commands.count == 1, let command = commands.first else { return }
            self.explain(command, outcome.kind)
        }
        return true
    }

    /// Spec 10 §7, "Why nothing happened".
    private func explain(_ command: Command, _ result: ResultKind) {
        guard let reason = WhyLine.reason(for: command, result: result, live: store.live) else { return }
        why = reason
        whyTask?.cancel()
        whyTask = after(WhyLine.seconds) { [weak self] in
            self?.why = nil
            self?.changed([.right])
        }
        changed([.right])
    }

    // MARK: - The grid's presses (Spec 10 §6)

    /// A press on a cue's cell. Fires on the press, by §6's rules; the result says what the press was.
    @discardableResult
    public func press(cue cell: CueCell, in section: GridSection, option: Bool = false, secondary: Bool = false) -> CuePress {
        let key = (section.itemUuid ?? section.listUuid ?? "") + "/" + cell.uuid
        let press = gate.press(cue: key, at: clock.now, interval: doubleClickInterval(), option: option, secondary: secondary)
        if press == .fire, let sending = fire(cell, in: section) { send(sending) }
        return press
    }

    /// What firing this cue sends, or nil when it can't be fired (Spec 10 §6, "Clicking").
    public func fire(_ cell: CueCell, in section: GridSection) -> Sending? {
        fire(cell, in: section, context: grid.context)
    }

    /// The same for a list shown from `context`, which edit mode's Fire
    /// uses: "sends what a click on that cue sends where the page's list
    /// came from" (Spec 11 §4).
    func fire(_ cell: CueCell, in section: GridSection, context: GridContext?, withState: Bool = false) -> Sending? {
        guard section.refusal == nil, !section.isRemoved, let catalog = store.catalog else { return nil }
        switch context {
        case .playlist(let uuid):
            guard let playlist = catalog.playlist(uuid: uuid), let item = section.item else { return nil }
            return try? GridFire.playlistCue(playlist, item: item, cue: cell.number, live: store.live, state: withState).get()
        case .list(let uuid):
            guard let list = catalog.list(uuid: uuid) else { return nil }
            return try? GridFire.libraryCue(list, cue: cell.number, state: withState).get()
        case nil:
            return nil
        }
    }

    // MARK: - The strip (Spec 10 §7)

    public func toggleSelection(_ channel: Int) {
        selection.toggle(channel)
        changed([.strip, .right])
    }

    public func selectOnly(_ channel: Int) {
        selection.selectOnly(channel)
        changed([.strip, .right])
    }

    public func selectAll() {
        selection.selectAll(stripChannels)
        changed([.strip, .right])
    }

    public func selectNone() {
        selection.selectNone()
        changed([.strip, .right])
    }

    /// The strip's view: all channels, or one stack's. A channel the view hides drops out of the selection.
    public func show(stripStack: Int?) {
        settings.stripStack = stripStack
        selection.keep(only: stripChannels)
        changed([.strip, .right])
    }

    // MARK: - The pool (Spec 10 §6)

    public func select(media id: String?) {
        selectedMedia = id
        changed([.pool])
    }

    public func setPool(_ change: (inout MediaPool.Filter) -> Void) {
        change(&poolFilter)
        settings.poolSort = poolFilter.sort
        settings.poolKind = poolFilter.kind
        settings.poolFolder = poolFilter.folder
        changed([.pool])
    }

    /// "Double-click writes it live to its drop channel ... asking for a
    /// channel when that is "Ask"." Sends the live write to `channel`, or to
    /// the item's drop channel; returns false when a channel must be asked for.
    @discardableResult
    public func goLive(media id: String, on channel: Int? = nil) -> Bool {
        guard let item = store.media.first(where: { $0.id == id }),
              let target = channel ?? MediaPool.dropChannel(for: item.entry, settings: store.catalog?.settings) else { return false }
        if send(Actions.liveWrite(media: id, channel: target, defaultGrade: item.entry.defaults.grade)) {
            settings.used(media: id)
            changed([.pool])
        }
        return true
    }

    /// A file dropped on a strip cell has come in: "sends the live write when the job's `done` names the item" (Spec 10 §7).
    func goLive(imported id: String, on channel: Int, defaultGrade: Int?) {
        if send(Actions.liveWrite(media: id, channel: channel, defaultGrade: defaultGrade)) { used(media: id) }
    }

    /// The item was used: it leads the collapsed pool's "twenty most recently used items" (Spec 10 §6, "The divider").
    func used(media id: String) {
        settings.used(media: id)
        changed([.pool])
    }

    // MARK: - The view (Spec 10 §4, §7)

    public func change(_ edit: (inout ViewSettings) -> Void) {
        edit(&settings)
        rebuildGrid()
        // Spec 11 §2 — the monitors show show mode's preview stack, "one choice for both modes".
        if mode == .edit { self.editing.settingsChanged() }
        changed([.grid, .left, .right, .strip, .top, .pool, .edit])
    }

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — "the width at which two cells fill a row of the grid as it
    /// stands": the grid says it each time it is laid out; until then nothing holds the size chosen back.
    public private(set) var largestCueWidth = CueTileSize.ceiling

    /// The grid was laid out at a width: the top of the size's range follows it. Not a change of what is shown: the
    /// grid places its own cells.
    public func gridLaidOut(width: Double) {
        largestCueWidth = CueTileSize.largest(gridWidth: width)
    }

    /// "the cells shrink to fit two a row, and the size chosen comes back as the grid widens again": the width the
    /// cells show now.
    public var shownCueWidth: Double { min(settings.cueWidth, largestCueWidth) }

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — "the size slider in the grid's header sets it, from 180 points
    /// to the width at which two cells fill a row of the grid as it stands": the cells are placed again at the new
    /// width, and nothing is built again.
    /// Spec 10 §7 as corrected 2026-12-07 (G-88) — "Choosing one sets the step for both buttons at once, in place";
    /// `view.json` keeps it. A value not in the list, or the step already in force, changes nothing.
    public func setSeekStep(_ ms: Int) {
        guard SeekStep.choices.contains(ms), ms != settings.seekStepMs else { return }
        settings.seekStepMs = ms
        changed([.seekStep])
    }

    public func setCueWidth(_ width: Double) {
        let width = CueTileSize.clamped(width, largest: largestCueWidth)
        guard width != settings.cueWidth else { return }
        settings.cueWidth = width
        changed([.cueSize])
    }

    /// "and so do a pinch on the grid", from the width shown.
    public func pinchCues(by magnification: Double) {
        setCueWidth(CueTileSize.pinched(shownCueWidth, by: magnification, largest: largestCueWidth))
    }

    /// "View ▸ Larger Cues (⌘+, or ⌘= without Shift, ...) and Smaller Cues (⌘−), each a quarter larger or smaller, as
    /// far as the range allows",
    /// from the width shown.
    public func largerCues() { setCueWidth(CueTileSize.larger(shownCueWidth, largest: largestCueWidth)) }
    public func smallerCues() { setCueWidth(CueTileSize.smaller(shownCueWidth, largest: largestCueWidth)) }

    /// Whether Larger Cues and Smaller Cues can step the size further.
    public var canEnlargeCues: Bool { shownCueWidth < largestCueWidth }
    public var canShrinkCues: Bool { shownCueWidth > CueTileSize.least }

    /// A divider moved: the settings change and the regions are placed again, with nothing redrawn.
    public func resize(_ edit: (inout ViewSettings) -> Void) {
        edit(&settings)
        settings.leftColumnWidth = ViewSettings.clampedLeft(settings.leftColumnWidth)
        settings.rightColumnWidth = ViewSettings.clampedRight(settings.rightColumnWidth)
        settings.leftSplit = min(0.8, max(0.2, settings.leftSplit))
        settings.commandLogHeight = CommandLogLayout.clamped(settings.commandLogHeight)
        settings.clampEditSizes()
        changed([.layout])
    }

    // MARK: - The command log (Spec 10 §9 as corrected 2026-12-08, Area 28)

    /// "The search field keeps the lines whose words hold what is typed, case and accents aside ... Escape clears it
    /// (G-145)." Not a view setting: `view.json` keeps the height, whether the log is open and the source filter.
    public private(set) var commandLogSearch = ""

    /// The log's rows as they show now: through the source filter and the search, with the lines they sit under.
    public var commandLogRows: [CommandLogModel.Row] {
        store.commandLog.rows(filter: settings.commandLogFilter, search: commandLogSearch, words: CommandLogWording.searchWords)
    }

    /// "The – button collapses the log to its first row and + opens it again"; "View ▸ Command Log opens and
    /// collapses it (§4)".
    public func setCommandLogOpen(_ open: Bool) {
        guard open != settings.commandLogOpen else { return }
        settings.commandLogOpen = open
        changed([.layout, .commandLog])
    }

    /// "Sources opens a menu of checkable items: Show All, then [the sources], then Notes".
    public func setCommandLogFilter(_ edit: (inout CommandLogFilter) -> Void) {
        var filter = settings.commandLogFilter
        edit(&filter)
        guard filter != settings.commandLogFilter else { return }
        settings.commandLogFilter = filter
        changed([.commandLog])
    }

    public func searchCommandLog(_ text: String) {
        guard text != commandLogSearch else { return }
        commandLogSearch = text
        changed([.commandLog])
    }

    /// Spec 10 §5 and §6, "Show in Library" — the list is shown in the
    /// Library tree: every folder on its way is opened and its row marked,
    /// until the operator next chooses something there. The grid stays on
    /// what it shows (Area 13 reading: showing where a list lives isn't
    /// browsing it).
    public func showInLibrary(list uuid: String) {
        guard let summary = store.catalog?.list(uuid: uuid), !summary.local else { return }
        var open = Set(settings.openFolders)
        var parts: [String] = []
        for part in summary.folder.split(separator: "/") {
            parts.append(String(part))
            open.insert(parts.joined(separator: "/"))
        }
        settings.openFolders = open.sorted()
        librarySearch = ""
        revealedList = uuid
        changed([.left])
    }

    /// The list "Show in Library" last pointed at, marked in the tree.
    public private(set) var revealedList: String?

    /// Spec 10 §4 as corrected 2026-12-07 (G-90) — "View ▸ Reset Layout puts the defaults back for what is layout, and
    /// leaves what the operator chose that isn't ...: the window's frame, the last thing browsed, recently used media,
    /// the run whose restore banner was dismissed, the kept outputs (§9), the seek step (G-90) and the command log's
    /// source filter (Area 28; G-151). It's a UI action, not a command."
    public func resetLayout() {
        // What the operator did, and where the window stands, isn't layout: it stays.
        var fresh = ViewSettings()
        fresh.seekStepMs = settings.seekStepMs
        fresh.commandLogFilter = settings.commandLogFilter
        fresh.recentMedia = settings.recentMedia
        fresh.windowFrame = settings.windowFrame
        fresh.lastBrowsedPlaylist = settings.lastBrowsedPlaylist
        fresh.lastBrowsedList = settings.lastBrowsedList
        fresh.dismissedRestoreRun = settings.dismissedRestoreRun
        fresh.keptOutputs = settings.keptOutputs
        settings = fresh
        poolFilter.sort = settings.poolSort
        poolFilter.kind = settings.poolKind
        poolFilter.folder = settings.poolFolder
        selection.keep(only: stripChannels)
        rebuildGrid()
        changed([.grid, .left, .right, .strip, .top, .pool, .layout, .commandLog])
    }

    /// Spec 10 §4 — the settings `view.json` held at launch take the place
    /// of the defaults. Reading them isn't a change, so nothing is written.
    public func load(settings loaded: ViewSettings) {
        isLoadingSettings = true
        settings = loaded
        isLoadingSettings = false
        poolFilter.sort = loaded.poolSort
        poolFilter.kind = loaded.poolKind
        poolFilter.folder = loaded.poolFolder
        selection.keep(only: stripChannels)
        if store.hasState { browse.connected(live: store.live, lastBrowsed: knownLastBrowsed) }
        holdLists()
        rebuildGrid()
        changed([.grid, .left, .right, .strip, .top, .pool, .layout, .commandLog])
    }

    /// "the window's frame": the window was moved or sized. Nothing is drawn again for it.
    public func windowMoved(to frame: [Double]) {
        guard frame.count == 4, settings.windowFrame != frame else { return }
        settings.windowFrame = frame
    }

    public func dismissFirstLine() {
        firstLineDismissed = true
        changed([.grid])
    }
}
