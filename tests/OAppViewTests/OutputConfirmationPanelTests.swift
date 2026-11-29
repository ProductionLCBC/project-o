import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §11 — "When the app sends an edit ... that puts an output on the
/// screen holding its window ... the app then shows a confirmation": which
/// output an applied edit put on which screen.
final class OutputConfirmationPanelTests: XCTestCase {
    func test_theOutputAnEditPutOnAScreen() throws {
        let device = try JSONCoding.encode(GuardedCommand(.edit(EditCommand(.numbered(.output, 2), .set(path: "device", value: .string("display:AB"))))))
        let label = try JSONCoding.encode(GuardedCommand(.edit(EditCommand(.numbered(.output, 2), .set(path: "label", value: .string("Side"))))))
        XCTAssertEqual(OutputConfirmation.placed(in: [AppliedEdit(command: device, inverse: nil)])?.device, "display:AB")
        XCTAssertEqual(OutputConfirmation.placed(in: [AppliedEdit(command: device, inverse: nil)])?.output, 2)
        XCTAssertNil(OutputConfirmation.placed(in: [AppliedEdit(command: label, inverse: nil)]), "a label puts nothing on a screen")
        let body: JSONValue = .object(["device": .string("display:CD"), "kind": .string("display")])
        let create = try JSONCoding.encode(GuardedCommand(.edit(EditCommand(.numbered(.output, 3), .create(body: body, folder: nil, title: nil)))))
        XCTAssertEqual(OutputConfirmation.placed(in: [AppliedEdit(command: create, inverse: nil)])?.device, "display:CD")
        let emptied = try JSONCoding.encode(GuardedCommand(.edit(EditCommand(.numbered(.output, 2), .set(path: "device", value: .string(""))))))
        XCTAssertNil(OutputConfirmation.placed(in: [AppliedEdit(command: emptied, inverse: nil)]), "an emptied device is no screen")
    }
}
