import XCTest
import OCore

/// Spec 11 §13 as corrected for Area 29 (G-186) — the browser lists an edit's fields from "OCore's
/// tables, the ones the engine checks edits against, made public and read-only". This file imports
/// OCore without `@testable`, so it sees only what the app sees: it compiles only while the tables
/// are public, and it walks them through their public cases alone. Spec 5 §3 names a part by "field
/// names as they appear on disk, joined by dots, with array positions as numbers from 0 and map
/// keys as written"; here a position reads `#` and a key `*`.
final class EditFieldsListingTests: XCTestCase {
    /// Every part a table names, with what it takes, walked as the browser walks it.
    static func listing(_ field: EditField, at path: String = "", readOnly: Bool = false, into out: inout [String: String]) {
        func under(_ name: String) -> String { path.isEmpty ? name : path + "." + name }
        func put(_ kind: String) { out[path] = readOnly ? kind + ", read-only" : kind }
        switch field {
        case .text: put("text")
        case .flag: put("on or off")
        case .whole(let min, let max): put("whole " + span(min.map(String.init), max.map(String.init)))
        case .number(let min, let max): put("number " + span(min.map { String(Int($0)) }, max.map { String(Int($0)) }))
        case .choice(let words): put(words.joined(separator: "|"))
        case .wholeChoice(let numbers): put(numbers.map(String.init).joined(separator: "|"))
        case .reference(let type): put(type.rawValue)
        case .optional(let inner):
            var one: [String: String] = [:]
            listing(inner, at: path, readOnly: readOnly, into: &one)
            for (key, kind) in one { out[key] = key == path ? kind + " or null" : kind }
        case .record(let fields, let optional):
            if !path.isEmpty { put("record") }
            for (name, inner) in fields {
                listing(inner, at: under(name), readOnly: readOnly, into: &out)
                if optional.contains(name), let kind = out[under(name)] { out[under(name)] = kind + ", may be left out" }
            }
        case .map(let inner, let keys):
            put("map by " + { switch keys { case .layout: return "layout"; case .axis: return "axis"; case .sectionKey: return "section key" } }())
            listing(inner, at: under("*"), readOnly: readOnly, into: &out)
        case .list(let inner):
            put("list")
            listing(inner, at: under("#"), readOnly: readOnly, into: &out)
        case .either(let shapes):
            put("either")
            for shape in shapes { listing(shape, at: path, readOnly: readOnly, into: &out) }
            out[path] = readOnly ? "either, read-only" : "either"
        case .literal(let word): put("\"" + word + "\"")
        case .commands: put("commands")
        case .command: put("command")
        case .anything: put("anything")
        case .readOnly(let inner): listing(inner, at: path, readOnly: true, into: &out)
        }
    }

    private static func span(_ min: String?, _ max: String?) -> String {
        switch (min, max) {
        case (nil, nil): return "any"
        case (let min?, nil): return min + " or more"
        case (nil, let max?): return max + " or less"
        case (let min?, let max?): return min + " to " + max
        }
    }

    static func listing(_ field: EditField) -> [String: String] {
        var out: [String: String] = [:]
        listing(field, into: &out)
        return out
    }

    // MARK: - Spec 5 §6, checks 3 and 4, read from outside OCore

    func test_everyNumberedObjectButListsAndInputsHasATable() {
        for type in NumberedType.allCases {
            switch type {
            case .list, .input: XCTAssertNil(EditFields.table(for: type), "\(type.rawValue): the editor checks it part by part")
            default: XCTAssertNotNil(EditFields.table(for: type), type.rawValue)
            }
        }
    }

    func test_aTableSaysEveryPartAndWhatItTakes() throws {
        let channel = Self.listing(try XCTUnwrap(EditFields.table(for: .channel)))
        XCTAssertEqual(channel["decoderCap"], "2|3 or null", "a decoder cap of 2 or 3")
        XCTAssertEqual(channel["defaults.gain"], "number -60 to 60", "gain within ±60 dB")
        XCTAssertEqual(channel["defaults.transition"], "transition")
        XCTAssertEqual(channel["audioOutputs.#"], "audioOutput")
        XCTAssertEqual(channel["renderSize"], "either")
        XCTAssertEqual(channel["renderSize.width"], "whole 1 or more")
        XCTAssertEqual(channel["uuid"], "text, read-only")
        XCTAssertEqual(channel["number"], "whole 1 or more, read-only")
        XCTAssertEqual(channel["label"], "text")

        let stack = Self.listing(try XCTUnwrap(EditFields.table(for: .stack)))
        XCTAssertEqual(stack["slots.#.opacity"], "number 0 to 1")
        XCTAssertEqual(stack["slots.#.preset"], "preset or null")
        XCTAssertEqual(stack["base"], "black|transparent")

        let preset = Self.listing(try XCTUnwrap(EditFields.table(for: .preset)))
        XCTAssertEqual(preset["layouts"], "map by layout")
        XCTAssertEqual(preset["layouts.*.boxes.#.frame.x"], "number 0 to 1", "box frames 0–1")
        XCTAssertEqual(preset["layouts.*.boxes.#.textStyle.variations"], "map by axis")
        XCTAssertEqual(preset["builtIn"], "on or off, read-only")

        let audioTransition = Self.listing(try XCTUnwrap(EditFields.table(for: .audioTransition)))
        XCTAssertEqual(audioTransition["offsetMs"], "whole -1000 to 1000", "offsets within ±1000 ms")

        let macro = Self.listing(try XCTUnwrap(EditFields.table(for: .macro)))
        XCTAssertEqual(macro["commands"], "commands")
        XCTAssertEqual(macro["color.r"], "number 0 to 1")

        // The table is the schema's; what v1 doesn't edit (Spec 10 §11) is the app's to leave out of its menus.
        let output = Self.listing(try XCTUnwrap(EditFields.table(for: .output)))
        XCTAssertEqual(output["kind"], "sdi|display|ndi|multiviewer")
        XCTAssertEqual(output["format.rate.num"], "whole 1 or more")
        XCTAssertEqual(output["keyFillPartner"], "output or null")

        let audioOutput = Self.listing(try XCTUnwrap(EditFields.table(for: .audioOutput)))
        XCTAssertEqual(audioOutput["delayMs"], "whole 0 to 1000")
        XCTAssertEqual(audioOutput["kind"], "device|sdiEmbedded")
    }

    func test_theMachineTheKeysAndTheLibraryHaveTablesToo() {
        let machine = Self.listing(EditFields.machine)
        XCTAssertEqual(machine["campusName"], "text")
        XCTAssertEqual(machine["libraryMode"], "readOnlyMasters|writable")
        XCTAssertEqual(machine["timers.#.label"], "text")
        XCTAssertEqual(machine["network.oscInPort"], "whole 1 to 65535")
        XCTAssertEqual(machine["network.apiToken"], "text, read-only")
        XCTAssertEqual(machine["uuid"], "text, read-only")
        XCTAssertEqual(machine["dropChannels"], "record, may be left out")

        let keys = Self.listing(EditFields.keys)
        XCTAssertEqual(keys["bindings.#.command"], "command")
        XCTAssertEqual(keys["bindings.#.key"], "text or null, may be left out")
        XCTAssertEqual(keys["bindings.#.when.days.#"], "sunday|monday|tuesday|wednesday|thursday|friday|saturday")

        let library = Self.listing(EditFields.library)
        XCTAssertEqual(library["sectionHues"], "map by section key, may be left out")
        XCTAssertEqual(library["sectionHues.*"], "teal|violet|magenta|indigo|lime|sky|slate|lilac")
        XCTAssertEqual(library["name"], "text, read-only")
    }

    func test_whatIsNeverEditedAsAnObjectsOwnFieldsReadIt() {
        let seven: Set<String> = ["uuid", "schema", "app", "kind", "version", "builtIn", "number"]
        XCTAssertEqual(EditFields.neverEdited(in: nil), seven)
        XCTAssertEqual(EditFields.neverEdited(in: .channel), seven)
        // Spec 5 §6 as corrected 2026-11-28 — an output's or audio output's `kind` is a field of its own.
        XCTAssertEqual(EditFields.neverEdited(in: .output), seven.subtracting(["kind"]))
        XCTAssertEqual(EditFields.neverEdited(in: .audioOutput), seven.subtracting(["kind"]))
    }
}
