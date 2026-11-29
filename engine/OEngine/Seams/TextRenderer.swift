// OEngine — Spec 4 §14, the `TextRenderer` seam; Spec 4 §8, text rasterization.

import Foundation
import OCore

/// Spec 4 §14 — `TextRenderer`: "Per-line Core Graphics raster" in v1;
/// "Glyph atlas or SDF glyphs from the same Core Text layout" later. Spec 4
/// §8 — the rasterizer "turns (text fields, text style, box frame in pixels)
/// into textures the stack pass can sample, and it does so off the render
/// thread, cached, and in a form that keeps the door open to per-glyph
/// animation."
public protocol TextRenderer: AnyObject, Sendable {
    var name: String { get }
    /// Spec 4 §8 — "the machine's fallback font": what stands in for a font
    /// that is missing, and what a failed raster is retried with (Spec 4 §12).
    var fallbackFont: String { get }
    /// Spec 10 §11 — the Media page's "fallback font", which an edit changes
    /// at once (Area 17): the font the next raster falls back to.
    func setFallbackFont(_ name: String)
    /// Spec 4 §8 — layout, fit and raster one job. Off the render thread.
    func rasterize(_ job: TextJob) throws -> TextRaster
}

extension TextRenderer {
    /// A renderer with no fallback of its own to change, such as a test's.
    public func setFallbackFont(_ name: String) {}
}

/// Spec 4 §8 — "recording the substitution for pre-flight": one font that
/// stood in for another, and how many rasters it did so for.
public struct FontSubstitution: Equatable, Sendable, CustomStringConvertible {
    public var requested: String
    public var actual: String
    public var count: Int

    public init(requested: String, actual: String, count: Int) {
        self.requested = requested
        self.actual = actual
        self.count = count
    }

    public var description: String { "\(requested) -> \(actual) (\(count))" }
}

/// Spec 4 §8 — the result of one rasterization: one bitmap per line, the
/// layout the stack pass positions the lines by, and the glyph runs kept
/// "so that when per-glyph animation arrives, the renderer can switch to a
/// glyph atlas".
public struct TextRaster: Sendable {
    public var lines: [RasterLine]
    public var layout: TextLayout
    /// Spec 4 §8 — the font that drew it, and whether it stood in for the
    /// one the style asked for (recorded for pre-flight).
    public var substitutedFont: String?

    public init(lines: [RasterLine], layout: TextLayout, substitutedFont: String? = nil) {
        self.lines = lines
        self.layout = layout
        self.substitutedFont = substitutedFont
    }

    /// The cache weighs entries by their texture bytes (Spec 4 §5, §8).
    public var bytes: Int { lines.reduce(0) { $0 + $1.bytes } }
}

/// One line's premultiplied BGRA8 bitmap and where it sits in the box.
public struct RasterLine: @unchecked Sendable {
    /// The line's frame in box pixels, including outline and shadow extents.
    public var frame: PixelRect
    public var width: Int
    public var height: Int
    public var bytesPerRow: Int
    public var pixels: Data

    public init(frame: PixelRect, width: Int, height: Int, bytesPerRow: Int, pixels: Data) {
        self.frame = frame
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.pixels = pixels
    }

    public var bytes: Int { pixels.count }
}

/// Spec 4 §8 — "The glyph-run model is kept ... for every line, every glyph's
/// ID, font, position and advance", plus the fitted point size and whether
/// the text was cut: by `maxLines`, or because it overflowed the box at its
/// size (Spec 6 §4, "the overflow is reported for the editor and pre-flight").
public struct TextLayout: Equatable, Sendable {
    public var pointSize: Double
    public var lines: [LayoutLine]
    public var overflowed: Bool
    /// Spec 6 §4 — "keeps the whole lines that fit, counted from the top":
    /// how many lines the text would have had at the size drawn that are not
    /// among them. Spec 11 §3 reports it for a layout's sample as `linesCut`.
    public var linesCut: Int

    public init(pointSize: Double, lines: [LayoutLine], overflowed: Bool, linesCut: Int = 0) {
        self.pointSize = pointSize
        self.lines = lines
        self.overflowed = overflowed
        self.linesCut = linesCut
    }
}

public struct LayoutLine: Equatable, Sendable {
    public var text: String
    public var origin: PixelRect
    public var runs: [GlyphRun]

    public init(text: String, origin: PixelRect, runs: [GlyphRun]) {
        self.text = text
        self.origin = origin
        self.runs = runs
    }
}

public struct GlyphRun: Equatable, Sendable {
    public var font: String
    public var glyphs: [UInt16]
    public var positions: [Float]
    public var advances: [Float]

    public init(font: String, glyphs: [UInt16], positions: [Float], advances: [Float]) {
        self.font = font
        self.glyphs = glyphs
        self.positions = positions
        self.advances = advances
    }
}
