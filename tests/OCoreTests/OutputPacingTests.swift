import XCTest
@testable import OCore

/// Spec 4 §2 — "One master tick ... whose rate is the highest output rate on
/// the machine, counting fields for interlaced outputs"; "One rate family per
/// machine"; and, as corrected 2026-11-28, "The tick is fixed for a run", "A
/// machine with no outputs runs at 60 Hz". The rule the edit path, the app
/// and the engine share.
final class OutputPacingTests: XCTestCase {
    private func output(_ number: Int, _ num: Int, _ den: Int = 1, interlaced: Bool = false) -> Output {
        Output(number: number, defaultStack: 1, uuid: UUID(), kind: .display, device: "display:\(number)",
               format: VideoFormat(rate: FrameRate(num: num, den: den), interlaced: interlaced))
    }

    func test_theMasterIsTheHighestFieldRate() throws {
        // A 4K30 wall and 1080i60 sides: 60 Hz, the wall every second tick, the sides a tick per field.
        let pacing = try OutputPacing(outputs: [output(1, 30), output(2, 30, interlaced: true)])
        XCTAssertEqual(pacing.masterRate, FrameRate(num: 60, den: 1))
        XCTAssertEqual(pacing.sinkTicks, [1: 2, 2: 2])
        XCTAssertEqual(pacing.stackTicks, [1: 2, 2: 1])
        XCTAssertEqual(pacing.interlaced, [2])
    }

    func test_twoFamiliesAndANonDivisorAreProblems() {
        XCTAssertEqual(OutputPacing.problem([output(1, 60), output(2, 30000, 1001, interlaced: true)]), .mixedRateFamily([1, 2]))
        XCTAssertEqual(OutputPacing.problem([output(1, 60), output(2, 50)]), .rateNotADivisor(output: 2))
        XCTAssertEqual(OutputPacing.problem([output(1, 60), output(2, 24)]), .rateNotADivisor(output: 2))
        XCTAssertNil(OutputPacing.problem([output(1, 60000, 1001), output(2, 30000, 1001)]))
    }

    /// Spec 4 §2 as corrected 2026-11-28 — "A machine with no outputs runs at 60 Hz on a timer of its own".
    func test_noOutputsPaceAtSixty() throws {
        let pacing = try OutputPacing(outputs: [])
        XCTAssertEqual(pacing.masterRate, OutputPacing.idleRate)
        XCTAssertEqual(OutputPacing.idleRate, FrameRate(num: 60, den: 1))
        XCTAssertNil(OutputPacing.problem([]))
    }

    /// Spec 4 §2 as corrected 2026-11-28 — "an output whose rate the running tick paces takes effect at once, and
    /// an edit that needs another tick (59.94 from 60 or back, 50 Hz, or a rate faster than the tick) is saved".
    func test_atTheRunningTick() throws {
        let sixty = FrameRate(num: 60, den: 1)
        // A 30p output on a 60 Hz run takes every second tick; the 60p output gone, the tick stays 60.
        let paced = try OutputPacing(outputs: [output(2, 30)], tick: sixty)
        XCTAssertEqual(paced.masterRate, sixty)
        XCTAssertEqual(paced.sinkTicks, [2: 2])
        XCTAssertNil(OutputPacing.restartTick([output(1, 60), output(2, 30)], running: sixty))
        // 59.94 from 60, 50 Hz, and a rate faster than the tick need another start.
        XCTAssertEqual(OutputPacing.restartTick([output(1, 60000, 1001)], running: sixty), FrameRate(num: 60000, den: 1001))
        XCTAssertEqual(OutputPacing.restartTick([output(1, 50)], running: sixty), FrameRate(num: 50, den: 1))
        XCTAssertEqual(OutputPacing.restartTick([output(1, 120)], running: sixty), FrameRate(num: 120, den: 1))
        XCTAssertEqual(OutputPacing.restartTick([output(1, 60)], running: FrameRate(num: 60000, den: 1001)), sixty)
        // No outputs pace at any tick; outputs no tick could pace are a problem, not a restart.
        XCTAssertNil(OutputPacing.restartTick([], running: FrameRate(num: 60000, den: 1001)))
        XCTAssertNil(OutputPacing.restartTick([output(1, 60), output(2, 50)], running: sixty))
        XCTAssertThrowsError(try OutputPacing(outputs: [output(1, 60), output(2, 50)], tick: sixty)) { error in
            XCTAssertEqual(error as? OutputPacingProblem, .rateNotADivisor(output: 2))
        }
    }

    func test_ratesInWords() {
        XCTAssertEqual(OutputPacing.words(FrameRate(num: 60, den: 1)), "60 Hz")
        XCTAssertEqual(OutputPacing.words(FrameRate(num: 60000, den: 1001)), "59.94 Hz")
        XCTAssertEqual(OutputPacing.words(FrameRate(num: 30000, den: 1001)), "29.97 Hz")
    }
}
