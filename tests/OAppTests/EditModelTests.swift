import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 11 §13, "Area 14, the frame" and "the Cues page" — edit mode's model
/// over a store fed the engine's recorded answers: the ways in and out, the
/// lock, the Browser's choice, Fire, the Preview's picture, and each
/// control's edit with what comes back.
@MainActor
final class EditModelTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    private func notes(_ rig: Rig) -> () -> [[String: JSONValue]] {
        final class Box { var notes: [[String: JSONValue]] = [] }
        let box = Box()
        rig.model.note = { fields, _ in box.notes.append(fields) }
        return { box.notes }
    }

    private func ok(_ rig: Rig, _ index: Int? = nil, warnings: [String] = []) {
        rig.answers[index ?? rig.answers.count - 1](.result(CommandOutcome(kind: .ok, warnings: warnings)))
    }

    private var edit: (Rig) -> EditModel { { $0.model.editing } }

    // MARK: - Opening it (Spec 11 §2)

    func test_modeEditOpensTheLastPageOnWhatShowModeHadInHand() throws {
        let rig = try Rig()
        let noted = notes(rig)
        XCTAssertEqual(rig.model.mode, .show)
        XCTAssertNil(rig.model.editing.cannotOpen)
        XCTAssertTrue(rig.model.editing.open())
        XCTAssertEqual(rig.model.mode, .edit)
        // "the list the grid browses, from its playlist ..., and the selected cue, else the live cue if it is in that list".
        let editing = rig.model.editing
        XCTAssertEqual(editing.page, .cues)
        XCTAssertEqual(editing.source, .playlist(Recorded.sunday))
        XCTAssertEqual(editing.listUuid, Recorded.list42)
        XCTAssertEqual(editing.grid.title, "Great Is Thy Faithfulness")
        XCTAssertEqual(editing.grid.headers.map(\.isLive), [true, false, false, false])
        XCTAssertEqual(editing.selection.ordered(in: Recorded.cues42), [Recorded.cues42[0]], "the live cue")
        // The row is the text channel's, where a song is mostly edited.
        XCTAssertEqual(editing.selection.row, .channel(2))
        // "The app notes `editMode` with `on` true when edit mode opens".
        XCTAssertEqual(noted().last, ["event": .string("editMode"), "on": .bool(true)])
        XCTAssertTrue(rig.changes.last?.contains(.layout) ?? false, "the window lays itself out again")
        XCTAssertTrue(rig.sent.isEmpty, "opening sends no command")
        // The crumb: "where the list came from and its title".
        XCTAssertEqual(editing.crumb, EditCrumb(source: "Sunday", title: "Great Is Thy Faithfulness"))
    }

    func test_editCueOpensTheCuesPageOnThatCue() throws {
        let rig = try Rig()
        rig.model.browse(.list(Recorded.list7))
        let (cell, section) = rig.cell(0, 2)
        rig.model.settings.editPage = .stacks
        // "a double-click on a cue that isn't a text cue, or Edit Cue in a cue's menu, opens the Cues page on that cue".
        XCTAssertTrue(rig.model.editing.open(cue: cell, in: section))
        let editing = rig.model.editing
        XCTAssertEqual(editing.page, .cues)
        XCTAssertEqual(editing.source, .list(Recorded.list7))
        XCTAssertEqual(editing.selectedCues.map(\.label), ["Out"])
        XCTAssertEqual(editing.crumb, EditCrumb(source: nil, title: "Doxology"), "from the Library window")
        XCTAssertTrue(rig.held.last?.contains(Recorded.list7) ?? false)
    }

    func test_withNothingInHandThePageOpensOnWhatViewSettingsRemember() throws {
        let rig = try Rig(connected: false)
        rig.model.settings.editList = Recorded.list7
        rig.model.settings.editCue = "66ff0000-0000-4000-8000-000000000002"
        rig.model.settings.editChannel = 1
        rig.store.connected(Hello.test())
        rig.store.apply(catalog: try RecordedAPI.load("catalog"))
        rig.store.apply(media: try RecordedAPI.load("media"))
        rig.store.apply(list: try RecordedAPI.load("list-7"))
        XCTAssertTrue(rig.model.editing.open())
        XCTAssertEqual(rig.model.editing.source, .list(Recorded.list7))
        XCTAssertEqual(rig.model.editing.selectedCues.map(\.label), ["Verse"])
        XCTAssertEqual(rig.model.editing.selection.row, .channel(1))
    }

    // MARK: - Leaving it (Spec 11 §2)

    func test_leavingReturnsTheGridToWhereTheListCameFromOnTheSelectedCueAndFiresNothing() throws {
        let rig = try Rig()
        let noted = notes(rig)
        var revealed: [String] = []
        rig.model.onRevealCue = { _, list, cue in revealed.append(list + "/" + cue) }
        rig.model.editing.open()
        rig.model.editing.choose(list: Recorded.list7, from: .list(Recorded.list7), item: nil)
        rig.model.editing.click(cue: 1, row: .header)
        XCTAssertTrue(rig.model.editing.leave())
        XCTAssertEqual(rig.model.mode, .show)
        XCTAssertEqual(rig.model.browse.shown, .list(Recorded.list7), "the grid browses where its list came from")
        XCTAssertEqual(revealed, [Recorded.list7 + "/66ff0000-0000-4000-8000-000000000002"], "and scrolls to it")
        XCTAssertTrue(rig.sent.isEmpty, "firing nothing")
        XCTAssertEqual(noted().last, ["event": .string("editMode"), "on": .bool(false)])
    }

    func test_aRefusedCommitKeepsEditModeUntilASecondTry() throws {
        let rig = try Rig()
        rig.model.editing.open()
        // "If the engine refuses that commit, edit mode stays on the field with the reason, and a second try leaves without it."
        XCTAssertFalse(rig.model.editing.leave(committing: { false }))
        XCTAssertEqual(rig.model.mode, .edit)
        XCTAssertTrue(rig.model.editing.leave(committing: { false }))
        XCTAssertEqual(rig.model.mode, .show)
        // A field that commits lets the first try through, and the count starts again each time.
        rig.model.editing.open()
        XCTAssertFalse(rig.model.editing.leave(committing: { false }))
        rig.model.editing.click(cue: 2, row: .header)
        XCTAssertFalse(rig.model.editing.leave(committing: { false }), "something else was done since: this is a first try again")
        XCTAssertTrue(rig.model.editing.leave(committing: { true }))
    }

    func test_leavingWaitsForTheEnginesAnswerToAnEditAndStaysWhenItIsRefused() throws {
        let rig = try Rig()
        rig.model.editing.open()
        // A field committed on the way out: its edit is with the engine. Applied, edit mode leaves.
        rig.model.editing.setLabel("Opening")
        XCTAssertFalse(rig.model.editing.leave(), "it waits for the answer")
        XCTAssertEqual(rig.model.mode, .edit)
        ok(rig)
        XCTAssertEqual(rig.model.mode, .show)
        // Refused, "edit mode stays on the field with the reason, and a second try leaves without it".
        rig.model.editing.open()
        rig.model.editing.setLabel("Again")
        XCTAssertFalse(rig.model.editing.leave())
        rig.answers[rig.answers.count - 1](.result(CommandOutcome(kind: .rejected, rejection: EngineRejection(code: "readOnlyLibrary", message: "no"))))
        XCTAssertEqual(rig.model.mode, .edit)
        XCTAssertEqual(rig.model.editing.notice, .rejected(EngineRejection(code: "readOnlyLibrary", message: "no")))
        XCTAssertTrue(rig.model.editing.leave())
        XCTAssertEqual(rig.model.mode, .show)
        // An edit the engine never answers doesn't hold the operator: the second try leaves.
        rig.model.editing.open()
        rig.model.editing.setLabel("Once more")
        XCTAssertFalse(rig.model.editing.leave())
        XCTAssertTrue(rig.model.editing.leave())
    }

    // MARK: - What is live (Spec 11 §2)

    func test_theThreeCuesAfterTheLiveCueShowAtOnceWhereAnOutputLooksAhead() throws {
        // "the three cues after the live cue, in playlist order; near a song's end they are the next song's first cues".
        XCTAssertEqual(EditOnAir.lookahead(isLive: true, isNext: false, liveIndex: 0, liveCount: 4), 1..<4)
        XCTAssertEqual(EditOnAir.lookahead(isLive: false, isNext: true, liveIndex: 2, liveCount: 4), 0..<2, "one cue is left of the live song")
        XCTAssertEqual(EditOnAir.lookahead(isLive: false, isNext: true, liveIndex: 0, liveCount: 4), 0..<0, "three are left: none of the next song's")
        XCTAssertEqual(EditOnAir.lookahead(isLive: false, isNext: false, liveIndex: 3, liveCount: 4), 0..<0)
        XCTAssertEqual(EditOnAir.lookahead(isLive: true, isNext: false, liveIndex: nil, liveCount: 0), 0..<0, "nothing is live")
        // The fixture's Preset 1 draws the next cue's text on stack 2, the confidence stack; output 1 shows stack 1.
        let catalog = try Recorded.catalog()
        let main = OutputDot(number: 1, label: "Main", stack: 1, state: .presenting, isBlackedOut: false)
        XCTAssertEqual(EditOnAir.lookaheadOutputs(catalog: catalog, dots: [main]), [])
        var confidence = OutputDot(number: 2, label: "Confidence", stack: 2, state: .presenting, isBlackedOut: false)
        XCTAssertEqual(EditOnAir.lookaheadOutputs(catalog: catalog, dots: [main, confidence]), [2])
        confidence.state = .lost
        XCTAssertEqual(EditOnAir.lookaheadOutputs(catalog: catalog, dots: [main, confidence]), [], "an output that isn't presenting shows nothing")
    }

    func test_theFirstEditToACueTheConfidenceScreenShowsSaysWhereItIsOnAir() throws {
        let rig = try Rig()
        // Output 1 switches to the confidence stack, whose layout draws the next cue's text.
        var output = try XCTUnwrap(try RecordedAPI.load("state").items("events")?.compactMap(\.objectValue).first { $0.text("topic") == "outputs" && $0["output"] != nil })
        output["stack"] = .number(2)
        rig.store.apply(event: "outputs", output, now: rig.clock.now)
        rig.model.editing.open()
        // The live cue itself shows its edit "at the cue's next fire (L3)": no note.
        rig.model.editing.setLabel("Opening")
        XCTAssertNil(rig.model.editing.notice)
        // Cue 2 is one of the three after it: "On air on outputs 1 and 2: this shows at once."
        rig.model.editing.click(cue: 1, row: .channel(2))
        rig.model.editing.setLabel("Next up")
        XCTAssertEqual(rig.model.editing.notice, .onAir(outputs: [1]))
        rig.model.editing.setNote("again")
        XCTAssertNil(rig.model.editing.notice, "only the first edit in a run says so")
        // A list that isn't live says nothing.
        rig.model.editing.choose(list: Recorded.list7, from: .list(Recorded.list7), item: nil)
        rig.model.editing.click(cue: 1, row: .header)
        rig.model.editing.setLabel("Elsewhere")
        XCTAssertNil(rig.model.editing.notice)
    }

    // MARK: - The lock (Spec 11 §2)

    func test_theLockDisablesEveryWayInAndClosesEditMode() throws {
        let rig = try Rig()
        var locked = 0
        rig.model.editing.onLocked = { locked += 1 }
        rig.model.editing.open()
        var engine = try RecordedAPI.event("engine")
        engine["lock"] = .bool(true)
        rig.store.apply(event: "engine", engine, now: rig.clock.now)
        // "When it comes on from elsewhere, edit mode closes to show mode on the same cue, and an open field's unsent text is offered".
        XCTAssertEqual(rig.model.mode, .show)
        XCTAssertEqual(locked, 1)
        // "While operator lock is on, Mode ▸ Edit, Edit in the top bar and every entry above are disabled with the reason".
        XCTAssertEqual(rig.model.editing.cannotOpen, .locked)
        XCTAssertFalse(rig.model.editing.open())
        let (cell, section) = rig.cell(1, 1)
        XCTAssertFalse(rig.model.editing.open(cue: cell, in: section))
        XCTAssertFalse(rig.model.editing.open(page: .stacks))
        XCTAssertEqual(rig.model.mode, .show)
    }

    // MARK: - The pages and the Browser (Spec 11 §2)

    func test_thePagePickerPicksThePages() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.show(page: .stacks)
        XCTAssertEqual(rig.model.editing.page, .stacks)
        XCTAssertEqual(rig.model.settings.editPage, .stacks, "kept for the next time")
        // The Text page, on the list the Cues page edits (Spec 11 §2: "The Cues and Text pages keep the Browser,
        // since they edit the list it picks").
        rig.model.editing.show(page: .text)
        XCTAssertEqual(rig.model.editing.page, .text)
        XCTAssertEqual(rig.model.editing.text.document.listUuid, Recorded.list42)
        XCTAssertEqual(rig.model.editing.text.document.chunks.count, 4)
        rig.model.editing.show(page: .stacks)
        // A page opened from show mode opens edit mode on it.
        rig.model.editing.leave()
        XCTAssertTrue(rig.model.editing.open(page: .objects))
        XCTAssertEqual(rig.model.mode, .edit)
        XCTAssertEqual(rig.model.editing.page, .objects)
    }

    func test_aListChosenInTheBrowserBecomesTheCuesPagesAndADoubleClickOpensThatPage() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.show(page: .channels)
        // "A click on a linked item or on a library list makes it the list the Cues and Text pages edit".
        rig.model.editing.choose(list: Recorded.list7, from: .list(Recorded.list7), item: nil)
        XCTAssertEqual(rig.model.editing.page, .channels, "the page in view stays")
        XCTAssertEqual(rig.model.editing.listUuid, Recorded.list7)
        XCTAssertEqual(rig.model.editing.selectedCues.map(\.label), ["Verse"], "its first cue")
        XCTAssertTrue(rig.held.last?.contains(Recorded.list7) ?? false, "the app holds the list")
        // "a double-click opens the Cues page on it from any page".
        rig.model.editing.choose(list: Recorded.list42, from: .playlist(Recorded.sundayNight), item: nil, opening: true)
        XCTAssertEqual(rig.model.editing.page, .cues)
        XCTAssertEqual(rig.model.editing.source, .playlist(Recorded.sundayNight))
        XCTAssertEqual(rig.model.editing.crumb, EditCrumb(source: "Sunday Night", title: "Great Is Thy Faithfulness"))
        // The Browser's tab and the media view are kept.
        rig.model.editing.show(tab: .media)
        rig.model.editing.show(mediaView: .list)
        XCTAssertEqual(rig.model.settings.browserTab, .media)
        XCTAssertEqual(rig.model.settings.mediaView, .list)
    }

    func test_theSelectionTheFoldsAndTheZoomAreKept() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.click(cue: 2, row: .channel(1))
        XCTAssertEqual(rig.model.settings.editList, Recorded.list42)
        XCTAssertEqual(rig.model.settings.editPlaylist, Recorded.sunday)
        XCTAssertEqual(rig.model.settings.editCue, Recorded.cues42[2])
        XCTAssertEqual(rig.model.settings.editChannel, 1)
        // ⇧ and ⌘, and the arrows.
        rig.model.editing.click(cue: 3, row: .channel(1), shift: true)
        XCTAssertEqual(rig.model.editing.selectedCues.count, 2)
        rig.model.editing.move(.left, extend: false)
        XCTAssertEqual(rig.model.editing.selectedCues.map { $0.uuid.uuidString.lowercased() }, [Recorded.cues42[2]])
        rig.model.editing.move(.up, extend: false)
        XCTAssertEqual(rig.model.editing.selection.row, .header)
        // "a row the operator folds or opens stays so".
        XCTAssertEqual(rig.model.editing.grid.rows.map(\.isFolded), [false, false, true])
        rig.model.editing.toggleFold(row: 2)
        rig.model.editing.toggleFold(row: 0)
        XCTAssertEqual(rig.model.editing.grid.rows.map(\.isFolded), [true, false, false])
        XCTAssertEqual(rig.model.settings.foldedRows, [1: true, 3: false])
        // The zoom, by slider and by pinch.
        rig.changes = []
        rig.model.editing.zoom(to: 80)
        XCTAssertEqual(rig.model.settings.gridZoom, 80)
        rig.model.editing.pinch(by: 10)
        XCTAssertEqual(rig.model.settings.gridZoom, 480)
        // Area 20 — "zoom and dividers redraw only what they move": the grid and its slider, nothing else of edit mode.
        XCTAssertEqual(rig.changes, [[.gridZoom], [.gridZoom]])
    }

    // MARK: - The Stacks page (Spec 11 §6)

    /// The last command sent, a render query's empty entry aside; and how many were.
    private func last(_ rig: Rig) -> [String]? { rig.commands.last { !$0.isEmpty } }
    private func count(_ rig: Rig) -> Int { rig.commands.filter { !$0.isEmpty }.count }

    /// "a click on a stack selects that stack"; "A click on an output selects the stack it shows"; the slots' moves
    /// counted in the stack's own order; "On a stack an output shows, adding or removing a slot asks first".
    func test_theStacksPageSelectsMovesAndAsksOnAir() throws {
        let rig = try Rig()
        rig.model.editing.open(page: .stacks)
        XCTAssertEqual(rig.model.editing.stackNumber, 1, "the stack output 1 shows")
        XCTAssertEqual(rig.model.editing.outputNumber, 1)
        rig.model.editing.selectStack(2)
        XCTAssertEqual(rig.model.editing.stackNumber, 2)
        XCTAssertEqual(rig.model.settings.editStack, 2, "kept in view.json")
        rig.model.editing.selectOutput(1)
        XCTAssertEqual(rig.model.editing.stackNumber, 1, "the stack the output shows")
        // Stack 1 holds 1 then 2, bottom first; the list shows 2 then 1. Channel 1 dropped above the top row goes to the top.
        rig.model.editing.moveSlot(channel: 1, toRow: 0)
        XCTAssertEqual(last(rig), ["edit stack 1 slot 1 move 1"])
        rig.model.editing.moveSlot(channel: 2, up: false)
        XCTAssertEqual(last(rig), ["edit stack 1 slot 2 move 0"])
        let sent = count(rig)
        rig.model.editing.moveSlot(channel: 2, up: true)
        XCTAssertEqual(count(rig), sent, "already at the top")
        // Stack 1 is on air on output 1: removing a slot asks first, and sends only on yes.
        var asked: [Confirmation] = []
        rig.model.confirm = { confirmation, answer in
            asked.append(confirmation)
            answer(false)
        }
        rig.model.editing.removeSlot(channel: 2)
        XCTAssertEqual(asked, [.slotOnAir(channel: 2, label: "Foreground", outputs: [1], adding: false)])
        XCTAssertEqual(count(rig), sent)
        XCTAssertFalse(rig.model.editing.canAddSlot(channel: 2), "a channel appears once per stack")
        XCTAssertTrue(rig.model.editing.canAddSlot(channel: 3))
        rig.model.confirm = { _, answer in answer(true) }
        rig.model.editing.addSlot(channel: 3, atRow: 0)
        XCTAssertEqual(last(rig), ["edit stack 1 insert slots 2 { \"channel\": 3, \"mute\": false, \"opacity\": 1, \"preset\": null }"])
        // Stack 2 shows on no output: nothing to ask.
        asked = []
        rig.model.editing.selectStack(2)
        rig.model.editing.removeSlot(channel: 3)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(last(rig), ["edit stack 2 slot 3 remove"])
        // The audio routing keeps the numbers this machine has no audio output for.
        rig.model.editing.setAudio(channel: 1, output: 2, on: true)
        XCTAssertEqual(last(rig), ["edit channel 1 audioOutputs [1, 2]"])
        rig.model.editing.renumberStack(to: 1)
        XCTAssertEqual(last(rig), ["edit stack 2 swap 1"], "a taken number swaps")
    }

    /// Spec 11 §6, §7, §8 — Delete "asking first ..., with the counts from `uses`".
    func test_deleteAsksTheEngineWhatRefersToItFirst() throws {
        try CatalogFile.install()
        let rig = try Rig()
        rig.model.editing.open(page: .stacks)
        rig.model.editing.selectStack(2)
        var asked: [Confirmation] = []
        rig.model.confirm = { confirmation, answer in
            asked.append(confirmation)
            answer(true)
        }
        rig.model.editing.deleteStack()
        let query = try XCTUnwrap(rig.sent.last)
        XCTAssertEqual(query.fields["what"], .string("uses"))
        XCTAssertEqual(query.fields["object"], .string("stack"))
        XCTAssertEqual(query.fields["stack"], .number(2))
        rig.answers[rig.answers.count - 1](.answer(["counts": .object(["cues": .number(2), "outputs": .number(0)])]))
        XCTAssertEqual(asked, [.deleteNumbered(name: "2 Confidence", uses: ["cues": 2])])
        XCTAssertEqual(last(rig), ["edit stack 2 delete"])
        XCTAssertEqual(EditWording.words(asked[0], locale: Locale(identifier: "en_US")).body,
                       ["2 cues refer to it. They stay, and the reference report flags them until they’re edited."])
        // Stack 1 is on air: Delete is refused before anything is asked.
        rig.model.editing.selectStack(1)
        let before = rig.sent.count
        rig.model.editing.deleteStack()
        XCTAssertEqual(rig.sent.count, before)
    }

    // MARK: - The channel sheet (Spec 11 §7)

    /// Spec 11 §7 — the form's fields each send an `edit.set`; the number renumbers or swaps, refused on air; the right
    /// column adds the channel at a stack's top or takes it out, asking first on a stack an output shows; New, Duplicate
    /// and Delete.
    func test_theChannelSheetSelectsSetsRenumbersAndAsksOnAir() throws {
        try CatalogFile.install()
        let rig = try Rig()
        XCTAssertTrue(rig.model.editing.open(page: .channels))
        rig.model.editing.selectChannel(3)
        XCTAssertEqual(rig.model.editing.sheetChannel, 3)
        XCTAssertEqual(rig.model.settings.editSheetChannel, 3, "kept in view.json")
        rig.model.editing.setChannel("label", .string("Timer"))
        XCTAssertEqual(last(rig), ["edit channel 3 label \"Timer\""])
        rig.model.editing.setChannelGain(-3.25)
        XCTAssertEqual(last(rig), ["edit channel 3 defaults.gain -3.3"])
        rig.model.editing.setChannelAudio(output: 2, on: true)
        XCTAssertEqual(last(rig), ["edit channel 3 audioOutputs [1, 2]"])
        // The number: a free one renumbers, a taken one swaps; the selection follows when the engine applies it.
        XCTAssertEqual(rig.model.editing.renumbering(to: 7), .renumber(from: 3, to: 7))
        XCTAssertEqual(rig.model.editing.renumbering(to: 2), .onAir, "channel 2 holds the verse's text in stack 1, on output 1")
        rig.model.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(2), "content": .null, "state": .string("empty")], now: rig.model.now)
        XCTAssertEqual(rig.model.editing.renumbering(to: 2), .swap(3, 2), "cleared, it swaps")
        XCTAssertEqual(rig.model.editing.renumbering(to: 3), .nothing)
        rig.model.editing.renumberChannel(to: 7)
        XCTAssertEqual(last(rig), ["edit channel 3 renumber 7"])
        // Stack 1 is on output 1 and doesn't hold channel 3: adding it asks first, and adds it at the top.
        var asked: [Confirmation] = []
        rig.model.confirm = { confirmation, answer in
            asked.append(confirmation)
            answer(true)
        }
        rig.model.editing.addChannel(toStack: 1)
        XCTAssertEqual(asked, [.slotOnAir(channel: 3, label: "Clock", outputs: [1], adding: true)])
        XCTAssertEqual(last(rig), ["edit stack 1 insert slots 2 { \"channel\": 3, \"mute\": false, \"opacity\": 1, \"preset\": null }"])
        // Stack 2 is on no output: nothing to ask.
        asked = []
        rig.model.editing.removeChannel(fromStack: 2)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(last(rig), ["edit stack 2 slot 3 remove"])
        rig.model.editing.newChannel()
        XCTAssertEqual(last(rig), ["edit channel create"])
        rig.model.editing.duplicateChannel()
        XCTAssertEqual(last(rig), ["edit channel 3 duplicate"])
        // Delete asks the engine what refers to it, then asks.
        rig.model.editing.deleteChannel()
        let query = try XCTUnwrap(rig.sent.last)
        XCTAssertEqual(query.fields["what"], .string("uses"))
        XCTAssertEqual(query.fields["channel"], .number(3))
        rig.answers[rig.answers.count - 1](.answer(["counts": .object(["cues": .number(12), "stacks": .number(1)])]))
        XCTAssertEqual(asked, [.deleteNumbered(name: "3 Clock", uses: ["cues": 12, "stacks": 1])])
        XCTAssertEqual(last(rig), ["edit channel 3 delete"])
    }

    // MARK: - The preset editor (Spec 11 §8)

    /// The last query sent of a kind.
    private func query(_ rig: Rig, _ what: String) -> [String: JSONValue]? {
        rig.sent.last { $0.fields["what"] == .string(what) }?.fields
    }

    /// Spec 11 §8 — the canvas is the engine's `render` of the layout with the sample, "the `*` layout at the size of
    /// the stack its picker names (the thumbnail stack at first)", asked for again after each edit; Used by from `uses`;
    /// the fonts from `fonts`.
    func test_thePresetsPageAsksForTheLayoutsPictureUsedByAndTheFonts() throws {
        let rig = try Rig()
        let editing = rig.model.editing
        XCTAssertTrue(editing.open(page: .presets))
        XCTAssertNotNil(query(rig, "fonts"))
        let uses = try XCTUnwrap(query(rig, "uses"))
        XCTAssertEqual(uses["preset"], .number(1))
        editing.canvasWidth(960)
        let render = try XCTUnwrap(query(rig, "render"))
        XCTAssertEqual(render["canvas"], .string("layout"))
        XCTAssertEqual(render["width"], .number(960))
        let subject = try XCTUnwrap(render["subject"]?.objectValue)
        XCTAssertEqual(subject["kind"], .string("layout"))
        XCTAssertEqual(subject["preset"], .number(1))
        XCTAssertEqual(subject["layout"], .string("*"))
        XCTAssertEqual(subject["stack"], .number(1), "the thumbnail stack")
        // The sample: "the fields of the cue selected in the Cues page when it writes text, with that cue as the
        // sample's `listUuid` and `cue`".
        let sample = try XCTUnwrap(subject["sample"]?.objectValue)
        XCTAssertEqual(sample["listUuid"], .string(rig.model.editing.listUuid ?? ""))
        XCTAssertEqual(sample["cue"], .string(rig.model.editing.selection.lead ?? ""))
        XCTAssertEqual(sample["content"]?.objectValue?["kind"], .string("text"))
        // The answer: the picture, what overflowed and what fell back.
        let renderAnswer = try XCTUnwrap(rig.answers.indices.last { rig.sent[$0].fields["what"] == .string("render") })
        rig.answers[renderAnswer](.answer(["file": .string("thumbnails/render/c1-layout-9.png"), "width": .number(960), "height": .number(540),
                                           "overflow": .array([.object(["box": .number(1), "offset": .number(0), "linesCut": .number(2)])]),
                                           "fallbackFonts": .array([.object(["box": .number(1), "font": .string("DMSans-Bold")])])]))
        XCTAssertEqual(editing.presetState.picture.file, "thumbnails/render/c1-layout-9.png")
        XCTAssertEqual(editing.presetState.overflow, [LayoutOverflow(box: 1, offset: 0, linesCut: 2)])
        XCTAssertEqual(editing.presetState.fallbackFonts, [1: "DMSans-Bold"])
        // Used by.
        let usesAnswer = try XCTUnwrap(rig.answers.indices.last { rig.sent[$0].fields["what"] == .string("uses") })
        rig.answers[usesAnswer](.answer(["counts": .object(["channels": .number(2), "stacks": .number(3)]), "uses": .object([
            "channels": .array([.object(["channel": .number(1), "field": .string("defaultPreset")])]),
            "stacks": .array([.object(["stack": .number(1), "slot": .number(2)]), .object(["stack": .number(2), "field": .string("defaultPreset")]),
                              .object(["stack": .number(2), "slot": .number(3), "fallback": .bool(true)])]),
        ])]))
        XCTAssertEqual(editing.presetState.usedBy.map(\.kind), [.channelDefault(1), .slot(stack: 1, channel: 2), .stackDefault(2), .fallback(stack: 2, channel: 3)])
        // Stack 2's tab: its own layout at its own size; a new picture is asked for.
        let before = rig.sent.count
        editing.selectTab(.stack(2))
        XCTAssertEqual(rig.sent.count, before + 1)
        XCTAssertEqual(query(rig, "render")?["subject"]?.objectValue?["layout"], .number(2))
        XCTAssertNil(query(rig, "render")?["subject"]?.objectValue?["stack"])
        // The sample's own field replaces the body.
        editing.selectTab(.any)
        editing.setSampleText("Holy, holy, holy")
        XCTAssertEqual(query(rig, "render")?["subject"]?.objectValue?["sample"]?.objectValue?["content"]?.objectValue?["fields"]?.objectValue?["body"],
                       .string("Holy, holy, holy"))
        editing.setSample(kind: .empty)
        XCTAssertEqual(query(rig, "render")?["subject"]?.objectValue?["sample"], .object(["content": .object(["kind": .string("empty")])]))
    }

    /// Spec 11 §8 — the boxes, the layouts and the preset each send their edit.
    func test_thePresetEditorsControlsSendTheirEdits() throws {
        try CatalogFile.install()
        let rig = try Rig()
        let editing = rig.model.editing
        XCTAssertTrue(editing.open(page: .presets))
        // Nothing is edited until a box is selected.
        let sent = count(rig)
        editing.setBox("offset", .number(1))
        XCTAssertEqual(count(rig), sent)
        editing.selectBox(1)
        XCTAssertEqual(editing.selectedBox?.binding.kind, .field(name: "body"))
        editing.setBox("offset", .number(1))
        XCTAssertEqual(last(rig), ["edit preset 1 layouts.*.boxes.1.offset 1"])
        editing.setFrame(Frame(x: 0.1, y: 0.1, w: 0.5, h: 0.5), of: 0)
        XCTAssertEqual(last(rig), ["edit preset 1 layouts.*.boxes.0.frame { \"h\": 0.5, \"w\": 0.5, \"x\": 0.1, \"y\": 0.1 }"])
        XCTAssertEqual(editing.presetState.box, 0, "the box dragged is selected")
        editing.setStyle("allCaps", .bool(true))
        XCTAssertEqual(count(rig), sent + 2, "a pixel box has no text style")
        editing.selectBox(1)
        editing.setStyle("allCaps", .bool(true))
        XCTAssertEqual(last(rig), ["edit preset 1 layouts.*.boxes.1.textStyle.allCaps true"])
        editing.moveBox(1, up: false)
        XCTAssertEqual(last(rig), ["edit preset 1 move layouts.*.boxes 1 0"])
        XCTAssertEqual(editing.presetState.box, 0, "the selection follows the box")
        editing.removeBox(0)
        XCTAssertEqual(last(rig), ["edit preset 1 remove layouts.*.boxes 0"])
        XCTAssertNil(editing.presetState.box)
        editing.addBox(.pixels)
        XCTAssertEqual(last(rig)?.first?.hasPrefix("edit preset 1 insert layouts.*.boxes 2 {"), true, "at the top")
        rig.answers[rig.answers.count - 1](.result(CommandOutcome(kind: .ok)))
        XCTAssertEqual(editing.presetState.box, 2, "the new box is selected")
        // Stack 1's tab uses the * layout: Copy from * gives it its own; its boxes aren't edited until then.
        editing.selectTab(.stack(1))
        XCTAssertFalse(editing.presetPage.ownsLayout)
        editing.selectBox(0)
        XCTAssertNil(editing.selectedBox)
        editing.copyLayoutFromAny()
        XCTAssertEqual(last(rig)?.first?.hasPrefix("edit preset 1 layouts.1 { \"boxes\": ["), true)
        // Stack 2's own layout: Remove asks first.
        var asked: [Confirmation] = []
        rig.model.confirm = { confirmation, answer in
            asked.append(confirmation)
            answer(true)
        }
        editing.selectTab(.stack(2))
        editing.removeStackLayout()
        XCTAssertEqual(asked, [.removeLayout(preset: 1, stack: 2)])
        XCTAssertEqual(last(rig), ["edit preset 1 unset layouts.2"])
        // Preset 1 is built in: neither deleted nor renumbered.
        let now = rig.sent.count
        editing.deletePreset()
        editing.renumberPreset(to: 9)
        XCTAssertEqual(rig.sent.count, now)
        editing.selectPreset(3)
        editing.renumberPreset(to: 4)
        XCTAssertEqual(last(rig), ["edit preset 3 swap 4"], "4 is taken")
        editing.deletePreset()
        let uses = try XCTUnwrap(query(rig, "uses"))
        XCTAssertEqual(uses["preset"], .number(3))
        rig.answers[rig.answers.count - 1](.answer(["counts": .object([:])]))
        XCTAssertEqual(asked.last, .deleteNumbered(name: "3 Lower third", uses: [:]), "a preset asks even when nothing uses it")
        XCTAssertEqual(last(rig), ["edit preset 3 delete"])
    }

    /// Spec 11 §7 — "Renumber is refused while the channel has content in a stack an output shows, and Swap while
    /// either channel has content and either is in a stack an output shows"; Delete likewise.
    func test_aChannelOnAirIsNeitherRenumberedNorDeleted() throws {
        let rig = try Rig()
        XCTAssertTrue(rig.model.editing.open(page: .channels))
        let onAir = rig.model.store.channels.values.filter { $0.content != nil }.map(\.number).sorted()
        XCTAssertEqual(onAir.first, 1, "the recorded state holds dawn.mp4 on channel 1, in stack 1 on output 1")
        rig.model.editing.selectChannel(1)
        XCTAssertTrue(rig.model.editing.channelPage.isOnAir)
        XCTAssertEqual(rig.model.editing.renumbering(to: 9), .onAir)
        XCTAssertEqual(rig.model.editing.renumbering(to: 3), .onAir, "a swap with a channel on air")
        let before = rig.sent.count
        rig.model.editing.renumberChannel(to: 9)
        rig.model.editing.deleteChannel()
        XCTAssertEqual(rig.sent.count, before, "nothing is sent")
        XCTAssertEqual(rig.model.editing.notice, .rejected(EngineRejection(code: "onAir", message: "")))
    }

    // MARK: - Hidden rows (Spec 11 §4, corrected 2026-11-24)

    /// "an eye that hides the channel from the Preview monitor's picture alone ... Hidden rows are kept by channel number
    /// for every list, in `view.json`"; Spec 11 §3 — the cue's render takes "optionally `hide`".
    func test_aHiddenRowLeavesItsChannelOutOfThePreviewAlone() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.previewWidth(640)
        rig.model.editing.click(cue: 1, row: .channel(1))
        let row = try XCTUnwrap(rig.model.editing.grid.rows.firstIndex { $0.channel == 2 })
        rig.model.editing.toggleHidden(row: row)
        XCTAssertEqual(rig.model.settings.hiddenRows, [2])
        XCTAssertTrue(rig.model.editing.grid.rows[row].isHidden)
        XCTAssertEqual(rig.model.editing.hiddenChannels, [2])
        let asked = try XCTUnwrap(rig.sent.last { $0.fields["what"] == .string("render") })
        XCTAssertEqual(asked.fields["subject"]?.objectValue?["hide"], .array([.number(2)]), "the Preview asks without it")
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }, [], "nothing goes to air")
        rig.model.editing.toggleHidden(row: row)
        XCTAssertEqual(rig.model.settings.hiddenRows, [])
        XCTAssertNil(rig.sent.last { $0.fields["what"] == .string("render") }?.fields["subject"]?.objectValue?["hide"])
    }

    // MARK: - The Attributes toggle (Spec 11 §4, corrected 2026-12-06)

    /// "Each channel row's header holds, beside its eye, an Attributes toggle that opens that channel's lanes"; "The
    /// toggles are off at first, and `view.json` keeps them by channel number for every list" (G-57).
    func test_aRowsAttributesToggleIsKeptByChannelNumberForEveryList() throws {
        let rig = try Rig()
        rig.model.editing.open()
        let editing = rig.model.editing
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes), [], "off at first")
        let row = try XCTUnwrap(editing.grid.rows.firstIndex { $0.channel == 2 })
        editing.toggleLanes(row: row)
        XCTAssertEqual(rig.model.settings.laneRows, [2])
        XCTAssertTrue(editing.grid.rows[row].showsLanes)
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes).map(\.channel), [2], "that row alone")
        // Another list: channel 2's row shows its lanes there too.
        editing.choose(list: Recorded.list7, from: .list(Recorded.list7), item: nil)
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes).map(\.channel), [2])
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }, [], "nothing goes to air")
        let again = try XCTUnwrap(editing.grid.rows.firstIndex { $0.channel == 2 })
        editing.toggleLanes(row: again)
        XCTAssertEqual(rig.model.settings.laneRows, [])
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes), [])
    }

    /// "A click on a lane's cell selects its cue and channel, as a click on the cell does, and opens the same popover as
    /// that attribute's chip"; "So a click on a line that carries an earlier cue's value sets a value at the clicked cue"
    /// (G-59); "⇧ and ⌘ only select"; "On a read-only list it selects and opens nothing".
    func test_aClickOnALaneSelectsItsCueAndChannelAndAsksForThatAttributesChip() throws {
        let rig = try Rig()
        rig.model.editing.open()
        let editing = rig.model.editing
        let headers = editing.grid.headers
        // List 42, channel 1's transition lane: cue 3 carries cue 1's once value; the click is cue 3's own.
        XCTAssertEqual(editing.clickLane(cue: 2, row: 0, lane: 0), .transition)
        XCTAssertEqual(editing.selection.cues, [headers[2].uuid])
        XCTAssertEqual(editing.selection.row, .channel(1))
        XCTAssertEqual(editing.clickLane(cue: 3, row: 0, lane: 3), .gain)
        XCTAssertEqual(editing.selection.cues, [headers[3].uuid])
        XCTAssertNil(editing.clickLane(cue: 1, row: 0, lane: 2, shift: true), "⇧ only selects")
        XCTAssertEqual(editing.selection.cues, Set(headers[1...3].map(\.uuid)))
        XCTAssertNil(editing.clickLane(cue: 0, row: 1, lane: 2, command: true), "⌘ only selects")
        XCTAssertEqual(editing.selection.row, .channel(2))
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }, [], "nothing goes to air")
        // A local copy: the click selects, and asks for no popover.
        editing.choose(list: Recorded.localCopy, from: .list(Recorded.localCopy), item: nil)
        XCTAssertNotNil(editing.cannotEdit)
        XCTAssertNil(editing.clickLane(cue: 1, row: 0, lane: 0))
        XCTAssertEqual(editing.selection.cues, [editing.grid.headers[1].uuid])
    }

    /// G-62, G-63 — the toggle's menu: "a checked item for each of the four, all checked at first, so the toggle opens and
    /// closes the checked lanes alone"; "Each channel's choice is its own"; "Checking an item while the toggle is off turns
    /// it on; unchecking the last closes the lanes and checks all four again for the next opening."
    func test_theTogglesMenuPicksWhichLanesItOpensForThatChannelAlone() throws {
        let rig = try Rig()
        rig.model.editing.open()
        let editing = rig.model.editing
        let all = CueAttribute.Kind.allCases
        XCTAssertEqual(editing.laneKinds(row: 0), all, "all four at first")
        editing.toggleLanes(row: 0)
        editing.toggleLanes(row: 1)
        for kind in [CueAttribute.Kind.audioTransition, .grade, .gain] { editing.toggleLaneKind(row: 0, kind) }
        XCTAssertEqual(editing.laneKinds(row: 0), [.transition])
        XCTAssertEqual(rig.model.settings.laneAttributes, [1: [.transition]])
        XCTAssertEqual(editing.grid.rows[0].lanes.map(\.kind), [.transition], "only the checked lane")
        XCTAssertEqual(editing.grid.rows[1].lanes.map(\.kind), all, "channel 2 keeps all four")
        // Unchecking the last closes the lanes and checks all four again.
        editing.toggleLaneKind(row: 0, .transition)
        XCTAssertFalse(editing.grid.rows[0].showsLanes)
        XCTAssertEqual(editing.laneKinds(row: 0), all)
        XCTAssertEqual(rig.model.settings.laneRows, [2])
        // Unchecking while off leaves it off; checking while off turns it on.
        editing.toggleLaneKind(row: 0, .grade)
        XCTAssertFalse(editing.grid.rows[0].showsLanes)
        XCTAssertEqual(editing.laneKinds(row: 0), [.transition, .audioTransition, .gain])
        editing.toggleLaneKind(row: 0, .grade)
        XCTAssertTrue(editing.grid.rows[0].showsLanes)
        XCTAssertEqual(editing.laneKinds(row: 0), all)
        XCTAssertEqual(rig.model.settings.laneAttributes, [:], "all four is the default, not stored")
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }, [], "nothing goes to air")
    }

    /// G-64 — "Choosing This List's View gives the list a view of its own, starting as a copy of the shared one; from then
    /// on folding a row, hiding it, its Attributes toggle and that toggle's menu change that list's view alone, and the
    /// other lists keep the shared one. Choosing Shared View again forgets the list's own view. The zoom stays one setting
    /// for every list."
    func test_aListCanKeepAViewOfItsOwn() throws {
        let rig = try Rig()
        rig.model.editing.open()
        let editing = rig.model.editing
        let list = try XCTUnwrap(editing.listUuid)
        editing.toggleLanes(row: 1)
        XCTAssertFalse(editing.hasListView)
        editing.useListView(true)
        XCTAssertTrue(editing.hasListView)
        XCTAssertEqual(rig.model.settings.listViews[list]?.laneRows, [2], "a copy of the shared view")
        editing.toggleLanes(row: 0)
        editing.toggleHidden(row: 1)
        editing.toggleFold(row: 2)
        editing.toggleLaneKind(row: 0, .gain)
        let own = try XCTUnwrap(rig.model.settings.listViews[list])
        XCTAssertEqual(own.laneRows, [1, 2])
        XCTAssertEqual(own.hiddenRows, [2])
        XCTAssertEqual(own.foldedRows[3], false)
        XCTAssertEqual(own.laneAttributes[1], [.transition, .audioTransition, .grade])
        XCTAssertEqual(rig.model.settings.laneRows, [2], "the shared view is untouched")
        XCTAssertEqual(rig.model.settings.hiddenRows, [])
        XCTAssertNil(rig.model.settings.foldedRows[3])
        XCTAssertEqual(rig.model.settings.laneAttributes, [:])
        editing.zoom(to: 200)
        XCTAssertEqual(rig.model.settings.gridZoom, 200, "the zoom stays shared")
        // Another list shows the shared view.
        editing.choose(list: Recorded.list7, from: .list(Recorded.list7), item: nil)
        XCTAssertFalse(editing.hasListView)
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes).map(\.channel), [2])
        XCTAssertEqual(editing.grid.rows.filter(\.isHidden), [])
        // Back on list 42: its own.
        editing.choose(list: list, from: .list(list), item: nil)
        XCTAssertTrue(editing.hasListView)
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes).map(\.channel), [1, 2])
        XCTAssertEqual(editing.grid.rows.filter(\.isHidden).map(\.channel), [2])
        XCTAssertEqual(editing.grid.rows[0].lanes.map(\.kind), [.transition, .audioTransition, .grade])
        // G-68 — "Unchecking it returns the list to the shared view and keeps its own for when it is checked again."
        editing.useListView(false)
        XCTAssertFalse(editing.hasListView)
        XCTAssertEqual(rig.model.settings.independentLists, [])
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes).map(\.channel), [2])
        XCTAssertEqual(rig.model.settings.listViews[list]?.laneRows, [1, 2], "kept")
        editing.toggleLanes(row: 2)
        XCTAssertEqual(rig.model.settings.laneRows, [2, 3], "unchecked, the shared view takes the change")
        XCTAssertEqual(rig.model.settings.listViews[list]?.laneRows, [1, 2])
        editing.useListView(true)
        XCTAssertTrue(editing.hasListView)
        XCTAssertEqual(rig.model.settings.independentLists, [list])
        XCTAssertEqual(editing.grid.rows.filter(\.showsLanes).map(\.channel), [1, 2], "its own view, back as it was")
        XCTAssertEqual(editing.grid.rows.filter(\.isHidden).map(\.channel), [2])
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }, [], "nothing goes to air")
    }

    // MARK: - The Live toggle (Spec 11 §2, corrected 2026-11-24)

    /// "Off, which edit mode always opens with, the arrows only select: nothing goes to air. On, they also fire each cue
    /// they move the selection onto, as Fire does (§4) ... A click in the grid only selects, on or off."
    func test_withLiveOnTheArrowsFireTheCueTheyLandOnAndEditModeOpensWithItOff() throws {
        let rig = try Rig()
        rig.model.editing.open()
        XCTAssertFalse(rig.model.editing.isLive)
        rig.model.editing.click(cue: 1, row: .channel(1))
        rig.model.editing.move(.right, extend: false)
        XCTAssertEqual(rig.commands, [], "off: the arrows only select")
        rig.model.editing.setLive(true)
        rig.model.editing.move(.right, extend: false)
        // Spec 11 §2 as corrected 2026-11-24 — "each cue the selection moves onto, by the arrow keys or a click, is
        // fired with `state` where Fire would fire it".
        XCTAssertEqual(rig.commands, [["item 2 cue 4 state"]], "Live: the cue the selection lands on, with its list's state before it")
        rig.model.editing.click(cue: 0, row: .header)
        XCTAssertEqual(rig.commands.last, ["item 2 cue 1 state"], "a click goes there too, wherever in the list")
        rig.model.editing.click(cue: 0, row: .channel(2))
        rig.model.editing.move(.down, extend: false)
        rig.model.editing.move(.right, extend: true)
        rig.model.editing.click(cue: 3, row: .header, shift: true)
        rig.model.editing.click(cue: 2, row: .header, command: true)
        XCTAssertEqual(rig.commands.count, 2, "the same cue's other row, a row's step, and ⇧ or ⌘ fire nothing")
        // Leaving and coming back opens with Live off again.
        rig.model.editing.leave()
        rig.model.editing.open()
        XCTAssertFalse(rig.model.editing.isLive)
    }

    // MARK: - Fire (Spec 11 §4)

    func test_fireSendsWhatAShowModeClickSendsWhereTheListCameFrom() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.click(cue: 2, row: .header)
        // In the live playlist: `item N cue M`.
        XCTAssertEqual(rig.model.editing.fireNote, .fires(in: "Sunday"))
        rig.model.editing.fire()
        XCTAssertEqual(rig.commands, [["item 2 cue 3"]])
        // In a playlist that isn't loaded: "after `playlist "TITLE"`". The same list chosen where
        // another playlist has it keeps its selected cue.
        rig.model.editing.choose(list: Recorded.list42, from: .playlist(Recorded.sundayNight), item: nil)
        XCTAssertEqual(rig.model.editing.fireNote, .fires(in: "Sunday Night"))
        rig.model.editing.fire()
        XCTAssertEqual(rig.commands.last, ["playlist \"Sunday Night\"", "item 2 cue 3"])
        // "or `list N cue M` from the Library window".
        rig.model.editing.choose(list: Recorded.list7, from: .list(Recorded.list7), item: nil)
        XCTAssertEqual(rig.model.editing.fireNote, .fires(in: nil))
        rig.model.editing.fire()
        XCTAssertEqual(rig.commands.last, ["list 7 cue 1"])
        // "disabled for ... a list its number doesn't reach ("Renumber to fire")": the local copy shares 42.
        rig.model.editing.choose(list: Recorded.localCopy, from: .list(Recorded.localCopy), item: nil)
        XCTAssertEqual(rig.model.editing.fireNote, .refused(.renumberToFire))
        let before = rig.sent.count
        rig.model.editing.fire()
        XCTAssertEqual(rig.sent.count, before)
    }

    // MARK: - The Preview monitor (Spec 11 §4)

    func test_thePreviewAsksRenderForTheSelectedCueOnThePickedStackAndAgainAfterALibraryEvent() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.previewWidth(712)
        var asked = rig.sent.filter { $0.fields["what"] == .string("render") }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0].fields["canvas"], .string("preview"))
        XCTAssertEqual(asked[0].fields["width"], .number(712))
        XCTAssertEqual(asked[0].fields["subject"], .object(["kind": .string("cue"), "listUuid": .string(Recorded.list42),
                                                            "cue": .string(Recorded.cues42[0]), "stack": .number(1)]))
        rig.answers[rig.answers.count - 1](.answer(["file": .string("thumbnails/render/c3-preview-9.png"), "width": .number(712), "height": .number(400)]))
        XCTAssertEqual(rig.model.editing.preview.file, "thumbnails/render/c3-preview-9.png")
        // Another cue, then another stack: asked again each time.
        rig.model.editing.click(cue: 1, row: .header)
        rig.model.change { $0.previewStack = 2 }
        asked = rig.sent.filter { $0.fields["what"] == .string("render") }
        XCTAssertEqual(asked.count, 3)
        XCTAssertEqual(asked[2].fields["subject"]?["stack"], .number(2))
        XCTAssertEqual(asked[2].fields["subject"]?["cue"], .string(Recorded.cues42[1]))
        // A newer request replaced the one waiting: its answer changes nothing.
        rig.answers[rig.answers.count - 2](.answer(["superseded": .bool(true)]))
        XCTAssertEqual(rig.model.editing.preview.file, "thumbnails/render/c3-preview-9.png", "the picture stays until its replacement is drawn")
        // "It is asked for again after each `library` event that names the list or anything it draws."
        rig.store.apply(list: try RecordedAPI.load("list-42"))
        XCTAssertEqual(rig.sent.filter { $0.fields["what"] == .string("render") }.count, 4)
        // The width is held to what `render` takes: 160 to 1920 pixels.
        rig.model.editing.previewWidth(4000)
        XCTAssertEqual(rig.sent.last?.fields["width"], .number(1920))
        // A local copy is named by `local`.
        rig.model.editing.choose(list: Recorded.localCopy, from: .list(Recorded.localCopy), item: nil)
        XCTAssertEqual(rig.sent.last?.fields["subject"]?["local"], .string(Recorded.localCopy))
        XCTAssertNil(rig.sent.last?.fields["subject"]?["listUuid"])
    }

    // MARK: - The controls (Spec 11 §4)

    func test_theChannelColumnsControlsSendTheirEdits() throws {
        let rig = try Rig()
        rig.model.editing.open()
        let c = Recorded.cues42
        // Clear, then Hold, on cue 1's text.
        rig.model.editing.set(.clear)
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[0]) channel 2 clear"])
        rig.model.editing.set(.hold)
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[0]) channel 2 hold"])
        // The content popover commits a write; a media item picked or dropped writes with its default grade.
        rig.model.editing.click(cue: 1, row: .channel(1))
        rig.model.editing.write(.text(fields: ["body": "Hello"]))
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[1]) channel 1 write text \"Hello\""])
        let ocean = try XCTUnwrap(rig.store.media.first { $0.id.hasPrefix("sha256:9f2c") })
        rig.model.editing.pick(media: ocean.id, cue: 2, channel: 1)
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[2]) channel 1 write media \(ocean.id) grade 1 once"])
        XCTAssertEqual(rig.model.settings.recentMedia.first, ocean.id)
        // A chip, on the selected cell.
        rig.model.editing.setChip(CueAttribute(kind: .grade, ref: 1, scope: .track, isRider: false))
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[1]) channel 1 grade 1 hold"])
        rig.model.editing.click(cue: 3, row: .channel(1))
        rig.model.editing.removeChip(.gain)
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[3]) channel 1 hold"])
        // Delete on a channel's row "returns the selected cells to Hold".
        rig.model.editing.click(cue: 0, row: .channel(1))
        rig.model.editing.click(cue: 1, row: .channel(1), shift: true)
        rig.model.editing.delete()
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[0]) channel 1 hold"], "cue 2 holds it already")
    }

    func test_theCueColumnsAndTheCuesOwnEdits() throws {
        let rig = try Rig()
        rig.model.editing.open()
        let c = Recorded.cues42
        let fresh = try XCTUnwrap(UUID(uuidString: "c0c00000-0000-4000-8000-000000000001"))
        rig.model.editing.makeUuid = { fresh }
        rig.model.editing.click(cue: 3, row: .header)
        rig.model.editing.setLabel("Refrain")
        rig.model.editing.setSection("Bridge")
        rig.model.editing.setNote("Lights up")
        rig.model.editing.setTrigger(.time(ms: 2500))
        rig.model.editing.setAdvanceAfter(ms: nil)
        XCTAssertEqual(Array(rig.commands.suffix(4)), [
            ["edit list 42 cue \(c[3]) label \"Refrain\""], ["edit list 42 cue \(c[3]) section \"Bridge\""],
            ["edit list 42 cue \(c[3]) note \"Lights up\""], ["edit list 42 cue \(c[3]) trigger { \"ms\": 2500, \"type\": \"time\" }"],
        ], "an advance-after that is none already sends nothing")
        // New Cue After, with the app's uuid; the page selects it when the list arrives with it.
        rig.model.editing.newCue(atEnd: false)
        XCTAssertEqual(rig.commands.last, ["edit list 42 insert cues 4 { \"section\": \"Chorus\", \"uuid\": \"c0c00000-0000-4000-8000-000000000001\" }"])
        var list = try RecordedAPI.load("list-42")
        var document = try XCTUnwrap(list["list"]?.objectValue)
        var cues = try XCTUnwrap(document["cues"]?.arrayValue)
        cues.append(.object(["uuid": .string("c0c00000-0000-4000-8000-000000000001"), "label": .string(""), "section": .string("Chorus"),
                             "note": .string(""), "trigger": .object(["type": .string("go")]), "advanceAfterMs": .null, "commands": .array([])]))
        document["cues"] = .array(cues)
        list["list"] = .object(document)
        rig.store.apply(list: list)
        XCTAssertEqual(rig.model.editing.grid.cueCount, 5)
        XCTAssertEqual(rig.model.editing.selectedCues.map { $0.uuid }, [fresh])
        // Duplicate, Move Earlier, and Delete on the header row, which doesn't ask for a plain cue.
        rig.model.editing.duplicate()
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue c0c00000-0000-4000-8000-000000000001 duplicate"])
        rig.model.editing.moveSelected(earlier: true)
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue c0c00000-0000-4000-8000-000000000001 move 3"])
        rig.model.editing.delete()
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue c0c00000-0000-4000-8000-000000000001 remove"])
        // The live cue asks first (choice A-11).
        var asked: [Confirmation] = []
        rig.model.confirm = { confirmation, answer in
            asked.append(confirmation)
            answer(true)
        }
        rig.model.editing.click(cue: 0, row: .header)
        rig.model.editing.delete()
        XCTAssertEqual(asked, [.deleteCues(count: 1, live: true, armed: false, edits: false)])
        XCTAssertEqual(rig.commands.last, ["edit list 42 cue \(c[0]) remove"])
    }

    func test_aRejectionShowsInTheNoticeLineAndAWarningStandsUntilTheNextEdit() throws {
        let rig = try Rig()
        rig.model.editing.open()
        rig.model.editing.set(.clear)
        rig.answers[rig.answers.count - 1](.result(CommandOutcome(kind: .rejected, rejection: EngineRejection(code: "readOnlyLibrary", message: "masters are read-only"))))
        XCTAssertEqual(rig.model.editing.notice, .rejected(EngineRejection(code: "readOnlyLibrary", message: "masters are read-only")))
        // "An applied edit's `warnings` (Spec 5 §6) show there in yellow until the object is next edited."
        rig.model.editing.set(.hold)
        ok(rig, warnings: ["channel 9 has no channel"])
        XCTAssertEqual(rig.model.editing.notice, .warnings(["channel 9 has no channel"]))
        rig.model.editing.setLabel("Again")
        XCTAssertNil(rig.model.editing.notice)
    }

    func test_aLocalCopyAndAListThatSharesItsNumberAreReadOnlyWithTheReason() throws {
        let rig = try Rig()
        rig.model.editing.open()
        XCTAssertNil(rig.model.editing.cannotEdit)
        // "A local item's list opens read-only with "Local copies are edited from v1.5" (L2)."
        rig.model.editing.choose(list: Recorded.localCopy, from: .list(Recorded.localCopy), item: nil)
        XCTAssertEqual(rig.model.editing.cannotEdit, .localCopy)
        let before = rig.sent.count
        rig.model.editing.set(.clear)
        rig.model.editing.setLabel("x")
        XCTAssertEqual(rig.sent.count, before, "nothing is sent for a list that can't be edited")
        XCTAssertEqual(rig.model.editing.notice, .notSent(.localCopy))
    }

    func test_ofTwoListsSharingANumberTheSecondIsReadOnlyAndOffersToRenumberTheFirst() throws {
        let rig = try Rig()
        // Another master takes Doxology's number 7; edits by that number reach the one that comes first (Spec 7 §2).
        var catalog = try RecordedAPI.load("catalog")
        var lists = try XCTUnwrap(catalog["lists"]?.arrayValue)
        let index = try XCTUnwrap(lists.firstIndex { $0["uuid"] == .string(Recorded.list7) })
        var doxology = try XCTUnwrap(lists[index].objectValue)
        doxology["named"] = .bool(false)
        lists[index] = .object(doxology)
        catalog["lists"] = .array(lists)
        rig.store.apply(catalog: catalog)
        rig.model.editing.open()
        rig.model.editing.choose(list: Recorded.list7, from: .list(Recorded.list7), item: nil)
        // "the other's opens read-only, offering to renumber the first".
        XCTAssertEqual(rig.model.editing.cannotEdit, .renumberToEdit)
        let before = rig.sent.count
        rig.model.editing.setLabel("x")
        XCTAssertEqual(rig.sent.count, before)
        rig.model.editing.renumberOther(to: 70)
        XCTAssertEqual(rig.commands.last, ["edit list 7 renumber 70"], "by the shared number, which names the first")
    }

    // MARK: - What refreshes edit mode (Area 20, stage 3)

    /// Adam's order of 2026-12-05 — "Edit mode refreshes only the regions a change touches": none of them for the
    /// metrics, a channel's position, the audio or the timers, which edit mode doesn't show; all of them still for a
    /// channel's content coming or going, which its Channels page and monitors show.
    func test_whatEditModeDoesNotShowRefreshesNoneOfItsRegions() throws {
        let rig = try Rig()
        XCTAssertTrue(rig.model.editing.open())
        var channel = try RecordedAPI.event("channels.media")
        rig.store.apply(event: "channels", channel, now: rig.clock.now)
        rig.changes = []
        // The same content, a second on.
        var content = try XCTUnwrap(channel["content"]?.objectValue)
        content["positionMs"] = .number(1000)
        channel["content"] = .object(content)
        rig.store.apply(event: "channels", channel, now: rig.clock.now + 1)
        rig.store.apply(event: "metrics", ["type": .string("event"), "topic": .string("metrics"), "ticks": .number(60)], now: rig.clock.now)
        rig.store.apply(event: "audio", try RecordedAPI.event("audio.muted"), now: rig.clock.now)
        rig.store.apply(event: "timers", try RecordedAPI.event("timers.set"), now: rig.clock.now)
        XCTAssertFalse(rig.changes.contains { $0.contains(.edit) }, "\(rig.changes)")
        // A channel emptied: the Channels page's marks and the monitors show it.
        rig.store.apply(event: "channels", try RecordedAPI.event("channels.empty"), now: rig.clock.now)
        XCTAssertTrue(rig.changes.contains { $0.contains(.edit) }, "\(rig.changes)")
        // A label changed on the content of channel 1.
        rig.changes = []
        content["label"] = .string("another.mp4")
        channel["content"] = .object(content)
        rig.store.apply(event: "channels", channel, now: rig.clock.now + 2)
        XCTAssertTrue(rig.changes.contains { $0.contains(.edit) }, "\(rig.changes)")
    }
}
