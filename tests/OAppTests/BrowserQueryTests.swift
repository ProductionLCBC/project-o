import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 11 §4 as corrected 2026-12-08 for Area 29 — the browser's pickers "filled from the catalog, the pool and the
/// engine's queries": what the app holds is read from it, and what it doesn't is asked for while the form waits.
@MainActor
final class BrowserQueryTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    /// G-201 — the cues of every library list the app holds (not a local copy's, which no number fires), the live
    /// playlist's items, which `item N` counts, and the pool, as the recorded answers have them.
    func test_theContextIsWhatTheAppHolds() throws {
        let rig = try ShowModelTests.Rig()
        let context = rig.model.browserContext
        let recorded = try BrowserFixture.context()
        XCTAssertEqual(Set(context.cues.keys), [7, 42], "list 42's local copy is held too, and left out")
        XCTAssertEqual(context.cues[42], recorded.cues[42])
        XCTAssertEqual(context.items, recorded.items)
        XCTAssertEqual(context.poolItems.map(\.id), recorded.poolItems.map(\.id))
        XCTAssertTrue(rig.sent.isEmpty, "reading the context asks nothing")
    }

    /// A list the app holds answers at once; a list's kept versions and the snapshots are asked of the engine, and the
    /// form waits on them: "the list alone until `versions` answers".
    func test_whatAFormWaitsOnIsAskedAndFilledIn() throws {
        let rig = try ShowModelTests.Rig()
        var context = rig.model.browserContext
        let cues = try XCTUnwrap(context.cues[42])
        context.cues[42] = nil
        var answered: [String: JSONValue]?
        rig.model.ask(.list(42), context: context) { answered = $0 }
        XCTAssertTrue(rig.sent.isEmpty, "held: nothing is asked")
        context.take(.list(42), answered)
        XCTAssertEqual(context.cues[42], cues)

        var restore = CommandForms.set("list", .int(42), in: CommandForms.start(.restoreList, context: context), context: context)
        XCTAssertEqual(context.needs(restore), [.versions(42)])
        XCTAssertEqual(CommandForms.rows(restore, context: context).count, 1, "the list alone while it waits")
        rig.model.ask(.versions(42), context: context) { context.take(.versions(42), $0) }
        let asked = try XCTUnwrap(rig.sent.last)
        XCTAssertEqual(asked.type, "query")
        XCTAssertEqual(asked.fields["what"], .string("versions"))
        XCTAssertEqual(asked.fields["list"], .number(42))
        rig.answers[rig.answers.count - 1](.answer(try RecordedAPI.load("versions-42")))
        XCTAssertEqual(context.needs(restore), [])
        restore = CommandForms.set("list", .int(42), in: restore, context: context)
        XCTAssertNotNil(CommandForms.build(restore, context: context).command, "a version picked: the newest")

        let snapshot = CommandForms.start(.restoreSnapshot, context: context)
        XCTAssertEqual(context.needs(snapshot), [.snapshots])
        rig.model.ask(.snapshots, context: context) { context.take(.snapshots, $0) }
        XCTAssertEqual(rig.sent.last?.fields["what"], .string("snapshots"))
        rig.answers[rig.answers.count - 1](.answer(try RecordedAPI.load("snapshots")))
        XCTAssertEqual(context.needs(snapshot), [])
        XCTAssertFalse(context.snapshots?.isEmpty ?? true)

        // An engine that is away answers nothing, and the picker stays empty rather than waiting for ever.
        var away = rig.model.browserContext
        rig.model.ask(.versions(7), context: away) { away.take(.versions(7), $0) }
        rig.answers[rig.answers.count - 1](nil)
        XCTAssertEqual(away.versions[7], [])
        XCTAssertEqual(away.needs(CommandForms.set("list", .int(7), in: CommandForms.start(.restoreList, context: away), context: away)), [])
    }
}
