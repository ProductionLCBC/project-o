// OAppUI — Spec 10 §4, the scrubber and seek head: one piece for the Transport tab (§7) and the Objects page's stage
// (Spec 11 §9).

import AppKit
import OApp
import OCore

/// Spec 10 §4 — "Scrubber and seek head | A 24-point row, the whole of which takes clicks, with the time played at its
/// left end and the time left at its right (§7). A 4-point track in the strong pressed fill, the played part in the
/// text color; a round 14-point head in the text color, 18 points while hovered or held, whose focus ring always shows
/// ... The arrow keys move it, and VoiceOver hears a slider." And Spec 10 §7 — "A click on the scrubber moves the head
/// there and sends `channel N seek`; a drag moves the head and shows the time under it, and sends one seek where it is
/// let go".
///
/// The view is 28 points high: the 24-point row, and room for the focus ring around the held head.
@MainActor
final class ScrubberView: NSView {
    /// The length and the position the head stands at when nothing holds it, in milliseconds.
    private(set) var durationMs = 0
    private(set) var positionMs = 0
    /// The position under the held head, while a press or a drag is under way.
    private(set) var heldMs: Int?
    /// Called with the position to seek to: once per click, once where a drag is let go, once per arrow step.
    var onSeek: ((Int) -> Void)?
    /// Called as the held head moves (nil when it is let go), so the time under it can show.
    var onHold: ((Int?) -> Void)?
    /// What VoiceOver reads as the value, for a position and a length; the Transport tab's "1:23 of 4:56" by default.
    var spokenValue: (Int, Int) -> String = { position, duration in
        Strings.text(.transportPosition, TimeText.clock(ms: position), TimeText.clock(ms: duration))
    }
    private var isHovered = false
    private var tracking: NSTrackingArea?

    /// The view's height: the 24-point row and room for the ring.
    static let height: CGFloat = 28
    /// The rest and the larger head (Spec 10 §4: "a round 14-point head ..., 18 points while hovered or held").
    static let headRest: CGFloat = 14
    static let headLarge: CGFloat = 18
    /// The track's ends sit this far inside the view, so the larger head and its ring are whole at either end.
    static let inset: CGFloat = headLarge / 2 + Kit.focusRingGap + Kit.focusRingWidth
    /// The Transport tab's step: "its arrow keys moving five seconds".
    static let stepMs = 5000
    /// This scrubber's step for the arrow keys and VoiceOver.
    var stepMs = ScrubberView.stepMs
    /// Whether the head can stand at the very end. Media's last frame is the end of what plays, so the Transport tab's
    /// stops a millisecond short of its length (§7); the Objects page's stage runs to the end of a transition (Spec 11 §9).
    var reachesEnd = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled { heldMs = nil }
            needsDisplay = true
            setAccessibilityEnabled(isEnabled)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(Strings.text(.transportScrubber))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// What the engine reports, counted on the app's clock. A held head stays where the operator holds it.
    func set(positionMs: Int, durationMs: Int) {
        guard positionMs != self.positionMs || durationMs != self.durationMs else { return }
        self.positionMs = positionMs
        self.durationMs = durationMs
        speak()
        needsDisplay = true
    }

    /// Where the head is drawn: held, or the position.
    var shownMs: Int { heldMs ?? positionMs }

    /// VoiceOver's value, kept current with the position, a seek included (Area 22: it went stale after one).
    private func speak() {
        setAccessibilityValue(spokenValue(shownMs, durationMs))
    }

    var track: NSRect {
        NSRect(x: Self.inset, y: bounds.midY - 2, width: max(1, bounds.width - 2 * Self.inset), height: 4)
    }

    /// The share of the track at `x`, held between its ends: the whole row takes clicks, the head's ends too.
    func fraction(atX x: CGFloat) -> Double { min(1, max(0, Double((x - track.minX) / track.width))) }

    private func ms(atFraction fraction: Double) -> Int {
        let share = min(1, max(0, fraction))
        guard reachesEnd else { return TransportPanel.position(atFraction: share, durationMs: durationMs) }
        return min(durationMs, max(0, Int((share * Double(durationMs)).rounded())))
    }

    // MARK: Pressing, dragging, letting go (the mouse's handlers and the tests drive these)

    func pressDown(atFraction fraction: Double) {
        guard isEnabled, durationMs > 0 else { return }
        heldMs = ms(atFraction: fraction)
        onHold?(heldMs)
        needsDisplay = true
    }

    func drag(toFraction fraction: Double) {
        guard heldMs != nil else { return }
        heldMs = ms(atFraction: fraction)
        onHold?(heldMs)
        needsDisplay = true
    }

    func letGo(atFraction fraction: Double) {
        guard heldMs != nil else { return }
        let target = ms(atFraction: fraction)
        heldMs = nil
        // The head stays where it was let go until the engine reports the position sought.
        positionMs = target
        speak()
        onHold?(nil)
        onSeek?(target)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressDown(atFraction: fraction(atX: convert(event.locationInWindow, from: nil).x))
    }

    override func mouseDragged(with event: NSEvent) {
        drag(toFraction: fraction(atX: convert(event.locationInWindow, from: nil).x))
    }

    override func mouseUp(with event: NSEvent) {
        letGo(atFraction: fraction(atX: convert(event.locationInWindow, from: nil).x))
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

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    /// Spec 10 §15 — with the focus, the arrow keys step; anything else goes on to the window.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: step(by: -stepMs)
        case 124: step(by: stepMs)
        default: super.keyDown(with: event)
        }
    }

    private func step(by deltaMs: Int) {
        guard isEnabled, durationMs > 0, heldMs == nil else { return }
        let target = reachesEnd ? min(durationMs, max(0, positionMs + deltaMs)) : TransportPanel.jump(from: positionMs, by: deltaMs, durationMs: durationMs)
        positionMs = target
        speak()
        onSeek?(target)
        needsDisplay = true
    }

    override func accessibilityPerformIncrement() -> Bool {
        step(by: stepMs)
        return isEnabled && durationMs > 0
    }

    override func accessibilityPerformDecrement() -> Bool {
        step(by: -stepMs)
        return isEnabled && durationMs > 0
    }

    /// The head's diameter now: larger while held or hovered.
    var headDiameter: CGFloat { heldMs != nil || isHovered ? Self.headLarge : Self.headRest }

    /// Where the head's center stands now, in the view.
    var headCenter: NSPoint {
        let bar = track
        let share = durationMs > 0 ? CGFloat(TransportPanel.fraction(positionMs: shownMs, durationMs: durationMs)) : 0
        return NSPoint(x: bar.minX + share * bar.width, y: bounds.midY)
    }

    /// Spec 10 §7 as corrected 2026-12-08 (Area 27) — "With Clear in force the scrubber draws the clear's ramp from its
    /// start to the end (§4)": the position the clear starts at, or nil for none.
    var rampStartMs: Int? { didSet { if rampStartMs != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        let bar = track
        // The ramp: Spec 10 §4's wedge in the dim color at 35%, 8 points tall here, under the track and the head.
        if durationMs > 0, let ramp = rampStartMs {
            let from = bar.minX + CGFloat(TransportPanel.fraction(positionMs: ramp, durationMs: durationMs)) * bar.width
            if bar.maxX > from {
                let wedge = NSBezierPath()
                wedge.move(to: NSPoint(x: from, y: bar.minY))
                wedge.line(to: NSPoint(x: bar.maxX, y: bar.minY))
                wedge.line(to: NSPoint(x: bar.maxX, y: bar.minY - 8))
                wedge.close()
                Palette.ramp.setFill()
                wedge.fill()
            }
        }
        Palette.strongPressed.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        guard durationMs > 0 else { return }
        let center = headCenter
        // The part played, in the text color: blue keeps its meaning (Spec 10 §4).
        let played = NSRect(x: bar.minX, y: bar.minY, width: max(0, center.x - bar.minX), height: bar.height)
        (isEnabled ? Palette.text : Palette.faintText).setFill()
        NSBezierPath(roundedRect: played, xRadius: 2, yRadius: 2).fill()
        let diameter = headDiameter
        let head = NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        (isEnabled ? Palette.text : Palette.faintText).setFill()
        NSBezierPath(ovalIn: head).fill()
        if window?.firstResponder === self {
            // "whose focus ring always shows", held or not.
            Palette.selection.setStroke()
            Kit.focusRingPath(around: head, radius: diameter / 2).stroke()
        }
    }
}
