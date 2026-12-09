// OApp — Spec 11 §4 as corrected 2026-12-08 for Area 29: an edit's form, by its object. "An object's form picks, in
// order: which one ..., the action ..., the field ...", the edits of Spec 5 §3 and §4, its New sending "the body the
// app's own New makes, at the next free number" (G-200). A form's edit opens again as the form it came from (G-190).

import Foundation
import OCore

/// Spec 11 §4 — "the action": "Set a Field first, then New, Delete, Renumber, Swap and Duplicate where the object takes
/// them (Spec 5 §4, §6), then its own".
public enum EditFormAction: String, CaseIterable, Sendable {
    case set, create, delete, renumber, swap, duplicate, insert, remove, move
    case insertCue, folder, cueChannel, section, archive, insertItem, rename
}

@MainActor
public enum EditForms {
    // MARK: - The actions

    /// What `object`'s form can do, in the menu's order (Spec 11 §4, "the action").
    public static func actions(_ object: EditObject) -> [EditFormAction] {
        let numbered: [EditFormAction] = [.set, .create, .delete, .renumber, .swap, .duplicate]
        let arrays: [EditFormAction] = EditFieldList.arrays(object).isEmpty ? [] : [.insert, .remove, .move]
        switch object {
        case .lists: return numbered + [.insertCue, .folder]
        case .cues: return [.set, .cueChannel, .move, .duplicate, .remove, .section]
        case .folders: return [.create, .delete, .rename]
        case .channels, .presets, .textStyles, .grades, .transitions, .audioTransitions, .macros, .stacks: return numbered + arrays
        // An output's device is its own, so it isn't copied (Spec 10 §11).
        case .outputs, .audioOutputs: return [.set, .create, .delete, .renumber, .swap] + arrays
        case .mediaDefaults, .sectionColors: return [.set]
        case .settings: return [.set] + arrays
        case .playlists: return [.set, .create, .delete, .duplicate, .archive, .insertItem]
        case .items, .slots: return [.set, .move, .remove]
        case .keys: return [.set, .insert, .remove]
        case .inputs: return []
        }
    }

    /// The first of the object's own actions, after the menu's separator.
    static func separated(_ object: EditObject) -> EditFormAction? {
        switch object {
        case .lists: return .insertCue
        case .cues: return .cueChannel
        case .playlists: return .archive
        case .items, .slots: return .move
        case .keys: return .insert
        case .folders, .mediaDefaults, .sectionColors, .inputs: return nil
        default: return EditFieldList.arrays(object).isEmpty ? nil : .insert
        }
    }

    public static func title(_ action: EditFormAction) -> String {
        switch action {
        case .set: return Strings.text(.editActionSet)
        case .create: return Strings.text(.editActionCreate)
        case .delete: return Strings.text(.editActionDelete)
        case .renumber: return Strings.text(.editActionRenumber)
        case .swap: return Strings.text(.editActionSwap)
        case .duplicate: return Strings.text(.editActionDuplicate)
        case .insert: return Strings.text(.editActionInsert)
        case .remove: return Strings.text(.editActionRemove)
        case .move: return Strings.text(.editActionMove)
        case .insertCue: return Strings.text(.editActionInsertCue)
        case .folder: return Strings.text(.editActionFolder)
        case .cueChannel: return Strings.text(.editActionCueChannel)
        case .section: return Strings.text(.editActionSection)
        case .archive: return Strings.text(.editActionArchive)
        case .insertItem: return Strings.text(.editActionInsertItem)
        case .rename: return Strings.text(.editActionRename)
        }
    }

    /// The fields `object`'s Set a Field offers (G-193).
    public static func fields(_ object: EditObject, context: BrowserContext) -> [FieldTemplate] {
        EditFieldList.fields(object)
    }

    /// The action the form is set to.
    static func action(_ state: FormState, _ object: EditObject) -> EditFormAction? {
        guard let action = state.text("action").flatMap(EditFormAction.init(rawValue:)), actions(object).contains(action) else { return nil }
        return action
    }

    /// Whether the cue's, the item's, the slot's or the binding's own Move or Remove is meant, not an array's.
    static func ownsMoves(_ object: EditObject) -> Bool { [.cues, .items, .slots, .keys].contains(object) }

    // MARK: - What a form starts with, and a value set

    /// The values that pick which object: kept when the action changes.
    static let whichKeys: Set<String> = ["list", "cue", "folder", "number", "media", "playlist", "item", "stack", "channel", "key"]
    /// A pick that another depends on: another list has other cues.
    static let dependents: [String: [String]] = ["list": ["cue"], "playlist": ["item"], "stack": ["channel"]]

    /// An object's form as it opens: its first action, the first of what exists picked.
    public static func start(_ object: EditObject, context: BrowserContext) -> FormState {
        var state = FormState(.object(object))
        if let first = actions(object).first { state.values["action"] = .text(first.rawValue) }
        CommandForms.settle(&state, context: context)
        prefill(&state, object, context)
        CommandForms.settle(&state, context: context)
        return state
    }

    /// Sets one value, as a control does, and what follows: another object or action starts its rows afresh, another
    /// field its value, another array its position.
    public static func set(_ key: String, _ value: CommandValue, in state: FormState, context: BrowserContext) -> FormState {
        guard case .object(let object) = state.leaf else { return state }
        var next = state
        next.values[key] = value
        var fresh = false
        if key == "action" || whichKeys.contains(key) {
            for dependent in dependents[key] ?? [] { next.values[dependent] = nil }
            next.values = next.values.filter { whichKeys.contains($0.key) || $0.key == "action" || $0.key == "field" }
            fresh = true
        } else if key == "field" {
            next.values = next.values.filter { $0.key != "value" && $0.key != "notSet" && !$0.key.hasPrefix("at.") }
        } else if key == "array" {
            next.values = next.values.filter { !["position", "target", "value"].contains($0.key) && !$0.key.hasPrefix("at.") }
            fresh = true
        } else if key.hasPrefix("at."), let place = Int(key.dropFirst(3)) {
            next.values = next.values.filter { entry in
                guard entry.key.hasPrefix("at."), let other = Int(entry.key.dropFirst(3)) else { return entry.key != "position" && entry.key != "target" }
                return other <= place
            }
        }
        CommandForms.settle(&next, context: context)
        if fresh {
            prefill(&next, object, context)
            CommandForms.settle(&next, context: context)
        }
        if action(next, object) == .set, key == "field" || key.hasPrefix("at.") || fresh {
            current(&next, object, context)
            CommandForms.settle(&next, context: context)
        }
        return next
    }

    /// Whether the field at its picked place may be left out: a preset's `*` layout may not, "which every stack without
    /// one of its own draws" (Spec 1 §2).
    static func canUnset(_ field: FieldTemplate, _ state: FormState) -> Bool {
        field.unsettable && !(field.path == "layouts.*" && state.text("at.0") == "*")
    }

    /// Set a Field's value starts at what the field holds now, so a person changes it rather than types it again; a
    /// field the object leaves out starts empty, as its control does.
    static func current(_ state: inout FormState, _ object: EditObject, _ context: BrowserContext) {
        guard let field = EditFieldList.fields(object).first(where: { $0.path == state.text("field") }), let path = concrete(field, state),
              let value = tree(object, state, context).flatMap({ descend($0, path) }), !value.isNull, let shown = formValue(field, value) else { return }
        state.values["value"] = shown
    }

    /// What an action's typed fields start with: Renumber the next free number, Rename the folder's path, Insert a new
    /// item as the table makes one.
    static func prefill(_ state: inout FormState, _ object: EditObject, _ context: BrowserContext) {
        switch action(state, object) {
        case .renumber?:
            if state.typed("to") == nil { state.values["to"] = .text(String(nextNumber(object, context))) }
        case .rename?:
            if state.typed("to") == nil, let folder = state.text("folder") { state.values["to"] = .text(folder) }
        case .insert?:
            guard state.typed("value") == nil, object != .keys, let path = arrayPath(state), let element = element(object, path) else { return }
            if elementValue(element, name: "") == .json { state.values["value"] = .text(FormJSON.text(fresh(element, name: ""))) }
        default:
            break
        }
    }

    // MARK: - What exists

    /// The numbers in use of an object's type.
    static func numbers(_ object: EditObject, _ context: BrowserContext) -> [Int] {
        let c = context.catalog
        switch object {
        case .lists: return c.lists.filter { !$0.local }.map(\.number)
        case .channels: return c.channels.map(\.number)
        case .presets: return c.presets.map(\.number)
        case .textStyles: return c.textStyles.map(\.number)
        case .grades: return c.grades.map(\.number)
        case .transitions: return c.transitions.map(\.number)
        case .audioTransitions: return c.audioTransitions.map(\.number)
        case .macros: return c.macros.map(\.number)
        case .stacks: return c.stacks.map(\.number)
        case .outputs: return c.outputs.map(\.number)
        case .audioOutputs: return c.audioOutputs.map(\.number)
        case .inputs: return c.inputs.map(\.number)
        default: return []
        }
    }

    /// "the next free number": one past the highest in use.
    static func nextNumber(_ object: EditObject, _ context: BrowserContext) -> Int { (numbers(object, context).max() ?? 0) + 1 }

    /// Spec 5 §6 — the objects that ship built in and stay protected: preset 1, transitions 1–3.
    static func builtIn(_ object: EditObject) -> [Int] {
        switch object {
        case .presets: return [1]
        case .transitions: return [1, 2, 3]
        default: return []
        }
    }

    /// An object's objects as a picker offers them, by number and label.
    static func objects(_ object: EditObject, _ context: BrowserContext) -> [FormChoice] {
        let c = context.catalog
        switch object {
        case .lists: return CommandForms.lists(context)
        case .channels: return CommandForms.channels(context, all: false)
        case .presets: return CommandForms.numbered(c.presets.map { ($0.number, $0.label) })
        case .textStyles: return CommandForms.numbered(c.textStyles.map { ($0.number, $0.label) })
        case .grades: return CommandForms.numbered(c.grades.map { ($0.number, $0.label) })
        case .transitions: return CommandForms.transitions(context)
        case .audioTransitions: return CommandForms.audioTransitions(context)
        case .macros:
            // G-192 — the library's macros and the machine's.
            let machine = Set(c.machineMacros.map(\.number))
            return CommandForms.numbered(c.macros.map { ($0.number, $0.label) }).map { choice in
                var choice = choice
                if case .int(let n) = choice.value, machine.contains(n) { choice.detail = Strings.text(.editBrowserOnThisMac) }
                return choice
            }
        case .stacks: return CommandForms.stacks(context)
        case .outputs: return CommandForms.outputs(context)
        case .audioOutputs: return CommandForms.audioOutputs(context)
        default: return []
        }
    }

    /// "a picker of what exists for a reference".
    static func references(_ type: NumberedType, _ context: BrowserContext) -> [FormChoice] {
        switch type {
        case .channel: return objects(.channels, context)
        case .preset: return objects(.presets, context)
        case .textStyle: return objects(.textStyles, context)
        case .grade: return objects(.grades, context)
        case .transition: return objects(.transitions, context)
        case .audioTransition: return objects(.audioTransitions, context)
        case .macro: return objects(.macros, context)
        case .list: return objects(.lists, context)
        case .stack: return objects(.stacks, context)
        case .output: return objects(.outputs, context)
        case .audioOutput: return objects(.audioOutputs, context)
        case .input: return CommandForms.numbered(context.catalog.inputs.map { ($0.number, $0.label) })
        }
    }

    static func cueChoices(_ context: BrowserContext, _ state: FormState) -> [CueChoice]? {
        state.int("list").flatMap { context.cues[$0] }
    }

    static func playlist(_ state: FormState, _ context: BrowserContext) -> Playlist? {
        guard let uuid = state.text("playlist") else { return nil }
        return context.catalog.playlist(uuid: uuid)?.playlist
    }

    /// A playlist item in words: a header's label, a list's title.
    static func itemWords(_ item: PlaylistItem, _ context: BrowserContext) -> String {
        switch item.kind {
        case .header(let label): return label
        case .linked(let number, let listUuid):
            let list = listUuid.flatMap { context.catalog.list(uuid: $0.uuidString.lowercased()) }
                ?? context.catalog.lists.first { !$0.local && $0.number == number }
            return list?.title ?? String(number)
        case .local(let uuid): return context.catalog.list(uuid: uuid.uuidString.lowercased())?.title ?? ""
        }
    }

    static func stack(_ state: FormState, _ context: BrowserContext) -> Stack? {
        state.int("stack").flatMap { n in context.catalog.stacks.first { $0.number == n } }
    }

    static func channelWords(_ number: Int, _ context: BrowserContext) -> String {
        EditModeWording.numbered(number, context.catalog.channels.first { $0.number == number }?.label ?? "")
    }

    static var keyboard: String { "keyboard" }

    /// Spec 10 §11 — v1 edits the keyboard's bindings; another device's are kept as data.
    static func keyBindings(_ context: BrowserContext) -> [KeyBinding] {
        context.catalog.keys.filter { $0.device == keyboard && $0.key != nil }
    }

    // MARK: - Rows

    static func pick(_ key: String, _ choices: [FormChoice], _ width: FormControl.Width = .wide, enabled: Bool = true) -> FormControl {
        FormControl(key, .pick(choices), width: width, enabled: enabled)
    }

    static func field(_ key: String, _ placeholder: String = "", numeric: Bool = false, _ width: FormControl.Width = .wide,
                      enabled: Bool = true) -> FormControl {
        FormControl(key, .field(placeholder: placeholder, numeric: numeric), width: width, enabled: enabled)
    }

    static func row(_ label: StringKey, _ controls: [FormControl]) -> FormRow { FormRow(Strings.text(label), controls) }

    /// The form's rows: which one, the action, and the action's own.
    public static func rows(_ object: EditObject, _ state: FormState, context: BrowserContext) -> [FormRow] {
        let all = actions(object)
        guard !all.isEmpty else { return [] }
        let current = action(state, object)
        // A New, and a binding inserted, name no object that exists: the rows stay, switched off (Spec 10 §4).
        let names = current != .create && !(object == .keys && current == .insert)
        var rows = whichRows(object, state, context, enabled: names)
        let first = separated(object)
        let refused = isBuiltIn(object, state) ? Self.refusedOnBuiltIns : []
        rows.append(row(.editBrowserAction, [pick("action", all.map {
            FormChoice(.text($0.rawValue), title($0), separatorBefore: $0 == first, isDisabled: refused.contains($0))
        }, .medium)]))
        guard let current else { return rows }
        if refused.contains(current) { return rows + [.note(Strings.text(.rejectedProtected))] }
        return rows + actionRows(object, current, state, context)
    }

    /// Spec 5 §6 — "Preset 1 and Transitions 1–3 can't be deleted, renumbered or swapped".
    static let refusedOnBuiltIns: Set<EditFormAction> = [.delete, .renumber, .swap]

    /// Whether the object picked is one Spec 5 §6 protects.
    static func isBuiltIn(_ object: EditObject, _ state: FormState) -> Bool {
        guard let number = state.int("number") else { return false }
        return builtIn(object).contains(number)
    }

    /// Spec 11 §4 — "which one, from what exists: a numbered object by its number and label, a cue by its list and then
    /// its number and label, a slot by its stack and then its channel, a binding by its key, an item by its playlist and
    /// then its place".
    static func whichRows(_ object: EditObject, _ state: FormState, _ context: BrowserContext, enabled: Bool) -> [FormRow] {
        func which(_ label: StringKey, _ key: String, _ choices: [FormChoice]) -> FormRow {
            row(label, [pick(key, choices, enabled: enabled)])
        }
        let c = context.catalog
        switch object {
        case .lists:
            return [which(.editBrowserList, "list", objects(.lists, context))]
        case .cues:
            let cues = cueChoices(context, state)?.map { FormChoice(.text($0.uuid.uuidString.lowercased()), EditModeWording.numbered($0.number, $0.label)) }
            return [which(.editBrowserList, "list", objects(.lists, context)), which(.editBrowserCueNumber, "cue", cues ?? [])]
        case .folders:
            return [which(.editBrowserFolder, "folder", c.folders.map { FormChoice(.text($0), $0) })]
        case .mediaDefaults:
            return [which(.editContentFormItem, "media", CommandForms.pool(context))]
        case .sectionColors, .settings, .inputs:
            return []
        case .playlists:
            return [which(.editBrowserPlaylistName, "playlist", playlists(context))]
        case .items:
            let items = playlist(state, context)?.items.enumerated().compactMap { index, item -> FormChoice? in
                if case .local = item.kind { return nil }
                return FormChoice(.text(item.uuid.uuidString.lowercased()), EditModeWording.numbered(index + 1, itemWords(item, context)))
            }
            return [which(.editBrowserPlaylistName, "playlist", playlists(context)), which(.editBrowserItem, "item", items ?? [])]
        case .slots:
            let channels = stack(state, context)?.slots.map { FormChoice(.int($0.channel), channelWords($0.channel, context)) }
            return [which(.editFormStack, "stack", objects(.stacks, context)), which(.editFormChannel, "channel", channels ?? [])]
        case .keys:
            return [which(.editBrowserKey, "key", keyBindings(context).compactMap { binding in
                binding.key.map { FormChoice(.text($0), $0, detail: CommandText.print(binding.command)) }
            })]
        default:
            return [which(singular(object), "number", objects(object, context))]
        }
    }

    static func playlists(_ context: BrowserContext) -> [FormChoice] {
        context.catalog.playlists.map { FormChoice(.text($0.playlist.uuid.uuidString.lowercased()), $0.playlist.title) }
    }

    /// The word for one of a numbered object.
    static func singular(_ object: EditObject) -> StringKey {
        switch object {
        case .channels: return .editFormChannel
        case .presets: return .editBrowserOnePreset
        case .textStyles: return .editBrowserOneTextStyle
        case .grades: return .editFormGrade
        case .transitions: return .editFormTransition
        case .audioTransitions: return .editFormAudioTransition
        case .macros: return .editBrowserOneMacro
        case .stacks: return .editFormStack
        case .outputs: return .editFormOutput
        case .audioOutputs: return .editBrowserAudioOutput
        default: return .editBrowserList
        }
    }

    static func actionRows(_ object: EditObject, _ action: EditFormAction, _ state: FormState, _ context: BrowserContext) -> [FormRow] {
        switch action {
        case .set:
            return setRows(object, state, context)
        case .create:
            return createRows(object, state, context)
        case .delete:
            return [.note(Strings.text(object == .folders ? .editBrowserDeleteFolderNote : .editBrowserDeleteNote))]
        case .renumber:
            return [row(.editBrowserTo, [field("to", numeric: true, .number)])]
        case .swap:
            // Spec 5 §6 — "Preset 1 and Transitions 1–3 can't be deleted, renumbered or swapped": With leaves them out.
            let current = state.values["number"] ?? state.values["list"]
            let held = builtIn(object).map(CommandValue.int)
            return [row(.editBrowserWith, [pick("with", objects(object, context).filter { $0.value != current && !held.contains($0.value) })])]
        case .duplicate:
            switch object {
            case .playlists: return [row(.editBrowserTitle, [field("title")])]
            case .cues: return [.note(Strings.text(.editBrowserDuplicateCueNote))]
            default: return [row(.editBrowserTo, [field("to", Strings.text(.editBrowserNextFree), numeric: true, .number)])]
            }
        case .insert:
            return insertRows(object, state, context)
        case .remove:
            guard !ownsMoves(object) else { return [] }
            return arrayRows(object, state, context) + [row(.editBrowserAt, [pick("position", elements(object, state, context))])]
        case .move:
            guard !ownsMoves(object) else { return [row(.editBrowserTo, [pick("target", ownTargets(object, state, context))])] }
            let elements = elements(object, state, context)
            let from = state.int("position") ?? 0
            let titles = elements.map(\.title)
            return arrayRows(object, state, context) + [row(.editBrowserFrom, [pick("position", elements)]),
                                                        row(.editBrowserTo, [pick("target", targets(titles, from: from))])]
        case .insertCue:
            let titles = cueChoices(context, state)?.map { EditModeWording.numbered($0.number, $0.label) }
            return [row(.editBrowserAt, [pick("position", titles.map { insertPositions($0) } ?? [])])]
        case .folder:
            return [row(.editBrowserFolder, [pick("to", folders(context))])]
        case .cueChannel:
            return cueChannelRows(state, context)
        case .section:
            return sectionRows(state, context)
        case .archive:
            return [row(.editBrowserTitle, [field("title", Strings.text(.editBrowserArchiveTitle))])]
        case .insertItem:
            var rows = [row(.editBrowserKind, [FormControl("kind", .segments([
                FormChoice(.text("list"), Strings.text(.editBrowserList)), FormChoice(.text("header"), Strings.text(.editBrowserHeader)),
            ]), width: .wide)])]
            if state.text("kind") == "header" {
                rows.append(row(.editBrowserLabel, [field("label")]))
            } else {
                rows.append(row(.editBrowserList, [pick("itemList", objects(.lists, context))]))
            }
            let titles = playlist(state, context)?.items.enumerated().map { EditModeWording.numbered($0.offset + 1, itemWords($0.element, context)) }
            rows.append(row(.editBrowserAt, [pick("position", titles.map { insertPositions($0) } ?? [])]))
            return rows
        case .rename:
            return [row(.editBrowserNewPath, [field("to")])]
        }
    }

    /// The library's folders, and its top level.
    static func folders(_ context: BrowserContext) -> [FormChoice] {
        var top = [FormChoice(.text(""), Strings.text(.editBrowserTopLevel))]
        var inner = context.catalog.folders.map { FormChoice(.text($0), $0) }
        if !inner.isEmpty { inner[0].separatorBefore = true }
        top += inner
        return top
    }

    /// G-197 — "a position picked from what is there, Before "…" or At the End".
    static func insertPositions(_ titles: [String]) -> [FormChoice] {
        titles.enumerated().map { FormChoice(.int($0.offset), Strings.text(.editBrowserBefore, $0.element)) }
            + [FormChoice(.int(titles.count), Strings.text(.editBrowserAtTheEnd), separatorBefore: !titles.isEmpty)]
    }

    /// Where an item moved from `from` can go: before one that comes before it, or after one that comes after.
    static func targets(_ titles: [String], from: Int) -> [FormChoice] {
        titles.enumerated().compactMap { index, title in
            if index == from { return nil }
            return FormChoice(.int(index), Strings.text(index < from ? .editBrowserBefore : .editBrowserAfter, title))
        }
    }

    /// A cue's, an item's or a slot's own Move: among its list's cues, its playlist's items, its stack's slots.
    static func ownTargets(_ object: EditObject, _ state: FormState, _ context: BrowserContext) -> [FormChoice] {
        switch object {
        case .cues:
            guard let cues = cueChoices(context, state), let from = cues.firstIndex(where: { $0.uuid.uuidString.lowercased() == state.text("cue") })
            else { return [] }
            return targets(cues.map { EditModeWording.numbered($0.number, $0.label) }, from: from)
        case .items:
            guard let items = playlist(state, context)?.items,
                  let from = items.firstIndex(where: { $0.uuid.uuidString.lowercased() == state.text("item") }) else { return [] }
            return targets(items.enumerated().map { EditModeWording.numbered($0.offset + 1, itemWords($0.element, context)) }, from: from)
        case .slots:
            guard let slots = stack(state, context)?.slots, let from = slots.firstIndex(where: { $0.channel == state.int("channel") }) else {
                return []
            }
            return targets(slots.map { channelWords($0.channel, context) }, from: from)
        default:
            return []
        }
    }

    // MARK: Set a Field

    /// Spec 11 §4 — "the field, for Set a Field, shown in words with its path dim beside it (G-193), and a value control
    /// for its type".
    static func setRows(_ object: EditObject, _ state: FormState, _ context: BrowserContext) -> [FormRow] {
        let fields = EditFieldList.fields(object)
        guard !fields.isEmpty else { return [] }
        let menu = fields.map { field in
            FormChoice(.text(field.path), field.title, detail: field.path, later: field.later, indent: field.depth, isGroup: field.value == .group)
        }
        var rows = [row(.editBrowserField, [pick("field", menu, .full)])]
        guard let field = fields.first(where: { $0.path == state.text("field") }) else { return rows }
        rows += wildcardRows(object, field, state, context)
        let notSet = canUnset(field, state) && field.value != .hue && state.flag("notSet")
        let label: StringKey = field.value == .command ? .editBrowserCommandLabel : field.value == .hue ? .editBrowserColor : .editBrowserValue
        var value = FormRow(Strings.text(label), valueControls(field, key: "value", context: context, enabled: !notSet))
        value.later = field.later
        rows.append(value)
        if canUnset(field, state), field.value != .hue {
            var unset = FormRow("", [FormControl("notSet", .check(Strings.text(.editBrowserNotSet)), width: .wide)])
            unset.later = field.later
            rows.append(unset)
        }
        return rows
    }

    /// G-197 — a row for each `*` and `#` in the field's path: "a key picked from what exists or typed for a map", "a
    /// position picked from what is there" for an array.
    static func wildcardRows(_ object: EditObject, _ field: FieldTemplate, _ state: FormState, _ context: BrowserContext) -> [FormRow] {
        let parts = field.path.split(separator: ".").map(String.init)
        var rows: [FormRow] = []
        var prefix: [String] = []
        var index = 0
        for part in parts {
            guard part == "*" || part == "#" else {
                prefix.append(part)
                continue
            }
            let key = "at.\(index)"
            let here = tree(object, state, context).flatMap { descend($0, prefix) }
            if part == "*" {
                let wildcard = index < field.wildcards.count ? field.wildcards[index] : .key(.axis)
                rows.append(FormRow(Strings.text(keyLabel(wildcard)), [FormControl(key, .combo(mapKeys(wildcard, here, context)), width: .medium)]))
                prefix.append(state.text(key) ?? "")
            } else {
                let items = here?.arrayValue ?? []
                let reference = elementReference(field, prefix)
                rows.append(row(.editBrowserListItem, [pick(key, items.enumerated().map {
                    FormChoice(.int($0.offset), summary($0.element, $0.offset, reference: reference, context))
                })]))
                prefix.append(state.int(key).map(String.init) ?? "")
            }
            index += 1
        }
        return rows
    }

    static func keyLabel(_ wildcard: FieldWildcard) -> StringKey {
        switch wildcard {
        case .key(.layout): return .editFormStack
        case .key(.sectionKey): return .editBrowserSection
        case .key(.axis): return .editBrowserAxis
        case .position: return .editBrowserListItem
        }
    }

    /// A map's keys: those it has, then those it could ("*" and every stack for a layout, Spec 1 §2; every section name
    /// the loaded lists use, Spec 7 §2; the axes Spec 1 §2 names).
    static func mapKeys(_ wildcard: FieldWildcard, _ map: JSONValue?, _ context: BrowserContext) -> [String] {
        var keys = (map?.objectValue?.keys).map { Array($0).sorted() } ?? []
        var more: [String]
        switch wildcard {
        case .key(.layout): more = ["*"] + context.catalog.stacks.map { String($0.number) }
        case .key(.sectionKey): more = CommandForms.sectionNames(context).map(SectionHue.key)
        case .key(.axis): more = ["wght", "wdth", "opsz"]
        case .position: more = []
        }
        for key in more where !keys.contains(key) { keys.append(key) }
        return keys
    }

    /// The numbered type an array's items name, for its items' words.
    static func elementReference(_ field: FieldTemplate, _ prefix: [String]) -> NumberedType? {
        if case .reference(let type) = field.value, field.path.hasSuffix(".#") || field.path == "#" { return type }
        return nil
    }

    /// An item of an array in words, its place first: a channel's audio output by its label, a macro's command in its
    /// text, a binding by its key, a slot by its channel.
    static func summary(_ value: JSONValue, _ index: Int, reference: NumberedType?, _ context: BrowserContext) -> String {
        var words = ""
        if let reference, let n = value.intValue {
            words = references(reference, context).first { $0.value == .int(n) }?.title ?? String(n)
            return EditModeWording.numbered(index + 1, words)
        }
        if let object = value.objectValue {
            if object["cmd"]?.stringValue != nil, let entry = try? JSONCoding.decode(GuardedCommand.self, from: value) {
                words = CommandText.print(entry) ?? ""
            } else if let found = ["label", "key", "name", "text", "host"].lazy.compactMap({ object[$0]?.stringValue }).first(where: { !$0.isEmpty }) {
                words = found
            } else if let channel = object["channel"]?.intValue {
                words = channelWords(channel, context)
            } else if let kind = object["binding"]?["kind"]?.stringValue {
                words = object["binding"]?["name"]?.stringValue ?? EditFieldList.choice(kind)
            }
        } else if let text = value.stringValue {
            words = text
        } else if let n = value.doubleValue {
            words = FormNumber.text(n)
        }
        return EditModeWording.numbered(index + 1, words)
    }

    /// The controls of a value of `field`'s kind, holding it under `key`.
    static func valueControls(_ field: FieldTemplate, key: String, context: BrowserContext, enabled: Bool) -> [FormControl] {
        func choices(_ list: [FormChoice]) -> FormControl {
            var all = list
            if field.nullable {
                if !all.isEmpty { all[0].separatorBefore = true }
                all.insert(FormChoice(.text(""), Strings.text(.editBrowserNone)), at: 0)
            }
            return FormControl(key, .pick(all), width: .wide, enabled: enabled)
        }
        func number(_ placeholder: String) -> FormControl {
            FormControl(key, .field(placeholder: placeholder, numeric: true), width: .number, enabled: enabled)
        }
        let none = field.nullable ? Strings.text(.editBrowserNone) : ""
        switch field.value {
        case .group:
            return []
        case .text:
            return [FormControl(key, .field(placeholder: none, numeric: false), width: .full, enabled: enabled)]
        case .flag:
            return [FormControl(key, .segments([FormChoice(.bool(true), Strings.text(.editFormOn)), FormChoice(.bool(false), Strings.text(.editFormOff))]),
                                width: .medium, enabled: enabled)]
        case .onlyOn:
            return [FormControl(key, .segments([FormChoice(.bool(true), Strings.text(.editFormOn))]), width: .short, enabled: enabled),
                    FormControl("", .unit(Strings.text(.editBrowserOnlyOnNote)), width: .wide)]
        case .whole(let min, let max, let unit):
            return [number(none.isEmpty ? "0" : none)] + units(unit, range(min.map(Double.init), max.map(Double.init)))
        case .number(let min, let max, let unit):
            return [number(none.isEmpty ? "0" : none)] + units(unit, range(min, max))
        case .time:
            return [number(field.nullable ? Strings.text(.editBrowserNone) : "0"), FormControl("", .unit(Strings.text(.editBrowserSecondsUnit)), width: .short)]
        case .choice(let words):
            return [choices(words.map { FormChoice(.text($0), EditFieldList.choice($0)) })]
        case .wholeChoice(let numbers):
            return [choices(numbers.map { FormChoice(.int($0), String($0)) })]
        case .reference(let type):
            return [choices(references(type, context))]
        case .color:
            return [FormControl(key, .color(none: field.nullable), width: .medium, enabled: enabled)]
        case .json:
            return [FormControl(key, .typed(.json), width: .full, enabled: enabled)]
        case .command:
            return [FormControl(key, .typed(.command), width: .full, enabled: enabled)]
        case .count:
            return [number("1"), FormControl("", .unit(Strings.text(.editBrowserSlotsRange)), width: .short)]
        case .hue:
            var hues = SectionHue.allCases.map { FormChoice(.text($0.rawValue), SectionWording.hue($0)) }
            if field.unsettable {
                hues[0].separatorBefore = true
                hues.insert(FormChoice(.text(""), Strings.text(.editBrowserNotSet), detail: SectionWording.hue(nil)), at: 0)
            }
            return [FormControl(key, .pick(hues), width: .medium, enabled: enabled)]
        }
    }

    static func units(_ unit: StringKey?, _ range: String?) -> [FormControl] {
        var out: [FormControl] = []
        if let unit { out.append(FormControl("", .unit(Strings.text(unit)), width: .short)) }
        if let range { out.append(FormControl("", .unit(range), width: .medium)) }
        return out
    }

    /// "a number field with its range": "1 to 65535", "0 or more".
    static func range(_ min: Double?, _ max: Double?) -> String? {
        switch (min, max) {
        case let (min?, max?): return Strings.text(.editBrowserRange, FormNumber.text(min), FormNumber.text(max))
        case let (min?, nil): return Strings.text(.editBrowserOrMore, FormNumber.text(min))
        case let (nil, max?): return Strings.text(.editBrowserOrLess, FormNumber.text(max))
        case (nil, nil): return nil
        }
    }

    // MARK: New

    static func createRows(_ object: EditObject, _ state: FormState, _ context: BrowserContext) -> [FormRow] {
        let number = row(.editBrowserNumber, [field("to", Strings.text(.editBrowserNextFree), numeric: true, .number)])
        switch object {
        case .lists:
            return [row(.editBrowserTitle, [field("title")]), row(.editBrowserFolder, [pick("into", folders(context))]), number]
        case .playlists:
            return [row(.editBrowserTitle, [field("title")])]
        case .folders:
            return [row(.editBrowserFolderPath, [field("path")])]
        case .outputs:
            // G-200 — as Settings adds one, "from the devices the engine reports".
            let devices = context.devices
            let screens = (devices?.screens ?? []).map { FormChoice(.text($0.device), $0.name, detail: $0.device) }
            var ports = (devices?.ports ?? []).filter { !$0.modes.isEmpty }.map { FormChoice(.text($0.device), $0.name, detail: $0.device) }
            if !screens.isEmpty, !ports.isEmpty { ports[0].separatorBefore = true }
            return [row(.editBrowserDevice, [pick("device", screens + ports)]), number, .note(Strings.text(.editBrowserNewNote))]
        case .audioOutputs:
            let devices = (context.devices?.audio ?? []).map { FormChoice(.text($0.uid), $0.name) }
            return [row(.editBrowserDevice, [pick("device", devices)]), number, .note(Strings.text(.editBrowserNewNote))]
        default:
            return [number, .note(Strings.text(.editBrowserNewNote))]
        }
    }

    // MARK: Insert, Remove and Move on an array

    /// The array an Insert, Remove or Move names.
    static func arrayPath(_ state: FormState) -> String? { state.text("array") }

    /// "List" and the keys and positions its path needs.
    static func arrayRows(_ object: EditObject, _ state: FormState, _ context: BrowserContext) -> [FormRow] {
        let arrays = EditFieldList.arrays(object)
        var rows = [row(.editBrowserArray, [pick("array", arrays.map { FormChoice(.text($0.path), $0.words, detail: $0.path) })])]
        if let array = arrays.first(where: { $0.path == arrayPath(state) }) { rows += wildcardRows(object, array, state, context) }
        return rows
    }

    /// The items of the picked array, as a picker offers them.
    static func elements(_ object: EditObject, _ state: FormState, _ context: BrowserContext) -> [FormChoice] {
        guard let array = EditFieldList.arrays(object).first(where: { $0.path == arrayPath(state) }), let path = concrete(array, state),
              let items = tree(object, state, context).flatMap({ descend($0, path) })?.arrayValue else { return [] }
        let reference: NumberedType?
        if case .reference(let type)? = element(object, array.path) { reference = type } else { reference = nil }
        return items.enumerated().map { FormChoice(.int($0.offset), summary($0.element, $0.offset, reference: reference, context)) }
    }

    static func insertRows(_ object: EditObject, _ state: FormState, _ context: BrowserContext) -> [FormRow] {
        if object == .keys {
            // Spec 10 §11 — a keyboard binding: its key and its command, inserted among the bindings.
            let titles = context.catalog.keys.enumerated().map { summary((try? JSONCoding.encode($0.element)) ?? .null, $0.offset, reference: nil, context) }
            return [row(.editBrowserKey, [field("newKey", "f5", .medium)]),
                    row(.editBrowserCommandLabel, [FormControl("value", .typed(.command), width: .full)]),
                    row(.editBrowserAt, [pick("position", insertPositions(titles))])]
        }
        var rows = arrayRows(object, state, context)
        guard let path = arrayPath(state), let element = element(object, path) else { return rows }
        let titles = elements(object, state, context).map(\.title)
        rows.append(row(.editBrowserAt, [pick("position", insertPositions(titles))]))
        let template = elementTemplate(element)
        rows.append(FormRow(Strings.text(template.value == .command ? .editBrowserCommandLabel : .editBrowserValue),
                            valueControls(template, key: "value", context: context, enabled: true)))
        return rows
    }

    /// The part of an object's table at `path`, its `*`s and `#`s stepping into a map's or an array's items.
    static func element(_ object: EditObject, _ path: String) -> EditField? {
        guard var field = table(object) else { return nil }
        for part in path.split(separator: ".").map(String.init) + ["#"] {
            guard let next = step(field, part) else { return nil }
            field = next
        }
        return field
    }

    static func step(_ field: EditField, _ part: String) -> EditField? {
        switch field {
        case .optional(let inner), .readOnly(let inner): return step(inner, part)
        case .record(let parts, _): return parts[part]
        case .map(let element, _): return part == "*" ? element : nil
        case .list(let element): return part == "#" ? element : nil
        case .commands: return part == "#" ? .command : nil
        default: return nil
        }
    }

    /// The table of an object, where it has one.
    static func table(_ object: EditObject) -> EditField? {
        switch object {
        case .settings: return EditFields.machine
        case .sectionColors: return EditFields.library
        case .keys: return EditFields.keys
        default: return object.type.flatMap { EditFields.table(for: $0) }
        }
    }

    /// An item's value control: a picker for a reference, a field for a number or a word, a typed line for a command,
    /// and JSON for the rest, which starts as the table's new item.
    static func elementTemplate(_ element: EditField) -> FieldTemplate {
        FieldTemplate(path: "#", title: "", words: "", depth: 0, value: elementValue(element, name: ""), nullable: false, unsettable: false,
                      isArray: false, later: nil, wildcards: [])
    }

    static func elementValue(_ element: EditField, name: String) -> FieldValue {
        switch element {
        case .reference(let type): return .reference(type)
        case .whole(let min, let max): return .whole(min: min, max: max, unit: nil)
        case .text: return .text
        case .command: return .command
        default: return .json
        }
    }

    /// A new item as the table makes it: each part it needs at its first value ("A new box", Spec 11 §4).
    static func fresh(_ field: EditField, name: String) -> JSONValue {
        switch field {
        case .text: return .string("")
        case .flag: return .bool(false)
        case .whole(let min, let max):
            let start = ["opacity", "w", "h", "a"].contains(name) ? 1 : 0
            return .number(Double(Swift.min(max ?? Int.max, Swift.max(min ?? 0, start))))
        case .number(let min, let max):
            let start: Double = ["opacity", "w", "h", "a"].contains(name) ? 1 : 0
            return .number(Swift.min(max ?? .infinity, Swift.max(min ?? 0, start)))
        case .choice(let words): return words.first.map(JSONValue.string) ?? .null
        case .wholeChoice(let numbers): return numbers.first.map { .number(Double($0)) } ?? .null
        case .reference: return .number(1)
        case .optional, .anything: return .null
        case .record(let parts, let optional):
            var out: [String: JSONValue] = [:]
            for (key, part) in parts where !optional.contains(key) { out[key] = fresh(part, name: key) }
            return .object(out)
        case .map: return .object([:])
        case .list, .commands: return .array([])
        case .either(let shapes): return shapes.first.map { fresh($0, name: name) } ?? .null
        case .literal(let word): return .string(word)
        case .command: return .object(["cmd": .string("playlist.next")])
        case .readOnly(let inner): return fresh(inner, name: name)
        }
    }

    // MARK: A cue's Channel and Section

    /// Spec 5 §4's `cueChannel`, "as the inspector's Channel column sets it": a write of media or text, a clear or a hold.
    static func cueChannelRows(_ state: FormState, _ context: BrowserContext) -> [FormRow] {
        var rows = [row(.editFormChannel, [pick("writeChannel", CommandForms.channels(context, all: false))]),
                    row(.editBrowserMode, [FormControl("state", .segments([
                        FormChoice(.text("write"), Strings.text(.editBrowserWriteState)), FormChoice(.text("clear"), Strings.text(.editBrowserClear)),
                        FormChoice(.text("hold"), Strings.text(.editBrowserHold)),
                    ]), width: .wide)])]
        guard state.text("state") == "write" || state.values["state"] == nil else { return rows }
        rows.append(row(.editBrowserContent, [FormControl("content", .segments([
            FormChoice(.text("media"), Strings.text(.editContentFormMedia)), FormChoice(.text("text"), Strings.text(.editContentFormText)),
        ]), width: .wide)]))
        if state.text("content") == "text" {
            rows.append(row(.editContentFormBody, [field("writeBody", "", .full)]))
        } else {
            rows.append(row(.editContentFormItem, [pick("writeMedia", CommandForms.pool(context))]))
        }
        return rows
    }

    static let sectionVerbs = ["duplicate", "move", "remove", "start", "join", "hue"]

    /// Spec 5 §4 — `edit.section`'s six verbs, as the Cues page's Section ▸ menu offers them (Spec 11 §4).
    static func sectionRows(_ state: FormState, _ context: BrowserContext) -> [FormRow] {
        let titles: [String: StringKey] = ["duplicate": .editBrowserSectionDuplicate, "move": .editBrowserSectionMove, "remove": .editBrowserSectionRemove,
                                           "start": .editBrowserSectionStart, "join": .editBrowserSectionJoin, "hue": .editBrowserSectionHue]
        var rows = [row(.editBrowserMode, [pick("do", sectionVerbs.map { FormChoice(.text($0), Strings.text(titles[$0] ?? .editBrowserSectionMove)) },
                                               .medium)])]
        switch state.text("do") {
        case "move"?:
            rows.append(row(.editBrowserTo, [pick("target", sectionTargets(state, context))]))
        case "hue"?:
            var hues = SectionHue.allCases.map { FormChoice(.text($0.rawValue), SectionWording.hue($0)) }
            hues[0].separatorBefore = true
            hues.insert(FormChoice(.text(""), Strings.text(.editBrowserNone)), at: 0)
            rows.append(row(.editBrowserColor, [pick("hue", hues, .medium)]))
        default:
            break
        }
        return rows
    }

    /// Spec 5 §4 — a section moved "to before the cue now at a position", counted without its own cues.
    static func sectionTargets(_ state: FormState, _ context: BrowserContext) -> [FormChoice] {
        guard let cues = cueChoices(context, state), let cue = cues.first(where: { $0.uuid.uuidString.lowercased() == state.text("cue") }) else {
            return []
        }
        let block = cue.sectionRange
        let rest = cues.enumerated().filter { !block.contains($0.offset) }.map { EditModeWording.numbered($0.element.number, $0.element.label) }
        return insertPositions(rest).filter { $0.value != .int(block.lowerBound) }
    }

    // MARK: - The edit built

    static func needs(_ label: StringKey) -> FormProblem { .needs(Strings.text(label)) }

    /// The edit the form's values build, or what it still needs.
    public static func command(_ object: EditObject, _ state: FormState, context: BrowserContext) throws -> Command {
        guard let action = action(state, object) else { throw needs(.editBrowserAction) }
        return .edit(try edit(object, action, state, context))
    }

    static func picked(_ state: FormState, _ key: String, _ label: StringKey) throws -> Int {
        guard case .int(let n)? = state.values[key] else { throw needs(label) }
        return n
    }

    static func text(_ state: FormState, _ key: String, _ label: StringKey) throws -> String {
        guard let text = state.text(key), !text.isEmpty else { throw needs(label) }
        return text
    }

    static func uuid(_ state: FormState, _ key: String, _ label: StringKey) throws -> UUID {
        guard let uuid = state.text(key).flatMap(UUID.init(uuidString:)) else { throw needs(label) }
        return uuid
    }

    /// A number typed under `key`, or nil when nothing was.
    static func optionalNumber(_ state: FormState, _ key: String) throws -> Int? {
        guard let typed = state.typed(key) else { return nil }
        guard let n = Int(typed), n >= 1 else { throw FormProblem.bad(Strings.text(.editBrowserBadCount, typed)) }
        return n
    }

    /// Which object the form names.
    static func address(_ object: EditObject, _ state: FormState) throws -> EditAddress {
        switch object {
        case .lists: return .list(try picked(state, "list", .editBrowserList))
        case .cues: return .cue(list: try picked(state, "list", .editBrowserList), cue: try uuid(state, "cue", .editBrowserCueNumber))
        case .folders: return .folder(try text(state, "folder", .editBrowserFolder))
        case .mediaDefaults: return .media(try text(state, "media", .editContentFormItem))
        case .sectionColors: return .library
        case .settings: return .machine
        case .playlists: return .playlist(try uuid(state, "playlist", .editBrowserPlaylistName))
        case .items: return .item(playlist: try uuid(state, "playlist", .editBrowserPlaylistName), item: try uuid(state, "item", .editBrowserItem))
        case .slots: return .slot(stack: try picked(state, "stack", .editFormStack), channel: try picked(state, "channel", .editFormChannel))
        case .keys: return .key(device: keyboard, key: try text(state, "key", .editBrowserKey))
        default:
            guard let type = object.type else { throw FormProblem.bad(Strings.text(.editBrowserNotAvailable)) }
            return .numbered(type, try picked(state, "number", singular(object)))
        }
    }

    static func edit(_ object: EditObject, _ action: EditFormAction, _ state: FormState, _ context: BrowserContext) throws -> EditCommand {
        if refusedOnBuiltIns.contains(action), isBuiltIn(object, state) { throw FormProblem.bad(Strings.text(.rejectedProtected)) }
        switch action {
        case .set:
            guard let field = EditFieldList.fields(object).first(where: { $0.path == state.text("field") }), field.value != .group else {
                throw needs(.editBrowserField)
            }
            let address = try address(object, state)
            guard let path = concrete(field, state) else { throw needs(keyLabel(field.wildcards.first ?? .position)) }
            let text = path.joined(separator: ".")
            if canUnset(field, state), (field.value == .hue ? state.text("value") == "" : state.flag("notSet")) {
                return EditCommand(address, .unset(path: text))
            }
            return EditCommand(address, .set(path: text, value: try value(field, state, key: "value")))
        case .create:
            return try create(object, state, context)
        case .delete:
            return EditCommand(try address(object, state), .delete)
        case .renumber:
            guard let to = try optionalNumber(state, "to") else { throw needs(.editBrowserTo) }
            return EditCommand(try address(object, state), .renumber(to: to))
        case .swap:
            return EditCommand(try address(object, state), .swap(with: try picked(state, "with", .editBrowserWith)))
        case .duplicate:
            let address = try address(object, state)
            switch object {
            case .playlists: return EditCommand(address, .duplicate(to: nil, title: try text(state, "title", .editBrowserTitle), picks: .none))
            case .cues: return EditCommand(address, .duplicate(to: nil, title: nil, picks: .none))
            default: return EditCommand(address, .duplicate(to: try optionalNumber(state, "to"), title: nil, picks: .none))
            }
        case .insert:
            if object == .keys {
                // Spec 1 §3 — "`{device: "keyboard" ..., key, command}`".
                let key = try text(state, "newKey", .editBrowserKey)
                let command = try value(elementTemplate(.command), state, key: "value")
                let binding: JSONValue = .object(["device": .string(keyboard), "key": .string(key), "command": command])
                return EditCommand(.keys, .insert(path: "bindings", at: try picked(state, "position", .editBrowserAt), value: binding))
            }
            let (path, element) = try array(object, state)
            let at = try picked(state, "position", .editBrowserAt)
            return EditCommand(try arrayAddress(object, state), .insert(path: path, at: at, value: try value(elementTemplate(element), state, key: "value")))
        case .remove:
            if ownsMoves(object) { return EditCommand(try address(object, state), .remove(path: nil, at: nil)) }
            let (path, _) = try array(object, state)
            return EditCommand(try arrayAddress(object, state), .remove(path: path, at: try picked(state, "position", .editBrowserAt)))
        case .move:
            if ownsMoves(object) {
                return EditCommand(try address(object, state), .move(path: nil, from: nil, at: try picked(state, "target", .editBrowserTo)))
            }
            let (path, _) = try array(object, state)
            return EditCommand(try arrayAddress(object, state), .move(path: path, from: try picked(state, "position", .editBrowserFrom),
                                                                       at: try picked(state, "target", .editBrowserTo)))
        case .insertCue:
            let list = try picked(state, "list", .editBrowserList)
            let at = try picked(state, "position", .editBrowserAt)
            // As `CueEdits.newCue` makes it, joining the section of the cue before it, but with the uuid left to the
            // engine, so a macro that inserts a cue can run twice.
            var body: [String: JSONValue] = [:]
            if at > 0, let before = context.cues[list]?[safe: at - 1], let section = before.section {
                body["section"] = .string(section)
                if let identity = before.sectionUuid { body["sectionUuid"] = .string(identity.uuidString.lowercased()) }
                if let hue = before.sectionHue { body["sectionHue"] = .string(hue) }
            }
            return EditCommand(.list(list), .insert(path: "cues", at: at, value: .object(body)))
        case .folder:
            guard let to = state.text("to") else { throw needs(.editBrowserFolder) }
            return EditCommand(try address(object, state), .folder(to))
        case .cueChannel:
            let channel = try picked(state, "writeChannel", .editFormChannel)
            let cueState: CueChannelState
            switch state.text("state") ?? "write" {
            case "clear": cueState = .clear
            case "hold": cueState = .hold
            default:
                if state.text("content") == "text" {
                    cueState = .write(.text(fields: ["body": state.text("writeBody") ?? ""]), Riders())
                } else {
                    cueState = .write(.media(MediaContent(ref: try text(state, "writeMedia", .editContentFormItem))), Riders())
                }
            }
            return EditCommand(try address(object, state), .cueChannel(CueChannelEdit(channel: channel, state: cueState)))
        case .section:
            let action: SectionAction
            switch state.text("do") ?? "duplicate" {
            case "move": action = .move(at: try picked(state, "target", .editBrowserTo))
            case "remove": action = .remove
            case "start": action = .start
            case "join": action = .join
            case "hue": action = .hue(state.text("hue").flatMap { $0.isEmpty ? nil : $0 })
            default: action = .duplicate
            }
            return EditCommand(try address(object, state), .section(action))
        case .archive:
            return EditCommand(try address(object, state), .archive(title: state.typed("title"), picks: .none))
        case .insertItem:
            let at = try picked(state, "position", .editBrowserAt)
            let draft: PlaylistItem.Draft
            if state.text("kind") == "header" {
                draft = PlaylistItem.Draft(kind: .header(label: state.text("label") ?? ""))
            } else {
                let number = try picked(state, "itemList", .editBrowserList)
                let list = context.catalog.lists.first { !$0.local && $0.number == number }
                draft = PlaylistItem.Draft(kind: .linked(list: number, listUuid: list.flatMap { UUID(uuidString: $0.uuid) }))
            }
            let value = (try? JSONCoding.encode(draft)) ?? .null
            return EditCommand(try address(object, state), .insert(path: "items", at: at, value: value))
        case .rename:
            return EditCommand(try address(object, state), .rename(to: try text(state, "to", .editBrowserNewPath)))
        }
    }

    /// Spec 11 §4, G-200 — "New sends the body the app's own New makes, at the next free number": each made by the
    /// function the object's own page calls, with the number typed, or the engine's next free one.
    static func create(_ object: EditObject, _ state: FormState, _ context: BrowserContext) throws -> EditCommand {
        let number = try optionalNumber(state, "to")
        func made(_ sending: Sending?) throws -> EditCommand {
            guard case .edit(let edit)? = sending?.commands.first else { throw FormProblem.bad(Strings.text(.editBrowserNotAvailable)) }
            return edit
        }
        switch object {
        case .lists:
            var edit = try made(Edits.newList(in: state.text("into"), title: try text(state, "title", .editBrowserTitle)))
            edit.address = .list(number)
            return edit
        case .playlists:
            return try made(Edits.newPlaylist(title: try text(state, "title", .editBrowserTitle)))
        case .folders:
            return EditCommand(.folder(try text(state, "path", .editBrowserFolderPath)), .create(body: nil, folder: nil, title: nil))
        case .presets:
            var edit = try made(PresetEdits.create())
            edit.address = .numbered(.preset, number)
            return edit
        case .outputs:
            let device = try text(state, "device", .editBrowserDevice)
            var edit: EditCommand
            if let screen = context.devices?.screens.first(where: { $0.device == device }) {
                edit = try made(SettingsEdits.addOutput(screen: screen))
            } else if let port = context.devices?.ports.first(where: { $0.device == device }), let mode = port.modes.first {
                edit = try made(SettingsEdits.addOutput(port: port, format: mode))
            } else {
                throw needs(.editBrowserDevice)
            }
            edit.address = .numbered(.output, number)
            return edit
        case .audioOutputs:
            let uid = try text(state, "device", .editBrowserDevice)
            guard let device = context.devices?.audio.first(where: { $0.uid == uid }) else { throw needs(.editBrowserDevice) }
            var edit = try made(SettingsEdits.addAudioOutput(device: device.uid, label: device.name, channels: device.channels))
            edit.address = .numbered(.audioOutput, number)
            return edit
        default:
            guard let type = object.type else { throw FormProblem.bad(Strings.text(.editBrowserNotAvailable)) }
            return EditCommand(.numbered(type, number), .create(body: nil, folder: nil, title: nil))
        }
    }

    /// The picked array's concrete path and its items' part of the table.
    static func array(_ object: EditObject, _ state: FormState) throws -> (String, EditField) {
        guard let array = EditFieldList.arrays(object).first(where: { $0.path == arrayPath(state) }), let element = element(object, array.path)
        else { throw needs(.editBrowserArray) }
        guard let path = concrete(array, state) else { throw needs(keyLabel(array.wildcards.first ?? .position)) }
        return (path.joined(separator: "."), element)
    }

    /// Where an array's Insert, Remove and Move go: the object, or the bindings document for the bindings.
    static func arrayAddress(_ object: EditObject, _ state: FormState) throws -> EditAddress {
        object == .keys ? .keys : try address(object, state)
    }

    /// A field's path with each `*` and `#` as picked; nil while one isn't.
    static func concrete(_ field: FieldTemplate, _ state: FormState) -> [String]? {
        var index = 0
        var out: [String] = []
        for part in field.path.split(separator: ".").map(String.init) {
            if part == "*" {
                guard let key = state.typed("at.\(index)") else { return nil }
                out.append(key)
                index += 1
            } else if part == "#" {
                guard case .int(let n)? = state.values["at.\(index)"] else { return nil }
                out.append(String(n))
                index += 1
            } else {
                out.append(part)
            }
        }
        return out
    }

    /// The value a field's controls hold, as the edit sends it (Spec 5 §6, check 4, read here first so the sentence
    /// under the form says what is wrong before the engine does).
    static func value(_ field: FieldTemplate, _ state: FormState, key: String) throws -> JSONValue {
        let typed = state.typed(key)
        func inRange<T: Comparable>(_ n: T, _ min: T?, _ max: T?, _ words: String?) throws {
            if let min, n < min { throw FormProblem.bad(Strings.text(.editBrowserOutOfRange, words ?? "")) }
            if let max, n > max { throw FormProblem.bad(Strings.text(.editBrowserOutOfRange, words ?? "")) }
        }
        switch field.value {
        case .group:
            throw needs(.editBrowserField)
        case .text:
            let text = state.text(key) ?? ""
            return field.nullable && text.isEmpty ? .null : .string(text)
        case .flag, .onlyOn:
            return .bool(state.flag(key))
        case .whole(let min, let max, _):
            guard let typed else {
                if field.nullable { return .null }
                throw needs(.editBrowserValue)
            }
            guard let n = Int(typed) else { throw FormProblem.bad(Strings.text(.editBrowserBadWhole, typed)) }
            try inRange(n, min, max, range(min.map(Double.init), max.map(Double.init)))
            return .number(Double(n))
        case .number(let min, let max, _):
            guard let typed else {
                if field.nullable { return .null }
                throw needs(.editBrowserValue)
            }
            guard let n = FormNumber.value(typed) else { throw FormProblem.bad(Strings.text(.editBrowserBadNumber, typed)) }
            try inRange(n, min, max, range(min, max))
            return .number(n)
        case .time:
            guard let typed else {
                if field.nullable { return .null }
                throw needs(.editBrowserValue)
            }
            guard let ms = FormTime.ms(typed) else { throw FormProblem.bad(Strings.text(.editBrowserBadTime, typed)) }
            return .number(Double(ms))
        case .count:
            guard let typed else { throw needs(.editBrowserValue) }
            guard let n = Int(typed), (1...16).contains(n) else { throw FormProblem.bad(Strings.text(.editBrowserOutOfRange, Strings.text(.editBrowserSlotsRange))) }
            return .number(Double(n))
        case .choice, .hue:
            guard case .text(let word)? = state.values[key] else { throw needs(.editBrowserValue) }
            return word.isEmpty ? .null : .string(word)
        case .wholeChoice, .reference:
            switch state.values[key] {
            case .int(let n)?: return .number(Double(n))
            case .text("")? where field.nullable: return .null
            default: throw needs(.editBrowserValue)
            }
        case .color:
            guard let typed else {
                if field.nullable { return .null }
                throw needs(.editBrowserValue)
            }
            guard let color = FormColor.value(typed) else { throw FormProblem.bad(Strings.text(.editBrowserBadColor)) }
            return color
        case .json:
            guard let typed else { throw needs(.editBrowserValue) }
            guard let value = FormJSON.value(typed) else { throw FormProblem.bad(Strings.text(.editBrowserBadJSON)) }
            return value
        case .command:
            guard let typed else { throw needs(.editBrowserCommandLabel) }
            switch CommandText.parse(typed) {
            case .success(let entry):
                guard let value = try? JSONCoding.encode(entry) else { throw FormProblem.bad(Strings.text(.editBrowserNotAvailable)) }
                return value
            case .failure(let rejection):
                throw FormProblem.bad(rejection.message)
            }
        }
    }

    // MARK: - An object's JSON, for its keys and positions

    /// The object the form names, as its JSON reads: where a map's keys and an array's items are picked from.
    static func tree(_ object: EditObject, _ state: FormState, _ context: BrowserContext) -> JSONValue? {
        let c = context.catalog
        func encoded<T: Encodable>(_ value: T?) -> JSONValue? { value.flatMap { try? JSONCoding.encode($0) } }
        let n = state.int("number")
        switch object {
        case .channels: return encoded(c.channels.first { $0.number == n })
        case .presets: return encoded(c.presets.first { $0.number == n })
        case .textStyles: return encoded(c.textStyles.first { $0.number == n })
        case .grades: return encoded(c.grades.first { $0.number == n })
        case .transitions: return encoded(c.transitions.first { $0.number == n })
        case .audioTransitions: return encoded(c.audioTransitions.first { $0.number == n })
        case .macros: return encoded(c.macros.first { $0.number == n })
        case .stacks: return encoded(c.stacks.first { $0.number == n })
        case .outputs: return encoded(c.outputs.first { $0.number == n })
        case .audioOutputs: return encoded(c.audioOutputs.first { $0.number == n })
        case .settings:
            // Spec 1 §3 as corrected 2026-11-29 — the slots as a list, as the engine reads a path into them.
            guard let settings = c.settings, var tree = encoded(settings)?.objectValue else { return nil }
            tree["timers"] = encoded(settings.timerSlots)
            tree["popups"] = encoded(settings.popupSlots)
            return .object(tree)
        case .sectionColors: return encoded(c.info)
        case .keys: return .object(["bindings": .array(c.keys.compactMap { try? JSONCoding.encode($0) })])
        case .slots: return encoded(stack(state, context)?.slots.first { $0.channel == state.int("channel") })
        default: return nil
        }
    }

    static func descend(_ value: JSONValue, _ path: [String]) -> JSONValue? {
        var here: JSONValue? = value
        for part in path {
            if let items = here?.arrayValue {
                guard let n = Int(part), n >= 0, n < items.count else { return nil }
                here = items[n]
            } else {
                here = here?[part]
            }
        }
        return here
    }

    // MARK: - Opening an edit

    /// Spec 11 §4, G-190 — an edit's form, filled in: its object, its action and its values; nil for one no form builds
    /// back exactly, which opens with its text at the browser's foot (G-207).
    public static func open(_ edit: EditCommand, context: BrowserContext) -> FormState? {
        guard let (object, picked) = which(edit.address) else { return nil }
        var values = picked
        let action: EditFormAction
        switch edit.action {
        case .set(let path, let value):
            action = .set
            guard let (field, picks) = EditFieldList.match(path, in: EditFieldList.fields(object)), let shown = formValue(field, value) else { return nil }
            values["field"] = .text(field.path)
            values["value"] = shown
            values.merge(wildcardValues(field, picks)) { _, new in new }
        case .unset(let path):
            action = .set
            guard let (field, picks) = EditFieldList.match(path, in: EditFieldList.fields(object)), field.unsettable else { return nil }
            values["field"] = .text(field.path)
            if field.value == .hue { values["value"] = .text("") } else { values["notSet"] = .bool(true) }
            values.merge(wildcardValues(field, picks)) { _, new in new }
        case .create(let body, let folder, let title):
            action = .create
            values = [:]
            switch edit.address {
            case .list(let n): values["to"] = .text(n.map(String.init) ?? ""); values["title"] = .text(body?["title"]?.stringValue ?? "")
                values["into"] = .text(folder ?? "")
            case .playlist: values["title"] = .text(title ?? "")
            case .folder(let path): values["path"] = .text(path)
            case .numbered(_, let n):
                values["to"] = .text(n.map(String.init) ?? "")
                if let device = body?["device"]?.stringValue { values["device"] = .text(device) }
            default: return nil
            }
        case .delete:
            action = .delete
        case .renumber(let to):
            action = .renumber
            values["to"] = .text(String(to))
        case .swap(let other):
            action = .swap
            values["with"] = .int(other)
        case .duplicate(let to, let title, let picks):
            guard picks.isEmpty else { return nil }
            action = .duplicate
            values["to"] = .text(to.map(String.init) ?? "")
            values["title"] = .text(title ?? "")
        case .insert(let path, let at, let value):
            values["position"] = .int(at)
            switch (object, path) {
            case (.lists, "cues"):
                action = .insertCue
            case (.playlists, "items"):
                action = .insertItem
                guard let draft = try? JSONCoding.decode(PlaylistItem.Draft.self, from: value) else { return nil }
                switch draft.kind {
                case .header(let label): values["kind"] = .text("header"); values["label"] = .text(label)
                case .linked(let list, _): values["kind"] = .text("list"); values["itemList"] = .int(list)
                case .local: return nil
                }
            case (.keys, "bindings"):
                action = .insert
                guard let key = value["key"]?.stringValue, let command = value["command"] else { return nil }
                values["newKey"] = .text(key)
                guard let shown = formValue(elementTemplate(.command), command) else { return nil }
                values["value"] = shown
            default:
                action = .insert
                guard let (array, picks) = EditFieldList.match(path, in: EditFieldList.arrays(object)), let element = element(object, array.path),
                      let shown = formValue(elementTemplate(element), value) else { return nil }
                values["array"] = .text(array.path)
                values["value"] = shown
                values.merge(wildcardValues(array, picks)) { _, new in new }
            }
        case .remove(let path, let at):
            action = .remove
            if let path, let at {
                guard let (array, picks) = EditFieldList.match(path, in: EditFieldList.arrays(object)) else { return nil }
                values["array"] = .text(array.path)
                values["position"] = .int(at)
                values.merge(wildcardValues(array, picks)) { _, new in new }
            }
        case .move(let path, let from, let at):
            action = .move
            values["target"] = .int(at)
            if let path, let from {
                guard let (array, picks) = EditFieldList.match(path, in: EditFieldList.arrays(object)) else { return nil }
                values["array"] = .text(array.path)
                values["position"] = .int(from)
                values.merge(wildcardValues(array, picks)) { _, new in new }
            }
        case .archive(let title, let picks):
            guard picks.isEmpty else { return nil }
            action = .archive
            values["title"] = .text(title ?? "")
        case .section(let section):
            action = .section
            switch section {
            case .duplicate: values["do"] = .text("duplicate")
            case .move(let at): values["do"] = .text("move"); values["target"] = .int(at)
            case .remove: values["do"] = .text("remove")
            case .start: values["do"] = .text("start")
            case .join: values["do"] = .text("join")
            case .hue(let hue): values["do"] = .text("hue"); values["hue"] = .text(hue ?? "")
            }
        case .folder(let path):
            action = .folder
            values["to"] = .text(path)
        case .rename(let to):
            action = .rename
            values["to"] = .text(to)
        case .cueChannel(let change):
            action = .cueChannel
            values["writeChannel"] = .int(change.channel)
            switch change.state {
            case .clear: values["state"] = .text("clear")
            case .hold: values["state"] = .text("hold")
            case .write(.media(let media), _):
                values["state"] = .text("write")
                values["content"] = .text("media")
                values["writeMedia"] = .text(media.ref)
            case .write(.text(let fields), _):
                values["state"] = .text("write")
                values["content"] = .text("text")
                values["writeBody"] = .text(fields["body"] ?? "")
            case .write:
                return nil
            }
        }
        guard actions(object).contains(action) else { return nil }
        values["action"] = .text(action.rawValue)
        var state = FormState(.object(object), values, opened: .edit(edit))
        CommandForms.settle(&state, context: context)
        guard CommandForms.build(state, context: context).command == .edit(edit) else { return nil }
        return state
    }

    /// The object an address names, and the values that pick it.
    static func which(_ address: EditAddress) -> (EditObject, [String: CommandValue])? {
        func id(_ uuid: UUID) -> CommandValue { .text(uuid.uuidString.lowercased()) }
        switch address {
        case .list(let n): return (.lists, n.map { ["list": .int($0)] } ?? [:])
        case .cue(let list, let cue): return (.cues, ["list": .int(list), "cue": id(cue)])
        case .folder(let path): return (.folders, ["folder": .text(path)])
        case .playlist(let uuid): return (.playlists, uuid.map { ["playlist": id($0)] } ?? [:])
        case .item(let playlist, let item): return (.items, ["playlist": id(playlist), "item": id(item)])
        case .slot(let stack, let channel): return (.slots, ["stack": .int(stack), "channel": .int(channel)])
        case .key(let device, let key): return device == keyboard ? (.keys, ["key": .text(key)]) : nil
        case .keys: return (.keys, [:])
        case .machine: return (.settings, [:])
        case .library: return (.sectionColors, [:])
        case .media(let id): return (.mediaDefaults, ["media": .text(id)])
        case .numbered(let type, let n):
            guard let object = EditObject.allCases.first(where: { $0.type == type && $0 != .lists }) else { return nil }
            return (object, n.map { ["number": .int($0)] } ?? [:])
        }
    }

    /// The picks of a field's `*`s and `#`s, as its rows hold them.
    static func wildcardValues(_ field: FieldTemplate, _ picks: [String]) -> [String: CommandValue] {
        var out: [String: CommandValue] = [:]
        for (index, pick) in picks.enumerated() {
            let position = index < field.wildcards.count && field.wildcards[index] == .position
            out["at.\(index)"] = position ? Int(pick).map(CommandValue.int) ?? .text(pick) : .text(pick)
        }
        return out
    }

    /// A value as its field's controls hold it, or nil for one they can't.
    static func formValue(_ field: FieldTemplate, _ value: JSONValue) -> CommandValue? {
        func typedOrNone(_ text: String?) -> CommandValue? {
            if value.isNull { return field.nullable ? .text("") : nil }
            return text.map(CommandValue.text)
        }
        switch field.value {
        case .group: return nil
        case .text: return typedOrNone(value.stringValue)
        case .flag, .onlyOn: return value.boolValue.map(CommandValue.bool)
        case .whole, .count: return typedOrNone(value.intValue.map(String.init))
        case .number: return typedOrNone(value.doubleValue.map(FormNumber.text))
        case .time: return typedOrNone(value.intValue.map(FormTime.seconds))
        case .choice, .hue: return value.isNull ? (field.nullable ? .text("") : nil) : value.stringValue.map(CommandValue.text)
        case .wholeChoice, .reference: return value.isNull ? (field.nullable ? .text("") : nil) : value.intValue.map(CommandValue.int)
        case .color: return value.isNull ? (field.nullable ? .text("") : nil) : FormColor.text(value).map(CommandValue.text)
        case .json: return .text(FormJSON.text(value))
        case .command:
            guard let entry = try? JSONCoding.decode(GuardedCommand.self, from: value) else { return nil }
            return CommandText.print(entry).map(CommandValue.text)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
