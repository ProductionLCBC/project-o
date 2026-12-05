import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §6, "The media pool", and Area 20's stage 3 (Adam's order of
/// 2026-12-05): the pool shows what the media say, so a list's or the
/// catalog's answer leaves it alone, and a change to one item changes its one
/// tile; the pool updated in place equals the pool built fresh.
@MainActor
final class PoolInPlaceTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func tiles(_ rig: Rig) -> [ObjectIdentifier] { rig.view.pool.tiles.map(ObjectIdentifier.init) }

    func test_aListOrCatalogAnswerLeavesThePoolAlone() throws {
        let rig = try Rig()
        let before = tiles(rig)
        XCTAssertFalse(before.isEmpty)
        let rail = rig.view.pool.rail.rows.map(ObjectIdentifier.init)
        rig.store.apply(list: try ShowWindowTests.Rig.load("list-42"))
        var catalog = try ShowWindowTests.Rig.load("catalog")
        catalog["rev"] = .number(Double((catalog["rev"]?.intValue ?? 0) + 1))
        rig.store.apply(catalog: catalog)
        XCTAssertEqual(tiles(rig), before, "every tile is the same view")
        XCTAssertEqual(rig.view.pool.rail.rows.map(ObjectIdentifier.init), rail, "and every folder")
    }

    func test_aChangeToOneItemChangesItsOneTile() throws {
        let rig = try Rig()
        let before = rig.view.pool.tiles
        let dawn = try rig.tile("dawn.mp4")
        // Its file goes missing (Spec 8 §7, the `media` topic's `missing`).
        rig.store.apply(event: "media", ["topic": .string("media"), "op": .string("missing"), "id": .string(dawn.tile.id), "missing": .bool(true)],
                        now: rig.clock.now)
        let after = rig.view.pool.tiles
        XCTAssertEqual(after.count, before.count)
        let remade = zip(before, after).filter { $0 !== $1 }.map(\.1.tile.name)
        XCTAssertEqual(remade, ["dawn.mp4"], "its one tile")
        XCTAssertEqual(try rig.tile("dawn.mp4").tile.overlay, .missing)
        // Selecting an item changes its tile and the one selected before.
        rig.model.select(media: dawn.tile.id)
        let selected = rig.view.pool.tiles
        XCTAssertEqual(zip(after, selected).filter { $0 !== $1 }.map(\.1.tile.name), ["dawn.mp4"])
    }

    /// Spec 11 §2, the Browser's Media tab — its tiles and rows are kept in place as the pool's are: an edit-mode change
    /// that leaves the media alone keeps every one, and a changed item gets a tile of its own.
    func test_theBrowsersMediaTilesAndRowsAreKeptInPlace() throws {
        let rig = try Rig()
        rig.view.enterEdit()
        let browser = rig.view.browser
        browser.tabs.segments[2].press()
        rig.view.layoutSubtreeIfNeeded()
        let before = browser.tiles
        XCTAssertFalse(before.isEmpty)
        var catalog = try ShowWindowTests.Rig.load("catalog")
        catalog["rev"] = .number(Double((catalog["rev"]?.intValue ?? 0) + 1))
        rig.store.apply(catalog: catalog)
        XCTAssertEqual(browser.tiles.map(ObjectIdentifier.init), before.map(ObjectIdentifier.init), "every tile is the same view")
        let dawn = try XCTUnwrap(before.first { $0.tile.name == "dawn.mp4" }).tile.id
        rig.store.apply(event: "media", ["topic": .string("media"), "op": .string("missing"), "id": .string(dawn), "missing": .bool(true)], now: rig.clock.now)
        XCTAssertEqual(zip(before, browser.tiles).filter { $0 !== $1 }.map(\.1.tile.name), ["dawn.mp4"], "its one tile")
        XCTAssertEqual(browser.tiles.first { $0.tile.id == dawn }?.tile.overlay, .missing)
        // The list: rows, kept the same way.
        browser.views.segments[1].press()
        rig.view.layoutSubtreeIfNeeded()
        let rows = browser.rows
        XCTAssertTrue(browser.tiles.isEmpty)
        XCTAssertEqual(rows.map(\.tile.name), rig.model.poolTiles.map(\.name))
        rig.store.apply(catalog: catalog)
        XCTAssertEqual(browser.rows.map(ObjectIdentifier.init), rows.map(ObjectIdentifier.init), "every row is the same view")
    }

    func test_thePoolUpdatedInPlaceEqualsThePoolBuiltFresh() throws {
        let rig = try Rig()
        let dawn = try rig.tile("dawn.mp4").tile.id
        rig.store.apply(event: "media", ["topic": .string("media"), "op": .string("missing"), "id": .string(dawn), "missing": .bool(true)], now: rig.clock.now)
        rig.model.select(media: dawn)
        rig.model.setPool { $0.kind = .video }
        rig.model.setPool { $0.kind = .all }
        rig.view.layoutSubtreeIfNeeded()
        let fresh = PoolView(model: rig.model)
        fresh.machineRoot = rig.view.pool.machineRoot
        fresh.frame = rig.view.pool.frame
        fresh.refresh()
        fresh.layoutSubtreeIfNeeded()
        let shown = rig.view.pool.tiles.map { "\($0.tile) \($0.frame)" }
        let built = fresh.tiles.map { "\($0.tile) \($0.frame)" }
        XCTAssertEqual(shown, built, "the same tiles, in the same places")
        XCTAssertEqual(rig.view.pool.tiles.map(\.fill), fresh.tiles.map(\.fill), "the selected one drawn so")
    }
}
