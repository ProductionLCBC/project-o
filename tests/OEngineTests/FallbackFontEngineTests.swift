import XCTest
import OCore
@testable import OEngine

/// Spec 10 §11 — the Media page's "fallback font (from the `fonts` query)",
/// an edit that "applies at once (S12)"; Spec 5 §2 — "Text on air keeps its
/// old raster until the new one is ready". A raster drawn with a stand-in
/// font is drawn again with the new one; a raster in its own font stays.
final class FallbackFontEngineTests: XCTestCase {
    private func job(_ text: String, font: String) -> TextJob {
        var style = BoxTextStyle()
        style.values.font = font
        let box = PixelSize(width: 800, height: 200)
        return TextJob(key: TextKey.make(text: text, style: style, box: box, fit: TextFit(), outputHeight: 1080),
                       text: text, style: style, box: box, fit: TextFit(), outputHeight: 1080)
    }

    func test_aStandInRasterIsDrawnAgainWithTheNewFallback() throws {
        let backend = RecordingBackend()
        let cache = TextCache(renderer: CoreTextLineRasterizer(fallbackFont: "HelveticaNeue"), backend: backend, synchronous: true)
        let missing = job("Amen", font: "NoSuchFont-Regular")
        let own = job("Amen", font: "HelveticaNeue")
        cache.request(missing)
        cache.request(own)
        XCTAssertEqual(cache.substitutedFont(for: missing.key), "HelveticaNeue")
        XCTAssertNil(cache.substitutedFont(for: own.key))

        let gone = cache.fallbackFontChanged(to: "Menlo-Regular")
        XCTAssertEqual(gone, [missing.key])
        XCTAssertNil(cache.entry(for: missing), "drawn again on its next request")
        XCTAssertNotNil(cache.entry(for: own), "a raster in its own font stays")
        cache.request(missing)
        XCTAssertEqual(cache.substitutedFont(for: missing.key), "Menlo-Regular")
    }

    /// Through the edit path: `edit machine fallbackFont` reaches the outputs' text cache between ticks.
    func test_theEditReachesTheEnginesTextCache() throws {
        let metal = try MetalHarness.backend()
        var machine = try EngineFixtures.spikeMachine()
        machine.settings.libraryMode = .writable
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: machine, media: EngineFixtures.media, metal: metal)
        let cache = try XCTUnwrap(engine.control.text as? TextCache)
        let missing = job("Amen", font: "NoSuchFont-Regular")
        cache.request(missing)
        XCTAssertEqual(cache.substitutedFont(for: missing.key), "HelveticaNeue")
        XCTAssertNil(engine.send("edit machine fallbackFont \"Menlo-Regular\"", source: .ui))
        engine.tick()
        XCTAssertEqual(engine.engine.machine.settings.fallbackFont, "Menlo-Regular")
        XCTAssertNil(cache.entry(for: missing))
        cache.request(missing)
        XCTAssertEqual(cache.substitutedFont(for: missing.key), "Menlo-Regular")
        XCTAssertEqual(engine.engine.thumbnails?.textCache.substitutedFont(for: missing.key), nil, "the thumbnail job's cache had none to drop")
    }
}
