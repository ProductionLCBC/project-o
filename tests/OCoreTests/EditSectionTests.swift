import Foundation
import XCTest
@testable import OCore

/// Spec 5 §4 as corrected 2026-12-07 (Area 25) — `edit.section` "Acts on the
/// cue's section (Spec 7 §2)", with `start`, `join` and `hue` beside
/// `duplicate`, `move` and `remove`; a cue's `sectionUuid` and `sectionHue`;
/// and `edit library sectionHues.KEY`. Spec 7 §10, "Sections (Area 25)".
/// The fixture's list 42: cues 1 to 3 "Verse 1", cue 4 "Chorus", none with
/// an identity, as every list from before Area 25.
final class EditSectionTests: XCTestCase {
    typealias F = FixtureLibrary

    static func u(_ uuid: UUID) -> String { uuid.uuidString.lowercased() }
    static func cue(_ n: Int) -> String { u(F.list42Cues[n - 1]) }

    func shape(_ edits: Edits) -> [String] {
        Sections.runs(of: edits.list(42)?.cues ?? []).map { "\($0.name) \($0.range.lowerBound + 1)-\($0.range.upperBound)" }
    }

    // MARK: - duplicate, move, remove

    /// "`duplicate` copies it to just after itself with new uuids and a new
    /// section identity, keeping its name and its own hue". Spec 7 §2 —
    /// "Two sections of one name side by side stay two", so a second
    /// duplicate, a move or a remove on the copy takes only it.
    func test_aDuplicatedSectionIsASectionOfItsOwn() throws {
        var edits = Edits()
        let duplicated = edits.apply("edit list 42 cue \(Self.cue(2)) section duplicate")
        XCTAssertEqual(duplicated.map(\.logged.cmd), ["edit.insert", "edit.insert", "edit.insert"], "logged as the cue edits it makes")
        XCTAssertEqual(shape(edits), ["Verse 1 1-3", "Verse 1 4-6", "Chorus 7-7"])
        let cues = try XCTUnwrap(edits.list(42)?.cues)
        XCTAssertEqual(cues[3...5].map(\.uuid), (1...3).map(Edits.pick), "the copies' uuids first")
        XCTAssertEqual(Set(cues[3...5].map(\.sectionUuid)), [Edits.pick(4)], "then the copy's identity")
        XCTAssertEqual(cues[0...2].map(\.sectionUuid), [nil, nil, nil], "the original is as it was")

        // A second duplicate of the copy takes the copy alone, and goes after it.
        let again = edits.apply("edit list 42 cue \(Self.u(Edits.pick(2))) section duplicate")
        XCTAssertEqual(again.count, 3)
        XCTAssertEqual(shape(edits), ["Verse 1 1-3", "Verse 1 4-6", "Verse 1 7-9", "Chorus 10-10"])

        // A move or a remove of one copy takes only it.
        var moving = edits
        moving.apply("edit list 42 cue \(Self.u(Edits.pick(1))) section move 0")
        XCTAssertEqual(moving.list(42)?.cues.prefix(3).map(\.uuid), (1...3).map(Edits.pick))
        XCTAssertEqual(moving.list(42)?.cues.count, 10)
        var removing = edits
        XCTAssertEqual(removing.apply("edit list 42 cue \(Self.u(Edits.pick(3))) section remove").count, 3)
        XCTAssertEqual(removing.list(42)?.cues.count, 7)
        XCTAssertEqual(removing.list(42)?.cues.prefix(3).map(\.uuid), Array(F.list42Cues.prefix(3)), "the original stays")
    }

    /// Spec 7 §2 — "`section duplicate`'s copy, which keeps the original's
    /// name and its own hue if it has one".
    func test_aDuplicateKeepsTheOriginalsOwnHue() throws {
        var edits = Edits()
        edits.apply("edit list 42 cue \(Self.cue(4)) section hue lime")
        edits.apply("edit list 42 cue \(Self.cue(4)) section duplicate")
        XCTAssertEqual(edits.list(42)?.cues.map(\.sectionHue), [nil, nil, nil, "lime", "lime"])
        XCTAssertEqual(shape(edits), ["Verse 1 1-3", "Chorus 4-4", "Chorus 5-5"])
    }

    /// Spec 7 §2 — "Moving ... or removing one cue never changes another's section."
    func test_movingOrRemovingOneCueChangesNoOtherCuesSection() throws {
        var edits = Edits()
        edits.apply("edit list 42 cue \(Self.cue(2)) section duplicate")
        let before = edits.list(42)?.cues.map(\.sectionUuid)
        edits.apply("edit list 42 cue \(Self.u(Edits.pick(1))) move 6")
        XCTAssertEqual(edits.list(42)?.cues.map(\.sectionUuid).sorted { "\(String(describing: $0))" < "\(String(describing: $1))" },
                       before?.sorted { "\(String(describing: $0))" < "\(String(describing: $1))" })
        XCTAssertEqual(shape(edits), ["Verse 1 1-3", "Verse 1 4-5", "Chorus 6-6", "Verse 1 7-7"], "the moved cue keeps its identity")
        edits.apply("edit list 42 cue \(Self.u(Edits.pick(2))) remove")
        XCTAssertEqual(shape(edits), ["Verse 1 1-3", "Verse 1 4-4", "Chorus 5-5", "Verse 1 6-6"])
    }

    /// Spec 7 §2 — "A section moved whole stays whole, and apart from a section
    /// of its name beside it until `section join` merges them." A section with
    /// no identity would run on from one of its name before it, so the move
    /// gives it one; and a remove keeps the sections either side of it apart
    /// (Area 25 reading).
    func test_aMovedOrRemovedSectionLeavesNoTwoSectionsRunningTogether() throws {
        var edits = Edits()
        // Verse 1, Chorus, Verse 1, none with an identity, as a list from before.
        edits.apply("edit list 42 insert cues 4 { \"label\": \"Again\", \"section\": \"Verse 1\", \"uuid\": \"\(Self.u(F.uuid("c0c0", 1)))\" }")
        XCTAssertEqual(shape(edits), ["Verse 1 1-3", "Chorus 4-4", "Verse 1 5-5"])
        var moving = edits
        let moved = moving.apply("edit list 42 cue \(Self.u(F.uuid("c0c0", 1))) section move 3")
        XCTAssertEqual(shape(moving), ["Verse 1 1-3", "Verse 1 4-4", "Chorus 5-5"], "still two sections of Verse 1")
        XCTAssertEqual(moved.map(\.logged.cmd), ["edit.move", "edit.set"])
        XCTAssertEqual(moving.list(42)?.cues[3].sectionUuid, Edits.pick(1))
        var removing = edits
        removing.apply("edit list 42 cue \(Self.cue(4)) section remove")
        XCTAssertEqual(shape(removing), ["Verse 1 1-3", "Verse 1 4-4"], "the Verse 1 either side stay two")
        XCTAssertEqual(removing.list(42)?.cues.map(\.sectionUuid), [nil, nil, nil, Edits.pick(1)])
        // Undone, the list is as it was.
        assertRoundTrip(["edit list 42 insert cues 4 { \"label\": \"Again\", \"section\": \"Verse 1\" }", "edit list 42 cue \(Self.cue(4)) section remove"])
    }

    /// Spec 7 §2 — "A cue whose name is empty or only spaces is in no section":
    /// the engine counted "" as one. A cue in no section is moved, removed and
    /// duplicated alone, as before.
    func test_anEmptyNameIsNoSection() throws {
        var edits = Edits()
        edits.apply("edit list 42 cue \(Self.cue(3)) section \"\"")
        edits.apply("edit list 42 cue \(Self.cue(4)) section \"\"")
        XCTAssertEqual(edits.apply("edit list 42 cue \(Self.cue(3)) section remove").count, 1, "the two empty names are no section")
        XCTAssertEqual(edits.apply("edit list 42 cue \(Self.cue(4)) section duplicate").count, 1)
        XCTAssertEqual(edits.list(42)?.cues.last?.sectionUuid, nil, "a cue in no section gets no identity")
    }

    // MARK: - start, join, hue

    /// "`start` makes this cue and the rest of its section a section of its
    /// own, with a new identity". So Start Section Here parts a run an earlier
    /// duplicate merged (Spec 7 §2, "Lists from before").
    func test_startPartsASectionAtACue() throws {
        var edits = Edits()
        let started = edits.apply("edit list 42 cue \(Self.cue(2)) section start")
        XCTAssertEqual(started.map(\.logged), [
            EditCommand(.cue(list: 42, cue: F.list42Cues[1]), .set(path: "sectionUuid", value: .string(Self.u(Edits.pick(1))))),
            EditCommand(.cue(list: 42, cue: F.list42Cues[2]), .set(path: "sectionUuid", value: .string(Self.u(Edits.pick(1))))),
        ])
        XCTAssertEqual(started.map(\.inverse), [
            EditCommand(.cue(list: 42, cue: F.list42Cues[1]), .unset(path: "sectionUuid")),
            EditCommand(.cue(list: 42, cue: F.list42Cues[2]), .unset(path: "sectionUuid")),
        ])
        XCTAssertEqual(shape(edits), ["Verse 1 1-1", "Verse 1 2-3", "Chorus 4-4"])
        // At a section's first cue it changes nothing.
        XCTAssertEqual(edits.apply("edit list 42 cue \(Self.cue(2)) section start").map(\.isNoop), [true])
        XCTAssertEqual(edits.apply("edit list 42 cue \(Self.cue(1)) section start").map(\.isNoop), [true])
        // A cue in no section has none to part.
        edits.apply("edit list 42 cue \(Self.cue(4)) section null")
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(4)) section start")?.reason, .badValue)
    }

    /// "`join` merges the cue's section into the one just before it, which
    /// must have its name (`badValue` otherwise), its cues taking that
    /// section's identity and hue".
    func test_joinMergesASectionIntoTheOneBeforeOfItsName() throws {
        var edits = Edits()
        edits.apply("edit list 42 cue \(Self.cue(2)) section duplicate")
        edits.apply("edit list 42 cue \(Self.cue(1)) section hue magenta")
        XCTAssertEqual(shape(edits), ["Verse 1 1-3", "Verse 1 4-6", "Chorus 7-7"])
        let joined = edits.apply("edit list 42 cue \(Self.u(Edits.pick(3))) section join")
        XCTAssertEqual(shape(edits), ["Verse 1 1-6", "Chorus 7-7"])
        XCTAssertEqual(edits.list(42)?.cues[3...5].map(\.sectionUuid), [nil, nil, nil], "the section before has no identity")
        XCTAssertEqual(edits.list(42)?.cues[3...5].map(\.sectionHue), ["magenta", "magenta", "magenta"], "and takes its hue")
        XCTAssertEqual(joined.count, 6, "an identity and a hue on each of three cues")
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(4)) section join")?.reason, .badValue, "Verse 1 comes before the Chorus")
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(1)) section join")?.reason, .badValue, "nothing comes before")

        // Into a section that has an identity, the joined cues take it.
        var withIdentity = Edits()
        withIdentity.apply("edit list 42 cue \(Self.cue(2)) section start")
        withIdentity.apply("edit list 42 cue \(Self.cue(3)) section start")
        XCTAssertEqual(shape(withIdentity), ["Verse 1 1-1", "Verse 1 2-2", "Verse 1 3-3", "Chorus 4-4"])
        withIdentity.apply("edit list 42 cue \(Self.cue(3)) section join")
        XCTAssertEqual(withIdentity.list(42)?.cues[2].sectionUuid, Edits.pick(1))
        XCTAssertEqual(shape(withIdentity), ["Verse 1 1-1", "Verse 1 2-3", "Chorus 4-4"])
    }

    /// "`hue` sets the section's own hue on each of its cues, one of Spec 7
    /// §2's eight, or with `null` removes it."
    func test_hueSetsAndClearsTheSectionsOwnHue() throws {
        var edits = Edits()
        let set = edits.apply("edit list 42 cue \(Self.cue(2)) section hue sky")
        XCTAssertEqual(set.count, 3)
        XCTAssertEqual(edits.list(42)?.cues.map(\.sectionHue), ["sky", "sky", "sky", nil])
        XCTAssertEqual(Sections.runs(of: edits.list(42)?.cues ?? []).first?.hue(names: [:]), .sky)
        XCTAssertEqual(edits.apply("edit list 42 cue \(Self.cue(1)) section hue sky").map(\.isNoop), [true], "already so")
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(1)) section hue plaid")?.reason, .badValue)
        edits.apply("edit list 42 cue \(Self.cue(3)) section hue null")
        XCTAssertEqual(edits.list(42)?.cues.map(\.sectionHue), [nil, nil, nil, nil])
    }

    /// Spec 7 §2 — "Edits that keep a cue in its section copy the name, the
    /// identity and the hue of the cue they start from: ... a single cue's
    /// `duplicate`"; and "A cue with no identity belongs with the cues of its
    /// name just before it".
    func test_aCuesDuplicateStaysInItsSectionAndAnInsertWithoutAnIdentityJoinsTheRunBefore() throws {
        var edits = Edits()
        edits.apply("edit list 42 cue \(Self.cue(2)) section start")
        edits.apply("edit list 42 cue \(Self.cue(2)) section hue lilac")
        edits.apply("edit list 42 cue \(Self.cue(2)) duplicate")
        XCTAssertEqual(edits.list(42)?.cues[2].sectionUuid, Edits.pick(1))
        XCTAssertEqual(edits.list(42)?.cues[2].sectionHue, "lilac")
        XCTAssertEqual(shape(edits), ["Verse 1 1-1", "Verse 1 2-4", "Chorus 5-5"])
        edits.apply("edit list 42 insert cues 4 { \"label\": \"More\", \"section\": \"Verse 1\" }")
        XCTAssertEqual(shape(edits), ["Verse 1 1-1", "Verse 1 2-5", "Chorus 6-6"])
    }

    // MARK: - The fields

    /// Spec 7 §2 — cues "set `label`, `section`, `sectionUuid`, `sectionHue`
    /// ..."; Spec 5 §6, check 4 — "A section hue is one of Spec 7 §2's eight
    /// names, a section identity a UUID". Both are optional, so `unset`
    /// removes them, and a set where there was none undoes as an unset.
    func test_aCuesSectionIdentityAndHueAreFieldsWithTheirChecks() throws {
        var edits = Edits()
        let set = edits.apply("edit list 42 cue \(Self.cue(4)) sectionUuid \"\(Self.u(F.uuid("5ec7", 1)))\"")
        XCTAssertEqual(edits.list(42)?.cues[3].sectionUuid, F.uuid("5ec7", 1))
        XCTAssertEqual(set.first?.inverse, EditCommand(.cue(list: 42, cue: F.list42Cues[3]), .unset(path: "sectionUuid")))
        XCTAssertEqual(set.first?.changes.first?.paths, ["sectionUuid"])
        edits.apply("edit list 42 cue \(Self.cue(4)) sectionHue \"violet\"")
        XCTAssertEqual(edits.list(42)?.cues[3].sectionHue, "violet")
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(4)) sectionHue \"plaid\"")?.reason, .badValue)
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(4)) sectionHue 3")?.reason, .badValue)
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(4)) sectionUuid \"chorus\"")?.reason, .badValue)
        let unset = edits.apply("edit list 42 cue \(Self.cue(4)) unset sectionHue")
        XCTAssertNil(edits.list(42)?.cues[3].sectionHue)
        XCTAssertEqual(unset.first?.inverse, EditCommand(.cue(list: 42, cue: F.list42Cues[3]), .set(path: "sectionHue", value: .string("violet"))))
        XCTAssertEqual(edits.apply("edit list 42 cue \(Self.cue(4)) unset sectionHue").map(\.isNoop), [true])
        XCTAssertEqual(edits.refuse("edit list 42 cue \(Self.cue(4)) unset label")?.reason, .badValue, "a cue writes its other fields")
    }

    /// Spec 5 §11 — "apply an edit and then its inverse. Every document is byte-identical to before."
    func test_eachSectionVerbsInverseIsExact() {
        let c2 = Self.cue(2)
        assertRoundTrip(["edit list 42 cue \(c2) section duplicate"])
        assertRoundTrip(["edit list 42 cue \(c2) section start"])
        assertRoundTrip(["edit list 42 cue \(c2) section start", "edit list 42 cue \(c2) section hue teal", "edit list 42 cue \(c2) section join"])
        assertRoundTrip(["edit list 42 cue \(c2) section hue sky", "edit list 42 cue \(c2) section hue null"])
        assertRoundTrip(["edit list 42 cue \(Self.cue(4)) sectionHue \"lime\"", "edit list 42 cue \(Self.cue(4)) sectionUuid \"\(Self.u(F.uuid("5ec7", 9)))\""])
        assertRoundTrip(["edit library sectionHues.chorus violet", "edit library sectionHues.verse \"sky\"", "edit library unset sectionHues.chorus"])
    }

    // MARK: - edit library

    /// Spec 5 §3 as corrected 2026-12-07 — "`library` for `library.json`,
    /// whose one editable part is a section name's hue by its key: `edit
    /// library sectionHues.chorus violet`, and `edit library unset
    /// sectionHues.chorus` for Automatic". Spec 5 §6 — "a key in
    /// `library.json`'s `sectionHues` a name's key as Spec 7 §2 makes it,
    /// never empty"; §7 — refused on a `readOnlyMasters` machine.
    func test_aNamesHueIsSetAndClearedInLibraryJson() throws {
        var edits = Edits()
        let set = edits.apply("edit library sectionHues.chorus violet")
        XCTAssertEqual(edits.library.info.sectionHues, ["chorus": "violet"])
        XCTAssertEqual(set.first?.inverse, EditCommand(.library, .unset(path: "sectionHues.chorus")))
        XCTAssertEqual(set.first?.changes, [LibraryChange(object: "library", address: [:], paths: ["sectionHues.chorus"])])
        let written = try XCTUnwrap(Writer.snapshot(of: edits.library).files["library.json"])
        XCTAssertTrue(String(decoding: written, as: UTF8.self).contains("\"sectionHues\": { \"chorus\": \"violet\" }"), String(decoding: written, as: UTF8.self))
        XCTAssertEqual(Sections.runs(of: edits.list(42)?.cues ?? []).map { $0.hue(names: edits.library.info.sectionHues) }, [.teal, .violet])

        edits.apply("edit library sectionHues.chorus sky")
        XCTAssertEqual(edits.library.info.sectionHues, ["chorus": "sky"])
        edits.apply("edit library unset sectionHues.chorus")
        XCTAssertEqual(edits.library.info.sectionHues, [:])
        XCTAssertEqual(Writer.snapshot(of: edits.library).files["library.json"], Writer.snapshot(of: Edits().library).files["library.json"],
                       "with none left, library.json is written as it was")

        XCTAssertEqual(edits.refuse("edit library sectionHues.chorus plaid")?.reason, .badValue)
        XCTAssertEqual(edits.refuse("edit library sectionHues.Chorus violet")?.reason, .badValue, "a key has no case")
        XCTAssertEqual(edits.refuse("edit library sectionHues.verse1 violet")?.reason, .badValue, "nor a number at its end")
        XCTAssertEqual(edits.refuse("edit library name \"Elsewhere\"")?.reason, .readOnlyField)
        XCTAssertEqual(edits.refuse("edit library uuid \"\(Self.u(F.uuid("11b0a", 2)))\"")?.reason, .readOnlyField)
        XCTAssertEqual(edits.refuse("edit library delete")?.reason, .badValue)

        var campus = Edits(writable: false)
        XCTAssertEqual(campus.refuse("edit library sectionHues.chorus violet")?.reason, .readOnlyLibrary)
    }

    /// CLAUDE.md — "Commands are stored as objects, printed and parsed in
    /// canonical text; `parse(print(x)) == x`", for the new forms.
    func test_theNewFormsPrintAndParse() throws {
        let cue = EditAddress.cue(list: 42, cue: F.list42Cues[1])
        let forms: [(EditCommand, String)] = [
            (EditCommand(cue, .section(.start)), "edit list 42 cue \(Self.cue(2)) section start"),
            (EditCommand(cue, .section(.join)), "edit list 42 cue \(Self.cue(2)) section join"),
            (EditCommand(cue, .section(.hue("sky"))), "edit list 42 cue \(Self.cue(2)) section hue sky"),
            (EditCommand(cue, .section(.hue(nil))), "edit list 42 cue \(Self.cue(2)) section hue null"),
            (EditCommand(.library, .set(path: "sectionHues.chorus", value: .string("violet"))), "edit library sectionHues.chorus \"violet\""),
            (EditCommand(.library, .unset(path: "sectionHues.chorus")), "edit library unset sectionHues.chorus"),
        ]
        for (edit, text) in forms {
            XCTAssertEqual(CommandText.print(.edit(edit)), text)
            Edits.assertPrints(edit)
            let object = try JSONCoding.encode(Command.edit(edit))
            XCTAssertEqual(try JSONCoding.decode(Command.self, from: object), .edit(edit), "\(object)")
        }
        let hue = try JSONCoding.encode(Command.edit(EditCommand(cue, .section(.hue("sky")))))
        XCTAssertEqual(hue["action"], .string("hue"))
        XCTAssertEqual(hue["hue"], .string("sky"))
        XCTAssertEqual(try JSONCoding.encode(Command.edit(EditCommand(cue, .section(.hue(nil)))))["hue"], .null)
        XCTAssertEqual(try JSONCoding.encode(Command.edit(EditCommand(.library, .unset(path: "sectionHues.chorus"))))["object"], .string("library"))
    }
}
