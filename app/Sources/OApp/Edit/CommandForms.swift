// OApp — Spec 11 §4 as corrected 2026-12-08 for Area 29: each command's form, what it starts with, the command its
// values build, and the values a command opens with (Edit…, G-190), so that a form's command prints and parses back to
// itself and opens again as the form it came from (Spec 2 §4, Spec 11 §13).

import Foundation
import OCore

@MainActor
public enum CommandForms {
    // MARK: - Choices, from what exists

    static func numbered(_ items: [(Int, String)]) -> [FormChoice] {
        items.sorted { $0.0 < $1.0 }.map { FormChoice(.int($0.0), EditModeWording.numbered($0.0, $0.1)) }
    }

    /// Spec 11 §4, G-206 — "Each channel picker ends with All Channels (`channel all`)", "At its foot, after a separator".
    static func withAll(_ choices: [FormChoice], _ title: StringKey) -> [FormChoice] {
        choices + [FormChoice(.text("all"), Strings.text(title), separatorBefore: true)]
    }

    public static func channels(_ context: BrowserContext, all: Bool) -> [FormChoice] {
        let choices = numbered(context.catalog.channels.map { ($0.number, $0.label) })
        return all ? withAll(choices, .editBrowserAllChannels) : choices
    }

    public static func stacks(_ context: BrowserContext, all: Bool = false) -> [FormChoice] {
        let choices = numbered(context.catalog.stacks.map { ($0.number, $0.label) })
        return all ? withAll(choices, .editBrowserAllStacks) : choices
    }

    public static func audioOutputs(_ context: BrowserContext, all: Bool = false) -> [FormChoice] {
        let choices = numbered(context.catalog.audioOutputs.map { ($0.number, $0.label) })
        return all ? withAll(choices, .editBrowserAllAudioOutputs) : choices
    }

    static func outputs(_ context: BrowserContext) -> [FormChoice] { numbered(context.catalog.outputs.map { ($0.number, $0.label) }) }
    static func transitions(_ context: BrowserContext) -> [FormChoice] { numbered(context.catalog.transitions.map { ($0.number, $0.label) }) }
    static func audioTransitions(_ context: BrowserContext) -> [FormChoice] {
        numbered(context.catalog.audioTransitions.map { ($0.number, $0.label) })
    }

    /// A grade, or None: `grade 0` is none (Spec 2 §3).
    static func grades(_ context: BrowserContext) -> [FormChoice] {
        let grades = numbered(context.catalog.grades.map { ($0.number, $0.label) })
        var none = [FormChoice(.int(0), Strings.text(.editChipFormNone))]
        if var first = grades.first {
            first.separatorBefore = true
            none.append(first)
            none += grades.dropFirst()
        }
        return none
    }

    /// Spec 1 §3 as corrected 2026-11-29 — a slot by its number, its label beside it.
    static func timers(_ context: BrowserContext) -> [FormChoice] {
        (context.catalog.settings ?? MachineSettings()).timerSlots.enumerated().map {
            FormChoice(.int($0.offset + 1), EditModeWording.numbered($0.offset + 1, $0.element.label))
        }
    }

    static func popups(_ context: BrowserContext) -> [FormChoice] {
        (context.catalog.settings ?? MachineSettings()).popupSlots.enumerated().map {
            FormChoice(.int($0.offset + 1), EditModeWording.numbered($0.offset + 1, $0.element.label))
        }
    }

    /// The lists a number fires (Spec 7 §2): no local copy.
    public static func lists(_ context: BrowserContext) -> [FormChoice] {
        numbered(context.catalog.lists.filter { !$0.local && $0.named }.map { ($0.number, $0.title) })
    }

    static func playlists(_ context: BrowserContext) -> [FormChoice] {
        context.catalog.playlists.filter(\.named).map { FormChoice(.text($0.playlist.title), $0.playlist.title) }
    }

    /// A pool item by its file's name, its kind dim beside it.
    public static func pool(_ context: BrowserContext) -> [FormChoice] {
        context.poolItems.map { item in
            FormChoice(.text(item.id), (item.entry.path as NSString).lastPathComponent, detail: ShowWording.kind(item.entry.kind))
        }
    }

    /// Spec 11 §4, G-201 — "the list, then the cue by its number and label, the list's cues read as this page reads them".
    static func cues(_ context: BrowserContext, list: Int?) -> [FormChoice]? {
        guard let list, let cues = context.cues[list] else { return nil }
        return cues.map { FormChoice(.int($0.number), EditModeWording.numbered($0.number, $0.label)) }
    }

    static func items(_ context: BrowserContext) -> [FormChoice] {
        context.items.enumerated().map { FormChoice(.int($0.offset + 1), EditModeWording.numbered($0.offset + 1, $0.element)) }
    }

    /// Spec 9 §6 — "one of its kept versions with its date, from `versions`".
    static func versions(_ context: BrowserContext, list: Int?) -> [FormChoice]? {
        guard let list, let versions = context.versions[list] else { return nil }
        return versions.map { FormChoice(.int($0.version), Strings.text(.editBrowserVersionTitle, $0.version), detail: EditWording.when($0.keptAt)) }
    }

    /// Spec 9 §6 — "from `snapshots`, each with its time and reason".
    static func snapshots(_ context: BrowserContext) -> [FormChoice]? {
        context.snapshots?.map { FormChoice(.text($0.id), EditWording.when($0.takenAt), detail: $0.reason) }
    }

    static var scopes: [FormChoice] {
        [FormChoice(.text("once"), Strings.text(.editBrowserOnce)), FormChoice(.text("track"), Strings.text(.editBrowserFromHere))]
    }

    static var switchStates: [FormChoice] {
        [FormChoice(.text("on"), Strings.text(.editFormOn)), FormChoice(.text("off"), Strings.text(.editFormOff)),
         FormChoice(.text("toggle"), Strings.text(.editFormToggle))]
    }

    /// A clear's transition: the channel's, or one picked, which is written with its length (Spec 2 §3 as corrected
    /// 2026-12-08).
    static func clearWith(_ context: BrowserContext) -> [FormChoice] {
        let choices = [FormChoice(.text("channel"), Strings.text(.editBrowserChannelsTransition))]
        var picked = transitions(context)
        if !picked.isEmpty { picked[0].separatorBefore = true }
        return choices + picked
    }

    // MARK: - Controls

    static func pick(_ key: String, _ choices: [FormChoice], _ width: FormControl.Width = .medium) -> FormControl {
        FormControl(key, .pick(choices), width: width)
    }

    static func field(_ key: String, _ placeholder: String = "", numeric: Bool = true, _ width: FormControl.Width = .number) -> FormControl {
        FormControl(key, .field(placeholder: placeholder, numeric: numeric), width: width)
    }

    static func unit(_ key: StringKey) -> FormControl { FormControl("", .unit(Strings.text(key)), width: .short) }

    static func check(_ key: String, _ title: StringKey) -> FormControl { FormControl(key, .check(Strings.text(title)), width: .wide) }

    static func row(_ label: StringKey, _ controls: [FormControl]) -> FormRow { FormRow(Strings.text(label), controls) }

    // MARK: - What a form starts with

    /// A leaf's form as it opens: each picker at its first choice, each typed field empty, each box off.
    public static func start(_ kind: CommandLeaf.Kind, context: BrowserContext) -> FormState {
        if case .object(let object) = kind { return EditForms.start(object, context: context) }
        var state = FormState(kind)
        settle(&state, context: context)
        return state
    }

    /// Gives every control the form shows a value: a picker its first choice that can be picked (or keeps one the
    /// picker offers), a segmented control its first, a box off. Run until the rows stop changing, since a value can
    /// bring rows of its own.
    static func settle(_ state: inout FormState, context: BrowserContext) {
        for _ in 0..<4 {
            let before = state.values
            for row in rows(state, context: context) {
                if let check = row.check, state.values[check] == nil { state.values[check] = .bool(false) }
                for control in row.controls {
                    switch control.kind {
                    case .pick(let choices), .segments(let choices):
                        let pickable = choices.filter(\.canPick)
                        if let value = state.values[control.key], choices.contains(where: { $0.value == value }) { continue }
                        if row.later != nil, state.values[control.key] != nil { continue }
                        if let first = pickable.first { state.values[control.key] = first.value }
                    case .check:
                        if state.values[control.key] == nil { state.values[control.key] = .bool(false) }
                    case .field, .typed, .combo, .choose, .color:
                        if state.values[control.key] == nil { state.values[control.key] = .text("") }
                    case .variables, .addField, .unit, .tag:
                        break
                    }
                }
            }
            if state.values == before { return }
        }
    }

    /// Sets one value, as a control does, and what follows from it: another list's cues start at its first, another
    /// list's versions at its newest.
    public static func set(_ key: String, _ value: CommandValue, in state: FormState, context: BrowserContext) -> FormState {
        if case .object = state.leaf { return EditForms.set(key, value, in: state, context: context) }
        var next = state
        next.values[key] = value
        if key == "list" {
            next.values["cue"] = nil
            next.values["version"] = nil
        }
        if key == "addField" {
            let count = next.int("fields") ?? 0
            next.values["fields"] = .int(count + 1)
            next.values["addField"] = nil
        }
        settle(&next, context: context)
        return next
    }

    /// The values the form's controls hold now, with nothing a hidden or switched-off control holds: what a form is,
    /// for comparing two (Spec 11 §13, "whose form is the leaf and the values it was built from").
    public static func shown(_ state: FormState, context: BrowserContext) -> [String: CommandValue] {
        var out: [String: CommandValue] = [:]
        for row in rows(state, context: context) where row.later == nil {
            if let check = row.check {
                out[check] = state.values[check]
                if !state.flag(check) { continue }
            }
            for control in row.controls where control.holdsValue && control.enabled {
                out[control.key] = state.values[control.key]
            }
        }
        return out
    }

    // MARK: - Rows

    /// The form's rows for its values now.
    public static func rows(_ state: FormState, context: BrowserContext) -> [FormRow] {
        let catalog = context.catalog
        let channel = row(.editFormChannel, [pick("channel", channels(context, all: true))])
        let stateBox = FormRow("", [check("state", .editBrowserWithState)])
        switch state.leaf {
        case .object(let object):
            return EditForms.rows(object, state, context: context)
        case .next, .previous, .disarm, .reset, .clearAll, .preflight, .snapshot, .undo, .redo, .mediaRebuild, .macro,
             .historyJump, .freeze, .track, .build:
            if case .reset = state.leaf { return [channel] }
            return []
        case .cue:
            return [row(.editBrowserCueNumber, [field("cue", Strings.text(.editBrowserNumber))]), stateBox]
        case .listCue:
            let cue = cues(context, list: state.int("list")).map { pick("cue", $0, .wide) } ?? field("cue", Strings.text(.editBrowserNumber))
            return [row(.editBrowserList, [pick("list", lists(context), .wide)]), row(.editBrowserCueNumber, [cue]), stateBox]
        case .itemCue:
            return [row(.editBrowserItem, [itemControl(context)]), row(.editBrowserCueNumber, [field("cue", Strings.text(.editBrowserNumber))]), stateBox]
        case .itemSection:
            return [row(.editBrowserItem, [itemControl(context)]),
                    row(.editBrowserSection, [FormControl("section", .combo(sectionNames(context)), width: .medium)])]
        case .playlist:
            return [row(.editBrowserPlaylistName, [pick("playlist", playlists(context), .wide)])]
        case .write:
            return writeRows(state, context: context)
        case .clear:
            return [channel] + clearRows(state, context: context, starts: false)
        case .transport:
            return [channel, row(.editBrowserMode, [FormControl("mode", .segments([
                FormChoice(.text("play"), Strings.text(.editBrowserPlay)), FormChoice(.text("pause"), Strings.text(.editBrowserPause)),
                FormChoice(.text("stop"), Strings.text(.editBrowserStop)),
            ]), width: .wide)])]
        case .seek:
            return [channel, row(.editBrowserPosition, [field("position", "1:30"), unit(.editBrowserPastIn)])]
        case .endBehavior:
            var rows = [channel, row(.editBrowserAtEnd, [FormControl("end", .segments([
                FormChoice(.text("loop"), Strings.text(.editBrowserLoop)), FormChoice(.text("hold"), Strings.text(.editBrowserHold)),
                FormChoice(.text("clear"), Strings.text(.editBrowserClear)),
            ]), width: .wide)])]
            if state.text("end") == "clear" { rows += clearRows(state, context: context, starts: true) }
            return rows
        case .lock:
            return [channel, row(.editBrowserMode, [FormControl("mode", .segments([
                FormChoice(.text("lock"), Strings.text(.editBrowserLockOn)), FormChoice(.text("unlock"), Strings.text(.editBrowserUnlock)),
            ]), width: .wide)])]
        case .grade:
            return [channel, row(.editFormGrade, [pick("grade", grades(context))]),
                    row(.editBrowserOver, [field("length", "0"), unit(.editBrowserSecondsUnit)])]
        case .transition:
            return [channel, row(.editFormTransition, [pick("transition", transitions(context))]),
                    row(.editBrowserLength, [field("length", Strings.text(.editChipFormOwn)), unit(.editBrowserSecondsUnit)])]
        case .audioTransition:
            return [channel, row(.editFormAudioTransition, [pick("audioTransition", audioTransitions(context))]),
                    row(.editBrowserLength, [field("length", Strings.text(.editChipFormOwn)), unit(.editBrowserSecondsUnit)])]
        case .gain:
            return [channel, row(.editBrowserGain, [field("db", "0"), unit(.editBrowserDecibels)])]
        case .outputStack:
            return [row(.editFormOutput, [pick("output", outputs(context))]), row(.editFormStack, [pick("stack", stacks(context))])]
        case .blackout:
            return [row(.editFormStack, [pick("stack", stacks(context, all: true))]),
                    row(.editBrowserBlackout, [FormControl("state", .segments(switchStates), width: .wide)])]
        case .mute:
            return [row(.editFormStack, [pick("stack", stacks(context))]), row(.editFormChannel, [pick("channel", channels(context, all: false))]),
                    row(.editBrowserMute, [FormControl("state", .segments(switchStates), width: .wide)])]
        case .audioMute:
            return [row(.editBrowserAudioOutput, [pick("audio", audioOutputs(context, all: true), .wide)]),
                    row(.editBrowserMute, [FormControl("state", .segments(switchStates), width: .wide)])]
        case .timerSet:
            return [row(.editFormTimer, [pick("timer", timers(context))]), row(.editBrowserDuration, [field("duration", "5:00")]),
                    FormRow("", [check("up", .editFormCountsUp)])]
        case .timerStart, .timerPause, .timerReset:
            return [row(.editFormTimer, [pick("timer", timers(context))])]
        case .popupSet:
            return [row(.editFormPopup, [pick("popup", popups(context))]),
                    row(.editFormText, [field("text", "", numeric: false, .wide), FormControl("text", .variables(variables(catalog)), width: .short)]),
                    row(.editBrowserClearAfter, [field("after", Strings.text(.editBrowserNever)), unit(.editBrowserSecondsUnit)])]
        case .popupClear:
            return [row(.editFormPopup, [pick("popup", popups(context))])]
        case .mediaImport:
            return [row(.editBrowserPath, [FormControl("path", .field(placeholder: Strings.text(.editBrowserNoneChosen), numeric: false), width: .wide,
                                                       enabled: false),
                                           FormControl("path", .choose, width: .short)])]
        case .mediaReplace:
            // An item can't replace itself: With offers the pool's others.
            let old = state.values["old"]
            return [row(.editContentFormItem, [pick("old", pool(context), .wide)]),
                    row(.editBrowserReplaceWith, [pick("new", pool(context).filter { $0.value != old }, .wide)])]
        case .mediaDelete:
            return [row(.editContentFormItem, [pick("media", pool(context), .wide)])]
        case .restoreList:
            let list = row(.editBrowserList, [pick("list", lists(context), .wide)])
            guard let versions = versions(context, list: state.int("list")) else { return [list] }
            if versions.isEmpty { return [list, .note(Strings.text(.editBrowserNoVersions))] }
            return [list, row(.editBrowserVersion, [pick("version", versions, .wide)])]
        case .restoreSnapshot:
            guard let snapshots = snapshots(context) else { return [] }
            if snapshots.isEmpty { return [.note(Strings.text(.editBrowserNoSnapshots))] }
            return [row(.editBrowserSnapshot, [pick("snapshot", snapshots, .full)])]
        case .crashEngine: return [.note(Strings.text(.editBrowserCrashEngineNote))]
        case .crashApp: return [.note(Strings.text(.editBrowserCrashAppNote))]
        case .hangEngine: return [.note(Strings.text(.editBrowserHangEngineNote))]
        }
    }

    /// `item N`: the live playlist's items by their place, or a number typed while none is live.
    static func itemControl(_ context: BrowserContext) -> FormControl {
        let items = items(context)
        return items.isEmpty ? field("item", Strings.text(.editBrowserNumber)) : pick("item", items, .wide)
    }

    /// The section names the library's lists give, for an item's section.
    static func sectionNames(_ context: BrowserContext) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for cues in context.cues.keys.sorted().compactMap({ context.cues[$0] }) {
            for cue in cues {
                guard let name = cue.section, !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
                names.append(name)
            }
        }
        return names
    }

    /// Spec 6 §5's names, as the Variables ▸ menu inserts them.
    public static func variables(_ catalog: Catalog) -> [String] {
        let settings = catalog.settings ?? MachineSettings()
        var names: [VariableName] = [.time, .date, .serviceIn]
        names += (1...max(1, settings.timers)).map(VariableName.timer)
        names += (1...max(1, settings.popups)).map(VariableName.popup)
        names += [.liveTitle, .nextTitle, .section, .cueNote, .copyright, .ccli]
        return names.map(\.label)
    }

    /// A clear's transition and its length, and an end action's start (Spec 2 §3 as corrected 2026-12-08).
    static func clearRows(_ state: FormState, context: BrowserContext, starts: Bool) -> [FormRow] {
        let own = state.text("clearWith") == "channel" || state.values["clearWith"] == nil
        var rows = [row(.editBrowserClearWith, [pick("clearWith", clearWith(context)),
                                                FormControl("clearLength", .field(placeholder: Strings.text(.editChipFormOwn), numeric: true),
                                                            width: .number, enabled: !own),
                                                unit(.editBrowserSecondsUnit)])]
        if starts { rows.append(row(.editBrowserStarts, [field("starts", "0"), unit(.editBrowserBeforeEnd)])) }
        return rows
    }

    /// Spec 11 §4, G-195 — "A write is set as the content popover sets it, on one column".
    static func writeRows(_ state: FormState, context: BrowserContext) -> [FormRow] {
        var rows = [row(.editFormChannel, [pick("channel", channels(context, all: true))])]
        let content = state.text("content") ?? "media"
        rows.append(row(.editBrowserContent, [FormControl("content", .segments([
            FormChoice(.text("media"), Strings.text(.editContentFormMedia)), FormChoice(.text("text"), Strings.text(.editContentFormText)),
            FormChoice(.text("empty"), Strings.text(.editBrowserNothing)),
            FormChoice(.text("slide"), Strings.text(.editBrowserSlide), later: "2"),
            FormChoice(.text("input"), Strings.text(.editBrowserInput), later: "1.5"),
        ]), width: .full)]))
        switch content {
        case "media":
            rows.append(row(.editContentFormItem, [pick("media", pool(context), .wide)]))
            rows.append(row(.editBrowserIn, [field("in", "0:00"), unit(.editBrowserOut), field("out", Strings.text(.editBrowserEnd))]))
            rows.append(row(.editBrowserAtEnd, [pick("end", [
                FormChoice(.text("default"), Strings.text(.editBrowserItemsDefault)),
                FormChoice(.text("loop"), Strings.text(.editBrowserLoop), separatorBefore: true),
                FormChoice(.text("hold"), Strings.text(.editBrowserHold)), FormChoice(.text("clear"), Strings.text(.editBrowserClear)),
            ])]))
            if state.text("end") == "clear" { rows += clearRows(state, context: context, starts: true) }
            rows.append(row(.editBrowserGain, [field("contentGain", "0"), unit(.editBrowserDecibels)]))
            // E9 — the sync offset's UI is v1.5's: dimmed, its value kept.
            var sync = row(.editBrowserSyncOffset, [FormControl("sync", .field(placeholder: "0", numeric: true), width: .number, enabled: false),
                                                     unit(.editBrowserMs), FormControl("", .tag(CommandCatalog.version("1.5")), width: .short)])
            sync.later = "1.5"
            rows.append(sync)
        case "text":
            rows.append(row(.editContentFormBody, [field("body", "", numeric: false, .full)]))
            for index in 0..<(state.int("fields") ?? 0) {
                rows.append(FormRow(Strings.text(.editBrowserField), [
                    field("fieldName.\(index)", Strings.text(.editBrowserFieldName), numeric: false, .number),
                    field("fieldText.\(index)", "", numeric: false, .wide),
                ]))
            }
            rows.append(FormRow("", [FormControl("addField", .addField, width: .short),
                                     FormControl("body", .variables(variables(context.catalog)), width: .short)]))
        case "slide", "input":
            var kept = FormRow(Strings.text(content == "slide" ? .editBrowserSlide : .editBrowserInput),
                               [FormControl("", .tag(CommandCatalog.version(content == "slide" ? "2" : "1.5")), width: .short)])
            kept.later = content == "slide" ? "2" : "1.5"
            rows.append(kept)
        default:
            break
        }
        rows.append(.heading(Strings.text(.editBrowserRiders)))
        func rider(_ label: StringKey, _ name: String, _ controls: [FormControl]) -> FormRow {
            FormRow(Strings.text(label), controls, check: "rider.\(name)")
        }
        let length = { (key: String) in field(key, Strings.text(.editChipFormOwn)) }
        rows.append(rider(.editFormTransition, "transition", [pick("transition", transitions(context)), length("transitionLength"),
                                                               unit(.editBrowserSecondsUnit), pick("transitionScope", scopes, .short)]))
        rows.append(rider(.editFormAudioTransition, "audioTransition", [pick("audioTransition", audioTransitions(context)), length("audioTransitionLength"),
                                                                         unit(.editBrowserSecondsUnit), pick("audioTransitionScope", scopes, .short)]))
        rows.append(rider(.editFormGrade, "grade", [pick("grade", grades(context)), field("gradeLength", "0"), unit(.editBrowserSecondsUnit),
                                                     pick("gradeScope", scopes, .short)]))
        rows.append(rider(.editBrowserGain, "gain", [field("gain", "0"), unit(.editBrowserDecibels), pick("gainScope", scopes, .short)]))
        for (label, version) in [(StringKey.editBrowserChase, "2"), (.editBrowserBuildRider, "2")] {
            var later = FormRow(Strings.text(label), [FormControl("", .tag(CommandCatalog.version(version)), width: .short)])
            later.later = version
            rows.append(later)
        }
        return rows
    }

    // MARK: - Building the command

    /// The command the form's values build, or what it still needs.
    public static func build(_ state: FormState, context: BrowserContext) -> FormResult {
        do {
            return .command(try command(state, context: context))
        } catch let problem as FormProblem {
            return problem.result
        } catch {
            return .bad("\(error)")
        }
    }

    static func needs(_ label: StringKey) -> FormProblem { .needs(Strings.text(label)) }

    /// A time typed under `key`: nil when nothing was typed.
    static func time(_ state: FormState, _ key: String) throws -> Int? {
        guard let typed = state.typed(key) else { return nil }
        guard let ms = FormTime.ms(typed) else { throw FormProblem.bad(Strings.text(.editBrowserBadTime, typed)) }
        return ms
    }

    static func whole(_ state: FormState, _ key: String, _ label: StringKey) throws -> Int {
        if case .int(let n)? = state.values[key] { return n }
        guard let typed = state.typed(key) else { throw needs(label) }
        guard let n = Int(typed), n >= 1 else { throw FormProblem.bad(Strings.text(.editBrowserBadCount, typed)) }
        return n
    }

    static func picked(_ state: FormState, _ key: String, _ label: StringKey) throws -> Int {
        guard case .int(let n)? = state.values[key] else { throw needs(label) }
        return n
    }

    static func target(_ state: FormState, _ key: String, _ label: StringKey) throws -> Target {
        switch state.values[key] {
        case .int(let n)?: return .number(n)
        case .text("all")?: return .all
        default: throw needs(label)
        }
    }

    static func switchState(_ state: FormState) throws -> SwitchState {
        guard let state = state.text("state").flatMap(SwitchState.init(rawValue:)) else { throw needs(.editFormState) }
        return state
    }

    /// A gain in dB, "within ±60 dB" (Spec 5 §6).
    static func decibels(_ state: FormState, _ key: String) throws -> Double? {
        guard let typed = state.typed(key) else { return nil }
        guard let db = FormNumber.value(typed) else { throw FormProblem.bad(Strings.text(.editBrowserBadNumber, typed)) }
        guard (-60...60).contains(db) else { throw FormProblem.bad(Strings.text(.editBrowserGainRange)) }
        return db
    }

    static func clearTransition(_ state: FormState) throws -> TransitionSetting? {
        guard case .int(let ref)? = state.values["clearWith"] else { return nil }
        return TransitionSetting(ref: ref, ms: try time(state, "clearLength"))
    }

    static func command(_ state: FormState, context: BrowserContext) throws -> Command {
        switch state.leaf {
        case .object(let object): return try EditForms.command(object, state, context: context)
        case .next: return .next
        case .previous: return .previous
        case .disarm: return .disarm
        case .cue: return .cue(try whole(state, "cue", .editBrowserCueNumber), state: state.flag("state"))
        case .listCue:
            return .listCue(list: try picked(state, "list", .editBrowserList), cue: try whole(state, "cue", .editBrowserCueNumber), state: state.flag("state"))
        case .itemCue:
            return .itemCue(item: try whole(state, "item", .editBrowserItem), cue: try whole(state, "cue", .editBrowserCueNumber), state: state.flag("state"))
        case .itemSection:
            let item = try whole(state, "item", .editBrowserItem)
            guard let section = state.typed("section") else { throw needs(.editBrowserSection) }
            return .itemSection(item: item, section: section)
        case .playlist:
            guard let title = state.text("playlist"), !title.isEmpty else { throw needs(.editBrowserPlaylistName) }
            return .playlistLoad(title: title)
        case .write: return .channelWrite(try write(state))
        case .clear: return .channelClear(channel: try target(state, "channel", .editFormChannel), transition: try clearTransition(state))
        case .reset: return .channelReset(channel: try target(state, "channel", .editFormChannel))
        case .transport:
            guard let mode = state.text("mode").flatMap(TransportMode.init(rawValue:)) else { throw needs(.editBrowserMode) }
            return .channelTransport(channel: try target(state, "channel", .editFormChannel), mode: mode)
        case .seek:
            guard let ms = try time(state, "position") else { throw needs(.editBrowserPosition) }
            return .channelSeek(channel: try target(state, "channel", .editFormChannel), ms: ms)
        case .endBehavior:
            guard let mode = state.text("end").flatMap(EndBehavior.init(rawValue:)) else { throw needs(.editBrowserAtEnd) }
            let channel = try target(state, "channel", .editFormChannel)
            guard mode == .clear else { return .channelEndBehavior(channel: channel, mode: mode) }
            return .channelEndBehavior(channel: channel, mode: .clear, transition: try clearTransition(state), offsetMs: try time(state, "starts"))
        case .lock: return .channelLock(channel: try target(state, "channel", .editFormChannel), locked: state.text("mode") != "unlock")
        case .grade:
            return .channelGrade(channel: try target(state, "channel", .editFormChannel), ref: try picked(state, "grade", .editFormGrade),
                                 ms: try time(state, "length"))
        case .transition:
            return .channelTransition(channel: try target(state, "channel", .editFormChannel), ref: try picked(state, "transition", .editFormTransition),
                                      ms: try time(state, "length"))
        case .audioTransition:
            return .channelAudioTransition(channel: try target(state, "channel", .editFormChannel),
                                           ref: try picked(state, "audioTransition", .editFormAudioTransition), ms: try time(state, "length"))
        case .gain:
            guard let db = try decibels(state, "db") else { throw needs(.editBrowserGain) }
            return .channelGain(channel: try target(state, "channel", .editFormChannel), db: db)
        case .outputStack:
            return .outputStack(output: try picked(state, "output", .editFormOutput), stack: try picked(state, "stack", .editFormStack))
        case .blackout: return .stackBlackout(stack: try target(state, "stack", .editFormStack), state: try switchState(state))
        case .mute:
            return .stackMute(stack: try picked(state, "stack", .editFormStack), channel: try picked(state, "channel", .editFormChannel),
                              state: try switchState(state))
        case .audioMute: return .audioMute(audio: try target(state, "audio", .editBrowserAudioOutput), state: try switchState(state))
        case .macro(let number): return .macro(number)
        case .timerSet:
            guard let ms = try time(state, "duration") else { throw needs(.editBrowserDuration) }
            return .timerSet(timer: try picked(state, "timer", .editFormTimer), ms: ms, up: state.flag("up"))
        case .timerStart: return .timerStart(timer: try picked(state, "timer", .editFormTimer))
        case .timerPause: return .timerPause(timer: try picked(state, "timer", .editFormTimer))
        case .timerReset: return .timerReset(timer: try picked(state, "timer", .editFormTimer))
        case .popupSet:
            guard let text = state.text("text"), !text.isEmpty else { throw needs(.editFormText) }
            return .popupSet(popup: try picked(state, "popup", .editFormPopup), text: text, clearAfterMs: try time(state, "after"))
        case .popupClear: return .popupClear(popup: try picked(state, "popup", .editFormPopup))
        case .mediaImport:
            guard let path = state.typed("path") else { throw needs(.editBrowserPath) }
            return .media(.importFile(path: path))
        case .mediaRebuild: return .media(.rebuild)
        case .mediaReplace:
            guard let old = state.text("old"), let new = state.text("new") else { throw needs(.editContentFormItem) }
            guard old != new else { throw FormProblem.bad(Strings.text(.editBrowserSameItem)) }
            return .media(.replace(old: old, new: new, record: nil))
        case .mediaDelete:
            guard let id = state.text("media") else { throw needs(.editContentFormItem) }
            return .media(.delete(id: id, files: nil))
        case .clearAll: return .systemClearAll
        case .preflight: return .systemPreflight
        case .snapshot: return .systemSnapshot
        case .undo: return .undo
        case .redo: return .redo
        case .restoreList:
            return .systemRestoreList(list: try picked(state, "list", .editBrowserList), version: try picked(state, "version", .editBrowserVersion))
        case .restoreSnapshot:
            guard let id = state.text("snapshot") else { throw needs(.editBrowserSnapshot) }
            return .systemRestoreSnapshot(id: id)
        case .crashEngine: return .systemCrash(target: .engine)
        case .crashApp: return .systemCrash(target: .app)
        case .hangEngine: return .systemHang
        case .historyJump, .freeze, .track, .build:
            // G-187 — marked, never picked; one opened from a command is kept as it was.
            if let opened = state.opened { return opened }
            throw FormProblem.bad(Strings.text(.editBrowserNotAvailable))
        }
    }

    /// The write a write's form builds, with the parts a later version brings kept from the command it opened from.
    static func write(_ state: FormState) throws -> ChannelWrite {
        let channel = try target(state, "channel", .editFormChannel)
        var kept: ChannelWrite?
        if case .channelWrite(let write)? = state.opened { kept = write }
        let content: ContentExpression
        switch state.text("content") ?? "media" {
        case "media":
            guard let ref = state.text("media"), !ref.isEmpty else { throw needs(.editContentFormItem) }
            var media = MediaContent(ref: ref)
            if case .media(let old)? = kept?.content {
                media = old
                media.ref = ref
            }
            media.inMs = try time(state, "in")
            media.outMs = try time(state, "out")
            media.gain = try decibels(state, "contentGain")
            media.loop = false
            media.end = nil
            switch state.text("end") ?? "default" {
            case "loop": media.loop = true
            case "hold": media.end = EndAction(action: .hold)
            case "clear": media.end = EndAction(action: .clear, transition: try clearTransition(state), offsetMs: try time(state, "starts"))
            default: break
            }
            content = .media(media)
        case "text":
            var fields: [String: String] = ["body": state.text("body") ?? ""]
            for index in 0..<(state.int("fields") ?? 0) {
                guard let name = state.typed("fieldName.\(index)") else { continue }
                fields[name] = state.text("fieldText.\(index)") ?? ""
            }
            content = .text(fields: fields)
        case "empty":
            content = .empty
        default:
            // A slide's or an input's write, opened from a command: kept as it was (G-187).
            guard let old = kept?.content else { throw FormProblem.bad(Strings.text(.editBrowserNotAvailable)) }
            content = old
        }
        var riders = Riders()
        func scope(_ key: String) -> Scope { state.text(key).flatMap(Scope.init(rawValue:)) ?? .once }
        if state.flag("rider.transition") {
            riders.transition = TransitionRider(ref: try picked(state, "transition", .editFormTransition), ms: try time(state, "transitionLength"),
                                                scope: scope("transitionScope"), extra: kept?.riders.transition?.extra ?? [:])
        }
        if state.flag("rider.audioTransition") {
            riders.audioTransition = TransitionRider(ref: try picked(state, "audioTransition", .editFormAudioTransition),
                                                     ms: try time(state, "audioTransitionLength"), scope: scope("audioTransitionScope"),
                                                     extra: kept?.riders.audioTransition?.extra ?? [:])
        }
        if state.flag("rider.grade") {
            riders.grade = GradeRider(ref: try picked(state, "grade", .editFormGrade), ms: try time(state, "gradeLength"), scope: scope("gradeScope"),
                                      extra: kept?.riders.grade?.extra ?? [:])
        }
        if state.flag("rider.gain") {
            riders.gain = GainRider(db: try decibels(state, "gain") ?? 0, scope: scope("gainScope"), extra: kept?.riders.gain?.extra ?? [:])
        }
        // G-187 — the chase and build riders are v2's: kept as they were.
        riders.chase = kept?.riders.chase
        riders.build = kept?.riders.build
        return ChannelWrite(channel: channel, content: content, riders: riders)
    }

    // MARK: - Opening a command

    /// Spec 11 §4, G-190 — "Edit opens the palette's browser at the command's form, filled in": the leaf and values
    /// `command` opens with; nil for one with no form, which opens "with nothing picked and its canonical text in the
    /// line at the browser's foot" (G-207).
    public static func open(_ command: Command, context: BrowserContext) -> FormState? {
        var state: FormState
        func channel(_ target: Target) -> CommandValue {
            if case .number(let n) = target { return .int(n) }
            return .text("all")
        }
        switch command {
        case .next: state = FormState(.next)
        case .previous: state = FormState(.previous)
        case .disarm: state = FormState(.disarm)
        case .cue(let n, let fire):
            state = FormState(.cue, ["cue": .text(String(n)), "state": .bool(fire)])
        case .listCue(let list, let cue, let fire):
            let picks = context.cues[list] != nil
            state = FormState(.listCue, ["list": .int(list), "cue": picks ? .int(cue) : .text(String(cue)), "state": .bool(fire)])
        case .itemCue(let item, let cue, let fire):
            state = FormState(.itemCue, ["item": context.items.isEmpty ? .text(String(item)) : .int(item), "cue": .text(String(cue)), "state": .bool(fire)])
        case .itemSection(let item, let section):
            state = FormState(.itemSection, ["item": context.items.isEmpty ? .text(String(item)) : .int(item), "section": .text(section)])
        case .playlistLoad(let title): state = FormState(.playlist, ["playlist": .text(title)])
        case .channelWrite(let write):
            state = FormState(.write, writeValues(write))
            state.values["channel"] = channel(write.channel)
        case .channelClear(let target, let transition):
            state = FormState(.clear, ["channel": channel(target)])
            state.values.merge(clearValues(transition, offset: nil, starts: false)) { _, new in new }
        case .channelReset(let target): state = FormState(.reset, ["channel": channel(target)])
        case .channelTransport(let target, let mode): state = FormState(.transport, ["channel": channel(target), "mode": .text(mode.rawValue)])
        case .channelSeek(let target, let ms): state = FormState(.seek, ["channel": channel(target), "position": .text(FormTime.clock(ms))])
        case .channelEndBehavior(let target, let mode, let transition, let offset):
            state = FormState(.endBehavior, ["channel": channel(target), "end": .text(mode.rawValue)])
            if mode == .clear { state.values.merge(clearValues(transition, offset: offset, starts: true)) { _, new in new } }
        case .channelLock(let target, let locked): state = FormState(.lock, ["channel": channel(target), "mode": .text(locked ? "lock" : "unlock")])
        case .channelGrade(let target, let ref, let ms):
            state = FormState(.grade, ["channel": channel(target), "grade": .int(ref), "length": .text(ms.map(FormTime.seconds) ?? "")])
        case .channelTransition(let target, let ref, let ms):
            state = FormState(.transition, ["channel": channel(target), "transition": .int(ref), "length": .text(ms.map(FormTime.seconds) ?? "")])
        case .channelAudioTransition(let target, let ref, let ms):
            state = FormState(.audioTransition, ["channel": channel(target), "audioTransition": .int(ref), "length": .text(ms.map(FormTime.seconds) ?? "")])
        case .channelGain(let target, let db): state = FormState(.gain, ["channel": channel(target), "db": .text(FormNumber.text(db))])
        // G-187 — what a later version brings has no form: it opens with its text at the foot (G-207).
        case .channelFreeze, .channelTrack, .channelBuild, .historyJump: return nil
        case .outputStack(let output, let stack): state = FormState(.outputStack, ["output": .int(output), "stack": .int(stack)])
        case .stackBlackout(let stack, let on): state = FormState(.blackout, ["stack": channel(stack), "state": .text(on.rawValue)])
        case .stackMute(let stack, let ch, let on):
            state = FormState(.mute, ["stack": .int(stack), "channel": .int(ch), "state": .text(on.rawValue)])
        case .audioMute(let audio, let on): state = FormState(.audioMute, ["audio": channel(audio), "state": .text(on.rawValue)])
        case .macro(let n): state = FormState(.macro(n))
        case .timerSet(let timer, let ms, let up):
            state = FormState(.timerSet, ["timer": .int(timer), "duration": .text(FormTime.clock(ms)), "up": .bool(up)])
        case .timerStart(let timer): state = FormState(.timerStart, ["timer": .int(timer)])
        case .timerPause(let timer): state = FormState(.timerPause, ["timer": .int(timer)])
        case .timerReset(let timer): state = FormState(.timerReset, ["timer": .int(timer)])
        case .popupSet(let popup, let text, let after):
            state = FormState(.popupSet, ["popup": .int(popup), "text": .text(text), "after": .text(after.map(FormTime.seconds) ?? "")])
        case .popupClear(let popup): state = FormState(.popupClear, ["popup": .int(popup)])
        case .undo: state = FormState(.undo)
        case .redo: state = FormState(.redo)
        case .systemClearAll: state = FormState(.clearAll)
        case .systemPreflight: state = FormState(.preflight)
        case .systemSnapshot: state = FormState(.snapshot)
        case .systemCrash(let target): state = FormState(target == .engine ? .crashEngine : .crashApp)
        case .systemHang: state = FormState(.hangEngine)
        case .systemRestoreList(let list, let version): state = FormState(.restoreList, ["list": .int(list), "version": .int(version)])
        case .systemRestoreSnapshot(let id): state = FormState(.restoreSnapshot, ["snapshot": .text(id)])
        case .media(let media):
            switch media {
            case .importFile(let path): state = FormState(.mediaImport, ["path": .text(path)])
            case .rebuild: state = FormState(.mediaRebuild)
            // As logged, a replace or delete carries what it did; one with that record has no form.
            case .replace(let old, let new, nil): state = FormState(.mediaReplace, ["old": .text(old), "new": .text(new)])
            case .delete(let id, nil): state = FormState(.mediaDelete, ["media": .text(id)])
            case .replace, .delete, .undelete, .unreplace: return nil
            }
        case .edit(let edit):
            return EditForms.open(edit, context: context)
        case .unknown, .invalid:
            return nil
        }
        state.opened = command
        settle(&state, context: context)
        // A form that can't build the command back again (a picker without the value, a later part) has none to offer.
        guard build(state, context: context).command == command else { return nil }
        return state
    }

    static func clearValues(_ transition: TransitionSetting?, offset: Int?, starts: Bool) -> [String: CommandValue] {
        var values: [String: CommandValue] = ["clearWith": transition.map { .int($0.ref) } ?? .text("channel"),
                                              "clearLength": .text(transition?.ms.map(FormTime.seconds) ?? "")]
        if starts { values["starts"] = .text(offset.map(FormTime.seconds) ?? "") }
        return values
    }

    static func writeValues(_ write: ChannelWrite) -> [String: CommandValue] {
        var values: [String: CommandValue] = [:]
        switch write.content {
        case .media(let media):
            values["content"] = .text("media")
            values["media"] = .text(media.ref)
            values["in"] = .text(media.inMs.map(FormTime.clock) ?? "")
            values["out"] = .text(media.outMs.map(FormTime.clock) ?? "")
            values["contentGain"] = .text(media.gain.map(FormNumber.text) ?? "")
            values["sync"] = .text(media.syncOffsetMs.map(String.init) ?? "")
            if media.loop {
                values["end"] = .text("loop")
            } else if let end = media.end {
                values["end"] = .text(end.action.rawValue)
                if end.action == .clear { values.merge(clearValues(end.transition, offset: end.offsetMs, starts: true)) { _, new in new } }
            } else {
                values["end"] = .text("default")
            }
        case .text(let fields):
            values["content"] = .text("text")
            values["body"] = .text(fields["body"] ?? "")
            let others = fields.keys.filter { $0 != "body" }.sorted()
            values["fields"] = .int(others.count)
            for (index, name) in others.enumerated() {
                values["fieldName.\(index)"] = .text(name)
                values["fieldText.\(index)"] = .text(fields[name] ?? "")
            }
        case .empty: values["content"] = .text("empty")
        case .slide: values["content"] = .text("slide")
        case .input: values["content"] = .text("input")
        }
        func length(_ ms: Int?) -> CommandValue { .text(ms.map(FormTime.seconds) ?? "") }
        values["rider.transition"] = .bool(write.riders.transition != nil)
        if let rider = write.riders.transition {
            values["transition"] = .int(rider.ref)
            values["transitionLength"] = length(rider.ms)
            values["transitionScope"] = .text(rider.scope.rawValue)
        }
        values["rider.audioTransition"] = .bool(write.riders.audioTransition != nil)
        if let rider = write.riders.audioTransition {
            values["audioTransition"] = .int(rider.ref)
            values["audioTransitionLength"] = length(rider.ms)
            values["audioTransitionScope"] = .text(rider.scope.rawValue)
        }
        values["rider.grade"] = .bool(write.riders.grade != nil)
        if let rider = write.riders.grade {
            values["grade"] = .int(rider.ref)
            values["gradeLength"] = length(rider.ms)
            values["gradeScope"] = .text(rider.scope.rawValue)
        }
        values["rider.gain"] = .bool(write.riders.gain != nil)
        if let rider = write.riders.gain {
            values["gain"] = .text(FormNumber.text(rider.db))
            values["gainScope"] = .text(rider.scope.rawValue)
        }
        return values
    }
}
