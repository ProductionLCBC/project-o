import Foundation
import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 10 §11 and Spec 5 §6 as corrected 2026-11-28 — the facts of this Mac
/// an edit of the outputs, the audio outputs or the machine settings is
/// checked against (`MachineChecks`, Area 17). The running engine fills them
/// (Area 18, on Adam's answer to its plan), so it refuses what OCore's tests
/// refuse: a media root where media may not live (Spec 8 §2), a DeckLink mode
/// the port doesn't play, an audio output's channels past its device, a
/// fallback font the engine doesn't resolve (Spec 6 §4) and a time zone this
/// Mac doesn't know. A refused edit changes nothing.
final class MachineChecksEngineTests: XCTestCase {
    var engine: HeadlessEngine!
    var control: ControlLoop { engine.control }

    /// The pacing machine's output 3 is SDI, on `decklink:0` at 1080i30.
    private let port = DetectedPort(device: "decklink:0", name: "DeckLink SDI 4K", modes: [
        VideoFormat(width: 1920, height: 1080, rate: FrameRate(num: 30), interlaced: true),
    ])

    override func setUpWithError() throws {
        var machine = try EngineFixtures.pacingMachine()
        machine.settings.libraryMode = .writable
        engine = try HeadlessEngine(library: EngineFixtures.library(), machine: machine, media: EngineFixtures.media)
        engine.tick()
    }

    override func tearDown() {
        engine = nil
    }

    /// The edit's refusal, from the parser or from the engine at the next build; nil when it applied.
    private func refusal(_ text: String) -> Rejection? {
        if let rejection = engine.send(text, source: .ui) { return rejection }
        let before = engine.rejections.count
        engine.tick()
        return engine.rejections.count > before ? engine.rejections.last : nil
    }

    /// Spec 8 §2 — "setting `mediaRoot` anywhere else is refused with `badValue`": off the startup volume, or in
    /// Desktop, Documents or Downloads.
    func test_aMediaRootWhereMediaMayNotLiveIsRefused() {
        let places = MediaPlaces(home: "/Users/av", isOnStartupVolume: { !$0.hasPrefix("/Volumes/") })
        control.mediaFoldersChanged(MediaFolders(mediaRoot: EngineFixtures.mediaRoot, machineMedia: EngineFixtures.machineMediaRoot,
                                                 places: places))
        engine.tick()
        let before = control.machine.settings.mediaRoot
        for root in ["/Users/av/Downloads/media", "/Users/av/Desktop/Show", "/Users/av/Documents/Media", "/Volumes/Media/Show"] {
            XCTAssertEqual(refusal("edit machine mediaRoot \"\(root)\"")?.reason, .badValue, root)
        }
        XCTAssertEqual(control.machine.settings.mediaRoot, before, "a refused edit changes nothing")
        XCTAssertNil(refusal("edit machine mediaRoot \"/Users/av/Project O/library/media\""))
        XCTAssertEqual(control.machine.settings.mediaRoot, "/Users/av/Project O/library/media")
    }

    /// Spec 5 §6 as corrected 2026-11-28 — "a DeckLink mode the port doesn't play while the port is present"; with
    /// the port away, the rate rule alone.
    func test_aDeckLinkModeThePortDoesntPlayIsRefused() {
        control.devicesRead(DetectedDevices(ports: [port]))
        XCTAssertEqual(refusal("edit output 3 format.width 3840")?.reason, .badValue)
        XCTAssertEqual(control.machine.output(3)?.format.width, 1920, "a refused edit changes nothing")
        control.devicesRead(DetectedDevices())
        XCTAssertNil(refusal("edit output 3 format.width 3840"))
    }

    /// Spec 5 §6 (Area 17 reading) — while its device is there, an audio output's channels are within the device's
    /// count.
    func test_anAudioOutputsChannelsPastItsDeviceAreRefused() {
        control.devicesRead(DetectedDevices(audio: [DetectedAudioDevice(uid: "BuiltInSpeakerDevice", name: "Mac Speakers", channels: 2,
                                                                        isDefault: true)]))
        XCTAssertEqual(refusal("edit audiooutput 1 channels [0, 2]")?.reason, .badValue)
        XCTAssertEqual(control.machine.audioOutput(1)?.channels, [0, 1])
        XCTAssertNil(refusal("edit audiooutput 1 channels [1, 0]"))
    }

    /// Spec 6 §4 — the fallback font is one the engine resolves (the `fonts` query, Spec 10 §3).
    func test_aFallbackFontTheEngineDoesntResolveIsRefused() {
        control.fontsRead(["Helvetica", "DMSans-Regular"])
        let before = control.machine.settings.fallbackFont
        XCTAssertEqual(refusal("edit machine fallbackFont \"NoSuchFont-Regular\"")?.reason, .badValue)
        XCTAssertEqual(control.machine.settings.fallbackFont, before)
        XCTAssertNil(refusal("edit machine fallbackFont \"Helvetica\""))
    }

    /// Spec 1 §3 — `timeZone` names a zone this Mac knows.
    func test_aTimeZoneThisMacDoesntKnowIsRefused() {
        let before = control.machine.settings.timeZone
        XCTAssertEqual(refusal("edit machine timeZone \"Mars/Olympus_Mons\"")?.reason, .badValue)
        XCTAssertEqual(control.machine.settings.timeZone, before)
        XCTAssertNil(refusal("edit machine timeZone \"Europe/London\""))
    }

    /// Spec 10 §3, the `devices` topic — the list the process reads for the topic is the one the checks take.
    func test_theListedDevicesReachTheChecks() {
        engine.engine.deviceLister = FakeDevices(DetectedDevices(ports: [port]))
        engine.engine.devicesChanged()
        engine.engine.api.workers.sync {}
        XCTAssertEqual(refusal("edit output 3 format.width 3840")?.reason, .badValue)
    }

    /// Spec 10 §3, the `fonts` query — the fonts the engine lists are the ones the check takes.
    func test_theListedFontsReachTheCheck() throws {
        engine.engine.fontsChanged()
        engine.engine.api.workers.sync {}
        let listed = ApiQueries.fontNames()
        let one = try XCTUnwrap(listed.first(where: { $0 != control.machine.settings.fallbackFont }), "this Mac lists fonts")
        XCTAssertEqual(refusal("edit machine fallbackFont \"NoSuchFont-Regular\"")?.reason, .badValue)
        XCTAssertNil(refusal("edit machine fallbackFont \"\(one)\""))
    }
}
