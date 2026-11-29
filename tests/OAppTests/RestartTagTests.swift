import XCTest
import OCore
@testable import OApp

/// Spec 10 §3 as corrected 2026-11-28 — the `engine` topic's `tick`,
/// `restart` and `oscAt`; Spec 10 §8 — ""Restart waiting" while the `engine`
/// topic's `restart` is set".
final class RestartTagTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    func test_theEngineTopicsTickRestartAndOscAt() throws {
        let event: [String: JSONValue] = [
            "topic": .string("engine"), "run": .string("51e2"), "tick": .object(["num": .number(60000), "den": .number(1001)]),
            "restart": .bool(true), "oscAt": .string("2026-11-29T03:10:00Z"),
        ]
        let status = try XCTUnwrap(EngineStatus(event: event))
        XCTAssertEqual(status.tick, FrameRate(num: 60000, den: 1001))
        XCTAssertTrue(status.restart)
        XCTAssertEqual(status.oscAt, "2026-11-29T03:10:00Z")
        let older = try XCTUnwrap(EngineStatus(event: ["topic": .string("engine"), "run": .string("51e2")]))
        XCTAssertEqual(older.tick, FrameRate(num: 60), "an engine before Area 17 reads as 60 Hz with nothing waiting")
        XCTAssertFalse(older.restart)
    }

    @MainActor
    func test_theTagShowsWhileARestartWaits() {
        var engine = EngineStatus(run: "51e2")
        XCTAssertFalse(TopBarTag.all(channels: [], audio: [:], popups: [:], engine: engine, saving: nil).contains(.restartWaiting))
        engine.restart = true
        XCTAssertEqual(TopBarTag.all(channels: [], audio: [:], popups: [:], engine: engine, saving: nil).last, .restartWaiting)
        XCTAssertEqual(ShowWording.tag(.restartWaiting), "Restart waiting")
    }
}
