// OAppUI — Spec 10 §7, the Transport tab, as rewritten 2026-11-30 and drawn on Spec 10 §4's reference (Area 22): the
// scrubber with its seek head (Kit/Scrubber.swift), the button row, the end behavior; made once and updated in place.

import AppKit
import OApp
import OCore

/// Spec 10 §7 as corrected 2026-11-30 — the Transport tab. "One channel with timed media shows, top to bottom: its
/// number, label and what is on it; the scrubber ..., the time played at its left and the time left at its right; the
/// buttons in one row, Start, Back 10, Play or Pause, larger, in the middle, Ahead 10 and Stop; then its end behavior
/// as Loop, Hold and Clear ... Several channels show Start, Play, Pause and Stop for all of them, as one group.
/// Anything else shows "No transport". The tab's controls are made once and updated in place". As corrected 2026-12-05
/// (Area 22): the scrubber "drawn as §4's scrubber"; Play or Pause "§4's large strong button"; "its end behavior as a
/// segmented control of Loop, Hold and Clear ..., the one in force chosen".
@MainActor
final class TransportView: Surface {
    private let model: ShowModel
    let header = Kit.content(Kit.label("", .body, weight: .semibold))
    let scrubber = ScrubberView()
    let elapsed = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let remaining = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let start = FlatButton(Strings.text(.transportStart))
    let back = FlatButton(Strings.text(.transportBack))
    let playPause = FlatButton(Strings.text(.transportPlay), style: .strong)
    let ahead = FlatButton(Strings.text(.transportAhead))
    let stop = FlatButton(Strings.text(.transportStop))
    let atEnd = Kit.label(Strings.text(.transportAtEnd), .secondary, color: Palette.dimText)
    /// The end behavior: §4's segmented control of Loop, Hold and Clear.
    let ending = SegmentedView([Strings.text(.transportLoop), Strings.text(.transportHold), Strings.text(.transportClear)], small: true)
    var loop: FlatButton { ending.segments[0] }
    var hold: FlatButton { ending.segments[1] }
    var clear: FlatButton { ending.segments[2] }
    /// Several channels: Play and Pause apart, the large strong buttons.
    let play = FlatButton(Strings.text(.transportPlay), style: .strong)
    let pause = FlatButton(Strings.text(.transportPause), style: .strong)
    let none = Kit.label(Strings.text(.transportNone), .body, color: Palette.dimText)

    /// Spec 10 §7 as corrected — the tab's height with one channel, where the tabbed panel's height starts: 12, the
    /// header 20, 8, the scrubber's row 28, 8, the buttons 40, 8, the end behavior 28, 12.
    static let oneChannelHeight: CGFloat = 164

    /// What the tab shows now.
    private(set) var panel = TransportPanel.none

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        // It draws nothing but its surface: in the running app its layer draws that (Area 22, the dividers).
        drawnByLayer = true
        none.alignment = .center
        remaining.alignment = .right
        for (button, symbol) in [(start, "backward.end.fill"), (back, "gobackward.10"), (playPause, "play.fill"), (ahead, "goforward.10"),
                                 (stop, "stop.fill"), (play, "play.fill"), (pause, "pause.fill")] {
            button.symbol = symbol
        }
        for button in [start, back, ahead, stop] { button.symbolSize = AppFonts.Size.body.points }
        for button in [playPause, play, pause] { button.symbolSize = AppFonts.Size.title.points }
        ending.setAccessibilityLabel(Strings.text(.transportAtEnd))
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
        ending.onSelect = { [weak self] index in
            let behavior = [EndBehavior.loop, .hold, .clear][index]
            self?.send { panel in
                guard case .one(let channel, _, _, _, _) = panel else { return nil }
                return Actions.end(behavior, channel: channel)
            }
        }
        scrubber.onSeek = { [weak self] ms in self?.send { panel in
            guard case .one(let channel, _, _, _, _) = panel else { return nil }
            return Actions.seek(channel: channel, to: ms)
        } }
        scrubber.onHold = { [weak self] _ in self?.showTimes() }
        for view in [header, scrubber, elapsed, remaining, start, back, playPause, ahead, stop, atEnd, ending, play, pause, none] as [NSView] {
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
        for button in [start, back, playPause, ahead, stop, play, pause] + ending.segments {
            if button.isEnabled != (away == nil) { button.isEnabled = away == nil }
            button.reason = ShowWording.unavailable(away)
        }
        scrubber.isEnabled = away == nil
        // Each view's visibility changes only when what the tab shows does: hiding a view takes the keyboard's focus
        // from it, and the window's clock updates the tab four times a second (Area 22: the focus was lost each time).
        let shown: [NSView]
        switch next {
        case .none: shown = [none]
        case .one: shown = [header, scrubber, elapsed, remaining, start, back, playPause, ahead, stop, atEnd, ending]
        case .several: shown = [header, start, play, pause, stop]
        }
        for view in [header, scrubber, elapsed, remaining, start, back, playPause, ahead, stop, atEnd, ending, play, pause, none] as [NSView] {
            let hidden = !shown.contains { $0 === view }
            if view.isHidden != hidden { view.isHidden = hidden }
        }
        switch next {
        case .none:
            break
        case .one(let channel, let position, let duration, let playing, let end):
            set(header, headerText(channel: channel))
            scrubber.set(positionMs: position, durationMs: duration)
            let title = Strings.text(playing ? .transportPause : .transportPlay)
            if playPause.title != title { playPause.title = title }
            let symbol = playing ? "pause.fill" : "play.fill"
            if playPause.symbol != symbol { playPause.symbol = symbol }
            let chosen = ["loop", "hold", "clear"].firstIndex(of: end)
            if ending.selected != chosen { ending.selected = chosen }
        case .several(let channels):
            set(header, Strings.counted(.transportChannels, channels.count))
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

    /// The time played and the time left: under a held head, its time. A label is written only when its words change,
    /// so the times draw once a second, not at every frame of the display (Area 22).
    private func showTimes() {
        guard case .one(_, _, let duration, _, _) = panel else { return }
        let shown = scrubber.shownMs
        set(elapsed, TimeText.clock(ms: shown))
        set(remaining, Strings.text(.transportRemaining, TimeText.clock(ms: max(0, duration - shown), roundUp: true)))
    }

    /// How many times each time label's words were written: what the test that they change once a second reads.
    private(set) var timesWritten = 0

    private func set(_ label: NSTextField, _ words: String) {
        guard label.stringValue != words else { return }
        label.stringValue = words
        if label === elapsed || label === remaining { timesWritten += 1 }
    }

    /// "its number, label and what is on it".
    private func headerText(channel: Int) -> String {
        let label = model.store.catalog?.channels.first { $0.number == channel }?.label ?? ""
        let content = model.store.channels[channel]?.content?.label ?? ""
        return [label.isEmpty ? "\(channel)" : "\(channel) \(label)", content].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The height the tab wants: one height for every state (Spec 10 §7 as corrected: the panel keeps one height).
    var wantedHeight: CGFloat { Self.oneChannelHeight }

    override func layout() {
        super.layout()
        let w = bounds.width
        let regular = Kit.Height.regular, large = Kit.Height.large, gap = Kit.Space.small
        none.frame = NSRect(x: 0, y: (Self.oneChannelHeight - 18) / 2, width: w, height: 18)
        header.frame = NSRect(x: 0, y: Kit.Space.regular, width: w, height: 20)
        // "the time played at its left and the time left at its right", the scrubber between them.
        let rowY: CGFloat = 40
        let timeWidth: CGFloat = 52
        elapsed.frame = NSRect(x: 0, y: rowY + (ScrubberView.height - 16) / 2, width: timeWidth, height: 16)
        remaining.frame = NSRect(x: w - timeWidth, y: rowY + (ScrubberView.height - 16) / 2, width: timeWidth, height: 16)
        remaining.alignment = .right
        let inset = ScrubberView.inset
        scrubber.frame = NSRect(x: timeWidth + gap - inset, y: rowY, width: max(40, w - 2 * (timeWidth + gap) + 2 * inset), height: ScrubberView.height)
        // The row: Play or Pause, larger, in the middle, a centered cluster.
        let buttonsY: CGFloat = 76
        let rowWidth = regular * 4 + large + gap * 4
        var x = max(0, (w - rowWidth) / 2)
        for button in [start, back, playPause, ahead, stop] {
            let side = button === playPause ? large : regular
            button.frame = NSRect(x: x, y: buttonsY + (large - side) / 2, width: side, height: side)
            x += side + gap
        }
        // The end behavior, centered under the row: its label, then the segmented control.
        let endY: CGFloat = 124
        let labelWidth = Kit.width(of: atEnd)
        let control = ending.fitting
        let endWidth = labelWidth + Kit.Space.small + control.width
        let endX = max(0, (w - endWidth) / 2)
        atEnd.frame = NSRect(x: endX, y: endY + (Kit.Height.small - 16) / 2, width: labelWidth, height: 16)
        ending.frame = NSRect(x: atEnd.frame.maxX + Kit.Space.small, y: endY, width: control.width, height: Kit.Height.small)
        // Several channels: Start, Play, Pause and Stop, as one group, centered under the count.
        let groupWidth = regular * 2 + large * 2 + gap * 3
        x = max(0, (w - groupWidth) / 2)
        if !play.isHidden {
            for button in [start, play, pause, stop] {
                let side = button === play || button === pause ? large : regular
                button.frame = NSRect(x: x, y: buttonsY + (large - side) / 2, width: side, height: side)
                x += side + gap
            }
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
