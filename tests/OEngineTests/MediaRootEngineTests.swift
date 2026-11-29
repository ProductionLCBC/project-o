import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 10 §11 — the Media page's media root, "Changing the media root,
/// saying that media not found there will show missing", an edit that
/// "applies at once (S12)": the control side resolves media from the new root
/// from the next build, and the worker reads it on its next walk.
final class MediaRootEngineTests: XCTestCase {
    typealias E = EngineFixtures

    func test_theControlSideResolvesFromTheNewRoot() throws {
        let engine = try HeadlessEngine(library: E.library(), machine: E.spikeMachine(), media: E.media)
        let entry = try XCTUnwrap(engine.engine.library.mediaIndex.entries.first)
        let before = try XCTUnwrap(engine.control.mediaURL(for: entry.id))
        XCTAssertTrue(before.path.hasPrefix(try XCTUnwrap(E.media.mediaRoot).path))

        let moved = FileManager.default.temporaryDirectory.appendingPathComponent("o-media-\(UUID().uuidString)", isDirectory: true)
        engine.control.mediaFoldersChanged(MediaFolders(mediaRoot: moved, machineMedia: E.media.machineMedia))
        engine.tick()
        let after = try XCTUnwrap(engine.control.mediaURL(for: entry.id))
        XCTAssertTrue(after.path.hasPrefix(moved.path), "\(after.path)")
    }

    func test_theWorkerReadsTheNewFoldersOnItsNextWalk() {
        let worker = MediaWorker(folders: E.media, machineRoot: nil, staging: nil, log: EngineLog(category: "test-media"))
        let moved = URL(fileURLWithPath: "/tmp/o-media-moved", isDirectory: true)
        worker.setFolders(MediaFolders(mediaRoot: moved))
        XCTAssertEqual(worker.folders.mediaRoot, moved)
    }
}
