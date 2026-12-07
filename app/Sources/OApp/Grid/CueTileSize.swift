// OApp — Spec 10 §6 as corrected 2026-12-06 (Area 24), the cells' size.

import Foundation

/// Spec 10 §6 as corrected 2026-12-06 (Area 24), "The cells' size" — "Every
/// cue cell has one width, the same for every list: the size slider in the
/// grid's header sets it, from 180 points to the width at which two cells fill
/// a row of the grid as it stands, 212 at first, and so do a pinch on the
/// grid, the slider's arrow keys while it has the focus, and View ▸ Larger
/// Cues (⌘+) and Smaller Cues (⌘−), each a quarter larger or smaller, as far
/// as the range allows; `view.json` keeps it (§4). When the window or a
/// column's divider narrows the grid below two cells a row of the size chosen,
/// the cells shrink to fit two a row, and the size chosen comes back as the
/// grid widens again". Set as edit mode's zoom is (`CueGridZoom`).
public enum CueTileSize {
    /// "from 180 points" (180 in place of 160 on Adam's answer of 2026-12-06).
    public static let least: Double = 180
    public static let standard: Double = 212
    /// A size kept in `view.json` that no grid could show two a row is held here: no screen gives a grid of 4,000
    /// points, the width two cells of 2,000 need.
    public static let ceiling: Double = 2000
    /// "each a quarter larger or smaller".
    public static let step = 1.25
    /// The grid's margins and the room between two cells (Spec 10 §4: 12 from the panel's sides, cells 12 apart).
    public static let margin: Double = 12
    public static let gap: Double = 12

    /// "the width at which two cells fill a row of the grid as it stands", in whole points, never under 180.
    public static func largest(gridWidth: Double) -> Double {
        guard gridWidth.isFinite else { return least }
        return max(least, ((gridWidth - 2 * margin - gap) / 2).rounded(.down))
    }

    /// A size chosen, as `view.json` keeps it: whole points from 180 to the ceiling; one that isn't a number is the
    /// first size.
    public static func clamped(_ width: Double) -> Double {
        guard width.isFinite else { return standard }
        return min(ceiling, max(least, width.rounded()))
    }

    /// A width the slider, a pinch or the menus set, held to the range of a grid whose largest is `largest`.
    public static func clamped(_ width: Double, largest: Double) -> Double {
        min(max(least, largest), clamped(width))
    }

    /// "the cells shrink to fit two a row, and the size chosen comes back as the grid widens again": the width the cells
    /// show in a grid `gridWidth` wide.
    public static func shown(_ chosen: Double, gridWidth: Double) -> Double {
        min(clamped(chosen), largest(gridWidth: gridWidth))
    }

    /// A pinch's magnification, as AppKit reports it (0.1 for a tenth wider), applied to the width.
    public static func pinched(_ width: Double, by magnification: Double, largest: Double) -> Double {
        clamped(width * (1 + magnification), largest: largest)
    }

    /// View ▸ Larger Cues (⌘+, or ⌘=).
    public static func larger(_ width: Double, largest: Double) -> Double { clamped(width * step, largest: largest) }

    /// View ▸ Smaller Cues (⌘−).
    public static func smaller(_ width: Double, largest: Double) -> Double { clamped(width / step, largest: largest) }

    // MARK: - What a cell of a width holds

    /// "Its parts stand 8 points from its edges and from each other, 11 at the left, where the section's edge stands".
    public static let inset: Double = 8
    public static let leftInset: Double = 11
    /// "the chip line and the label line, 16 points high each; and with Notes on the note line, 14 high, 4 under the label".
    public static let lineHeight: Double = 16
    public static let noteHeight: Double = 14
    public static let noteGap: Double = 4

    public struct Size: Equatable, Sendable {
        public var width: Double
        public var height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    /// The parts a cell shows, from the grid's View menu (Spec 10 §6, "The grid header").
    public struct Parts: Equatable, Sendable {
        public var thumbnails: Bool
        public var chips: Bool
        public var notes: Bool

        public init(thumbnails: Bool, chips: Bool, notes: Bool) {
            self.thumbnails = thumbnails
            self.chips = chips
            self.notes = notes
        }

        public init(_ settings: ViewSettings) {
            self.init(thumbnails: settings.showsThumbnails, chips: settings.showsChips, notes: settings.showsNotes)
        }
    }

    /// "The picture keeps the thumbnail's 16:9 shape ...: the picture, as wide as the cell inside those margins".
    public static func picture(cellWidth: Double) -> Size {
        let width = cellWidth - leftInset - inset
        return Size(width: width, height: (width * 9 / 16).rounded())
    }

    /// "So at 212 points a cell is 173 high ..., at 180 it is 155 and at 380, 267. Compact drops the pictures at any
    /// size, leaving the chip line and the label line, 56 high."
    public static func height(cellWidth: Double, parts: Parts) -> Double {
        var height = inset
        if parts.thumbnails { height += picture(cellWidth: cellWidth).height + inset }
        if parts.chips { height += lineHeight + inset }
        height += lineHeight
        if parts.notes { height += noteGap + noteHeight }
        return height + inset
    }
}
