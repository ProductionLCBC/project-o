import XCTest
@testable import OApp

/// Spec 10 §6 as corrected 2026-12-06 (Area 24), "The cells' size" — "Every
/// cue cell has one width, the same for every list: the size slider in the
/// grid's header sets it, from 180 points to the width at which two cells fill
/// a row of the grid as it stands, 212 at first, and so do a pinch on the
/// grid, the slider's arrow keys while it has the focus, and View ▸ Larger
/// Cues (⌘+, or ⌘= without Shift, ...) and Smaller Cues (⌘−), each a quarter
/// larger or smaller, as far as the range allows". As edit mode's zoom is
/// tested (`CueGridZoom`).
final class CueTileSizeTests: XCTestCase {
    /// As corrected 2026-12-06 on Adam's word after his try: "the slider should max out at the width of 2 cues" — the
    /// top is the width at which two cells fill a row of the grid (12 from its sides, 12 between the two).
    func test_theSizeRunsFrom180ToTwoCellsARowOfTheGrid() {
        XCTAssertEqual(CueTileSize.least, 180, "180 since Adam's answer of 2026-12-06, in place of 160")
        XCTAssertEqual(CueTileSize.standard, 212)
        XCTAssertEqual(CueTileSize.largest(gridWidth: 796), 380, "the grid at 1440 by 900")
        XCTAssertEqual(CueTileSize.largest(gridWidth: 1596), 780, "the grid with the window full screen on the iMac")
        XCTAssertEqual(CueTileSize.largest(gridWidth: 797), 380, "whole points, rounded down so two still fit")
        XCTAssertEqual(CueTileSize.largest(gridWidth: 300), 180, "never under 180: a grid too narrow for two shows one")
        XCTAssertEqual(CueTileSize.largest(gridWidth: .nan), 180)
        // Two cells of the largest size fit a row, and two a point wider don't (GridDocument's own count).
        for width in [796.0, 1000, 1596, 2350] {
            let largest = CueTileSize.largest(gridWidth: width)
            XCTAssertEqual(Int((width - 24 + 12) / (largest + 12)), 2, "at \(width)")
            XCTAssertEqual(Int((width - 24 + 12) / (largest + 1 + 12)), 1, "at \(width)")
        }
    }

    /// "`view.json` keeps the size chosen": whole points from 180 to a ceiling no screen's grid reaches; one that isn't a
    /// number is the first size.
    func test_theSizeChosenIsWholePointsFrom180ToTheCeiling() {
        XCTAssertEqual(CueTileSize.clamped(100), 180)
        XCTAssertEqual(CueTileSize.clamped(900), 900, "a size a wide screen allows is kept")
        XCTAssertEqual(CueTileSize.clamped(90_000), CueTileSize.ceiling)
        XCTAssertEqual(CueTileSize.clamped(300.4), 300)
        XCTAssertEqual(CueTileSize.clamped(.nan), 212, "a width that isn't a number is the first size")
        XCTAssertEqual(CueTileSize.clamped(.infinity), 212)
        XCTAssertEqual(CueTileSize.clamped(600, largest: 380), 380, "the slider, a pinch or a menu hold it to the grid's top")
        XCTAssertEqual(CueTileSize.clamped(100, largest: 380), 180)
    }

    /// "the cells shrink to fit two a row, and the size chosen comes back as the grid widens again".
    func test_theCellsShowTheSizeChosenOrTwoARowWhicheverIsSmaller() {
        XCTAssertEqual(CueTileSize.shown(600, gridWidth: 1596), 600)
        XCTAssertEqual(CueTileSize.shown(600, gridWidth: 796), 380, "a narrower grid: two a row")
        XCTAssertEqual(CueTileSize.shown(212, gridWidth: 796), 212)
        XCTAssertEqual(CueTileSize.shown(212, gridWidth: 300), 180, "too narrow for two: one, at the least size")
    }

    func test_aPinchAndTheMenusStepIt() {
        let top = 380.0
        XCTAssertEqual(CueTileSize.pinched(212, by: 0.1, largest: top), 233, "a tenth wider")
        XCTAssertEqual(CueTileSize.pinched(212, by: -0.5, largest: top), 180, "never under 180")
        XCTAssertEqual(CueTileSize.pinched(350, by: 0.5, largest: top), 380, "never over two a row")
        XCTAssertEqual(CueTileSize.larger(212, largest: top), 265, "a quarter larger")
        XCTAssertEqual(CueTileSize.smaller(240, largest: top), 192, "a quarter smaller")
        XCTAssertEqual(CueTileSize.smaller(212, largest: top), 180, "as far as the range allows")
        XCTAssertEqual(CueTileSize.larger(350, largest: top), 380)
        XCTAssertEqual(CueTileSize.larger(380, largest: top), 380)
        XCTAssertEqual(CueTileSize.larger(380, largest: 780), 475, "a wider grid lets it grow")
        XCTAssertEqual(CueTileSize.smaller(180, largest: top), 180)
    }

    /// "The picture keeps the thumbnail's 16:9 shape ... Its parts stand 8 points from its edges and from each other,
    /// 11 at the left ...: the picture, as wide as the cell inside those margins ...; the chip line and the label line,
    /// 16 points high each; and with Notes on the note line, 14 high, 4 under the label. So at 212 points a cell is 173
    /// high ..., at 180 it is 155 and at 480, 323. Compact drops the pictures at any size, leaving the chip line and the
    /// label line, 56 high."
    func test_theCellsHeightFollowsItsWidthAndTheParts() {
        XCTAssertEqual(CueTileSize.picture(cellWidth: 212), CueTileSize.Size(width: 193, height: 109))
        XCTAssertEqual(CueTileSize.picture(cellWidth: 180), CueTileSize.Size(width: 161, height: 91))
        XCTAssertEqual(CueTileSize.picture(cellWidth: 480), CueTileSize.Size(width: 461, height: 259))
        let all = CueTileSize.Parts(thumbnails: true, chips: true, notes: false)
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: all), 173)
        XCTAssertEqual(CueTileSize.height(cellWidth: 180, parts: all), 155)
        XCTAssertEqual(CueTileSize.height(cellWidth: 320, parts: all), 233)
        XCTAssertEqual(CueTileSize.height(cellWidth: 480, parts: all), 323)
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: .init(thumbnails: false, chips: true, notes: false)), 56, "Compact")
        XCTAssertEqual(CueTileSize.height(cellWidth: 480, parts: .init(thumbnails: false, chips: true, notes: false)), 56, "at any size")
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: .init(thumbnails: true, chips: true, notes: true)), 191, "18 taller with Notes")
        XCTAssertEqual(CueTileSize.height(cellWidth: 212, parts: .init(thumbnails: false, chips: false, notes: false)), 32, "the label line alone")
        // Every size's picture is the thumbnail's shape, to within a point's rounding.
        for width in stride(from: 180.0, through: 480, by: 1) {
            let picture = CueTileSize.picture(cellWidth: width)
            XCTAssertEqual(picture.width * 9 / 16, picture.height, accuracy: 0.5, "at \(width)")
        }
    }
}
