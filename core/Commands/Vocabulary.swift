// OCore — Spec 2 §3, the v1 vocabulary table as data.

/// Spec 2 §3 — the Lock column: "*blocked* means the command is refused when
/// its source is a cue or a timeline and runs from any other source; *passes*
/// means lock never applies." A macro passes; its inner commands are judged
/// on their own.
public enum LockClass: String, Equatable, Sendable {
    case blocked
    case passes
}

/// Spec 2 §3 — the Undo column: "*runtime* commands snapshot channel state
/// before they run (undo restores it, from v1.5), *none* are logged but not
/// undoable." Spec 2 §9 — edit entries are the editing spec's; a macro's own
/// line is `none`, its inner commands carry their own class.
public enum UndoClass: String, Codable, Equatable, Sendable {
    case runtime
    case none
    case edit
}

/// Spec 2 §9 as Spec 9 §9 corrected it — "`kind` is `runtime`, `edit` or
/// `note` (Spec 9 §2)". A command's line is `runtime` or `edit`; `note` is
/// the kind of a note line (`LogNote`).
public enum LogKind: String, Codable, Equatable, Sendable {
    case runtime
    case edit
    case note
}

/// One row of the Spec 2 §3 table: the text skeleton (target word, number,
/// verb, arguments in order), the object name, the lock and undo classes.
/// The parser, the printer and the OSC mapping all read it, so the three
/// cannot disagree.
struct VocabularyRow: Sendable {
    /// Spec 2 §2 — `target [number]`: none, a positive integer, or a channel,
    /// stack (for `blackout`) or audio-output number that may be the word
    /// `all` (Spec 2 §3).
    enum Number: Sendable {
        case none
        case int(String)
        case target(String)

        var key: String? {
            switch self {
            case .none: return nil
            case .int(let key), .target(let key): return key
            }
        }
    }

    /// The verb word: fixed, the value of a keyword field (`play`, `skip`),
    /// or `lock`/`unlock` from a boolean field.
    enum Verb: Sendable {
        case none
        case word(String)
        case fromKey(String, [String])
        case lock(String)

        var isNone: Bool {
            if case .none = self { return true }
            return false
        }
    }

    /// Spec 2 §2 — `argument := integer | decimal | duration | string | ref |
    /// keyword | hash | json`.
    enum Kind: Sendable {
        /// Spec 2 §2 — "hash: `sha256:` and the hex, abbreviated to its first
        /// 12 hex characters in the command bar as in a ref", expanded on
        /// parse and printed in full.
        case hash
        /// Spec 2 §2 — "json: a JSON object or array: a structured value
        /// (Spec 5 §4) or a recorded inverse (Spec 8 §2)". The object's
        /// members are the command object's own keys, from `keys`; it prints
        /// as one canonical line when any of them is present, and may be left
        /// out when `optional`.
        case body([String], optional: Bool)
        case int
        case decimal
        case duration(DurationText.Style)
        case optionalDuration(DurationText.Style)
        case string
        case optionalString
        case keyword([String])
        /// `[clearafter SECONDS]`: a keyword then whole or decimal seconds, stored as ms.
        case optionalKeywordSeconds(String)
        /// Spec 2 §3 as corrected 2026-12-08 (Area 27) — `[transition R [DURATION]]` on a clear and on `end clear`: the
        /// word `transition`, a transition's number and an optional duration, stored as `{ref, ms}` with no scope.
        case clearTransition
        /// Spec 2 §3 as corrected 2026-12-08 (Area 27) — `[offset DURATION]`: a keyword then a duration, stored as ms
        /// and printed in the style given (an end action's offset, seconds with a decimal point; Spec 2 §4).
        case optionalKeywordDuration(String, DurationText.Style)
        /// Spec 2 §3 as Spec 6 §10 corrected it — `timer N set DURATION [up]`:
        /// a bare keyword that sets a boolean, written to the object only when
        /// true (Spec 1 §5) and sent over OSC as `s:"up"` (Spec 2 §6).
        case flag(String)
        /// Spec 9 §6 — `system restore list N version V`: a word of the form
        /// itself, read and printed in place and kept in no field.
        case word(String)
        /// Spec 2 §2 — `write CONTENT [riders]`, parsed and printed by hand.
        case write
        /// Spec 5 §4 — `edit OBJECT ADDRESS [VERB] [ARGUMENTS]`.
        case edit
    }

    struct Arg: Sendable {
        let key: String
        let kind: Kind

        init(_ key: String, _ kind: Kind) {
            self.key = key
            self.kind = kind
        }
    }

    let cmd: String
    let target: String
    let number: Number
    let verb: Verb
    /// Spec 9 §6 — `system restore list …` and `system restore snapshot …`:
    /// two commands under one verb, told apart by the word after it. That
    /// word is part of the text form and of the one string the command
    /// travels as over OSC (Spec 2 §6, `/o/system/restore`), never of the
    /// address.
    let subverb: String?
    let args: [Arg]
    let lock: LockClass
    let undo: UndoClass
    /// Spec 3 §3 rule 2 — a standalone attribute command is always tracked;
    /// the §2 examples' trailing `track` is accepted and never printed.
    let standaloneAttribute: Bool

    init(_ cmd: String, target: String, number: Number = .none, verb: Verb = .none, subverb: String? = nil, args: [Arg] = [],
         lock: LockClass, undo: UndoClass, standaloneAttribute: Bool = false) {
        self.cmd = cmd
        self.target = target
        self.number = number
        self.verb = verb
        self.subverb = subverb
        self.args = args
        self.lock = lock
        self.undo = undo
        self.standaloneAttribute = standaloneAttribute
    }

    var hasNumber: Bool { number.key != nil }
    var hasVerb: Bool { !verb.isNone }

    /// Spec 2 §6 — a write, an edit and a restore go over OSC as one string,
    /// "the rest of the command", and never as typed arguments.
    /// Spec 2 §6 as corrected 2026-12-08 (Area 28) — a form with a word of its
    /// own (`system hang engine`, `/o/system/hang` `s:"engine"`) travels as
    /// the rest of its text form too.
    var travelsAsText: Bool { isSpecial || subverb != nil || args.contains { if case .word = $0.kind { return true } else { return false } } }

    /// Spec 2 §3 — whether this row's number may be the word `all`.
    var takesAll: Bool {
        if case .target = number { return true }
        return false
    }

    /// The write and edit forms have their own parser and printer.
    var isSpecial: Bool {
        switch args.first?.kind {
        case .write?, .edit?: return true
        default: return false
        }
    }

    /// How many words of the text form make the OSC address (Spec 2 §6).
    var addressWordCount: Int {
        1 + (hasNumber ? 1 : 0) + (hasVerb ? 1 : 0)
    }

    /// Spec 2 §6 as corrected 2026-12-08 (Area 27) — a clear's transition and an end action's offset are keyword groups
    /// (`transition 2 5.0`, `offset 5.0`): a command that has one travels as one string, the rest of its text form
    /// (`/o/channel/2/end` `s:"clear transition 2 5.0 offset 5.0"`), as a write does.
    func travelsAsText(_ object: [String: JSONValue]) -> Bool {
        if travelsAsText { return true }
        return args.contains { arg in
            switch arg.kind {
            case .clearTransition, .optionalKeywordDuration: return object[arg.key] != nil
            default: return false
            }
        }
    }
}

/// Spec 2 §3 — the complete runtime vocabulary for v1, one row per object.
enum Vocabulary {
    typealias Arg = VocabularyRow.Arg

    static let onOffToggle = ["on", "off", "toggle"]

    static let rows: [VocabularyRow] = [
        // Channels
        VocabularyRow("channel.write", target: "channel", number: .target("channel"), verb: .word("write"),
                      args: [Arg("content", .write)], lock: .blocked, undo: .runtime),
        // Spec 2 §3 as corrected 2026-12-08 (Area 27) — `channel N clear [transition R [DURATION]]`.
        VocabularyRow("channel.clear", target: "channel", number: .target("channel"), verb: .word("clear"),
                      args: [Arg("transition", .clearTransition)], lock: .blocked, undo: .runtime),
        VocabularyRow("channel.reset", target: "channel", number: .target("channel"), verb: .word("reset"), lock: .passes, undo: .runtime),
        VocabularyRow("channel.transition", target: "channel", number: .target("channel"), verb: .word("transition"),
                      args: [Arg("ref", .int), Arg("ms", .optionalDuration(.seconds))], lock: .blocked, undo: .runtime, standaloneAttribute: true),
        VocabularyRow("channel.audioTransition", target: "channel", number: .target("channel"), verb: .word("audiotransition"),
                      args: [Arg("ref", .int), Arg("ms", .optionalDuration(.seconds))], lock: .blocked, undo: .runtime, standaloneAttribute: true),
        VocabularyRow("channel.grade", target: "channel", number: .target("channel"), verb: .word("grade"),
                      args: [Arg("ref", .int), Arg("ms", .optionalDuration(.seconds))], lock: .blocked, undo: .runtime, standaloneAttribute: true),
        VocabularyRow("channel.gain", target: "channel", number: .target("channel"), verb: .word("gain"),
                      args: [Arg("db", .decimal)], lock: .blocked, undo: .runtime, standaloneAttribute: true),
        VocabularyRow("channel.transport", target: "channel", number: .target("channel"),
                      verb: .fromKey("mode", ["play", "pause", "stop"]), lock: .passes, undo: .runtime),
        // Spec 2 §3 as corrected 2026-11-30 — "`channel N seek DURATION` ... passes ... runtime"; a position in media
        // prints clock style (`DurationText`).
        VocabularyRow("channel.seek", target: "channel", number: .target("channel"), verb: .word("seek"),
                      args: [Arg("ms", .duration(.clock))], lock: .passes, undo: .runtime),
        // Spec 2 §3 as corrected 2026-12-08 (Area 27) — `channel N end loop`, `hold`, `clear [transition R [DURATION]]
        // [offset DURATION]`; the offset prints as seconds with a decimal point (Spec 2 §4, G-128).
        VocabularyRow("channel.endBehavior", target: "channel", number: .target("channel"), verb: .word("end"),
                      args: [Arg("mode", .keyword(["loop", "hold", "clear"])), Arg("transition", .clearTransition),
                             Arg("offsetMs", .optionalKeywordDuration("offset", .seconds))], lock: .passes, undo: .runtime),
        VocabularyRow("channel.lock", target: "channel", number: .target("channel"), verb: .lock("locked"), lock: .passes, undo: .none),
        VocabularyRow("channel.freeze", target: "channel", number: .target("channel"), verb: .word("freeze"),
                      args: [Arg("state", .keyword(onOffToggle))], lock: .passes, undo: .runtime),
        VocabularyRow("channel.track", target: "channel", number: .target("channel"),
                      verb: .fromKey("direction", ["skip", "back"]), lock: .passes, undo: .runtime),
        VocabularyRow("channel.build", target: "channel", number: .target("channel"), verb: .word("build"),
                      args: [Arg("build", .int)], lock: .passes, undo: .runtime),
        // Stacks and outputs
        VocabularyRow("output.stack", target: "output", number: .int("output"), verb: .word("stack"),
                      args: [Arg("stack", .int)], lock: .passes, undo: .runtime),
        VocabularyRow("stack.blackout", target: "stack", number: .target("stack"), verb: .word("blackout"),
                      args: [Arg("state", .keyword(onOffToggle))], lock: .passes, undo: .runtime),
        VocabularyRow("stack.mute", target: "stack", number: .int("stack"), verb: .word("mute"),
                      args: [Arg("channel", .int), Arg("state", .keyword(onOffToggle))], lock: .passes, undo: .runtime),
        // Playlist and library navigation
        VocabularyRow("playlist.next", target: "next", lock: .passes, undo: .runtime),
        VocabularyRow("playlist.previous", target: "previous", lock: .passes, undo: .runtime),
        // Spec 2 §6 — `cue 7` is `/o/cue` `i:7`: the number is an argument, not an address part.
        // Spec 2 §3 — `[state]` (Spec 3 §5, "Firing with `state`"), a word at the end as a timer's `up` is.
        VocabularyRow("playlist.cue", target: "cue", args: [Arg("cue", .int), Arg("state", .flag("state"))], lock: .passes, undo: .runtime),
        VocabularyRow("playlist.goto", target: "item", number: .int("item"), verb: .word("cue"),
                      args: [Arg("cue", .int), Arg("state", .flag("state"))], lock: .passes, undo: .runtime),
        VocabularyRow("playlist.section", target: "item", number: .int("item"), verb: .word("section"),
                      args: [Arg("section", .string)], lock: .passes, undo: .runtime),
        VocabularyRow("list.goto", target: "list", number: .int("list"), verb: .word("cue"),
                      args: [Arg("cue", .int), Arg("state", .flag("state"))], lock: .passes, undo: .runtime),
        // Spec 7 §3 — "Spec 2 §3 loses its `[DATE]` argument."
        VocabularyRow("playlist.load", target: "playlist", args: [Arg("title", .string)], lock: .passes, undo: .none),
        // Spec 2 §3, Spec 7 §4 — `disarm`, `/o/disarm`.
        VocabularyRow("playlist.disarm", target: "disarm", lock: .passes, undo: .none),
        // Timers, popups and audio
        VocabularyRow("timer.set", target: "timer", number: .int("timer"), verb: .word("set"),
                      args: [Arg("ms", .duration(.clock)), Arg("up", .flag("up"))], lock: .passes, undo: .none),
        VocabularyRow("timer.start", target: "timer", number: .int("timer"), verb: .word("start"), lock: .passes, undo: .none),
        VocabularyRow("timer.pause", target: "timer", number: .int("timer"), verb: .word("pause"), lock: .passes, undo: .none),
        VocabularyRow("timer.reset", target: "timer", number: .int("timer"), verb: .word("reset"), lock: .passes, undo: .none),
        VocabularyRow("popup.set", target: "popup", number: .int("popup"), verb: .word("set"),
                      args: [Arg("text", .string), Arg("clearAfterMs", .optionalKeywordSeconds("clearafter"))], lock: .passes, undo: .runtime),
        VocabularyRow("popup.clear", target: "popup", number: .int("popup"), verb: .word("clear"), lock: .passes, undo: .runtime),
        VocabularyRow("audio.mute", target: "audio", number: .target("audio"), verb: .word("mute"),
                      args: [Arg("state", .keyword(onOffToggle))], lock: .passes, undo: .runtime),
        // Macros, history and system
        VocabularyRow("macro.run", target: "macro", number: .int("macro"), lock: .passes, undo: .none),
        VocabularyRow("history.undo", target: "undo", lock: .passes, undo: .none),
        VocabularyRow("history.redo", target: "redo", lock: .passes, undo: .none),
        VocabularyRow("history.jump", target: "history", verb: .word("jump"), args: [Arg("position", .int)], lock: .passes, undo: .none),
        VocabularyRow("system.clearAll", target: "system", verb: .word("clearall"), lock: .passes, undo: .runtime),
        VocabularyRow("system.preflight", target: "system", verb: .word("preflight"), lock: .passes, undo: .none),
        VocabularyRow("system.snapshot", target: "system", verb: .word("snapshot"), lock: .passes, undo: .none),
        // Spec 2 §3 as corrected 2026-12-08 (Area 28) — the crash commands, lock `passes`, undo `none`.
        VocabularyRow("system.crash", target: "system", verb: .word("crash"), args: [Arg("target", .keyword(["engine", "app"]))],
                      lock: .passes, undo: .none),
        VocabularyRow("system.hang", target: "system", verb: .word("hang"), args: [Arg("", .word("engine"))], lock: .passes, undo: .none),
        // Spec 2 §3 as Spec 9 §9 corrected it — the restore commands of Spec 9 §6, lock `passes`, undo `edit`.
        VocabularyRow("system.restoreList", target: "system", verb: .word("restore"), subverb: "list",
                      args: [Arg("list", .int), Arg("", .word("version")), Arg("version", .int)], lock: .passes, undo: .edit),
        VocabularyRow("system.restoreSnapshot", target: "system", verb: .word("restore"), subverb: "snapshot",
                      args: [Arg("id", .string)], lock: .passes, undo: .edit),
        // Spec 2 §3 as Spec 8 §2 corrected it — the media commands. "Channel lock
        // doesn't apply to any of them, so Spec 2's lock column reads `passes`."
        VocabularyRow("media.import", target: "media", verb: .word("import"), args: [Arg("path", .string)], lock: .passes, undo: .none),
        VocabularyRow("media.rebuild", target: "media", verb: .word("rebuild"), lock: .passes, undo: .none),
        VocabularyRow("media.replace", target: "media", verb: .word("replace"),
                      args: [Arg("old", .hash), Arg("new", .hash), Arg("", .body(MediaReplaceRecord.keys, optional: true))],
                      lock: .passes, undo: .edit),
        VocabularyRow("media.delete", target: "media", verb: .word("delete"),
                      args: [Arg("id", .hash), Arg("", .body(["files"], optional: true))], lock: .passes, undo: .edit),
        VocabularyRow("media.undelete", target: "media", verb: .word("undelete"),
                      args: [Arg("id", .hash), Arg("", .body(["files"], optional: false))], lock: .passes, undo: .edit),
        VocabularyRow("media.unreplace", target: "media", verb: .word("unreplace"),
                      args: [Arg("old", .hash), Arg("new", .hash), Arg("", .body(MediaReplaceRecord.keys, optional: false))],
                      lock: .passes, undo: .edit),
    ]
    // Spec 5 §4 — the edit family: "`cmd` is `edit.` plus the verb", every
    // one an edit command (undo class `edit`), with its own parser and printer.
    + EditAction.commandNames.map { VocabularyRow($0, target: "edit", args: [Arg("", .edit)], lock: .passes, undo: .edit) }

    static let byCmd: [String: VocabularyRow] = Dictionary(uniqueKeysWithValues: rows.map { ($0.cmd, $0) })
    static let byTarget: [String: [VocabularyRow]] = Dictionary(grouping: rows, by: \.target)
    static let targets: Set<String> = Set(rows.map(\.target))

    static func row(cmd: String) -> VocabularyRow? {
        byCmd[cmd]
    }

    static func rows(target: String) -> [VocabularyRow] {
        byTarget[target] ?? []
    }

    /// Spec 2 §3 — whether any row of a target takes the word `all`; the
    /// row the verb names decides for itself once it is known.
    static func takesAll(target: String) -> Bool {
        rows(target: target).contains(where: \.takesAll)
    }

    /// Spec 2 §4 — short forms: "`ch` for `channel`".
    static func canonicalTarget(_ word: String) -> String {
        word == "ch" ? "channel" : word
    }

    /// Spec 2 §4 — short forms: "`tr` for `transition`".
    static func canonicalVerb(_ word: String, target: String) -> String {
        target == "channel" && word == "tr" ? "transition" : word
    }

    /// The row a target and a verb word name; `verb` is nil for the targets
    /// that take none (`next`, `cue N`, `macro N`, `playlist "TITLE"`).
    static func row(target: String, verb: String?) -> VocabularyRow? {
        let candidates = rows(target: target)
        guard let verb else { return candidates.first { $0.verb.isNone } }
        return candidates.first { row in
            switch row.verb {
            case .none: return false
            case .word(let w): return w == verb
            case .fromKey(_, let values): return values.contains(verb)
            case .lock: return verb == "lock" || verb == "unlock"
            }
        }
    }

    /// Spec 9 §6 — the words that may follow a verb shared by several rows
    /// (`restore`: `list`, `snapshot`); empty for every other verb.
    static func subverbs(target: String, verb: String) -> [String] {
        rows(target: target).compactMap { row in
            if case .word(let w) = row.verb, w == verb { return row.subverb }
            return nil
        }
    }

    /// The row a target, a verb and the word after it name.
    static func row(target: String, verb: String, subverb: String) -> VocabularyRow? {
        rows(target: target).first { row in
            if case .word(let w) = row.verb { return w == verb && row.subverb == subverb }
            return false
        }
    }
}

extension Command {
    /// Spec 2 §3 — the Lock column of this command's row.
    public var lockClass: LockClass {
        Vocabulary.row(cmd: cmd)?.lock ?? .passes
    }

    /// Spec 2 §3 — the Undo column of this command's row; `none` for a
    /// command the vocabulary does not know.
    public var undoClass: UndoClass {
        Vocabulary.row(cmd: cmd)?.undo ?? .none
    }

    /// Spec 2 §9 — "`kind` is `runtime` or `edit`"; Spec 8 §2 — "`media
    /// replace`, `media delete` and their inverses are ordinary edits";
    /// Spec 9 §6 — each restore command "is an edit group, logged with kind
    /// `edit` and its inverse".
    public var logKind: LogKind {
        switch self {
        case .edit, .systemRestoreList, .systemRestoreSnapshot: return .edit
        case .media(let m): return m.isEdit ? .edit : .runtime
        default: return .runtime
        }
    }

    /// Spec 9 §6 — the two restore commands, which "run through the edit
    /// path as Spec 5 §9 says".
    public var isRestore: Bool {
        switch self {
        case .systemRestoreList, .systemRestoreSnapshot: return true
        default: return false
        }
    }
}
