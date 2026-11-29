import XCTest
@testable import OCore

/// Spec 10 §11 — the machine settings the pages edit, each "an edit of ...
/// the machine settings (C1), sent when the control commits": `edit machine
/// PATH VALUE` (Spec 5 §3), with Spec 10 §11's "What v1 doesn't edit" and the
/// checks the engine fills in (`MachineChecks`).
final class EditMachineTests: XCTestCase {
    typealias F = FixtureLibrary

    /// Spec 8 §2's places on a Mac whose startup volume holds everything outside /Volumes.
    private let places = MediaPlaces(home: "/Users/av", isOnStartupVolume: { _ in true })

    private func checked() -> Edits {
        var edits = Edits()
        edits.context.checks = MachineChecks(places: places, machineRoot: "/Users/av/Project O/machine",
                                             fonts: ["HelveticaNeue", "DMSans-Regular"],
                                             timeZones: ["America/New_York", "America/Chicago", "Europe/London"])
        return edits
    }

    func test_eachPageSettingRoundTrips() {
        // Media.
        assertRoundTrip(["edit machine mediaRoot \"../../Media\""])
        assertRoundTrip(["edit machine defaultImportFolder \"incoming\""])
        assertRoundTrip(["edit machine fallbackFont \"DMSans-Regular\""])
        assertRoundTrip(["edit machine dropChannels.audio 3"])
        assertRoundTrip(["edit machine dropChannels {\"audio\": null, \"image\": 2, \"video\": 1}"])
        assertRoundTrip(["edit machine unset dropChannels"])
        // Startup and backup.
        assertRoundTrip(["edit machine startupMacro null"])
        assertRoundTrip(["edit machine shutdownMacro 2"])
        assertRoundTrip(["edit machine restoreLastState true"])
        // Roles and lock: the library mode.
        assertRoundTrip(["edit machine libraryMode writable"], writable: false)
        // Variables.
        assertRoundTrip(["edit machine timeFormat \"HH:mm\""])
        assertRoundTrip(["edit machine timeZone \"America/Chicago\""])
        assertRoundTrip(["edit machine timers 8"])
        assertRoundTrip(["edit machine popups 1"])
        // Spec 5 §3 as corrected 2026-11-29 — a slot's label, and a slot added or removed at the end.
        assertRoundTrip(["edit machine timers.0.label \"Walk-in\""])
        assertRoundTrip(["edit machine popups.1.label \"Captions\""])
        assertRoundTrip(["edit machine insert timers 4 {\"label\": \"Offering\"}"])
        assertRoundTrip(["edit machine remove timers 3"])
        assertRoundTrip(["edit machine timers.0.label \"Walk-in\"", "edit machine timers 2", "edit machine timers 6"])
        // Tracking.
        assertRoundTrip(["edit machine tracking.grade false"])
        assertRoundTrip(["edit machine tracking.gain false"])
        // Thumbnails and engine.
        assertRoundTrip(["edit machine thumbnailStack 2"])
        assertRoundTrip(["edit machine decoderCapDefault 3"])
        // Network.
        assertRoundTrip(["edit machine campusName \"Lititz\""])
        assertRoundTrip(["edit machine network.oscInPort 8001"])
        assertRoundTrip(["edit machine network.apiPort 8230"])
        assertRoundTrip(["edit machine network.oscOutTargets [{\"host\": \"10.20.0.16\", \"port\": 9001}]"])
        assertRoundTrip(["edit machine insert network.oscOutTargets 1 {\"host\": \"10.20.0.17\", \"port\": 9002}"])
        // Command bar.
        assertRoundTrip(["edit machine commandBar true"])
    }

    func test_anEditNamesWhatChanged() throws {
        var edits = checked()
        let outcome = try XCTUnwrap(edits.apply("edit machine network.oscInPort 8001").first)
        XCTAssertEqual(outcome.changes, [LibraryChange(object: "machine", address: [:], paths: ["network.oscInPort"])])
        XCTAssertEqual(outcome.inverse, EditCommand(.machine, .set(path: "network.oscInPort", value: .number(8000))))
        XCTAssertEqual(edits.machine.settings.network.oscInPort, 8001)
        XCTAssertEqual(edits.apply("edit machine network.oscInPort 8001").first?.isNoop, true)
    }

    /// Spec 5 §6 — one row per code a machine edit can be refused with.
    func test_whatIsRefused() {
        var edits = checked()
        let rows: [(String, RejectionReason)] = [
            // Spec 10 §11 as corrected 2026-11-28, "What v1 doesn't edit".
            ("edit machine defaultRole operator", .notInV1),
            ("edit machine tracking.chase false", .notInV1),
            ("edit machine tracking {\"audioTransition\": true, \"chase\": false, \"gain\": true, \"grade\": true, \"transition\": true}", .notInV1),
            ("edit machine snapshots.cadence \"hourly\"", .notInV1),
            // Spec 10 §12 — a context nobody filled can't say a passcode exists.
            ("edit machine operatorLock.enabled true", .keychain),
            // Spec 10 §11 as corrected 2026-11-29 — "`operatorLock` as a whole is `readOnlyField`".
            ("edit machine operatorLock {\"enabled\": true}", .readOnlyField),
            ("edit machine uuid \"7a7a0000-0000-4000-8000-000000000009\"", .readOnlyField),
            ("edit machine network.apiToken \"secret\"", .readOnlyField),
            ("edit machine network {\"apiPort\": 8220, \"apiToken\": \"plain\", \"oscInPort\": 8000, \"oscOutTargets\": []}", .readOnlyField),
            // Spec 1 §3 and Spec 10 §11 — ranges and sets.
            ("edit machine timers 0", .badValue),
            ("edit machine popups 17", .badValue),
            // Spec 5 §3 as corrected 2026-11-29 — "1 to 16 slots of each, else `badValue`"; a label is a string.
            ("edit machine timers []", .badValue),
            ("edit machine timers.0.label 5", .badValue),
            ("edit machine timers [{\"label\": \"a\"}, {\"label\": \"b\"}, {\"label\": \"c\"}, {\"label\": \"d\"}, {\"label\": \"e\"}, {\"label\": \"f\"}, {\"label\": \"g\"}, {\"label\": \"h\"}, {\"label\": \"i\"}, {\"label\": \"j\"}, {\"label\": \"k\"}, {\"label\": \"l\"}, {\"label\": \"m\"}, {\"label\": \"n\"}, {\"label\": \"o\"}, {\"label\": \"p\"}, {\"label\": \"q\"}]", .badValue),
            ("edit machine timeFormat \"hh:mm\"", .badValue),
            ("edit machine decoderCapDefault 4", .badValue),
            ("edit machine network.oscInPort 70000", .badValue),
            ("edit machine network.oscOutTargets [{\"host\": \"10.0.0.1\", \"port\": 0}]", .badValue),
            ("edit machine restoreLastState \"yes\"", .badValue),
            // Spec 8 §2 — "setting `mediaRoot` anywhere else is refused with `badValue`".
            ("edit machine mediaRoot \"../../Documents/Media\"", .badValue),
            ("edit machine mediaRoot \"/Volumes/Media\"", .badValue),
            ("edit machine mediaRoot \"\"", .badValue),
            // What this Mac has.
            ("edit machine fallbackFont \"Comic Sans\"", .badValue),
            ("edit machine timeZone \"Mars/Olympus\"", .badValue),
            // References.
            ("edit machine thumbnailStack 9", .unknownReference),
            ("edit machine startupMacro 40", .unknownReference),
            ("edit machine dropChannels.video 9", .unknownReference),
            ("edit machine screensaver true", .unknownPath),
            ("edit machine unset campusName", .badValue),
            ("edit machine delete", .badValue),
        ]
        for (text, code) in rows {
            XCTAssertEqual(edits.refuse(text)?.reason, code, text)
        }
    }

    /// Spec 1 §3 and Spec 5 §3 as corrected 2026-11-29 — labeled slots: a label names a slot in the app, a count
    /// keeps the slots there are with their labels, and the last slot can't go.
    func test_slotsAreLabeledAndACountKeepsTheirLabels() throws {
        var edits = checked()
        _ = edits.apply("edit machine timers.0.label \"Walk-in\"")
        _ = edits.apply("edit machine timers.2.label \"Offering\"")
        XCTAssertEqual(edits.machine.settings.timerSlots.map(\.label), ["Walk-in", "", "Offering", ""])
        XCTAssertEqual(edits.machine.settings.timers, 4, "the count is the slots")
        _ = edits.apply("edit machine timers 3")
        XCTAssertEqual(edits.machine.settings.timerSlots.map(\.label), ["Walk-in", "", "Offering"], "the first three kept")
        _ = edits.apply("edit machine timers 5")
        XCTAssertEqual(edits.machine.settings.timerSlots.map(\.label), ["Walk-in", "", "Offering", "", ""], "empty ones added")
        _ = edits.apply("edit machine insert popups 4 {\"label\": \"Lyrics\"}")
        XCTAssertEqual(edits.machine.settings.popups, 5)
        XCTAssertEqual(edits.machine.settings.popupSlots.last?.label, "Lyrics")
        _ = edits.apply("edit machine popups 1")
        XCTAssertEqual(edits.refuse("edit machine remove popups 0")?.reason, .badValue, "one slot at least")
    }

    /// Spec 1 §3 as corrected 2026-11-29 — "an older file's count reads as that many slots with empty labels"; slots
    /// with no labels are written as the count, so an older machine root round-trips unchanged, and labeled ones as
    /// the slots, each `{label}`, other keys kept.
    func test_slotsReadAndWriteAsACountOrALabeledList() throws {
        let uuid = JSONValue.string("7a7a0000-0000-4000-8000-000000000001")
        let count = try JSONCoding.decode(MachineSettings.self, from: .object(["uuid": uuid, "timers": .number(3)]))
        XCTAssertEqual(count.timerSlots, [VariableSlot(), VariableSlot(), VariableSlot()])
        XCTAssertEqual(try JSONCoding.encode(count)["timers"], .number(3))
        let list: JSONValue = .array([.object(["label": .string("Walk-in"), "colour": .string("red")]), .object(["label": .string("")])])
        let labeled = try JSONCoding.decode(MachineSettings.self, from: .object(["uuid": uuid, "timers": list]))
        XCTAssertEqual(labeled.timers, 2)
        XCTAssertEqual(labeled.timerSlots.first?.label, "Walk-in")
        XCTAssertEqual(try JSONCoding.encode(labeled)["timers"], list, "the slots as written, an unknown key kept")
        XCTAssertEqual(try JSONCoding.encode(MachineSettings())["popups"], .number(4), "first run writes the count")
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "The media root is sent as the path from the machine root, as first
    /// run writes it": it is checked where it lands.
    func test_theMediaRootIsCheckedFromTheMachineRoot() {
        XCTAssertEqual(Editor.resolve("../library/media", from: "/Users/av/Project O/machine"), "/Users/av/Project O/library/media")
        XCTAssertEqual(Editor.resolve("/Users/av/Media/./x/..", from: nil), "/Users/av/Media")
        var edits = checked()
        edits.apply("edit machine mediaRoot \"../Shared Media\"")
        XCTAssertEqual(edits.machine.settings.mediaRoot, "../Shared Media")
        XCTAssertEqual(edits.refuse("edit machine mediaRoot \"../../Desktop\"")?.reason, .badValue)
    }

    /// Spec 1 §3 as corrected 2026-11-28 — `decoderCapDefault` is "the decoder cap a new channel takes".
    func test_aNewChannelTakesTheDecoderCapDefault() {
        var edits = Edits()
        edits.apply("edit machine decoderCapDefault 3")
        edits.apply("edit channel create")
        XCTAssertEqual(edits.library.channel(4)?.decoderCap, 3)
    }

    // MARK: - The operator lock (Spec 10 §12, Area 18)

    /// Spec 10 §12 — "Locking is an edit, `edit machine operatorLock.enabled true`, from any source (choice U-6),
    /// refused with `noPasscode` until a passcode is set and with `keychain` while the passcode can't be read, so a
    /// station never locks without a way to unlock it."
    func test_lockingNeedsAPasscodeTheEngineHasRead() throws {
        var edits = Edits()
        XCTAssertEqual(edits.refuse("edit machine operatorLock.enabled true")?.reason, .keychain, "a context nobody filled never locks")
        edits.context.passcode = .unknown("the system's prompt was refused")
        let unread = try XCTUnwrap(edits.refuse("edit machine operatorLock.enabled true"))
        XCTAssertEqual(unread.reason, .keychain)
        XCTAssertTrue(unread.message.contains("the system's prompt was refused"), unread.message)
        edits.context.passcode = .notSet
        XCTAssertEqual(edits.refuse("edit machine operatorLock.enabled true")?.reason, .noPasscode)
        edits.context.passcode = .set
        let outcome = try XCTUnwrap(edits.apply("edit machine operatorLock.enabled true").first)
        XCTAssertTrue(edits.machine.settings.operatorLock.enabled)
        XCTAssertEqual(outcome.changes, [LibraryChange(object: "machine", address: [:], paths: ["operatorLock.enabled"])])
        XCTAssertEqual(outcome.inverse, EditCommand(.machine, .set(path: "operatorLock.enabled", value: .bool(false))))
        // Spec 5 §7 — the lock check comes first: locked, no edit gets through, the one that would turn it off
        // included; turning it off is the `unlock` request, not an edit.
        XCTAssertEqual(edits.refuse("edit machine operatorLock.enabled false")?.reason, .operatorLock)
        XCTAssertEqual(edits.refuse("edit machine operatorLock.enabled true")?.reason, .operatorLock)
    }

    /// Spec 10 §11 as corrected 2026-11-29 — "`operatorLock` as a whole is `readOnlyField`: only
    /// `operatorLock.enabled` is edited, to lock the station (§12)". Unlocked, setting it false changes nothing.
    func test_onlyTheLockFlagIsEditedAndOnlyToLock() {
        var edits = Edits()
        edits.context.passcode = .set
        for text in ["edit machine operatorLock {\"enabled\": true}", "edit machine operatorLock {\"enabled\": false}",
                     "edit machine unset operatorLock", "edit machine unset operatorLock.enabled"] {
            XCTAssertEqual(edits.refuse(text)?.reason, .readOnlyField, text)
        }
        XCTAssertEqual(edits.apply("edit machine operatorLock.enabled false").first?.isNoop, true)
        XCTAssertFalse(edits.machine.settings.operatorLock.enabled)
    }

    /// Spec 5 §6, check 8 — an edit a cue, macro or key holds "is validated when its holder is saved": a macro that
    /// locks the station can be saved before a passcode exists, and the passcode is checked when it runs (Area 18
    /// reading, taken by Adam with the plan).
    func test_aHeldLockEditIsSavedBeforeAPasscodeExists() {
        var edits = Edits()
        edits.context.passcode = .notSet
        let lock = "{\"cmd\": \"edit.set\", \"object\": \"machine\", \"path\": \"operatorLock.enabled\", \"value\": true}"
        edits.apply("edit macro 30 create {\"commands\": [\(lock)], \"label\": \"Lock the station\"}")
        XCTAssertNotNil(edits.machine.macro(30) ?? edits.library.macro(30))
        XCTAssertFalse(edits.machine.settings.operatorLock.enabled, "saving the macro locks nothing")
    }

    /// Spec 5 §7 — "Machine-level edits pass" on a `readOnlyMasters` machine; under the lock every edit is refused.
    func test_machineEditsPassReadOnlyMastersButNotTheLock() {
        var edits = Edits(writable: false)
        edits.apply("edit machine commandBar true")
        edits.apply("edit output 1 label \"Wall\"")
        edits.apply("edit audiooutput 1 delayMs 20")
        edits.apply("edit keys keyboard \"left\" remove")
        edits.machine.settings.operatorLock.enabled = true
        for text in ["edit machine commandBar false", "edit output 1 label \"Main\"", "edit audiooutput 1 delayMs 0",
                     "edit keys insert bindings 0 {\"command\": {\"cmd\": \"playlist.previous\"}, \"device\": \"keyboard\", \"key\": \"left\"}"] {
            XCTAssertEqual(edits.refuse(text)?.reason, .operatorLock, text)
        }
    }
}
