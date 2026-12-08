// OAppUI — Spec 10 §4 and §6, Spec 11 §4 and §5 as corrected 2026-12-07 (Area
// 25): how a section's start is marked, in one place. Adam (stop 1): "Be
// prepared to change the visual style, I really can't make my mind up until I
// see it in a test program", so every measure of the mark is here, and the
// show grid, the cue grid's band and the text editor draw it through this.

import AppKit
import OApp
import OCore

@MainActor
enum SectionMark {
    // MARK: The measures

    /// Spec 10 §4 — "Tag | Tag height, 4-point corners, small size ...; and a section's start, semibold, on its
    /// section's hue with its words in the gut color (§6)", 5 either side of its words, as every tag.
    static let height: CGFloat = 16
    static let corner: CGFloat = 4
    static let padding: CGFloat = 5
    static var font: NSFont { AppFonts.font(.small, .semibold) }

    /// Spec 10 §6 — "the section's color as the left edge, 3 points wide and 3 in from the cell's side; at a
    /// section's first cue ..., the edge 5 points wide and 2 in"; the edge 8 from the cell's top and bottom.
    static let edgeWidth: CGFloat = 3
    static let edgeX: CGFloat = 3
    static let startEdgeWidth: CGFloat = 5
    static let startEdgeX: CGFloat = 2
    static let edgeInset: CGFloat = 8
    /// "the section's name in a tag of its color at the picture's top left, 4 points in"; in Compact "the chips
    /// following 8 points after it", or with Chips off "the label following 8 after it".
    static let pictureInset: CGFloat = 4
    static let gapAfter: CGFloat = 8

    /// Spec 11 §4 — the band's rule, 3 high, "stops 4 points short of the section's end", and "at its start the
    /// section's name in a tag of that color, 8 points in".
    static let ruleHeight: CGFloat = 3
    static let ruleGap: CGFloat = 4
    static let bandTagX: CGFloat = 8
    static let bandTagY: CGFloat = 6

    /// Spec 11 §5 — the margin's tag "8 points in and 4 under the rule, and a 3-point bar of that color running down
    /// from 4 under the tag ... to 10 points short of its last chunk's end".
    static let marginX: CGFloat = 8
    static let marginY: CGFloat = 4
    static let barWidth: CGFloat = 3
    static let barGap: CGFloat = 4
    static let barEndGap: CGFloat = 10

    /// The menus' and the color button's swatch.
    static let swatchSize: CGFloat = 12
    static let swatchCorner: CGFloat = 3

    // MARK: Drawing

    /// The color of a place in the palette of eight.
    static func color(_ hue: Int?) -> NSColor? { Palette.section(hue) }

    /// The tag's whole width for `name`: its words and their margins.
    static func width(of name: String) -> CGFloat {
        ceil(NSAttributedString(string: name, attributes: [.font: font]).size().width) + padding * 2 + 2
    }

    /// The tag's rect at `origin` (its top left in a flipped view), at most `maxWidth` wide.
    static func rect(for name: String, at origin: NSPoint, maxWidth: CGFloat) -> NSRect {
        rect(width: width(of: name), at: origin, maxWidth: maxWidth)
    }

    /// The same for a tag already measured: a cell measures its name once, when it is shown, not at each layout
    /// (Area 20 and 24: a step of the cell size lays out every cell).
    static func rect(width: CGFloat, at origin: NSPoint, maxWidth: CGFloat) -> NSRect {
        NSRect(x: origin.x, y: origin.y, width: max(0, min(width, maxWidth)), height: height)
    }

    /// Whole tags already drawn, by color and name: a step of the cell size draws every start cell again, and words are
    /// the dearest thing a cell draws (Area 24), so a tag that shows whole is drawn from its picture.
    private static var drawn: [String: NSImage] = [:]

    private static func picture(_ name: String, hue: NSColor) -> NSImage {
        let key = "\(hue.description)|\(name)"
        if let image = drawn[key] { return image }
        if drawn.count > 256 { drawn.removeAll() }
        let image = NSImage(size: NSSize(width: width(of: name), height: height), flipped: true) { rect in
            drawWords(name, hue: hue, in: rect)
            return true
        }
        image.cacheMode = .always
        drawn[key] = image
        return image
    }

    /// Draws the tag in `rect`, in a flipped view: the hue's fill, the name in the gut color, cut short with an
    /// ellipsis where it doesn't fit (Spec 10 §6).
    static func draw(_ name: String, hue: NSColor, in rect: NSRect) {
        guard rect.width > padding * 2 else { return }
        if rect.width >= width(ofDrawn: name) - 0.5 {
            picture(name, hue: hue).draw(in: NSRect(origin: rect.origin, size: NSSize(width: width(ofDrawn: name), height: height)),
                                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        drawWords(name, hue: hue, in: rect)
    }

    /// The widths of the names drawn, measured once each.
    private static var widths: [String: CGFloat] = [:]

    private static func width(ofDrawn name: String) -> CGFloat {
        if let width = widths[name] { return width }
        if widths.count > 256 { widths.removeAll() }
        let width = width(of: name)
        widths[name] = width
        return width
    }

    private static func drawWords(_ name: String, hue: NSColor, in rect: NSRect) {
        hue.setFill()
        NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).fill()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: Palette.gut, .paragraphStyle: style])
            .draw(with: NSRect(x: rect.minX + padding, y: rect.minY + 1, width: rect.width - padding * 2, height: height - 2),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Spec 10 §6 — the cell's edge, its start's or the one every other cue has.
    static func edge(starts: Bool, height cellHeight: CGFloat) -> NSRect {
        let width = starts ? startEdgeWidth : edgeWidth
        return NSRect(x: starts ? startEdgeX : edgeX, y: edgeInset, width: width, height: max(0, cellHeight - edgeInset * 2))
    }

    /// Spec 11 §4 — the color button: Spec 10 §4's small size, a raised square with the strong hairline.
    static let buttonSize: CGFloat = 24
    /// "at the row's end 8 points after the combo box".
    static let buttonGap: CGFloat = 8

    /// "each with its swatch": a small rounded square of a hue, for a menu's entry or the color button.
    static func swatch(_ hue: Int?) -> NSImage? {
        guard let color = color(hue) else { return nil }
        let size = NSSize(width: swatchSize, height: swatchSize)
        return NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: swatchCorner, yRadius: swatchCorner).fill()
            return true
        }
    }
}

/// Spec 11 §4 as corrected 2026-12-07 (Area 25, G-81) — "The color button ..., at the row's end 8 points after the
/// combo box, ... shows the section's color and opens Color's items ...; it is disabled for a cue in no section."
/// Spec 11 §10 — "the color button says "Section color" and the color". The inspector's and the Text page's.
@MainActor
final class SectionColorButton: NSView {
    /// The color shown, a place in the palette; nil for a cue in no section, which shows an empty well.
    var hue: Int? { didSet { if hue != oldValue { needsDisplay = true; describe() } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true; setAccessibilityEnabled(isEnabled) } } }
    /// What a press opens: the menu, under the button.
    var makeMenu: (@MainActor () -> NSMenu)?
    private var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(SectionWording.colorButton)
        describe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func describe() {
        setAccessibilityValue(hue.map { SectionWording.hue(SectionHue(index: $0)) } ?? "")
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: box, xRadius: Kit.Corner.regular, yRadius: Kit.Corner.regular)
        (isPressed ? Palette.strong : Palette.raised).setFill()
        path.fill()
        Palette.hairlineStrong.setStroke()
        path.lineWidth = 1
        path.stroke()
        let side = SectionMark.swatchSize
        let well = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let swatch = NSBezierPath(roundedRect: well, xRadius: SectionMark.swatchCorner, yRadius: SectionMark.swatchCorner)
        if let color = SectionMark.color(hue), isEnabled {
            color.setFill()
            swatch.fill()
        } else {
            Palette.hairlineStrong.setStroke()
            swatch.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        open()
        isPressed = false
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        open()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool { accessibilityPerformPress() }

    private func open() {
        guard let menu = makeMenu?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
    }
}
