import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §18 as corrected 2026-12-05 (Area 20), "The grid in place", on a
/// long playlist (the UI benchmark's long Sunday, behind the headless
/// engine's own API): "a fire updates exactly the cells whose live or armed
/// state changed, and every other cell and header stays the same view,
/// untouched; a `thumbnails` event updates its one cell; a `channels` event
/// touches no cell; a list's edit touches only that list's cells and its
/// header; a cell keeps its picture, its keyboard focus and its drop note
/// across updates; and the grid updated in place equals the same grid built
/// fresh after every kind of change".
@MainActor
final class GridInPlaceTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// One cell as the grid shows it: which view, where it belongs, and what it shows.
    private struct Shown: Equatable {
        var view: ObjectIdentifier
        var key: String
        var cell: CueCell
    }

    private func key(_ section: GridSection) -> String { section.itemUuid ?? section.listUuid ?? section.title }

    private func cells(_ bench: Bench) -> [Shown] {
        bench.view.grid.document.cells.map { Shown(view: ObjectIdentifier($0), key: key($0.section) + "/" + $0.cell.uuid, cell: $0.cell) }
    }

    private func headers(_ bench: Bench) -> [(view: ObjectIdentifier, key: String)] {
        bench.view.grid.document.headers.map { (ObjectIdentifier($0.view), key($0.section)) }
    }

    private func live(_ bench: Bench) throws -> Bench {
        try bench.goLive()
        bench.view.layoutSubtreeIfNeeded()
        return bench
    }

    // MARK: - A fire, a thumbnail, a channel update, an edit

    func test_aFireUpdatesOnlyTheCellsWhoseLiveOrArmedStateChanged() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        let before = cells(bench)
        let headersBefore = headers(bench)
        bench.model.send(Actions.next())
        bench.settle()
        let after = cells(bench)
        XCTAssertEqual(after.map(\.key), before.map(\.key), "the same cells, in the same order")
        XCTAssertEqual(after.map(\.view), before.map(\.view), "every cell is the same view")
        XCTAssertEqual(headers(bench).map(\.view), headersBefore.map(\.view), "every header is the same view")
        let moved = zip(before, after).filter { $0.cell.isLive != $1.cell.isLive || $0.cell.isArmed != $1.cell.isArmed }.map(\.1.key)
        let changed = zip(before, after).filter { $0.cell != $1.cell }.map(\.1.key)
        XCTAssertFalse(moved.isEmpty, "the live cue moved")
        XCTAssertEqual(changed, moved, "only the cells whose live or armed state changed")
    }

    func test_aThumbnailUpdatesItsOneCell() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        let before = cells(bench)
        let target = try XCTUnwrap(bench.view.grid.document.cells.first { $0.section.listUuid == bench.engine.sunday.lists[6] && !$0.cell.isLive })
        let file = LongSunday.thumbnailPath(cue: target.cell.uuid, version: 41)
        try LongSunday.png(width: 320, height: 180, seed: 41).write(to: bench.engine.sunday.machineRoot.appendingPathComponent(file))
        let event = Incoming.event(topic: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(107),
                                                         "listUuid": .string(bench.engine.sunday.lists[6]), "cue": .string(target.cell.uuid),
                                                         "file": .string(file)])
        bench.warm([event])
        bench.session?.receive(event)
        bench.view.layoutSubtreeIfNeeded()
        let after = cells(bench)
        XCTAssertEqual(after.map(\.view), before.map(\.view), "every cell is the same view")
        let changed = zip(before, after).filter { $0.cell != $1.cell }.map(\.1.cell.uuid)
        XCTAssertEqual(changed, [target.cell.uuid], "its one cell")
        XCTAssertEqual(after.first { $0.cell.uuid == target.cell.uuid }?.cell.thumbnail, file)
    }

    func test_aChannelsEventTouchesNoCell() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        bench.captureSecond()
        let channels = bench.captured.filter { $0.topic == "channels" }
        XCTAssertFalse(channels.isEmpty, "a clip plays, so a second sends its channel's position")
        let before = cells(bench)
        for message in channels { bench.session?.receive(message.incoming) }
        bench.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(cells(bench), before, "the same views, showing the same")
    }

    func test_aListsEditTouchesOnlyThatListsCellsAndHeader() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        let edited = bench.engine.sunday.lists[10]
        let before = cells(bench)
        let headersBefore = headers(bench)
        bench.model.send(try bench.labelEdit(list: 10, cue: 3))
        bench.settle()
        let after = cells(bench)
        XCTAssertEqual(after.map(\.key), before.map(\.key))
        for (old, new) in zip(before, after) where !new.key.contains(edited) && !(bench.view.grid.document.cells.first { ObjectIdentifier($0) == new.view }?.section.listUuid == edited) {
            XCTAssertEqual(new, old, "\(new.key): another list's cell is the same view, showing the same")
        }
        let otherHeaders = zip(headersBefore, headers(bench)).filter { pair in
            bench.view.grid.document.headers.first { ObjectIdentifier($0.view) == pair.1.view }?.section.listUuid != edited
        }
        XCTAssertTrue(otherHeaders.allSatisfy { $0.0.view == $0.1.view }, "every other header is the same view")
        let label = try XCTUnwrap(bench.view.grid.document.cells.first { $0.section.listUuid == edited && $0.cell.number == 4 })
        XCTAssertTrue(label.cell.label.hasPrefix("Words "), "the edited cue shows its new label")
        XCTAssertTrue(label.labelWords.hasPrefix("Words "))
    }

    // MARK: - What a cell keeps

    func test_aCellKeepsItsPictureFocusAndDropNoteAcrossUpdates() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        let grid = bench.view.grid
        // Its keyboard focus.
        let focusedCell = try XCTUnwrap(grid.document.cells.first { $0.section.listUuid == bench.engine.sunday.lists[1] })
        XCTAssertTrue(bench.window.window.makeFirstResponder(grid))
        let focusKey = "c:" + key(focusedCell.section) + "/" + focusedCell.cell.uuid
        grid.focus.focus(focusKey)
        // Its drop note: several files let go on a cue are refused there, and the cell says so for a few seconds.
        let noted = try XCTUnwrap(grid.document.cells.first { $0.section.listUuid == bench.engine.sunday.lists[2] })
        XCTAssertTrue(noted.accept(.files(["/x/a.mov", "/x/b.mov"])))
        XCTAssertFalse(noted.dropNote.text.isEmpty)
        let note = noted.dropNote.text
        // Its picture: a new version of a thumbnail on its way, not yet read.
        let pictured = try XCTUnwrap(grid.document.cells.first { $0.section.listUuid == bench.engine.sunday.lists[4] })
        let image = pictured.shownPicture
        XCTAssertNotNil(image, "the long Sunday has a thumbnail for every cue")

        bench.model.send(Actions.next())
        bench.settle()
        let file = LongSunday.thumbnailPath(cue: pictured.cell.uuid, version: 77)
        bench.session?.receive(.event(topic: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(105),
                                                            "listUuid": .string(bench.engine.sunday.lists[4]), "cue": .string(pictured.cell.uuid),
                                                            "file": .string(file)]))
        bench.view.layoutSubtreeIfNeeded()

        XCTAssertTrue(grid.focus.focused?.view === focusedCell, "the focus stays on the same cell")
        XCTAssertEqual(grid.focus.key, focusKey)
        XCTAssertTrue(grid.document.cells.contains { $0 === noted }, "the noted cell is the same view")
        XCTAssertEqual(noted.dropNote.text, note, "and still says why nothing was written")
        let now = try XCTUnwrap(grid.document.cells.first { $0.cell.uuid == pictured.cell.uuid && $0.section.listUuid == pictured.section.listUuid })
        XCTAssertTrue(now === pictured, "the pictured cell is the same view")
        XCTAssertEqual(now.cell.thumbnail, file, "it names the new file")
        XCTAssertTrue(now.shownPicture === image, "and keeps its picture until the new one is read")
    }

    // MARK: - Edit mode's hidden grid (Spec 11 §13 as corrected 2026-12-05, Area 20)

    /// "While edit mode is open the show grid it hides isn't refreshed, and it is refreshed once on the way back, then
    /// equal to the same grid built fresh."
    func test_theHiddenGridIsLeftAloneInEditModeAndRefreshedOnTheWayBack() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        bench.enterEdit(.cues)
        bench.settle()
        let hidden = cells(bench)
        let note = "Lights to amber " + UUID().uuidString.prefix(4)
        bench.model.editing.setNote(note)
        bench.settle()
        bench.model.send(Actions.next())
        bench.settle()
        XCTAssertEqual(cells(bench), hidden, "the hidden grid's cells are the same views, showing what they showed")
        bench.leaveEdit()
        bench.settle()
        XCTAssertTrue(bench.view.grid.document.cells.contains { $0.cell.note == note }, "on the way back it shows the edit")
        XCTAssertTrue(bench.view.grid.document.cells.contains { $0.cell.isLive }, "and the live cue")
        assertSameAsFresh(bench, "back from edit mode")
    }

    // MARK: - In place equals fresh

    /// What a view shows, as text: its class, frame and visibility, and what a label, a picture or a tag holds, down its tree.
    private func describe(_ view: NSView, depth: Int = 0) -> String {
        var line = String(repeating: " ", count: depth) + String(describing: type(of: view))
        line += " \(Int(view.frame.minX)),\(Int(view.frame.minY)) \(Int(view.frame.width))x\(Int(view.frame.height))"
        if view.isHidden { line += " hidden" }
        if view.alphaValue < 1 { line += " alpha \(view.alphaValue)" }
        if let field = view as? NSTextField { line += " \"\(field.stringValue)\"" }
        if let picture = view as? NSImageView { line += picture.image == nil ? " no image" : " image" }
        if let surface = view as? Surface {
            line += " fill \(surface.fill?.description ?? "-") outline \(surface.outline?.description ?? "-") \(surface.outlineWidth)"
        }
        if let tip = view.toolTip { line += " tip \"\(tip)\"" }
        // A cue cell draws its words, chips and tags itself (Area 20): what it draws, as it says it.
        if let cell = view as? CueCellView {
            line += " draws \"\(cell.labelWords)\" \"\(cell.triggerWords)\" chips \(cell.chipPlaces.map(\.words)) at \(cell.chipPlaces.map { Int($0.rect.minX) })"
            line += " tags \(cell.shownTags) picture \(cell.shownPicture != nil) help \"\(cell.help(at: NSPoint(x: 2, y: 2)) ?? "")\""
            // Area 24 — which picture, where it is, and the line's "+N".
            line += " file \(cell.shownFile ?? "-") changes \(cell.showsChangesOnlyPicture) at \(Int(cell.pictureRect.width))x\(Int(cell.pictureRect.height))"
            line += " more \(cell.morePlace.map { "\($0.text) at \(Int($0.rect.minX))" } ?? "-")"
        }
        if let words = view.accessibilityLabel(), !words.isEmpty { line += " says \"\(words)\"" }
        return ([line] + view.subviews.map { describe($0, depth: depth + 1) }).joined(separator: "\n")
    }

    /// The grid as built fresh from the model as it stands, beside the one updated in place.
    private func assertSameAsFresh(_ bench: Bench, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        bench.view.layoutSubtreeIfNeeded()
        let fresh = GridView(model: bench.model)
        fresh.machineRoot = bench.view.machineRoot
        fresh.frame = bench.view.grid.frame
        fresh.refresh()
        fresh.layoutSubtreeIfNeeded()
        fresh.document.arrange(width: bench.view.grid.document.frame.width)
        let shown = describe(bench.view.grid.document)
        let built = describe(fresh.document)
        if shown != built {
            let a = shown.split(separator: "\n"), b = built.split(separator: "\n")
            let first = (0..<min(a.count, b.count)).first { a[$0] != b[$0] } ?? min(a.count, b.count)
            XCTFail("\(what): the grid in place differs from the one built fresh at line \(first):\n  in place: \(first < a.count ? a[first] : "—")\n  fresh:    \(first < b.count ? b[first] : "—")",
                    file: file, line: line)
        }
    }

    func test_theGridUpdatedInPlaceEqualsTheGridBuiltFresh() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        assertSameAsFresh(bench, "live")
        bench.model.send(Actions.next())
        bench.settle()
        assertSameAsFresh(bench, "a fire")
        bench.model.choose(playlist: LongSunday.sundayNight, option: false)
        bench.settle()
        assertSameAsFresh(bench, "browsing another playlist")
        bench.model.choose(playlist: LongSunday.sunday, option: false)
        bench.settle()
        assertSameAsFresh(bench, "browsing back")
        bench.model.search(grid: "river")
        bench.settle()
        assertSameAsFresh(bench, "a search")
        bench.model.search(grid: "")
        bench.settle()
        assertSameAsFresh(bench, "the search cleared")
        bench.model.change { $0.showsNotes.toggle() }
        bench.settle()
        assertSameAsFresh(bench, "notes shown")
        bench.model.change { $0.showsThumbnails.toggle() }
        bench.settle()
        assertSameAsFresh(bench, "compact")
        bench.model.change { $0.showsThumbnails.toggle() }
        bench.model.change { $0.showsNotes.toggle() }
        bench.settle()
        bench.model.send(try bench.labelEdit(list: 3, cue: 2))
        bench.settle()
        assertSameAsFresh(bench, "an edit of the live list")
        // The live item removed from the playlist: its list stays at its place, "Removed: finishing" (Spec 7 §4).
        let liveItem = try XCTUnwrap(bench.model.grid.sections.first { $0.isLive }?.itemUuid.flatMap(UUID.init(uuidString:)))
        let playlist = try XCTUnwrap(UUID(uuidString: LongSunday.sunday))
        bench.model.send(Edits.remove(item: liveItem, from: playlist))
        bench.settle()
        XCTAssertTrue(bench.model.grid.sections.contains { $0.isRemoved }, "the removed live item stays, finishing")
        assertSameAsFresh(bench, "the live item removed")
    }

    // MARK: - The cells' size and Changes Only (Area 24)

    /// Spec 10 §18 as corrected 2026-12-06 (Area 24) — "a step of the size places every cell again and makes none
    /// again, a setting the cells don't draw makes none again, and the grid in place equals the grid built fresh at
    /// another size and with Changes Only".
    func test_aStepOfTheSizePlacesEveryCellAgainAndMakesNoneAgain() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        // The hosted runner's screen holds the window narrower than 1440 points: the columns at their least give the grid
        // room for a step, and the step is to 320 where two cells of 320 fit a row, to 180 where they don't.
        bench.model.resize {
            $0.leftColumnWidth = ViewSettings.leftWidth.min
            $0.rightColumnWidth = ViewSettings.rightWidth.min
        }
        bench.settle()
        let step = bench.model.largestCueWidth >= 320 ? 320 : CueTileSize.least
        XCTAssertNotEqual(bench.model.shownCueWidth, step, "the grid has room for a step: \(bench.model.largestCueWidth) at most")
        let before = cells(bench)
        let builds = bench.model.gridBuilds
        let placements = bench.view.grid.document.placements
        bench.model.setCueWidth(step)
        bench.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(cells(bench).map(\.view), before.map(\.view), "every cell is the same view")
        XCTAssertEqual(cells(bench), before, "showing the same")
        XCTAssertEqual(bench.model.gridBuilds, builds, "nothing is built again")
        XCTAssertEqual(bench.view.grid.document.placements, placements + 1, "every cell is placed again, once")
        XCTAssertTrue(bench.view.grid.document.cells.allSatisfy { $0.frame.width == CGFloat(step) })
        XCTAssertEqual(bench.view.grid.size.doubleValue, step, "the slider follows")
        assertSameAsFresh(bench, "at \(step) points")
        // Steps that keep the size place nothing.
        bench.model.setCueWidth(step)
        bench.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(bench.view.grid.document.placements, placements + 1)

        // A setting the cells don't draw makes none again.
        bench.model.change { $0.multiviewer.toggle() }
        bench.settle()
        XCTAssertEqual(cells(bench).map(\.view), before.map(\.view), "the multiviewer is no cell's")

        // Changes Only: every cell shows the changes-only kind, in place.
        bench.model.change { $0.changesOnly = true }
        bench.settle()
        XCTAssertEqual(cells(bench).map(\.view), before.map(\.view), "Changes Only makes no cell again")
        XCTAssertTrue(bench.view.grid.document.cells.allSatisfy(\.showsChangesOnlyPicture))
        assertSameAsFresh(bench, "Changes Only at \(step) points")
        bench.model.setCueWidth(CueTileSize.standard)
        bench.view.layoutSubtreeIfNeeded()
        assertSameAsFresh(bench, "Changes Only at 212 points, or two a row")
        bench.model.setCueWidth(180)
        bench.view.layoutSubtreeIfNeeded()
        assertSameAsFresh(bench, "Changes Only at 180 points")
        // Compact, which the cells draw, makes them again, and shows no changes-only picture.
        bench.model.change { $0.showsThumbnails = false }
        bench.settle()
        XCTAssertFalse(bench.view.grid.document.cells.contains(where: \.showsChangesOnlyPicture))
        assertSameAsFresh(bench, "Compact at 180 points")
        bench.model.change { $0.showsThumbnails = true }
        bench.model.change { $0.changesOnly = false }
        bench.model.setCueWidth(CueTileSize.ceiling)
        bench.settle()
        assertSameAsFresh(bench, "back to full pictures at the largest size, two a row")
        XCTAssertEqual(bench.model.settings.cueWidth, bench.model.largestCueWidth)
    }

    /// A changes-only thumbnail's event updates its one cell's changes-only file, and leaves the full one as it was.
    func test_aChangesOnlyThumbnailUpdatesItsOneCell() throws {
        let bench = try live(try Bench(counts: LongSunday.long))
        defer { bench.stop() }
        bench.model.change { $0.changesOnly = true }
        bench.settle()
        let before = cells(bench)
        let target = try XCTUnwrap(bench.view.grid.document.cells.first { $0.section.listUuid == bench.engine.sunday.lists[6] && !$0.cell.isLive })
        let file = LongSunday.thumbnailPath(cue: target.cell.uuid, version: 43)
        try LongSunday.png(width: 320, height: 180, seed: 43).write(to: bench.engine.sunday.machineRoot.appendingPathComponent(file))
        let event = Incoming.event(topic: "thumbnails", ["topic": .string("thumbnails"), "stack": .number(1), "list": .number(107),
                                                         "listUuid": .string(bench.engine.sunday.lists[6]), "cue": .string(target.cell.uuid),
                                                         "file": .string(file), "changes": .bool(true)])
        bench.warm([event])
        bench.session?.receive(event)
        bench.view.layoutSubtreeIfNeeded()
        let after = cells(bench)
        XCTAssertEqual(after.map(\.view), before.map(\.view), "every cell is the same view")
        XCTAssertEqual(zip(before, after).filter { $0.cell != $1.cell }.map(\.1.cell.uuid), [target.cell.uuid], "its one cell")
        let updated = try XCTUnwrap(after.first { $0.cell.uuid == target.cell.uuid }?.cell)
        XCTAssertEqual(updated.changesThumbnail, file)
        XCTAssertEqual(updated.thumbnail, before.first { $0.cell.uuid == target.cell.uuid }?.cell.thumbnail, "the full one as it was")
        XCTAssertEqual(target.shownFile, file, "and the cell shows it")
    }
}
