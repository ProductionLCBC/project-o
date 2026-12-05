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
final class PickerPopUp: NSPopUpButton {
    init() {
        super.init(frame: .zero, pullsDown: false)
        isBordered = false
        focusRingType = .none
        font = AppFonts.font(.secondary, .medium)
    }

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

    /// The width its chosen value and chevron need.
    var fitting: NSSize {
        let words = ((titleOfSelectedItem ?? "") as NSString).size(withAttributes: [.font: AppFonts.font(.secondary, .medium)]).width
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
        let attributes: [NSAttributedString.Key: Any] = [.font: AppFonts.font(.secondary, .medium), .foregroundColor: drawn.words]
        let title = (titleOfSelectedItem ?? "") as NSString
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
