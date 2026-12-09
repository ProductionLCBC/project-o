import Foundation
import XCTest
import OCore
@testable import OApp

/// Fills a command browser form as a person would: each picker left at the choice it opens with, or moved to its last
/// one, each rider switched on, and each typed field a form needs given a sample of what it takes.
@MainActor
enum FormDriver {
    /// How a form is filled.
    struct Fill: Equatable {
        /// Each picker and segmented control at its last choice that can be picked, not its first.
        var last = false
        /// Each rider switched on.
        var riders = false
        /// The typed fields a command leaves out filled too: lengths, offsets, an in- and out-point.
        var optional = false

        static let first = Fill()
        static let everything = Fill(last: true, riders: true, optional: true)
    }

    /// Keys a pass at the last choice leaves alone: the action and the field are walked one by one by the tests.
    static let walked: Set<String> = ["action", "field"]

    static func fill(_ start: FormState, _ context: BrowserContext, _ fill: Fill = .first) -> FormState {
        var state = start
        var moved: Set<String> = []
        for _ in 0..<12 {
            let before = state
            for row in CommandForms.rows(state, context: context) where row.later == nil {
                if fill.riders, let check = row.check, !state.flag(check) {
                    state = CommandForms.set(check, .bool(true), in: state, context: context)
                    break
                }
                if let check = row.check, !state.flag(check) { continue }
                var changed = false
                for control in row.controls where control.enabled && control.holdsValue {
                    if fill.last, !walked.contains(control.key), !moved.contains(control.key), let choices = choices(control.kind),
                       let last = choices.last(where: \.canPick) {
                        moved.insert(control.key)
                        if state.values[control.key] != last.value {
                            state = CommandForms.set(control.key, last.value, in: state, context: context)
                            changed = true
                            break
                        }
                    }
                    if typesIn(control.kind), state.typed(control.key) == nil, let typed = sample(control, state, context, optional: fill.optional) {
                        state = CommandForms.set(control.key, .text(typed), in: state, context: context)
                        changed = true
                        break
                    }
                }
                if changed { break }
            }
            if state == before { break }
        }
        return state
    }

    /// A command's form as a person starts it: a list's restore at list 42, the one list the fixture keeps versions of.
    static func begin(_ kind: CommandLeaf.Kind, _ context: BrowserContext) -> FormState {
        let state = CommandForms.start(kind, context: context)
        return kind == .restoreList ? CommandForms.set("list", .int(42), in: state, context: context) : state
    }

    /// Whether a person types into the control, or picks in it.
    static func typesIn(_ kind: FormControl.Kind) -> Bool {
        switch kind {
        case .field, .typed, .combo, .choose, .color: return true
        default: return false
        }
    }

    static func choices(_ kind: FormControl.Kind) -> [FormChoice]? {
        switch kind {
        case .pick(let choices), .segments(let choices): return choices
        default: return nil
        }
    }

    /// What a person types into an empty field the command needs (or, with `optional`, one it may leave out).
    static func sample(_ control: FormControl, _ state: FormState, _ context: BrowserContext, optional: Bool) -> String? {
        if case .combo(let options) = control.kind { return options.first }
        if case .choose = control.kind { return state.leaf == .mediaImport ? "/Users/Shared/Welcome.mov" : nil }
        if case .color = control.kind { return FormColor.text(red: 0.2, green: 0.4, blue: 0.6, alpha: 1) }
        if case .object(let object) = state.leaf { return editSample(control.key, object, state, context, optional: optional) }
        switch control.key {
        case "cue": return "2"
        case "item": return "1"
        case "position": return "1:30"
        case "duration": return "5:00"
        case "text": return "Doors open at {time}"
        case "db": return "-3"
        // A rider switched on is given its value: gain's 0 is its placeholder, and opens again as "0".
        case "gain": return "-6"
        case "body": return "Welcome"
        case "fieldName.0": return "title"
        case "fieldText.0": return "Morning Worship"
        case "path": return state.leaf == .mediaImport ? "/Users/Shared/Welcome.mov" : nil
        default: break
        }
        guard optional else { return nil }
        switch control.key {
        case "length", "transitionLength", "audioTransitionLength", "gradeLength", "clearLength": return "0.5"
        case "after": return "10"
        case "in": return "0:05"
        case "out": return "0:30"
        case "starts": return "2"
        case "contentGain": return "-6"
        default: return nil
        }
    }

    /// An edit's typed fields: a title, a folder's path, a key, and a field's value, its current one where the object has it.
    static func editSample(_ key: String, _ object: EditObject, _ state: FormState, _ context: BrowserContext, optional: Bool) -> String? {
        let action = EditForms.action(state, object)
        switch key {
        case "title": return action == .archive && !optional ? nil : "Sample Title"
        case "path": return "Easter"
        case "to": return action == .rename ? "Advent" : (optional && action != .folder ? String(EditForms.nextNumber(object, context) + 5) : nil)
        case "newKey": return "f5"
        case "label": return "Notes"
        case "writeBody": return "Welcome"
        case "value":
            if action == .insert {
                if object == .keys { return "next" }
                guard let path = EditForms.arrayPath(state), let element = EditForms.element(object, path) else { return nil }
                let template = EditForms.elementTemplate(element)
                // A number list (an audio output's device channels) takes a number it doesn't hold yet.
                if case .whole(let min, _, _) = template.value {
                    let held = EditForms.tree(object, state, context).flatMap { EditForms.descend($0, path.split(separator: ".").map(String.init)) }
                    let taken = Set((held?.arrayValue ?? []).compactMap(\.intValue))
                    var n = min ?? 1
                    while taken.contains(n) { n += 1 }
                    return String(n)
                }
                return value(template, current: nil)
            }
            guard let field = EditFieldList.fields(object).first(where: { $0.path == state.text("field") }) else { return nil }
            let current = EditForms.concrete(field, state).flatMap { path in
                EditForms.tree(object, state, context).flatMap { EditForms.descend($0, path) }
            }
            if let fixed = known[field.path] { return fixed }
            return value(field, current: current)
        default:
            return nil
        }
    }

    /// The values the app's own lists take that a sample by kind can't make: a trigger, an end, a date, a time, a key.
    static let known: [String: String] = [
        "trigger": #"{"type":"go"}"#,
        "defaults.end": #"{"action":"hold"}"#,
        "serviceDate": "2026-12-13",
        "serviceTime": "10:30",
        "key": "f6",
    ]

    /// A value of `field`'s kind as its controls hold it: the current one where there is one, else one in range.
    static func value(_ field: FieldTemplate, current: JSONValue?) -> String? {
        if let current, !current.isNull, case .text(let text)? = EditForms.formValue(field, current), !text.isEmpty { return text }
        switch field.value {
        case .text: return "Sample"
        case .whole(let min, let max, _): return String(Swift.min(max ?? 1, Swift.max(min ?? 1, 1)))
        case .number(let min, let max, _): return FormNumber.text(Swift.min(max ?? 1, Swift.max(min ?? 1, 1)))
        case .time: return "1"
        case .count: return "4"
        case .color: return FormColor.text(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        case .json: return field.nullable ? "null" : "{}"
        case .command: return "next"
        default: return nil
        }
    }

    /// The command a filled form builds, failing the test with what it still needs.
    static func command(_ state: FormState, _ context: BrowserContext, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Command? {
        switch CommandForms.build(state, context: context) {
        case .command(let command): return command
        case .needs(let text), .bad(let text):
            XCTFail("\(what): \(text) — \(state.values)", file: file, line: line)
            return nil
        }
    }

    /// The `cmd` a command is sent as.
    static func name(_ command: Command) -> String? {
        (try? JSONCoding.encode(command))?["cmd"]?.stringValue
    }

    /// The leaves a tree offers that can be picked.
    static func leaves(_ groups: [CommandBranch]) -> [CommandLeaf] {
        groups.flatMap(\.leaves).filter(\.canPick)
    }

    /// An object's form at `action`, the which-pickers set first.
    static func start(_ object: EditObject, _ action: EditFormAction, _ context: BrowserContext, which: [(String, CommandValue)] = []) -> FormState {
        var state = CommandForms.start(.object(object), context: context)
        for (key, value) in which { state = CommandForms.set(key, value, in: state, context: context) }
        return CommandForms.set("action", .text(action.rawValue), in: state, context: context)
    }
}
