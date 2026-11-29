import XCTest
@testable import OCore

/// Spec 10 §11 — the Outputs page: "add one from the devices the engine
/// reports (`devices`), on stack 1 with first run's transitions (§13), remove
/// one, renumber one (`edit output N renumber M`, Spec 5 §4), and each one's
/// label, device, format, color range and, for SDI, genlock", through Spec
/// 5's edit path, with Spec 5 §6's checks as corrected 2026-11-28.
final class EditOutputTests: XCTestCase {
    typealias F = FixtureLibrary

    /// The fixture's display (1080p60) and DeckLink port (1080i29.97) are two
    /// rate families, which no tick paces (Spec 4 §2); with the port at
    /// 1080i30 they are one, as the engine could start with them.
    private func oneFamily() -> Edits {
        var edits = Edits()
        edits.machine.outputs[1].format.rate = FrameRate(num: 30, den: 1)
        return edits
    }

    private let port = DetectedPort(device: "decklink:8f3a21c0", name: "DeckLink SDI 4K", modes: [
        VideoFormat(width: 1920, height: 1080, rate: FrameRate(num: 30, den: 1), interlaced: true),
        VideoFormat(width: 1920, height: 1080, rate: FrameRate(num: 30000, den: 1001), interlaced: true),
        VideoFormat(width: 1920, height: 1080, rate: FrameRate(num: 60, den: 1)),
    ])

    func test_eachFieldRoundTrips() {
        assertRoundTrip(["edit output 1 label \"Wall\""])
        assertRoundTrip(["edit output 1 colorRange limited"])
        assertRoundTrip(["edit output 2 colorRange full"])
        assertRoundTrip(["edit output 2 genlock freeRun"])
        assertRoundTrip(["edit output 1 device \"display:FA21CBA0-0000-0000-0000-000000000001\""])
        // A format edit that makes the fixture's outputs one family, then one within it.
        assertRoundTrip(["edit output 2 format.rate {\"den\": 1, \"num\": 30}"])
        assertRoundTrip(["edit output 2 format.rate {\"den\": 1, \"num\": 30}", "edit output 1 format.width 3840"])
        // Area 14's edits of the same output, on the same shelf now.
        assertRoundTrip(["edit output 1 defaultStack 2", "edit output 1 transitions.switch 3"])
    }

    func test_addRemoveRenumberAndSwapRoundTrip() {
        assertRoundTrip(["edit output 2 format.rate {\"den\": 1, \"num\": 30}",
                         "edit output create {\"device\": \"display:FA21CBA0-0000-0000-0000-000000000001\", \"label\": \"Side\"}"])
        assertRoundTrip(["edit output 2 delete"])
        assertRoundTrip(["edit output 1 delete"])
        assertRoundTrip(["edit output 2 renumber 5"])
        assertRoundTrip(["edit output 1 swap 2"])
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "add one ... on stack 1 with first run's transitions (§13)": cut to
    /// switch and dissolve to black out.
    func test_aNewOutputIsADisplayOnStackOne() throws {
        var edits = oneFamily()
        let outcomes = edits.apply("edit output create {\"device\": \"display:FA21CBA0-0000-0000-0000-000000000001\", \"label\": \"Side\"}")
        let made = try XCTUnwrap(edits.machine.output(3))
        XCTAssertEqual(made.kind, .display)
        XCTAssertEqual(made.defaultStack, 1)
        XCTAssertEqual(made.transitions, OutputTransitions(switch: 1, blackout: 2))
        XCTAssertEqual(made.uuid, Edits.pick(1))
        XCTAssertEqual(made.colorRange, .full)
        XCTAssertNil(made.genlock)
        XCTAssertEqual(outcomes.first?.inverse, EditCommand(.numbered(.output, 3), .delete))
        XCTAssertEqual(outcomes.first?.changes, [Edits.changed(.output, 3)])
    }

    /// The path to another kind of device: one group that empties the device, sets the kind, then names the new
    /// device, each step an output the checks accept, so the output keeps its number, uuid and live stack.
    func test_anOutputMovesToAnotherKindOfDeviceInOneGroup() throws {
        var edits = oneFamily()
        var outcomes: [EditOutcome] = []
        for text in ["edit output 2 genlock null", "edit output 2 device \"\"", "edit output 2 kind display",
                     "edit output 2 device \"display:FA21CBA0-0000-0000-0000-000000000001\""] {
            outcomes += edits.apply(text)
        }
        let moved = try XCTUnwrap(edits.machine.output(2))
        XCTAssertEqual(moved.kind, .display)
        XCTAssertEqual(moved.uuid, F.uuid("0d7d", 2))
        edits.undo(outcomes)
        XCTAssertEqual(edits.machine.output(2)?.kind, .sdi)
        XCTAssertEqual(edits.machine.output(2)?.genlock, .reference)
        XCTAssertEqual(edits.machine.output(2)?.device, "decklink:8f3a21c0")
    }

    /// Spec 5 §6 — one row per code an output edit can be refused with.
    func test_whatIsRefused() {
        var edits = oneFamily()
        edits.context.checks = MachineChecks(devices: DetectedDevices(ports: [port]))
        let rows: [(String, RejectionReason)] = [
            // Spec 10 §11, "What v1 doesn't edit".
            ("edit output 1 kind ndi", .notInV1),
            ("edit output 1 kind multiviewer", .notInV1),
            ("edit output 1 keyFillPartner 2", .notInV1),
            ("edit output 1 keyMode unshaped", .notInV1),
            ("edit output create {\"keyMode\": \"unshaped\"}", .notInV1),
            // A device fits its kind; genlock is SDI only.
            ("edit output 1 device \"decklink:0000\"", .badValue),
            ("edit output 2 device \"display:FA21CBA0-0000-0000-0000-000000000001\"", .badValue),
            ("edit output 1 kind sdi", .badValue),
            ("edit output 1 genlock reference", .badValue),
            // Spec 5 §6, check 4 as corrected — a mode the present port doesn't play; outputs no tick paces.
            ("edit output 2 format.rate {\"den\": 1, \"num\": 25}", .badValue),
            ("edit output 1 format.rate {\"den\": 1, \"num\": 50}", .badValue),
            ("edit output 1 format.rate {\"den\": 1001, \"num\": 60000}", .badValue),
            ("edit output 1 colorRange wide", .badValue),
            ("edit output 1 format.width 0", .badValue),
            // Spec 5 §6, check 6 as corrected — two outputs can't share a device.
            ("edit output create {\"device\": \"display:37D8832A-2D66-02CA-B9F7-8F30A301B230\"}", .duplicate),
            ("edit output 1 renumber 2", .duplicate),
            ("edit output 1 defaultStack 9", .unknownReference),
            ("edit output 1 transitions.blackout 99", .unknownReference),
            ("edit output 9 label \"x\"", .unknownObject),
            ("edit output 1 uuid \"0d7d0000-0000-4000-8000-000000000009\"", .readOnlyField),
            ("edit output 1 number 4", .readOnlyField),
            ("edit output 1 brightness 3", .unknownPath),
        ]
        for (text, code) in rows {
            XCTAssertEqual(edits.refuse(text)?.reason, code, text)
        }
    }

    /// Spec 5 §6 as corrected 2026-11-28 — a DeckLink mode is checked "while the port is present", against the
    /// modes it plays; with the port away, the rate rule alone.
    func test_aDeckLinkModeIsCheckedWhileItsPortIsThere() {
        var edits = oneFamily()
        edits.context.checks = MachineChecks(devices: DetectedDevices(ports: [port]))
        edits.apply("edit output 2 format {\"height\": 1080, \"interlaced\": false, \"rate\": {\"den\": 1, \"num\": 60}, \"width\": 1920}")
        XCTAssertEqual(edits.refuse("edit output 2 format.width 3840")?.reason, .badValue)
        edits.context.checks = MachineChecks(devices: DetectedDevices())
        edits.apply("edit output 2 format.width 3840")
    }

    /// Spec 5 §6 as corrected — "An edit of the outputs never leaves them as the engine couldn't start with them":
    /// a delete that leaves a rate dividing no tick is refused, and an edit that changes no rate passes on outputs
    /// that were already two families.
    func test_theOutputsStayLaunchable() {
        var edits = Edits()
        edits.machine.outputs = [
            Output(number: 1, defaultStack: 1, uuid: F.uuid("0d7d", 1), device: "display:A", format: VideoFormat(rate: FrameRate(num: 60))),
            Output(number: 2, defaultStack: 1, uuid: F.uuid("0d7d", 2), device: "display:B", format: VideoFormat(rate: FrameRate(num: 30))),
            Output(number: 3, defaultStack: 1, uuid: F.uuid("0d7d", 3), device: "display:C", format: VideoFormat(rate: FrameRate(num: 20))),
        ]
        XCTAssertEqual(edits.refuse("edit output 1 delete")?.reason, .badValue)
        edits.apply("edit output 3 delete")
        // The fixture's two families: a label still changes, a new output doesn't come.
        var fixture = Edits()
        fixture.apply("edit output 2 label \"Program\"")
        XCTAssertEqual(fixture.refuse("edit output create {\"device\": \"display:FA21CBA0-0000-0000-0000-000000000001\"}")?.reason, .badValue)
    }

    /// Spec 5 §4 — a machine-level renumber "rewrites references in the machine root only" (the SDI output's
    /// embedded audio follows it) "and returns a warning listing the portable references that now name
    /// something else on this machine".
    func test_aRenumberRewritesTheMachineRootAndWarns() throws {
        var edits = Edits()
        let outcome = try XCTUnwrap(edits.apply("edit output 2 renumber 5").first)
        XCTAssertEqual(edits.machine.audioOutput(2)?.device, .sdiOutput(5))
        XCTAssertEqual(outcome.inverse, EditCommand(.numbered(.output, 5), .renumber(to: 2)))
        XCTAssertTrue(outcome.changes.contains(Edits.changed(.output, 5)))
        XCTAssertTrue(outcome.changes.contains(Edits.changed(.audioOutput, 2, ["device"])))
        let portable = References.to(.output, 2, library: edits.library, machine: edits.machine).filter(\.site.isPortable)
        XCTAssertEqual(outcome.warnings.isEmpty, portable.isEmpty, "\(outcome.warnings)")
    }

    /// Spec 1 §4 — an edit a macro holds names an output by number, and follows it when it is renumbered;
    /// `valueMapped` maps a held key binding's command through the binding's table.
    func test_aHeldEditFollowsARenumberedOutput() throws {
        var edits = Edits()
        edits.apply("edit macro 7 create {\"commands\": [{\"cmd\": \"edit.set\", \"object\": \"output\", \"output\": 2, \"path\": \"genlock\", \"value\": \"freeRun\"}, {\"cmd\": \"edit.set\", \"object\": \"key\", \"device\": \"keyboard\", \"key\": \"space\", \"path\": \"command\", \"value\": {\"cmd\": \"output.stack\", \"output\": 2, \"stack\": 1}}]}")
        edits.apply("edit output 2 renumber 6")
        let macro = try XCTUnwrap(edits.machine.macro(7) ?? edits.library.macro(7))
        let texts = macro.commands.compactMap { CommandText.print($0.command) }
        XCTAssertEqual(texts, ["edit output 6 genlock \"freeRun\"",
                               "edit keys keyboard \"space\" command { \"cmd\": \"output.stack\", \"output\": 6, \"stack\": 1 }"])
    }

    /// Spec 5 §1 and §2 as corrected 2026-11-28 — "an output that an edit makes starts on its default stack, a
    /// deleted one's entry goes, and a renumbered or swapped output keeps the stack it shows"; "lowering [a
    /// count] drops the slots above it ... a set popup with them".
    func test_theStateFollowsTheOutputsAndTheCounts() throws {
        let (library, fixture, _) = F.load()
        var state = ShowState.fresh(library: library, machine: fixture)
        state.outputs = [1: 1, 2: 2]
        state.popups = [1: "Welcome", 3: "Parking lot B", 4: "Nursery"]

        var scratch = library
        var renumbered = fixture
        _ = Identity.renumber(.output, from: 2, to: 5, library: &scratch, machine: &renumbered)
        XCTAssertEqual(state.reconciled(library: library, machine: renumbered, previous: fixture).outputs, [1: 1, 5: 2])

        var swapped = fixture
        _ = Identity.swap(.output, 1, 2, library: &scratch, machine: &swapped)
        XCTAssertEqual(state.reconciled(library: library, machine: swapped, previous: fixture).outputs, [1: 2, 2: 1])

        var grown = fixture
        grown.outputs.append(Output(number: 3, defaultStack: 2, uuid: UUID(), device: "display:C"))
        grown.outputs.removeFirst()
        grown.settings.popups = 3
        let after = state.reconciled(library: library, machine: grown, previous: fixture)
        XCTAssertEqual(after.outputs, [2: 2, 3: 2])
        XCTAssertEqual(after.popups, [1: "Welcome", 3: "Parking lot B"])
    }
}
