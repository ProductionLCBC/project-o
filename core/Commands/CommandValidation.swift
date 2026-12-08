// OCore — Spec 2 §8, validation; Spec 2 §7, the guard rule.

import Foundation

/// What the validator checks against: the two roots, the live ShowState for
/// the checks that need the live position (`cue N`, `item N`), and the
/// source of the group, since "Guards on cue commands are ... rejected by the
/// v1 validator" (Spec 2 §7). Without a state the live-position checks are
/// skipped, the nil-means-skip pattern of Spec 1 §8's report.
public struct ValidationContext: Sendable {
    public var library: Library
    public var machine: Machine
    public var state: ShowState?
    public var source: CommandSource?
    /// Spec 5 §6, check 5 — a command an edit stores in a portable document:
    /// "a portable document may name a stack, output, audio output or input
    /// this machine lacks, since it meets those numbers at other campuses",
    /// and a playlist title it loads "is looked up when it runs" (Spec 7 §3).
    public var portable: Bool
    /// Spec 7 §4 — "The engine passes the copies to the projection and the
    /// validator alongside the library": `cue N` and `item N` read the live
    /// list and playlist from them once they are gone.
    public var kept: KeptCopies

    public init(library: Library, machine: Machine, state: ShowState? = nil, source: CommandSource? = nil, portable: Bool = false,
                kept: KeptCopies = KeptCopies()) {
        self.library = library
        self.machine = machine
        self.state = state
        self.source = source
        self.portable = portable
        self.kept = kept
    }
}

/// Spec 2 §8 — "**Validate** checks, in order: the target number exists (or
/// is `all`); referenced objects exist (a preset, a transition, a macro);
/// arguments are in range (gain within ±60 dB, offsets within ±1000 ms,
/// opacity 0–1); content references resolve in the media index (a missing
/// file is allowed and produces the missing state, an unknown id is
/// rejected); macro depth and cycles."
public enum CommandValidator {
    /// Spec 2 §8 — the rejection for one command, or nil when it may run.
    public static func validate(_ command: Command, guard condition: Guard? = nil, context: ValidationContext) -> Rejection? {
        do {
            let checker = Checker(context: context)
            try checker.check(command, guard: condition)
            return nil
        } catch let rejection as Rejection {
            return rejection
        } catch {
            return Rejection(reason: .malformed, message: "\(error)")
        }
    }

    /// Spec 2 §8 — "A group validates as a whole: one bad command rejects
    /// the group, and the rejection names the command and the reason." The
    /// group's own source decides the guard rule. Every command is checked
    /// against the one state given; the runner checks each against "the
    /// state the commands before it leave" as it runs (`CommandRunner`).
    public static func validate(_ group: CommandGroup, context: ValidationContext) -> Rejection? {
        var context = context
        context.source = group.source
        for (index, entry) in group.commands.enumerated() {
            guard let rejection = validate(entry.command, guard: entry.when, context: context) else { continue }
            return rejection.naming(index, of: group.commands)
        }
        return nil
    }
}

/// The checks, in Spec 2 §8's order.
struct Checker {
    let context: ValidationContext

    var library: Library { context.library }
    var machine: Machine { context.machine }

    func reject(_ reason: RejectionReason, _ message: String) -> Rejection {
        Rejection(reason: reason, message: message)
    }

    func check(_ command: Command, guard condition: Guard?) throws {
        if case .unknown(let cmd, _) = command {
            throw reject(.unknownCommand, "\(cmd) is not in the vocabulary")
        }
        if case .invalid(let cmd, _) = command {
            throw reject(.unknownCommand, "\(cmd): " + (command.invalidReason ?? "bad parameters"))
        }
        try targets(command)
        try references(command)
        try ranges(command)
        try endActions(command)
        try media(command)
        try macros(command)
        if let condition { try check(condition) }
    }

    // MARK: - "the target number exists (or is `all`)"

    func targets(_ command: Command) throws {
        if let target = command.channelTarget, case .number(let n) = target {
            guard library.channel(n) != nil else { throw reject(.noSuchTarget, "channel \(n) does not exist") }
        }
        // Spec 5 §6 — a portable document may name machine-level numbers this machine lacks.
        let machineLevel = !context.portable
        switch command {
        case .outputStack(let output, _) where machineLevel:
            guard machine.output(output) != nil else { throw reject(.noSuchTarget, "output \(output) does not exist") }
        case .stackBlackout(let target, _) where machineLevel:
            // Spec 2 §3 — `stack all` names every stack there is.
            if case .number(let stack) = target {
                guard machine.stack(stack) != nil else { throw reject(.noSuchTarget, "stack \(stack) does not exist") }
            }
        case .stackMute(let stack, _, _) where machineLevel:
            guard machine.stack(stack) != nil else { throw reject(.noSuchTarget, "stack \(stack) does not exist") }
        case .cue(let n, _):
            guard n >= 1 else { throw reject(.noSuchTarget, "cue \(n) does not exist; cues count from 1") }
            try liveCue(n)
        case .itemCue(let item, let cue, _):
            try liveItem(item, cue: cue, section: nil)
        case .itemSection(let item, let section):
            try liveItem(item, cue: nil, section: section)
        case .listCue(let list, _, _):
            guard library.list(number: list) != nil else { throw reject(.noSuchTarget, "list \(list) does not exist") }
        case .playlistLoad(let title) where machineLevel:
            guard machine.playlist(titled: title) != nil else {
                throw reject(.noSuchTarget, "no playlist \"\(title)\" on this machine")
            }
        case .timerSet(let timer, _, _), .timerStart(let timer), .timerPause(let timer), .timerReset(let timer):
            try slot(timer, count: machine.settings.timers, "timer", reason: .noSuchTarget)
        case .popupSet(let popup, _, _), .popupClear(let popup):
            try slot(popup, count: machine.settings.popups, "popup", reason: .noSuchTarget)
        case .audioMute(let target, _) where machineLevel:
            if case .number(let n) = target {
                guard machine.audioOutput(n) != nil else { throw reject(.noSuchTarget, "audio output \(n) does not exist") }
            }
        case .macro(let n):
            guard MacroCalls.macro(n, library: library, machine: machine) != nil else {
                throw reject(.noSuchTarget, "macro \(n) does not exist")
            }
        case .edit:
            // Spec 5 §6 — an edit is checked by the edit path, in its own order
            // (`LibraryEditor`), against the library the earlier commands leave.
            break
        default:
            break
        }
    }

    /// Spec 1 §3 — timers and popups are slots counted in machine settings.
    func slot(_ n: Int, count: Int, _ name: String, reason: RejectionReason) throws {
        guard n >= 1, n <= count else {
            throw reject(reason, "\(name) \(n) does not exist; this machine has \(count) \(name) slots")
        }
    }

    /// Spec 7 §4's place, for the live checks.
    var placer: Placer { Placer(library: library, machine: machine, kept: context.kept) }

    /// Spec 2 §3 — `cue N` "Fires cue N of the live list", checked when a
    /// state is given. Spec 7 §4 — "Rejected: no list is live" before a cue
    /// fires; the live list from its kept copy once it is gone; "`cue N` is
    /// rejected if the live list can't be found".
    func liveCue(_ n: Int) throws {
        guard let state = context.state else { return }
        guard let list = placer.placement(of: state.pointer).liveList else {
            throw reject(.noSuchTarget, "cue \(n): no list is live")
        }
        guard n >= 1, n <= list.cues.count else {
            throw reject(.noSuchTarget, "cue \(n) does not exist in the live list (\(list.title) has \(list.cues.count) cues)")
        }
    }

    /// Spec 2 §3 — `item N cue M` and `item N section "NAME"` in the live
    /// playlist, checked when a state is given. Spec 3 §5 — a section with
    /// no match "is `rejected`". Spec 7 §4 — the playlist's kept copy stands
    /// in for it once it is gone.
    func liveItem(_ item: Int, cue: Int?, section: String?) throws {
        guard let state = context.state else { return }
        guard let playlist = placer.placement(of: state.pointer).livePlaylist else {
            throw reject(.noSuchTarget, "item \(item): no playlist is live")
        }
        guard item >= 1, item <= playlist.items.count else {
            throw reject(.noSuchTarget, "item \(item) does not exist in the live playlist")
        }
        if case .header = playlist.items[item - 1].kind {
            throw reject(.noSuchTarget, "item \(item) is a header")
        }
        guard let list = CueAddressing.list(forItem: item, in: playlist, library: library, machine: machine) else {
            throw reject(.noSuchTarget, "item \(item) names a list that is missing")
        }
        if let cue {
            guard cue >= 1, cue <= list.cues.count else {
                throw reject(.noSuchReference, "cue \(cue) does not exist in item \(item) (\(list.title) has \(list.cues.count) cues)")
            }
        }
        if let section {
            // Spec 3 §5 as corrected 2026-12-07 — "A name no section has is `rejected`"; a blank one is no section (Spec 7 §2).
            guard Sections.nearest(named: section, in: list.cues) != nil else {
                throw reject(.noSuchReference, "no section \"\(section)\" in item \(item) (\(list.title))")
            }
        }
    }

    // MARK: - "referenced objects exist"

    func references(_ command: Command) throws {
        switch command {
        case .channelWrite(let write):
            if let t = write.riders.transition { try transition(t.ref) }
            if let t = write.riders.audioTransition { try audioTransition(t.ref) }
            if let g = write.riders.grade { try grade(g.ref) }
            if case .input(let n) = write.content, !context.portable {
                guard machine.input(n) != nil else { throw reject(.noSuchReference, "input \(n) does not exist") }
            }
            // Spec 1 §4 as corrected 2026-12-08 — a transition a media write's `end` names is a reference.
            if case .media(let m) = write.content, let t = m.end?.transition { try transition(t.ref) }
        case .channelClear(_, let t?), .channelEndBehavior(_, _, let t?, _):
            try transition(t.ref)
        case .channelTransition(_, let ref, _):
            try transition(ref)
        case .channelAudioTransition(_, let ref, _):
            try audioTransition(ref)
        case .channelGrade(_, let ref, _):
            try grade(ref)
        case .outputStack(_, let stack) where !context.portable:
            guard machine.stack(stack) != nil else { throw reject(.noSuchReference, "stack \(stack) does not exist") }
        case .stackMute(_, let channel, _):
            guard library.channel(channel) != nil else { throw reject(.noSuchReference, "channel \(channel) does not exist") }
        case .listCue(let list, let cue, _):
            if let master = library.list(number: list) {
                guard cue >= 1, cue <= master.cues.count else {
                    throw reject(.noSuchReference, "cue \(cue) does not exist in list \(list) (\(master.title) has \(master.cues.count) cues)")
                }
            }
        default:
            break
        }
    }

    func transition(_ ref: Int) throws {
        guard library.transition(ref) != nil else { throw reject(.noSuchReference, "transition \(ref) does not exist") }
    }

    func audioTransition(_ ref: Int) throws {
        guard library.audioTransition(ref) != nil else { throw reject(.noSuchReference, "audio transition \(ref) does not exist") }
    }

    /// Spec 2 §3 — "`grade 0` means none".
    func grade(_ ref: Int) throws {
        guard ref == 0 || library.grade(ref) != nil else { throw reject(.noSuchReference, "grade \(ref) does not exist") }
    }

    // MARK: - "arguments are in range (gain within ±60 dB, offsets within ±1000 ms)"

    func ranges(_ command: Command) throws {
        switch command {
        case .channelGain(_, let db):
            try gain(db, "gain")
        case .channelWrite(let write):
            if let g = write.riders.gain { try gain(g.db, "the gain rider") }
            if let ms = write.riders.transition?.ms { try nonNegative(ms, "the transition duration") }
            if let ms = write.riders.audioTransition?.ms { try nonNegative(ms, "the audio transition duration") }
            if let ms = write.riders.grade?.ms { try nonNegative(ms, "the grade duration") }
            if let b = write.riders.build { try nonNegative(b, "build") }
            switch write.content {
            case .media(let m):
                if let g = m.gain { try gain(g, "the media gain") }
                if let s = m.syncOffsetMs, abs(s) > 1000 {
                    throw reject(.outOfRange, "sync offset \(s) ms is outside ±1000 ms")
                }
                if let v = m.inMs { try nonNegative(v, "the in point") }
                if let v = m.outMs { try nonNegative(v, "the out point") }
                if let v = m.end?.transition?.ms { try nonNegative(v, "the end's transition duration") }
                if let v = m.end?.offsetMs { try nonNegative(v, "the end's offset") }
            case .slide(_, let build?):
                try nonNegative(build, "build")
            default:
                break
            }
        case .channelTransition(_, _, let ms?), .channelAudioTransition(_, _, let ms?), .channelGrade(_, _, let ms?):
            try nonNegative(ms, "the duration")
        case .channelClear(_, let transition):
            if let ms = transition?.ms { try nonNegative(ms, "the clear's transition duration") }
        case .channelEndBehavior(_, _, let transition, let offsetMs):
            if let ms = transition?.ms { try nonNegative(ms, "the clear's transition duration") }
            if let ms = offsetMs { try nonNegative(ms, "the offset") }
        case .channelBuild(_, let build):
            try nonNegative(build, "build")
        case .timerSet(_, let ms, _):
            try nonNegative(ms, "the timer")
        case .popupSet(_, _, let after?):
            try nonNegative(after, "clearafter")
        default:
            break
        }
    }

    func gain(_ db: Double, _ what: String) throws {
        guard db >= -60, db <= 60 else {
            throw reject(.outOfRange, "\(what) \(CommandPrinter.decimalText(db)) dB is outside ±60 dB")
        }
    }

    func nonNegative(_ value: Int, _ what: String) throws {
        guard value >= 0 else { throw reject(.outOfRange, "\(what) \(value) is below 0") }
    }

    // MARK: - Spec 2 §8 as corrected 2026-12-08, end actions

    /// Spec 2 §8 as corrected 2026-12-08 (Area 27) — "a media write says `loop` or `end`, never both, and an end
    /// action's or a clear's transition applies to pixels (Spec 1 §2), each refused `badValue` otherwise". Spec 1 §6 —
    /// "`transition` and `offsetMs` only with `clear`".
    func endActions(_ command: Command) throws {
        switch command {
        case .channelWrite(let write):
            guard case .media(let m) = write.content, let end = m.end else { return }
            if m.loop { throw reject(.badValue, "a media write says loop or end, never both") }
            guard end.isWellFormed else { throw reject(.badValue, "only end clear has a transition and an offset") }
            if let t = end.transition { try pixels(t.ref) }
        case .channelClear(_, let t?), .channelEndBehavior(_, _, let t?, _):
            try pixels(t.ref)
        default:
            break
        }
    }

    /// Spec 1 §2 as corrected 2026-12-08 — "A clear with its own transition, a media write's end action and an item's
    /// ... name one that applies to pixels". A transition that doesn't exist is the reference check's.
    func pixels(_ ref: Int) throws {
        guard let transition = library.transition(ref) else { return }
        guard transition.type.appliesToPixels else {
            throw reject(.badValue, "transition \(ref) applies to text only; a clear needs one that applies to pixels")
        }
    }

    // MARK: - "content references resolve in the media index"

    func media(_ command: Command) throws {
        if case .media(let media) = command { return try mediaCommand(media) }
        guard case .channelWrite(let write) = command, let ref = write.content.mediaRef else { return }
        guard MediaID.isValid(ref) else { throw reject(.unknownMedia, "\(ref) is not a media id") }
        guard MediaResolver.resolve(ref, library: library, machine: machine) != nil else {
            throw reject(.unknownMedia, "\(ref) is in neither media index")
        }
    }

    /// Spec 8 §2 and §7 — a media command's form: every HASH is a full
    /// `sha256:` id that names an entry in either index (`unknownObject`
    /// otherwise; `media replace` "takes two ids in the index", Spec 8 §6),
    /// and an import names an absolute PATH (`unreadable` otherwise; whether
    /// the engine can read it is the engine's to say). Spec 5 §6, step 8 — the
    /// same checks run when a cue holding one is saved.
    func mediaCommand(_ media: MediaCommand) throws {
        if case .importFile(let path) = media {
            guard path.hasPrefix("/") else { throw reject(.unreadable, "\"\(path)\" isn't an absolute path") }
            return
        }
        for id in media.ids {
            guard id.hasPrefix(MediaID.hashPrefix), MediaID.isValid(id) else { throw reject(.unknownObject, "\(id) is not a media hash") }
            guard MediaResolver.entry(for: id, library: library.mediaIndex, machine: machine.mediaLocal) != nil else {
                throw reject(.unknownObject, "\(id) is in neither media index")
            }
        }
    }

    // MARK: - "macro depth and cycles"

    /// Spec 2 §5 — "A macro can call another macro up to 8 deep ... A macro
    /// runs whole or not at all: submitted directly, as from a key, OSC, the
    /// UI or the API, one that loops or nests too deep is rejected (§8)."
    /// Checked for the macro being run, over the macros of both roots, by the
    /// same check the projection makes where a macro is entered.
    func macros(_ command: Command) throws {
        guard case .macro(let number) = command else { return }
        // An unknown macro is the target check's to name (noSuchTarget, above).
        if let refusal = MacroCalls.check(number, levels: MacroCalls.maxDepth, library: library, machine: machine),
           refusal.reason != .noSuchTarget {
            throw refusal
        }
    }

    // MARK: - Spec 2 §7, guards

    /// "Guards on cue commands are reserved in the schema and rejected by the
    /// v1 validator", and the readable values a guard may name: `[Timer N]`,
    /// `[Popup N]`, `[Time]`, `[Date]`, `[Live Item]`, `[Live Cue]`, `[Live
    /// Title]`, `[Channel N Content]`, `[Channel N State]`, `[Output N
    /// Stack]`, `[Stack N Blackout]`, `[Channel N Lock]`.
    func check(_ condition: Guard) throws {
        if context.source?.kind.isSubjectToLock == true {
            throw reject(.guardOnCue, "a guard on a cue command is reserved in v1 and does not run")
        }
        let words = condition.variable.split(separator: " ").map { String($0).lowercased() }
        let bad = reject(.badGuard, "[\(condition.variable)] is not a readable value")
        func number() throws -> Int {
            guard words.count >= 2, let n = Int(words[1]) else { throw bad }
            return n
        }
        switch words.first ?? "" {
        case "timer":
            guard words.count == 2 else { throw bad }
            try slot(try number(), count: machine.settings.timers, "timer", reason: .noSuchReference)
        case "popup":
            guard words.count == 2 else { throw bad }
            try slot(try number(), count: machine.settings.popups, "popup", reason: .noSuchReference)
        case "time", "date":
            guard words.count == 1 else { throw bad }
        case "live":
            guard words.count == 2, ["item", "cue", "title"].contains(words[1]) else { throw bad }
        case "channel":
            guard words.count == 3, ["content", "state", "lock"].contains(words[2]) else { throw bad }
            let n = try number()
            guard library.channel(n) != nil else { throw reject(.noSuchReference, "channel \(n) does not exist") }
        case "output":
            guard words.count == 3, words[2] == "stack" else { throw bad }
            let n = try number()
            guard machine.output(n) != nil else { throw reject(.noSuchReference, "output \(n) does not exist") }
        case "stack":
            guard words.count == 3, words[2] == "blackout" else { throw bad }
            let n = try number()
            guard machine.stack(n) != nil else { throw reject(.noSuchReference, "stack \(n) does not exist") }
        default:
            throw bad
        }
    }
}
