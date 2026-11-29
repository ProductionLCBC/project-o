import XCTest
import OCore
@testable import OApp

/// Spec 10 §18, Area 17 — "Each page's control sends its edit; changes to an
/// output that is presenting, an audio output in use, live OSC or connected
/// clients ask first; ... a reserved or malformed key [is] refused; the
/// confirmation of an output on the app's screen defaults to Revert, reverts
/// with the result's inverses after 15 seconds without Keep, and notes the
/// outcome".
final class SettingsModelTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private func text(_ sending: Sending?) -> [String] { sending?.text ?? [] }

    /// Each control's edit, as a table: what it sends in canonical text.
    func test_eachControlSendsItsEdit() {
        let rows: [(Sending?, [String])] = [
            (SettingsEdits.machine("network.oscInPort", .number(8001)), ["edit machine network.oscInPort 8001"]),
            (SettingsEdits.machine("timeFormat", .string("HH:mm")), ["edit machine timeFormat \"HH:mm\""]),
            (SettingsEdits.machine("tracking.grade", .bool(false)), ["edit machine tracking.grade false"]),
            (SettingsEdits.machine("commandBar", .bool(true)), ["edit machine commandBar true"]),
            (SettingsEdits.output(1, "colorRange", .string("limited")), ["edit output 1 colorRange \"limited\""]),
            (SettingsEdits.output(2, "label", .string("Wall")), ["edit output 2 label \"Wall\""]),
            (SettingsEdits.remove(.output, 3), ["edit output 3 delete"]),
            (SettingsEdits.renumber(.output, 3, to: 5), ["edit output 3 renumber 5"]),
            (SettingsEdits.audioOutput(1, "delayMs", .number(40)), ["edit audiooutput 1 delayMs 40"]),
            (SettingsEdits.removeBinding(key: "f5"), ["edit keys keyboard \"f5\" remove"]),
            (SettingsEdits.bindingKey(key: "f5", to: "f6"), ["edit keys keyboard \"f5\" key \"f6\""]),
        ]
        for (sending, expected) in rows {
            XCTAssertEqual(text(sending), expected)
        }
        XCTAssertTrue(text(SettingsEdits.insertBinding(key: "f5", command: .systemClearAll, at: 4)).first?.hasPrefix("edit keys insert bindings 4 ") == true)
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "The media root is sent as the path from the machine root".
    func test_theMediaRootGoesFromTheMachineRoot() {
        XCTAssertEqual(SettingsEdits.relativePath("/Users/av/Project O/library/media", from: "/Users/av/Project O/machine"), "../library/media")
        XCTAssertEqual(SettingsEdits.relativePath("/Users/av/Media", from: "/Users/av/Project O/machine"), "../../Media")
        XCTAssertEqual(text(SettingsEdits.mediaRoot("/Users/av/Shared", machineRoot: "/Users/av/Project O/machine")),
                       ["edit machine mediaRoot \"../../Shared\""])
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "add one ... on stack 1 with first run's transitions (§13)".
    func test_anAddedOutputIsOnStackOneWithFirstRunsTransitions() throws {
        let screen = DetectedScreen(device: "display:FA21CBA0", name: "V247Y E", frame: ScreenFrame(x: 0, y: 0, width: 1920, height: 1080),
                                    mode: VideoFormat(width: 1920, height: 1080, rate: FrameRate(num: 60)))
        let sending = SettingsEdits.addOutput(screen: screen)
        guard case .edit(let edit)? = sending.commands.first, case .create(let body?, _, _) = edit.action else { return XCTFail("a create") }
        XCTAssertEqual(body["defaultStack"], .number(1))
        XCTAssertEqual(body["transitions"], .object(["switch": .number(1), "blackout": .number(2)]))
        XCTAssertEqual(body["kind"], .string("display"))
        XCTAssertEqual(body["colorRange"], .string("full"))
    }

    /// The path to another kind of device is one group, each step an output the engine accepts.
    func test_aDeviceOfTheOtherKindIsOneGroup() {
        let screen = Output(number: 2, defaultStack: 1, kind: .display, device: "display:A")
        let sending = SettingsEdits.device(of: screen, to: "decklink:154e100e")
        XCTAssertTrue(sending.group)
        XCTAssertEqual(sending.text, ["edit output 2 device \"\"", "edit output 2 kind \"sdi\"", "edit output 2 device \"decklink:154e100e\"",
                                      "edit output 2 genlock \"freeRun\""])
        XCTAssertEqual(SettingsEdits.device(of: screen, to: "display:B").text, ["edit output 2 device \"display:B\""])
    }

    /// Spec 10 §11 as corrected — "export writes the keys document ... which an import reads back".
    func test_anExportReadsBackAsAnImport() throws {
        let bindings = [KeyBinding(device: "keyboard", key: "space", command: .next)]
        let data = try XCTUnwrap(SettingsEdits.exportDocument(bindings))
        let document = try JSONValue.parse(data)
        XCTAssertEqual(document["kind"], .string("keys"))
        let sending = try XCTUnwrap(SettingsEdits.importBindings(from: document))
        XCTAssertTrue(sending.text.first?.hasPrefix("edit keys bindings [") == true)
    }

    // MARK: - Asks first

    @MainActor
    func test_whatAsksFirst() {
        var facts = SettingsFacts()
        facts.presenting = [1]
        facts.sounding = [1]
        facts.runningTimers = [3]
        facts.setPopups = [4]
        facts.oscAgo = 120
        facts.lanClients = 2
        let one = Output(number: 1, defaultStack: 1, device: "display:A", format: VideoFormat(rate: FrameRate(num: 60)))
        XCTAssertEqual(SettingsAskFirst.output(one, path: "colorRange", outputs: [one], value: .string("limited"), facts: facts),
                       .outputPresenting(output: 1, removing: false))
        XCTAssertNil(SettingsAskFirst.output(one, path: "label", outputs: [one], value: .string("x"), facts: facts))
        XCTAssertEqual(SettingsAskFirst.output(one, path: "format.rate", outputs: [one], value: .object(["num": .number(60000), "den": .number(1001)]), facts: facts),
                       .needsRestart(rate: FrameRate(num: 60000, den: 1001)))
        XCTAssertEqual(SettingsAskFirst.removeOutput(1, facts: facts), .outputPresenting(output: 1, removing: true))
        XCTAssertNil(SettingsAskFirst.removeOutput(2, facts: facts))
        XCTAssertEqual(SettingsAskFirst.audioOutput(1, path: "channels", facts: facts), .audioOutputInUse(audioOutput: 1, removing: false))
        XCTAssertNil(SettingsAskFirst.audioOutput(1, path: "label", facts: facts))
        let settings = MachineSettings()
        XCTAssertEqual(SettingsAskFirst.machine("mediaRoot", value: .string("../Media"), settings: settings, facts: facts), .mediaRoot)
        XCTAssertEqual(SettingsAskFirst.machine("timers", value: .number(2), settings: settings, facts: facts), .lowerCount(timers: true, losing: [3]))
        XCTAssertNil(SettingsAskFirst.machine("timers", value: .number(3), settings: settings, facts: facts))
        XCTAssertEqual(SettingsAskFirst.machine("popups", value: .number(3), settings: settings, facts: facts), .lowerCount(timers: false, losing: [4]))
        XCTAssertEqual(SettingsAskFirst.machine("network.oscInPort", value: .number(8001), settings: settings, facts: facts), .oscInUse)
        XCTAssertEqual(SettingsAskFirst.machine("network.apiPort", value: .number(8230), settings: settings, facts: facts), .lanClients(2))
        facts.oscAgo = 700
        XCTAssertNil(SettingsAskFirst.machine("network.oscInPort", value: .number(8001), settings: settings, facts: facts))
        XCTAssertEqual(SettingsQuestion.needsRestart(rate: FrameRate(num: 60)).goAhead, "Save and Restart")
    }

    // MARK: - The key recorder (Spec 10 §9)

    func test_theRecorderRefusesCommandAndReservedKeysAndKeepsListening() throws {
        var recorder = KeyRecorder(now: 0)
        let bindings = [KeyBinding(device: "keyboard", key: "shift+escape", command: .systemClearAll)]
        recorder.press(KeyName("k"), command: true, now: 1, bindings: bindings)
        XCTAssertEqual(recorder.message, .commandKey)
        recorder.press(KeyName("alt+right"), command: false, now: 2, bindings: bindings)
        XCTAssertEqual(recorder.state, .listening(until: 10), "still listening")
        recorder.press(KeyName("shift+escape"), command: false, now: 3, bindings: bindings)
        XCTAssertEqual(recorder.state, .recorded(try XCTUnwrap(KeyName("shift+escape"))))
        XCTAssertEqual(recorder.message, .taken(key: "shift+escape", command: "system clearall"))

        var cancelled = KeyRecorder(now: 0)
        cancelled.press(KeyName("escape"), command: false, now: 1, bindings: [])
        XCTAssertEqual(cancelled.state, .cancelled, "plain Escape cancels it")
        var late = KeyRecorder(now: 0)
        late.tick(now: 10)
        XCTAssertEqual(late.state, .timedOut)
    }

    // MARK: - The confirmation of an output on the app's screen (Spec 10 §11)

    func test_theConfirmationRevertsWithTheInversesLastFirst() throws {
        let first = try JSONCoding.encode(GuardedCommand(.edit(EditCommand(.numbered(.output, 2), .set(path: "device", value: .string("display:B"))))))
        let second = try JSONCoding.encode(GuardedCommand(.edit(EditCommand(.numbered(.output, 2), .set(path: "label", value: .string("Side"))))))
        var confirmation = OutputConfirmation(output: 2, applied: [AppliedEdit(command: .null, inverse: first), AppliedEdit(command: .null, inverse: second)], now: 100)
        XCTAssertEqual(confirmation.secondsLeft(now: 100), 15)
        XCTAssertEqual(confirmation.secondsLeft(now: 108.5), 7)
        let revert = try XCTUnwrap(confirmation.end(.timedOut))
        XCTAssertEqual(revert.text, ["edit output 2 label \"Side\"", "edit output 2 device \"display:B\""], "last applied, first put back")
        XCTAssertTrue(revert.group)
        XCTAssertNil(confirmation.end(.revert), "it ends once")
        XCTAssertEqual(confirmation.note(kept: false)["event"], .string("outputConfirm"))

        var kept = OutputConfirmation(output: 2, applied: [AppliedEdit(command: .null, inverse: first)], now: 0)
        XCTAssertNil(kept.end(.keep))
        XCTAssertEqual(kept.note(kept: true)["kept"], .bool(true))
    }
}
