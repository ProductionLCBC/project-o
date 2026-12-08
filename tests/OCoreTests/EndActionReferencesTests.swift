import Foundation
import XCTest
@testable import OCore

/// Area 27 — a transition an end action names is a reference like any other, and an item's `defaults.end` is a Spec 5
/// edit with its own checks.
///
/// Spec 1 §4 as corrected 2026-12-08 — "every internal reference in the library and the machine root is rewritten in
/// the same save: a transition named by a media write's `end` or an item's `defaults.end` among them, which counts as a
/// reference wherever references are counted, in a delete's check (Spec 5 §6), the `uses` query (Spec 11 §3) and the
/// report (§8)". Spec 8 §5 and §11 — `defaults.end`'s checks, and `media replace` counting an item with only
/// `defaults.end` as set up.
final class EndActionReferencesTests: XCTestCase {
    typealias F = FixtureLibrary

    /// List 42's first cue with, after its own commands, a clear with its own transition, a live `end clear` and a
    /// write whose end action names one; `transition` is the number they all name.
    private func roots(transition: Int = 2) -> (library: Library, machine: Machine, place: Reference.CuePlace, first: Int) {
        var (library, machine, _) = F.load()
        let index = library.lists.firstIndex { $0.number == 42 } ?? 0
        let first = library.lists[index].cues[0].commands.count
        library.lists[index].cues[0].commands += [
            GuardedCommand(.channelClear(channel: .number(1), transition: TransitionSetting(ref: transition, ms: 500))),
            GuardedCommand(.channelEndBehavior(channel: .number(1), mode: .clear, transition: TransitionSetting(ref: transition))),
            GuardedCommand(.channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(
                ref: F.dawn, end: EndAction(action: .clear, transition: TransitionSetting(ref: transition, ms: 2000), offsetMs: 1000)))))),
        ]
        if let entry = library.mediaIndex.position(of: F.dawn) {
            library.mediaIndex.entries[entry].defaults.end = EndAction(action: .clear, transition: TransitionSetting(ref: transition))
        }
        let cue = library.lists[index].cues[0]
        let place = Reference.CuePlace(listUuid: library.lists[index].uuid, list: 42, local: false, cue: cue.uuid, number: 1, label: cue.label)
        return (library, machine, place, first)
    }

    // MARK: - The `uses` query (Spec 11 §3)

    func test_everyEndActionsTransitionIsAReference() {
        let (library, machine, place, first) = roots()
        let sites = References.to(.transition, 2, library: library, machine: machine).map(\.site)
        XCTAssertTrue(sites.contains(.cue(place, command: first)), "a clear's own transition")
        XCTAssertTrue(sites.contains(.cue(place, command: first + 1)), "end clear's transition")
        XCTAssertTrue(sites.contains(.cue(place, command: first + 2)), "a media write's end transition")
        XCTAssertTrue(sites.contains(.media(F.dawn, machineIndex: false, field: "defaults.end.transition.ref")), "an item's defaults.end")
        XCTAssertFalse(References.to(.audioTransition, 2, library: library, machine: machine).contains {
            $0.site == .media(F.dawn, machineIndex: false, field: "defaults.end.transition.ref")
        }, "a picture transition, never an audio one")
    }

    // MARK: - Renumbering (Spec 1 §4)

    func test_renumberingATransitionRewritesTheEndActionsThatNameIt() throws {
        var (library, machine, _, first) = roots()
        XCTAssertEqual(Identity.renumber(.transition, from: 2, to: 4, library: &library, machine: &machine), .renumbered)
        let commands = try XCTUnwrap(library.list(number: 42)?.cues[0].commands.map(\.command))
        XCTAssertEqual(commands[first], .channelClear(channel: .number(1), transition: TransitionSetting(ref: 4, ms: 500)))
        XCTAssertEqual(commands[first + 1], .channelEndBehavior(channel: .number(1), mode: .clear, transition: TransitionSetting(ref: 4)))
        guard case .channelWrite(let write) = commands[first + 2], case .media(let media) = write.content else { return XCTFail() }
        XCTAssertEqual(media.end, EndAction(action: .clear, transition: TransitionSetting(ref: 4, ms: 2000), offsetMs: 1000))
        XCTAssertEqual(library.mediaIndex.entry(F.dawn)?.defaults.end, EndAction(action: .clear, transition: TransitionSetting(ref: 4)))
    }

    func test_anItemInTheMachineIndexIsRenumberedToo() {
        var (library, machine, _) = F.load()
        if let entry = machine.mediaLocal.position(of: F.announcement) {
            machine.mediaLocal.entries[entry].defaults.end = EndAction(action: .clear, transition: TransitionSetting(ref: 3, ms: 250))
        }
        XCTAssertTrue(References.to(.transition, 3, library: library, machine: machine).contains {
            $0.site == .media(F.announcement, machineIndex: true, field: "defaults.end.transition.ref")
        })
        XCTAssertEqual(Identity.renumber(.transition, from: 3, to: 7, library: &library, machine: &machine), .renumbered)
        XCTAssertEqual(machine.mediaLocal.entry(F.announcement)?.defaults.end?.transition, TransitionSetting(ref: 7, ms: 250))
    }

    // MARK: - A delete's check (Spec 5 §6)

    func test_deletingATransitionAnItemsEndNamesWarns() throws {
        var edits = Edits()
        edits.apply("edit transition create")
        edits.apply("edit media \(F.dawn) defaults.end {\"action\": \"clear\", \"transition\": {\"ref\": 4}}")
        let deleted = try XCTUnwrap(edits.apply("edit transition 4 delete").first)
        XCTAssertEqual(deleted.warnings.count, 1)
        XCTAssertTrue(deleted.warnings.first?.contains("is still named by 1 reference") == true, deleted.warnings.first ?? "")
    }

    // MARK: - The report (Spec 1 §8)

    /// "an end action naming a missing transition" — one line per place, as any missing transition.
    func test_anEndActionNamingAMissingTransitionIsReported() {
        let (library, machine, _, _) = roots(transition: 9)
        let report = Validator.validate(library: library, machine: machine)
        let missing = report.issues.filter { $0.code == .missingTransition }
        XCTAssertEqual(Set(missing.map(\.subject)), ["list 42 cue 1", "media \(F.dawn)"], report.lines.joined(separator: "\n"))
        XCTAssertEqual(Validator.validate(library: roots().library, machine: machine).issues.filter { $0.code == .missingTransition }, [])
    }

    // MARK: - The defaults edit (Spec 8 §5)

    func test_anItemsEndIsSetWrittenOnlyWhenSetAndUnset() throws {
        var edits = Edits()
        let set = try XCTUnwrap(edits.apply(
            "edit media \(F.dawn) defaults.end {\"action\": \"clear\", \"offsetMs\": 1500, \"transition\": {\"ms\": 5000, \"ref\": 3}}").first)
        XCTAssertEqual(edits.library.mediaIndex.entry(F.dawn)?.defaults.end,
                       EndAction(action: .clear, transition: TransitionSetting(ref: 3, ms: 5000), offsetMs: 1500))
        XCTAssertEqual(set.inverse, EditCommand(.media(F.dawn), .set(path: "defaults.end", value: .null)))
        XCTAssertEqual(set.changes.first?.paths, ["defaults.end"])
        edits.apply("edit media \(F.dawn) defaults.end {\"action\": \"hold\"}")
        XCTAssertEqual(edits.library.mediaIndex.entry(F.dawn)?.defaults.end, EndAction(action: .hold))
        let unset = try XCTUnwrap(edits.apply("edit media \(F.dawn) unset defaults.end").first)
        XCTAssertNil(edits.library.mediaIndex.entry(F.dawn)?.defaults.end)
        XCTAssertEqual(unset.inverse, EditCommand(.media(F.dawn), .set(path: "defaults.end", value: .object(["action": .string("hold")]))))
        // On a still it is kept and does nothing, as defaults.loop is (G-129).
        edits.apply("edit media \(F.announcement) defaults.end {\"action\": \"clear\"}")
        XCTAssertEqual(edits.machine.mediaLocal.entry(F.announcement)?.defaults.end, EndAction(action: .clear))
        assertRoundTrip(["edit media \(F.dawn) defaults.end {\"action\": \"clear\", \"offsetMs\": 0, \"transition\": {\"ref\": 2}}",
                         "edit media \(F.dawn) defaults.end {\"action\": \"hold\"}"])
    }

    func test_whatAnItemsEndRefuses() {
        var edits = Edits()
        func refused(_ value: String, file: StaticString = #filePath, line: UInt = #line) -> RejectionReason? {
            edits.refuse("edit media \(F.dawn) defaults.end \(value)", file: file, line: line)?.reason
        }
        XCTAssertEqual(refused("{\"action\": \"loop\"}"), .badValue, "the loop is defaults.loop")
        XCTAssertEqual(refused("\"clear\""), .badValue, "an object or null")
        XCTAssertEqual(refused("{}"), .badValue, "an action")
        XCTAssertEqual(refused("{\"action\": \"hold\", \"offsetMs\": 1000}"), .badValue, "only a clear has an offset")
        XCTAssertEqual(refused("{\"action\": \"hold\", \"transition\": {\"ref\": 2}}"), .badValue, "only a clear has a transition")
        XCTAssertEqual(refused("{\"action\": \"clear\", \"transition\": {\"ref\": 9}}"), .unknownReference)
        XCTAssertEqual(refused("{\"action\": \"clear\", \"transition\": {\"ms\": -1, \"ref\": 2}}"), .badValue)
        XCTAssertEqual(refused("{\"action\": \"clear\", \"transition\": {\"ms\": 2.5, \"ref\": 2}}"), .badValue)
        XCTAssertEqual(refused("{\"action\": \"clear\", \"offsetMs\": -1}"), .badValue)
        XCTAssertEqual(refused("{\"action\": \"clear\", \"offsetMs\": 2001}"), .badValue, "longer than dawn's 2000 ms")
        edits.apply("edit media \(F.dawn) defaults.end {\"action\": \"clear\", \"offsetMs\": 2000}")
        XCTAssertEqual(edits.library.mediaIndex.entry(F.dawn)?.defaults.end?.offsetMs, 2000, "as long as the item is accepted")
        // Unknown keys are kept, as everywhere in the format (Spec 1 §5).
        edits.apply("edit media \(F.dawn) defaults.end {\"action\": \"clear\", \"fadeCurve\": \"s\"}")
        XCTAssertEqual(edits.library.mediaIndex.entry(F.dawn)?.defaults.end?.extra, ["fadeCurve": .string("s")])
    }

    // MARK: - `media replace` (Spec 8 §6)

    /// "An empty `defaults.end` counts as an empty default when `media replace` decides whose defaults NEW keeps".
    func test_anItemWithOnlyItsEndIsSetUp() throws {
        var (library, machine, _) = F.load()
        machine.settings.libraryMode = .writable
        let fresh = "sha256:" + String(repeating: "e7d1", count: 16)
        var defaults = MediaDefaults()
        defaults.end = EndAction(action: .clear, offsetMs: 500)
        _ = library.mediaIndex.add(MediaEntry(id: fresh, path: "imports/Mountains v3.mp4", kind: .video, size: 10, defaults: defaults))
        guard case .success(let kept) = MediaEdits.replace(old: F.mountains, new: fresh, library: library, machine: machine) else {
            return XCTFail("refused")
        }
        XCTAssertEqual(kept.library.mediaIndex.entry(fresh)?.defaults, defaults, "set up by someone: its own")
        // With none at all it takes the old item's, as before.
        if let entry = library.mediaIndex.position(of: fresh) { library.mediaIndex.entries[entry].defaults = MediaDefaults() }
        guard case .success(let taken) = MediaEdits.replace(old: F.mountains, new: fresh, library: library, machine: machine) else {
            return XCTFail("refused")
        }
        XCTAssertEqual(taken.library.mediaIndex.entry(fresh)?.defaults, library.mediaIndex.entry(F.mountains)?.defaults)
    }
}
