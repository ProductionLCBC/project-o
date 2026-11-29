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

    /// Spec 10 §9 — "it records the next press, for up to ten seconds ("Press a key…")": the seconds left, counted
    /// from when it started on the app's clock (Adam's try of 2026-11-29 showed the clock's own reading instead).
    func test_theRecorderCountsDownItsTenSeconds() throws {
        var recorder = KeyRecorder(now: 5_000)
        XCTAssertEqual(recorder.secondsLeft(now: 5_000), 10)
        XCTAssertEqual(recorder.secondsLeft(now: 5_003.5), 7)
        XCTAssertEqual(recorder.secondsLeft(now: 5_012), 0)
        recorder.press(KeyName("f6"), command: false, now: 5_001, bindings: [])
        XCTAssertEqual(recorder.secondsLeft(now: 5_001), 0, "recorded, it listens no more")
    }

    // MARK: - Audio outputs (Spec 10 §11, Spec 1 §3)

    /// Spec 1 §3 — `channels`, "array of device channel indices": offered as a menu of the device's channels, each
    /// pair for stereo, then each channel alone, which a stereo sound reaches summed (Spec 4 §11); a value the
    /// document holds that is neither comes first, as written (Adam's try of 2026-11-29: "audio channels should
    /// probably just be a dropdown").
    @MainActor
    func test_audioChannelsAreChosenFromTheDevicesChannels() {
        XCTAssertEqual(SettingsEdits.channelChoices(deviceChannels: 2, current: [0, 1]), [[0, 1], [0], [1]])
        XCTAssertEqual(SettingsEdits.channelChoices(deviceChannels: 1, current: [0]), [[0]])
        XCTAssertEqual(SettingsEdits.channelChoices(deviceChannels: 5, current: [2, 3]), [[0, 1], [2, 3], [0], [1], [2], [3], [4]])
        XCTAssertEqual(SettingsEdits.channelChoices(deviceChannels: 2, current: [0, 3]), [[0, 3], [0, 1], [0], [1]], "kept as written")
        XCTAssertEqual(SettingsEdits.channelChoices(deviceChannels: 2, current: []), [[], [0, 1], [0], [1]])
        XCTAssertEqual(SettingsEdits.channelWords([0, 1]), "1–2")
        XCTAssertEqual(SettingsEdits.channelWords([4]), "5 (mono)")
        XCTAssertEqual(SettingsEdits.channelWords([0, 3]), "1, 4")
        XCTAssertEqual(SettingsEdits.channelWords([1, 0]), "2, 1", "a pair out of order is not stereo's pair")
        XCTAssertEqual(SettingsEdits.audioOutput(1, "channels", .array([.number(2), .number(3)])).text, ["edit audiooutput 1 channels [2, 3]"])
    }

    // MARK: - Menus where the mockup draws menus (Spec 10 §11; Adam's try of 2026-11-29)

    /// Media — the fallback font from the engine's fonts by PostScript name (Spec 6 §4), its family then its style.
    @MainActor
    func test_theFallbackFontIsChosenFromTheEnginesFonts() {
        let faces = [FontFace(name: "HelveticaNeue-Bold", family: "Helvetica Neue", bundled: false),
                     FontFace(name: "DMSans-Regular", family: "DM Sans", bundled: true),
                     FontFace(name: "HelveticaNeue", family: "Helvetica Neue", bundled: false)]
        XCTAssertEqual(SettingsEdits.fontChoices(faces, current: "HelveticaNeue").map(\.name), ["DMSans-Regular", "HelveticaNeue", "HelveticaNeue-Bold"])
        XCTAssertEqual(SettingsEdits.fontChoices(faces, current: "Gone-Font").first?.name, "Gone-Font", "a font that isn't here shows as written")
        XCTAssertEqual(SettingsEdits.fontWords(faces[0]), "Helvetica Neue Bold")
        XCTAssertEqual(SettingsEdits.fontWords(faces[2]), "Helvetica Neue")
        XCTAssertEqual(SettingsEdits.fontWords(FontFace(name: "Gone-Font", family: "Gone-Font", bundled: false)), "Gone-Font")
    }

    /// Variables — the time zone from the ones this Mac knows, which is what the engine checks it against.
    func test_theTimeZoneIsChosenFromTheZonesThisMacKnows() {
        let zones = SettingsEdits.timeZoneChoices(current: "America/New_York")
        XCTAssertTrue(zones.contains("America/New_York"))
        XCTAssertEqual(zones, zones.sorted())
        XCTAssertEqual(SettingsEdits.timeZoneChoices(current: "Mars/Olympus").first, "Mars/Olympus", "kept as written")
    }

    /// Network — "OSC out targets", a row each, typed as host and port; a row that isn't one sends nothing.
    func test_oscTargetsAreRowsOfHostAndPort() {
        XCTAssertEqual(SettingsEdits.oscTargets(["10.20.0.15:9000", "lights.local:53000"]).map { SettingsEdits.machine("network.oscOutTargets", $0).text },
                       ["edit machine network.oscOutTargets [{ \"host\": \"10.20.0.15\", \"port\": 9000 }, { \"host\": \"lights.local\", \"port\": 53000 }]"])
        XCTAssertNil(SettingsEdits.oscTargets(["10.20.0.15"]), "no port")
        XCTAssertNil(SettingsEdits.oscTargets(["10.20.0.15:port"]))
        XCTAssertEqual(SettingsEdits.oscTargets([]), .array([]), "the last one removed")
    }

    // MARK: - Labeled slots (Spec 1 §3, Spec 5 §3, Spec 10 §11 as corrected 2026-11-29)

    /// Variables — "a row per slot with its number and its label, + to add one at the end and Remove on the last".
    func test_aSlotsLabelAndTheSlotsAtTheEndAreEdits() {
        XCTAssertEqual(text(SettingsEdits.slotLabel(.timers, 0, "Walk-in")), ["edit machine timers.0.label \"Walk-in\""])
        XCTAssertEqual(text(SettingsEdits.removeLastSlot(.popups, count: 4)), ["edit machine remove popups 3"])
        let add = text(SettingsEdits.addSlot(.timers, count: 4)).first ?? ""
        XCTAssertTrue(add.hasPrefix("edit machine insert timers 4 "), add)
        XCTAssertTrue(add.contains("\"label\": \"\""), add)
    }

    /// "the label only names it in the app": beside its number wherever a slot shows, and the number alone without one.
    @MainActor
    func test_aSlotIsNamedByItsNumberAndItsLabel() {
        var settings = MachineSettings()
        settings.timerSlots[0].label = "Walk-in"
        settings.popupSlots[1].label = "Lobby"
        XCTAssertEqual(SlotWording.timer(1, settings: settings), "Timer 1 · Walk-in")
        XCTAssertEqual(SlotWording.timer(2, settings: settings), "Timer 2")
        XCTAssertEqual(SlotWording.popup(2, settings: settings), "Popup 2 · Lobby")
        XCTAssertEqual(SlotWording.popup(9, settings: settings), "Popup 9", "a slot past the list reads by its number")
        // Spec 10 §8 as corrected — "'Popup 1' while a slot is set, with its label when it has one".
        XCTAssertEqual(ShowWording.tag(.popup(2), settings: settings), "Popup 2 · Lobby")
        XCTAssertEqual(ShowWording.tag(.popup(1), settings: settings), "Popup 1")
        // The command browser's picks (Spec 11 §4).
        var catalog = Catalog()
        catalog.settings = settings
        XCTAssertEqual(CommandCatalog.choices(.timer, catalog: catalog, media: []).map(\.title).prefix(2), ["1 Walk-in", "2"])
    }

    /// A new audio output on a device with one channel takes that channel; on any other, its first two.
    func test_anAddedAudioOutputTakesChannelsItsDeviceHas() throws {
        for (count, expected) in [(1, [0]), (2, [0, 1]), (16, [0, 1])] {
            let sending = SettingsEdits.addAudioOutput(device: "BlackHole2ch_UID", label: "BlackHole 2ch", channels: count)
            guard case .edit(let edit)? = sending.commands.first, case .create(let body?, _, _) = edit.action else { return XCTFail("a create") }
            XCTAssertEqual(body["channels"], .array(expected.map { .number(Double($0)) }))
            XCTAssertEqual(body["device"], .string("BlackHole2ch_UID"))
        }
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
