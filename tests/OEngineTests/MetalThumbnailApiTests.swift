import CoreGraphics
import Foundation
import ImageIO
import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 10 §3 — the `thumbnails` query: "For a list (by `listUuid`, number or
/// `local` uuid) and `stack` S, each cue's thumbnail file or null. The engine
/// queues the missing ones, and a `thumbnails` event follows each"; the
/// `thumbnails` topic: "A cue thumbnail written, with its stack, list, cue
/// and file ... When written". Spec 10 §18, Area 19 — "`thumbnails` answers
/// queue the missing files and each written file sends one event". The
/// thumbnail job draws on the GPU, so this runs where the Metal tests run.
final class MetalThumbnailApiTests: XCTestCase {
    func test_aThumbnailsQueryQueuesTheMissingFilesAndOneEventFollowsEach() throws {
        let metal = try MetalHarness.backend()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-thumbnails-api-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: EngineFixtures.media, metal: metal, thumbnailFolder: folder)
        let service = try XCTUnwrap(engine.engine.thumbnails)
        engine.tick()

        let client = ApiTestClient(hub: engine.engine.api)
        client.send("subscribe", ["topics": .array([.string("thumbnails")])])
        let asked = client.send("query", ["what": .string("thumbnails"), "list": .number(42), "stack": .number(Double(service.stack))])
        engine.tick()
        let answer = try XCTUnwrap(client.answer(to: asked))
        XCTAssertEqual(answer["type"], .string("answer"))
        let cues = EngineFixtures.list42Cues.map { $0.uuidString.lowercased() }
        let first = try XCTUnwrap(answer["thumbnails"]?.arrayValue?.compactMap(\.objectValue))
        XCTAssertEqual(first.compactMap { $0["cue"]?.stringValue }, cues)
        XCTAssertEqual(first.map { $0["file"] }, Array(repeating: .null, count: cues.count), "none is drawn yet")

        // The job draws them in the background; an event follows each file, after the answer that queued it.
        XCTAssertTrue(waitUntil(30) { service.statistics.rendered == cues.count }, "rendered \(service.statistics.rendered)")
        service.waitUntilIdle()
        XCTAssertTrue(waitUntil(5) { client.messages().events("thumbnails").count >= cues.count }, "the last file's event follows it")
        let messages = client.messages().filter { $0["type"] != .string("hello") }
        let events = messages.events("thumbnails")
        XCTAssertEqual(events.count, cues.count, "one event per file written")
        XCTAssertEqual(Set(events.compactMap { $0["cue"]?.stringValue }), Set(cues))
        for event in events {
            XCTAssertEqual(event["stack"], .number(Double(service.stack)))
            XCTAssertEqual(event["list"], .number(42))
            XCTAssertEqual(event["listUuid"], .string(EngineFixtures.list42.uuidString.lowercased()))
            let file = try XCTUnwrap(event["file"]?.stringValue)
            XCTAssertTrue(file.hasSuffix(".png"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: file), "the file it names is there: \(file)")
        }
        let answerAt = try XCTUnwrap(messages.firstIndex { $0["id"] == .number(Double(asked)) })
        let firstEventAt = try XCTUnwrap(messages.firstIndex { $0["topic"] == .string("thumbnails") })
        XCTAssertLessThan(answerAt, firstEventAt)

        // Asked again, each cue has its file, nothing is queued and no event follows.
        let again = client.send("query", ["what": .string("thumbnails"), "listUuid": .string(EngineFixtures.list42.uuidString.lowercased())])
        engine.tick()
        let second = try XCTUnwrap(client.answer(to: again)?["thumbnails"]?.arrayValue?.compactMap(\.objectValue))
        XCTAssertEqual(second.compactMap { $0["file"]?.stringValue }.count, cues.count)
        service.waitUntilIdle()
        XCTAssertEqual(service.statistics.rendered, cues.count)
        XCTAssertEqual(client.messages().events("thumbnails").count, cues.count)

        // Area 19 reading — v1 draws thumbnails on the thumbnail stack alone.
        let other = client.send("query", ["what": .string("thumbnails"), "list": .number(42), "stack": .number(Double(service.stack + 1))])
        engine.tick()
        XCTAssertEqual(client.answer(to: other)?["reason"]?.stringValue?.hasPrefix("notInV1: "), true)
        for event in events { XCTAssertNil(event["changes"], "a full thumbnail's event is as before") }
    }

    /// Spec 10 §3 as corrected 2026-12-06 (Area 24) — "with `changes: true`, each cue's changes-only thumbnail (Spec 4
    /// §10), the answer echoing `changes: true` ... The engine queues the missing ones, and a `thumbnails` event follows
    /// each"; the topic carries "`changes: true` for a changes-only one".
    func test_aChangesOnlyQueryQueuesItsOwnFilesAndTheirEventsSayChanges() throws {
        let metal = try MetalHarness.backend()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-thumbnails-api-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: EngineFixtures.media, metal: metal, thumbnailFolder: folder)
        let service = try XCTUnwrap(engine.engine.thumbnails)
        engine.tick()
        let cues = EngineFixtures.list42Cues.map { $0.uuidString.lowercased() }

        let client = ApiTestClient(hub: engine.engine.api)
        client.send("subscribe", ["topics": .array([.string("thumbnails")])])
        // The full ones first, drawn and their events sent.
        _ = client.send("query", ["what": .string("thumbnails"), "list": .number(42)])
        engine.tick()
        XCTAssertTrue(waitUntil(30) { service.statistics.rendered == cues.count }, "rendered \(service.statistics.rendered)")
        service.waitUntilIdle()
        XCTAssertTrue(waitUntil(5) { client.messages().events("thumbnails").count >= cues.count })

        // Then the changes-only ones: none is drawn yet, whatever the full ones are.
        let asked = client.send("query", ["what": .string("thumbnails"), "list": .number(42), "changes": .bool(true)])
        engine.tick()
        let answer = try XCTUnwrap(client.answer(to: asked))
        XCTAssertEqual(answer["changes"], .bool(true))
        let first = try XCTUnwrap(answer["thumbnails"]?.arrayValue?.compactMap(\.objectValue))
        XCTAssertEqual(first.compactMap { $0["cue"]?.stringValue }, cues)
        XCTAssertEqual(first.map { $0["file"] }, Array(repeating: .null, count: cues.count), "none is drawn yet")
        XCTAssertTrue(waitUntil(30) { service.statistics.rendered == 2 * cues.count }, "rendered \(service.statistics.rendered)")
        service.waitUntilIdle()
        XCTAssertTrue(waitUntil(5) { client.messages().events("thumbnails").count >= 2 * cues.count })
        let events = client.messages().events("thumbnails")
        XCTAssertEqual(events.count, 2 * cues.count, "one event per file written")
        let changed = events.filter { $0["changes"] == .bool(true) }
        XCTAssertEqual(changed.count, cues.count)
        XCTAssertEqual(Set(changed.compactMap { $0["cue"]?.stringValue }), Set(cues))
        for event in changed {
            let file = try XCTUnwrap(event["file"]?.stringValue)
            XCTAssertTrue(file.contains("/1-changes/"), file)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file), "the file it names is there: \(file)")
        }

        // Asked again, each kind has its own files, and nothing more is drawn.
        let again = client.send("query", ["what": .string("thumbnails"), "list": .number(42), "changes": .bool(true)])
        let full = client.send("query", ["what": .string("thumbnails"), "list": .number(42)])
        engine.tick()
        let changesFiles = try XCTUnwrap(client.answer(to: again)?["thumbnails"]?.arrayValue?.compactMap { $0.objectValue?["file"]?.stringValue })
        let fullFiles = try XCTUnwrap(client.answer(to: full)?["thumbnails"]?.arrayValue?.compactMap { $0.objectValue?["file"]?.stringValue })
        XCTAssertEqual(changesFiles.count, cues.count)
        XCTAssertEqual(fullFiles.count, cues.count)
        XCTAssertTrue(changesFiles.allSatisfy { $0.contains("/1-changes/") })
        XCTAssertTrue(fullFiles.allSatisfy { $0.contains("/1/") && !$0.contains("-changes") })
        service.waitUntilIdle()
        XCTAssertEqual(service.statistics.rendered, 2 * cues.count)
    }

    /// Spec 4 §10 as corrected 2026-12-08 (Area 26) — "A picture written or arriving after thumbnails were drawn without
    /// it, such as a thumbnail frame's PNG made after its edit (Spec 8 §5), changes the versions of the cues that use it;
    /// the job then draws those cues again in every list the app has asked for with the `thumbnails` query since the
    /// engine started, each with its `thumbnails` event (Spec 10 §3), so the app need not ask again." Dawn has a
    /// thumbnail frame whose PNG isn't there yet, so list 42's thumbnails draw its poster; once the PNG (solid red) is
    /// written and the control thread has it, every cue of list 42 is drawn again, red, with an event each, unasked.
    func test_aPictureWrittenAfterItsThumbnailsRedrawsTheListsAskedFor() throws {
        let metal = try MetalHarness.backend()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-thumbnails-api-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let mediaRoot = folder.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: EngineFixtures.mediaRoot, to: mediaRoot)
        var library = try EngineFixtures.library()
        let i = try XCTUnwrap(library.mediaIndex.position(of: EngineFixtures.dawn))
        library.mediaIndex.entries[i].defaults.thumbnailMs = 1250
        let engine = try HeadlessEngine(library: library, machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: MediaFolders(mediaRoot: mediaRoot, machineMedia: EngineFixtures.machineMediaRoot), metal: metal,
                                        thumbnailFolder: folder.appendingPathComponent("thumbnails"))
        let service = try XCTUnwrap(engine.engine.thumbnails)
        engine.tick()
        let cues = EngineFixtures.list42Cues.map { $0.uuidString.lowercased() }

        let client = ApiTestClient(hub: engine.engine.api)
        client.send("subscribe", ["topics": .array([.string("thumbnails")])])
        _ = client.send("query", ["what": .string("thumbnails"), "list": .number(42)])
        engine.tick()
        XCTAssertTrue(waitUntil(30) { service.statistics.rendered == cues.count }, "rendered \(service.statistics.rendered)")
        service.waitUntilIdle()
        XCTAssertTrue(waitUntil(5) { client.messages().events("thumbnails").count >= cues.count })
        let before = try XCTUnwrap(client.messages().events("thumbnails").first { $0["cue"] == .string(cues[0]) }?["file"]?.stringValue)
        XCTAssertLessThan(try Self.redness(before), 0.05, "the poster stands in")

        // The thumbnail frame's PNG, written as the media worker writes it after the edit, and its report taken in by the
        // control thread during a build as `absorbMedia` and then `refreshMedia` take it in (the harness has no worker).
        let hex = String(EngineFixtures.dawn.dropFirst(7))
        let width = 64, height = 36
        let red = Data((0..<(width * height)).flatMap { _ in [UInt8(0), 0, 255, 255] })
        try ThumbnailCache.png(bgra8: red, width: width, height: height).write(to: mediaRoot.appendingPathComponent(".posters/\(hex)-1250.png"))
        let picture = try XCTUnwrap(MediaLocation(.mediaRoot, ".posters/\(hex)-1250.png"))
        engine.engine.afterBuild = { control in
            control.applyPosters([], removed: [], pictures: [picture], now: MonotonicClock.now())
            control.refreshMedia()
        }
        engine.tick()
        engine.engine.afterBuild = nil
        XCTAssertTrue(waitUntil(30) { service.statistics.rendered == 2 * cues.count }, "rendered \(service.statistics.rendered)")
        service.waitUntilIdle()
        XCTAssertTrue(waitUntil(5) { client.messages().events("thumbnails").count >= 2 * cues.count }, "an event each, unasked")
        let again = Array(client.messages().events("thumbnails").dropFirst(cues.count))
        XCTAssertEqual(again.count, cues.count)
        XCTAssertEqual(Set(again.compactMap { $0["cue"]?.stringValue }), Set(cues))
        let after = try XCTUnwrap(again.first { $0["cue"] == .string(cues[0]) }?["file"]?.stringValue)
        XCTAssertNotEqual(after, before, "a new version")
        XCTAssertGreaterThan(try Self.redness(after), 0.1, "the thumbnail frame")

        // Nothing more is drawn: the same files hold, and the picture's report counts once.
        engine.tick(count: 3)
        service.waitUntilIdle()
        XCTAssertEqual(service.statistics.rendered, 2 * cues.count)
        XCTAssertEqual(client.messages().events("thumbnails").count, 2 * cues.count)
    }

    /// The share of a PNG's pixels that are pure red.
    static func redness(_ path: String) throws -> Double {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var red = 0
        for p in stride(from: 0, to: bytes.count, by: 4) where bytes[p] > 200 && bytes[p + 1] < 60 && bytes[p + 2] < 60 { red += 1 }
        return Double(red) / Double(image.width * image.height)
    }
}
