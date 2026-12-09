// OApp — Spec 11 §4 as corrected 2026-12-08 for Area 29: what the command browser's forms are made of. A form is rows
// of controls, each control holding one of the form's values by its key; the rows follow the values ("the field picked
// decides the value's control, Media or Text decides a write's rows"), and the values build the command.

import Foundation
import OCore

/// What the browser's pickers read: "each offering only what exists, its pickers filled from the catalog, the pool and
/// the engine's queries" (Spec 11 §4).
public struct BrowserContext: Equatable, Sendable {
    public var catalog: Catalog
    /// Both indexes' entries, as the `media` query gave them.
    public var media: [MediaItem]
    /// A list's cues by its number, "read as the Cues page reads them" (G-201), once the `list` query answered.
    public var cues: [Int: [CueChoice]]
    /// A list's kept versions by its number, once the `versions` query answered (Spec 9 §6).
    public var versions: [Int: [KeptVersion]]
    /// The snapshots, once the `snapshots` query answered (Spec 9 §6).
    public var snapshots: [SnapshotSummary]?
    /// The items of the playlist that is live, which `item N` counts (Spec 2 §3).
    public var items: [String]
    /// The screens, ports and audio devices, once the `devices` query answered: what an output's or an audio output's
    /// New is made on (G-200, as Settings' add).
    public var devices: DetectedDevices?

    public init(catalog: Catalog, media: [MediaItem] = [], cues: [Int: [CueChoice]] = [:], versions: [Int: [KeptVersion]] = [:],
                snapshots: [SnapshotSummary]? = nil, items: [String] = [], devices: DetectedDevices? = nil) {
        self.catalog = catalog
        self.media = media
        self.cues = cues
        self.versions = versions
        self.snapshots = snapshots
        self.items = items
        self.devices = devices
    }

    /// The pool's items a media write, replace or delete can name, in the pool's order: Spec 2 §3 names them by hash
    /// (`media sha256:…`, `media replace HASH HASH`, `media delete HASH`); a slide is v2's, its own content.
    var poolItems: [MediaItem] { media.filter { $0.presence == "ok" && $0.id.hasPrefix("sha256:") } }

    /// What the form at `state` needs asked and hasn't been answered yet: a list's cues once a list is picked (G-201), its
    /// kept versions for a restore, the snapshots (Spec 9 §6).
    public func needs(_ state: FormState) -> [BrowserQuery] {
        let list = state.int("list")
        switch state.leaf {
        case .listCue, .object(.cues), .object(.lists):
            guard let list, cues[list] == nil else { return [] }
            return [.list(list)]
        case .restoreList:
            guard let list, versions[list] == nil else { return [] }
            return [.versions(list)]
        case .restoreSnapshot:
            return snapshots == nil ? [.snapshots] : []
        default:
            return []
        }
    }

    /// Puts a query's answer in: a list's document read as its cues, a list's kept versions, the snapshots. A query the
    /// engine didn't answer leaves an empty list, so a form says there is nothing rather than asking again.
    public mutating func take(_ query: BrowserQuery, _ answer: [String: JSONValue]?) {
        switch query {
        case .list(let number):
            cues[number] = answer.flatMap(ListDocument.init(answer:)).map { CueChoice.all($0.list) } ?? []
        case .versions(let number):
            versions[number] = answer.map(KeptVersion.all) ?? []
        case .snapshots:
            snapshots = answer.map(SnapshotSummary.all) ?? []
        }
    }
}

/// A query a form's pickers wait on.
public enum BrowserQuery: Hashable, Sendable {
    /// A list's cues, by its number (the `list` query).
    case list(Int)
    /// A list's kept versions, by its number (the `versions` query).
    case versions(Int)
    /// The snapshots (the `snapshots` query).
    case snapshots
}

/// One cue of a list, as a picker shows it: its number in the list, its uuid, and its label as the Cues page reads it.
public struct CueChoice: Equatable, Sendable {
    public var number: Int
    public var uuid: UUID
    public var label: String
    /// Spec 7 §2 — its section's name, identity and hue, which a cue inserted after it joins (as `CueEdits.newCue`).
    public var section: String?
    public var sectionUuid: UUID?
    public var sectionHue: String?
    /// The cues its section spans, by position from 0, which Section ▸ Move moves; itself alone when it is in none.
    public var sectionRange: Range<Int>

    public init(number: Int, uuid: UUID, label: String, section: String? = nil, sectionUuid: UUID? = nil, sectionHue: String? = nil,
                sectionRange: Range<Int>? = nil) {
        self.number = number
        self.uuid = uuid
        self.label = label
        self.section = section
        self.sectionUuid = sectionUuid
        self.sectionHue = sectionHue
        self.sectionRange = sectionRange ?? (number - 1)..<number
    }

    /// A list's cues as a picker offers them.
    public static func all(_ list: List) -> [CueChoice] {
        list.cues.enumerated().map { index, cue in
            let section = Sections.name(of: cue)
            return CueChoice(number: index + 1, uuid: cue.uuid, label: cue.label.isEmpty ? (section ?? "") : cue.label, section: section,
                             sectionUuid: cue.sectionUuid, sectionHue: cue.sectionHue,
                             sectionRange: Sections.run(around: index, in: list.cues)?.range)
        }
    }
}

/// A value a control holds. Typed fields hold what was typed, as `.text`, and are read when the command is built.
public enum CommandValue: Hashable, Sendable {
    case int(Int)
    case text(String)
    case bool(Bool)
}

/// One choice of a pop-up or a segmented control.
public struct FormChoice: Equatable, Sendable {
    public var value: CommandValue
    public var title: String
    /// Dim beside the title: a field's path (G-193), a kept version's date, a pool item's kind.
    public var detail: String?
    /// Spec 11 §4, G-206 — "At its foot, after a separator, "All Channels"".
    public var separatorBefore: Bool
    /// Spec 11 §4, G-187 — a part a later version brings: shown dimmed with its version, and not picked.
    public var later: String?
    /// How deep a field sits in its object, for a field menu (G-193); a group's own row can't be picked.
    public var indent: Int
    public var isGroup: Bool
    /// Spec 10 §4 — disabled, not hidden: an action the picked object refuses, as a built-in's Delete (Spec 5 §6).
    public var isDisabled: Bool

    public init(_ value: CommandValue, _ title: String, detail: String? = nil, separatorBefore: Bool = false, later: String? = nil,
                indent: Int = 0, isGroup: Bool = false, isDisabled: Bool = false) {
        self.value = value
        self.title = title
        self.detail = detail
        self.separatorBefore = separatorBefore
        self.later = later
        self.indent = indent
        self.isGroup = isGroup
        self.isDisabled = isDisabled
    }

    /// Whether picking it is allowed.
    public var canPick: Bool { later == nil && !isGroup && !isDisabled }
}

/// One control of a form's row, holding the value under `key`.
public struct FormControl: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A pop-up of choices.
        case pick([FormChoice])
        /// A pop-up of choices that also takes what is typed: a map's key (G-197), a section's name.
        case combo([String])
        /// A segmented control.
        case segments([FormChoice])
        /// A check box with its title.
        case check(String)
        /// A typed field, held as `.text`: words, or a number or a time with what it is in `unit`.
        case field(placeholder: String, numeric: Bool)
        /// A typed line read by the parser as it is typed, with its feedback (G-196): a command, or JSON.
        case typed(TypedKind)
        /// The Variables ▸ menu, whose names go into the text field under `key`.
        case variables([String])
        /// Add Field: another named field of a text write.
        case addField
        /// Choose…, a file dialog whose path goes into `key`.
        case choose
        /// The color well, a color as `#RRGGBB` text; with `none`, None clears it.
        case color(none: Bool)
        /// Words after a control: a unit, or a range.
        case unit(String)
        /// A later version's quiet tag on a dimmed row.
        case tag(String)
    }

    public enum TypedKind: Equatable, Sendable { case command, json }

    /// How wide a control is drawn, as the Area 29 mockup draws it.
    public enum Width: Equatable, Sendable { case short, number, medium, wide, full }

    public var key: String
    public var kind: Kind
    public var width: Width
    public var enabled: Bool

    public init(_ key: String, _ kind: Kind, width: Width = .medium, enabled: Bool = true) {
        self.key = key
        self.kind = kind
        self.width = width
        self.enabled = enabled
    }

    /// Whether it holds a value of the form's (a unit, a tag or a button holds none).
    public var holdsValue: Bool {
        switch kind {
        case .pick, .combo, .segments, .check, .field, .typed, .choose, .color: return true
        case .variables, .addField, .unit, .tag: return false
        }
    }
}

/// One row of a form: its label and controls; or a note; or a heading ("Riders").
public struct FormRow: Equatable, Sendable {
    public var label: String
    public var controls: [FormControl]
    /// A rider's row: its label is a check box holding this key, and its controls are off while it is.
    public var check: String?
    /// Spec 11 §4, G-187 — a part a later version brings: the row dimmed with its version's tag, kept as it was.
    public var later: String?
    public var note: String?
    public var isHeading: Bool

    public init(_ label: String, _ controls: [FormControl], check: String? = nil, later: String? = nil) {
        self.label = label
        self.controls = controls
        self.check = check
        self.later = later
        self.note = nil
        self.isHeading = false
    }

    public static func note(_ text: String) -> FormRow {
        var row = FormRow("", [])
        row.note = text
        return row
    }

    public static func heading(_ text: String) -> FormRow {
        var row = FormRow(text, [])
        row.isHeading = true
        return row
    }
}

/// The picked command's form: its leaf, its values, and the command it was opened from, whose later parts (v1.5's and
/// v2's) are kept as they were (Spec 11 §4, "A command typed with such a part opens with that part dimmed and kept").
public struct FormState: Equatable, Sendable {
    public var leaf: CommandLeaf.Kind
    public var values: [String: CommandValue]
    public var opened: Command?

    public init(_ leaf: CommandLeaf.Kind, _ values: [String: CommandValue] = [:], opened: Command? = nil) {
        self.leaf = leaf
        self.values = values
        self.opened = opened
    }

    public subscript(key: String) -> CommandValue? {
        get { values[key] }
        set { values[key] = newValue }
    }

    public func int(_ key: String) -> Int? {
        switch values[key] {
        case .int(let n)?: return n
        case .text(let t)?: return Int(t.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    public func text(_ key: String) -> String? {
        if case .text(let t)? = values[key] { return t }
        return nil
    }

    /// What was typed under `key`, trimmed; nil when nothing was.
    public func typed(_ key: String) -> String? {
        guard let t = text(key)?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        return t
    }

    public func flag(_ key: String) -> Bool {
        if case .bool(let b)? = values[key] { return b }
        return false
    }
}

/// What a form builds: the command, or what it still needs or what is wrong, said in a sentence under the form.
public enum FormResult: Equatable, Sendable {
    case command(Command)
    case needs(String)
    case bad(String)

    public var command: Command? {
        if case .command(let command) = self { return command }
        return nil
    }

    public var problem: String? {
        switch self {
        case .command: return nil
        case .needs(let text), .bad(let text): return text
        }
    }
}

/// A form's problem, thrown while it builds.
struct FormProblem: Error {
    let result: FormResult

    @MainActor static func needs(_ label: String) -> FormProblem { FormProblem(result: .needs(Strings.text(.editBrowserNeeds, label))) }
    static func bad(_ text: String) -> FormProblem { FormProblem(result: .bad(text)) }
}

/// Spec 11 §4, G-194 — "Times in a form: in seconds, as the inspector shows them, sent in milliseconds": a typed time is
/// seconds, to the millisecond, or minutes and seconds (`1:30`); it is shown back as seconds, or as minutes and seconds
/// where a position or a timer's length reads better so.
public enum FormTime {
    /// The milliseconds a typed time means; nil for what isn't one, or a negative one.
    public static func ms(_ text: String) -> Int? {
        let typed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !typed.isEmpty else { return nil }
        let parts = typed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            if last {
                guard let value = Double(part), value >= 0, value.isFinite, part.first != "+" else { return nil }
                if parts.count > 1, value >= 60 { return nil }
                seconds = seconds * 60 + value
            } else {
                guard let whole = Int(part), whole >= 0, !part.isEmpty else { return nil }
                if index > 0, whole >= 60 { return nil }
                seconds = seconds * 60 + Double(whole)
            }
        }
        return Int((seconds * 1000).rounded())
    }

    /// Seconds, with as many decimals as the milliseconds need: `0.5`, `5`, `1.234`.
    public static func seconds(_ ms: Int) -> String {
        let whole = ms / 1000
        let rest = ms % 1000
        guard rest != 0 else { return String(whole) }
        var fraction = String(format: "%03d", rest)
        while fraction.hasSuffix("0") { fraction.removeLast() }
        return "\(whole).\(fraction)"
    }

    /// Minutes and seconds, `1:30` or `1:02:03`, with the milliseconds as seconds' decimals.
    public static func clock(_ ms: Int) -> String {
        let total = ms / 1000
        let rest = ms % 1000
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        var text = hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, total % 60) : String(format: "%d:%02d", minutes, total % 60)
        if rest != 0 {
            var fraction = String(format: "%03d", rest)
            while fraction.hasSuffix("0") { fraction.removeLast() }
            text += "." + fraction
        }
        return text
    }
}

/// A gain or another decimal as a form shows it and takes it: `-3.5`, `6`.
enum FormNumber {
    /// The shortest text that reads back as the same number, so a value opened from a command is sent back as it was.
    static func text(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int(value)) }
        return String(value)
    }

    static func value(_ text: String) -> Double? {
        let typed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        guard let value = Double(typed), value.isFinite else { return nil }
        return value
    }
}
