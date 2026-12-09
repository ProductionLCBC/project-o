// OApp — Spec 11 §4 as corrected 2026-12-08 for Area 29: the fields an object's Set a Field offers. "The fields come
// from OCore's tables of what each object's edits may name (Spec 5 §6, checks 3 and 4), and for lists, cues, playlists,
// items, folders, media defaults and key bindings, which have none, from the app's own lists, each tested against the
// engine's editor."

import Foundation
import OCore

/// Spec 11 §4 — what a field takes, and so "a value control for its type".
public enum FieldValue: Equatable, Sendable {
    /// A heading over the fields under it, which can't be picked.
    case group
    /// "a field for text".
    case text
    /// "on and off".
    case flag
    /// G-199 — `operatorLock.enabled` "takes only On, since turning the lock off is the unlock request".
    case onlyOn
    /// "a number field with its range".
    case whole(min: Int?, max: Int?, unit: StringKey?)
    case number(min: Double?, max: Double?, unit: StringKey?)
    /// G-194 — "a time in seconds as the inspector shows it and sent in milliseconds".
    case time
    /// "a pop-up of words for a set of words".
    case choice([String])
    /// "a whole-number choice".
    case wholeChoice([Int])
    /// "a picker of what exists for a reference".
    case reference(NumberedType)
    /// "the color well for a color".
    case color
    /// G-196 — "a typed line read by the parser as it is typed ... for ... a value kept as JSON".
    case json
    /// G-196 — the same line for a command.
    case command
    /// G-198 — "The timer and popup slots are set as a count, 1 to 16".
    case count
    /// Spec 7 §2 — a section name's hue, one of the eight.
    case hue
}

/// G-197 — what a `*` or a `#` in a field's path is picked from: "a position picked from what is there ... for an
/// array, and a key picked from what exists or typed for a map".
public enum FieldWildcard: Equatable, Sendable {
    case key(EditField.MapKeys)
    case position
}

/// One field of an object, as Set a Field's menu offers it.
public struct FieldTemplate: Equatable, Sendable {
    /// Spec 5 §3 — its path, "field names as they appear on disk, joined by dots", with `*` where a map's key goes and
    /// `#` where an array's position goes (G-197).
    public var path: String
    /// G-193 — "shown in words", as the menu shows it under its heading.
    public var title: String
    /// Its words with its headings' ("Drop channels: Video"), as the search shows a field it found.
    public var words: String
    /// How deep it sits under its headings.
    public var depth: Int
    public var value: FieldValue
    /// "with None where it may be null".
    public var nullable: Bool
    /// G-208 — "Not Set among the values of a part the object may leave out, which sends `unset`".
    public var unsettable: Bool
    /// An array, which Insert, Remove and Move name.
    public var isArray: Bool
    /// G-187 — a part whose UI a later version brings: dimmed with its version.
    public var later: String?
    /// The `*`s and `#`s in its path, in order.
    public var wildcards: [FieldWildcard]

    /// Whether Set a Field can pick it.
    public var canSet: Bool { value != .group && later == nil }

    /// What the search reads: its words and its path (G-193, "the search takes either").
    public var searchText: String { words + " " + path }
}

@MainActor
public enum EditFieldList {
    // MARK: - Words

    /// A part's words by its name on disk: "defaultPreset" is "Default preset" (G-193).
    public static func words(_ name: String) -> String {
        StringKey(rawValue: "edit.field." + name).map { Strings.text($0) } ?? name
    }

    /// One of a set of words as a menu shows it: "fadeThroughColor" is "Fade Through Color". A word with none of its
    /// own (a time format, "h:mm a") shows as it is written, as Settings shows it.
    public static func choice(_ word: String) -> String {
        switch word {
        case "linear": return Strings.text(.editEasingLinear)
        case "easeIn": return Strings.text(.editEasingIn)
        case "easeOut": return Strings.text(.editEasingOut)
        case "easeInOut": return Strings.text(.editEasingInOut)
        case "cut": return Strings.text(.editTransitionCut)
        case "dissolve": return Strings.text(.editTransitionDissolve)
        case "fadeThroughColor": return Strings.text(.editTransitionFadeThroughColor)
        case "crossfade": return Strings.text(.editAudioCrossfade)
        case "fadeThroughSilence": return Strings.text(.editAudioFadeThroughSilence)
        default:
            if let hue = SectionHue(rawValue: word) { return SectionWording.hue(hue) }
            return StringKey(rawValue: "edit.choice." + word).map { Strings.text($0) } ?? word
        }
    }

    // MARK: - An object's fields

    /// Spec 11 §4 — the fields `object`'s Set a Field offers, in the menu's order: what its table names, less "what is
    /// never edited or only read (Spec 5 §6, check 3) and what v1 refuses with `notInV1`".
    public static func fields(_ object: EditObject) -> [FieldTemplate] {
        // Walked once per object and words: every keystroke in a form reads them several times over.
        let stamp = Strings.text(.editBrowserField)
        if let (seen, fields) = walked[object], seen == stamp { return fields }
        let fields = make(object)
        walked[object] = (stamp, fields)
        return fields
    }

    /// Each object's fields, with the words they were made in (Spec 10 §18's pseudolanguages change them).
    private static var walked: [EditObject: (String, [FieldTemplate])] = [:]

    private static func make(_ object: EditObject) -> [FieldTemplate] {
        switch object {
        case .lists:
            return [plain("title", .text), plain("author", .text), plain("copyright", .text), plain("ccli", .text),
                    plain("trackThrough", .flag)]
        case .cues:
            // Section ▸ sets a section's identity and color, and the inspector its commands (Spec 11 §4).
            return [plain("label", .text), plain("section", .text, nullable: true), plain("note", .text),
                    plain("advanceAfterMs", .time, nullable: true), plain("trigger", .json)]
        case .folders, .inputs:
            return []
        case .playlists:
            return [plain("title", .text), plain("serviceDate", .text, nullable: true), plain("serviceTime", .text, nullable: true),
                    plain("archived", .flag)]
        case .items:
            return [plain("label", .text)]
        case .mediaDefaults:
            // Spec 8 §5 — "only its defaults are set and unset"; E9 — the sync offset's UI is v1.5's.
            func entry(_ name: String, _ value: FieldValue, later: String? = nil) -> FieldTemplate {
                var field = plain("defaults." + name, value, unsettable: true)
                field.title = words(name)
                field.words = field.title
                field.later = later
                return field
            }
            return [entry("trimInMs", .time), entry("trimOutMs", .time), entry("end", .json), entry("loop", .flag),
                    entry("gain", .number(min: -60, max: 60, unit: .editBrowserDecibels)), entry("grade", .reference(.grade)),
                    entry("thumbnailMs", .time), entry("defaultChannel", .reference(.channel)),
                    entry("syncOffsetMs", .whole(min: -1000, max: 1000, unit: .editBrowserMs), later: "1.5")]
        case .keys:
            // Spec 10 §11 — a keyboard binding's command, and its key; its device names it (`readOnlyField`).
            return [plain("command", .command), plain("key", .text)]
        case .slots:
            // Spec 5 §3 — "a slot, named by its channel": its parts but the channel, which names it.
            guard let table = EditFields.table(for: .stack), case .record(let parts, _) = table, case .list(let slot)? = parts["slots"] else {
                return []
            }
            return walk(slot, owner: nil, leaveOut: ["channel"])
        case .settings:
            return walk(EditFields.machine, owner: nil, leaveOut: ["defaultRole", "snapshots", "tracking.chase"])
        case .sectionColors:
            return walk(EditFields.library, owner: nil, leaveOut: [])
        default:
            guard let type = object.type, let table = EditFields.table(for: type) else { return [] }
            // Spec 10 §11, "What v1 doesn't edit" — an output's key and fill.
            return walk(table, owner: type, leaveOut: type == .output ? ["keyFillPartner", "keyMode"] : [])
        }
    }

    /// The arrays an object's Insert, Remove and Move name (Spec 11 §4): "a macro's commands, a channel's audio outputs, a
    /// layout's boxes, the timer and popup slots, the bindings".
    public static func arrays(_ object: EditObject) -> [FieldTemplate] {
        if object == .keys {
            var bindings = plain("bindings", .json)
            bindings.isArray = true
            bindings.title = words("bindings")
            bindings.words = bindings.title
            return [bindings]
        }
        return fields(object).filter(\.isArray)
    }

    /// The field at `path` among `object`'s.
    public static func field(_ object: EditObject, _ path: String) -> FieldTemplate? {
        fields(object).first { $0.path == path } ?? arrays(object).first { $0.path == path }
    }

    /// The template a concrete path fits: `layouts.1.boxes.0.frame.x` fits `layouts.*.boxes.#.frame.x`, with what
    /// stands for each `*` and `#`.
    public static func match(_ path: String, in fields: [FieldTemplate]) -> (FieldTemplate, [String])? {
        let parts = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        for field in fields {
            let pattern = field.path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard pattern.count == parts.count else { continue }
            var picks: [String] = []
            var fits = true
            for (want, have) in zip(pattern, parts) {
                switch want {
                case "*": picks.append(have)
                case "#":
                    guard let n = Int(have), n >= 0, String(n) == have else { fits = false; break }
                    picks.append(have)
                default:
                    if want != have { fits = false }
                }
                if !fits { break }
            }
            if fits { return (field, picks) }
        }
        return nil
    }

    // MARK: - The tables walked

    static func plain(_ path: String, _ value: FieldValue, nullable: Bool = false, unsettable: Bool = false) -> FieldTemplate {
        let title = words(path)
        return FieldTemplate(path: path, title: title, words: title, depth: 0, value: value, nullable: nullable, unsettable: unsettable,
                             isArray: false, later: nil, wildcards: [])
    }

    /// The fields a table names, depth first, an object's own parts at the top: `label` first, then the rest by their
    /// words. A record of parts is a heading over them, or one part when it has one ("Operator lock" for
    /// `operatorLock.enabled`); a map is its entries under a key, an array its items under a position.
    static func walk(_ table: EditField, owner: NumberedType?, leaveOut: Set<String>) -> [FieldTemplate] {
        var out: [FieldTemplate] = []
        let never = owner.map { EditFields.neverEdited(in: $0) } ?? []
        visit(table, path: [], title: "", words: [], depth: -1, nullable: false, unsettable: false, wildcards: [],
              leaveOut: leaveOut.union(never), owner: owner, into: &out)
        return out
    }

    /// Whether a record is a color's four parts.
    static func isColor(_ parts: [String: EditField]) -> Bool { Set(parts.keys) == ["r", "g", "b", "a"] }

    private static func visit(_ field: EditField, path: [String], title: String, words: [String], depth: Int, nullable: Bool,
                              unsettable: Bool, wildcards: [FieldWildcard], leaveOut: Set<String>, owner: NumberedType?,
                              into out: inout [FieldTemplate]) {
        let name = path.last ?? ""
        let text = path.joined(separator: ".")
        func add(_ value: FieldValue, array: Bool = false) {
            out.append(FieldTemplate(path: text, title: title, words: words.joined(separator: ": "), depth: max(0, depth), value: value,
                                     nullable: nullable, unsettable: unsettable, isArray: array, later: nil, wildcards: wildcards))
        }
        func child(_ inner: EditField, _ key: String, _ childTitle: String, _ childWords: [String], depth childDepth: Int,
                   nullable: Bool = false, unsettable: Bool = false, wildcard: FieldWildcard? = nil) {
            visit(inner, path: path + [key], title: childTitle, words: childWords, depth: childDepth, nullable: nullable,
                  unsettable: unsettable, wildcards: wildcards + (wildcard.map { [$0] } ?? []), leaveOut: leaveOut, owner: owner, into: &out)
        }
        switch field {
        case .readOnly, .literal:
            return
        case .optional(let inner):
            visit(inner, path: path, title: title, words: words, depth: depth, nullable: true, unsettable: unsettable, wildcards: wildcards,
                  leaveOut: leaveOut, owner: owner, into: &out)
        case .record(let parts, let optional):
            if isColor(parts) { return add(.color) }
            let keys = parts.keys.filter { key in
                guard !leaveOut.contains((path + [key]).joined(separator: ".")) else { return false }
                if case .readOnly? = parts[key] { return false }
                return true
            }.sorted { a, b in
                if a == "label" || b == "label" { return a == "label" && b != "label" }
                return self.words(a).localizedCaseInsensitiveCompare(self.words(b)) == .orderedAscending
            }
            if !path.isEmpty, keys.count == 1, let only = keys.first, let inner = parts[only] {
                // A record of one part shows as that part: its heading's words, or the part's under a position.
                let named = name != "*" && name != "#"
                child(inner, only, named ? title : self.words(only), named ? words : words + [self.words(only)], depth: depth,
                      nullable: nullable, unsettable: optional.contains(only))
                return
            }
            // The record's own row: a heading, or a value kept as JSON where it may be null or left out.
            if !path.isEmpty { add(nullable || unsettable ? .json : .group) }
            for key in keys {
                guard let inner = parts[key] else { continue }
                child(inner, key, self.words(key), words + [self.words(key)], depth: depth + 1, unsettable: optional.contains(key))
            }
        case .map(let element, let keys):
            add(.json)
            child(element, "*", Strings.text(.editBrowserEntry), words, depth: depth + 1, unsettable: true, wildcard: .key(keys))
        case .list(let element):
            // G-198 — the machine's slots are a count; their labels are their items'.
            add(owner == nil && path.count == 1 && (name == "timers" || name == "popups") ? .count : .json, array: true)
            child(element, "#", Strings.text(.editBrowserListItem), words, depth: depth + 1, wildcard: .position)
        case .commands:
            // Spec 5 §3 — a macro's commands, and one of them at its position.
            add(.json, array: true)
            visit(.command, path: path + ["#"], title: Strings.text(.editBrowserListItem), words: words, depth: depth + 1, nullable: false,
                  unsettable: false, wildcards: wildcards + [.position], leaveOut: leaveOut, owner: owner, into: &out)
        case .command:
            add(.command)
        case .either, .anything:
            add(.json)
        case .text:
            add(.text)
        case .flag:
            add(text == "operatorLock.enabled" ? .onlyOn : .flag)
        case .whole(let min, let max):
            if name == "ms" { return add(.time) }
            add(.whole(min: min, max: max, unit: name.hasSuffix("Ms") ? .editBrowserMs : nil))
        case .number(let min, let max):
            add(.number(min: min, max: max, unit: name == "gain" ? .editBrowserDecibels : nil))
        case .choice(let choices):
            if path.first == "sectionHues" { return add(.hue) }
            // Spec 10 §11, "What v1 doesn't edit" — "an output of kind `ndi` or `multiviewer`".
            let offered = owner == .output && name == "kind" ? choices.filter { $0 != "ndi" && $0 != "multiviewer" } : choices
            add(.choice(offered))
        case .wholeChoice(let numbers):
            add(.wholeChoice(numbers))
        case .reference(let type):
            add(.reference(type))
        }
    }
}

extension EditObject {
    /// The numbered type an object's edits name, for the objects that have one.
    public var type: NumberedType? {
        switch self {
        case .channels: return .channel
        case .presets: return .preset
        case .textStyles: return .textStyle
        case .grades: return .grade
        case .transitions: return .transition
        case .audioTransitions: return .audioTransition
        case .macros: return .macro
        case .stacks: return .stack
        case .outputs: return .output
        case .audioOutputs: return .audioOutput
        case .inputs: return .input
        case .lists: return .list
        default: return nil
        }
    }
}

/// G-196 — a value kept as JSON, as a typed line shows it and reads it.
enum FormJSON {
    static func text(_ value: JSONValue) -> String { JSONCanonical.line(value) }

    static func value(_ text: String) -> JSONValue? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        return try? JSONValue.parse(typed)
    }
}

/// Spec 11 §4 — "the color well for a color": a color's four parts, held as the JSON line the well reads and writes, so a
/// color opened from a command is sent back exactly as it was.
public enum FormColor {
    /// The line for a color record, or nil for what isn't one.
    public static func text(_ value: JSONValue) -> String? {
        guard let parts = value.objectValue, Set(parts.keys) == ["r", "g", "b", "a"], parts.values.allSatisfy({ $0.doubleValue != nil }) else {
            return nil
        }
        return JSONCanonical.line(value)
    }

    /// The color a line holds, each part 0 to 1.
    public static func value(_ text: String) -> JSONValue? {
        guard let value = FormJSON.value(text), let parts = value.objectValue, Set(parts.keys) == ["r", "g", "b", "a"],
              parts.values.allSatisfy({ ($0.doubleValue).map { (0...1).contains($0) } ?? false }) else { return nil }
        return value
    }

    /// The line for a color from its parts, each to three decimals, as the well writes it.
    public static func text(red: Double, green: Double, blue: Double, alpha: Double) -> String {
        func part(_ v: Double) -> JSONValue { .number((min(1, max(0, v)) * 1000).rounded() / 1000) }
        return JSONCanonical.line(.object(["r": part(red), "g": part(green), "b": part(blue), "a": part(alpha)]))
    }
}
