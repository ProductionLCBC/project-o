import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §5, the left column, and Area 20's stage 3 (Adam's order of
/// 2026-12-05): the Playlists and Library windows are kept in place. A row
/// keeps its view and shows its new words and states in it; what didn't
/// change isn't drawn again; the column updated in place equals the column
/// built fresh, actions included.
@MainActor
final class LeftColumnInPlaceTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func views(_ left: LeftColumnView) -> [ObjectIdentifier] {
        (left.playlists.rows + left.library.rows).map(ObjectIdentifier.init)
    }

    /// A row as the operator meets it: its words and states, where it sits, and what a click, a double-click, a drag
    /// and a menu would do there.
    private func described(_ row: RowView, placed: Bool = true) -> String {
        "\(row.content.title)|\(row.content.spoken)|\(row.content.isSelected)|\(row.content.hasLiveDot)|\(row.shownTags)|\(placed ? "\(row.frame)" : "")|"
            + "\(row.onClick != nil)|\(row.onDoubleClick != nil)|\(row.makeMenu != nil)|\(String(describing: row.dragPayload))|\(row.dropsBetween)"
    }

    /// A list's rows; where they sit only when the list shows (edit mode's Browser shows one window to a tab).
    private func described(_ list: RowList) -> [String] {
        list.rows.map { described($0, placed: !list.isHidden) }
    }

    func test_aChannelsReportOrAFireInTheSameListKeepsEveryRowsView() throws {
        let rig = try Rig()
        let before = views(rig.view.left)
        XCTAssertFalse(before.isEmpty)
        let channel = try XCTUnwrap(try ShowWindowTests.Rig.load("events")["channels.media"]?.objectValue)
        rig.store.apply(event: "channels", channel, now: rig.clock.now)
        var live = try XCTUnwrap(try ShowWindowTests.Rig.load("state").items("events")?.compactMap(\.objectValue).first { $0.text("topic") == "live" })
        live["cue"] = .string("22bb0000-0000-4000-8000-000000000002")
        rig.store.apply(event: "live", live, now: rig.clock.now)
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(views(rig.view.left), before, "every row is the same view")
    }

    func test_aRenamedPlaylistShowsItsNewTitleInItsOwnRow() throws {
        let rig = try Rig()
        let before = rig.view.left.playlists.rows
        var catalog = try ShowWindowTests.Rig.load("catalog")
        catalog["rev"] = .number(Double((catalog["rev"]?.intValue ?? 0) + 1))
        var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
        var playlists = try XCTUnwrap(machine["playlists"]?.arrayValue)
        var night = try XCTUnwrap(playlists[0].objectValue)
        night["title"] = .string("Sunday Evening")
        playlists[0] = .object(night)
        machine["playlists"] = .array(playlists)
        catalog["machine"] = .object(machine)
        rig.store.apply(catalog: catalog)
        let after = rig.view.left.playlists.rows
        XCTAssertEqual(after.map(ObjectIdentifier.init), before.map(ObjectIdentifier.init), "the same views")
        XCTAssertTrue(after.contains { $0.title.stringValue == "Sunday Evening" }, "\(after.map(\.title.stringValue))")
        XCTAssertFalse(after.contains { $0.title.stringValue == "Sunday Night" })
    }

    func test_theColumnUpdatedInPlaceEqualsTheColumnBuiltFresh() throws {
        let rig = try Rig()
        // Open and close playlists, search the library and clear it, open a folder, browse a list, go into edit mode
        // and back: rows come and go and change their shape.
        let sunday = "b1a70000-0000-4000-8000-000000000001"
        let night = "b1a70000-0000-4000-8000-000000000010"
        rig.model.choose(playlist: night, option: false)
        rig.model.choose(playlist: sunday, option: true)
        rig.model.search(library: "faith")
        rig.model.search(library: "")
        rig.model.toggle(folder: "Hymns")
        rig.model.browse(.list("a9f00000-0000-4000-8000-000000000007"))
        rig.view.enterEdit()
        rig.view.layoutSubtreeIfNeeded()
        compare(rig)
        rig.view.leaveEdit()
        rig.view.layoutSubtreeIfNeeded()
        compare(rig)
    }

    private func compare(_ rig: Rig, file: StaticString = #filePath, line: UInt = #line) {
        let shown = rig.view.left
        let fresh = LeftColumnView(model: rig.model)
        fresh.tab = shown.tab
        fresh.frame = shown.frame
        fresh.refresh()
        fresh.layoutSubtreeIfNeeded()
        // Out of any window, a list measures its rows before its scroll view has sized it: a second pass, as the
        // window's next one would give it.
        fresh.playlists.needsLayout = true
        fresh.library.needsLayout = true
        fresh.layoutSubtreeIfNeeded()
        XCTAssertEqual(described(shown.playlists), described(fresh.playlists), "the playlists, in place and fresh", file: file, line: line)
        XCTAssertEqual(described(shown.library), described(fresh.library), "the library, in place and fresh", file: file, line: line)
        XCTAssertEqual(shown.playlists.rows.map { $0.accessibilityLabel() }, fresh.playlists.rows.map { $0.accessibilityLabel() }, file: file, line: line)
        XCTAssertEqual(shown.library.rows.map { $0.accessibilityLabel() }, fresh.library.rows.map { $0.accessibilityLabel() }, file: file, line: line)
    }
}
