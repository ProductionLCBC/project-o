// OApp — Spec 10 §9 as corrected 2026-12-08 (Area 28), the command log: the lines the app keeps.

import Foundation
import OCore

/// Spec 10 §9 as corrected 2026-12-08 (Area 28) — one line of the engine's
/// command log as the `commands` topic sends it (Spec 2 §9), a refusal (Spec
/// 2 §8) or a note (Spec 9 §2), read from its event or from the `commands`
/// answer (§3).
public struct CommandLogLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// An executed command.
        case command
        /// A command refused before it ran: "never written", sent only live.
        case refusal
        /// A note of the engine's or a client's.
        case note
    }

    /// Spec 2 §9 — the fire record's `by`, `cue` and `label`.
    public struct Fire: Equatable, Sendable {
        public var by: Int?
        public var cue: Int?
        public var label: String?
    }

    public var kind: Kind
    /// The line's `seq`; a refusal's is "the `seq` of the last line logged before it".
    public var seq: Int
    public var ts: String
    /// Spec 2 §5 — the source's kind, as sent (`ui`, `key`, `osc` ...).
    public var source: String
    /// The macro a line ran inside (Spec 2 §5, `source.macro`).
    public var sourceMacro: Int?
    public var group: String?
    /// The command's `cmd`, when there is a command.
    public var cmd: String?
    /// `macro N`'s number, when the line ran a macro.
    public var macroNumber: Int?
    /// The canonical text; a refusal that didn't parse, what was sent; a note, its words.
    public var text: String
    /// `ok`, `noop`, `stepped`, `blocked` or `rejected`; none for a note.
    public var result: String?
    /// A refusal's reason, `code: message`.
    public var reason: String?
    public var fire: Fire?
    /// A note's `event`.
    public var noteEvent: String?

    public init(kind: Kind, seq: Int, ts: String, source: String, sourceMacro: Int? = nil, group: String? = nil, cmd: String? = nil,
                macroNumber: Int? = nil, text: String, result: String? = nil, reason: String? = nil, fire: Fire? = nil, noteEvent: String? = nil) {
        self.kind = kind
        self.seq = seq
        self.ts = ts
        self.source = source
        self.sourceMacro = sourceMacro
        self.group = group
        self.cmd = cmd
        self.macroNumber = macroNumber
        self.text = text
        self.result = result
        self.reason = reason
        self.fire = fire
        self.noteEvent = noteEvent
    }

    /// One line from its event or its place in the answer; nil when it can't be read (Spec 10 §3: never trusted).
    public init?(_ fields: [String: JSONValue]) {
        guard let seq = fields.integer("seq"), let ts = fields.text("ts"), let source = fields.members("source"),
              let kind = source.text("kind") else { return nil }
        self.seq = seq
        self.ts = ts
        self.source = kind
        sourceMacro = source.integer("macro")
        group = fields.text("group")
        let command = fields.members("command")
        cmd = command?.text("cmd")
        macroNumber = cmd == "macro.run" || cmd == "macro" ? command?.integer("macro") : nil
        result = fields.text("result")
        reason = fields.text("reason")
        if let fire = fields.members("fire") {
            self.fire = Fire(by: fire.integer("by"), cue: fire.integer("cue"), label: fire.text("label"))
        }
        if fields.text("kind") == "note" {
            self.kind = .note
            noteEvent = fields.members("note")?.text("event")
            text = fields.text("text") ?? ""
        } else if fields["kind"] == nil, result == "rejected" {
            // Spec 2 §9 as corrected 2026-12-08 — a refusal goes "without `group`, `kind` or `undo`".
            self.kind = .refusal
            text = fields.text("text") ?? ""
        } else {
            self.kind = .command
            text = fields.text("text") ?? cmd ?? ""
        }
    }

    /// Spec 10 §9, "A burst" — "the same command but for its values (the
    /// same verb and target: `channel 1 gain`, whatever the decibels; for a
    /// message that didn't parse, the same OSC address)". An edit or a media
    /// command folds only with one that says the same.
    public var foldKey: String {
        if text.hasPrefix("/") { return String(text.split(separator: " ", maxSplits: 1).first ?? "") }
        let words = text.split(separator: " ").map(String.init)
        guard let first = words.first else { return text }
        if first == "edit" || first == "media" { return text }
        if words.count >= 3, words[1] == "all" || Int(words[1]) != nil { return words[0..<3].joined(separator: " ") }
        if first == "macro", words.count >= 2 { return words[0..<2].joined(separator: " ") }
        return first
    }
}

/// Spec 10 §9 as corrected 2026-12-08 (Area 28) — "What the app keeps":
/// the lines of the engine's command log from the moment the app connects,
/// each under what ran it, a burst folded into one line, the last 500,
/// across reconnects and new runs of the engine. A value: the store feeds
/// it, and the view reads `rows` through a filter.
public struct CommandLogModel: Equatable, Sendable {
    /// "the app keeps the last 500 lines ... a fold counting as one and a refusal as one, the oldest going first".
    public static let capacity = 500
    /// "and it came within a second of it".
    public static let foldWindowMs: Int64 = 1000

    /// One line as kept: a line, a fold of several, a note, or the mark of a new run.
    public struct Entry: Equatable, Sendable {
        public var id: Int
        public var run: String
        public var line: CommandLogLine
        /// A fold's count: "×84".
        public var count = 1
        /// A fold's first `ts`, for the tooltip's "first and last times".
        public var firstTs: String
        /// The line this one sits under, by id.
        public var parent: Int?
        public var children: [Int] = []
        /// The cue this line fired: "→ cue 3 · Verse 1".
        public var fired: CommandLogLine.Fire?
        /// The run's mark: "Engine started again · 9:20:11".
        public var isMark = false
        /// The fold before its newest line joined it, while that line may still turn out to have lines under it.
        var beforeNewest: Folded?

        struct Folded: Equatable, Sendable {
            var line: CommandLogLine
        }

        /// The line's depth is worked out when rows are made.
        var isTop: Bool { parent == nil }
    }

    private(set) var entries: [Int: Entry] = [:]
    /// The top-level entries, oldest first.
    private(set) var top: [Int] = []
    private var nextID = 1
    /// The run the newest lines belong to.
    public private(set) var run: String?
    /// The run whose lines the app is about to show, after a mark, once the first comes.
    private var markDue = false
    /// This run's lines by `seq`, for `by` and for the answer's merge.
    private var bySeq: [Int: Int] = [:]
    /// The entries of each group seen, newest last, for a macro's lines and a cue's other lines.
    private var byGroup: [String: [Int]] = [:]
    /// The line a cue's group sits under, by group, once its fire record has named it.
    private var groupParent: [String: Int] = [:]
    /// The highest `seq` of this run held. The topic sends lines in the order of the day's file (Spec 2 §9), so one at
    /// or under it is held already.
    private var highestSeq: Int?
    /// From a connection until the `commands` answer: the events that came first, held so the answer is merged with
    /// them by `seq` (Spec 10 §3 as corrected 2026-12-08).
    private var waiting: [CommandLogLine]?

    public init() {}

    /// "312 lines": every line kept, a fold once, a mark not at all.
    public private(set) var count = 0

    /// Whether any line is kept.
    public var isEmpty: Bool { top.isEmpty }

    public func entry(_ id: Int) -> Entry? { entries[id] }

    // MARK: - The connection (Spec 10 §3, "Connecting")

    /// The app connected to the engine of `run` (its `hello`): the lines held stay; another run's come after a mark.
    /// Until the `commands` answer, what arrives is held for the merge.
    public mutating func connected(run newRun: String) {
        if let run, run != newRun, !top.isEmpty { markDue = true }
        if run != newRun {
            bySeq = [:]
            byGroup = [:]
            groupParent = [:]
            highestSeq = nil
        }
        run = newRun
        waiting = []
    }

    /// The connection went before the answer came: what arrived is shown as it came. True when that changed the lines.
    @discardableResult
    public mutating func disconnected() -> Bool {
        flushWaiting()
    }

    /// One `commands` event; true when it changed the lines kept (not while the answer is awaited, nor for one held).
    @discardableResult
    public mutating func received(_ fields: [String: JSONValue]) -> Bool {
        guard let line = CommandLogLine(fields) else { return false }
        if waiting != nil {
            waiting?.append(line)
            return false
        }
        return add(line)
    }

    /// Spec 10 §3 as corrected 2026-12-08 — "The `commands` answer is merged
    /// with the topic's events by `seq` instead: its lines take the place of
    /// the events with the same `seq`, and a refusal that came before it,
    /// which no answer holds, stays after the line whose `seq` it carries."
    /// A refusal of the query, or none, shows what came as it came.
    public mutating func answered(_ answer: [String: JSONValue]?) {
        guard let answer, let lines = answer.items("lines") else {
            flushWaiting()
            return
        }
        let held = waiting ?? []
        waiting = nil
        if let answered = answer.text("run"), answered != run {
            // The answer names another run than the hello: it is the one the lines belong to.
            connected(run: answered)
            waiting = nil
        }
        let answerLines = lines.compactMap { $0.objectValue.flatMap(CommandLogLine.init) }
        let answeredSeqs = Set(answerLines.map(\.seq))
        // The answer's lines, then the held events the answer doesn't hold, in `seq` order (those the app holds
        // already, on a reconnect to the same run, are passed over as they are added), each refusal after the line
        // whose `seq` it carries.
        var merged = answerLines
        for line in held where line.kind != .refusal && !answeredSeqs.contains(line.seq) { merged.append(line) }
        merged.sort { $0.seq < $1.seq }
        for refusal in held where refusal.kind == .refusal {
            let after = merged.lastIndex { $0.kind != .refusal && $0.seq <= refusal.seq } ?? -1
            var place = after + 1
            while place < merged.count, merged[place].kind == .refusal { place += 1 }
            merged.insert(refusal, at: place)
        }
        for line in merged { _ = add(line) }
    }

    @discardableResult
    private mutating func flushWaiting() -> Bool {
        guard let held = waiting else { return false }
        waiting = nil
        var added = false
        for line in held where add(line) { added = true }
        return added
    }

    // MARK: - Adding a line

    /// Spec 10 §9 — each line under what ran it, a burst folded. False for a line held already, or with no run.
    @discardableResult
    public mutating func add(_ line: CommandLogLine) -> Bool {
        guard let run else { return false }
        if line.kind != .refusal {
            // Once: a line the app holds already isn't shown twice.
            if let highestSeq, line.seq <= highestSeq { return false }
            highestSeq = line.seq
        }
        if markDue {
            markDue = false
            let mark = Entry(id: nextID, run: run, line: line, firstTs: line.ts, isMark: true)
            nextID += 1
            entries[mark.id] = mark
            top.append(mark.id)
        }
        let parent = line.kind == .command ? parent(of: line) : nil
        if parent == nil, let folded = foldTarget(for: line), var entry = entries[folded] {
            entry.beforeNewest = Entry.Folded(line: entry.line)
            entry.line = line
            entry.count += 1
            entries[folded] = entry
            if line.kind == .command { bySeq[line.seq] = folded }
            remember(folded, group: line.group)
            return true
        }
        let id = nextID
        nextID += 1
        var entry = Entry(id: id, run: run, line: line, firstTs: line.ts)
        entry.parent = parent
        entries[id] = entry
        count += 1
        if let parent {
            entries[parent]?.children.append(id)
            if let fire = line.fire, fire.by != nil, entries[parent]?.line.seq == fire.by { entries[parent]?.fired = fire }
        } else {
            top.append(id)
        }
        if line.kind == .command { bySeq[line.seq] = id }
        remember(id, group: line.group)
        if let group = line.group, line.fire?.by != nil, let parent { groupParent[group] = parent }
        trim()
        return true
    }

    private mutating func remember(_ id: Int, group: String?) {
        guard let group else { return }
        var ids = byGroup[group] ?? []
        if ids.last != id { ids.append(id) }
        byGroup[group] = ids
    }

    /// Spec 10 §9, "Under what ran it" — "A fired cue's lines sit under the
    /// line that fired it, found by its fire record's `by` ... A macro's
    /// lines sit under the line that ran it: the nearest `macro N` line
    /// before them in their group whose number is the one they carry."
    private mutating func parent(of line: CommandLogLine) -> Int? {
        if let by = line.fire?.by, let id = bySeq[by] { return split(id, at: by) }
        if let number = line.sourceMacro, let group = line.group,
           let id = byGroup[group]?.last(where: { entries[$0]?.line.macroNumber == number && entries[$0]?.line.kind == .command }) {
            return split(id, at: entries[id]?.line.seq)
        }
        if let group = line.group, let id = groupParent[group], entries[id] != nil { return id }
        return nil
    }

    /// A line folded into the one before it turns out to have lines under it: it leaves the fold, which goes back to
    /// what it was, and stands on its own after it (Spec 10 §9: a fold's lines "have no lines under them").
    private mutating func split(_ id: Int, at seq: Int?) -> Int? {
        guard var entry = entries[id] else { return nil }
        guard entry.count > 1, let seq, entry.line.seq == seq, let before = entry.beforeNewest else { return id }
        let newest = entry.line
        entry.line = before.line
        entry.count -= 1
        entry.beforeNewest = nil
        entries[id] = entry
        let own = nextID
        nextID += 1
        entries[own] = Entry(id: own, run: entry.run, line: newest, firstTs: newest.ts)
        count += 1
        if let place = top.firstIndex(of: id) { top.insert(own, at: place + 1) } else { top.append(own) }
        bySeq[seq] = own
        if let group = newest.group { remember(own, group: group) }
        return own
    }

    /// Spec 10 §9, "A burst" — "A line folds into the one shown before it
    /// when both sit under no other line, have no lines under them, and have
    /// the same source, the same command but for its values ... and the same
    /// result, a refusal the same reason, and it came within a second of it."
    private func foldTarget(for line: CommandLogLine) -> Int? {
        guard line.kind != .note, let last = top.last, let before = entries[last], !before.isMark, before.children.isEmpty,
              before.line.kind == line.kind, before.line.source == line.source, before.line.foldKey == line.foldKey,
              before.line.result == line.result, before.line.reason == line.reason,
              let then = LogClock.milliseconds(before.line.ts), let now = LogClock.milliseconds(line.ts),
              now - then <= Self.foldWindowMs, now >= then else { return nil }
        return last
    }

    /// "the oldest going first": whole lines, with the lines under them.
    private mutating func trim() {
        while count > Self.capacity, let first = top.first {
            top.removeFirst()
            remove(first)
        }
        while let first = top.first, entries[first]?.isMark == true, top.count > 1, let next = top.dropFirst().first, entries[next]?.isMark == true {
            top.removeFirst()
            entries[first] = nil
        }
    }

    private mutating func remove(_ id: Int) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if !entry.isMark { count -= 1 }
        for child in entry.children { remove(child) }
        if entry.line.kind == .command, bySeq[entry.line.seq] == id { bySeq[entry.line.seq] = nil }
        if let group = entry.line.group {
            byGroup[group]?.removeAll { $0 == id }
            if byGroup[group]?.isEmpty == true { byGroup[group] = nil }
            if groupParent[group] == id { groupParent[group] = nil }
        }
    }

    // MARK: - Rows (Spec 10 §9, "The filter and the search")

    /// One row as the log shows it.
    public struct Row: Equatable, Sendable {
        public var id: Int
        public var depth: Int
        /// "drawn dim": shown only for a line under it, its own source unchecked or its words not searched for.
        public var isContext: Bool
        public var entry: Entry
    }

    /// The rows shown through `filter` and `search`, in order: each kept line whose source is checked and whose words
    /// hold the search, "together with the lines it sits under, drawn dim".
    public func rows(filter: CommandLogFilter, search: String = "", words: (Entry, Int) -> String = { entry, _ in entry.line.text }) -> [Row] {
        let query = CommandLogModel.searchForm(search.trimmingCharacters(in: .whitespacesAndNewlines))
        var out: [Row] = []
        func walk(_ id: Int, depth: Int, into rows: inout [Row]) -> Bool {
            guard let entry = entries[id] else { return false }
            let own = filter.shows(entry.line) && (query.isEmpty || CommandLogModel.searchForm(words(entry, depth)).contains(query))
            var under: [Row] = []
            var any = false
            for child in entry.children where walk(child, depth: depth + 1, into: &under) { any = true }
            guard own || any else { return false }
            rows.append(Row(id: id, depth: depth, isContext: !own, entry: entry))
            rows.append(contentsOf: under)
            return true
        }
        for id in top {
            guard let entry = entries[id] else { continue }
            if entry.isMark {
                out.append(Row(id: id, depth: 0, isContext: false, entry: entry))
            } else {
                _ = walk(id, depth: 0, into: &out)
            }
        }
        // A mark with nothing shown after it, or two together, says nothing.
        var shown: [Row] = []
        for row in out {
            if row.entry.isMark, shown.last?.entry.isMark == true { shown.removeLast() }
            shown.append(row)
        }
        if shown.last?.entry.isMark == true { shown.removeLast() }
        if shown.first?.entry.isMark == true { shown.removeFirst() }
        return shown
    }

    /// "case and accents aside".
    public static func searchForm(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Spec 10 §9 as corrected 2026-12-08 — "Sources opens a menu of checkable
/// items: Show All, then Cue, Macro, Key, OSC, API, Command Bar, App, Auto,
/// Startup and Shutdown, Restore and Engine, then Notes; every source
/// checked at first, Notes not." `view.json` keeps it (§4).
public struct CommandLogFilter: Equatable, Sendable, Codable {
    /// Sources' items in the menu's order, by the source each stands for; `startup` stands for `shutdown` too.
    public static let items: [String] = ["cue", "macro", "key", "osc", "api", "commandbar", "ui", "scheduler", "startup", "restore", "engine"]

    /// The items unchecked; every other is shown.
    public var hidden: Set<String>
    public var notes: Bool

    public init(hidden: Set<String> = [], notes: Bool = false) {
        self.hidden = hidden
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case hidden, notes
    }

    /// Spec 10 §4 — what doesn't read keeps its default.
    public init(from decoder: Decoder) throws {
        self.init()
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        if let hidden = try? c.decodeIfPresent([String].self, forKey: .hidden) { self.hidden = Set(hidden) }
        if let notes = try? c.decodeIfPresent(Bool.self, forKey: .notes) { self.notes = notes }
    }

    /// The unchecked items in order, so the file says the same each time it is written.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hidden.sorted(), forKey: .hidden)
        try c.encode(notes, forKey: .notes)
    }

    /// The item a source is checked under.
    public static func item(of source: String) -> String {
        source == "shutdown" ? "startup" : source
    }

    public var showsEverySource: Bool { Self.items.allSatisfy { !hidden.contains($0) } }
    public var checked: [String] { Self.items.filter { !hidden.contains($0) } }

    public func isChecked(_ item: String) -> Bool { !hidden.contains(item) }

    /// "A line shows when its source is checked"; a note only with Notes checked. A source the menu has no item for
    /// (MIDI, Stream Deck, the timeline, before they get their words) always shows.
    public func shows(_ line: CommandLogLine) -> Bool {
        if line.kind == .note { return notes }
        let item = Self.item(of: line.source)
        return !Self.items.contains(item) || !hidden.contains(item)
    }

    public mutating func toggle(_ item: String) {
        if hidden.contains(item) { hidden.remove(item) } else { hidden.insert(item) }
    }

    /// "Show All".
    public mutating func showAll() {
        hidden = []
    }
}

/// The time of a line's `ts` ("2026-10-26T09:14:03.482-04:00", Spec 2 §9).
public enum LogClock {
    /// Formatters are not `Sendable`; `lock` guards every use.
    private nonisolated(unsafe) static let formats: [ISO8601DateFormatter] = {
        let withMs = ISO8601DateFormatter()
        withMs.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return [withMs, plain]
    }()
    private static let lock = NSLock()

    public static func date(_ ts: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        for format in formats { if let date = format.date(from: ts) { return date } }
        return nil
    }

    /// Milliseconds since 1970, for the fold's second: read as the saving schedule reads a stamp (`CivilTime`), with
    /// no formatter and no lock, as a fader's thirty lines a second each ask it twice.
    public static func milliseconds(_ ts: String) -> Int64? {
        CivilTime.milliseconds(ts)
    }
}
