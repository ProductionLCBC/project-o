import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §6, "A cue cell", and §18 as corrected 2026-12-05 (Area 20, Adam's
/// answer at its second stop): a cell draws its picture, its words, its chips
/// and its tags itself, in place of a dozen views of its own, and shows and
/// says exactly what it did: the label and the trigger, each chip with its
/// help and its VoiceOver element, the tags, the app's own words whole.
@MainActor
final class CueCellDrawingTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    func test_aCueCellIsOneViewUntilADropGivesItAWord() throws {
        let rig = try Rig()
        let cells = rig.view.grid.document.cells
        XCTAssertFalse(cells.isEmpty)
        for cell in cells {
            XCTAssertEqual(cell.subviews.map { String(describing: type(of: $0)) }, [], "cue \(cell.cell.number) is one view")
        }
        let verse = try rig.cell("Verse 1")
        XCTAssertTrue(verse.accept(.files(["/x/a.mov", "/x/b.mov"])))
        XCTAssertEqual(verse.subviews.map { String(describing: type(of: $0)) }, ["DropNoteView"], "the drop's word is a view of its own, made when it has one")
        XCTAssertEqual(verse.dropNote.text, "Drop several files, or a folder, on the pool.")
        rig.clock.advance(by: 5.1)
        XCTAssertEqual(verse.dropNote.text, "", "and goes after a few seconds")
    }

    func test_aCellSaysWhatItShows() throws {
        let rig = try Rig()
        rig.model.change { $0.showsNotes = false }
        rig.view.layoutSubtreeIfNeeded()
        for cell in rig.view.grid.document.cells {
            let label = !cell.cell.note.isEmpty ? cell.cell.label + "  ✎" : cell.cell.label
            XCTAssertEqual(cell.labelWords, label, "the label, with the note's glyph when notes aren't shown")
            XCTAssertEqual(cell.triggerWords, ShowWording.trigger(cell.cell, armedMs: cell.cell.isArmed ? rig.model.countdownMs : nil))
            let chips = cell.cell.chips.map { ShowWording.chip($0, label: rig.model.channelLabel($0.channel)) }
            XCTAssertEqual(cell.chipPlaces.map(\.words), chips, "a chip per channel the cue changes, in number order: the fixture's all fit")
            for place in cell.chipPlaces {
                XCTAssertEqual(cell.help(at: NSPoint(x: place.rect.midX, y: place.rect.midY)), place.words, "a chip's own help")
            }
            XCTAssertEqual(cell.clippedWords, [], "the app's own words show whole")
        }
        let noted = try XCTUnwrap(rig.view.grid.document.cells.first { !$0.cell.note.isEmpty })
        XCTAssertEqual(noted.help(at: NSPoint(x: 2, y: 2)), noted.cell.note, "the note on hover")
        // VoiceOver reaches each chip, with its words.
        let chipped = try XCTUnwrap(rig.view.grid.document.cells.first { !$0.chipPlaces.isEmpty })
        let spoken = (chipped.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityProtocol)?.accessibilityLabel() }
        XCTAssertEqual(spoken, chipped.chipPlaces.map(\.words))
        // The missing tag, said with the cell's words (Spec 10 §15).
        let missing = try XCTUnwrap(rig.view.grid.document.cells.first { $0.cell.missingMedia })
        XCTAssertEqual(missing.shownTags, ["missing"])
        XCTAssertTrue(missing.accessibilityLabel()?.hasSuffix("missing") ?? false)
    }

    /// The window as drawn, for a look at a stop: `O_RENDER_DIR=<folder>` writes `show-window.png` and `cells.png`.
    func test_theWindowDrawsItsCells() throws {
        let rig = try Rig()
        rig.view.layoutSubtreeIfNeeded()
        let view = rig.view
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        let data = try XCTUnwrap(picture.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 20_000, "something was drawn")
        guard let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] else { return }
        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("show-window.png"))
        // A close look at the grid's first cells.
        let grid = rig.view.grid.document
        let cells = grid.cells.prefix(4)
        let span = cells.reduce(NSRect.null) { $0.union($1.frame) }.insetBy(dx: -8, dy: -8)
        let close = try XCTUnwrap(grid.bitmapImageRepForCachingDisplay(in: span))
        grid.cacheDisplay(in: span, to: close)
        try XCTUnwrap(close.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("cells.png"))
    }

    /// Area 20 — "chips' drawing cached": a chip drawn from its picture looks as the chip drawn afresh, in every state,
    /// with and without its dot, at both of the Mac's scales. `O_RENDER_DIR` writes `chips.png`, the fresh row over
    /// the cached one.
    func test_aChipFromItsPictureLooksAsTheChipDrawnAfresh() throws {
        final class Canvas: NSView {
            var paint: (() -> Void)?
            override var isFlipped: Bool { true }
            override func draw(_ dirtyRect: NSRect) { paint?() }
        }
        let gain = CueChip.AttributeWrite(attribute: .gain, value: .gain(-6), isRedundant: false)
        let chips = [ChipState.new, .held, .redundant, .clear].flatMap { state in
            [CueChip(channel: 2, state: state), CueChip(channel: 12, state: state, attributes: [gain])]
        }
        let size = ChipDrawing.size
        func places() -> [NSRect] { chips.indices.map { NSRect(x: CGFloat($0) * (size.width + 4) + 4, y: 4, width: size.width, height: size.height) } }
        func picture(_ draw: @escaping (CueChip, NSRect) -> Void, scale: CGFloat) throws -> NSBitmapImageRep {
            let canvas = Canvas(frame: NSRect(x: 0, y: 0, width: CGFloat(chips.count) * (size.width + 4) + 4, height: size.height + 8))
            canvas.paint = { for (chip, rect) in zip(chips, places()) { draw(chip, rect) } }
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.bounds.width * scale), pixelsHigh: Int(canvas.bounds.height * scale),
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = canvas.bounds.size
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            return rep
        }
        for scale in [1, 2] as [CGFloat] {
            let fresh = try picture({ ChipDrawing.drawShapes($0, in: $1) }, scale: scale)
            let cached = try picture({ ChipDrawing.draw($0, in: $1) }, scale: scale)
            var far = 0
            var largest = 0
            for x in 0..<fresh.pixelsWide {
                for y in 0..<fresh.pixelsHigh {
                    guard let a = fresh.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let b = cached.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    let difference = Int(255 * max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                                                   abs(a.blueComponent - b.blueComponent), abs(a.alphaComponent - b.alphaComponent)))
                    largest = max(largest, difference)
                    if difference > 24 { far += 1 }
                }
            }
            let pixels = fresh.pixelsWide * fresh.pixelsHigh
            XCTAssertLessThan(Double(far) / Double(pixels), 0.01, "at \(scale)×: \(far) of \(pixels) pixels differ by more than 24 (largest \(largest))")
            if scale == 2, let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] {
                for (name, rep) in [("chips-fresh.png", fresh), ("chips-cached.png", cached)] {
                    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
                }
            }
        }
    }

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — "The picture keeps the thumbnail's 16:9 shape, so a cell grows
    /// whole. Its parts stand 8 points from its edges and from each other, 11 at the left".
    func test_thePictureKeepsTheThumbnailsShapeAtEverySize() throws {
        let rig = try Rig()
        rig.view.layoutSubtreeIfNeeded()
        // The top of the range: two a row of the grid at 1440 by 900 (Area 24, on Adam's word after his try).
        let largest = rig.model.largestCueWidth
        XCTAssertLessThan(largest, 480)
        for width in [180.0, 212, 320, largest] {
            rig.model.setCueWidth(width)
            rig.view.layoutSubtreeIfNeeded()
            let cell = try rig.cell("Verse 1")
            XCTAssertEqual(cell.frame.width, CGFloat(width))
            XCTAssertEqual(cell.frame.height, CGFloat(CueTileSize.height(cellWidth: width, parts: .init(rig.model.settings))))
            let picture = cell.pictureRect
            XCTAssertEqual(picture.minX, 11, "at \(width)")
            XCTAssertEqual(picture.minY, 8)
            XCTAssertEqual(cell.bounds.width - picture.maxX, 8, "8 from the right edge")
            XCTAssertEqual(Double(picture.width) * 9 / 16, Double(picture.height), accuracy: 0.5, "16:9 at \(width)")
            // The chip line 8 under the picture, the label line 8 under it, and 8 to the cell's foot.
            if let chip = cell.chipPlaces.first?.rect {
                XCTAssertEqual(chip.minY - picture.maxY, 8, "at \(width)")
                XCTAssertEqual(chip.minX, 11)
            }
            XCTAssertEqual(cell.clippedWords, [], "the app's own words show whole at \(width)")
        }
    }

    /// "The chips fill one line at the cell's width; when the rest don't fit, "+N" ends the line, inside the cell, and
    /// lists them on hover, and VoiceOver hears it as a button that says how many more and which".
    func test_plusNEndsTheLineInsideTheCellAndIsSpoken() throws {
        let rig = try Rig()
        let base = try rig.cell("Verse 1")
        var twelve = base.cell
        twelve.chips = (1...12).map { CueChip(channel: $0, state: $0 == 7 ? .clear : .new) }
        let cell = CueCellView(cell: twelve, section: base.section, model: rig.model, machineRoot: nil)
        for (width, shown) in [(180.0, 5), (212, 7), (320, 12), (480, 12)] {
            cell.frame = NSRect(x: 0, y: 0, width: width, height: Double(CueCellView.height(cellWidth: width, settings: rig.model.settings)))
            cell.layoutSubtreeIfNeeded()
            cell.layout()
            XCTAssertEqual(cell.chipPlaces.count, shown, "at \(width)")
            guard shown < 12 else {
                XCTAssertNil(cell.morePlace, "at \(width) every chip fits")
                continue
            }
            let more = try XCTUnwrap(cell.morePlace, "at \(width)")
            XCTAssertEqual(more.text, "+\(12 - shown)")
            XCTAssertLessThanOrEqual(more.rect.maxX, cell.bounds.width - 8, "inside the cell, short of its 8-point edge, at \(width)")
            XCTAssertGreaterThanOrEqual(more.rect.minX, try XCTUnwrap(cell.chipPlaces.last?.rect.maxX) + 4)
            XCTAssertTrue(more.words.hasPrefix("\(12 - shown) more: "), more.words)
            XCTAssertTrue(more.words.contains("12 "), "the last chip is listed: \(more.words)")
            XCTAssertEqual(cell.help(at: NSPoint(x: more.rect.midX, y: more.rect.midY)), more.words, "listed on hover")
            let elements = (cell.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            let spoken = try XCTUnwrap(elements.last)
            XCTAssertEqual(spoken.accessibilityRole(), .button)
            XCTAssertEqual(spoken.accessibilityLabel(), more.words, "VoiceOver hears it")
        }
    }

    /// Spec 10 §4 — "The live cue's red outline is 3 points" and "4 points for small things: ... a thumbnail inside a
    /// cell", which the cell was drawn short of (2.5 and 6) until Area 24.
    func test_theLiveOutlineIsThreePointsAndThePicturesCornersFour() throws {
        let rig = try Rig()
        let live = try XCTUnwrap(rig.view.grid.document.cells.first { $0.cell.isLive })
        XCTAssertEqual(live.outlineWidth, 3)
        XCTAssertEqual(CueCellView.pictureCorner, 4)
    }

    func test_editingInPlaceStillLiesOverThePicture() throws {
        let rig = try Rig()
        rig.view.layoutSubtreeIfNeeded()
        let cell = try rig.cell("Verse 1")
        XCTAssertEqual(cell.editRect.minY, 8, "over the picture, at its top")
        XCTAssertEqual(cell.editRect.height, 109, "the picture at 212 points: 193 by 109, 16:9 (Area 24)")
        rig.model.change { $0.showsThumbnails = false }
        rig.view.layoutSubtreeIfNeeded()
        let compact = try rig.cell("Verse 1")
        XCTAssertEqual(compact.editRect, compact.bounds, "over the whole cell when the grid is compact")
    }
}
