import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 7 §2, Spec 10 §6 and §10, and Spec 11 §4 and §5 as corrected
/// 2026-12-07 (Area 25) — sections as the app finds, colors and edits them:
/// each section's start, its name and its color in the show grid, the cue
/// grid's band and the text editor; the Section menus and what they send; the
/// carry-forward, a new cue, a split and a paste keeping or making sections;
/// the Undo menu's names. Spec 10 §18 and Spec 11 §13, "Area 25, sections".
/// On the recorded list 42: cues 1 to 3 Verse 1, cue 4 Chorus, none with an
/// identity, as every list from before Area 25.
@MainActor
final class SectionAppTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    nonisolated static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "5ec70000-0000-4000-8000-%012d", n)) ?? UUID() }
    nonisolated static func u(_ uuid: UUID) -> String { uuid.uuidString.lowercased() }

    /// List 42 after Duplicate Section on its Chorus: cue 5 the copy, a Chorus of its own (identity 1).
    static func copied(own hue: String? = nil) throws -> ListDocument {
        var document = try Recorded.list("list-42")
        var copy = document.list.cues[3]
        copy.uuid = id(99)
        copy.sectionUuid = id(1)
        copy.sectionHue = hue
        document.list.cues.append(copy)
        return document
    }

    /// The commands a sending holds, in their canonical text (CLAUDE.md, "printed and parsed in canonical text").
    func texts(_ sending: Sending?) -> [String] {
        sending?.commands.compactMap { CommandText.print($0) } ?? []
    }

    /// The cues a sending inserts, read back from their values.
    func inserted(_ sending: Sending?) -> [Cue] {
        sending?.commands.compactMap { command in
            guard case .edit(let edit) = command, case .insert("cues", _, let value) = edit.action else { return nil }
            return try? JSONCoding.decode(Cue.self, from: value)
        } ?? []
    }

    // MARK: - Where each section starts, and its color (Spec 7 §2, Spec 10 §6)

    func test_aSectionAndItsCopySideBySideAreTwoSpansEachWithItsStart() throws {
        let spans = SectionSpan.of(try Self.copied().list.cues, names: [:])
        XCTAssertEqual(spans.map(\.name), ["Verse 1", "Chorus", "Chorus"])
        XCTAssertEqual(spans.map(\.first), [0, 3, 4])
        XCTAssertEqual(spans.map(\.count), [3, 1, 1])
        XCTAssertEqual(spans.map(\.hue), [SectionHue.teal.index, SectionHue.violet.index, SectionHue.violet.index])
        XCTAssertEqual(spans.map(\.identity), [nil, nil, Self.id(1)])
        XCTAssertEqual(SectionSpan.at(2, in: spans)?.first, 0)
        XCTAssertEqual(SectionSpan.at(4, in: spans)?.identity, Self.id(1))
        XCTAssertNil(SectionSpan.at(9, in: spans))
    }

    /// "A section takes its own hue, else its name's, else an automatic one"; an unknown name counts as none.
    func test_theColorIsTheSectionsOwnThenItsNamesThenTheAutomaticOne() throws {
        let spans = SectionSpan.of(try Self.copied(own: "sky").list.cues, names: ["chorus": "lime", "verse": "plaid"])
        XCTAssertEqual(spans.map(\.hue), [SectionHue.teal.index, SectionHue.lime.index, SectionHue.sky.index])
        XCTAssertEqual(spans.map(\.own), [nil, nil, .sky])
        XCTAssertEqual(spans.map(\.named), [nil, .lime, .lime])
        XCTAssertEqual(spans.map(\.automatic), [.teal, .violet, .violet])
        // "NAME is the section's name without a number at its end, so Verse 1's says Color for Every "Verse"."
        XCTAssertEqual(spans.map(\.menuName), ["Verse", "Chorus", "Chorus"])
        XCTAssertEqual(SectionSpan.menuName("Pre-Chorus 2"), "Pre-Chorus")
        XCTAssertEqual(SectionSpan.menuName("Verse12"), "Verse")
    }

    /// Spec 10 §18 — "each section's first cell has its start ... and its resolved hue, its own, then its name's,
    /// then the automatic one, and every other cell the 3-point edge".
    func test_eachShowCellCarriesItsSectionsStartAndColor() throws {
        var inputs = try Recorded.inputs(.list(Recorded.list42))
        var document = try Self.copied()
        document.list.cues[1].section = " "
        inputs.lists[Recorded.list42] = document
        var info = inputs.catalog?.info ?? LibraryInfo()
        info.sectionHues = ["verse": "magenta"]
        inputs.catalog?.info = info
        let cells = try XCTUnwrap(GridModel.make(inputs).sections.first).cells
        XCTAssertEqual(cells.map(\.startsSection), [true, false, true, true, true], "a blank name parts Verse 1 and is no section")
        XCTAssertEqual(cells.map(\.hue), [SectionHue.magenta.index, nil, SectionHue.magenta.index, SectionHue.violet.index, SectionHue.violet.index])
        XCTAssertEqual(cells.map(\.section), ["Verse 1", nil, "Verse 1", "Chorus", "Chorus"])
    }

    /// Spec 11 §4 — "over each section (Spec 7 §2), a rule of its color"; and the headers say where one starts.
    func test_theBandIsDrawnPerSection() throws {
        var inputs = try Recorded.inputs(.list(Recorded.list42))
        let document = try Self.copied(own: "lilac")
        inputs.lists[Recorded.list42] = document
        let catalog = try XCTUnwrap(inputs.catalog)
        let section = try XCTUnwrap(GridModel.make(inputs).sections.first)
        let grid = CueGridModel.make(document: document, section: section, catalog: catalog, media: try Recorded.media(), folds: [:])
        XCTAssertEqual(grid.runs.map(\.first), [0, 3, 4])
        XCTAssertEqual(grid.runs.map(\.count), [3, 1, 1])
        XCTAssertEqual(grid.runs.map(\.hue), [SectionHue.teal.index, SectionHue.violet.index, SectionHue.lilac.index])
        XCTAssertEqual(grid.headers.map(\.startsSection), [true, false, false, true, true])
    }

    /// Spec 11 §5 — "at each section's first chunk ... its name in a tag of its color ... and a 3-point bar of that
    /// color running down ... beside the section's chunks ... to 10 points short of its last chunk's end".
    func test_theTextMarginKnowsEachSectionsStartItsEndAndItsColor() throws {
        let catalog = try Recorded.catalog()
        let document = TextDocument.make(list: try Self.copied().list, channel: 2, catalog: catalog, media: try Recorded.media())
        XCTAssertEqual(document.chunks.map(\.startsRun), [true, false, false, true, true])
        XCTAssertEqual(document.chunks.map(\.endsRun), [false, false, true, true, true])
        XCTAssertEqual(document.chunks.map(\.hue), [SectionHue.teal.index, SectionHue.teal.index, SectionHue.teal.index,
                                                    SectionHue.violet.index, SectionHue.violet.index], "the bar runs beside every chunk")
        XCTAssertEqual(document.chunks.map(\.section), ["Verse 1", "Verse 1", "Verse 1", "Chorus", "Chorus"])
    }

    // MARK: - Edits that keep a cue in its section (Spec 7 §2, Spec 11 §4–§5)

    /// "A new cue ... and the section of the cue before it, with its identity and hue, so it joins that section".
    func test_aNewCueJoinsTheSectionOfTheCueBeforeIt() throws {
        let list = try Self.copied(own: "sky").list
        let made = try XCTUnwrap(inserted(CueEdits.newCue(uuid: Self.id(50), after: list.cues[4], in: list)).first)
        XCTAssertEqual(made.section, "Chorus")
        XCTAssertEqual(made.sectionUuid, Self.id(1))
        XCTAssertEqual(made.sectionHue, "sky")
        let plain = try XCTUnwrap(inserted(CueEdits.newCue(uuid: Self.id(51), after: list.cues[1], in: list)).first)
        XCTAssertEqual(plain.section, "Verse 1")
        XCTAssertNil(plain.sectionUuid, "a section from before identities")
    }

    /// "set on one cue, it is set too on the cues after it in its section (Spec 7 §2) ... they keep their identity
    /// and hue". Area 25 reading: a cue in no section carries the name on to the cues after it in none, as before.
    func test_aSectionNameCarriesForwardWithinItsSection() throws {
        let list = try Self.copied().list
        let c = Recorded.cues42
        XCTAssertEqual(texts(CueEdits.sectionRun("Bridge", from: list.cues[3], in: list)), ["edit list 42 cue \(c[3]) section \"Bridge\""],
                       "the copy after it is a section of its own")
        XCTAssertEqual(texts(CueEdits.sectionRun("Verse 2", from: list.cues[1], in: list)),
                       ["edit list 42 cue \(c[1]) section \"Verse 2\"", "edit list 42 cue \(c[2]) section \"Verse 2\""])
        var bare = list
        for index in 1...3 { bare.cues[index].section = nil }
        XCTAssertEqual(texts(CueEdits.sectionRun("Tag", from: bare.cues[1], in: bare)),
                       ["edit list 42 cue \(c[1]) section \"Tag\"", "edit list 42 cue \(c[2]) section \"Tag\"", "edit list 42 cue \(c[3]) section \"Tag\""],
                       "the cues after it in no section, up to the copy")
    }

    /// Spec 5 §5 — a split's new cue has "the same section with its identity and hue".
    func test_aSplitKeepsTheSectionWithItsIdentityAndHue() throws {
        let list = try Self.copied(own: "lime").list
        let catalog = try Recorded.catalog()
        let document = TextDocument.make(list: list, channel: 2, catalog: catalog, media: try Recorded.media())
        let side = TextSide(chunk: document.chunks[4], cue: list.cues[4], text: "Great is Thy faithfulness!\nGreat is Thy faithfulness!")
        let split = TextBreaks.split(side, at: 27, index: 4, uuid: Self.id(60), list: 42, channel: 2)
        XCTAssertEqual(split.cue.section, "Chorus")
        XCTAssertEqual(split.cue.sectionUuid, Self.id(1))
        XCTAssertEqual(split.cue.sectionHue, "lime")
    }

    // MARK: - Pastes that make sections (Spec 11 §5)

    /// "A line that is only a section name ... starts a section of its own"; "each copy [a repeat makes] with new
    /// uuids and a section identity of its own".
    func test_eachSectionLineAndEachRepeatMakesASectionOfItsOwn() throws {
        let sheet = LyricSheet.read("Chorus\nOne\n\nTwo\n(2x)\nVerse 2\nThree", breaking: .paragraphs, words: .english)
        XCTAssertEqual(sheet.chunks.map(\.run), [0, 0, 1, 1, 2])
        XCTAssertEqual(sheet.sections, 3)
        XCTAssertEqual(LyricSheet.read("One\nTwo\nx2", breaking: .everyLine, words: .english).chunks.map(\.run), [nil, nil, nil, nil],
                       "a repeat of text in no section makes none")
        var empty = try Recorded.list("list-42").list
        empty.cues = []
        let identities = (1...3).map { Self.id(20 + $0) }
        let result = try XCTUnwrap(TextPaste.intoEmpty(sheet, uuids: (1...5).map { Self.id(30 + $0) }, identities: identities, list: empty, channel: 2))
        let made = inserted(result.sending)
        XCTAssertEqual(made.map(\.section), ["Chorus", "Chorus", "Chorus", "Chorus", "Verse 2"])
        XCTAssertEqual(made.map(\.sectionUuid), [Self.id(21), Self.id(21), Self.id(22), Self.id(22), Self.id(23)])
        XCTAssertEqual(SectionSpan.of(made, names: [:]).map(\.count), [2, 2, 1], "the repeat is a Chorus of its own")
    }

    /// "Into a chunk ... with the section a section line gave it, or the chunk's with its identity and hue".
    func test_aPasteIntoAChunkKeepsTheChunksSectionOrMakesTheOnesItNames() throws {
        var list = try Recorded.list("list-42").list
        for index in 0...2 {
            list.cues[index].sectionUuid = Self.id(7)
            list.cues[index].sectionHue = "lilac"
        }
        let document = TextDocument.make(list: list, channel: 2, catalog: try Recorded.catalog(), media: try Recorded.media())
        let side = TextSide(chunk: document.chunks[1], cue: list.cues[1], text: "There is no shadow")
        let sheet = LyricSheet.read("One\n\nTwo\nChorus\nThree", breaking: .paragraphs, words: .english)
        let result = try XCTUnwrap(TextPaste.intoChunk(sheet, side: side, before: "There is no shadow", after: "", index: 1,
                                                       uuids: [Self.id(40), Self.id(41)], identities: [Self.id(42)], list: list, channel: 2))
        let made = inserted(result.sending)
        XCTAssertEqual(made.map(\.section), ["Verse 1", "Chorus"])
        XCTAssertEqual(made.map(\.sectionUuid), [Self.id(7), Self.id(42)])
        XCTAssertEqual(made.map(\.sectionHue), ["lilac", nil])
    }

    // MARK: - The menus and what they send (Spec 10 §6, Spec 11 §4)

    func test_theSectionEditsInTheirTextForms() {
        let cue = Self.id(5)
        XCTAssertEqual(texts(Edits.sectionStart(list: 42, cue: cue)), ["edit list 42 cue \(Self.u(cue)) section start"])
        XCTAssertEqual(texts(Edits.sectionJoin(list: 42, cue: cue)), ["edit list 42 cue \(Self.u(cue)) section join"])
        XCTAssertEqual(texts(Edits.sectionHue(.sky, list: 42, cue: cue)), ["edit list 42 cue \(Self.u(cue)) section hue sky"])
        XCTAssertEqual(texts(Edits.sectionHue(nil, list: 42, cue: cue)), ["edit list 42 cue \(Self.u(cue)) section hue null"])
        // "Color for Every "NAME" ▸ offers the same for the name's key".
        XCTAssertEqual(texts(Edits.nameHue(.violet, name: "Chorus 2")), ["edit library sectionHues.chorus \"violet\""])
        XCTAssertEqual(texts(Edits.nameHue(nil, name: "Pre-Chorus")), ["edit library unset sectionHues.prechorus"])
    }

    /// Spec 10 §6 — "A cue's menu: ... Section ▸ Duplicate Section ..., Color ▸ and Color for Every "NAME" ▸".
    /// "Color ▸ offers Automatic, then the eight hues, each with its swatch, and checks the section's own ...
    /// Automatic's swatch is the color the section falls back to."
    func test_aShowCuesMenuHasASectionSubmenuWithTheTwoColorMenus() throws {
        let spans = SectionSpan.of(try Self.copied(own: "sky").list.cues, names: ["chorus": "lime"])
        let menu = Menus.cue(Menus.CueContext(section: spans[2], index: 4, canJoin: true))
        let section = try XCTUnwrap(menu.first { $0.kind == .sectionMenu })
        XCTAssertFalse(menu.contains { $0.kind == .duplicateSection }, "Duplicate Section moves into Section ▸")
        XCTAssertEqual(section.children.map(\.kind), [.duplicateSection, .separator, .sectionColorMenu, .nameColorMenu], "show mode has no Start or Join")
        let own = section.children[2].children
        XCTAssertEqual(own.map(\.kind), [.sectionColor(nil), .separator] + (0..<8).map { .sectionColor($0) })
        XCTAssertEqual(own.filter(\.isOn).map(\.kind), [.sectionColor(SectionHue.sky.index)])
        XCTAssertEqual(own.first?.swatch, SectionHue.lime.index, "Automatic falls back to the name's")
        let named = section.children[3]
        XCTAssertEqual(named.name, "Chorus")
        XCTAssertEqual(named.children.filter(\.isOn).map(\.kind), [.nameColor(SectionHue.lime.index)])
        XCTAssertEqual(named.children.first?.swatch, SectionHue.violet.index, "the name's Automatic falls back to the automatic hue")
    }

    /// Spec 11 §4 — the header's Section ▸ adds "Start Section Here (... disabled on a section's first cue), Join
    /// with Section Before (as on the band)"; the band's menu has Join and no Start; a cue in no section has no
    /// section to color.
    func test_editModesHeaderAndBandMenus() throws {
        let spans = SectionSpan.of(try Self.copied().list.cues, names: [:])
        let header = Menus.section(spans[0], at: 1, canJoin: false, edit: nil, place: .header)
        XCTAssertEqual(header.map(\.kind), [.duplicateSection, .startSection, .joinSection, .separator, .sectionColorMenu, .nameColorMenu])
        XCTAssertEqual(header.map(\.isEnabled), [true, true, false, true, true, true], "inside Verse 1: Start; nothing before it to join")
        let first = Menus.section(spans[0], at: 0, canJoin: false, edit: nil, place: .header)
        XCTAssertEqual(first[1].reason, .startsSection)
        let copy = Menus.section(spans[2], at: 4, canJoin: true, edit: nil, place: .band)
        XCTAssertEqual(copy.map(\.kind), [.duplicateSection, .joinSection, .separator, .sectionColorMenu, .nameColorMenu])
        XCTAssertTrue(copy[1].isEnabled, "the Chorus before it can take it")
        let none = Menus.section(nil, at: 1, canJoin: false, edit: nil, place: .header)
        XCTAssertEqual(none.filter { $0.kind != .separator }.map(\.reason), [nil, .noSection, .noSection, .noSection, .noSection])
        let locked = Menus.section(spans[1], at: 3, canJoin: false, edit: .unavailable(.locked), place: .header)
        XCTAssertTrue(locked.filter { $0.kind != .separator }.allSatisfy { !$0.isEnabled })
    }

    /// "Join with Section Before (`… section join`), enabled when the section just before has the same name".
    func test_aSectionCanJoinOnlyTheOneJustBeforeItOfItsName() throws {
        let cues = try Self.copied().list.cues
        let spans = SectionSpan.of(cues, names: [:])
        XCTAssertEqual(spans.indices.map { SectionSpan.canJoin(spans[$0], in: spans) }, [false, false, true])
    }

    // MARK: - The Undo menu (Spec 10 §10, Spec 9 §5)

    /// "Undo Start Section, Undo Join Sections, Undo Section Color ... (a section verb's step is named by the verb,
    /// Spec 9 §5, so Duplicate Section reads Undo Duplicate (3 changes)".
    func test_theUndoMenuNamesTheSectionVerbs() {
        let cue = "22bb0000-0000-4000-8000-000000000002"
        func title(_ verb: String, _ commands: Int) -> String {
            EditWording.menuTitle(undo: true, step: HistoryStatus.Step(group: "g-1", commands: commands, source: "ui",
                                                                       text: "edit list 42 cue \(cue) section \(verb)"))
        }
        XCTAssertEqual(title("start", 2), "Undo Start Section (2 changes)")
        XCTAssertEqual(title("join", 1), "Undo Join Sections")
        XCTAssertEqual(title("hue sky", 3), "Undo Section Color (3 changes)")
        XCTAssertEqual(title("duplicate", 3), "Undo Duplicate (3 changes)")
        XCTAssertEqual(HistoryKind.of(text: "edit list 42 cue \(cue) section remove"), .remove)
    }
}
