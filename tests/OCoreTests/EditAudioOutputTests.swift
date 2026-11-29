import XCTest
@testable import OCore

/// Spec 10 §11 — the Audio outputs page: "add, remove and renumber, and each
/// one's label, kind (a device or an SDI output's embedded audio), device,
/// channels, delay (0 to 1000 ms) and fallback device", through Spec 5's edit
/// path; Spec 1 §3's ranges.
final class EditAudioOutputTests: XCTestCase {
    typealias F = FixtureLibrary

    private let speakers = DetectedAudioDevice(uid: "BuiltInSpeakerDevice", name: "Mac Speakers", channels: 2, isDefault: true)

    func test_eachFieldRoundTrips() {
        assertRoundTrip(["edit audiooutput 1 label \"House\""])
        assertRoundTrip(["edit audiooutput 1 delayMs 40"])
        assertRoundTrip(["edit audiooutput 1 channels [1, 0]"])
        assertRoundTrip(["edit audiooutput 1 device \"BlackHole2ch_UID\""])
        assertRoundTrip(["edit audiooutput 2 fallbackDevice null"])
        assertRoundTrip(["edit audiooutput 1 fallbackDevice \"BlackHole2ch_UID\""])
        assertRoundTrip(["edit audiooutput 1 insert channels 2 5"])
    }

    func test_addRemoveRenumberAndSwapRoundTrip() {
        assertRoundTrip(["edit audiooutput create {\"device\": \"BlackHole2ch_UID\", \"label\": \"Stream\"}"])
        assertRoundTrip(["edit audiooutput 2 delete"])
        assertRoundTrip(["edit audiooutput 1 renumber 4"])
        assertRoundTrip(["edit audiooutput 1 swap 2"])
    }

    func test_aNewAudioOutputTakesItsDefaults() throws {
        var edits = Edits()
        let outcome = try XCTUnwrap(edits.apply("edit audiooutput create {\"device\": \"BlackHole2ch_UID\"}").first)
        let made = try XCTUnwrap(edits.machine.audioOutput(3))
        XCTAssertEqual(made.kind, .device)
        XCTAssertEqual(made.channels, [0, 1])
        XCTAssertEqual(made.delayMs, 0)
        XCTAssertNil(made.fallbackDevice)
        XCTAssertEqual(outcome.inverse, EditCommand(.numbered(.audioOutput, 3), .delete))
    }

    /// Spec 1 §3 — "channel 3 sounds on audio output 1"; a channel's routing names audio outputs by number, so a
    /// renumber rewrites it in the root it lives in. Channels are portable: they are left alone, and warned of.
    func test_aRenumberWarnsOfThePortableChannels() throws {
        var edits = Edits()
        let outcome = try XCTUnwrap(edits.apply("edit audiooutput 1 renumber 4").first)
        XCTAssertEqual(edits.library.channel(1)?.audioOutputs, [1], "the library is left alone")
        XCTAssertFalse(outcome.warnings.isEmpty, "the channels that still name audio output 1")
    }

    /// Spec 5 §6 — one row per code an audio output edit can be refused with.
    func test_whatIsRefused() {
        var edits = Edits()
        edits.context.checks = MachineChecks(devices: DetectedDevices(audio: [speakers]))
        let rows: [(String, RejectionReason)] = [
            // Spec 1 §3 — "delayMs 0–1000"; channels are device channel indices.
            ("edit audiooutput 1 delayMs 1001", .badValue),
            ("edit audiooutput 1 delayMs -1", .badValue),
            ("edit audiooutput 1 channels [-1, 0]", .badValue),
            ("edit audiooutput 1 kind speakers", .badValue),
            // A device fits its kind.
            ("edit audiooutput 1 device 2", .badValue),
            ("edit audiooutput 2 device \"BuiltInSpeakerDevice\"", .badValue),
            ("edit audiooutput 1 kind sdiEmbedded", .badValue),
            // While its device is there, the channels are within the device's count.
            ("edit audiooutput 1 channels [0, 2]", .badValue),
            ("edit audiooutput 1 channels [0, 0]", .duplicate),
            ("edit audiooutput 1 renumber 2", .duplicate),
            // An SDI output's embedded audio names an SDI output this machine has.
            ("edit audiooutput 2 device 1", .unknownReference),
            ("edit audiooutput 2 device 7", .unknownReference),
            ("edit audiooutput 9 label \"x\"", .unknownObject),
            ("edit audiooutput 1 uuid \"a0d00000-0000-4000-8000-000000000009\"", .readOnlyField),
            ("edit audiooutput 1 volume 3", .unknownPath),
        ]
        for (text, code) in rows {
            XCTAssertEqual(edits.refuse(text)?.reason, code, text)
        }
        // With the device away, its channels aren't counted.
        edits.context.checks = MachineChecks(devices: DetectedDevices())
        edits.apply("edit audiooutput 1 channels [0, 7]")
    }
}
