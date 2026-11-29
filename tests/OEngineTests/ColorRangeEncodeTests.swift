import XCTest
import OCore
@testable import OEngine

/// Spec 4 §10 as corrected 2026-11-28 — the encode pass writes "the output's
/// pixel format in the output's color range: `full`, or `limited` (video
/// levels, 64–940 in ten bits), for a display and a DeckLink output alike, the
/// range a function constant of the pass". Each against the CPU reference.
final class ColorRangeEncodeTests: XCTestCase {
    var backend: MetalBackend!

    override func setUpWithError() throws {
        backend = try MetalHarness.backend()
    }

    private func picture() -> CapturedFrame {
        let values: [LinearPixel] = [
            .black, LinearPixel(r: 1, g: 1, b: 1, a: 1), LinearPixel(r: 0.18, g: 0.18, b: 0.18, a: 1), LinearPixel(r: 0.5, g: 0.5, b: 0.5, a: 1),
            LinearPixel(r: 1, g: 0, b: 0, a: 1), LinearPixel(r: 0, g: 0, b: 1, a: 1),
        ]
        var frame = CapturedFrame(width: 12, height: 2)
        for y in 0..<2 { for x in 0..<12 { frame[x, y] = values[(x / 2) % values.count] } }
        return frame
    }

    /// A display output at limited range: black at 64, white at 940.
    func test_aLimitedDisplayWritesVideoLevels() throws {
        let frame = picture()
        let stack = backend.makeStill(frame, label: "stack")
        let codes = try XCTUnwrap(backend.displayCodes(stack: stack, limited: true))
        for x in 0..<12 {
            let expected = ColorMath.encodeDisplay10(frame[x, 0], limited: true)
            XCTAssertLessThanOrEqual(abs(codes[x].0 - expected.c0), 1, "r at \(x): \(codes[x]) vs \(expected)")
            XCTAssertLessThanOrEqual(abs(codes[x].1 - expected.c1), 1, "g at \(x)")
            XCTAssertLessThanOrEqual(abs(codes[x].2 - expected.c2), 1, "b at \(x)")
        }
        XCTAssertEqual(ColorMath.encodeDisplay10(.black, limited: true).c0, 64)
        XCTAssertEqual(ColorMath.encodeDisplay10(LinearPixel(r: 1, g: 1, b: 1, a: 1), limited: true).c0, 940)
        // Full range stays as it was: black 0, white 1023.
        let full = try XCTUnwrap(backend.displayCodes(stack: stack))
        XCTAssertEqual(full[0].0, 0)
        XCTAssertEqual(full[2].0, 1023)
    }

    /// A DeckLink output at full range: Y from 4 to 1019, clear of the codes SDI reserves.
    func test_aFullRangeV210KeepsClearOfTheReservedCodes() throws {
        let frame = picture()
        let stack = backend.makeStill(frame, label: "stack")
        let words = try XCTUnwrap(backend.v210Words(stack: stack, width: 12, height: 2, limited: false))
        let w = Array(words[0..<4]).map { Int($0) }
        let y = [(w[0] >> 10) & 0x3FF, w[1] & 0x3FF, (w[1] >> 20) & 0x3FF, (w[2] >> 10) & 0x3FF, w[3] & 0x3FF, (w[3] >> 20) & 0x3FF]
        for i in 0..<6 {
            let expected = ColorMath.encodeV210(frame[i, 0], limited: false)
            XCTAssertLessThanOrEqual(abs(y[i] - expected.c0), 1, "Y of pixel \(i): \(y[i]) vs \(expected.c0)")
        }
        XCTAssertEqual(y[0], 4, "black")
        XCTAssertEqual(y[2], 1019, "white")
        // Limited stays as it was: black 64, white 940.
        let limited = try XCTUnwrap(backend.v210Words(stack: stack, width: 12, height: 2))
        XCTAssertEqual((Int(limited[0]) >> 10) & 0x3FF, 64)
        XCTAssertEqual((Int(limited[1]) >> 20) & 0x3FF, 940)
    }

    /// The control side names each output's range in its sink pass.
    func test_theSinkPassCarriesTheOutputsRange() throws {
        var machine = try EngineFixtures.spikeMachine()
        machine.outputs[1].colorRange = .limited
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: machine, media: EngineFixtures.media)
        engine.tick(count: 2)
        let passes = Dictionary(uniqueKeysWithValues: (engine.lastPlan?.sinkPasses ?? []).map { ($0.output, $0.limited) })
        XCTAssertEqual(passes[1], false)
        XCTAssertEqual(passes[2], true)
    }
}
