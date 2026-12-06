import XCTest
@testable import OApp

/// Spec 10 §6 as corrected 2026-12-06 (Area 24), "The cells' size" — "Every
/// cue cell has one width, the same for every list: the size slider in the
/// grid's header sets it, from 180 to 480 points, 212 at first, and so do a
/// pinch on the grid, the slider's arrow keys while it has the focus, and View
/// ▸ Larger Cues (⌘+) and Smaller Cues (⌘−), each a quarter larger or smaller,
/// as far as the range allows". As edit mode's zoom is tested (`CueGridZoom`).
final class CueTileSizeTests: XCTestCase {
    func test_theSizeRunsFrom180To480And212AtFirstInWholePoints() {
        XCTAssertEqual(CueTileSize.range, 180...480, "180 since Adam's answer of 2026-12-06, in place of 160")
        XCTAssertEqual(CueTileSize.standard, 212)
        XCTAssertEqual(CueTileSize.clamped(100), 180)
        XCTAssertEqual(CueTileSize.clamped(900), 480)
        XCTAssertEqual(CueTileSize.clamped(300.4), 300)
        XCTAssertEqual(CueTileSize.clamped(.nan), 212, "a width that isn't a number is the first size")
        XCTAssertEqual(CueTileSize.clamped(.infinity), 212)
    }

    func test_aPinchAndTheMenusStepIt() {
        XCTAssertEqual(CueTileSize.pinched(212, by: 0.1), 233, "a tenth wider")
        XCTAssertEqual(CueTileSize.pinched(212, by: -0.5), 180, "never under 180")
        XCTAssertEqual(CueTileSize.pinched(450, by: 0.5), 480, "never over 480")
        XCTAssertEqual(CueTileSize.larger(212), 265, "a quarter larger")
        XCTAssertEqual(CueTileSize.smaller(240), 192, "a quarter smaller")
        XCTAssertEqual(CueTileSize.smaller(212), 180, "as far as the range allows")
        XCTAssertEqual(CueTileSize.larger(450), 480)
        XCTAssertEqual(CueTileSize.smaller(200), 180)
        XCTAssertEqual(CueTileSize.larger(480), 480)
        XCTAssertEqual(CueTileSize.smaller(180), 180)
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
