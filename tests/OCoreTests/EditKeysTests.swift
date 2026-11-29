import XCTest
@testable import OCore

/// Spec 10 §11 — the Key bindings page: "each row an edit of the keys
/// document: a new row `edit keys insert bindings K {"device": "keyboard",
/// "key": "f5", "command": {…}}`, a changed command `edit keys keyboard "f5"
/// command {…}`, a changed key `… key "f6"`, a removed row `… remove`, and an
/// import `edit keys bindings [...]`, the whole table as one edit"; Spec 10
/// §9's key names, "The engine refuses a binding of a reserved key, or a key
/// name outside this grammar, with `badValue`".
final class EditKeysTests: XCTestCase {
    typealias F = FixtureLibrary

    private let f5 = "{\"command\": {\"cmd\": \"stack.blackout\", \"stack\": 1, \"state\": \"toggle\"}, \"device\": \"keyboard\", \"key\": \"f5\"}"

    func test_eachVerbRoundTrips() {
        assertRoundTrip(["edit keys insert bindings 4 \(f5)"])
        assertRoundTrip(["edit keys keyboard \"space\" command {\"cmd\": \"playlist.previous\"}"])
        assertRoundTrip(["edit keys keyboard \"right\" key \"pagedown\""])
        assertRoundTrip(["edit keys keyboard \"left\" remove"])
        assertRoundTrip(["edit keys remove bindings 1"])
        assertRoundTrip(["edit keys bindings [\(f5)]"])
    }

    /// Spec 5 §4 — each verb's inverse: a new row is removed by its key, a removed row "`edit.insert` of the
    /// removed value at its old position", a changed key changed back under its new name.
    func test_theInverses() throws {
        var edits = Edits()
        XCTAssertEqual(edits.apply("edit keys insert bindings 4 \(f5)").first?.inverse,
                       EditCommand(.key(device: "keyboard", key: "f5"), .remove(path: nil, at: nil)))
        XCTAssertEqual(edits.machine.keys[4].key, "f5")
        let removed = try XCTUnwrap(edits.apply("edit keys keyboard \"left\" remove").first?.inverse)
        guard case .insert("bindings", 2, let value) = removed.action, removed.address == .keys else { return XCTFail("\(removed)") }
        XCTAssertEqual(value["key"], .string("left"))
        XCTAssertEqual(edits.apply("edit keys keyboard \"right\" key \"pagedown\"").first?.inverse,
                       EditCommand(.key(device: "keyboard", key: "pagedown"), .set(path: "key", value: .string("right"))))
        XCTAssertEqual(edits.apply("edit keys keyboard \"space\" command {\"cmd\": \"playlist.next\"}").first?.isNoop, true)
        XCTAssertEqual(edits.log.last?.changes, [])
    }

    /// Spec 10 §9 — "Some keys are reserved and can't be bound: ⌘-combinations belong to the menus; Tab, ⇧Tab, ⌥
    /// with the arrows, ⌥Return, ⌥Space and ⌃Return are the keyboard's navigation (§15); plain `escape` leaves
    /// fields and closes things"; Spec 5 §6, check 6 — "a key within its device" is unique.
    func test_whatIsRefused() {
        var edits = Edits()
        func binding(_ key: String, _ command: String = "{\"cmd\": \"playlist.next\"}") -> String {
            "edit keys insert bindings 0 {\"command\": \(command), \"device\": \"keyboard\", \"key\": \"\(key)\"}"
        }
        let rows: [(String, RejectionReason)] = [
            (binding("escape"), .badValue),
            (binding("tab"), .badValue),
            (binding("shift+tab"), .badValue),
            (binding("alt+left"), .badValue),
            (binding("alt+return"), .badValue),
            (binding("ctrl+return"), .badValue),
            (binding("alt+space"), .badValue),
            (binding("cmd+k"), .badValue),
            (binding("shift+ctrl+f"), .badValue),
            (binding("F5"), .badValue),
            (binding("space"), .duplicate),
            ("edit keys keyboard \"right\" key \"space\"", .duplicate),
            ("edit keys keyboard \"right\" key \"escape\"", .badValue),
            ("edit keys bindings [\(f5), \(f5)]", .duplicate),
            ("edit keys bindings [{\"command\": {\"cmd\": \"playlist.next\"}, \"device\": \"keyboard\", \"key\": \"alt+up\"}]", .badValue),
            // The command is the machine's own: its stacks and outputs exist here.
            (binding("f6", "{\"cmd\": \"stack.blackout\", \"stack\": 9, \"state\": \"toggle\"}"), .unknownReference),
            (binding("f6", "{\"cmd\": \"output.stack\", \"output\": 4, \"stack\": 1}"), .unknownReference),
            (binding("f6", "{\"cmd\": \"flux.capacitor\"}"), .badValue),
            ("edit keys keyboard \"space\" command {\"cmd\": \"macro.run\", \"macro\": 40}", .unknownReference),
            // Spec 10 §11 as corrected — "a single-row edit of one [another device's binding] is `notInV1`".
            ("edit keys \"streamdeck:AL12K3\" \"button 1\" command {\"cmd\": \"playlist.next\"}", .notInV1),
            ("edit keys insert bindings 0 {\"command\": {\"cmd\": \"playlist.next\"}, \"device\": \"midi:launchpad\", \"key\": \"note 60\"}", .notInV1),
            ("edit keys remove bindings 4", .notInV1),
            ("edit keys keyboard \"f12\" remove", .unknownObject),
            ("edit keys keyboard \"space\" device \"midi:x\"", .readOnlyField),
            ("edit keys keyboard \"space\" when {\"days\": [\"sunday\"], \"time\": \"09:00\"}", .unknownPath),
        ]
        for (text, code) in rows {
            XCTAssertEqual(edits.refuse(text)?.reason, code, text)
        }
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "an import takes them [other devices' rows] as data, unchecked, so an
    /// exported table comes back whole".
    func test_anImportCarriesOtherDevicesRowsAsData() throws {
        var edits = Edits()
        let exported = try JSONCoding.encode(edits.machine.keys)
        let streamDeck = edits.machine.keys.filter { $0.device != "keyboard" }
        edits.apply("edit keys bindings [\(f5), {\"command\": {\"cmd\": \"stack.blackout\", \"stack\": 9, \"state\": \"toggle\"}, \"device\": \"midi:x\", \"key\": \"note 60\"}]")
        XCTAssertEqual(edits.machine.keys.map(\.device), ["keyboard", "midi:x"])
        edits.apply("edit keys bindings \(CommandPrinter.valueText(exported))")
        XCTAssertEqual(edits.machine.keys.filter { $0.device != "keyboard" }, streamDeck)
    }

    /// Spec 5 §6, check 8 — "An edit held by a cue, macro, key binding or scheduler entry is validated when its
    /// holder is saved, like any edit": a binding that holds a reserved binding of its own is refused.
    func test_aHeldEditIsChecked() {
        var edits = Edits()
        let held = "{\"cmd\": \"edit.insert\", \"object\": \"keys\", \"path\": \"bindings\", \"at\": 0, \"value\": {\"command\": {\"cmd\": \"playlist.next\"}, \"device\": \"keyboard\", \"key\": \"escape\"}}"
        XCTAssertEqual(edits.refuse("edit keys keyboard \"space\" command \(held)")?.reason, .badValue)
    }
}
