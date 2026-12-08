import Foundation
import XCTest
@testable import OApp

/// Spec 11 §5, "Paste" — a pasted lyric sheet read as the cues it makes, for
/// §13's "lyric sheets as SongSelect, Word and a typed list leave them": "a
/// section line breaking as a blank line does, a bare section's empty cue,
/// repeats, and SongSelect's footer filling the CCLI number, its title line
/// dropped"; "a section line in any case, numbered, with spaces round it,
/// setting the section as E3 spells it"; in the sheet view "a paste making a
/// cue of every line". Pure: no model, no view.
final class LyricSheetTests: XCTestCase {
    static func fixture(_ name: String) throws -> String {
        let url = RealEngine.repoRoot.appendingPathComponent("tests/fixtures/lyric-sheets/\(name).txt")
        return try XCTUnwrap(String(data: try Data(contentsOf: url), encoding: .utf8))
    }

    private func read(_ text: String, _ breaking: LyricSheet.Breaking = .paragraphs) -> LyricSheet {
        LyricSheet.read(text, breaking: breaking, words: .english)
    }

    /// A chunk; `run` counts the sections a paste makes, one for each section line and for each copy a repeat makes
    /// (Spec 11 §5 as corrected 2026-12-07, Area 25).
    private func chunk(_ text: String, _ section: String? = nil, _ run: Int? = nil) -> LyricSheet.Chunk {
        LyricSheet.Chunk(text, section: section, run: run)
    }

    // MARK: - SongSelect

    func test_aSongSelectSheetMakesItsSectionsAndFillsTheFooterFields() throws {
        let sheet = read(try Self.fixture("songselect-amazing-grace"))
        XCTAssertEqual(sheet.chunks.map(\.section), ["Verse 1", "Verse 2", "Verse 3", "Verse 4"],
                       "the title line and the footer aren't lyrics (G-47)")
        XCTAssertEqual(sheet.chunks[0].text, "Amazing grace how sweet the sound\nThat saved a wretch like me\nI once was lost but now am found\nWas blind but now I see",
                       "CRLF reads as lines, and the stray space at a line's end goes")
        XCTAssertEqual(sheet.ccli, "22025", "its song number fills the list's CCLI number")
        XCTAssertEqual(sheet.copyright, "© Public Domain", "and its © line its copyright")
        XCTAssertTrue(sheet.hasBreaks)
        XCTAssertTrue(sheet.leadingBreak, "the first lyric line is a section line, so the first chunk is a cue of its own")
        XCTAssertEqual(sheet.lines, 16)
    }

    func test_withoutAFooterTheFirstLineIsLyrics() {
        let sheet = read("Amazing Grace\n\nAmazing grace how sweet the sound\nThat saved a wretch like me")
        XCTAssertEqual(sheet.chunks, [chunk("Amazing Grace"), chunk("Amazing grace how sweet the sound\nThat saved a wretch like me")])
        XCTAssertNil(sheet.ccli)
        XCTAssertNil(sheet.copyright)
    }

    func test_aFooterFillsOnlyWhatItHas() {
        let sheet = read("Verse 1\nAmazing grace\n\nCCLI Song #22025\nJohn Newton\nPublic Domain\nCCLI License # 0000000")
        XCTAssertEqual(sheet.chunks, [chunk("Amazing grace", "Verse 1", 0)])
        XCTAssertEqual(sheet.ccli, "22025")
        XCTAssertNil(sheet.copyright, "no © line, no copyright")
    }

    // MARK: - Word

    func test_aWordPasteReadsCRParagraphsSoftReturnsAndSpaceOnlyLines() throws {
        let sheet = read(try Self.fixture("word-it-is-well"))
        XCTAssertEqual(sheet.chunks.map(\.section), ["Verse 1", "Chorus", "Verse 2", "Chorus"], "\"Verse 1:\" and \"[Chorus]\" are section lines")
        XCTAssertEqual(sheet.chunks[1].text, "It is well with my soul,\nIt is well, it is well with my soul.", "a soft return is a line")
        XCTAssertEqual(sheet.chunks[0].text.split(separator: "\n").count, 4)
        XCTAssertTrue(sheet.chunks.allSatisfy { !$0.text.contains("\u{0B}") && !$0.text.contains("\r") && !$0.text.contains("\u{A0}") })
    }

    func test_everyLineEndingIsALine() {
        for end in ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}", "\u{0B}", "\u{0C}", "\u{85}"] {
            let sheet = read(["one", "two", "", "three"].joined(separator: end))
            XCTAssertEqual(sheet.chunks, [chunk("one\ntwo"), chunk("three")], "line end \(end.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    // MARK: - A typed sheet

    func test_aTypedSheetInTheSheetViewMakesACueOfEveryLineWithItsSections() throws {
        let sheet = read(try Self.fixture("typed-nothing-but-the-blood"), .everyLine)
        func chorus(_ run: Int) -> [LyricSheet.Chunk] {
            [chunk("No other fount I know,", "Chorus 2", run), chunk("Nothing but the blood of Jesus.", "Chorus 2", run)]
        }
        XCTAssertEqual(sheet.chunks, [
            chunk("What can wash away my sin?", "Verse 1", 0), chunk("Nothing but the blood of Jesus;", "Verse 1", 0),
            chunk("What can make me whole again?", "Verse 1", 0), chunk("Nothing but the blood of Jesus.", "Verse 1", 0),
            chunk("Oh! precious is the flow", "Pre-Chorus 1", 1), chunk("That makes me white as snow;", "Pre-Chorus 1", 1),
            chunk("No other fount I know,", "Chorus 1", 2), chunk("Nothing but the blood of Jesus.", "Chorus 1", 2),
            chunk("", "Interlude", 3),
            chunk("For my pardon, this I see,", "Verse 2", 4), chunk("Nothing but the blood of Jesus;", "Verse 2", 4),
            chunk("For my cleansing this my plea,", "Verse 2", 4), chunk("Nothing but the blood of Jesus.", "Verse 2", 4),
        ] + chorus(5) + chorus(6) + [
            chunk("", "Instrumental", 7),
            chunk("Nothing but the blood of Jesus.", "Tag", 8), chunk("Nothing but the blood of Jesus.", "Tag", 9),
        ], "PRE-CHORUS 1 sets \"Pre-Chorus 1\"; a bare section makes its empty cue; (2x) and x2 repeat the section, each copy a section of its own")
        XCTAssertEqual(sheet.sections, 10)
        XCTAssertTrue(sheet.hasBreaks)
    }

    func test_aTypedSheetInTheDocumentMakesACueOfEverySection() throws {
        let sheet = read(try Self.fixture("typed-nothing-but-the-blood"))
        XCTAssertEqual(sheet.chunks.map(\.section), ["Verse 1", "Pre-Chorus 1", "Chorus 1", "Interlude", "Verse 2", "Chorus 2", "Chorus 2", "Instrumental", "Tag", "Tag"],
                       "a section line breaks as a blank line does")
        XCTAssertEqual(sheet.chunks[3].text, "", "Interlude clears")
        XCTAssertEqual(sheet.chunks[5].text, "No other fount I know,\nNothing but the blood of Jesus.")
    }

    // MARK: - Section lines (E3, G-52)

    func test_aSectionLineInAnyCaseNumberedWithSpacesRoundIt() {
        let cases: [(String, String, Int)] = [
            ("Verse", "Verse", 1), ("verse 1", "Verse 1", 1), ("VERSE 1", "Verse 1", 1), (" CHORUS 2 ", "Chorus 2", 1),
            ("Verse 1:", "Verse 1", 1), ("[Chorus]", "Chorus", 1), ("(Bridge)", "Bridge", 1), ("[Verse 2:]", "Verse 2", 1),
            ("PRE-CHORUS 1", "Pre-Chorus 1", 1), ("Pre Chorus", "Pre-Chorus", 1), ("prechorus 2", "Pre-Chorus 2", 1),
            ("Verse1", "Verse 1", 1), ("Verse 01", "Verse 1", 1), ("intro", "Intro", 1), ("Tag", "Tag", 1), ("INTERLUDE ", "Interlude", 1),
            ("Instrumental", "Instrumental", 1), ("Outro", "Outro", 1), ("Ending:", "Ending", 1),
            ("Chorus (2x)", "Chorus", 2), ("CHORUS 2 (2x)", "Chorus 2", 2), ("Chorus x2", "Chorus", 2), ("Chorus 3X", "Chorus", 3),
            ("[Chorus] x2", "Chorus", 2), ("Chorus (x3):", "Chorus", 3), ("\u{A0}Bridge\u{A0}", "Bridge", 1),
        ]
        for (line, section, repeats) in cases {
            let found = LyricSheet.section(line, words: .english)
            XCTAssertEqual(found?.section, section, line)
            XCTAssertEqual(found?.repeats, repeats, line)
        }
    }

    func test_aLineThatSaysMoreThanASectionIsLyrics() {
        for line in ["Chorus of angels", "Versed in love", "Verse 1 and more", "The Bridge", "Verses", "Refrain", "Chorus 2 3", "2x", ""] {
            XCTAssertNil(LyricSheet.section(line, words: .english), line)
        }
    }

    func test_aRepeatMarkOnItsOwnLine() {
        for (line, count) in [("(2x)", 2), ("2x", 2), ("x2", 2), ("X3", 3), ("(x2)", 2), ("[2x]", 2), (" 2 x ", 2), ("×2", 2)] {
            XCTAssertEqual(LyricSheet.repeats(line, words: .english), count, line)
        }
        for line in ["x", "2", "Chorus x2", "2xx", "Max2"] {
            XCTAssertNil(LyricSheet.repeats(line, words: .english), line)
        }
    }

    func test_aRepeatRepeatsTheSectionSoFarAndAnUnsectionedOneRepeatsWhatCameBefore() {
        let sheet = read("Chorus\nOne\n\nTwo\n(2x)\nVerse 2\nThree", .paragraphs)
        XCTAssertEqual(sheet.chunks, [chunk("One", "Chorus", 0), chunk("Two", "Chorus", 0), chunk("One", "Chorus", 1), chunk("Two", "Chorus", 1),
                                      chunk("Three", "Verse 2", 2)])
        XCTAssertEqual(read("One\nTwo\nx2", .everyLine).chunks, [chunk("One"), chunk("Two"), chunk("One"), chunk("Two")])
        XCTAssertEqual(read("Instrumental\n(3x)\nVerse\nThree").chunks, [chunk("", "Instrumental", 0), chunk("", "Instrumental", 1),
                                                                         chunk("", "Instrumental", 2), chunk("Three", "Verse", 3)],
                       "a bare section repeated")
        // Area 25 reading — lines after a repeat mark inside a section go on in the last copy.
        XCTAssertEqual(read("Chorus\nOne\nx2\nTwo", .everyLine).chunks, [chunk("One", "Chorus", 0), chunk("One", "Chorus", 1), chunk("Two", "Chorus", 1)])
    }

    // MARK: - Breaks

    func test_aBlankLineIsEmptyOrOnlySpacesAndARunOfThemIsOneBreak() {
        let sheet = read("One\n  \u{A0}\t\n\n \nTwo")
        XCTAssertEqual(sheet.chunks, [chunk("One"), chunk("Two")])
        XCTAssertTrue(sheet.hasBreaks)
        XCTAssertFalse(sheet.leadingBreak)
    }

    func test_aPasteWithNoBlankLinesAndNoSectionLinesHasNoBreaks() {
        let sheet = read("\n\nOne\nTwo\nThree\nFour\nFive\n\n")
        XCTAssertFalse(sheet.hasBreaks, "blank lines before and after the text break nothing")
        XCTAssertEqual(sheet.lines, 5)
        XCTAssertEqual(sheet.chunks, [chunk("One\nTwo\nThree\nFour\nFive")])
        XCTAssertTrue(sheet.endsWithLine, "the paste ends with a line end, so what follows the caret starts a line of its own")
        XCTAssertTrue(sheet.leadingBreak, "a blank line before the text is a break at the caret, as typed")
        XCTAssertFalse(read("One\nTwo").endsWithLine)
    }

    func test_theSpacesWhereThePasteMeetsTheCaretsTextAreKept() {
        let sheet = read(" at all\n\nNot one ")
        XCTAssertEqual(sheet.chunks, [chunk("at all"), chunk("Not one")])
        XCTAssertEqual(sheet.leadingSpace, " ")
        XCTAssertEqual(sheet.trailingSpace, " ")
        XCTAssertEqual(read(" at all\n\nNot one \n").trailingSpace, "", "a paste ending a line meets nothing")
        XCTAssertEqual(read("Chorus\n at all").leadingSpace, "", "after a section line the first text starts a cue")
    }

    func test_twoLinesPerCueWithinEachParagraphAnOddLastLineAlone() {
        let sheet = read("One\nTwo\nThree\nFour\nFive\n\nSix\nSeven", .twoLines)
        XCTAssertEqual(sheet.chunks, [chunk("One\nTwo"), chunk("Three\nFour"), chunk("Five"), chunk("Six\nSeven")])
    }

    func test_everyLineABlankLineOnlyPartsTheText() {
        let sheet = read("One\nTwo\n\nThree", .everyLine)
        XCTAssertEqual(sheet.chunks, [chunk("One"), chunk("Two"), chunk("Three")], "G-52: a blank line makes no cue of its own")
    }

    func test_plainTextHasOneKindOfLineEnd() {
        XCTAssertEqual(LyricSheet.plain("a\r\nb\rc\u{2028}d\u{0B}e"), "a\nb\nc\nd\ne")
    }
}
