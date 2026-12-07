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
/// segmented control of Loop, Hold and Clear ..., the one in force chosen". And 2026-12-06, on Adam's word ("the
/// transport looks way to different when its in multi channel vs single"): "In every state the tab keeps the same rows
/// at the same places, 12 apart: the title, the scrubber with its times, the buttons, the end behavior with its words at
/// the left edge and its segmented control to the far edge. With several channels the scrubber and the end behavior show
/// disabled ...; with nothing to play, all of it shows disabled under 'No transport'". And Spec 10 §4's Large row: "every
/// button of the Transport tab's row: its secondary buttons square, Play and Pause the widest".
@MainActor
final class TransportView: Surface {
    private let model: ShowModel
    let header = Kit.content(Kit.label("", .body, weight: .semibold))
    let scrubber = ScrubberView()
    let elapsed = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let remaining = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let start = FlatButton(Strings.text(.transportStart))
    let back = FlatButton(Strings.counted(.transportBack, SeekStep.standard / 1000))
    let playPause = FlatButton(Strings.text(.transportPlay), style: .strong)
    let ahead = FlatButton(Strings.counted(.transportAhead, SeekStep.standard / 1000))
    let stop = FlatButton(Strings.text(.transportStop))
    let atEnd = Kit.label(Strings.text(.transportAtEnd), .secondary, color: Palette.dimText)
    /// The end behavior: §4's segmented control of Loop, Hold and Clear.
    let ending = SegmentedView([Strings.text(.transportLoop), Strings.text(.transportHold), Strings.text(.transportClear)])
    var loop: FlatButton { ending.segments[0] }
    var hold: FlatButton { ending.segments[1] }
    var clear: FlatButton { ending.segments[2] }
    /// Several channels: Play and Pause apart, the large strong buttons.
    let play = FlatButton(Strings.text(.transportPlay), style: .strong)
    let pause = FlatButton(Strings.text(.transportPause), style: .strong)
    let none = Kit.label(Strings.text(.transportNone), .body, color: Palette.dimText)

    /// The rows, top to bottom, at their places in every state (Spec 10 §7 as corrected 2026-12-06): 12, the title 20,
    /// 12, the scrubber's row 28, 12, the buttons 40, 12, the end behavior 28, 12.
    static let titleY = Kit.inset
    static let scrubberY = titleY + 20 + Kit.rowGap
    static let buttonsY = scrubberY + Kit.Height.regular + Kit.rowGap
    static let endY = buttonsY + Kit.Height.large + Kit.rowGap
    /// The tab's height, where the tabbed panel's height starts.
    static let oneChannelHeight: CGFloat = endY + Kit.Height.regular + Kit.inset
    /// The time labels' width, either side of the scrubber.
    static let timeWidth: CGFloat = 52
    /// Play and Pause, the widest of the row.
    static let primaryWidth: CGFloat = 56
    /// What a time reads with no one position to show: disabled words.
    static let noTime = "–:––"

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
        // Its three segments share the row's width, as the tab bar's do.
        ending.fills = true
        start.onPress = { [weak self] in self?.send { panel in
            switch panel {
            case .one(let channel, _, _, _, _): return Actions.seek(channel: channel, to: 0)
            case .several(let channels): return Actions.seek(to: 0, channels: channels)
            case .none: return nil
            }
        } }
        // Spec 10 §7 as corrected 2026-12-07 (G-73, G-74) — "Back and Ahead step by the station's seek step"; "A
        // secondary click on either ... opens a menu of the five ..., the one in force checked, and presses nothing".
        back.onPress = { [weak self] in self?.jump(forward: false) }
        ahead.onPress = { [weak self] in self?.jump(forward: true) }
        for button in [back, ahead] {
            button.menuProvider = { [weak self] in self?.stepMenu() }
        }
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

    /// The row's buttons in each state, in order: one channel's five, or the group's four (Spec 10 §7).
    private func rowButtons(_ panel: TransportPanel) -> [FlatButton] {
        if case .several = panel { return [start, play, pause, stop] }
        return [start, back, playPause, ahead, stop]
    }

    /// The buttons shown now, in the row's order, then the end behavior's, for the tab's `controls`.
    var shownControls: [FlatButton] { rowButtons(panel) + ending.segments }

    /// The labels shown now, for the tab's `labels`.
    var shownLabels: [NSTextField] { [header, elapsed, remaining, atEnd] }

    private func send(_ sending: (TransportPanel) -> Sending?) {
        if let made = sending(panel) { model.send(made) }
    }

    /// "A press steps from the position the tab shows at that moment": the model's now, not the last drawn.
    private func jump(forward: Bool) {
        let step = model.settings.seekStepMs
        guard case .one(let channel, let position, let duration, _, _) = model.transport else { return }
        model.send(Actions.seek(channel: channel, to: TransportPanel.jump(from: position, by: forward ? step : -step, durationMs: duration)))
    }

    /// Spec 10 §7 as corrected 2026-12-07 (G-77) — the menu of the five, "5 Seconds" to "60 Seconds", the one in force
    /// checked; choosing one sets the station's step.
    private func stepMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for step in SeekStep.choices {
            let item = ClosureMenuItem(title: Strings.counted(.transportStep, step / 1000)) { [weak self] in self?.model.setSeekStep(step) }
            item.state = step == model.settings.seekStepMs ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// Back and Ahead as the step in force draws them: "the system's numbered seek symbol (`gobackward.30`,
    /// `goforward.30`), and its tooltip and VoiceOver say it". Set in place, so a press held on either is kept.
    func showStep() {
        let seconds = model.settings.seekStepMs / 1000
        let backTitle = Strings.counted(.transportBack, seconds), aheadTitle = Strings.counted(.transportAhead, seconds)
        if back.title != backTitle { back.title = backTitle }
        if ahead.title != aheadTitle { ahead.title = aheadTitle }
        if back.symbol != "gobackward.\(seconds)" { back.symbol = "gobackward.\(seconds)" }
        if ahead.symbol != "goforward.\(seconds)" { ahead.symbol = "goforward.\(seconds)" }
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
        showStep()
        let away = model.store.cannotSend
        // What each control does in this state: one channel's every control; several channels' four buttons, the
        // scrubber and the end behavior disabled (no one position, no one end behavior); nothing to play, all disabled.
        let canSend = away == nil
        let isOne: Bool, isSeveral: Bool
        switch next {
        case .one: (isOne, isSeveral) = (true, false)
        case .several: (isOne, isSeveral) = (false, true)
        case .none: (isOne, isSeveral) = (false, false)
        }
        for button in [start, back, playPause, ahead, stop, play, pause] {
            let enabled = canSend && (isOne || (isSeveral && rowButtons(next).contains { $0 === button }))
            if button.isEnabled != enabled { button.isEnabled = enabled }
            button.reason = ShowWording.unavailable(away)
        }
        for segment in ending.segments {
            let enabled = canSend && isOne
            if segment.isEnabled != enabled { segment.isEnabled = enabled }
            segment.reason = ShowWording.unavailable(away)
        }
        let scrubs = canSend && isOne
        if scrubber.isEnabled != scrubs { scrubber.isEnabled = scrubs }
        // Each view's visibility changes only when what the tab shows does: hiding a view takes the keyboard's focus
        // from it, and the window's clock updates the tab four times a second (Area 22: the focus was lost each time).
        let shown: [NSView] = [header, scrubber, elapsed, remaining, atEnd, ending] + rowButtons(next)
        for view in [header, scrubber, elapsed, remaining, start, back, playPause, ahead, stop, atEnd, ending, play, pause, none] as [NSView] {
            let hidden = !shown.contains { $0 === view }
            if view.isHidden != hidden { view.isHidden = hidden }
        }
        let wordsColor = isOne || isSeveral ? Palette.text : Palette.dimText
        if header.textColor != wordsColor { header.textColor = wordsColor }
        let timesColor = isOne ? Palette.dimText : Palette.faintText
        for label in [elapsed, remaining] where label.textColor != timesColor { label.textColor = timesColor }
        switch next {
        case .none:
            set(header, Strings.text(.transportNone))
            scrubber.set(positionMs: 0, durationMs: 0)
            if ending.selected != nil { ending.selected = nil }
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
            scrubber.set(positionMs: 0, durationMs: 0)
            if ending.selected != nil { ending.selected = nil }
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
        guard case .one(_, _, let duration, _, _) = panel else {
            set(elapsed, Self.noTime)
            set(remaining, Self.noTime)
            return
        }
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
        let regular = Kit.Height.regular, large = Kit.Height.large, gap = Kit.controlGap
        none.frame = .zero
        // The title, at the left edge.
        header.frame = NSRect(x: 0, y: Self.titleY, width: w, height: 20)
        // "the time played at its left and the time left at its right", the scrubber between them; its track starts
        // 8 points after the time played and ends 8 before the time left.
        let rowY = Self.scrubberY
        let timeWidth = Self.timeWidth
        elapsed.frame = NSRect(x: 0, y: rowY + (regular - 16) / 2, width: timeWidth, height: 16)
        remaining.frame = NSRect(x: w - timeWidth, y: rowY + (regular - 16) / 2, width: timeWidth, height: 16)
        remaining.alignment = .right
        let inset = ScrubberView.inset
        scrubber.frame = NSRect(x: timeWidth + gap - inset, y: rowY + (regular - ScrubberView.height) / 2,
                                width: max(40, w - 2 * (timeWidth + gap) + 2 * inset), height: ScrubberView.height)
        // The buttons: one height, the large; the secondary ones square, Play and Pause the widest; in the middle.
        let buttons = rowButtons(panel)
        let widths = buttons.map { $0 === playPause || $0 === play || $0 === pause ? Self.primaryWidth : large }
        let rowWidth = widths.reduce(0, +) + gap * CGFloat(max(0, buttons.count - 1))
        var x = floor((w - rowWidth) / 2)
        for (button, width) in zip(buttons, widths) {
            button.frame = NSRect(x: x, y: Self.buttonsY, width: width, height: large)
            x += width + gap
        }
        // The end behavior: its words at the left edge, under the time played; its segmented control to the far edge.
        let labelWidth = Kit.width(of: atEnd)
        atEnd.frame = NSRect(x: 0, y: Self.endY + (regular - 16) / 2, width: labelWidth, height: 16)
        let controlX = atEnd.frame.maxX + Kit.rowGap
        ending.frame = NSRect(x: controlX, y: Self.endY, width: max(0, w - controlX), height: regular)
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
