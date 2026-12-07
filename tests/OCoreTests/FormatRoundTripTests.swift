import Foundation
import XCTest
@testable import OCore

/// Spec 1 §10 — Round trip: "Load every fixture document, write it back, and
/// diff: byte-identical output, including unknown keys and key order." Also
/// §8, "every object keeps an opaque bag of keys it did not recognize and
/// writes them back unchanged", and the fixture library itself (§10).
final class FormatRoundTripTests: XCTestCase {
    typealias F = FixtureLibrary

    /// Every document of both roots as (root-prefixed path, bytes).
    private var fixtureDocuments: [(root: String, path: String, data: Data)] {
        F.documents(under: F.libraryRoot).map { ("library", $0.path, $0.data) }
            + F.documents(under: F.machineRoot).map { ("machine", $0.path, $0.data) }
    }

    func test_everyFixtureDocumentRoundTripsByteForByte() throws {
        let documents = fixtureDocuments
        XCTAssertGreaterThan(documents.count, 20, "the fixture library is missing")
        for (root, path, data) in documents {
            let loaded = try Loader.document(path: path, data: data)
            let written = Writer.data(for: loaded)
            XCTAssertEqual(written, data, "\(root)/\(path): " + ByteDiff.describe(expected: data, actual: written))
        }
    }

    /// Spec 6 §9 — "Area 6 rewrites both fixture roots to this shape": the
    /// spike's documents write back byte for byte too, and its catalogs,
    /// presets and stacks are the fixture library's.
    func test_everySpikeDocumentRoundTripsByteForByteAndSharesTheFirstRunShape() throws {
        let documents = F.documents(under: F.spikeLibraryRoot).map { ("library", $0.path, $0.data) }
            + F.documents(under: F.spikeMachineRoot).map { ("machine", $0.path, $0.data) }
        XCTAssertGreaterThan(documents.count, 15, "the spike roots are missing")
        for (root, path, data) in documents {
            let loaded = try Loader.document(path: path, data: data)
            let written = Writer.data(for: loaded)
            XCTAssertEqual(written, data, "spike \(root)/\(path): " + ByteDiff.describe(expected: data, actual: written))
        }
        let library = F.documents(under: F.libraryRoot)
        let spike = F.documents(under: F.spikeLibraryRoot)
        for path in ["channels.json", "text-styles.json", "presets/001-default.json", "presets/002-clock.json", "presets/003-lower-third.json",
                     "presets/004-credits.json"] {
            XCTAssertEqual(spike.first { $0.path == path }?.data, library.first { $0.path == path }?.data, path)
        }
        XCTAssertEqual(F.documents(under: F.spikeMachineRoot).first { $0.path == "stacks.json" }?.data,
                       F.documents(under: F.machineRoot).first { $0.path == "stacks.json" }?.data, "stacks.json")
    }

    /// Spec 1 §8 — unknown keys are preserved on every object that has fields
    /// of its own. The exceptions are the fixed value shapes (colors, frames,
    /// sizes, rates, outline, shadow, mask), the plain maps (layouts, fields,
    /// variations, overrides, replaced), non-media content, and the ShowState
    /// in `state/last.json`, which Spec 3 owns.
    func test_unknownKeysSurviveARoundTripAtEveryObject() throws {
        for (root, path, data) in fixtureDocuments {
            let tree = try JSONValue.parse(data)
            let injected = UnknownKeyInjector.inject(tree, under: nil)
            XCTAssertNotEqual(injected, tree, "\(path): nothing was injected")
            let canonical = JSONCanonical.data(injected)
            let loaded = try Loader.document(path: path, data: canonical)
            let written = Writer.data(for: loaded)
            XCTAssertEqual(written, canonical, "\(root)/\(path): " + ByteDiff.describe(expected: canonical, actual: written))
        }
    }

    /// Spec 1 §5 — the writer stamps the header: `{ "schema": 1, "app": "0.1.0", "kind": ... }`.
    func test_writerStampsTheHeaderOfEveryDocument() throws {
        let data = Writer.data(for: .library(LibraryInfo(uuid: F.libraryUuid, name: "x")))
        let tree = try JSONValue.parse(data)
        XCTAssertEqual(tree["schema"], .number(Double(OCore.schemaVersion)))
        XCTAssertEqual(tree["app"], .string(OCore.appVersion))
        XCTAssertEqual(tree["kind"], .string("library"))
        XCTAssertEqual(OCore.appVersion, "0.1.0")
    }

    /// Spec 1 §10 — the fixture library is complete and loads with nothing to
    /// report, from either root, with every object in number order.
    func test_theFixtureLibraryLoadsWithACleanReport() {
        let (library, machine, report) = F.load()
        XCTAssertEqual(report.issues, [])
        XCTAssertEqual(library.info.uuid, F.libraryUuid)
        XCTAssertEqual(library.info.name, "LCBC Library")
        XCTAssertEqual(library.channels.map(\.number), [1, 2, 3])
        XCTAssertEqual(library.textStyles.map(\.number), [1, 2])
        XCTAssertEqual(library.grades.map(\.number), [1])
        XCTAssertEqual(library.transitions.map(\.number), [1, 2, 3])
        XCTAssertEqual(library.audioTransitions.map(\.number), [1, 2, 3])
        XCTAssertEqual(library.presets.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(library.macros.map(\.number), [1])
        XCTAssertEqual(library.lists.map(\.number), [7, 42])
        XCTAssertEqual(library.mediaIndex.entries.map(\.id), [F.dawn, F.mountains, F.cross, F.welcomeSlide].sorted())
        XCTAssertEqual(machine.settings.uuid, F.machineUuid)
        XCTAssertEqual(machine.settings.campusName, "Manheim")
        XCTAssertEqual(machine.stacks.map(\.number), [1, 2])
        XCTAssertEqual(machine.outputs.map(\.number), [1, 2])
        XCTAssertEqual(machine.audioOutputs.map(\.number), [1, 2])
        XCTAssertEqual(machine.inputs.map(\.number), [1])
        XCTAssertEqual(machine.keys.count, 6)
        XCTAssertEqual(machine.macros.map(\.number), [2])
        XCTAssertEqual(machine.playlists.map(\.uuid), [F.sundayNightUuid, F.playlistUuid, F.archivedSundayUuid])
        XCTAssertEqual(machine.localLists.map(\.uuid), [F.localCopyUuid])
        XCTAssertEqual(machine.mediaLocal.entries.map(\.id), [F.announcement])
        XCTAssertEqual(machine.mediaLocal.overrides, [F.cross: "cross-fast.png"])
        XCTAssertEqual(machine.lastState?.channels.count, 2)

        let validation = Validator.validate(library: library, machine: machine)
        XCTAssertEqual(validation.issues, [])
    }

    /// The loaded roots write back to the same files at the same paths: the
    /// writer's naming (§5) agrees with the fixture's, and nothing is lost
    /// between the documents and the in-memory roots. Previous versions are
    /// not loaded, so they are not written either.
    func test_theLoadedRootsWriteBackToTheSameSnapshot() {
        let (library, machine, _) = F.load()
        let expectedLibrary = F.librarySnapshot.files.filter { !$0.key.hasPrefix("versions/") }
        let writtenLibrary = Writer.snapshot(of: library).files
        XCTAssertEqual(Set(writtenLibrary.keys), Set(expectedLibrary.keys))
        for (path, data) in expectedLibrary {
            XCTAssertEqual(writtenLibrary[path], data, path + ": " + ByteDiff.describe(expected: data, actual: writtenLibrary[path] ?? Data()))
        }
        let expectedMachine = F.machineSnapshot.files
        let writtenMachine = Writer.snapshot(of: machine).files
        XCTAssertEqual(Set(writtenMachine.keys), Set(expectedMachine.keys))
        for (path, data) in expectedMachine {
            XCTAssertEqual(writtenMachine[path], data, path + ": " + ByteDiff.describe(expected: data, actual: writtenMachine[path] ?? Data()))
        }
    }

    /// Spec 1 §2 — the worked example of §9 reads as the objects the spec names.
    func test_theWorkedExamplesLoadAsTheSpecDescribesThem() {
        let (library, machine, _) = F.load()
        let background = library.channel(1)
        XCTAssertEqual(background?.label, "Background")
        XCTAssertEqual(background?.defaults, ChannelDefaults(transition: 1, audioTransition: 1, gain: 0))
        XCTAssertEqual(background?.renderSize, .largest)
        XCTAssertEqual(library.channel(2)?.renderSize, .size(width: 1920, height: 1080))
        XCTAssertEqual(background?.usualContent, .media)

        let preset = library.preset(1)
        XCTAssertEqual(preset?.builtIn, true)
        XCTAssertEqual(preset?.layouts.keys.sorted(), [.any, .stack(2)], "Spec 6 §3 — the confidence layout beside \"*\"")
        XCTAssertEqual(preset?.layouts[.any]?.boxes.count, 2)
        XCTAssertEqual(preset?.layouts[.any]?.boxes[0].binding.kind, .pixels)
        XCTAssertEqual(preset?.layouts[.any]?.boxes[1].binding.kind, .field(name: "body"))
        XCTAssertEqual(preset?.layouts[.any]?.boxes[1].fallback, true)
        XCTAssertEqual(preset?.layouts[.any]?.boxes[1].textStyle?.fromStyle, 1)
        XCTAssertEqual(preset?.layouts[.any]?.boxes[1].textStyle?.values.size, TextSize(value: 72, unit: .pt))
        XCTAssertEqual(library.preset(3)?.layouts.keys.sorted(), [.any, .stack(2)])

        let list = library.list(number: 42)
        XCTAssertEqual(list?.title, "Great Is Thy Faithfulness")
        XCTAssertEqual(list?.version, 17)
        XCTAssertEqual(list?.cues.map(\.uuid), F.list42Cues)
        XCTAssertEqual(list?.cues[0].commands.count, 2)
        XCTAssertEqual(list?.cues[0].commands[0].command,
                       .channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: F.dawn, loop: true)),
                                                  riders: Riders(transition: TransitionRider(ref: 2, ms: 1000, scope: .once)))))
        XCTAssertEqual(list?.cues[2].trigger, .time(ms: 8000))
        XCTAssertEqual(list?.cues[2].advanceAfterMs, 12000)
        XCTAssertEqual(library.list(number: 7)?.cues[0].trigger, .timecode("01:00:10:00"))
        XCTAssertEqual(library.list(number: 7)?.trackThrough, true)

        // Spec 6 §9 — the confidence stack: channels 2 and 3, no default preset; the next lyric is a box at +1
        // of Preset 1's "2" layout, and the clock is the Clock preset's static box.
        let confidence = machine.stack(2)
        XCTAssertNil(confidence?.defaultPreset)
        XCTAssertEqual(confidence?.slots, [StackSlot(channel: 2, preset: nil, opacity: 1, mute: false), StackSlot(channel: 3, preset: nil, opacity: 1, mute: false)])
        XCTAssertEqual(preset?.layouts[.stack(2)]?.boxes.map(\.offset), [0, 1])
        XCTAssertEqual(library.preset(2)?.layouts[.any]?.boxes.map(\.binding.kind), [.static(text: "[Time]")])
        XCTAssertEqual(machine.settings.libraryMode, .readOnlyMasters)
        XCTAssertEqual(machine.settings.network.oscInPort, 8000)
        XCTAssertEqual(machine.settings.startupMacro, 2)
        XCTAssertEqual(machine.localLists.first?.provenance,
                       LocalProvenance(masterUuid: F.listUuid(42), masterVersion: 16, detachedAt: "2026-10-25T14:03:22Z"))
        XCTAssertEqual(machine.playlist(uuid: F.playlistUuid)?.items.map(\.kind),
                       [.header(label: "Welcome"), .linked(list: 42, listUuid: F.listUuid(42)), .local(F.localCopyUuid),
                        .header(label: "Response"), .linked(list: 7, listUuid: F.listUuid(7))])
    }

    /// Spec 1 §5 as corrected 2026-12-07 (Area 25) — "A cue's `sectionUuid` and
    /// `sectionHue`, and `library.json`'s `sectionHues`, are written only when
    /// set (Spec 7 §2)". Spec 7 §2 — "An unknown name, from a newer app, counts
    /// as none and is kept as written."
    func test_aSectionsIdentityAndHueRoundTripAndAreWrittenOnlyWhenSet() throws {
        let path = "lists/012-section-test.json"
        let text = """
        {
          "app": "0.1.0",
          "author": "",
          "ccli": "",
          "copyright": "",
          "cues": [
            {
              "advanceAfterMs": null,
              "commands": [],
              "label": "Chorus",
              "note": "",
              "section": "Chorus",
              "sectionHue": "sky",
              "sectionUuid": "5ec70000-0000-4000-8000-000000000001",
              "trigger": { "type": "go" },
              "uuid": "c0e00000-0000-4000-8000-000000000001"
            },
            {
              "advanceAfterMs": null,
              "commands": [],
              "label": "Chorus",
              "note": "",
              "section": "Chorus",
              "sectionHue": "neon",
              "sectionUuid": "5ec70000-0000-4000-8000-000000000002",
              "trigger": { "type": "go" },
              "uuid": "c0e00000-0000-4000-8000-000000000002"
            },
            {
              "advanceAfterMs": null,
              "commands": [],
              "label": "Tag",
              "note": "",
              "section": "Tag",
              "trigger": { "type": "go" },
              "uuid": "c0e00000-0000-4000-8000-000000000003"
            }
          ],
          "kind": "list",
          "number": 12,
          "schema": 1,
          "timeline": null,
          "title": "Sections",
          "trackThrough": false,
          "uuid": "a9f00000-0000-4000-8000-000000000012",
          "version": 1
        }

        """
        let data = Data(text.utf8)
        let loaded = try Loader.document(path: path, data: data)
        XCTAssertEqual(Writer.data(for: loaded), data, ByteDiff.describe(expected: data, actual: Writer.data(for: loaded)))
        guard case .list(let list) = loaded.body else { return XCTFail("not a list") }
        XCTAssertEqual(list.cues.map(\.sectionUuid), [F.uuid("5ec7", 1), F.uuid("5ec7", 2), nil])
        XCTAssertEqual(list.cues.map(\.sectionHue), ["sky", "neon", nil], "an unknown hue is kept as written")
        XCTAssertEqual(Sections.runs(of: list.cues).map { $0.ownHue }, [.sky, nil, nil])

        let info = """
        {
          "app": "0.1.0",
          "kind": "library",
          "name": "LCBC Library",
          "schema": 1,
          "sectionHues": { "chorus": "violet", "vamp": "plaid", "verse": "teal" },
          "uuid": "11b0a000-0000-4000-8000-000000000001"
        }

        """
        let infoData = Data(info.utf8)
        let loadedInfo = try Loader.document(path: "library.json", data: infoData)
        XCTAssertEqual(Writer.data(for: loadedInfo), infoData, ByteDiff.describe(expected: infoData, actual: Writer.data(for: loadedInfo)))
        guard case .library(let libraryInfo) = loadedInfo.body else { return XCTFail("not library.json") }
        XCTAssertEqual(libraryInfo.sectionHues, ["chorus": "violet", "vamp": "plaid", "verse": "teal"])
        // Without them, library.json is written as it was: the fixture's own line.
        XCTAssertEqual(F.load().library.info.sectionHues, [:])
    }
}

/// Adds `"zzUnknown": { ... }` to every object the format promises to round-trip.
enum UnknownKeyInjector {
    static let payload: JSONValue = .object(["nested": .array([.number(1), .string("two"), .null]), "flag": .bool(true)])

    /// Keys whose values are fixed value shapes or plain maps: not injected, not descended.
    static let skipped: Set<String> = [
        "color", "tint", "frame", "rate", "fps", "size", "renderSize", "outline", "shadow", "mask",
        "fields", "variations", "overrides", "replaced", "state",
    ]
    /// Keys whose values are maps of objects: descended into, not injected.
    static let maps: Set<String> = ["layouts"]

    static func inject(_ value: JSONValue, under key: String?) -> JSONValue {
        switch value {
        case .object(let members):
            if let key, skipped.contains(key) { return value }
            if key == "content", members["kind"] != .string("media") { return value }
            var out: [String: JSONValue] = [:]
            for (k, v) in members { out[k] = inject(v, under: k) }
            if let key, maps.contains(key) { return .object(out) }
            out["zzUnknown"] = payload
            return .object(out)
        case .array(let items):
            if let key, skipped.contains(key) { return value }
            return .array(items.map { inject($0, under: key) })
        default:
            return value
        }
    }
}
