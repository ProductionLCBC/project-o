// OApp — Spec 10 §3, "Connecting": one connection's conversation with the engine.

import Foundation
import OCore

/// Spec 10 §3, "Connecting" — "The app subscribes to every topic below that
/// it uses, then asks for `state`, `catalog` and `media` (queries, below).
/// ... After each `library` event (Spec 5 §2), the app asks again for the
/// documents the event names that it holds."
///
/// One session is one connection that has said `hello`. It gives each
/// request's reply back to whoever asked, feeds the store, and asks again
/// when the library changes. It lives on the main thread; the connection's
/// own thread hands it each message in order (`receive`).
@MainActor
public final class EngineSession {
    /// Spec 10 §3 — the topics the app uses, and `commands`, the command
    /// log's lines (§9, Area 28), which also gives a live change its source
    /// for the announcements of §15 (Area 13 reading: the `live` event
    /// carries none).
    public static let topics = ["live", "channels", "outputs", "audio", "popups", "timers", "library", "media", "history", "saving",
                                "thumbnails", "engine", "devices", "metrics", "commands"]

    public let hello: Hello
    private let link: EngineLink
    private let store: ShowStore
    private let clock: any AppClock
    private var waiting: [Int: (Reply?) -> Void] = [:]
    private var open = true
    /// The queries in flight that a library change wants asked again once they answer, so a burst of edits costs
    /// one more query and not one each.
    private var asking: Set<String> = []
    private var askAgain: Set<String> = []
    /// The lists the app wants held whole, by uuid.
    private var held: Set<String> = []
    private var momentToken: Int?

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — while the grid shows changes-only pictures, "The grid asks
    /// `thumbnails` for it with `changes` (§3) beside the full one, for the same lists and after the same `library`
    /// events, and keeps asking for the full one as before". Turned on, every held list's are asked for.
    public var changesOnly = false {
        didSet {
            guard changesOnly, !oldValue, open else { return }
            for uuid in held.sorted() { askThumbnails(uuid, changes: true) }
        }
    }

    /// Called once, when the connection has gone.
    public var onClosed: (() -> Void)?
    /// Spec 10 §2 as corrected 2026-12-08 (Area 28) — "On `crash` from the engine ... the app aborts at once on its
    /// main thread". The supervisor's seam, so a test sees the abort asked for without the test ending.
    public var onCrash: (() -> Void)?
    /// Called with each line that couldn't be read, for the log.
    public var onUnknown: ((String) -> Void)?

    public init(link: EngineLink, hello: Hello, store: ShowStore, clock: any AppClock) {
        self.link = link
        self.hello = hello
        self.store = store
        self.clock = clock
    }

    /// Whether requests still go anywhere.
    public var isOpen: Bool { open }

    // MARK: - Starting

    /// Spec 10 §3 — subscribes, then asks for `state`, `catalog`, `media` and `commands` (`commands` added 2026-12-08
    /// for Area 28: "At connect it asks the `commands` query (§3) and merges the answer by `seq`", §9).
    public func start() {
        store.connected(hello)
        momentToken = store.observeMoments { [weak self] moment in
            if case .library(let event) = moment { self?.libraryChanged(event) }
        }
        send(.subscribe(Self.topics))
        ask("state")
        ask("catalog")
        ask("media")
        send(.query("commands")) { [weak self] reply in self?.store.apply(commands: reply?.answer) }
    }

    // MARK: - Sending

    /// Sends a request. `completion` is called on the main thread with its
    /// reply, or with nil when the connection closed first. Spec 10 §1 —
    /// "Nothing is queued to send later": once the connection has gone, the
    /// request goes nowhere and `completion` is called with nil at once.
    @discardableResult
    public func send(_ request: EngineRequest, completion: ((Reply?) -> Void)? = nil) -> Int? {
        guard open else {
            completion?(nil)
            return nil
        }
        let id = link.send(request)
        if let completion { waiting[id] = completion }
        return id
    }

    /// Closes the connection from this side.
    public func close() {
        link.close()
    }

    // MARK: - Receiving

    /// One message from the engine, in the order it arrived.
    public func receive(_ incoming: Incoming) {
        switch incoming {
        case .hello:
            // A second hello means nothing new: the session was made from the first.
            break
        case .reply(let id, let reply):
            waiting.removeValue(forKey: id)?(reply)
        case .event(let topic, let fields):
            store.apply(event: topic, fields, now: clock.now)
        case .unknown(let what):
            onUnknown?(what)
        case .crash:
            onCrash?()
        case .closed:
            guard open else { return }
            open = false
            if let momentToken { store.stopObserving(momentToken) }
            let unanswered = waiting
            waiting = [:]
            for key in unanswered.keys.sorted() { unanswered[key]?(nil) }
            store.disconnected()
            onClosed?()
        }
    }

    // MARK: - Queries the store is fed from

    /// Asks one of the queries whose answer the store keeps: `state`,
    /// `catalog`, `media`, or `list` and `thumbnails` for a list by its
    /// uuid. While the same question is in flight, a second asking waits and
    /// is asked once when the first answers.
    private func ask(_ what: String, list uuid: String? = nil, local: Bool = false, changes: Bool = false) {
        let key = (uuid.map { "\(what) \($0)" } ?? what) + (changes ? " changes" : "")
        guard !asking.contains(key) else {
            askAgain.insert(key)
            return
        }
        asking.insert(key)
        var fields: [String: JSONValue] = [:]
        if let uuid { fields[local ? "local" : "listUuid"] = .string(uuid) }
        if changes { fields["changes"] = .bool(true) }
        send(.query(what, fields)) { [weak self] reply in
            guard let self else { return }
            self.asking.remove(key)
            if let answer = reply?.answer {
                switch what {
                case "state": self.store.apply(state: answer, now: self.clock.now)
                case "catalog": self.store.apply(catalog: answer)
                case "media": self.store.apply(media: answer)
                case "list": self.store.apply(list: answer)
                case "thumbnails": if let uuid { self.store.apply(thumbnails: answer, list: uuid) }
                default: break
                }
            } else if what == "list", let uuid, reply != nil {
                // The list has gone from the library: the app holds it no longer.
                self.store.drop(list: uuid)
            }
            if self.askAgain.remove(key) != nil, self.open { self.ask(what, list: uuid, local: local, changes: changes) }
        }
    }

    /// A list's thumbnails of one kind (Spec 10 §6): the full ones, or the changes-only ones while the grid shows them.
    private func askThumbnails(_ uuid: String, changes: Bool = false) {
        ask("thumbnails", list: uuid, local: store.catalog?.list(uuid: uuid)?.local ?? false, changes: changes)
    }

    /// A list's thumbnails of each kind the grid wants: the full ones always, and the changes-only ones while they show.
    private func askEveryThumbnail(_ uuid: String) {
        askThumbnails(uuid)
        if changesOnly { askThumbnails(uuid, changes: true) }
    }

    /// Spec 10 §3 (Area 13 reading) — the lists the app holds whole are
    /// those of what the grid browses and of what is live. Asks for the ones
    /// newly wanted, with their thumbnails (Spec 10 §6: "The grid asks
    /// `thumbnails` for each list it shows"), and lets the others go.
    public func hold(lists wanted: Set<String>) {
        let dropped = held.subtracting(wanted)
        let added = wanted.subtracting(held)
        held = wanted
        for uuid in dropped.sorted() { store.drop(list: uuid) }
        for uuid in added.sorted() { askList(uuid) }
    }

    private func askList(_ uuid: String) {
        let local = store.catalog?.list(uuid: uuid)?.local ?? false
        ask("list", list: uuid, local: local)
        askEveryThumbnail(uuid)
    }

    /// Spec 10 §3 — "After each `library` event (Spec 5 §2), the app asks
    /// again for the documents the event names that it holds." The catalog
    /// holds every summary and title, so it is asked again each time; a held
    /// list is asked again when the event names it or one of its cues; the
    /// media when the event names media. Spec 10 §6 as corrected 2026-12-05
    /// (Area 20) — thumbnails asked again "for a list the event names, or a
    /// cue of it, that list's; for a change to what draws a cue without
    /// naming one (a preset, a grade, a channel, a stack, a text style or
    /// media), every list it holds; for playlists, items, folders and
    /// `library.json`, none" (`library.json` added 2026-12-07 for Area 25: a
    /// name's section color, which the catalog carries and no thumbnail draws).
    /// Anything else the event names (a machine setting, a macro) counts as
    /// drawing every cue, so nothing that redraws them is missed.
    private func libraryChanged(_ event: LibraryChangeEvent) {
        ask("catalog")
        var lists: Set<String> = []
        var media = event.cause == "media"
        var drawn: Set<String> = []
        var everyList = false
        for change in event.changed {
            switch change.object {
            case "list", "cue":
                if let uuid = change.address.text("listUuid"), held.contains(uuid) {
                    lists.insert(uuid)
                    drawn.insert(uuid)
                }
            case "media":
                media = true
                everyList = true
            case "playlist", "item", "folder", "library":
                break
            default:
                everyList = true
            }
        }
        // A restore or a file arriving can change anything it doesn't name one by one.
        if event.cause == "restore" || event.cause == "file" {
            lists = held
            media = true
            everyList = true
        }
        for uuid in lists.sorted() { ask("list", list: uuid, local: store.catalog?.list(uuid: uuid)?.local ?? false) }
        if media { ask("media") }
        // As corrected 2026-12-06 (Area 24) — the changes-only ones too, while the grid shows them.
        for uuid in (everyList ? held : drawn).sorted() { askEveryThumbnail(uuid) }
    }
}
