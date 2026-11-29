import XCTest
import OCore
@testable import OApp

/// Spec 10 §11 — "When the app sends an edit, from this window or the command bar, that puts an output on the screen
/// holding its window ... the app then shows a confirmation", and the main window "moves there (§4) only on Keep": an
/// edit sent from Settings or the command bar is counted until its result comes back, so the window isn't moved by
/// the catalog's news of the output before the confirmation can show.
@MainActor
final class EditsAwaitingResultTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    func test_anEditFromSettingsIsCountedUntilItsResult() throws {
        let rig = try Rig()
        XCTAssertEqual(rig.model.editsAwaitingResult, 0)
        var outcomes = 0
        rig.model.settingsEdit(SettingsEdits.machine("commandBar", .bool(true))) { _ in outcomes += 1 }
        XCTAssertEqual(rig.model.editsAwaitingResult, 1)
        try XCTUnwrap(rig.answers.last)(nil)
        XCTAssertEqual(rig.model.editsAwaitingResult, 0, "an engine that went away answers nothing, and the count still falls")
        XCTAssertEqual(outcomes, 0)
    }

    func test_aCommandBarEditIsCountedUntilItsResult() throws {
        let rig = try Rig()
        let keys = KeysModel(model: rig.model, clock: rig.clock)
        keys.typeInBar("edit machine commandBar true")
        keys.submitBar()
        XCTAssertEqual(rig.model.editsAwaitingResult, 1)
        try XCTUnwrap(rig.answers.last)(nil)
        XCTAssertEqual(rig.model.editsAwaitingResult, 0)
    }
}
