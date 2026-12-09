import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 11 §13 as corrected 2026-12-08 for Area 29 — the browser's coverage: "every command of Spec 2 §3 has a form
/// that builds it, but for the marked ones and media undelete and unreplace"; every edit verb is offered on an object
/// whose form the editor takes; every editable path of OCore's tables is a field, and each one left out is one the
/// editor refuses. Over the engine's recorded answers, and the roots they were recorded from.
@MainActor
final class CommandCoverageTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    // MARK: - Commands

    /// G-185, Adam's answer 3 — "everything, with the later ones marked": a macro's browser builds every command but
    /// the marked ones (freeze, track, build, Jump in History) and media undelete and unreplace, which a person reaches
    /// through the pool's own Undo.
    func test_everyCommandHasALeafInAMacrosBrowserWhoseFormBuildsIt() throws {
        let context = try BrowserFixture.context()
        var built: Set<String> = []
        for leaf in FormDriver.leaves(CommandCatalog.groups(context: context, scope: .macro(99))) {
            if case .object(let object) = leaf.kind {
                for action in EditForms.actions(object) {
                    if let edit = Self.sample(object, action, context) { built.insert(EditCase.name(edit)) }
                }
                if let unset = Self.unsetSample(object, context) { built.insert(EditCase.name(unset)) }
                continue
            }
            for fill in [FormDriver.Fill.first, .everything] {
                let state = FormDriver.fill(FormDriver.begin(leaf.kind, context), context, fill)
                if let command = FormDriver.command(state, context, leaf.title), let name = FormDriver.name(command) { built.insert(name) }
            }
        }
        let bare: Set<String> = ["next", "previous", "cue", "undo", "redo", "macro"]
        XCTAssertEqual(Command.knownNames.subtracting(bare).subtracting(built),
                       ["channel.freeze", "channel.track", "channel.build", "history.jump", "media.undelete", "media.unreplace"])
        XCTAssertEqual(built.subtracting(Command.knownNames), [], "nothing the vocabulary doesn't know")
    }

    // MARK: - Edits

    /// The editor's verbs, each on at least one object, and every object's every action building an edit the editor
    /// takes on the fixture (Spec 5 §4), or refuses for what the fixture holds, not for what the form sent.
    func test_eachObjectsActionsBuildEditsTheEditorTakes() throws {
        let context = try BrowserFixture.context()
        var offered: Set<String> = []
        var problems: [String] = []
        for object in EditObject.allCases {
            for action in EditForms.actions(object) {
                guard let edit = Self.sample(object, action, context) else {
                    if !Self.unbuildableOnTheFixture.contains("\(object).\(action)") { problems.append("\(object) \(action): no form builds") }
                    continue
                }
                if Self.unbuildableOnTheFixture.contains("\(object).\(action)") { problems.append("\(object) \(action): built, though nothing was to be") }
                offered.insert(EditCase.name(edit))
                let expected = Self.refusedOnTheFixture["\(object).\(action)"]
                switch try BrowserFixture.apply(edit) {
                case .success:
                    if let expected { problems.append("\(object) \(action): taken, though \(expected) was expected — \(CommandText.print(.edit(edit)) ?? "")") }
                case .failure(let rejection):
                    if rejection.reason != expected {
                        problems.append("\(object) \(action): \(rejection.reason) \(rejection.message) — \(CommandText.print(.edit(edit)) ?? "")")
                    }
                }
            }
        }
        if let unset = Self.unsetSample(.settings, context) { offered.insert(EditCase.name(unset)) }
        XCTAssertEqual(problems, [])
        XCTAssertEqual(Set(EditAction.commandNames).subtracting(offered), [], "every verb is offered on an object")
        XCTAssertEqual(EditForms.actions(.inputs), [], "inputs are v1.5's (G-187)")
    }

    /// The pairs the fixture itself refuses, and why: "Preset 1 and Transitions 1–3 can't be deleted, renumbered or
    /// swapped" (Spec 5 §6), and the fixture has no others; and output 1 renumbered to 2, the next free number, which
    /// references in the fixture already name (Spec 5 §6, check 5).
    static let refusedOnTheFixture: [String: RejectionReason] = [
        "transitions.delete": .protected, "transitions.renumber": .protected,
        "outputs.renumber": .danglingReferences,
    ]

    /// The actions with nothing to act on in the fixture: one grade and one output, nothing to swap with; transitions
    /// 1–3 alone, all built in, which Swap's With leaves out; and each channel with one audio output, nothing to move.
    static let unbuildableOnTheFixture: Set<String> = ["grades.swap", "outputs.swap", "transitions.swap", "channels.move"]

    /// Every field a Set a Field offers, set to a value of its kind, and each one that may be left out unset: the editor
    /// takes each (Spec 5 §6, checks 3 and 4).
    func test_everyFieldIsSetAndUnsetAsTheEditorTakesIt() throws {
        let context = try BrowserFixture.context()
        var problems: [String] = []
        var unnamed: [String] = []
        for object in EditObject.allCases where EditForms.actions(object).contains(.set) {
            for field in EditFieldList.fields(object) where field.canSet {
                var state = FormDriver.start(object, .set, context, which: Self.which(object, .set, context))
                state = CommandForms.set("field", .text(field.path), in: state, context: context)
                state = FormDriver.fill(state, context)
                guard EditForms.concrete(field, state) != nil else {
                    unnamed.append("\(object) \(field.path)")
                    continue
                }
                var edits: [EditCommand] = []
                if case .command(.edit(let edit)) = CommandForms.build(state, context: context) {
                    edits.append(edit)
                } else {
                    problems.append("\(object) \(field.path): \(CommandForms.build(state, context: context).problem ?? "")")
                }
                if field.unsettable, field.value != .hue {
                    let unset = CommandForms.set("notSet", .bool(true), in: state, context: context)
                    if case .command(.edit(let edit)) = CommandForms.build(unset, context: context) { edits.append(edit) }
                }
                if field.value == .hue {
                    let hue = CommandForms.set("value", .text(SectionHue.teal.rawValue), in: state, context: context)
                    if case .command(.edit(let edit)) = CommandForms.build(hue, context: context) { edits.append(edit) }
                }
                for edit in edits {
                    if case .failure(let rejection) = try BrowserFixture.apply(edit) {
                        problems.append("\(object) \(field.path): \(rejection.reason) \(rejection.message) — \(CommandText.print(.edit(edit)) ?? "")")
                    }
                }
            }
        }
        XCTAssertEqual(problems, [])
        // The fixture's objects with an empty array where a field names one of its items: nothing to name there.
        XCTAssertEqual(unnamed, Self.emptyOnTheFixture)
    }

    static let emptyOnTheFixture: [String] = []

    /// G-186 and Spec 10 §11, "What v1 doesn't edit" — every editable path of OCore's tables is in a field menu, but
    /// those v1 refuses, and the editor refuses each of those with `notInV1`.
    func test_everyPathOfTheTablesIsAFieldOrOneTheEditorRefuses() throws {
        let context = try BrowserFixture.context()
        let tables: [(EditObject, EditField, EditAddress)] = [
            (.settings, EditFields.machine, .machine), (.sectionColors, EditFields.library, .library),
        ] + EditObject.allCases.compactMap { object in
            guard object != .lists, object != .inputs, let type = object.type, let table = EditFields.table(for: type) else { return nil }
            let number = EditForms.numbers(object, context).first ?? 1
            return (object, table, .numbered(type, number))
        }
        var leftOut: [String] = []
        var problems: [String] = []
        for (object, table, address) in tables {
            let never = object.type.map { EditFields.neverEdited(in: $0) } ?? []
            for (path, field) in Self.paths(table) where !never.contains(path) {
                let concrete = path.replacingOccurrences(of: "*", with: "1").replacingOccurrences(of: "#", with: "0")
                if EditFieldList.match(concrete, in: EditFieldList.fields(object)) != nil { continue }
                leftOut.append("\(object) \(path)")
                let edit = EditCommand(address, .set(path: concrete, value: EditForms.fresh(field, name: String(path.split(separator: ".").last ?? ""))))
                switch try BrowserFixture.apply(edit) {
                case .success: problems.append("\(object) \(path): taken")
                case .failure(let rejection) where rejection.reason != .notInV1: problems.append("\(object) \(path): \(rejection.reason) \(rejection.message)")
                case .failure: break
                }
            }
        }
        XCTAssertEqual(leftOut.sorted(), ["outputs keyFillPartner", "outputs keyMode", "settings defaultRole", "settings snapshots.cadence",
                                          "settings snapshots.retention", "settings tracking.chase"])
        XCTAssertEqual(problems, [])
        // "an output of kind `ndi` or `multiviewer`": not among Kind's choices, and refused.
        let kind = try XCTUnwrap(EditFieldList.field(.outputs, "kind"))
        guard case .choice(let kinds) = kind.value else { return XCTFail("an output's kind is a choice") }
        XCTAssertFalse(kinds.contains("ndi"))
        XCTAssertFalse(kinds.contains("multiviewer"))
        for word in ["ndi", "multiviewer"] {
            let edit = EditCommand(.numbered(.output, 1), .set(path: "kind", value: .string(word)))
            guard case .failure(let rejection) = try BrowserFixture.apply(edit) else { return XCTFail("kind \(word) taken") }
            XCTAssertEqual(rejection.reason, .notInV1)
        }
        // "other devices' bindings": a Stream Deck's isn't offered, and its edit is refused.
        XCTAssertFalse(EditForms.keyBindings(context).contains { $0.device != "keyboard" })
        let deck = EditCommand(.key(device: "streamdeck:AL12K3", key: "button 1"), .set(path: "command", value: .object(["cmd": .string("playlist.next")])))
        guard case .failure(let rejection) = try BrowserFixture.apply(deck) else { return XCTFail("another device's binding edited") }
        XCTAssertEqual(rejection.reason, .notInV1)
    }

    /// Every path a table names that an edit could, as its pattern (`layouts.*.boxes.#.frame`), with its part.
    static func paths(_ table: EditField) -> [(String, EditField)] {
        var out: [(String, EditField)] = []
        func visit(_ field: EditField, _ path: [String]) {
            let text = path.joined(separator: ".")
            switch field {
            case .readOnly, .literal: return
            case .optional(let inner): visit(inner, path)
            case .record(let parts, _):
                if Set(parts.keys) == ["r", "g", "b", "a"] { return out.append((text, field)) }
                for (key, part) in parts { visit(part, path + [key]) }
            case .map(let element, _):
                out.append((text, field))
                visit(element, path + ["*"])
            case .list(let element):
                out.append((text, field))
                visit(element, path + ["#"])
            case .commands:
                out.append((text, field))
                visit(.command, path + ["#"])
            default:
                out.append((text, field))
            }
        }
        visit(table, [])
        return out
    }

    // MARK: - Samples

    /// What picks which one for a sample of `object`'s `action`: a list with sections and cues, the live playlist, the
    /// numbered object last in line (the first ones are often protected or referenced).
    static func which(_ object: EditObject, _ action: EditFormAction, _ context: BrowserContext) -> [(String, CommandValue)] {
        switch object {
        case .cues: return [("list", .int(42))]
        case .items: return [("playlist", .text(Recorded.sunday))]
        case .lists where action == .insertCue: return [("list", .int(42))]
        case .playlists: return [("playlist", .text(Recorded.sunday))]
        case .slots: return [("stack", .int(1))]
        default:
            guard object.type != nil, object != .lists, let last = EditForms.numbers(object, context).max() else { return [] }
            return [("number", .int(last))]
        }
    }

    /// The edit a person builds for `object`'s `action` with what the fixture has: Set a Field's first field, an
    /// array's verbs on the first array with items enough.
    static func sample(_ object: EditObject, _ action: EditFormAction, _ context: BrowserContext) -> EditCommand? {
        if let edit = sample(object, action, context, which: which(object, action, context)) { return edit }
        // A move or a swap needs something to move or swap with: the other objects, from the last.
        guard [.move, .swap].contains(action), object.type != nil, object != .lists else { return nil }
        for number in EditForms.numbers(object, context).sorted(by: >) {
            if let edit = sample(object, action, context, which: [("number", .int(number))]) { return edit }
        }
        return nil
    }

    static func sample(_ object: EditObject, _ action: EditFormAction, _ context: BrowserContext, which: [(String, CommandValue)]) -> EditCommand? {
        let start = FormDriver.start(object, action, context, which: which)
        var tries: [FormState] = []
        switch action {
        case .set:
            for field in EditFieldList.fields(object) where field.canSet {
                tries.append(CommandForms.set("field", .text(field.path), in: start, context: context))
            }
        case .insert, .remove, .move:
            // A cue's, an item's, a slot's and a binding's own; another object's on one of its arrays.
            let arrays = EditFieldList.arrays(object)
            tries = EditForms.ownsMoves(object) || arrays.isEmpty ? [start] : arrays.map { CommandForms.set("array", .text($0.path), in: start, context: context) }
        default:
            tries = [start]
        }
        for state in tries {
            if case .command(.edit(let edit)) = CommandForms.build(FormDriver.fill(state, context), context: context) { return edit }
        }
        return nil
    }

    /// An `unset` from the first field of `object` that may be left out.
    static func unsetSample(_ object: EditObject, _ context: BrowserContext) -> EditCommand? {
        guard EditForms.actions(object).contains(.set),
              let field = EditFieldList.fields(object).first(where: { $0.canSet && $0.unsettable && $0.value != .hue && $0.wildcards.isEmpty }) else { return nil }
        var state = FormDriver.start(object, .set, context, which: which(object, .set, context))
        state = CommandForms.set("field", .text(field.path), in: state, context: context)
        state = CommandForms.set("notSet", .bool(true), in: FormDriver.fill(state, context), context: context)
        guard case .command(.edit(let edit)) = CommandForms.build(state, context: context) else { return nil }
        return edit
    }
}

/// An edit's `cmd`, as the vocabulary names it.
@MainActor
enum EditCase {
    static func name(_ edit: EditCommand) -> String { FormDriver.name(.edit(edit)) ?? "" }
}
