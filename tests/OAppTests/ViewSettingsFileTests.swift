import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 10 §4, "View settings" (S8), and §18's line: "`view.json`
/// round-trips every view setting; an unreadable file gives defaults; Reset
/// Layout restores them; ... the app writes nothing else in the roots but
/// the console log it opens."
@MainActor
final class ViewSettingsFileTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUp() async throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("o-view-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("machine"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var machine: URL { folder.appendingPathComponent("machine") }

    /// Every setting away from its default.
    private func changed() -> ViewSettings {
        var settings = ViewSettings()
        settings.leftColumnWidth = 300
        settings.rightColumnWidth = 420
        settings.leftSplit = 0.35
        settings.panel = .expanded
        settings.tabbedPanelCollapsed = true
        settings.tabsHeight = 240
        settings.previewStack = 2
        settings.multiviewer = true
        settings.showsThumbnails = false
        settings.showsChips = false
        settings.showsTriggers = false
        settings.showsNotes = true
        // Spec 10 §6 as corrected 2026-12-06 (Area 24) — the cells' size and Changes Only.
        settings.cueWidth = 320
        settings.changesOnly = true
        // Spec 10 §6 as corrected at Area 25's approval (G-86) — Section Names.
        settings.showsSectionNames = false
        settings.poolFolder = "backgrounds"
        settings.poolSort = .dateAdded
        settings.poolKind = .video
        settings.poolTileSize = .large
        settings.stripStack = 1
        settings.showsArchivedPlaylists = true
        settings.openFolders = ["Christmas", "Hymns"]
        settings.recentMedia = ["sha256:aa", "sha256:bb"]
        settings.windowFrame = [120, 80, 1500, 950]
        settings.lastBrowsedPlaylist = Recorded.sundayNight
        settings.lastBrowsedList = Recorded.list42
        settings.dismissedRestoreRun = "51e2"
        settings.keptOutputs = ["0d7d0000-0000-4000-8000-000000000002"]
        // Spec 10 §4 and §7 as corrected 2026-12-07 (Area 26) — the Transport tab's seek step.
        settings.seekStepMs = 30_000
        // Spec 10 §4 and §9 as corrected 2026-12-08 (Area 28) — the command log's height, state and source filter.
        settings.commandLogHeight = 300
        settings.commandLogOpen = false
        settings.commandLogFilter = CommandLogFilter(hidden: ["osc", "api"], notes: true)
        // Spec 11 §2 — edit mode's place.
        settings.editPage = .presets
        settings.editPlaylist = Recorded.sunday
        settings.editItem = "ae3aafe3-0000-4000-8000-000000000000"
        settings.editList = Recorded.list7
        settings.editCue = Recorded.cues42[1]
        settings.editChannel = 3
        settings.editTextChannel = 1
        settings.textSheet = true
        settings.browserTab = .media
        settings.mediaView = .list
        settings.gridZoom = 88
        settings.foldedRows = [2: true]
        settings.hiddenRows = [2, 3]
        settings.laneRows = [1, 3]
        // Spec 11 §4 as corrected 2026-12-06 — the toggles' menus (G-62) and a list's own view (G-64).
        settings.laneAttributes = [1: [.transition]]
        settings.listViews = [Recorded.list42: GridRowsView(foldedRows: [3: false], hiddenRows: [1], laneRows: [2], laneAttributes: [2: [.grade, .gain]])]
        settings.independentLists = [Recorded.list42]
        settings.editStack = 2
        settings.editOutput = 1
        settings.editSheetChannel = 3
        settings.editPreset = 3
        settings.editLayout = 2
        settings.boxAnchor = .center
        settings.editObjectKind = .macro
        settings.editObject = 4
        settings.editBrowserWidth = 300
        settings.editMonitorsWidth = 420
        settings.editInspectorHeight = 320
        return settings
    }

    func test_theFileRoundTripsEveryViewSetting() throws {
        let settings = changed()
        let data = try ViewSettingsFile.data(settings)
        XCTAssertEqual(ViewSettingsFile.settings(from: data), settings)
        // Every stored setting is in the file: one added to the struct and forgotten here or in the reading fails this.
        let written = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let stored = Mirror(reflecting: settings).children.compactMap(\.label)
        XCTAssertEqual(Set(written.keys), Set(stored))
        // And each is away from its default here, or its round trip would prove nothing.
        let defaults = try XCTUnwrap(try JSONSerialization.jsonObject(with: try ViewSettingsFile.data(ViewSettings())) as? [String: Any])
        for key in written.keys { XCTAssertNotEqual(written[key] as? NSObject, defaults[key] as? NSObject, key) }
        // On disk.
        XCTAssertTrue(ViewSettingsFile.write(settings, machineRoot: machine))
        XCTAssertEqual(ViewSettingsFile.read(machineRoot: machine), settings)
    }

    /// The repository's JSON on disk: sorted keys, two-space indent, LF.
    func test_theFileIsWrittenAsTheRepositoryWritesJSON() throws {
        let text = try XCTUnwrap(String(data: try ViewSettingsFile.data(changed()), encoding: .utf8))
        XCTAssertTrue(text.hasPrefix("{\n  \"boxAnchor\" : 4,\n  \"browserTab\" : \"media\",\n  \"changesOnly\" : true,\n"
                                     + "  \"commandLogFilter\" : {\n    \"hidden\" : [\n      \"api\",\n      \"osc\"\n    ],\n    \"notes\" : true\n  },\n"
                                     + "  \"commandLogHeight\" : 300,\n  \"commandLogOpen\" : false,\n"
                                     + "  \"cueWidth\" : 320,\n  \"dismissedRestoreRun\" : \"51e2\",\n  \"editBrowserWidth\" : 300,\n  \"editChannel\""),
                      String(text.prefix(400)))
        XCTAssertTrue(text.hasSuffix("\n}\n"))
        XCTAssertFalse(text.contains("\r"))
        XCTAssertFalse(text.contains("\\/"), "a folder's path is written plain")
        let keys = text.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("  \"") else { return nil }
            return String(line.dropFirst(3).prefix { $0 != "\"" })
        }
        XCTAssertEqual(keys, keys.sorted())
    }

    /// "unknown keys are ignored, a file that doesn't read means defaults".
    func test_aFileThatDoesNotReadGivesDefaultsAndUnknownKeysAreIgnored() throws {
        XCTAssertEqual(ViewSettingsFile.read(machineRoot: machine), ViewSettings(), "no file")
        try Data("not json at all".utf8).write(to: ViewSettingsFile.url(machineRoot: machine))
        XCTAssertEqual(ViewSettingsFile.read(machineRoot: machine), ViewSettings())
        XCTAssertEqual(ViewSettingsFile.settings(from: Data("[1, 2]".utf8)), ViewSettings())
        // A key from a later build, and one whose value this build can't read: the rest is taken.
        let mixed = #"{ "futureSetting": { "a": 1 }, "multiviewer": true, "panel": "sideways", "leftColumnWidth": "wide", "showsNotes": true }"#
        var expected = ViewSettings()
        expected.multiviewer = true
        expected.showsNotes = true
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(mixed.utf8)), expected)
        // What was read is held to what the window allows.
        let wild = #"{ "leftColumnWidth": 9000, "rightColumnWidth": 1, "leftSplit": 7, "windowFrame": [1, 2, 3], "recentMedia": [\#((1...30).map { "\"m\($0)\"" }.joined(separator: ","))] }"#
        let read = ViewSettingsFile.settings(from: Data(wild.utf8))
        XCTAssertEqual(read.leftColumnWidth, ViewSettings.leftWidth.max)
        XCTAssertEqual(read.rightColumnWidth, ViewSettings.rightWidth.min)
        XCTAssertEqual(read.leftSplit, 0.8)
        XCTAssertNil(read.windowFrame, "a frame is four numbers")
        XCTAssertEqual(read.recentMedia.count, 20)
    }

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — the cells' size "from 180 points to the width at which two cells fill a row, 212 at first ...
    /// `view.json` keeps it", and Changes Only, off at first: a value that doesn't read gives the default, and a width
    /// outside the range is held to it.
    func test_theCellsSizeAndChangesOnlyReadHeldToTheRange() throws {
        XCTAssertEqual(ViewSettings().cueWidth, 212)
        XCTAssertFalse(ViewSettings().changesOnly)
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "cueWidth": 900 }"#.utf8)).cueWidth, 900, "a size a wide screen allows")
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "cueWidth": 90000 }"#.utf8)).cueWidth, CueTileSize.ceiling)
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "cueWidth": 12 }"#.utf8)).cueWidth, 180)
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "cueWidth": 250.6 }"#.utf8)).cueWidth, 251, "whole points")
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "cueWidth": "wide", "changesOnly": "yes" }"#.utf8)), ViewSettings())
        XCTAssertTrue(ViewSettingsFile.settings(from: Data(#"{ "changesOnly": true }"#.utf8)).changesOnly)
        // Compact drops the pictures, so it shows no changes-only one either; the setting itself is kept.
        var compact = ViewSettings()
        compact.changesOnly = true
        XCTAssertTrue(compact.showsChangesOnly)
        compact.showsThumbnails = false
        XCTAssertFalse(compact.showsChangesOnly)
        XCTAssertTrue(compact.changesOnly)
    }

    /// Spec 10 §6 as corrected at Area 25's approval (2026-12-07, G-86) — the show grid's section names show "while
    /// Section Names is on, as it is at first"; `view.json` keeps it, and a value that doesn't read gives the default.
    func test_sectionNamesAreOnAtFirstAndKept() throws {
        XCTAssertTrue(ViewSettings().showsSectionNames)
        XCTAssertFalse(ViewSettingsFile.settings(from: Data(#"{ "showsSectionNames": false }"#.utf8)).showsSectionNames)
        XCTAssertTrue(ViewSettingsFile.settings(from: Data(#"{ "showsSectionNames": "no" }"#.utf8)).showsSectionNames)
        XCTAssertTrue(ViewSettingsFile.settings(from: Data(#"{}"#.utf8)).showsSectionNames, "an older file shows them")
        var off = ViewSettings()
        off.showsSectionNames = false
        XCTAssertEqual(ViewSettingsFile.settings(from: try ViewSettingsFile.data(off)), off)
    }

    /// Spec 10 §7 as corrected 2026-12-07 (G-87, G-88) — "`view.json` keeps the step (§4); a value not in the list
    /// reads as ten seconds", ten at first.
    func test_theSeekStepReadsAsOneOfTheFiveOrTenSeconds() throws {
        XCTAssertEqual(ViewSettings().seekStepMs, 10_000)
        for step in [5_000, 15_000, 30_000, 60_000] {
            XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "seekStepMs": \#(step) }"#.utf8)).seekStepMs, step)
        }
        for odd in ["7000", "0", "-30000", "30000.5", "\"thirty\"", "null"] {
            XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "seekStepMs": \#(odd), "showsNotes": true }"#.utf8)).seekStepMs, 10_000, odd)
        }
    }

    /// Spec 10 §4 and §9 as corrected 2026-12-08 (Area 28) — "the command log open at its first row and five lines,
    /// showing every source but notes"; the divider sets its height "from its first row and two lines" (G-152).
    func test_theCommandLogStartsOpenAtFiveLinesShowingEverySourceButNotes() throws {
        let first = ViewSettings()
        XCTAssertEqual(first.commandLogHeight, 194)
        XCTAssertEqual(CommandLogLayout.height(lines: 5), 194)
        XCTAssertEqual(CommandLogLayout.minimumHeight, 116, "its first row and two lines")
        XCTAssertEqual(CommandLogLayout.collapsedHeight, 52, "its first row: 12, 28 and 12")
        XCTAssertTrue(first.commandLogOpen)
        XCTAssertTrue(first.commandLogFilter.showsEverySource)
        XCTAssertFalse(first.commandLogFilter.notes)
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "commandLogHeight": 40 }"#.utf8)).commandLogHeight, 116, "held to two lines")
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "commandLogHeight": "tall" }"#.utf8)).commandLogHeight, 194)
        let read = ViewSettingsFile.settings(from: Data(#"{ "commandLogFilter": { "hidden": ["osc", "midi"], "notes": "yes" } }"#.utf8))
        XCTAssertEqual(read.commandLogFilter, CommandLogFilter(hidden: ["osc", "midi"], notes: false), "what reads is taken; an item v1 lacks is kept")
        // The file says the same each time: the unchecked items in order.
        var settings = ViewSettings()
        settings.commandLogFilter = CommandLogFilter(hidden: ["osc", "api", "cue", "key"], notes: true)
        let written = try JSONValue.parse(try ViewSettingsFile.data(settings))
        XCTAssertEqual(written.objectValue?["commandLogFilter"],
                       .object(["hidden": .array(["api", "cue", "key", "osc"].map(JSONValue.string)), "notes": .bool(true)]))
    }

    /// Spec 11 §4 as corrected 2026-12-06 — "The toggles are off at first, and `view.json` keeps them by channel number
    /// for every list, as folded and hidden rows are" (G-57); the Tracking switch they replace (G-55) is an unknown key
    /// now, ignored, so an older file opens with every toggle off.
    func test_theAttributesTogglesAreKeptByChannelNumberAndTheOldSwitchIsIgnored() throws {
        XCTAssertEqual(ViewSettings().laneRows, [], "off at first")
        let read = ViewSettingsFile.settings(from: Data(#"{ "laneRows": [3, 1, 3] }"#.utf8))
        XCTAssertEqual(read.laneRows, [1, 3], "in number order, each once")
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "gridTracking": true }"#.utf8)), ViewSettings())
        let written = try XCTUnwrap(String(data: try ViewSettingsFile.data(read), encoding: .utf8))
        XCTAssertFalse(written.contains("gridTracking"))
        // A list's own view reads as the shared one does: each field that reads is taken, in number order.
        let own = ViewSettingsFile.settings(from: Data(#"{ "listViews": { "a": { "laneRows": [3, 1, 3], "foldedRows": { "2": true }, "hiddenRows": "x", "laneAttributes": { "1": ["grade"] } } } }"#.utf8))
        XCTAssertEqual(own.listViews["a"], GridRowsView(foldedRows: [2: true], laneRows: [1, 3], laneAttributes: [1: [.grade]]))
        XCTAssertEqual(ViewSettings().laneAttributes, [:], "all four lanes, unstored")
        XCTAssertEqual(ViewSettings().listViews, [:], "every list on the shared view at first")
        XCTAssertEqual(ViewSettings().independentLists, [])
        XCTAssertEqual(ViewSettingsFile.settings(from: Data(#"{ "independentLists": ["b", "a", "b"] }"#.utf8)).independentLists, ["a", "b"])
    }

    /// "the app writes nothing else in the roots": the write leaves one file, and never makes the machine folder.
    func test_theWriteLeavesOneFileAndNeverMakesTheMachineFolder() throws {
        try Data("{}".utf8).write(to: machine.appendingPathComponent("machine.json"))
        XCTAssertTrue(ViewSettingsFile.write(changed(), machineRoot: machine))
        XCTAssertTrue(ViewSettingsFile.write(ViewSettings(), machineRoot: machine), "written again, over itself")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: machine.path).sorted(), ["machine.json", "view.json"], "no temporary file is left beside it")
        let nowhere = folder.appendingPathComponent("not-made")
        XCTAssertFalse(ViewSettingsFile.write(changed(), machineRoot: nowhere))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nowhere.path))
    }

    /// "The app writes the file a second after the last change".
    func test_theFileIsWrittenASecondAfterTheLastChange() throws {
        let clock = ManualClock()
        var written: [ViewSettings] = []
        var works = true
        let saver = ViewSettingsSaver(clock: clock) { settings in
            if works { written.append(settings) }
            return works
        }
        var settings = ViewSettings()
        settings.leftColumnWidth = 260
        saver.changed(settings)
        clock.advance(by: 0.9)
        XCTAssertEqual(written, [], "not yet")
        // A divider still being dragged puts the write off.
        settings.leftColumnWidth = 280
        saver.changed(settings)
        clock.advance(by: 0.9)
        XCTAssertEqual(written, [])
        clock.advance(by: 0.2)
        XCTAssertEqual(written, [settings], "once, with the last of them")
        XCTAssertFalse(saver.isWaiting)
        clock.advance(by: 10)
        XCTAssertEqual(written.count, 1, "nothing changed: nothing is written again")
        // Before the app quits, what waits is written at once.
        settings.multiviewer = true
        saver.changed(settings)
        saver.flush()
        XCTAssertEqual(written.count, 2)
        clock.advance(by: 2)
        XCTAssertEqual(written.count, 2, "and not a second time")
        // A write that couldn't be made is tried again at the next change.
        works = false
        settings.showsNotes = true
        saver.changed(settings)
        clock.advance(by: 1.1)
        XCTAssertTrue(saver.isWaiting)
        works = true
        saver.flush()
        XCTAssertEqual(written.last, settings)
    }

    // MARK: - The model's settings

    func test_everyChangeOfAViewSettingIsToldAndReadingTheFileIsNot() throws {
        let rig = try Rig()
        var told: [ViewSettings] = []
        rig.model.onSettings = { told.append($0) }
        rig.model.load(settings: changed())
        XCTAssertEqual(told, [], "what the file held isn't a change")
        XCTAssertEqual(rig.model.settings, changed())
        XCTAssertEqual(rig.model.poolFilter.sort, .dateAdded, "the pool's header follows what was read")
        XCTAssertEqual(rig.model.poolFilter.kind, .video)
        XCTAssertEqual(rig.model.poolFilter.folder, "backgrounds")
        rig.model.toggle(folder: "Hymns")
        rig.model.change { $0.multiviewer = false }
        rig.model.resize { $0.leftColumnWidth = 250 }
        rig.model.setPool { $0.sort = .name }
        rig.model.goLive(media: try XCTUnwrap(rig.store.media.first?.id), on: 1)
        rig.model.windowMoved(to: [10, 20, 1440, 900])
        rig.model.browse(.list(Recorded.list42))
        XCTAssertEqual(told.count, 7, "each is told")
        XCTAssertEqual(told.last, rig.model.settings)
        XCTAssertEqual(rig.model.settings.lastBrowsed, .list(Recorded.list42), "the last thing browsed")
        XCTAssertNil(rig.model.settings.lastBrowsedPlaylist)
        // The same value again is no change.
        rig.model.windowMoved(to: [10, 20, 1440, 900])
        rig.model.change { $0.multiviewer = false }
        XCTAssertEqual(told.count, 7)
    }

    /// "View ▸ Reset Layout puts the defaults back; it's a UI action, not a command."
    func test_resetLayoutPutsTheDefaultsBack() throws {
        let rig = try Rig()
        rig.model.load(settings: changed())
        rig.model.resetLayout()
        var expected = ViewSettings()
        // Where the window stands and what the operator last did aren't layout.
        expected.windowFrame = [120, 80, 1500, 950]
        expected.recentMedia = ["sha256:aa", "sha256:bb"]
        expected.lastBrowsedPlaylist = Recorded.sundayNight
        expected.lastBrowsedList = Recorded.list42
        expected.dismissedRestoreRun = "51e2"
        expected.keptOutputs = ["0d7d0000-0000-4000-8000-000000000002"]
        // Spec 10 §4 as corrected 2026-12-07 (G-90) — nor is the seek step.
        expected.seekStepMs = 30_000
        // Spec 10 §4 as corrected 2026-12-08 (Area 28; G-151) — nor the command log's source filter; its height and
        // whether it is open are layout, and come back to 194 points, open.
        expected.commandLogFilter = CommandLogFilter(hidden: ["osc", "api"], notes: true)
        XCTAssertEqual(rig.model.settings, expected)
        XCTAssertEqual(rig.model.settings.commandLogHeight, 194)
        XCTAssertTrue(rig.model.settings.commandLogOpen)
        XCTAssertEqual(rig.model.poolFilter.sort, .name)
        XCTAssertNil(rig.model.poolFilter.folder)
        XCTAssertEqual(rig.sent.count, 0, "nothing is sent")
    }

    /// Area 13 reading — with nothing live, the grid opens on the last thing browsed, when the catalog still has it.
    func test_withNothingLiveTheGridOpensOnTheLastThingBrowsed() throws {
        let rig = try Rig(connected: false)
        var settings = ViewSettings()
        settings.lastBrowsed = .playlist(Recorded.sundayNight)
        rig.model.load(settings: settings)
        rig.store.connected(Hello.test())
        rig.store.apply(catalog: try RecordedAPI.load("catalog"))
        var state = try RecordedAPI.load("state")
        state["events"] = .array((state.items("events") ?? []).filter { $0.objectValue?.text("topic") != "live" })
        rig.store.apply(state: state, now: rig.clock.now)
        XCTAssertEqual(rig.model.browse.shown, .playlist(Recorded.sundayNight))
        XCTAssertFalse(rig.model.isBrowsing, "With nothing live there is no amber.")

        // Something live wins; and a playlist the catalog no longer has is not opened.
        let live = try Rig(connected: false)
        live.model.load(settings: settings)
        try live.connect()
        XCTAssertEqual(live.model.browse.shown, .playlist(Recorded.sunday))
        let gone = try Rig(connected: false)
        settings.lastBrowsed = .playlist("b1a70000-0000-4000-8000-0000000000ff")
        gone.model.load(settings: settings)
        gone.store.connected(Hello.test())
        gone.store.apply(catalog: try RecordedAPI.load("catalog"))
        gone.store.apply(state: state, now: gone.clock.now)
        XCTAssertNil(gone.model.browse.shown)
    }

    /// "the window's frame": taken when the window can be reached there.
    func test_theSavedWindowFrameIsTakenWhenItsTitleBarIsOnAScreen() {
        let laptop = WindowPlacement.Rect(x: 0, y: 0, width: 1440, height: 900)
        let external = WindowPlacement.Rect(x: 1440, y: 0, width: 1920, height: 1080)
        let minimum = (width: 1440.0, height: 900.0)
        XCTAssertEqual(WindowPlacement.restored([1500, 40, 1600, 1000], screens: [laptop, external], minimum: minimum),
                       WindowPlacement.Rect(x: 1500, y: 40, width: 1600, height: 1000))
        XCTAssertNil(WindowPlacement.restored([1500, 40, 1600, 1000], screens: [laptop], minimum: minimum), "the screen it stood on is gone")
        XCTAssertNil(WindowPlacement.restored(nil, screens: [laptop], minimum: minimum))
        XCTAssertNil(WindowPlacement.restored([0, 0, 100], screens: [laptop], minimum: minimum))
        XCTAssertEqual(WindowPlacement.restored([0, 0, 800, 600], screens: [laptop], minimum: minimum),
                       WindowPlacement.Rect(x: 0, y: 0, width: 1440, height: 900), "never smaller than the window may be")
    }
}
