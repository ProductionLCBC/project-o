// OApp — Spec 11 §4 and §9 as corrected 2026-12-08 for Area 29: the palette's command browser, a tree of every command
// and every edit grouped by what they touch, what each scope offers, what later versions bring, and the search; and
// what a macro's row says is wrong with it.

import Foundation
import OCore

/// Spec 11 §4 — the objects an edit names, a row each under Library Edits and Machine Edits, "grouped by the root that
/// holds them (Spec 1 §5)".
public enum EditObject: String, CaseIterable, Sendable {
    case lists, cues, folders, channels, presets, textStyles, grades, transitions, audioTransitions, macros, mediaDefaults, sectionColors
    case settings, playlists, items, stacks, slots, outputs, audioOutputs, keys, inputs

    /// Library Edits' rows, in the spec's order; Macros lists the machine's macros too (G-192).
    public static let library: [EditObject] = [.lists, .cues, .folders, .channels, .presets, .textStyles, .grades, .transitions,
                                               .audioTransitions, .macros, .mediaDefaults, .sectionColors]
    /// Machine Edits' rows: the machine root's documents, its playlists among them (Spec 1 §5).
    public static let machine: [EditObject] = [.settings, .playlists, .items, .stacks, .slots, .outputs, .audioOutputs, .keys, .inputs]

    /// Spec 11 §4, G-187 — "Input edits (v1.5)".
    public var later: String? { self == .inputs ? "1.5" : nil }

    @MainActor public var title: String {
        switch self {
        case .lists: return Strings.text(.editBrowserObjectLists)
        case .cues: return Strings.text(.editBrowserObjectCues)
        case .folders: return Strings.text(.editBrowserObjectFolders)
        case .channels: return Strings.text(.editBrowserObjectChannels)
        case .presets: return Strings.text(.editBrowserObjectPresets)
        case .textStyles: return Strings.text(.editBrowserObjectTextStyles)
        case .grades: return Strings.text(.editBrowserObjectGrades)
        case .transitions: return Strings.text(.editBrowserObjectTransitions)
        case .audioTransitions: return Strings.text(.editBrowserObjectAudioTransitions)
        case .macros: return Strings.text(.editBrowserObjectMacros)
        case .mediaDefaults: return Strings.text(.editBrowserObjectMediaDefaults)
        case .sectionColors: return Strings.text(.editBrowserObjectSectionColors)
        case .settings: return Strings.text(.editBrowserObjectSettings)
        case .playlists: return Strings.text(.editBrowserObjectPlaylists)
        case .items: return Strings.text(.editBrowserObjectItems)
        case .stacks: return Strings.text(.editBrowserObjectStacks)
        case .slots: return Strings.text(.editBrowserObjectSlots)
        case .outputs: return Strings.text(.editBrowserObjectOutputs)
        case .audioOutputs: return Strings.text(.editBrowserObjectAudioOutputs)
        case .keys: return Strings.text(.editBrowserObjectKeys)
        case .inputs: return Strings.text(.editBrowserObjectInputs)
        }
    }
}

/// One row of the browser's tree: a command, or an object whose edits it offers.
public struct CommandLeaf: Equatable, Sendable {
    /// Every form the browser has, one per command of Spec 2 §3 (a write's media, text and nothing are one form, as the
    /// content popover is; G-195), and one per object of the edits.
    public enum Kind: Hashable, Sendable {
        case next, previous, cue, listCue, itemCue, itemSection, playlist, disarm, historyJump
        case write, clear, reset, transport, seek, endBehavior, lock, grade, transition, audioTransition, gain, freeze, track, build
        case outputStack, blackout, mute
        case audioMute
        case macro(Int)
        case timerSet, timerStart, timerPause, timerReset
        case popupSet, popupClear
        case mediaImport, mediaRebuild, mediaReplace, mediaDelete
        case clearAll, preflight, snapshot, undo, redo, restoreList, restoreSnapshot, crashEngine, crashApp, hangEngine
        case object(EditObject)
    }

    /// What a row says beside its title.
    public enum Mark: Equatable, Sendable {
        /// Spec 11 §4, G-187 — a later version's: dimmed with its version in a quiet tag, and can't be picked.
        case later(String)
        /// "one that would call the macro being edited again is marked Recursive and not offered".
        case recursive
        /// G-189 — the crash commands, "each with a quiet Test tag".
        case test
    }

    public var kind: Kind
    public var title: String
    /// Dim beside the title: where a macro lives.
    public var detail: String?
    public var mark: Mark?
    /// The fields the search found in an object, a row each under it (Spec 11 §4, "The search").
    public var hits: [FieldHit] = []

    public init(kind: Kind, title: String, detail: String? = nil, mark: Mark? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.mark = mark
    }

    /// A marked row can't be picked, but for the Test tag.
    public var canPick: Bool { mark == nil || mark == .test }

    /// The mark's words: "v1.5", "Recursive", "Test".
    @MainActor public var tag: String? {
        switch mark {
        case .later(let version)?: return CommandCatalog.version(version)
        case .recursive?: return Strings.text(.editCommandsTagRecursive)
        case .test?: return Strings.text(.editBrowserTest)
        case nil: return nil
        }
    }

    /// Spec 11 §4 — "VoiceOver reads a marked row's title with its tag ("Freeze, v1.5, not available"), and a crash
    /// command's with "Test"".
    @MainActor public var accessibilityTitle: String {
        let plain = title.replacingOccurrences(of: "…", with: "")
        switch mark {
        case .later?, .recursive?: return Strings.text(.editBrowserUnavailable, plain, tag ?? "")
        case .test?: return Strings.text(.editBrowserTested, plain, tag ?? "")
        case nil: return plain
        }
    }
}

/// A field the search found in an object: its path as Spec 5 writes it, and its words (G-193).
public struct FieldHit: Equatable, Sendable {
    public var path: String
    public var words: String

    public init(path: String, words: String) {
        self.path = path
        self.words = words
    }
}

/// One group of the tree.
public struct CommandBranch: Equatable, Sendable {
    public var title: String
    public var leaves: [CommandLeaf]
}

/// What the browser picks a command for: a cue's commands (Spec 11 §4), a macro's (§9), or a key binding's (Spec 10
/// §11). The one browser serves each, and whatever picks a command later joins as a scope of its own.
public enum CommandScope: Equatable, Sendable {
    case cue
    case macro(Int)
    case keyBinding

    /// The macro whose callers are "marked Recursive and not offered".
    var macro: Int? { if case .macro(let number) = self { return number } else { return nil } }
}

/// Spec 11 §4 as corrected 2026-12-08 — "a search field over a tree of the commands ... each offering only what
/// exists", in G-191's order.
@MainActor
public enum CommandCatalog {
    /// "v1.5", "v2": a later version's quiet tag.
    public static func version(_ version: String) -> String {
        version == "2" ? Strings.text(.editBrowserLaterTwo) : Strings.text(.editBrowserLaterOneFive)
    }

    /// The tree for `scope` over what exists.
    public static func groups(context: BrowserContext, scope: CommandScope) -> [CommandBranch] {
        let catalog = context.catalog
        let settings = catalog.settings ?? MachineSettings()
        let cue = scope == .cue
        func leaf(_ kind: CommandLeaf.Kind, _ title: StringKey, mark: CommandLeaf.Mark? = nil) -> CommandLeaf {
            CommandLeaf(kind: kind, title: Strings.text(title), mark: mark)
        }
        let lists = catalog.lists.contains { !$0.local }
        var groups: [CommandBranch] = []
        func add(_ title: StringKey, _ leaves: [CommandLeaf?]) {
            let present = leaves.compactMap { $0 }
            if !present.isEmpty { groups.append(CommandBranch(title: Strings.text(title), leaves: present)) }
        }
        add(.editBrowserPlayback, [
            leaf(.next, .editBrowserNext), leaf(.previous, .editBrowserPrevious), leaf(.cue, .editBrowserCue),
            lists ? leaf(.listCue, .editBrowserListCue) : nil,
            leaf(.itemCue, .editBrowserItemCue), leaf(.itemSection, .editBrowserItemSection),
            catalog.playlists.isEmpty ? nil : leaf(.playlist, .editBrowserPlaylist),
            leaf(.disarm, .editBrowserDisarm),
            leaf(.historyJump, .editBrowserHistoryJump, mark: .later("1.5")),
        ])
        // "A cue's palette offers the same tree without Channels, which are the grid's rows" (G-188).
        if !cue, !catalog.channels.isEmpty {
            add(.editPaletteChannels, [
                leaf(.write, .editBrowserWrite), leaf(.clear, .editPaletteClear), leaf(.reset, .editPaletteReset),
                leaf(.transport, .editBrowserTransport), leaf(.seek, .editBrowserSeek), leaf(.endBehavior, .editBrowserEndBehavior),
                leaf(.lock, .editBrowserLock),
                catalog.grades.isEmpty ? nil : leaf(.grade, .editPaletteGrade),
                catalog.transitions.isEmpty ? nil : leaf(.transition, .editPaletteTransition),
                catalog.audioTransitions.isEmpty ? nil : leaf(.audioTransition, .editPaletteAudioTransition),
                leaf(.gain, .editPaletteGain),
                leaf(.freeze, .editBrowserFreeze, mark: .later("1.5")), leaf(.track, .editBrowserTrack, mark: .later("1.5")),
                leaf(.build, .editBrowserBuild, mark: .later("2")),
            ])
        }
        add(.editPaletteStacks, [
            catalog.outputs.isEmpty || catalog.stacks.isEmpty ? nil : leaf(.outputStack, .editPaletteOutputStack),
            catalog.stacks.isEmpty ? nil : leaf(.blackout, .editPaletteBlackout),
            catalog.stacks.isEmpty || catalog.channels.isEmpty ? nil : leaf(.mute, .editPaletteMute),
        ])
        add(.editBrowserAudio, [catalog.audioOutputs.isEmpty ? nil : leaf(.audioMute, .editBrowserAudioMute)])
        let machineMacros = Set(catalog.machineMacros.map(\.number))
        add(.editPaletteMacros, catalog.macros.map { item in
            var row = CommandLeaf(kind: .macro(item.number), title: Strings.text(.editPaletteMacro, item.number, item.label))
            if machineMacros.contains(item.number) { row.detail = Strings.text(.editBrowserOnThisMac) }
            if let macro = scope.macro, MacroCheck.reaches(item.number, macro, macros: catalog.macros) { row.mark = .recursive }
            return row
        })
        add(.editPaletteTimers, settings.timers > 0 ? [
            leaf(.timerSet, .editPaletteTimerSet), leaf(.timerStart, .editBrowserTimerStart), leaf(.timerPause, .editBrowserTimerPause),
            leaf(.timerReset, .editBrowserTimerReset),
        ] : [])
        add(.editPalettePopups, settings.popups > 0 ? [leaf(.popupSet, .editPalettePopupSet), leaf(.popupClear, .editBrowserPopupClear)] : [])
        // G-205 — a cue's palette has no media replace or delete, which change the library as an edit does.
        let pool = context.poolItems.count
        add(.editBrowserMedia, [
            leaf(.mediaImport, .editBrowserMediaImport), leaf(.mediaRebuild, .editBrowserMediaRebuild),
            cue || pool < 2 ? nil : leaf(.mediaReplace, .editBrowserMediaReplace),
            cue || pool < 1 ? nil : leaf(.mediaDelete, .editBrowserMediaDelete),
        ])
        // G-189 and G-205 — "and last, each with a quiet Test tag", none of them nor a restore in a cue's palette.
        add(.editPaletteSystem, [
            leaf(.clearAll, .clearsClearAll), leaf(.preflight, .editBrowserPreflight), leaf(.snapshot, .editBrowserSnapshot),
            leaf(.undo, .editBrowserUndo), leaf(.redo, .editBrowserRedo),
            cue || !lists ? nil : leaf(.restoreList, .editBrowserRestoreList),
            cue ? nil : leaf(.restoreSnapshot, .editBrowserRestoreSnapshot),
            cue ? nil : leaf(.crashEngine, .editBrowserCrashEngine, mark: .test),
            cue ? nil : leaf(.crashApp, .editBrowserCrashApp, mark: .test),
            cue ? nil : leaf(.hangEngine, .editBrowserHangEngine, mark: .test),
        ])
        if !cue {
            func object(_ object: EditObject) -> CommandLeaf {
                CommandLeaf(kind: .object(object), title: object.title, mark: object.later.map(CommandLeaf.Mark.later))
            }
            add(.editBrowserLibraryEdits, EditObject.library.map(object))
            add(.editBrowserMachineEdits, EditObject.machine.map(object))
        }
        return groups
    }

    /// The tree for a cue's commands, or for macro `macro`'s.
    public static func groups(catalog: Catalog, macro: Int? = nil) -> [CommandBranch] {
        groups(context: BrowserContext(catalog: catalog), scope: macro.map(CommandScope.macro) ?? .cue)
    }

    /// The tree for `scope` over the catalog alone.
    public static func groups(catalog: Catalog, scope: CommandScope) -> [CommandBranch] {
        groups(context: BrowserContext(catalog: catalog), scope: scope)
    }

    /// The words a leaf is also found by, besides its title and its group's.
    static func searchWords(_ kind: CommandLeaf.Kind) -> String {
        switch kind {
        case .cue, .listCue, .itemCue: return Strings.text(.editBrowserWordsFire)
        case .write: return Strings.text(.editBrowserWordsWrite)
        case .endBehavior: return Strings.text(.editBrowserWordsEnd)
        case .timerSet: return Strings.text(.editBrowserWordsTimer)
        case .clearAll: return Strings.text(.editBrowserWordsPanic)
        case .macro: return Strings.text(.editBrowserWordsMacro)
        case .restoreList, .restoreSnapshot: return Strings.text(.editBrowserWordsRestore)
        default: return ""
        }
    }

    /// Spec 11 §4, "The search" — "filters the tree by the words typed, in a command's title, an object's actions and
    /// its fields' words and paths, case and accents ignored: "operator lock" finds Settings' Operator Lock". A group's
    /// name finds all of it; an object found by its fields shows them under it.
    public static func filter(_ groups: [CommandBranch], _ query: String, context: BrowserContext? = nil) -> [CommandBranch] {
        let words = query.split(separator: " ").map { String($0) }
        guard !words.isEmpty else { return groups }
        func has(_ text: String) -> Bool {
            words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return groups.compactMap { group in
            var leaves: [CommandLeaf] = []
            for var leaf in group.leaves {
                var text = group.title + " " + leaf.title + " " + (leaf.detail ?? "") + " " + searchWords(leaf.kind)
                if case .object(let object) = leaf.kind, let context {
                    text += " " + EditForms.actions(object).map { EditForms.title($0) }.joined(separator: " ")
                    if has(text) {
                        leaves.append(leaf)
                    } else {
                        leaf.hits = EditForms.fields(object, context: context)
                            .filter { $0.canSet && has($0.searchText) }
                            .map { FieldHit(path: $0.path, words: $0.words) }
                        if !leaf.hits.isEmpty { leaves.append(leaf) }
                    }
                } else if has(text) {
                    leaves.append(leaf)
                }
            }
            return leaves.isEmpty ? nil : CommandBranch(title: group.title, leaves: leaves)
        }
    }

    /// The first leaf of `kind` in the tree, as it is offered.
    public static func leaf(_ kind: CommandLeaf.Kind, in groups: [CommandBranch]) -> CommandLeaf? {
        for group in groups { if let leaf = group.leaves.first(where: { $0.kind == kind }) { return leaf } }
        return nil
    }
}

/// Spec 11 §9 as corrected 2026-12-08 — what a macro's row says is wrong with it, in a short tag.
public enum MacroCheck {
    /// Whether running macro `from` comes back to macro `target`: it is `target`, or a macro it calls does.
    public static func reaches(_ from: Int, _ target: Int, macros: [Macro]) -> Bool {
        var seen: Set<Int> = []
        var queue = [from]
        while let n = queue.popLast() {
            if n == target { return true }
            guard seen.insert(n).inserted, let macro = macros.first(where: { $0.number == n }) else { continue }
            for entry in macro.commands { if case .macro(let next) = entry.command { queue.append(next) } }
        }
        return false
    }

    /// G-202 — "Edits library ... on a row that holds an edit, a restore, or a media replace or delete": a command that
    /// changes the library as an edit does (Spec 5 §2).
    public static func changesLibrary(_ command: Command) -> Bool {
        switch command {
        case .edit, .systemRestoreList, .systemRestoreSnapshot: return true
        case .media(let media): return media.isEdit
        default: return false
        }
    }

    /// "Recursive (it calls a macro that calls this one ...), Missing (it names a macro, a channel, a stack, an
    /// output, a grade or a transition that doesn't exist), Unknown (kept verbatim ...), and Edits library".
    public static func warning(_ command: Command, in macro: Int, catalog: Catalog, media: [MediaItem]) -> CueCommandLine.Warning? {
        if command.isUnknown || command.isInvalid { return .keptVerbatim }
        if case .macro(let n) = command, reaches(n, macro, macros: catalog.macros) { return .recursive }
        var missing = false
        func check(_ type: NumberedType, _ numbers: [Int]) {
            command.forEachReference(of: type) { n in
                if n != 0, !numbers.contains(n) { missing = true }
            }
        }
        check(.macro, catalog.macros.map(\.number))
        check(.channel, catalog.channels.map(\.number))
        check(.stack, catalog.stacks.map(\.number))
        check(.output, catalog.outputs.map(\.number))
        check(.grade, catalog.grades.map(\.number))
        check(.transition, catalog.transitions.map(\.number))
        check(.audioTransition, catalog.audioTransitions.map(\.number))
        check(.audioOutput, catalog.audioOutputs.map(\.number))
        if case .channelWrite(let write) = command, case .media(let content) = write.content, !media.contains(where: { $0.id == content.ref }) {
            missing = true
        }
        if missing { return .missing }
        if changesLibrary(command) { return .changesLibrary }
        return nil
    }
}

/// Spec 11 §9 as corrected 2026-11-25 — the stage's transition preview: how much of the outgoing picture, the color
/// and the incoming picture make the frame at linear progress `t`, "as Spec 4 §7 says the channel pass does".
public enum TransitionMix {
    public static func weights(_ type: TransitionType, easing: Easing, at t: Double) -> (outgoing: Double, color: Double, incoming: Double) {
        let p = min(1, max(0, t))
        switch type {
        case .cut:
            return p > 0 ? (0, 0, 1) : (1, 0, 0)
        case .dissolve:
            let e = EasingCurve.value(easing, at: p)
            return (1 - e, 0, e)
        case .fadeThroughColor:
            // "t < 0.5: lerp(outgoing, color, 2t); else lerp(color, incoming, 2t - 1)".
            let e = EasingCurve.value(easing, at: p)
            return e < 0.5 ? (1 - 2 * e, 2 * e, 0) : (0, 2 - 2 * e, 2 * e - 1)
        }
    }
}

/// Spec 11 §9 as corrected 2026-11-25 — the stage's audio lanes: the outgoing's and incoming's gain at a time from
/// the trigger, and where the picture's transition starts. "The offset is measured from the trigger, not from the
/// picture: a J cut delays the picture transition, an L cut delays the audio transition" (UX spec).
public enum AudioFade {
    /// When the sound's change starts and when the picture's does, in ms after the trigger.
    public static func starts(_ t: AudioTransition) -> (sound: Int, picture: Int) {
        (max(0, t.offsetMs), max(0, -t.offsetMs))
    }

    public static func gains(_ t: AudioTransition, at ms: Double) -> (outgoing: Double, incoming: Double) {
        let start = Double(starts(t).sound)
        let length = Double(max(0, t.ms))
        func ramp(_ from: Double, _ duration: Double) -> Double {
            guard duration > 0 else { return ms >= from ? 1 : 0 }
            return EasingCurve.value(t.easing, at: (ms - from) / duration)
        }
        switch t.type {
        case .cut:
            let after = ms >= start ? 1.0 : 0
            return (1 - after, after)
        case .crossfade:
            let e = ramp(start, length)
            return (1 - e, e)
        case .fadeThroughSilence:
            return (1 - ramp(start, length / 2), ramp(start + length / 2, length / 2))
        }
    }
}
