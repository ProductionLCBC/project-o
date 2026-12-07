import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 11 §13, "Area 10, the text editor" — paste: "paste into an empty list
/// as one group with sections, a section line breaking as a blank line does, a
/// bare section's empty cue, repeats, and SongSelect's footer filling the CCLI
/// number, its title line dropped; a paste into a chunk splitting at breaks,
/// the text after the caret in the last new cue; a long paste with no blank
/// lines and no section lines asking, and Paste as Two-Line Cues never asking
/// ...; in the sheet view, a paste making a cue of every line, its section
/// lines naming the cues and nothing asked". The model over a store fed the
/// engine's recorded answers; the pasteboard is the views' (TextPageViewTests,
/// SheetViewTests), and one undo taking a paste back is the engine's
/// (TextEngineTests).
@MainActor
final class TextPasteTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private let c = Recorded.cues42
    private let dox = ["55ee0000-0000-4000-8000-000000000001", "66ff0000-0000-4000-8000-000000000002", "77aa0000-0000-4000-8000-000000000003"]

    /// The n-th uuid the editor makes, from 1.
    nonisolated static func made(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "eeee%04d-0000-4000-8000-0000000000aa", n)) ?? UUID()
    }

    private func name(_ n: Int) -> String { Self.made(n).uuidString.lowercased() }

    /// What the window was asked and what the editor said and typed.
    private final class Heard {
        var said: [String] = []
        var asked: [Int] = []
        var answer: PasteBreaks?
        var typed: [String] = []
        var made = 0
    }

    private func editing(_ list: String = Recorded.list42, sheet: Bool = false, empty: Bool = false) throws -> (Rig, TextEditor, Heard) {
        let rig = try Rig()
        XCTAssertTrue(rig.model.editing.open(page: .text))
        if list != Recorded.list42 { rig.model.editing.choose(list: list, from: .list(list), item: nil) }
        if empty {
            try TextTypingTests.vary(rig, "list-42") { list in
                list.cues = []
                list.ccli = ""
                list.copyright = ""
            }
        }
        let heard = Heard()
        let text = rig.model.editing.text
        text.onSay = { heard.said.append($0) }
        rig.model.askBreaks = { lines, reply in
            heard.asked.append(lines)
            reply(heard.answer)
        }
        rig.model.editing.makeUuid = {
            heard.made += 1
            return Self.made(heard.made)
        }
        if sheet { text.setSheet(true) }
        return (rig, text, heard)
    }

    private func paste(_ text: TextEditor, _ heard: Heard, _ pasted: String, twoLines: Bool = false, at range: NSRange) {
        text.paste(pasted, twoLines: twoLines, range: range) { heard.typed.append($0) }
    }

    private func length(_ text: String) -> Int { (text as NSString).length }

    /// `identity` is the n-th uuid the editor made, for a section the paste makes (Spec 11 §5 as corrected 2026-12-07:
    /// a section line "starts a section of its own", each copy a repeat makes has "a section identity of its own"); the
    /// cues' uuids are made first, then one for each section.
    private func insert(_ n: Int, _ body: String, label: String, section: String?, identity: Int? = nil, at: Int, fields: [String: String] = [:],
                        list: Int = 42) throws -> String {
        let command: Command = body.isEmpty ? .channelClear(channel: .number(2)) : TextDocumentTests.write(2, TextTypingTests.text(body, fields))
        let cue = Cue(uuid: Self.made(n), label: label, section: section, sectionUuid: identity.map(Self.made), commands: [GuardedCommand(command)])
        return try XCTUnwrap(CommandText.print(TextEdits.insert(cue, at: at, list: list)))
    }

    private func set(_ field: String, _ value: String, list: Int = 42) throws -> String {
        try XCTUnwrap(CommandText.print(.edit(EditCommand(.list(list), .set(path: field, value: .string(value))))))
    }

    // MARK: - Into a list with no cues

    func test_aSongSelectSheetPastedIntoAnEmptyListMakesTheSongInOneGroup() throws {
        let (rig, text, heard) = try editing(empty: true)
        text.enter(TextEditor.emptyChunk)
        paste(text, heard, try LyricSheetTests.fixture("songselect-amazing-grace"), at: NSRange(location: 0, length: 0))
        let verses = try LyricSheet.read(try LyricSheetTests.fixture("songselect-amazing-grace"), breaking: .paragraphs, words: .english).chunks
        XCTAssertEqual(rig.commands.last, try verses.enumerated().map { index, verse in
            try insert(index + 1, verse.text, label: String(verse.text.split(separator: "\n")[0]), section: "Verse \(index + 1)", identity: index + 5, at: index)
        } + [try set("ccli", "22025"), try set("copyright", "© Public Domain")],
                       "one cue per chunk, labeled by the start of its text (G-53), with its section, every other channel held; the footer fills the empty fields")
        XCTAssertEqual(rig.sent.last?.type, "commands")
        XCTAssertEqual(rig.sent.last?.fields["group"], .bool(true), "all in one group, so one undo takes it back")
        XCTAssertTrue(heard.asked.isEmpty)
        XCTAssertTrue(heard.typed.isEmpty)
        // The song shows before the engine answers, and the caret goes on at the end of its last cue.
        XCTAssertEqual(text.document.chunks.map(\.section), ["Verse 1", "Verse 2", "Verse 3", "Verse 4"])
        XCTAssertEqual(text.caret, name(4))
        XCTAssertEqual(text.caretText, verses[3].text)
        XCTAssertEqual(heard.said.last, "Pasted 4 new cues")
    }

    func test_theFooterLeavesFieldsTheListHas() throws {
        let (rig, text, heard) = try editing()
        try TextTypingTests.vary(rig, "list-42") { $0.cues = [] }
        text.enter(TextEditor.emptyChunk)
        paste(text, heard, try LyricSheetTests.fixture("songselect-amazing-grace"), at: NSRange(location: 0, length: 0))
        XCTAssertEqual(rig.commands.last?.count, 4, "list 42 has its CCLI number and copyright: nothing more is set")
    }

    func test_aTypedSheetPastedIntoTheSheetViewMakesACueOfEveryLineAndAsksNothing() throws {
        let (rig, text, heard) = try editing(sheet: true, empty: true)
        text.enter(TextEditor.emptyChunk, sheet: true)
        paste(text, heard, try LyricSheetTests.fixture("typed-nothing-but-the-blood"), at: NSRange(location: 0, length: 0))
        let commands = try XCTUnwrap(rig.commands.last)
        XCTAssertEqual(commands.count, 20)
        XCTAssertEqual(commands[0], try insert(1, "What can wash away my sin?", label: "What can wash away my sin?", section: "Verse 1", identity: 21, at: 0))
        XCTAssertEqual(commands[4], try insert(5, "Oh! precious is the flow", label: "Oh! precious is the flow", section: "Pre-Chorus 1", identity: 22, at: 4),
                       "PRE-CHORUS 1 sets \"Pre-Chorus 1\", as E3 spells it (G-52)")
        XCTAssertEqual(commands[8], try insert(9, "", label: "Interlude", section: "Interlude", identity: 24, at: 8),
                       "a bare section's empty cue clears, named by its section")
        XCTAssertTrue(heard.asked.isEmpty, "nothing is asked, since every line is a cue already")
        XCTAssertEqual(text.document.chunks.count, 20)
        // Spec 11 §5 as corrected 2026-12-07 (Area 25) — "(2x)" and "x2" make copies that are sections of their own.
        XCTAssertEqual(text.document.chunks.filter(\.startsRun).compactMap(\.section),
                       ["Verse 1", "Pre-Chorus 1", "Chorus 1", "Interlude", "Verse 2", "Chorus 2", "Chorus 2", "Instrumental", "Tag", "Tag"])
    }

    func test_aSingleLineIsTypingInTheSheetView() throws {
        let (rig, text, heard) = try editing(sheet: true)
        text.enter(c[1], sheet: true)
        let before = rig.sent.count
        paste(text, heard, "and more\r\n", at: NSRange(location: 4, length: 0))
        XCTAssertEqual(heard.typed, ["and more\n"], "typing, with one kind of line end")
        XCTAssertEqual(rig.sent.count, before)
    }

    // MARK: - Into a chunk

    func test_aPasteIntoAChunkSplitsAtBreaksAndTheLastNewCueTakesTheTextAfterTheCaret() throws {
        let (rig, text, heard) = try editing()
        text.enter(c[1])
        // "There is no shadow|\nof turning with Thee": the first paragraph joins the text before the caret.
        paste(text, heard, " at all\n\nNot one\n\nChorus\nNever", at: NSRange(location: length("There is no shadow"), length: 0))
        XCTAssertEqual(rig.commands.last, [
            try TextTypingTests.cueChannel(42, c[1], .write(TextTypingTests.text("There is no shadow at all"), .none)),
            try insert(1, "Not one", label: "Not one", section: "Verse 1", at: 2),
            try insert(2, "Never\nof turning with Thee", label: "Never", section: "Chorus", identity: 3, at: 3),
        ], "one group, with the chunk's own edit; each new cue labeled by its text, a cue before any section line in the chunk's section")
        XCTAssertEqual(text.caret, name(2))
        XCTAssertEqual(text.caretText, "Never\nof turning with Thee")
        XCTAssertEqual(text.document.chunks.map(\.cue), [c[0], c[1], name(1), name(2), c[2], c[3]])
        XCTAssertEqual(heard.said.last, "Pasted 2 new cues")
    }

    func test_newCuesKeepTheOtherFieldsOfTheChunksWriteAndNoneOfItsRiders() throws {
        let (rig, text, heard) = try editing(Recorded.list7)
        text.enter(dox[0])
        let body = "Praise God, from whom all blessings flow;\nPraise Him, all creatures here below;"
        paste(text, heard, "\n\nPraise Him above, ye heavenly host;\n\nPraise Father, Son, and Holy Ghost.", at: NSRange(location: length(body), length: 0))
        let commands = try XCTUnwrap(rig.commands.last)
        XCTAssertEqual(commands.count, 2, "the chunk's text doesn't change, so it sends no edit of its own")
        XCTAssertEqual(commands[0], try insert(1, "Praise Him above, ye heavenly host;", label: "Praise Him above, ye heavenly host;", section: "Verse", at: 1,
                                                fields: ["title": "Doxology"], list: 7),
                       "the blank line the paste opens with is a break at the caret; the chunk's section is copied, as at a split")
    }

    func test_aPasteThatOpensWithASectionLineBreaksAtTheCaret() throws {
        let (rig, text, heard) = try editing()
        text.enter(c[1])
        paste(text, heard, "Bridge\nNo shadow\n", at: NSRange(location: length("There is no shadow\n"), length: 0))
        XCTAssertEqual(rig.commands.last, [
            try TextTypingTests.cueChannel(42, c[1], .write(TextTypingTests.text("There is no shadow"), .none)),
            try insert(1, "No shadow\nof turning with Thee", label: "No shadow", section: "Bridge", identity: 2, at: 2),
        ], "the text above the caret stays, its line end going with the break; the paste ended a line, so the rest starts one")
    }

    func test_aPasteOverASelectionReplacesIt() throws {
        let (rig, text, heard) = try editing()
        text.enter(c[1])
        paste(text, heard, "Some\n\nOther", at: NSRange(location: 0, length: length("There is no shadow")))
        XCTAssertEqual(rig.commands.last, [
            try TextTypingTests.cueChannel(42, c[1], .write(TextTypingTests.text("Some"), .none)),
            try insert(1, "Other\nof turning with Thee", label: "Other", section: "Verse 1", at: 2),
        ])
    }

    // MARK: - Labels (G-53)

    /// Adam, 2026-11-28, G-53 — a pasted cue is "labeled by the start of its text ...: its first line, cut at a word to
    /// forty characters at most), or by its section's name when it has no text".
    func test_aPastedCuesLabelIsTheStartOfItsText() {
        XCTAssertEqual(TextPaste.label("Amazing grace how sweet the sound\nThat saved a wretch like me", section: "Verse 1"),
                       "Amazing grace how sweet the sound", "its first line")
        XCTAssertEqual(TextPaste.label("A very long first line of lyrics that goes on and on\nand on", section: nil),
                       "A very long first line of lyrics that", "cut at a word, forty characters at most")
        XCTAssertEqual(TextPaste.label("'Twas grace that taught my heart to fear and more", section: nil),
                       "'Twas grace that taught my heart to fear", "a word ending at the fortieth character stays whole")
        XCTAssertEqual(TextPaste.label(String(repeating: "a", count: 50), section: nil), String(repeating: "a", count: 40), "a word longer than the limit is cut")
        XCTAssertEqual(TextPaste.label("  Hallelujah  ", section: nil), "Hallelujah")
        XCTAssertEqual(TextPaste.label("", section: "Instrumental"), "Instrumental", "a cue with no text is named by its section")
        XCTAssertEqual(TextPaste.label("", section: nil), "")
    }

    // MARK: - No breaks

    func test_aLongPasteWithNoBreaksAsksHowToBreakIt() throws {
        let six = "One\nTwo\nThree\nFour\nFive\nSix"
        for (answer, cues) in [(PasteBreaks.everyLine, 5), (.twoLines, 2)] {
            let (rig, text, heard) = try editing()
            heard.answer = answer
            text.enter(c[1])
            paste(text, heard, six, at: NSRange(location: length("There is no shadow\nof turning with Thee"), length: 0))
            XCTAssertEqual(heard.asked, [6], "Every Line a Cue, Two Lines per Cue or Keep in This Cue")
            XCTAssertEqual(rig.commands.last?.count, cues + 1, "\(answer): the chunk's own edit and \(cues) new cues")
        }
        let (rig, text, heard) = try editing()
        heard.answer = .keep
        text.enter(c[1])
        let before = rig.sent.count
        paste(text, heard, six, at: NSRange(location: 0, length: 0))
        XCTAssertEqual(heard.typed, [six], "Keep in This Cue is typing")
        heard.answer = nil
        paste(text, heard, six, at: NSRange(location: 0, length: 0))
        XCTAssertEqual(heard.typed.count, 1, "Cancel pastes nothing")
        XCTAssertEqual(rig.sent.count, before)
    }

    func test_aShorterPasteWithNoBreaksIsTyping() throws {
        let (rig, text, heard) = try editing()
        text.enter(c[1])
        let before = rig.sent.count
        paste(text, heard, "One\nTwo\nThree\nFour", at: NSRange(location: 0, length: 0))
        XCTAssertEqual(heard.typed, ["One\nTwo\nThree\nFour"])
        XCTAssertTrue(heard.asked.isEmpty)
        XCTAssertEqual(rig.sent.count, before)
    }

    func test_pasteAsTwoLineCuesNeverAsks() throws {
        let (rig, text, heard) = try editing(empty: true)
        text.enter(TextEditor.emptyChunk)
        paste(text, heard, "One\nTwo\nThree\nFour\nFive\nSix\nSeven", twoLines: true, at: NSRange(location: 0, length: 0))
        XCTAssertTrue(heard.asked.isEmpty)
        XCTAssertEqual(rig.commands.last, [
            try insert(1, "One\nTwo", label: "One", section: nil, at: 0), try insert(2, "Three\nFour", label: "Three", section: nil, at: 1),
            try insert(3, "Five\nSix", label: "Five", section: nil, at: 2), try insert(4, "Seven", label: "Seven", section: nil, at: 3),
        ], "a cue of every two lines, an odd last line alone")
    }

    // MARK: - What a paste can't reach

    func test_aLocalCopyTakesNoPaste() throws {
        let (rig, text, heard) = try editing()
        rig.model.editing.choose(list: Recorded.localCopy, from: .playlist(Recorded.sunday), item: nil)
        XCTAssertEqual(text.cannotEdit, .localCopy)
        text.enter(c[1])
        let before = rig.sent.count
        paste(text, heard, "One\n\nTwo", at: NSRange(location: 0, length: 0))
        XCTAssertEqual(rig.sent.count, before)
        XCTAssertTrue(heard.typed.isEmpty)
    }
}
