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
            let chips = cell.cell.shownChips.chips.map { ShowWording.chip($0, label: rig.model.channelLabel($0.channel)) }
            XCTAssertEqual(cell.chipPlaces.map(\.words), chips, "a chip per channel, in number order")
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

    func test_editingInPlaceStillLiesOverThePicture() throws {
        let rig = try Rig()
        rig.view.layoutSubtreeIfNeeded()
        let cell = try rig.cell("Verse 1")
        XCTAssertEqual(cell.editRect.minY, 8, "over the picture, at its top")
        XCTAssertEqual(cell.editRect.height, 96)
        rig.model.change { $0.showsThumbnails = false }
        rig.view.layoutSubtreeIfNeeded()
        let compact = try rig.cell("Verse 1")
        XCTAssertEqual(compact.editRect, compact.bounds, "over the whole cell when the grid is compact")
    }
}
