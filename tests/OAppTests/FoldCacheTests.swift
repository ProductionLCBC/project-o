import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 10 §18 as corrected 2026-12-05 (Area 20), "The folds" — "a list is
/// folded once and kept; a changed list, a catalog change to what its fold
/// reads, and a media item going missing or replaced fold it again, and an
/// equal catalog at a new revision, a pool tile, a thumbnail, a `live` or
/// `channels` event and a search don't"; Spec 11 §13 as corrected 2026-12-05
/// (Area 20) — "the Cues and Text pages share the show grid's folds, so a
/// store change folds each changed list at most once".
@MainActor
final class FoldCacheTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    private func inputs() throws -> (catalog: Catalog, media: [MediaItem], list: List) {
        (try Recorded.catalog(), try Recorded.media(), try Recorded.list("list-42").list)
    }

    // MARK: - The cache alone

    func test_aListIsFoldedOnceAndKept() throws {
        let (catalog, media, list) = try inputs()
        let cache = FoldCache()
        let first = cache.steps(of: list, catalog: catalog, media: media)
        XCTAssertEqual(first, CueFold.steps(of: list, catalog: catalog, media: media), "what it keeps is the fold itself")
        XCTAssertEqual(cache.steps(of: list, catalog: catalog, media: media), first)
        XCTAssertEqual(cache.steps(of: list, catalog: catalog, media: media), first)
        XCTAssertEqual(cache.folds, 1, "folded once, then kept")
    }

    func test_aChangedListFoldsAgain() throws {
        let (catalog, media, list) = try inputs()
        let cache = FoldCache()
        _ = cache.steps(of: list, catalog: catalog, media: media)
        var changed = list
        changed.cues[0].commands.removeAll()
        let steps = cache.steps(of: changed, catalog: catalog, media: media)
        XCTAssertEqual(cache.folds, 2)
        XCTAssertEqual(steps, CueFold.steps(of: changed, catalog: catalog, media: media))
        // The Text page folds its own copy of a list while an edit waits, and the grid the store's: both are kept.
        _ = cache.steps(of: list, catalog: catalog, media: media)
        _ = cache.steps(of: changed, catalog: catalog, media: media)
        XCTAssertEqual(cache.folds, 2, "two versions of a list are kept")
    }

    func test_aCatalogChangeToWhatTheFoldReadsFoldsAgain() throws {
        let (catalog, media, list) = try inputs()
        let cache = FoldCache()
        _ = cache.steps(of: list, catalog: catalog, media: media)
        var renamed = catalog
        renamed.channels[0].label = "Backdrop"
        _ = cache.steps(of: list, catalog: renamed, media: media)
        XCTAssertEqual(cache.folds, 2, "a channel")
        var untracked = renamed
        untracked.settings?.tracking.grade.toggle()
        let steps = cache.steps(of: list, catalog: untracked, media: media)
        XCTAssertEqual(cache.folds, 3, "the machine's tracking")
        XCTAssertEqual(steps, CueFold.steps(of: list, catalog: untracked, media: media))
        var fewer = untracked
        fewer.presets.removeLast()
        _ = cache.steps(of: list, catalog: fewer, media: media)
        XCTAssertEqual(cache.folds, 4, "a preset")
    }

    func test_aMediaItemGoingMissingOrReplacedFoldsAgain() throws {
        let (catalog, media, list) = try inputs()
        let cache = FoldCache()
        _ = cache.steps(of: list, catalog: catalog, media: media)
        var gone = media
        let dawn = try XCTUnwrap(gone.firstIndex { $0.entry.path.hasSuffix("dawn.mp4") })
        gone[dawn].presence = "missing"
        let steps = cache.steps(of: list, catalog: catalog, media: gone)
        XCTAssertEqual(cache.folds, 2, "missing")
        XCTAssertEqual(steps, CueFold.steps(of: list, catalog: catalog, media: gone))
        var replaced = gone
        replaced[dawn].presence = "ok"
        replaced[dawn].replacedBy = "sha256:" + String(repeating: "cd", count: 32)
        _ = cache.steps(of: list, catalog: catalog, media: replaced)
        XCTAssertEqual(cache.folds, 3, "replaced")
    }

    func test_whatTheFoldDoesntReadKeepsIt() throws {
        let (catalog, media, list) = try inputs()
        let cache = FoldCache()
        _ = cache.steps(of: list, catalog: catalog, media: media)
        var later = catalog
        later.rev += 7
        later.lists[0].title = "Another title"
        later.issues = ["something the log keeps"]
        var tiled = media
        tiled[0].tile = "thumbnails/pool/fresh.png"
        tiled[0].uses += 3
        _ = cache.steps(of: list, catalog: later, media: tiled)
        XCTAssertEqual(cache.folds, 1, "an equal catalog at a new revision, the list summaries, a pool tile and the uses")
    }

    // MARK: - The window

    /// The live event as the state answer carries it, its cue moved on.
    private func fire(_ rig: Rig, cue: String) throws {
        try rig.live { $0["cue"] = .string(cue) }
    }

    func test_theWindowFoldsEachListOnceAndOnlyAChangedListAgain() throws {
        let rig = try Rig()
        rig.model.browse(.playlist(Recorded.sunday))
        let lists = rig.model.grid.sections.filter { $0.kind == .list && !$0.cells.isEmpty }.count
        XCTAssertGreaterThan(lists, 1)
        let settled = rig.model.folds.folds
        XCTAssertLessThanOrEqual(settled, lists + 1, "each list the grid shows folded once while the store filled")

        // None of these changes what a fold reads.
        try fire(rig, cue: Recorded.cues42[2])
        rig.store.apply(event: "channels", try RecordedAPI.event("channels.media"), now: rig.clock.now)
        rig.store.apply(event: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(42), "listUuid": .string(Recorded.list42),
                                              "cue": .string(Recorded.cues42[1]), "file": .string("thumbnails/1/\(Recorded.cues42[1])-18.png")],
                        now: rig.clock.now)
        rig.model.search(grid: "faithful")
        rig.model.search(grid: "")
        var catalog = try RecordedAPI.load("catalog")
        catalog["rev"] = .number(Double((catalog["rev"]?.intValue ?? 0) + 3))
        rig.store.apply(catalog: catalog)
        var media = try RecordedAPI.load("media")
        if var items = media["media"]?.arrayValue, var first = items.first?.objectValue {
            first["tile"] = .string("thumbnails/pool/another.png")
            items[0] = .object(first)
            media["media"] = .array(items)
        }
        rig.store.apply(media: media)
        XCTAssertEqual(rig.model.folds.folds, settled, "a live, channels or thumbnails event, a search, an equal catalog and a pool tile fold nothing")

        // A changed list folds again, that list alone.
        var answer = try RecordedAPI.load("list-42")
        var list = try XCTUnwrap(ListDocument(answer: answer)).list
        list.cues[1].label = "Changed"
        answer["list"] = try JSONCoding.encode(list)
        rig.store.apply(list: answer)
        XCTAssertEqual(rig.model.folds.folds, settled + 1, "list 42 alone")
    }

    /// Spec 10 §18 as corrected 2026-12-05 — "a `thumbnails` event updates its one cell": in the grid's model too, which
    /// isn't built again for it, and which then equals the model built afresh.
    func test_aThumbnailChangesItsOneCellInTheGridsModelAndBuildsNothing() throws {
        let rig = try Rig()
        rig.model.browse(.playlist(Recorded.sunday))
        let before = rig.model.grid
        let folds = rig.model.folds.folds
        let file = "thumbnails/1/\(Recorded.cues42[1])-31.png"
        rig.store.apply(event: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(42), "listUuid": .string(Recorded.list42),
                                              "cue": .string(Recorded.cues42[1]), "file": .string(file)], now: rig.clock.now)
        let after = rig.model.grid
        var changed: [String] = []
        for (old, new) in zip(before.sections, after.sections) {
            for (a, b) in zip(old.cells, new.cells) where a != b { changed.append("\(new.listUuid ?? "") \(b.uuid) \(b.thumbnail ?? "-")") }
        }
        XCTAssertEqual(changed, ["\(Recorded.list42) \(Recorded.cues42[1]) \(file)"], "the one cell of list 42 that shows it")
        XCTAssertEqual(after, rig.model.gridModel(for: after.context), "the same as the grid's model built afresh")
        XCTAssertEqual(rig.model.folds.folds, folds)
        // A cue no list in the grid shows changes nothing.
        rig.store.apply(event: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(99), "listUuid": .string("a9f00000-0000-4000-8000-000000000099"),
                                              "cue": .string("99990000-0000-4000-8000-000000000001"), "file": .string("thumbnails/1/x-1.png")], now: rig.clock.now)
        XCTAssertEqual(rig.model.grid, after)
    }

    /// Adam's order of 2026-12-05 — a burst refreshes each region once. A thumbnail that comes with a channel's report
    /// still changes its one cell and builds no grid.
    func test_aThumbnailInABurstWithAChannelsReportChangesItsOneCellAndBuildsNothing() throws {
        let rig = try Rig()
        rig.model.browse(.playlist(Recorded.sunday))
        let builds = rig.model.gridBuilds
        rig.changes = []
        let file = "thumbnails/1/\(Recorded.cues42[1])-31.png"
        let channel = try RecordedAPI.event("channels.media")
        rig.store.batch {
            rig.store.apply(event: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(42), "listUuid": .string(Recorded.list42),
                                                  "cue": .string(Recorded.cues42[1]), "file": .string(file)], now: rig.clock.now)
            rig.store.apply(event: "channels", channel, now: rig.clock.now)
            rig.store.apply(event: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(99), "listUuid": .string("a9f00000-0000-4000-8000-000000000099"),
                                                  "cue": .string("99990000-0000-4000-8000-000000000001"), "file": .string("thumbnails/1/x-1.png")], now: rig.clock.now)
        }
        XCTAssertEqual(rig.model.gridBuilds, builds, "no grid built")
        XCTAssertEqual(rig.model.grid, rig.model.gridModel(for: rig.model.grid.context), "the same as the grid's model built afresh")
        XCTAssertTrue(rig.model.grid.sections.contains { $0.listUuid == Recorded.list42 && $0.cells.contains { $0.thumbnail == file } })
        XCTAssertEqual(rig.changes, [[.grid, .strip, .right, .top]], "each region refreshed once")
    }

    func test_editModesPagesShareTheShowGridsFolds() throws {
        let rig = try Rig()
        rig.model.browse(.playlist(Recorded.sunday))
        XCTAssertTrue(rig.model.editing.open())
        rig.model.editing.show(page: .cues)
        rig.model.editing.show(page: .text)
        let settled = rig.model.folds.folds
        rig.model.editing.show(page: .cues)
        rig.model.editing.show(page: .text)
        XCTAssertEqual(rig.model.folds.folds, settled, "the pages fold nothing the grid folded")

        var answer = try RecordedAPI.load("list-42")
        var list = try XCTUnwrap(ListDocument(answer: answer)).list
        list.cues[0].note = "A note from elsewhere"
        answer["list"] = try JSONCoding.encode(list)
        rig.store.apply(list: answer)
        XCTAssertEqual(rig.model.folds.folds, settled + 1, "one fold of the changed list for the show grid, edit mode's grid and the Text page")
    }
}
