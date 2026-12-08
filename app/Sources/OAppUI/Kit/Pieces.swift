// OAppUI — Spec 10 §4, the kit's pieces for both modes: a panel, a segmented control, a pill (from edit mode's kit, Area 22).

import AppKit
import OApp

/// Spec 10 §4 — "Panel | The panel fill, a hairline edge, 6-point corners. Its header is 36 points high: the title at
/// body size, semibold, then its controls at small size on the right, a hairline under it." Every region of both modes
/// (Spec 11 §2: "panels on a darker ground").
@MainActor
class PanelView: Surface {
    static let headerHeight = CGFloat(EditFrame.panelHeader)

    let title = Kit.label("", .body, weight: .semibold)
    /// Whether the panel has a header at all; a panel without one is all body.
    var hasHeader = true { didSet { needsLayout = true; needsDisplay = true } }

    init(title text: String = "") {
        super.init(frame: .zero)
        fill = Palette.panel
        radius = Kit.Corner.regular
        outline = Palette.hairline
        wantsLayer = true
        layer?.cornerRadius = Kit.Corner.regular
        layer?.masksToBounds = true
        title.stringValue = text
        title.isHidden = text.isEmpty
        addSubview(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Where the body sits, under the header.
    var body: NSRect {
        let top = hasHeader ? Self.headerHeight : 0
        return NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: Kit.Space.regular, y: (Self.headerHeight - 17) / 2, width: min(Kit.width(of: title), max(0, bounds.width - 24)), height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hasHeader else { return }
        Palette.hairline.setFill()
        NSRect(x: 0, y: Self.headerHeight - 1, width: bounds.width, height: 1).fill()
    }
}

/// Spec 10 §4 — "Segmented control | A well with 2 points inside; each segment 4-point corners; the chosen one the
/// strong fill with text words, the rest dim words. The tab bar, Show and Edit, and the three-way control are segmented
/// controls." Each segment is a button of its own, so each takes the keyboard focus and says whether it is chosen
/// (Spec 10 §15).
@MainActor
final class SegmentedView: Surface {
    private(set) var segments: [FlatButton] = []
    /// The chosen segment, or nil for none.
    var selected: Int? { didSet { mark() } }
    var onSelect: ((Int) -> Void)?
    /// Segments of equal width across the whole control, or each as wide as its title.
    var fills = false { didSet { needsLayout = true } }
    private let segmentHeight: CGFloat

    init(_ titles: [String], small: Bool = false) {
        segmentHeight = (small ? Kit.Height.small : Kit.Height.regular) - 2 * Kit.Space.well
        super.init(frame: .zero)
        fill = Palette.well
        radius = Kit.Corner.regular
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        set(titles)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func set(_ titles: [String]) {
        guard titles != segments.map(\.title) else { return }
        segments.forEach { $0.removeFromSuperview() }
        segments = titles.enumerated().map { index, title in
            let button = FlatButton(title, style: .segment)
            button.textSize = .body
            button.onPress = { [weak self] in self?.onSelect?(index) }
            addSubview(button)
            return button
        }
        mark()
        needsLayout = true
    }

    private func mark() {
        for (index, button) in segments.enumerated() {
            button.isOn = index == selected
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityValue(index == selected ? 1 : 0)
        }
    }

    /// Disables a segment, with why.
    func disable(_ index: Int, reason: String?) {
        guard segments.indices.contains(index) else { return }
        segments[index].isEnabled = reason == nil
        segments[index].reason = reason
    }

    var fitting: NSSize {
        NSSize(width: segments.reduce(4) { $0 + $1.fitting.width + 2 } - 2 + 0, height: segmentHeight + 4)
    }

    override func layout() {
        super.layout()
        guard !segments.isEmpty else { return }
        var x: CGFloat = 2
        let available = bounds.width - 2 * Kit.Space.well - CGFloat(segments.count - 1) * Kit.Space.well
        // Filling segments each take their own width and an equal share of the room left over. A row too narrow for
        // its titles takes the scale's smaller sizes, down to its smallest (Spec 10 §4: "Nothing that must be read is
        // under 11 points"), rather than clip one.
        var spare: CGFloat = 0
        if fills {
            // First the usual room at body size, then the least room, then the smaller sizes.
            let steps: [(AppFonts.Size, Bool)] = [(.body, false), (.body, true), (.secondary, true), (.small, true)]
            for (size, compact) in steps {
                for button in segments {
                    button.textSize = size
                    button.isCompact = compact
                }
                if segments.reduce(0, { $0 + $1.fitting.width }) <= available { break }
            }
            spare = max(0, (available - segments.reduce(0) { $0 + $1.fitting.width }) / CGFloat(segments.count))
        }
        for button in segments {
            let width = button.fitting.width + spare
            button.frame = NSRect(x: x, y: Kit.Space.well, width: width, height: bounds.height - 2 * Kit.Space.well)
            x += width + Kit.Space.well
        }
    }
}

/// Spec 10 §4 — "Picker button | A plain button holding its chosen value, at the left, and a chevron; it opens a menu
/// of its choices". The system's pop-up button, its menu and its API, drawn in the kit's look (Area 22: the pool's
/// menus, the media defaults' and an output's stack were the system's).
@MainActor
class PickerPopUp: NSPopUpButton {
    /// The words' size: secondary, as the pool's and the inspectors' pickers have it; the command log's Sources is at
    /// body size on a row of regular controls (Spec 10 §9, Area 28).
    var textSize = AppFonts.Size.secondary {
        didSet {
            font = AppFonts.font(textSize, .medium)
            needsDisplay = true
        }
    }
    /// Words drawn in place of the chosen item's title: what a fallback stands for, as Spec 11 §4's Clear with pop-up
    /// shows the item's transition while "Item's Default" is chosen (Area 27).
    var shownTitle: String? { didSet { needsDisplay = true } }
    /// The words dim, as a fallback's are (Spec 11 §4: "its words are dim while they are the item's").
    var dimsTitle = false { didSet { needsDisplay = true } }

    /// A pull-down shows its first item, the title its owner keeps, and opens a menu whose items it never chooses
    /// among (the command log's Sources, whose items are checkable).
    init(pullsDown: Bool = false) {
        super.init(frame: .zero, pullsDown: pullsDown)
        isBordered = false
        focusRingType = .none
        font = AppFonts.font(.secondary, .medium)
        if pullsDown { (cell as? NSPopUpButtonCell)?.altersStateOfSelectedItem = false }
    }

    /// Its own title: the chosen item's, or a pull-down's first; what its width is measured by.
    private var ownTitle: String { pullsDown ? (itemArray.first?.title ?? "") : (titleOfSelectedItem ?? "") }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { Kit.showFocusRing(true, on: self, radius: Kit.Corner.regular) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { Kit.showFocusRing(false, on: self, radius: Kit.Corner.regular) }
        return resigned
    }

    /// Auto layout and `fittingSize` read what it draws: Spec 10 §4's picker button.
    override var intrinsicContentSize: NSSize { fitting }

    /// The width its chosen value and chevron need.
    var fitting: NSSize {
        let words = (ownTitle as NSString).size(withAttributes: [.font: AppFonts.font(textSize, .medium)]).width
        return NSSize(width: ceil(words) + 10 + 22, height: Kit.Height.small)
    }

    override func draw(_ dirtyRect: NSRect) {
        let drawn = FlatButton.drawn(.plain, isEnabled ? .rest : .disabled)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Kit.Corner.regular, yRadius: Kit.Corner.regular)
        drawn.fill?.setFill()
        path.fill()
        if let edge = drawn.edge {
            edge.setStroke()
            path.lineWidth = drawn.edgeWidth
            path.stroke()
        }
        let words = isEnabled && dimsTitle ? Palette.dimText : drawn.words
        let attributes: [NSAttributedString.Key: Any] = [.font: AppFonts.font(textSize, .medium), .foregroundColor: words]
        let title = (shownTitle ?? ownTitle) as NSString
        let size = title.size(withAttributes: attributes)
        let room = NSRect(x: 10, y: (bounds.height - size.height) / 2, width: max(0, bounds.width - 32), height: size.height)
        title.draw(with: room, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        // The chevron: a menu opens from it.
        let mid = bounds.width - 12
        let y = bounds.midY + 1
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: mid - 3.5, y: y - 2))
        chevron.line(to: NSPoint(x: mid, y: y + 1.5))
        chevron.line(to: NSPoint(x: mid + 3.5, y: y - 2))
        chevron.lineWidth = 1.5
        Palette.dimText.setStroke()
        chevron.stroke()
    }
}

/// Spec 10 §4 — "Pill | Pill height, a capsule, raised, small size, dim words (text words once set; red words on the red
/// tint while live)": a short word, with a dot before it where it reports a state, as edit mode's top bar and the
/// Program monitor carry (Spec 11 §2). It is a button where it opens something.
@MainActor
final class PillButton: NSControl {
    enum Style {
        /// A quiet gray pill: "Saved", "Engine", "Preview only".
        case quiet
        /// The live red: "On air · Out 1, 2".
        case live
        /// Amber, for something waiting or a warning.
        case amber
        /// Red, for something wrong.
        case red
        /// Dashed and faint: something that can be added.
        case add
        /// Raised, with the text's full color: a value that is set.
        case set
    }

    /// The dot's look: none, filled, or hollow (and square where something is wrong), so its state isn't told by color alone.
    enum Dot {
        case none
        case filled(NSColor)
        case hollow(NSColor, square: Bool)
    }

    static let height = Kit.Height.pill

    var title = "" { didSet { refresh() } }
    var style = Style.quiet { didSet { needsDisplay = true } }
    var dot = Dot.none { didSet { needsDisplay = true } }
    var onPress: (() -> Void)? { didSet { refresh() } }
    private var isDown = false
    private var spoken: String?

    init(_ title: String = "", style: Style = .quiet, onPress: (() -> Void)? = nil) {
        super.init(frame: .zero)
        self.title = title
        self.style = style
        self.onPress = onPress
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { onPress != nil && isEnabled }

    private var font_: NSFont { AppFonts.font(.small, .medium) }

    private var hasDot: Bool {
        if case .none = dot { return false }
        return true
    }

    var fitting: NSSize {
        let width = ceil((title as NSString).size(withAttributes: [.font: font_]).width)
        return NSSize(width: width + 16 + (hasDot ? 12 : 0), height: Self.height)
    }

    override func setAccessibilityLabel(_ label: String?) {
        spoken = label
        super.setAccessibilityLabel(label)
    }

    private func refresh() {
        setAccessibilityElement(true)
        setAccessibilityRole(onPress == nil ? .staticText : .button)
        super.setAccessibilityLabel(spoken ?? title)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard onPress != nil, isEnabled else { return super.mouseDown(with: event) }
        isDown = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDown else { return }
        isDown = false
        needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }

    func press() {
        guard isEnabled else { return }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return onPress != nil
    }

    override func keyDown(with event: NSEvent) {
        let optionReturn = (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.contains(.option)
        if event.charactersIgnoringModifiers == " " || optionReturn { press() } else { super.keyDown(with: event) }
    }

    /// Spec 10 §4's pill in each style: its fill (nil for none), words, and whether its edge is dashed; pressed, one step lighter.
    static func drawn(_ style: Style, pressed: Bool = false) -> (fill: NSColor?, words: NSColor, dashed: Bool) {
        switch style {
        case .quiet: return (pressed ? Palette.raisedHover : Palette.raised, Palette.dimText, false)
        case .set: return (pressed ? Palette.raisedHover : Palette.raised, Palette.text, false)
        case .live, .red: return (pressed ? Palette.liveTintHover : Palette.liveTint, Palette.liveText, false)
        case .amber: return (pressed ? Palette.browsingTintHover : Palette.browsingTint, Palette.browsingText, false)
        case .add: return (nil, Palette.dimText, true)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { Kit.showFocusRing(true, on: self, radius: bounds.height / 2) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { Kit.showFocusRing(false, on: self, radius: bounds.height / 2) }
        return resigned
    }

    override func draw(_ dirtyRect: NSRect) {
        let drawn = Self.drawn(style, pressed: isDown)
        let text = drawn.words
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        if let fill = drawn.fill {
            fill.setFill()
            path.fill()
        }
        if drawn.dashed {
            Palette.hairlineStrong.setStroke()
            path.lineWidth = 1
            path.setLineDash([3, 2], count: 2, phase: 0)
            path.stroke()
        }
        var x: CGFloat = 8
        let mark = NSRect(x: x, y: (bounds.height - 7) / 2, width: 7, height: 7)
        switch dot {
        case .none: break
        case .filled(let color):
            color.setFill()
            NSBezierPath(ovalIn: mark).fill()
            x += 12
        case .hollow(let color, let square):
            color.setStroke()
            let shape = square ? NSBezierPath(roundedRect: mark.insetBy(dx: 0.5, dy: 0.5), xRadius: 1.5, yRadius: 1.5) : NSBezierPath(ovalIn: mark.insetBy(dx: 0.5, dy: 0.5))
            shape.lineWidth = 1.5
            shape.stroke()
            x += 12
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font_, .foregroundColor: text]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }

    /// Whether the title fits the pill as it is laid out; the clipping test reads it (Spec 10 §18).
    var titleFits: Bool { bounds.width >= fitting.width - 0.5 }
}

// MARK: - Checkbox, radio button, switch

/// Spec 10 §4 — "Checkbox | 14 points square, 4-point corners, the well with a strong hairline edge; checked, blue with a
/// white check"; "Radio button | 14 points round, the well with a strong hairline edge; chosen, blue with a 6-point white
/// dot; its words dim until chosen, as a segment's"; "Switch | A 30 by 18 capsule in the strong fill with a 14-point dim
/// knob at its left; on, blue with a white knob at its right" (the last two added on Adam's approval of Area 22). The
/// system's button keeps its state, its keys and what VoiceOver hears; only the drawing is the kit's.
@MainActor
class KitToggle: NSButton {
    enum Kind: Sendable {
        case checkbox, radio, toggleSwitch
    }

    /// How a toggle draws: its mark's fill and edge, the check, dot or knob, and its words.
    struct Drawn: Equatable {
        var fill: NSColor
        var edge: NSColor?
        var mark: NSColor?
        var words: NSColor
    }

    /// The checkbox's and the radio button's mark; the switch's capsule and its knob.
    static let box: CGFloat = 14
    static let switchSize = NSSize(width: 30, height: 18)
    static let knob: CGFloat = 14

    let kind: Kind
    /// Called with the new state when a click, the keys or `toggle()` change it.
    var onToggle: ((Bool) -> Void)?

    init(_ title: String, kind: Kind = .checkbox) {
        self.kind = kind
        super.init(frame: .zero)
        let cell = KitToggleCell(textCell: title)
        cell.kind = kind
        self.cell = cell
        setButtonType(kind == .radio ? .radio : .switch)
        self.title = title
        font = AppFonts.font(.body)
        focusRingType = .none
        target = self
        action = #selector(toggled)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Spec 10 §4's look for a kind in a state: the one function the cell draws from and the tests read.
    static func drawn(_ kind: Kind, isOn: Bool, isEnabled: Bool = true) -> Drawn {
        let words = !isEnabled ? Palette.faintText : (kind == .radio && !isOn ? Palette.dimText : Palette.text)
        if isOn {
            return Drawn(fill: isEnabled ? Palette.selection : Palette.strong, edge: nil, mark: isEnabled ? Palette.onSelection : Palette.faintText, words: words)
        }
        switch kind {
        case .checkbox, .radio:
            return Drawn(fill: Palette.well, edge: isEnabled ? Palette.hairlineStrong : Palette.hairline, mark: nil, words: words)
        case .toggleSwitch:
            return Drawn(fill: Palette.strong, edge: nil, mark: isEnabled ? Palette.dimText : Palette.faintText, words: words)
        }
    }

    /// The mark's frame in the button's bounds: at its left, in the middle of its height.
    var markFrame: NSRect { (cell as? KitToggleCell)?.markRect(in: bounds) ?? .zero }

    /// What it draws, the hit area's height included: the newer AppKit of the hosted runner sized a switch-type button
    /// from its own checkbox (16 points high), not from the cell (Area 22's CI run on 45981fc).
    override var intrinsicContentSize: NSSize { (cell as? KitToggleCell)?.cellSize ?? super.intrinsicContentSize }

    @objc private func toggled() { onToggle?(state == .on) }

    /// Changes the state as a click would, and says so: a checkbox or a switch turns over, a radio button is chosen.
    func toggle() {
        state = kind == .radio || state != .on ? .on : .off
        toggled()
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { Kit.showFocusRing(true, on: self, around: markFrame, radius: (cell as? KitToggleCell)?.markRadius ?? Kit.Corner.small) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { Kit.showFocusRing(false, on: self, radius: Kit.Corner.small) }
        return resigned
    }
}

/// The cell that draws a `KitToggle` (Spec 10 §4, "Checkbox").
final class KitToggleCell: NSButtonCell {
    var kind = KitToggle.Kind.checkbox

    private var markSize: NSSize {
        kind == .toggleSwitch ? KitToggle.switchSize : NSSize(width: KitToggle.box, height: KitToggle.box)
    }

    /// The mark's corner: 4 points for the checkbox; round for the radio button and the switch.
    var markRadius: CGFloat { kind == .checkbox ? Kit.Corner.small : markSize.height / 2 }

    func markRect(in frame: NSRect) -> NSRect {
        let size = markSize
        return NSRect(x: frame.minX, y: floor(frame.midY - size.height / 2), width: size.width, height: size.height)
    }

    private var wordsFont: NSFont { font ?? AppFonts.font(.body) }

    override var cellSize: NSSize { size }

    override func cellSize(forBounds rect: NSRect) -> NSSize { size }

    /// The mark, the gap and the words; at least the hit area high (Spec 10 §4: "Whatever can be clicked takes clicks
    /// over at least 20 points").
    private var size: NSSize {
        let words = title.isEmpty ? 0 : Kit.Space.small + ceil((title as NSString).size(withAttributes: [.font: wordsFont]).width)
        return NSSize(width: markSize.width + words, height: max(Kit.hitArea, markSize.height))
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let drawn = KitToggle.drawn(kind, isOn: state == .on, isEnabled: isEnabled)
        let mark = markRect(in: cellFrame)
        let flipped = controlView.isFlipped
        // A point in the mark, from its top left, whichever way the view runs.
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: mark.minX + x, y: flipped ? mark.minY + y : mark.maxY - y)
        }
        let shape = NSBezierPath(roundedRect: mark.insetBy(dx: 0.5, dy: 0.5), xRadius: markRadius - 0.5, yRadius: markRadius - 0.5)
        drawn.fill.setFill()
        shape.fill()
        if let edge = drawn.edge {
            edge.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
        if let color = drawn.mark {
            switch kind {
            case .checkbox:
                let check = NSBezierPath()
                check.move(to: point(3.5, 7.2))
                check.line(to: point(6, 9.7))
                check.line(to: point(10.5, 4.6))
                check.lineWidth = 1.8
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                color.setStroke()
                check.stroke()
            case .radio:
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: mark.midX - 3, y: mark.midY - 3, width: 6, height: 6)).fill()
            case .toggleSwitch:
                let inset = (mark.height - KitToggle.knob) / 2
                let x = state == .on ? mark.maxX - inset - KitToggle.knob : mark.minX + inset
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: mark.minY + inset, width: KitToggle.knob, height: KitToggle.knob)).fill()
            }
        }
        guard !title.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: wordsFont, .foregroundColor: drawn.words]
        let words = (title as NSString).size(withAttributes: attributes)
        let x = mark.maxX + Kit.Space.small
        (title as NSString).draw(with: NSRect(x: x, y: floor(cellFrame.midY - words.height / 2), width: max(0, cellFrame.maxX - x), height: words.height),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}

// MARK: - Slider

/// Spec 10 §4 — "Slider | The scrubber's track and head, with its typed number field beside it (Spec 11 §8)". The
/// system's slider (its value, its keys, VoiceOver's slider) drawn as the scrubber: "A 4-point track in the strong
/// pressed fill, the played part in the text color; a round 14-point head in the text color, 18 points while hovered or
/// held, whose focus ring always shows".
@MainActor
class KitSlider: NSSlider {
    override class var cellClass: AnyClass? {
        get { KitSliderCell.self }
        set {}
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }
}

/// The cell that draws a `KitSlider`.
final class KitSliderCell: NSSliderCell {
    /// While the head is held.
    private(set) var isHeld = false

    /// The head's diameter now (Spec 10 §4: 14, 18 while held).
    var headDiameter: CGFloat { isHeld ? ScrubberView.headLarge : ScrubberView.headRest }

    override func startTracking(at startPoint: NSPoint, in controlView: NSView) -> Bool {
        isHeld = true
        return super.startTracking(at: startPoint, in: controlView)
    }

    override func stopTracking(last lastPoint: NSPoint, current stopPoint: NSPoint, in controlView: NSView, mouseIsUp flag: Bool) {
        isHeld = false
        super.stopTracking(last: lastPoint, current: stopPoint, in: controlView, mouseIsUp: flag)
        controlView.needsDisplay = true
    }

    /// The track: 4 points high, along the middle of the bar AppKit lays out.
    func track(in rect: NSRect) -> NSRect {
        NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        guard !isVertical else { return super.drawBar(inside: rect, flipped: flipped) }
        let bar = track(in: rect)
        Palette.strongPressed.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        let head = knobRect(flipped: flipped)
        let played = NSRect(x: bar.minX, y: bar.minY, width: max(0, head.midX - bar.minX), height: bar.height)
        (isEnabled ? Palette.text : Palette.faintText).setFill()
        NSBezierPath(roundedRect: played, xRadius: 2, yRadius: 2).fill()
    }

    override func drawKnob(_ knobRect: NSRect) {
        guard !isVertical else { return super.drawKnob(knobRect) }
        let diameter = headDiameter
        let head = NSRect(x: knobRect.midX - diameter / 2, y: knobRect.midY - diameter / 2, width: diameter, height: diameter)
        (isEnabled ? Palette.text : Palette.faintText).setFill()
        NSBezierPath(ovalIn: head).fill()
        if let view = controlView, view.window?.firstResponder === view {
            Palette.selection.setStroke()
            Kit.focusRingPath(around: head, radius: diameter / 2).stroke()
        }
    }
}
