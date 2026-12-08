// OAppUI — the few pieces every region is drawn from: a label, a tag, a flat button, a dot.

import AppKit
import OApp

/// A view whose origin is its top-left corner, with a filled, rounded background: what every region is laid out in.
@MainActor
class Surface: NSView {
    override var isFlipped: Bool { true }

    // Each drawn again only when it changes (Area 20): views set them on every refresh, the top bar at every tick.
    var fill: NSColor? { didSet { if fill != oldValue { needsDisplay = true } } }
    var radius: CGFloat = 0 { didSet { if radius != oldValue { needsDisplay = true } } }
    /// An outline drawn inside the bounds, and how heavy it is.
    var outline: NSColor? { didSet { if outline != oldValue { needsDisplay = true } } }
    var outlineWidth: CGFloat = 1 { didSet { if outlineWidth != oldValue { needsDisplay = true } } }
    var isDashed = false { didSet { if isDashed != oldValue { needsDisplay = true } } }

    /// The outline as it is drawn: Spec 10 §15 — "Increase Contrast thickens borders and outlines."
    var drawnOutlineWidth: CGFloat { outlineWidth * Look.outlineScale }

    /// Whether the running app draws surfaces marked `drawnByLayer` through their layers: the app turns it on at launch.
    /// Offscreen pictures (the tests' renders) draw no layer properties, so there every surface paints itself.
    static var layersDraw = false

    /// A surface that draws nothing but its fill, corners and outline can have its layer draw them, so resizing it
    /// repaints nothing (Area 22: each step of the right column's divider repainted every panel it resized).
    var drawnByLayer = false { didSet { if drawnByLayer != oldValue { needsDisplay = true } } }

    override var wantsUpdateLayer: Bool { drawnByLayer && Self.layersDraw }

    override func updateLayer() {
        guard let layer else { return }
        layer.backgroundColor = fill?.cgColor
        layer.cornerRadius = radius
        layer.borderColor = outline?.cgColor
        layer.borderWidth = outline == nil ? 0 : drawnOutlineWidth
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = drawnOutlineWidth
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: outline == nil ? 0 : width / 2, dy: outline == nil ? 0 : width / 2),
                                xRadius: radius, yRadius: radius)
        if let fill {
            fill.setFill()
            path.fill()
        }
        if let outline {
            outline.setStroke()
            path.lineWidth = width
            if isDashed { path.setLineDash([4, 3], count: 2, phase: 0) }
            path.stroke()
        }
    }
}

@MainActor
enum Kit {
    /// Spec 10 §4, "Controls" — "One size per role, everywhere": large 40, regular 28, small 24, pill 20, tag 16.
    enum Height {
        static let large: CGFloat = 40
        static let regular: CGFloat = 28
        static let small: CGFloat = 24
        static let pill: CGFloat = 20
        static let tag: CGFloat = 16
        /// Every control height the reference allows, for Area 22's audit.
        static let all: Set<CGFloat> = [large, regular, small, pill, tag]
    }

    /// Spec 10 §4, "Corners" — "4 points for small things ... 6 for controls, panels, cells and tiles".
    enum Corner {
        static let small: CGFloat = 4
        static let regular: CGFloat = 6
    }

    /// Spec 10 §4, "Spacing" — "a 4-point grid: 4, 8, 12, 16 and 24, with 2 inside a well. Panels stand 4 apart and hold
    /// their content 12 from their edge."
    enum Space {
        static let well: CGFloat = 2
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let regular: CGFloat = 12
        static let large: CGFloat = 16
        static let section: CGFloat = 24
    }

    /// Spec 10 §4, "Panel" — "Its header is 36 points high".
    static let panelHeader: CGFloat = 36
    /// Spec 10 §4, "Spacing", as corrected 2026-12-06 on Adam's word — "every panel and bar holds its content 12 points
    /// from each of its edges, top and bottom as well as the sides; within a panel, rows stand 12 apart and the controls
    /// of a row 8 apart, groups of controls 12".
    static let inset: CGFloat = Space.regular
    static let rowGap: CGFloat = Space.regular
    static let controlGap: CGFloat = Space.small
    /// Spec 10 §4 — "Whatever can be clicked takes clicks over at least 20 points".
    static let hitArea: CGFloat = 20
    /// Spec 10 §4, "States" — "Focus | A 2-point blue ring 2 points outside the shape".
    static let focusRingWidth: CGFloat = 2
    static let focusRingGap: CGFloat = 2

    /// A line of text that never takes typing, at a size of the scale (Spec 10 §4, "Type"). With no color given it is
    /// the palette's text color.
    static func label(_ text: String = "", _ size: AppFonts.Size, weight: AppFonts.Weight = .regular, color: NSColor? = nil,
                      digits: AppFonts.Digits = .proportional) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = AppFonts.font(size, weight, digits: digits)
        field.textColor = color ?? Palette.text
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.isSelectable = false
        return field
    }

    /// A line of text at a size given in points: the form views not yet on the scale use, until Area 22 moves them
    /// (stages 3 and 4). (The default color is resolved in here and not in the signature: Swift 6.0.3's compiler
    /// crashes on a main-actor default argument reached from a stored property's initializer.)
    static func label(_ text: String = "", size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor? = nil, mono: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = mono ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        field.textColor = color ?? Palette.text
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.isSelectable = false
        return field
    }

    /// Spec 10 §4 — "Section heading | Small, semibold, small capitals tracked 6%, dim" (Spec 10 §5: "headers in small capitals").
    static func heading(_ text: String) -> NSTextField {
        let field = label("", .small, weight: .semibold, color: Palette.dimText)
        setHeading(field, text)
        return field
    }

    /// The heading's words: tracked 6% of the small size.
    static let headingTracking = AppFonts.Size.small.points * 0.06

    static func setHeading(_ field: NSTextField, _ text: String) {
        field.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
            .kern: headingTracking, .font: AppFonts.font(.small, .semibold), .foregroundColor: Palette.dimText,
        ])
        field.setAccessibilityLabel(text)
    }

    /// Spec 10 §4 — "Focus | A 2-point blue ring 2 points outside the shape, never drawn on a blue fill": the ring's
    /// path around a shape with corners of `radius`, its line centered 2 + 1 points out.
    static func focusRingPath(around rect: NSRect, radius: CGFloat) -> NSBezierPath {
        let out = focusRingGap + focusRingWidth / 2
        let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -out, dy: -out), xRadius: radius + out, yRadius: radius + out)
        ring.lineWidth = focusRingWidth * Look.outlineScale
        return ring
    }

    /// Spec 10 §4 — "Field | Text, search and number fields: the well, a strong hairline edge, 6-point corners, body
    /// size; ... a number field's digits are tabular and right-aligned; placeholders faint."
    static func dressField(_ field: NSTextField, digits: AppFonts.Digits = .proportional) {
        field.font = AppFonts.font(.body, digits: digits)
        field.textColor = Palette.text
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = true
        field.backgroundColor = Palette.well
        field.focusRingType = .none
        field.wantsLayer = true
        field.layer?.cornerRadius = Corner.regular
        field.layer?.borderWidth = 1
        field.layer?.borderColor = Palette.hairlineStrong.cgColor
        if let placeholder = field.placeholderString {
            field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .foregroundColor: Palette.faintText, .font: AppFonts.font(.body, digits: digits),
            ])
        }
    }

    /// Shows or hides the focus ring of `view`, as a layer outside its bounds (a view's own drawing can't reach past
    /// them). `radius` is the shape's corner; a circle's is half its width.
    static func showFocusRing(_ shown: Bool, on view: NSView, around rect: NSRect? = nil, radius: CGFloat) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let name = "Kit.focusRing"
        let existing = layer.sublayers?.first { $0.name == name } as? CAShapeLayer
        guard shown else { existing?.removeFromSuperlayer(); return }
        let ring = existing ?? CAShapeLayer()
        ring.name = name
        ring.fillColor = nil
        ring.strokeColor = Palette.selection.cgColor
        ring.lineWidth = focusRingWidth * Look.outlineScale
        let out = focusRingGap + focusRingWidth / 2
        let shape = (rect ?? view.bounds).insetBy(dx: -out, dy: -out)
        ring.path = CGPath(roundedRect: shape, cornerWidth: min(radius + out, shape.width / 2), cornerHeight: min(radius + out, shape.height / 2), transform: nil)
        layer.masksToBounds = false
        if existing == nil { layer.addSublayer(ring) }
    }

    /// Spec 10 §4 — "Field | ... a search field has the magnifier": the well, a strong hairline edge, 6-point corners, body
    /// size, its focus the kit's ring.
    static func dressSearch(_ field: NSSearchField) {
        dressField(field)
        (field.cell as? NSSearchFieldCell)?.searchButtonCell?.isBordered = false
    }

    /// The width a single line of this field's text needs, as the cell that
    /// draws it measures it now. (Not `intrinsicContentSize`, which AppKit
    /// keeps from before the text last changed; and not the attributed
    /// string's own size, which comes out narrower than the cell draws a
    /// centered line: the countdown read "…" on a real run for that.)
    static func width(of field: NSTextField) -> CGFloat {
        guard !field.stringValue.isEmpty, let cell = field.cell else { return 0 }
        let measured = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 200)).width
        return ceil(max(measured, field.attributedStringValue.size().width + 4)) + 2
    }

    /// Marks a label that holds what the operator or the library wrote (a
    /// title, a cue's label, a file's name), which may be cut short with an
    /// ellipsis where space runs out. Every other label is the app's own
    /// wording and must fit (Spec 10 §18: "nothing is clipped").
    static let mayTruncate = 1

    @discardableResult
    static func content(_ field: NSTextField) -> NSTextField {
        field.tag = mayTruncate
        return field
    }

    /// Whether a label shows all of its text in the frame it has.
    static func fits(_ field: NSTextField) -> Bool {
        field.stringValue.isEmpty || field.frame.width >= width(of: field) - 0.5
    }

    /// A search field in the window's look, which says it is one (Spec 10 §9, "A text field").
    static func search(placeholder: String) -> NSSearchField {
        let field = ShowSearchField(frame: .zero)
        field.placeholderString = placeholder
        dressSearch(field)
        field.setAccessibilityLabel(placeholder)
        field.sendsSearchStringImmediately = true
        return field
    }
}

/// Spec 10 §4, "Field" — a field's cell that sets its line in the middle of the field's height, a little in from its
/// edges; a field of several lines starts at its top. Every field of the app draws with it (moved into the kit from
/// edit mode's inspector, Area 22).
final class CenteredFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var drawn = super.drawingRect(forBounds: rect).insetBy(dx: 4, dy: 0)
        guard usesSingleLineMode || !wraps else {
            drawn.origin.y += 4
            drawn.size.height -= 6
            return drawn
        }
        let face = font ?? .systemFont(ofSize: AppFonts.Size.body.rawValue)
        let line = ceil(face.ascender - face.descender + face.leading) + 2
        let spare = drawn.height - line
        if spare > 0 {
            drawn.origin.y += floor(spare / 2)
            drawn.size.height = line
        }
        return drawn
    }
}

/// Spec 10 §4, "Field" — a search field's cell that sets its words, its magnifier and its clear button on the middle of
/// the field's height, which the system's sets at the top of a field taller than its own (Area 22, after Adam's look of
/// 2026-12-06: the fields' words stood high).
final class KitSearchFieldCell: NSSearchFieldCell {
    private func centered(_ rect: NSRect, height: CGFloat, in bounds: NSRect) -> NSRect {
        var placed = rect
        placed.size.height = min(height, bounds.height)
        placed.origin.y = bounds.minY + floor((bounds.height - placed.height) / 2)
        return placed
    }

    private var lineHeight: CGFloat {
        let face = font ?? AppFonts.font(.body)
        return ceil(face.ascender - face.descender + face.leading) + 2
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        centered(super.searchTextRect(forBounds: rect), height: lineHeight, in: rect)
    }

    /// Where the words and the placeholder draw: on the middle too.
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let drawn = super.drawingRect(forBounds: rect)
        return centered(drawn, height: lineHeight, in: rect)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        centered(super.titleRect(forBounds: rect), height: lineHeight, in: rect)
    }

    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        let button = super.searchButtonRect(forBounds: rect)
        return centered(button, height: button.height, in: rect)
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        let button = super.cancelButtonRect(forBounds: rect)
        return centered(button, height: button.height, in: rect)
    }
}

/// Spec 10 §4, "Field" — the app's search field: §4's field with its words on its middle.
@MainActor
class KitSearchField: NSSearchField {
    override class var cellClass: AnyClass? {
        get { KitSearchFieldCell.self }
        set {}
    }
}

/// A small word on something: "local", "missing", "updated".
@MainActor
final class TagView: Surface {
    enum Style {
        case quiet, red, amber, dashedRed
    }

    private let label = Kit.label("", .small, weight: .medium)

    init(_ text: String, style: Style = .quiet) {
        super.init(frame: .zero)
        radius = Kit.Corner.small
        addSubview(label)
        set(text, style: style)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Spec 10 §4 — "Tag | Tag height, 4-point corners, small size, medium: quiet (strong, dim words), red, amber, dashed
    /// red (each on its tint, its words on the tint)": the fill, words and edge of each style.
    static func look(_ style: Style) -> (fill: NSColor, words: NSColor, edge: NSColor?, dashed: Bool) {
        switch style {
        case .quiet: return (Palette.strong, Palette.dimText, nil, false)
        case .red: return (Palette.liveTint, Palette.liveText, nil, false)
        case .amber: return (Palette.browsingTint, Palette.browsingText, nil, false)
        case .dashedRed: return (Palette.liveTint, Palette.liveText, Palette.live, true)
        }
    }

    func set(_ text: String, style: Style) {
        label.stringValue = text
        let look = Self.look(style)
        fill = look.fill
        outline = look.edge
        isDashed = look.dashed
        label.textColor = look.words
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        frame.size = fitting
    }

    var text: String { label.stringValue }

    var fitting: NSSize {
        NSSize(width: Kit.width(of: label) + 10, height: Kit.Height.tag)
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 5, y: 1, width: bounds.width - 10, height: Kit.Height.tag - 2)
    }
}

/// A button drawn flat in the window's look. It acts on the press where the
/// spec says so (`actsOnPress`), and is its own VoiceOver button with a
/// label and, when disabled, the reason (Spec 10 §1, §15).
@MainActor
final class FlatButton: NSControl {
    /// Spec 10 §4, "Button" — "Plain: raised with a hairline edge. Strong: the strong fill, semibold. Danger: the red
    /// tint, the red edge, red words on the tint, semibold. Amber: the amber tint and its words (Back to Live, Hold).
    /// Bare: no fill until hovered." And a segmented control's segment: dim words until chosen.
    enum Style: CaseIterable {
        case plain
        case strong
        case danger
        case amber
        case bare
        case segment
        /// The name `strong` had while Next was blue; views move onto `.strong` in Area 22's stage 3.
        case primary
        /// The name `danger` had in edit mode; views move onto `.danger` in Area 22's stage 3.
        case dangerTint
        /// A list's + row (Add Command, Add Channel, a section's add): no fill until hovered, a dashed edge in the strong
        /// hairline, dim words (Spec 10 §4, "Strong hairline ... a dashed + row"; Adam's drawing of the inspector).
        case addRow
    }

    /// Spec 10 §4, "States" — rest, hover (one step lighter), pressed (two steps), disabled. Selected and focus are
    /// `isOn` and the keyboard focus.
    enum State: CaseIterable, Sendable {
        case rest, hover, pressed, disabled
    }

    /// How a button draws in a state: its fill (nil for none), its words' color and weight, its edge and the edge's width.
    struct Drawn: Equatable {
        var fill: NSColor?
        var words: NSColor
        var edge: NSColor?
        var edgeWidth: CGFloat
        var weight: AppFonts.Weight
        /// Whether the edge is dashed: a + row's.
        var dashed = false
    }

    /// Spec 10 §4's tables, for every style and state: the one function the button draws from and the tests read.
    /// `isOn` is selected (the strong fill in a set; the blue tint and edge on a cell, `onRaised`); `lit` is a Clears
    /// tile's state (Spec 10 §7: the red fill with gut words while all its targets are on, a red edge while some are).
    static func drawn(_ style: Style, _ state: State, isOn: Bool = false, onRaised: Bool = false, lit: ClearsTile.Lit = .off) -> Drawn {
        var steps: (rest: NSColor?, hover: NSColor?, pressed: NSColor?)
        var words = Palette.text
        var edge: NSColor? = Palette.hairline
        var edgeWidth: CGFloat = 1
        var weight = AppFonts.Weight.medium
        switch style {
        case .plain:
            steps = onRaised ? (Palette.strong, Palette.strongHover, Palette.strongPressed) : (Palette.raised, Palette.raisedHover, Palette.strong)
        case .strong, .primary:
            steps = (Palette.strong, Palette.strongHover, Palette.strongPressed)
            weight = .semibold
        case .danger, .dangerTint:
            steps = (Palette.liveTint, Palette.liveTintHover, Palette.liveTintPressed)
            words = Palette.liveText
            edge = Palette.liveEdge
            weight = .semibold
        case .amber:
            steps = (Palette.browsingTint, Palette.browsingTintHover, Palette.browsingTintPressed)
            words = Palette.browsingText
            edge = nil
        case .bare:
            steps = (nil, Palette.raised, Palette.raisedHover)
            edge = nil
        case .segment:
            steps = (nil, Palette.raised, Palette.raisedHover)
            words = state == .rest ? Palette.dimText : Palette.text
            edge = nil
        case .addRow:
            steps = (nil, Palette.raised, Palette.raisedHover)
            words = state == .rest ? Palette.dimText : Palette.text
            edge = Palette.hairlineStrong
        }
        var fill: NSColor? = state == .hover ? steps.hover : (state == .pressed ? steps.pressed : steps.rest)
        if isOn {
            if onRaised {
                fill = Palette.selectionTint
                edge = Palette.selection
                edgeWidth = 2
            } else {
                fill = state == .pressed ? Palette.strongPressed : (state == .hover ? Palette.strongHover : Palette.strong)
                edge = nil
                weight = .semibold
            }
            words = Palette.text
        }
        switch lit {
        case .off: break
        case .some:
            edge = Palette.live
            edgeWidth = 1.5
        case .all:
            fill = Palette.live
            words = Palette.onSolid
            edge = nil
            weight = .semibold
        }
        if state == .disabled {
            fill = style == .bare || style == .segment || style == .addRow ? nil : Palette.raised
            words = Palette.faintText
            edge = style == .addRow ? Palette.hairline : nil
        }
        return Drawn(fill: fill, words: words, edge: edge, edgeWidth: edgeWidth, weight: weight, dashed: style == .addRow)
    }

    /// The state the button is in now.
    var state: State { !isEnabled ? .disabled : (isDown ? .pressed : (isHovered ? .hover : .rest)) }

    // Each drawn again only when it changes (Area 20): regions set them on every refresh.
    var style = Style.plain { didSet { if style != oldValue { needsDisplay = true } } }
    /// Drawn as a small tag, in that tag's colors: a tag that opens
    /// something is a button like any other (Spec 10 §8).
    var tagStyle: TagView.Style? { didSet { if tagStyle != oldValue { refresh() } } }
    var title = "" { didSet { if title != oldValue { refresh(); invalidateIntrinsicContentSize() } } }
    var fontSize: CGFloat = 12 { didSet { if fontSize != oldValue { refresh() } } }
    /// A weight the owner fixes; nil takes the style's (Spec 10 §4: medium, strong and danger semibold, chosen semibold).
    var fontWeight: NSFont.Weight? { didSet { if fontWeight != oldValue { refresh() } } }
    /// The words' size on Spec 10 §4's scale; set, it replaces `fontSize` (views move onto it in Area 22).
    var textSize: AppFonts.Size? { didSet { if textSize != oldValue { refresh() } } }
    /// Spec 10 §7 — a tile "lights red while all its targets are on, and shows a red outline while only some are".
    var lit = ClearsTile.Lit.off { didSet { if lit != oldValue { needsDisplay = true } } }
    /// Selected, as one of a set: a tab, a segment.
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?
    /// Whether it sits on a raised surface, a cell, and so is drawn one step lighter to stand off it.
    var isOnRaised = false { didSet { if isOnRaised != oldValue { needsDisplay = true } } }
    /// Why it is disabled, shown as its tooltip and read by VoiceOver.
    var reason: String? { didSet { if reason != oldValue { refresh() } } }
    private var isDown = false
    private var isHovered = false
    private var tracking: NSTrackingArea?

    /// Whether a press is under way: the mouse went down on it and hasn't come up. A region that draws itself anew
    /// waits while one of its buttons is held (`NSView.holdsPress`), or the press would be lost with the button.
    var isHeld: Bool { isDown }

    init(_ title: String = "", style: Style = .plain, onPress: (() -> Void)? = nil) {
        super.init(frame: .zero)
        self.style = style
        self.title = title
        self.onPress = onPress
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var isEnabled: Bool { didSet { if isEnabled != oldValue { refresh() } } }

    private var drawnNow: Drawn { Self.drawn(style, state, isOn: isOn, onRaised: isOnRaised, lit: lit) }

    private var font_: NSFont {
        let weight = fontWeight ?? drawnNow.weight.system
        if let textSize { return .systemFont(ofSize: textSize.points, weight: weight) }
        return .systemFont(ofSize: fontSize, weight: weight)
    }

    /// What the words are measured in: a segment at the chosen one's semibold, so choosing it never widens it or moves
    /// its neighbors (Spec 10 §4, "Nothing moves under the pointer").
    private var measuringFont: NSFont {
        guard style == .segment, fontWeight == nil else { return font_ }
        return .systemFont(ofSize: textSize?.points ?? fontSize, weight: .semibold)
    }

    /// What auto layout reads (the engine banner's row): its words' width at the regular height.
    override var intrinsicContentSize: NSSize { NSSize(width: fitting.width, height: Kit.Height.regular) }

    /// Where its words stand in its bounds, as `draw` places them. Spec 10 §4 as corrected 2026-12-06: "a borderless
    /// button is placed by its words, which line up with the edge of what is above or below it".
    var wordsFrame: NSRect {
        let size = (title as NSString).size(withAttributes: [.font: font_])
        let chevronWidth: CGFloat = !showsChevron ? 0 : 14
        let x = leading ? 8 : (bounds.width - size.width - chevronWidth) / 2
        return NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width + chevronWidth, height: size.height)
    }

    /// How far its words stand in from its sides at its fitting width: what a borderless button is moved out by, so its
    /// words, not its frame, meet the edge.
    var wordsInset: CGFloat {
        let size = (title as NSString).size(withAttributes: [.font: font_])
        let chevronWidth: CGFloat = !showsChevron ? 0 : 14
        return leading ? 8 : max(0, (fitting.width - size.width - chevronWidth) / 2)
    }

    var fitting: NSSize {
        let width = ceil((title as NSString).size(withAttributes: [.font: measuringFont]).width)
        if tagStyle != nil { return NSSize(width: width + 10, height: Kit.Height.tag) }
        // A segment has 12 points either side of its words, or, in a row too narrow for that, the well's 2.
        let padding: CGFloat = style == .segment ? 2 * (isCompact ? Self.segmentInset : Kit.Space.regular) : 22
        return NSSize(width: width + padding + (!showsChevron ? 0 : 14), height: max(Kit.Height.small, (textSize?.points ?? fontSize) + 12))
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { showRing(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { showRing(false) }
        return resigned
    }

    override func layout() {
        super.layout()
        if window?.firstResponder === self { showRing(true) }
    }

    /// Spec 10 §4 — "Focus | A 2-point blue ring 2 points outside the shape".
    private func showRing(_ shown: Bool) {
        Kit.showFocusRing(shown, on: self, radius: tagStyle != nil ? Kit.Corner.small : Kit.Corner.regular)
    }

    /// Whether the focus ring shows now: what the tests read, since an offscreen picture draws no layer.
    var showsFocusRing: Bool { layer?.sublayers?.contains { $0.name == "Kit.focusRing" } ?? false }

    /// Spec 11 §1, "Adding and choosing" — a button that opens a menu of its choices, never its own name among them:
    /// a press shows the menu under the button, with a chevron beside the title.
    var dropMenu: NSMenu? { didSet { needsDisplay = true } }
    /// Whether the chevron shows: not on a row's ⋯, which says it already.
    var chevron = true { didSet { needsDisplay = true } }
    /// Spec 10 §4, "Picker button" — "a plain button holding its chosen value, at the left, and a chevron", for one that
    /// opens a panel of choices rather than a menu (the content popover's item, which opens the media chooser).
    var drawsChevron = false { didSet { needsDisplay = true } }
    private var showsChevron: Bool { (dropMenu != nil || drawsChevron) && !title.isEmpty && chevron }

    /// A glyph drawn in place of the title, by its SF Symbols name (the Transport tab's buttons, Spec 10 §7). The title
    /// stays the button's name, which VoiceOver reads and its tooltip shows.
    var symbol: String? { didSet { if symbol != oldValue { refresh() } } }
    var symbolSize: CGFloat = 13 { didSet { needsDisplay = true } }

    private func drawSymbol(_ name: String, color: NSColor) -> Bool {
        let configuration = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: title)?.withSymbolConfiguration(configuration) else { return false }
        let size = image.size
        image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        return true
    }

    /// Spec 10 §4, "Tag" — a tag that opens something draws as its tag, one step lighter hovered and two pressed.
    static func drawnAsTag(_ tag: TagView.Style, _ state: State) -> (fill: NSColor, words: NSColor) {
        let look = TagView.look(tag)
        guard state == .hover || state == .pressed else { return (look.fill, look.words) }
        switch tag {
        case .quiet: return (state == .pressed ? Palette.strongPressed : Palette.strongHover, Palette.text)
        case .red, .dashedRed: return (state == .pressed ? Palette.liveTintPressed : Palette.liveTintHover, look.words)
        case .amber: return (state == .pressed ? Palette.browsingTintPressed : Palette.browsingTintHover, look.words)
        }
    }

    private func drawAsTag(_ tag: TagView.Style) {
        let drawn = Self.drawnAsTag(tag, state)
        let path = NSBezierPath(roundedRect: bounds, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
        drawn.fill.setFill()
        path.fill()
        let text = drawn.words
        let attributes: [NSAttributedString.Key: Any] = [.font: font_, .foregroundColor: text]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }

    /// What VoiceOver reads when that isn't the title: a dot's state in words, a glyph's meaning.
    private var spoken: String?

    override func setAccessibilityLabel(_ label: String?) {
        spoken = label
        super.setAccessibilityLabel(label)
    }

    private func refresh() {
        // A disabled control shows why; an enabled one keeps whatever tip its owner gave it. Spec 10 §4 as corrected
        // 2026-12-07 (Area 26), "Icon": a symbol's button has "its name its tooltip and VoiceOver's label, or while it is
        // disabled the reason".
        if !isEnabled {
            toolTip = reason ?? (symbol == nil ? nil : title)
        } else if symbol != nil {
            toolTip = title
        } else if toolTip == reason {
            toolTip = nil
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        super.setAccessibilityLabel(spoken ?? title)
        setAccessibilityEnabled(isEnabled)
        setAccessibilityHelp(isEnabled ? nil : reason)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    // MARK: Its menu (Spec 10 §15 as corrected 2026-12-07, Area 26)

    /// "A button with a menu opens it on a secondary click, on ⌃Return while it has the focus and on VoiceOver's menu
    /// action, without being pressed". Made when it opens, so it shows what stands then (Back and Ahead's step in force
    /// checked); without one, the button's own `menu` (the Clears and Macros tiles').
    var menuProvider: (() -> NSMenu?)?

    /// The menu a secondary click, ⌃Return or VoiceOver opens now.
    var secondaryMenu: NSMenu? { menuProvider?() ?? menu }

    /// How a menu is shown, at a point in the button's own coordinates; a test reads the menu in its place.
    static var showMenu: (NSMenu, NSView, NSPoint) -> Void = { menu, view, point in
        menu.popUp(positioning: nil, at: point, in: view)
    }

    /// Opens its menu, enabled or not (Back and Ahead's step "is the station's"), at `point` or under the button.
    /// Says whether it had one.
    @discardableResult
    func openMenu(at point: NSPoint? = nil) -> Bool {
        guard let menu = secondaryMenu, !menu.items.isEmpty else { return false }
        Self.showMenu(menu, self, point ?? NSPoint(x: 0, y: bounds.height + 2))
        return true
    }

    override func rightMouseDown(with event: NSEvent) {
        if !openMenu(at: convert(event.locationInWindow, from: nil)) { super.rightMouseDown(with: event) }
    }

    override func accessibilityPerformShowMenu() -> Bool { openMenu() }

    override func mouseDown(with event: NSEvent) {
        // A ⌃-click is a secondary click: it opens the menu and presses nothing.
        if event.modifierFlags.contains(.control), openMenu(at: convert(event.locationInWindow, from: nil)) { return }
        guard isEnabled else { return }
        isDown = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDown else { return }
        isDown = false
        needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }

    /// Presses it, as a click or VoiceOver would.
    func press() {
        guard isEnabled else { return }
        if let dropMenu {
            dropMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
            return
        }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return isEnabled
    }

    /// Spec 10 §15 — "⌥Return or ⌥Space presses or activates whatever has
    /// the focus". Space alone presses too, where no binding holds it (§9).
    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let optionReturn = isReturn && event.modifierFlags.contains(.option)
        // "⌃Return opens the focused item's menu, which holds what a right-click offers" (§15).
        let controlReturn = isReturn && event.modifierFlags.contains(.control) && !event.modifierFlags.contains(.option)
        if controlReturn, openMenu() { return }
        if event.charactersIgnoringModifiers == " " || optionReturn { press() } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let tagStyle { return drawAsTag(tagStyle) }
        let drawn = drawnNow
        let text = drawn.words
        let inset = drawn.edge == nil ? 0 : drawn.edgeWidth * Look.outlineScale / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: Kit.Corner.regular, yRadius: Kit.Corner.regular)
        if let fill = drawn.fill {
            fill.setFill()
            path.fill()
        }
        if let edge = drawn.edge {
            edge.setStroke()
            path.lineWidth = drawn.edgeWidth * Look.outlineScale
            if drawn.dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
            path.stroke()
        }
        if let symbol, drawSymbol(symbol, color: text) { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font_, .foregroundColor: text]
        let size = (title as NSString).size(withAttributes: attributes)
        let chevronWidth: CGFloat = !showsChevron ? 0 : 14
        let x = leading ? 8 : (bounds.width - size.width - chevronWidth) / 2
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        if showsChevron {
            // The chevron: a menu opens under it.
            let mid = title.isEmpty ? bounds.midX : min(bounds.width - 10, x + size.width + 9)
            let y = bounds.midY + 1
            let path = NSBezierPath()
            path.move(to: NSPoint(x: mid - 3.5, y: y - 2))
            path.line(to: NSPoint(x: mid, y: y + 1.5))
            path.line(to: NSPoint(x: mid + 3.5, y: y - 2))
            path.lineWidth = 1.5
            text.withAlphaComponent(0.8).setStroke()
            path.stroke()
        }
    }

    /// Whether the title starts at the left, as a row of a list does, rather than in the middle.
    var leading = false { didSet { needsDisplay = true } }

    /// Whether `words` would show whole as the button's title, its chevron beside them, 8 points from either edge: for a
    /// title cut short by whoever sets it (Spec 10 §7, the Transport tab's clear line).
    func fits(_ words: String) -> Bool {
        let chevronWidth: CGFloat = (dropMenu != nil || drawsChevron) && chevron ? 14 : 0
        return ceil((words as NSString).size(withAttributes: [.font: measuringFont]).width) + chevronWidth + 16 <= bounds.width
    }

    /// Whether the title fits the button as it is laid out; the clipping test reads it (Spec 10 §18).
    var titleFits: Bool {
        // A glyph stands in for the title: what is drawn is the glyph, which fits its button.
        if let symbol, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil { return symbolSize + 8 <= bounds.width }
        return (title as NSString).size(withAttributes: [.font: measuringFont]).width <= bounds.width - 2 * (style == .segment ? Self.segmentInset : 4)
    }

    /// The least room either side of a segment's words: the well's own 2 points (Spec 10 §4).
    static let segmentInset: CGFloat = Kit.Space.well
    /// A segment in a row too narrow for its usual room: measured with the least.
    var isCompact = false { didSet { if isCompact != oldValue { refresh() } } }
}

extension NSView {
    /// Whether a button in here is held down. Adam's try of 2026-11-30: presses on the strip's buttons sometimes did
    /// nothing, as each `channels` event drew the strip anew between a button's mouse-down and its mouse-up, and the
    /// mouse-up went to a new button that hadn't seen the press begin.
    @MainActor var holdsPress: Bool {
        if let button = self as? FlatButton, button.isHeld { return true }
        return subviews.contains { $0.holdsPress }
    }
}

/// A dot: filled, or hollow (Spec 10 §8: "filled green while presenting,
/// and otherwise a hollow red shape"), so its state isn't told by color alone.
@MainActor
final class DotView: NSView {
    var color = Palette.live { didSet { needsDisplay = true } }
    var isHollow = false { didSet { needsDisplay = true } }
    /// A square in place of a circle: the shape of something wrong (Spec 10 §15).
    var isSquare = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = isSquare ? NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2) : NSBezierPath(ovalIn: rect)
        if isHollow {
            color.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        } else {
            color.setFill()
            path.fill()
        }
    }
}
