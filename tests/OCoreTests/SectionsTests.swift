import Foundation
import XCTest
@testable import OCore

/// Spec 7 §2 — Sections, as corrected 2026-12-07 for Area 25: what one
/// section is, its start, and its color. Spec 7 §10, "Sections (Area 25)".
final class SectionsTests: XCTestCase {
    private func id(_ n: Int) -> UUID { FixtureLibrary.uuid("5ec7", n) }

    private func cue(_ n: Int, _ section: String?, _ identity: Int? = nil, hue: String? = nil) -> Cue {
        Cue(uuid: FixtureLibrary.uuid("c0e", n), label: "Cue \(n)", section: section, sectionUuid: identity.map(id), sectionHue: hue)
    }

    private func shape(_ cues: [Cue]) -> [String] {
        Sections.runs(of: cues).map { "\($0.name) \($0.range.lowerBound + 1)-\($0.range.upperBound)" }
    }

    /// "a list from before identities reads as it always has, each run of one
    /// name one section": the fixture lists, which have no identities, read as
    /// runs of one name ignoring case, as the engine's verbs read them before.
    func test_everyFixtureListsSectionsAreWhatTheyWere() {
        let (library, _, _) = FixtureLibrary.load()
        XCTAssertFalse(library.lists.isEmpty)
        for list in library.lists {
            // The rule before identities: a run of one name, ignoring case.
            var before: [(name: String, from: Int, to: Int)] = []
            for (index, cue) in list.cues.enumerated() {
                guard let name = cue.section, !name.allSatisfy(\.isWhitespace) else { continue }
                if let last = before.last, last.to == index, last.name.lowercased() == name.lowercased() {
                    before[before.count - 1].to = index + 1
                } else {
                    before.append((name, index + 1, index + 1))
                }
            }
            XCTAssertEqual(shape(list.cues), before.map { "\($0.name) \($0.from)-\($0.to)" }, "list \(list.number)")
        }
        let faithfulness = library.lists.first { $0.number == 42 }
        XCTAssertEqual(faithfulness.map { shape($0.cues) }, ["Verse 1 1-3", "Chorus 4-4"])
    }

    /// "Two sections of one name side by side stay two."
    func test_twoNeighborsOfOneNameWithTwoIdentitiesAreTwoSections() {
        let cues = [cue(1, "Chorus", 1), cue(2, "Chorus", 1), cue(3, "Chorus", 2), cue(4, "Chorus", 2)]
        XCTAssertEqual(shape(cues), ["Chorus 1-2", "Chorus 3-4"])
        XCTAssertEqual(Sections.runs(of: cues).map(\.identity), [id(1), id(2)])
    }

    /// "A cue with no identity belongs with the cues of its name just before it."
    func test_aCueWithoutAnIdentityJoinsTheRunOfItsNameBeforeIt() {
        XCTAssertEqual(shape([cue(1, "Chorus", 1), cue(2, "Chorus"), cue(3, "Chorus", 1)]), ["Chorus 1-3"])
        XCTAssertEqual(shape([cue(1, "Chorus"), cue(2, "Chorus"), cue(3, "Chorus")]), ["Chorus 1-3"], "a list from before identities")
        // An identity after cues that have none starts a section: that is how a start parts an older list.
        XCTAssertEqual(shape([cue(1, "Chorus"), cue(2, "Chorus"), cue(3, "Chorus", 7), cue(4, "Chorus")]), ["Chorus 1-2", "Chorus 3-4"])
        // A cue without an identity joins only the name just before it.
        XCTAssertEqual(shape([cue(1, "Verse", 1), cue(2, "Chorus"), cue(3, "Verse")]), ["Verse 1-1", "Chorus 2-2", "Verse 3-3"])
    }

    /// "Cues in a row are one section when their names match, ignoring case";
    /// "A cue whose name is empty or only spaces is in no section."
    func test_namesCompareIgnoringCaseAndAnEmptyOrBlankNameIsNoSection() {
        XCTAssertEqual(shape([cue(1, "Chorus"), cue(2, "CHORUS"), cue(3, "chorus")]), ["Chorus 1-3"], "the first cue spells the name")
        XCTAssertEqual(shape([cue(1, ""), cue(2, ""), cue(3, "  "), cue(4, nil)]), [])
        XCTAssertEqual(shape([cue(1, "Verse"), cue(2, ""), cue(3, "Verse")]), ["Verse 1-1", "Verse 3-3"], "a cue in no section parts its neighbors")
        XCTAssertNil(Sections.name(of: cue(1, " ")))
        XCTAssertEqual(Sections.name(of: cue(1, "Bridge")), "Bridge")
    }

    func test_eachSectionsFirstCueIsItsStart() {
        let cues = [cue(1, "Verse 1"), cue(2, "Verse 1"), cue(3, "Chorus", 1), cue(4, nil), cue(5, "Chorus", 1), cue(6, "Chorus", 2)]
        XCTAssertEqual((0..<cues.count).filter { Sections.startsSection(at: $0, in: cues) }, [0, 2, 4, 5])
        XCTAssertEqual(Sections.run(around: 1, in: cues)?.range, 0..<2)
        XCTAssertNil(Sections.run(around: 3, in: cues))
        XCTAssertNil(Sections.run(around: 9, in: cues))
    }

    /// "Its color: the section's own hue, its first cue's `sectionHue`; else
    /// its name's, from `library.json`'s `sectionHues` under the name's key
    /// ...; else the automatic hue Spec 10 §6 gives the name." An unknown name
    /// counts as none.
    func test_theResolvedHueIsTheSectionsOwnThenItsNamesThenTheAutomaticOne() throws {
        let names = ["chorus": "sky", "verse": "lilac", "bridge": "plaid"]
        let chorus = try XCTUnwrap(Sections.runs(of: [cue(1, "Chorus", 1, hue: "lime"), cue(2, "Chorus", 1, hue: "teal")]).first)
        XCTAssertEqual(chorus.hue(names: names), .lime, "its own, the first cue's")
        XCTAssertEqual(try XCTUnwrap(Sections.runs(of: [cue(1, "Chorus 2")]).first).hue(names: names), .sky, "its name's, by the key")
        XCTAssertEqual(try XCTUnwrap(Sections.runs(of: [cue(1, "VERSE 1")]).first).hue(names: names), .lilac)
        XCTAssertEqual(try XCTUnwrap(Sections.runs(of: [cue(1, "Bridge")]).first).hue(names: names), .magenta, "an unknown name counts as none")
        XCTAssertEqual(try XCTUnwrap(Sections.runs(of: [cue(1, "Chorus", 1, hue: "neon")]).first).hue(names: names), .sky)
        XCTAssertEqual(try XCTUnwrap(Sections.runs(of: [cue(1, "Tag")]).first).hue(names: [:]), .lime, "automatic")
    }

    /// Spec 10 §6 — "common section names (Verse, Chorus, Bridge, Pre-chorus,
    /// Tag, Intro, Outro) always taking teal, violet, magenta, indigo, lime,
    /// sky and slate". Moved from the app's SectionHueTests, unchanged.
    func test_theCommonSectionNamesAlwaysTakeTheSameHue() {
        XCTAssertEqual(["Verse", "Chorus", "Bridge", "Pre-chorus", "Tag", "Intro", "Outro"].map(SectionHue.index), [0, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(["Verse", "Chorus", "Bridge", "Pre-chorus", "Tag", "Intro", "Outro"].map(SectionHue.automatic),
                       [.teal, .violet, .magenta, .indigo, .lime, .sky, .slate])
        XCTAssertEqual(SectionHue.allCases.map(\.rawValue), ["teal", "violet", "magenta", "indigo", "lime", "sky", "slate", "lilac"])
        XCTAssertEqual(SectionHue(index: 7), .lilac)
        XCTAssertNil(SectionHue(index: 8))
    }

    /// Spec 7 §2 — "A name's key is the name without its case, its spaces,
    /// hyphens and underscores, or a number at its end".
    func test_aNameIsComparedWithoutItsCaseItsSpacesOrANumberAfterIt() {
        XCTAssertEqual(SectionHue.index(for: "Verse 2"), 0)
        XCTAssertEqual(SectionHue.index(for: "VERSE"), 0)
        XCTAssertEqual(SectionHue.index(for: "Pre Chorus"), 3)
        XCTAssertEqual(SectionHue.index(for: "prechorus 1"), 3)
        XCTAssertEqual(SectionHue.key("Chorus 12"), "chorus")
        XCTAssertEqual(SectionHue.key("Pre_Chorus-2"), "prechorus")
    }

    func test_anyOtherNameTakesAHueByAHashThatNeverChanges() {
        // FNV-1a over the key's UTF-8, modulo eight: the same on every Mac and at every launch.
        XCTAssertEqual(SectionHue.index(for: "Refrain"), SectionHue.index(for: "refrain 2"))
        XCTAssertEqual(SectionHue.index(for: "Refrain"), 0)
        XCTAssertEqual(SectionHue.index(for: "Out"), 7)
        for name in ["Refrain", "Out", "Vamp", "Ending", "Interlude", "Turnaround", ""] {
            XCTAssertTrue((0..<SectionHue.count).contains(SectionHue.index(for: name)), name)
        }
    }

    /// Spec 3 §5 — "the section the pointer's place is in, else the first
    /// after its place, else the last before it"; with no place, the first.
    func test_theNearestSectionOfANameFromAPlace() {
        let cues = [cue(1, "Verse 1", 1), cue(2, "Chorus", 2), cue(3, "Chorus", 2), cue(4, "Verse 2", 3),
                    cue(5, "Chorus", 4), cue(6, "Chorus", 5), cue(7, "Chorus", 5)]
        XCTAssertEqual(Sections.nearest(named: "chorus", in: cues)?.start, 1, "no place: the first")
        XCTAssertEqual(Sections.nearest(named: "Chorus", in: cues, at: 2)?.start, 1, "inside one: that one")
        XCTAssertEqual(Sections.nearest(named: "Chorus", in: cues, at: 6)?.start, 5, "inside the copy: the copy")
        XCTAssertEqual(Sections.nearest(named: "Chorus", in: cues, at: 3)?.start, 4, "before one: the next")
        XCTAssertEqual(Sections.nearest(named: "Verse 1", in: cues, at: 5)?.start, 0, "after the last: the last before")
        XCTAssertNil(Sections.nearest(named: "Bridge", in: cues, at: 2))
        // A live cue that is gone: its place lies after a position.
        XCTAssertEqual(Sections.nearest(named: "Chorus", in: cues, after: 1)?.start, 1, "between two cues of one section: that one")
        XCTAssertEqual(Sections.nearest(named: "Chorus", in: cues, after: 2)?.start, 4, "after a section's last cue: the next")
        XCTAssertEqual(Sections.nearest(named: "Chorus", in: cues, after: -1)?.start, 1, "at the top")
        XCTAssertEqual(Sections.nearest(named: "Verse 2", in: cues, after: 6)?.start, 3)
    }
}
