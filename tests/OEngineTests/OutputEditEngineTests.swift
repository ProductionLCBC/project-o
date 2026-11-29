import XCTest
import OCore
@testable import OEngine

/// Spec 5 §2 as corrected 2026-11-28 — "The outputs follow `outputs.json` the
/// same way: an output that an edit makes starts on its default stack,
/// unblacked; a deleted one's entry goes; a renumbered or swapped output keeps
/// the stack it shows, under its new number, and its sink keeps running";
/// Spec 4 §2 as corrected — "The tick is fixed for a run ... an edit that
/// needs another tick ... is saved, its output keeps running as it was, and
/// the `engine` topic reports a restart waiting"; "A machine with no outputs
/// runs at 60 Hz". In the harness, whose sinks capture.
final class OutputEditEngineTests: XCTestCase {
    typealias E = EngineFixtures

    var engine: HeadlessEngine!
    var control: ControlLoop { engine.control }

    override func setUpWithError() throws {
        var machine = try E.spikeMachine()
        machine.settings.libraryMode = .writable
        engine = try HeadlessEngine(library: E.library(), machine: machine, media: E.media)
        control.retireGraceFrames = 6
        engine.tick()
    }

    override func tearDown() {
        engine = nil
    }

    func apply(_ texts: String..., file: StaticString = #filePath, line: UInt = #line) {
        for text in texts {
            if let rejection = engine.send(text, source: .ui) { XCTFail("\(text) → \(rejection.reason): \(rejection.message)", file: file, line: line) }
            let before = engine.rejections.count
            engine.tick()
            if engine.rejections.count > before, let last = engine.rejections.last {
                XCTFail("\(text) → \(last.reason): \(last.message)", file: file, line: line)
            }
        }
    }

    private func sinkOutputs() -> [Int] { engine.lastPlan?.sinkPasses.map(\.output).sorted() ?? [] }

    /// An added output gets its sink and is drawn on the next tick, on its default stack; a removed one's plan entry
    /// goes at once and its sink is let go once the grace has passed.
    func test_anAddedOutputIsDrawnAndARemovedOneRetires() throws {
        apply("edit output create {\"defaultStack\": 2, \"device\": \"display:side\", \"label\": \"Side\"}")
        XCTAssertEqual(control.lastOutputChange?.added, [3])
        XCTAssertNotNil(engine.sinks[3], "the factory made its sink between ticks")
        XCTAssertEqual(engine.sinkFactory.made, [1, 2, 3])
        engine.tick()
        XCTAssertEqual(sinkOutputs(), [1, 2, 3])
        XCTAssertEqual(control.model.state.outputs[3], 2, "a new output starts on its default stack")
        engine.tick()
        XCTAssertFalse(engine.sinks[3]?.presentedFrames.isEmpty ?? true, "the new output presents")

        apply("edit output 2 delete")
        XCTAssertEqual(control.lastOutputChange?.removed, [2])
        XCTAssertNil(engine.sinks[2])
        XCTAssertNil(control.model.state.outputs[2], "a deleted output's entry goes")
        engine.tick()
        XCTAssertEqual(sinkOutputs(), [1, 3])
        XCTAssertEqual(engine.engine.outputSinks.retiring, 1)
        XCTAssertTrue(engine.sinkFactory.retired.isEmpty, "kept while a plan the render thread holds may name it")
        engine.tick(count: 7)
        XCTAssertEqual(engine.sinkFactory.retired, [2])
        XCTAssertEqual(engine.engine.outputSinks.retiring, 0)
    }

    /// A change of device, format or color range remakes the sink; the stack it shows goes on, and the new sink
    /// presents from the next tick.
    func test_aRemadeOutputKeepsItsPicture() throws {
        apply("output 1 stack 2")
        let before = try XCTUnwrap(engine.sinks[1])
        apply("edit output 1 colorRange limited")
        XCTAssertEqual(control.lastOutputChange?.remade, [1])
        let after = try XCTUnwrap(engine.sinks[1])
        XCTAssertFalse(before === after, "the sink is made again")
        XCTAssertEqual(control.model.state.outputs[1], 2, "and keeps the stack it shows")
        engine.tick(count: 2)
        XCTAssertFalse(after.presentedFrames.isEmpty)
        XCTAssertEqual(control.runningOutputs.first?.colorRange, .limited)
    }

    /// A renumber keeps the sink, under the new number, and the stack the output shows.
    func test_aRenumberKeepsTheSinkAndTheLiveStack() throws {
        apply("output 1 stack 2")
        let sink = try XCTUnwrap(engine.sinks[1])
        apply("edit output 1 renumber 5")
        XCTAssertEqual(control.lastOutputChange?.renumbered, [1: 5])
        XCTAssertTrue(engine.sinks[5] === sink)
        XCTAssertNil(engine.sinks[1])
        XCTAssertEqual(control.model.state.outputs[5], 2)
        engine.tick()
        XCTAssertEqual(sinkOutputs(), [2, 5])
        apply("edit output 5 swap 2")
        XCTAssertTrue(engine.sinks[2] === sink)
        XCTAssertEqual(control.model.state.outputs[2], 2)
    }

    /// Spec 4 §2 as corrected 2026-11-28 — 59.94 on a 60 Hz run is saved and waits for the next start; the
    /// output runs as it was, and `restart` says so until the edit is undone.
    func test_anEditThatNeedsAnotherTickWaits() throws {
        // One output at a time would leave two families, which no tick paces (Spec 5 §6); alone, output 1 can change.
        apply("edit output 2 delete", "edit output 1 format.rate {\"den\": 1001, \"num\": 60000}")
        XCTAssertEqual(engine.engine.machine.output(1)?.format.rate, FrameRate(num: 60000, den: 1001), "saved")
        XCTAssertEqual(control.runningOutputs.map(\.format.rate), [FrameRate(num: 60)], "running as it was")
        XCTAssertEqual(control.lastOutputChange?.waiting, [1])
        XCTAssertTrue(control.restartWaiting)
        XCTAssertEqual(control.pacing.masterRate, FrameRate(num: 60))
        engine.tick()
        XCTAssertEqual(sinkOutputs(), [1])
        apply("undo")
        XCTAssertFalse(control.restartWaiting)
    }

    /// Spec 4 §2 as corrected 2026-11-28 — "A machine with no outputs runs at 60 Hz on a timer of its own, with the
    /// previews and thumbnails as its only consumers, and starts that way rather than refusing"; an output added
    /// then is paced at that tick.
    func test_noOutputsTicksAtSixty() throws {
        var machine = try E.spikeMachine()
        machine.outputs = []
        machine.settings.libraryMode = .writable
        engine = try HeadlessEngine(library: E.library(), machine: machine, media: E.media)
        XCTAssertEqual(engine.engine.pacing.masterRate, FrameRate(num: 60))
        engine.tick(count: 3)
        XCTAssertEqual(sinkOutputs(), [])
        XCTAssertFalse(engine.lastPlan?.stackPasses.isEmpty ?? true, "the previews still draw")
        apply("edit output 1 create {\"device\": \"display:main\"}")
        engine.tick()
        XCTAssertEqual(sinkOutputs(), [1])
    }
}
