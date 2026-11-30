// OAppUI — Spec 10 §7, the Transport tab, as rewritten 2026-11-30: the scrubber with its seek head, the button row,
// the end behavior; made once and updated in place.

import AppKit
import OApp
import OCore

/// Spec 10 §7 as corrected 2026-11-30 — "the scrubber, a bar with the seek head on it ... A click on the scrubber
/// moves the head there and sends `channel N seek`; a drag moves the head and shows the time under it, and sends one
/// seek where it is let go ... To VoiceOver the scrubber is a slider, its arrow keys moving five seconds."
@MainActor
final class ScrubberView: NSView {
    /// The media's length and the position the head stands at when nothing holds it.
    private(set) var durationMs = 0
    private(set) var positionMs = 0
    /// The position under the held head, while a press or a drag is under way.
    private(set) var heldMs: Int?
    /// Called with the position to seek to: once per click, once where a drag is let go, once per arrow step.
    var onSeek: ((Int) -> Void)?
    /// Called as the held head moves (nil when it is let go), so the time under it can show.
    var onHold: ((Int?) -> Void)?
    private var isHovered = false
    private var tracking: NSTrackingArea?

    /// The bar's ends sit this far inside the view, so the head is whole at either end.
    static let inset: CGFloat = 8
    /// "its arrow keys moving five seconds".
    static let stepMs = 5000

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }

    var isEnabled = true {
        didSet {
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
        setAccessibilityValue(Strings.text(.transportPosition, TimeText.clock(ms: shownMs), TimeText.clock(ms: durationMs)))
        needsDisplay = true
    }

    /// Where the head is drawn: held, or the position.
    var shownMs: Int { heldMs ?? positionMs }

    private var track: NSRect {
        NSRect(x: Self.inset, y: bounds.midY - 2, width: max(1, bounds.width - 2 * Self.inset), height: 4)
    }

    private func fraction(atX x: CGFloat) -> Double { Double((x - track.minX) / track.width) }

    private func ms(atFraction fraction: Double) -> Int { TransportPanel.position(atFraction: fraction, durationMs: durationMs) }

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

    /// Spec 10 §15 — with the focus, the arrow keys step five seconds; anything else goes on to the window.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: step(by: -Self.stepMs)
        case 124: step(by: Self.stepMs)
        default: super.keyDown(with: event)
        }
    }

    private func step(by deltaMs: Int) {
        guard isEnabled, durationMs > 0, heldMs == nil else { return }
        let target = TransportPanel.jump(from: positionMs, by: deltaMs, durationMs: durationMs)
        positionMs = target
        onSeek?(target)
        needsDisplay = true
    }

    override func accessibilityPerformIncrement() -> Bool {
        step(by: Self.stepMs)
        return isEnabled && durationMs > 0
    }

    override func accessibilityPerformDecrement() -> Bool {
        step(by: -Self.stepMs)
        return isEnabled && durationMs > 0
    }

    override func draw(_ dirtyRect: NSRect) {
        let bar = track
        let path = NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2)
        Palette.raisedHigh.setFill()
        path.fill()
        guard durationMs > 0 else { return }
        let share = CGFloat(TransportPanel.fraction(positionMs: shownMs, durationMs: durationMs))
        let headX = bar.minX + share * bar.width
        // The part played, in the selection's blue; faint while disabled.
        let played = NSRect(x: bar.minX, y: bar.minY, width: max(0, headX - bar.minX), height: bar.height)
        (isEnabled ? Palette.selection : Palette.faintText).setFill()
        NSBezierPath(roundedRect: played, xRadius: 2, yRadius: 2).fill()
        guard isEnabled else { return }
        // The seek head: larger while it is held or the pointer is over the bar.
        let radius: CGFloat = heldMs != nil ? 7.5 : (isHovered ? 6.5 : 5.5)
        let head = NSRect(x: headX - radius, y: bounds.midY - radius, width: radius * 2, height: radius * 2)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: head).fill()
        if window?.firstResponder === self {
            Palette.selection.setStroke()
            let ring = NSBezierPath(ovalIn: head.insetBy(dx: -2, dy: -2))
            ring.lineWidth = 2 * Look.outlineScale
            ring.stroke()
        }
    }
}

/// Spec 10 §7 as corrected 2026-11-30 — the Transport tab. "One channel with timed media shows, top to bottom: its
/// number, label and what is on it; the scrubber ..., the time played at its left and the time left at its right; the
/// buttons in one row, Start, Back 10, Play or Pause, larger, in the middle, Ahead 10 and Stop; then its end behavior
/// as Loop, Hold and Clear ... Several channels show Start, Play, Pause and Stop for all of them, as one group.
/// Anything else shows "No transport". The tab's controls are made once and updated in place".
@MainActor
final class TransportView: Surface {
    private let model: ShowModel
    let header = Kit.content(Kit.label(size: 12, weight: .semibold))
    let scrubber = ScrubberView()
    let elapsed = Kit.label(size: 11, color: Palette.dimText, mono: true)
    let remaining = Kit.label(size: 11, color: Palette.dimText, mono: true)
    let start = FlatButton(Strings.text(.transportStart))
    let back = FlatButton(Strings.text(.transportBack))
    let playPause = FlatButton(Strings.text(.transportPlay), style: .primary)
    let ahead = FlatButton(Strings.text(.transportAhead))
    let stop = FlatButton(Strings.text(.transportStop))
    let atEnd = Kit.label(Strings.text(.transportAtEnd), size: 11, color: Palette.faintText)
    let loop = FlatButton(Strings.text(.transportLoop), style: .bare)
    let hold = FlatButton(Strings.text(.transportHold), style: .bare)
    let clear = FlatButton(Strings.text(.transportClear), style: .bare)
    /// Several channels: Play and Pause apart.
    let play = FlatButton(Strings.text(.transportPlay))
    let pause = FlatButton(Strings.text(.transportPause))
    let none = Kit.label(Strings.text(.transportNone), size: 12, color: Palette.faintText)

    /// What the tab shows now.
    private(set) var panel = TransportPanel.none

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        none.alignment = .center
        remaining.alignment = .right
        for (button, symbol) in [(start, "backward.end.fill"), (back, "gobackward.10"), (playPause, "play.fill"), (ahead, "goforward.10"),
                                 (stop, "stop.fill"), (play, "play.fill"), (pause, "pause.fill")] {
            button.symbol = symbol
        }
        playPause.symbolSize = 16
        for button in [loop, hold, clear] { button.fontSize = 11 }
        start.onPress = { [weak self] in self?.send { panel in
            switch panel {
            case .one(let channel, _, _, _, _): return Actions.seek(channel: channel, to: 0)
            case .several(let channels): return Actions.seek(to: 0, channels: channels)
            case .none: return nil
            }
        } }
        back.onPress = { [weak self] in self?.jump(by: -10_000) }
        ahead.onPress = { [weak self] in self?.jump(by: 10_000) }
        playPause.onPress = { [weak self] in self?.send { panel in
            guard case .one(let channel, _, _, let playing, _) = panel else { return nil }
            return Actions.transport(playing ? .pause : .play, channels: [channel])
        } }
        stop.onPress = { [weak self] in self?.send { Actions.transport(.stop, channels: $0.channels) } }
        play.onPress = { [weak self] in self?.send { Actions.transport(.play, channels: $0.channels) } }
        pause.onPress = { [weak self] in self?.send { Actions.transport(.pause, channels: $0.channels) } }
        for (button, behavior) in [(loop, EndBehavior.loop), (hold, .hold), (clear, .clear)] {
            button.onPress = { [weak self] in self?.send { panel in
                guard case .one(let channel, _, _, _, _) = panel else { return nil }
                return Actions.end(behavior, channel: channel)
            } }
        }
        scrubber.onSeek = { [weak self] ms in self?.send { panel in
            guard case .one(let channel, _, _, _, _) = panel else { return nil }
            return Actions.seek(channel: channel, to: ms)
        } }
        scrubber.onHold = { [weak self] _ in self?.showTimes() }
        for view in [header, scrubber, elapsed, remaining, start, back, playPause, ahead, stop, atEnd, loop, hold, clear, play, pause, none] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The buttons shown now, in the row's order, for the tab's `controls`.
    var shownControls: [FlatButton] {
        switch panel {
        case .none: return []
        case .one: return [start, back, playPause, ahead, stop, loop, hold, clear]
        case .several: return [start, play, pause, stop]
        }
    }

    /// The labels shown now, for the tab's `labels`.
    var shownLabels: [NSTextField] {
        switch panel {
        case .none: return [none]
        case .one: return [header, elapsed, remaining, atEnd]
        case .several: return [header]
        }
    }

    private func send(_ sending: (TransportPanel) -> Sending?) {
        if let made = sending(panel) { model.send(made) }
    }

    private func jump(by deltaMs: Int) {
        send { panel in
            guard case .one(let channel, let position, let duration, _, _) = panel else { return nil }
            return Actions.seek(channel: channel, to: TransportPanel.jump(from: position, by: deltaMs, durationMs: duration))
        }
    }

    /// Takes what the model says now, into the controls that are there.
    func update() {
        let next = model.transport
        let kindChanged: Bool
        switch (panel, next) {
        case (.none, .none), (.one, .one), (.several, .several): kindChanged = false
        default: kindChanged = true
        }
        panel = next
        let away = model.store.cannotSend
        for button in [start, back, playPause, ahead, stop, loop, hold, clear, play, pause] {
            button.isEnabled = away == nil
            button.reason = ShowWording.unavailable(away)
        }
        scrubber.isEnabled = away == nil
        none.isHidden = true
        for view in [header, scrubber, elapsed, remaining, start, back, playPause, ahead, stop, atEnd, loop, hold, clear, play, pause] as [NSView] {
            view.isHidden = true
        }
        switch next {
        case .none:
            none.isHidden = false
        case .one(let channel, let position, let duration, let playing, let end):
            for view in [header, scrubber, elapsed, remaining, start, back, playPause, ahead, stop, atEnd, loop, hold, clear] as [NSView] {
                view.isHidden = false
            }
            header.stringValue = headerText(channel: channel)
            scrubber.set(positionMs: position, durationMs: duration)
            playPause.title = Strings.text(playing ? .transportPause : .transportPlay)
            playPause.symbol = playing ? "pause.fill" : "play.fill"
            loop.isOn = end == "loop"
            hold.isOn = end == "hold"
            clear.isOn = end == "clear"
        case .several(let channels):
            for view in [header, start, play, pause, stop] as [NSView] { view.isHidden = false }
            header.stringValue = Strings.counted(.transportChannels, channels.count)
        }
        showTimes()
        if kindChanged { needsLayout = true }
    }

    /// The seek head and the times, from the model's position now: on the display's refresh while one channel's media
    /// plays (its controls are left alone; `update` sets them).
    func stepHead() {
        guard !isHidden, window != nil, case .one(let channel, _, _, true, _) = panel,
              case .one(channel, let position, let duration, _, _) = model.transport else { return }
        scrubber.set(positionMs: position, durationMs: duration)
        showTimes()
    }

    /// The time played and the time left: under a held head, its time.
    private func showTimes() {
        guard case .one(_, _, let duration, _, _) = panel else { return }
        let shown = scrubber.shownMs
        elapsed.stringValue = TimeText.clock(ms: shown)
        remaining.stringValue = Strings.text(.transportRemaining, TimeText.clock(ms: max(0, duration - shown), roundUp: true))
    }

    /// "its number, label and what is on it".
    private func headerText(channel: Int) -> String {
        let label = model.store.catalog?.channels.first { $0.number == channel }?.label ?? ""
        let content = model.store.channels[channel]?.content?.label ?? ""
        return [label.isEmpty ? "\(channel)" : "\(channel) \(label)", content].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The height the tab wants for what it shows.
    var wantedHeight: CGFloat {
        switch panel {
        case .none: return 96
        case .one: return 150
        case .several: return 84
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        none.frame = NSRect(x: 0, y: 34, width: w, height: 16)
        header.frame = NSRect(x: 0, y: 2, width: w, height: 16)
        scrubber.frame = NSRect(x: -ScrubberView.inset, y: 24, width: w + 2 * ScrubberView.inset, height: 20)
        elapsed.frame = NSRect(x: 0, y: 46, width: w / 2, height: 14)
        remaining.frame = NSRect(x: w / 2, y: 46, width: w / 2, height: 14)
        // The row: Play or Pause, larger, in the middle.
        let small: CGFloat = 36, large: CGFloat = 52, gap: CGFloat = 8
        let rowY: CGFloat = 68
        let rowWidth = small * 4 + large + gap * 4
        var x = max(0, (w - rowWidth) / 2)
        for button in [start, back, playPause, ahead, stop] {
            let width = button === playPause ? large : small
            let height: CGFloat = button === playPause ? 36 : 30
            button.frame = NSRect(x: x, y: rowY + (36 - height) / 2, width: width, height: height)
            x += width + gap
        }
        // The end behavior: a label, then its three choices, the one in force lit.
        let endY: CGFloat = 116
        let labelWidth = Kit.width(of: atEnd)
        atEnd.frame = NSRect(x: 0, y: endY + 4, width: labelWidth, height: 14)
        let choices = [loop, hold, clear]
        let choiceWidth = max(choices.map(\.fitting.width).max() ?? 50, (w - labelWidth - 8 - 2 * 4) / 3)
        x = labelWidth + 8
        for button in choices {
            button.frame = NSRect(x: x, y: endY, width: min(choiceWidth, max(0, w - x)), height: 22)
            x += choiceWidth + 4
        }
        // Several channels: Start, Play, Pause and Stop, as one group, in a row under the count.
        let groupWidth = small * 4 + gap * 3
        x = max(0, (w - groupWidth) / 2)
        for button in [start, play, pause, stop] where !play.isHidden {
            button.frame = NSRect(x: x, y: 30, width: small, height: 30)
            x += small + gap
        }
    }
}

private extension TransportPanel {
    /// The channels a group button sends to.
    var channels: [Int] {
        switch self {
        case .none: return []
        case .one(let channel, _, _, _, _): return [channel]
        case .several(let channels): return channels
        }
    }
}
