// OApp — Spec 10 §9 as corrected 2026-12-08 (Area 28), the command log's sizes.

import Foundation

/// Spec 10 §9 as corrected 2026-12-08 (Area 28), "The panel" — "Its first
/// row, 12 points from its top and sides ... Under that row, the lines";
/// "A divider under the log sets its height, from its first row and two
/// lines to leaving the grid its header and one row of cells; it starts at
/// its first row and five lines, 194 points (G-152)". On §4's spacing rule:
/// the first row's controls 28 high, the lines 12 under it as list rows of
/// 26, ending 12 above the panel's foot.
public enum CommandLogLayout {
    /// The panel's margin from its top, sides and foot, and the gap between its first row and its lines (§4).
    public static let margin = 12.0
    /// The first row's controls: "regular" (§4).
    public static let rowControls = 28.0
    /// A list row (§4's Log line).
    public static let lineHeight = 26.0
    /// The lines' list is 4 in from the panel's sides, so their words sit at its 12.
    public static let listInset = 4.0

    /// Collapsed: "the – button collapses the log to its first row" — 12, the row, 12.
    public static let collapsedHeight = margin + rowControls + margin
    /// "its first row and two lines": the least the divider leaves it, and the least the window takes it down to (G-150).
    public static let minimumHeight = height(lines: 2)
    /// "it starts at its first row and five lines, 194 points".
    public static let standardHeight = height(lines: 5)

    /// The panel's height holding `lines` rows of lines.
    public static func height(lines: Int) -> Double {
        collapsedHeight + Double(lines) * lineHeight + margin
    }

    /// A height read from `view.json` or dragged: never under two lines; nothing that doesn't read.
    public static func clamped(_ height: Double) -> Double {
        height.isFinite ? max(minimumHeight, height) : standardHeight
    }
}
