// OAppUI — Spec 10 §7, the channel strip, and Spec 10 §6, the media pool panel.

import AppKit
import OApp
import OCore

/// Spec 10 §7, "A cell shows".
@MainActor
final class StripCellView: Surface {
    static let height: CGFloat = 78

    private(set) var cell: StripCell
    private let model: ShowModel

    /// What a cell's views are made from, apart from its remaining time, which `tick` shows: a cell whose `Built` is
    /// the same keeps its views (Area 20, Adam's order of 2026-12-05: the strip in place).
    struct Built: Equatable {
        var cell: StripCell
        var away: Unavailable?
        var blocked: Bool
        var reset: Bool

        @MainActor
        init(_ cell: StripCell, model: ShowModel) {
            var still = cell
            still.remaining = nil
            self.cell = still
            away = model.store.cannotSend
            blocked = model.isBlocked(cell.number)
            reset = model.showsReset
        }
    }

    private(set) var built: Built
    let badge = FlatButton(style: .plain)
    private let picture = SurfaceView()
    private let text = Kit.content(Kit.label("", .small, weight: .medium))
    let label = Kit.content(Kit.label("", .secondary, weight: .semibold))
    let kind = Kit.label("", .small)
    let detail = Kit.content(Kit.label("", .small))
    let remaining = Kit.label("", .small, digits: .tabular)
    private var tags: [TagView] = []
    private(set) var buttons: [FlatButton] = []
    private(set) var dots: [FlatButton] = []
    private var dotMarks: [DotView] = []
    private let meter = MeterView()
    private let transition = ProgressBar(frame: .zero)
    private var showsOriginUntil: TimeInterval = 0
    /// Spec 10 §7, "Drops" — what the cell says about a drop: "Goes live on
    /// 2 Foreground" while one is held over it, an import's progress with
    /// Cancel, or why nothing was sent.
    let dropNote = DropNoteView()

    init(_ cell: StripCell, model: ShowModel, showsOriginUntil: TimeInterval = 0) {
        self.cell = cell
        self.model = model
        self.showsOriginUntil = showsOriginUntil
        built = Built(cell, model: model)
        super.init(frame: .zero)
        // It draws nothing but its surface: in the running app its layer draws that (Area 22, the dividers).
        drawnByLayer = true
        radius = Kit.Corner.regular
        fill = Palette.raised
        outlineWidth = 1.5
        let number = cell.number
        badge.title = "\(number)"
        badge.isOnRaised = true
        badge.textSize = .secondary
        badge.setAccessibilityLabel(Strings.text(.stripSelect, number))
        // "the number badge toggles a channel in or out".
        badge.onPress = { [weak model] in model?.toggleSelection(number) }
        kind.textColor = Palette.dimText
        detail.textColor = Palette.dimText
        remaining.textColor = Palette.dimText
        remaining.alignment = .right
        text.maximumNumberOfLines = 4
        text.lineBreakMode = .byWordWrapping
        text.cell?.wraps = true
        text.cell?.truncatesLastVisibleLine = true
        text.alignment = .center
        text.setAccessibilityElement(false)
        picture.setAccessibilityElement(false)
        // Spec 10 §15 — "The strip's meters and transition bars are left out of the spoken order."
        meter.setAccessibilityElement(false)
        transition.isHidden = true
        transition.setAccessibilityElement(false)
        for view in [picture, text, badge, label, kind, detail, remaining, meter, transition] as [NSView] { addSubview(view) }
        dropNote.onCancel = { [weak model] row in model?.imports.cancel(row: row) }
        addSubview(dropNote)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        show(cell)
        tick()
    }

    /// What the cell's tags, buttons and dots were made for: each set is made again only when it changes, and
    /// otherwise brought up to date where it stands (Area 20: the strip in place).
    private var tagsMade: [(text: String, style: TagView.Style)] = []
    private var buttonsMade: [StripCell.Button] = []
    private var dotsMade: [Int] = []

    /// Shows `cell` in the cell's views, making again only the tags, buttons or dots whose set changed.
    private func show(_ cell: StripCell) {
        let number = cell.number
        let away = model.store.cannotSend
        // Blue for selection (Spec 10 §4); the badge says it too, so color is never the only signal.
        outline = cell.isSelected ? Palette.selection : nil
        badge.isOn = cell.isSelected
        badge.setAccessibilityValue(cell.isSelected ? "1" : "0")
        label.stringValue = cell.label
        kind.stringValue = ShowWording.kind(cell.kind)
        switch cell.picture {
        case .text(let body): text.stringValue = body
        case .audio: text.stringValue = "♪"
        case .live, .none: text.stringValue = ""
        }
        var wanted: [(text: String, style: TagView.Style)] = []
        if cell.isLocked { wanted.append((Strings.text(.tagLocked), model.isBlocked(number) ? .red : .quiet)) }
        if let grade = cell.grade { wanted.append((grade, .quiet)) }
        if cell.isMissing { wanted.append((Strings.text(.tagMissing), .dashedRed)) }
        // Spec 10 §7 as corrected 2026-11-30 — "a red "No sound" while its clip plays on silent".
        if cell.soundFailed { wanted.append((Strings.text(.tagNoSound), .red)) }
        if model.showsReset { wanted.append((Strings.text(.stripReset), .amber)) }
        if wanted.map(\.text) != tagsMade.map(\.text) || wanted.map(\.style) != tagsMade.map(\.style) {
            tagsMade = wanted
            tags.forEach { $0.removeFromSuperview() }
            tags = wanted.map { TagView($0.text, style: $0.style) }
            tags.forEach { addSubview($0, positioned: .below, relativeTo: dropNote) }
        }
        if cell.buttons != buttonsMade {
            buttonsMade = cell.buttons
            buttons.forEach { $0.removeFromSuperview() }
            buttons = cell.buttons.map { button in
                let made: FlatButton
                switch button {
                case .play: made = FlatButton(Strings.text(.transportPlay)) { [weak model] in model?.send(Actions.transport(.play, channels: [number])) }
                case .pause: made = FlatButton(Strings.text(.transportPause)) { [weak model] in model?.send(Actions.transport(.pause, channels: [number])) }
                case .stop: made = FlatButton(Strings.text(.transportStop)) { [weak model] in model?.send(Actions.transport(.stop, channels: [number])) }
                case .clear: made = FlatButton(Strings.text(.transportClear)) { [weak model] in model?.send(Actions.clear(channel: number)) }
                }
                // Spec 10 §7 as corrected 2026-12-05 — "Play, Pause and Stop are §4's small icon buttons and Clear a small
                // button, 4 points apart".
                switch button {
                case .play: made.symbol = "play.fill"
                case .pause: made.symbol = "pause.fill"
                case .stop: made.symbol = "stop.fill"
                case .clear: break
                }
                made.symbolSize = AppFonts.Size.small.points
                made.textSize = .secondary
                made.isOnRaised = true
                return made
            }
            buttons.forEach { addSubview($0, positioned: .below, relativeTo: dropNote) }
        }
        for button in buttons {
            button.isEnabled = away == nil
            button.reason = ShowWording.unavailable(away)
        }
        // "Stack dots: one per stack, in stack order ... a hit area of at least 16 points".
        if cell.dots.map(\.stack) != dotsMade {
            dotsMade = cell.dots.map(\.stack)
            dots.forEach { $0.removeFromSuperview() }
            dots = []
            dotMarks = []
            for dot in cell.dots {
                let button = FlatButton(style: .bare)
                let mark = DotView()
                let stack = dot.stack
                button.onPress = { [weak model] in model?.send(Actions.stackMute(stack: stack, channel: number)) }
                button.addSubview(mark)
                addSubview(button, positioned: .below, relativeTo: dropNote)
                dots.append(button)
                dotMarks.append(mark)
            }
        }
        for (dot, (button, mark)) in zip(cell.dots, zip(dots, dotMarks)) {
            switch dot.state {
            case .showing:
                mark.color = Palette.outputting
                mark.isHollow = false
            case .muted:
                mark.color = Palette.browsing
                mark.isHollow = true
            case .absent:
                mark.color = Palette.faintText
                mark.isHollow = true
            }
            button.setAccessibilityLabel(ShowWording.dot(dot))
            button.toolTip = ShowWording.dot(dot)
            // "hollow gray and inert where the stack doesn't hold the channel".
            button.isEnabled = dot.state != .absent && away == nil
            button.reason = dot.state == .absent ? ShowWording.dot(dot) : ShowWording.unavailable(away)
        }
        meter.isHidden = !cell.hasMeter
        // The parts in one order, whichever were made again: VoiceOver's order within the cell.
        let ordered: [NSView] = [picture, text, badge, label, kind, detail, remaining, meter, transition] + tags + buttons + dots + [dropNote]
        if !subviews.elementsEqual(ordered, by: ===) { subviews = ordered }
        // Spec 10 §15 — "Every control has a label and its state ("Channel 2 Foreground, text, "Great is Thy
        // faithfulness", locked, in stacks 1 and 2")."
        setAccessibilityLabel(spoken)
        needsLayout = true
    }

    /// The channel in words: its number and label, the kind of what it holds, that in quotation marks, its lock and the stacks that show it.
    var spoken: String {
        var parts = [Strings.text(.stripChannel, cell.number, cell.label), ShowWording.kind(cell.kind)]
        if !cell.contentLabel.isEmpty { parts.append(Strings.text(.stripSpokenContent, cell.contentLabel)) }
        if cell.isLocked { parts.append(Strings.text(.stripSpokenLocked)) }
        let stacks = cell.dots.filter { $0.state == .showing }.map(\.stack)
        if stacks.count == 1 {
            parts.append(Strings.text(.stripSpokenStack, stacks[0]))
        } else if stacks.count > 1 {
            parts.append(Strings.text(.stripSpokenStacks, ListFormatter.localizedString(byJoining: stacks.map(String.init))))
        }
        return parts.joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Shows what a drag held over the cell would do, in "the live red", or
    /// what the model says of a drop that landed here.
    func show(note: DropNote?, hover: String?) {
        if let hover {
            dropNote.show(hover, live: true)
        } else {
            let name = note?.row.flatMap { row in model.imports.rows.first { $0.id == row }?.name } ?? ""
            dropNote.show(note.map { ImportWording.note($0) }, row: note?.row, name: name)
        }
        if hover != nil {
            outline = Palette.live
            outlineWidth = 2
        } else {
            outline = cell.isSelected ? Palette.selection : nil
            outlineWidth = 1.5
        }
    }

    /// What moves between events: the remaining time, the transition's bar, the provenance line.
    func tick() {
        if let left = cell.remaining {
            remaining.stringValue = ShowWording.remaining(left)
        } else {
            remaining.stringValue = ""
        }
        stepTransition()
        // "for five seconds under the label", what put the content there".
        if model.now < showsOriginUntil, let origin = cell.origin {
            detail.stringValue = ShowWording.origin(origin)
        } else {
            detail.stringValue = cell.contentLabel
        }
    }

    func draw(mach: MachLink?) {
        if case .live = cell.picture { picture.set(mach?.picture(channel: cell.number)) } else { picture.set(nil) }
        if cell.hasMeter { meter.level = mach?.level(channel: cell.number) }
        stepTransition()
    }

    /// The transition's bar, moved at the display's pace with the pictures, so it runs smoothly rather than in the
    /// quarter-second steps of the app's own clock (Adam, 2026-11-25).
    func stepTransition() {
        if let progress = model.transitionProgress(channel: cell.number) {
            transition.isHidden = false
            if transition.fraction != progress { transition.fraction = progress }
            // "Stepped on, it flashes red".
            let color = model.isSteppedOn(cell.number) ? Palette.live : Palette.selection
            if transition.color != color { transition.color = color }
        } else if !transition.isHidden {
            transition.isHidden = true
        }
    }

    /// Takes the channel's cell as it stands now, in place (Area 20, Adam's order of 2026-12-05): built the same, only
    /// its remaining time and provenance; else its words, tags, buttons and dots too, each set made again only when
    /// it changed.
    func apply(_ cell: StripCell, showsOriginUntil: TimeInterval) {
        let now = Built(cell, model: model)
        guard now != built else { return keep(cell, showsOriginUntil: showsOriginUntil) }
        built = now
        self.cell = cell
        self.showsOriginUntil = showsOriginUntil
        show(cell)
        tick()
    }

    /// Takes a cell built the same (`Built`): only its remaining time, and how long it shows its provenance, can differ.
    func keep(_ cell: StripCell, showsOriginUntil: TimeInterval) {
        let wasRemaining = remaining.stringValue
        self.cell = cell
        self.showsOriginUntil = showsOriginUntil
        tick()
        // The remaining time's width places the tags and the content's line beside it.
        if remaining.stringValue.count != wasRemaining.count { needsLayout = true }
    }

    /// Shows what put the content there, as a click on the thumbnail does.
    func showOrigin() {
        showsOriginUntil = model.now + 5
        tick()
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        picture.frame = NSRect(x: 8, y: 8, width: 96, height: 54)
        text.frame = picture.frame.insetBy(dx: 4, dy: 4)
        let x: CGFloat = 114
        let meterWidth: CGFloat = cell.hasMeter ? 10 : 0
        let right = w - 10 - meterWidth
        badge.frame = NSRect(x: x, y: 8, width: 24, height: 20)
        let kindWidth = Kit.width(of: kind)
        kind.frame = NSRect(x: right - kindWidth, y: 11, width: kindWidth, height: 14)
        label.frame = NSRect(x: x + 30, y: 9, width: max(20, right - kindWidth - 8 - x - 30), height: 17)
        let remainingWidth = Kit.width(of: remaining)
        remaining.frame = NSRect(x: right - remainingWidth, y: 31, width: remainingWidth, height: 14)
        var tagRight = right - remainingWidth - (remainingWidth > 0 ? 6 : 0)
        for tag in tags.reversed() {
            let size = tag.fitting
            tag.frame = NSRect(x: tagRight - size.width, y: 30, width: size.width, height: size.height)
            tagRight -= size.width + 4
        }
        detail.frame = NSRect(x: x, y: 31, width: max(20, tagRight - x - 4), height: 14)
        var bx = x
        for button in buttons {
            let width = button.symbol == nil ? button.fitting.width : Kit.Height.small
            button.frame = NSRect(x: bx, y: 49, width: width, height: Kit.Height.small)
            bx += width + Kit.Space.tight
        }
        var dx = right
        for (button, mark) in zip(dots, dotMarks).reversed() {
            // Spec 10 §7 — each stack dot has "a hit area of at least 16 points".
            button.frame = NSRect(x: dx - 16, y: 53, width: 16, height: 16)
            mark.frame = NSRect(x: 4, y: 4, width: 10, height: 10)
            dx -= 20
        }
        meter.frame = NSRect(x: w - 14, y: 8, width: 6, height: 60)
        transition.frame = NSRect(x: 8, y: bounds.height - 6, width: w - 16, height: 3)
        // Over the line that says what the channel holds; the transport's buttons stay in reach.
        dropNote.frame = NSRect(x: x - 4, y: 28, width: max(20, right - x + 4), height: 20)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.control) { return showMenu(event) }
        // "a click on the thumbnail selects that channel alone", and shows its provenance for five seconds.
        if picture.frame.contains(point) {
            onThumbnail?(cell.number)
            model.selectOnly(cell.number)
        }
    }

    /// Called on a click on the thumbnail, before the selection changes and the cells are made again.
    var onThumbnail: ((Int) -> Void)?

    override func rightMouseDown(with event: NSEvent) { showMenu(event) }

    private func showMenu(_ event: NSEvent) {
        NSMenu.popUpContextMenu(menuNow, with: event, for: self)
    }

    /// Spec 10 §7, "A cell's menu" — as it stands now, for a right-click, for ⌃Return (§15) and for a test.
    var menuNow: NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let away = model.store.cannotSend
        let number = cell.number
        func add(_ title: String, _ sending: @escaping () -> Sending) {
            let item = ClosureMenuItem(title: title) { [weak model] in model?.send(sending()) }
            item.isEnabled = away == nil
            item.toolTip = ShowWording.unavailable(away)
            menu.addItem(item)
        }
        // "The cell's menu starts with the same line."
        if let origin = cell.origin {
            let line = NSMenuItem(title: ShowWording.origin(origin), action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
            menu.addItem(.separator())
        }
        let locked = cell.isLocked
        add(Strings.text(.transportClear)) { Actions.clear(channel: number) }
        // "Lock or Unlock (`channel N lock`, `unlock`)".
        add(Strings.text(locked ? .stripUnlock : .stripLock)) { Actions.lock(channel: number, !locked) }
        add(Strings.text(.stripResetAttributes)) { Actions.resetAttributes(channel: number) }
        func submenu(_ title: String, _ fill: (NSMenu) -> Void) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.autoenablesItems = false
            fill(sub)
            item.submenu = sub
            menu.addItem(item)
        }
        func entry(_ sub: NSMenu, _ title: String, _ sending: @escaping () -> Sending) {
            let item = ClosureMenuItem(title: title) { [weak model] in model?.send(sending()) }
            item.isEnabled = away == nil
            sub.addItem(item)
        }
        // Spec 10 §7 as corrected 2026-12-08 (Area 27) — "End Behavior ▸ checks the one in force"; Clear keeps the clear's
        // settings as the `channels` topic reports them, as the Transport tab's does.
        let content = model.store.channels[number]?.content
        submenu(Strings.text(.stripEndBehavior)) { sub in
            for (behavior, words) in [(EndBehavior.loop, StringKey.transportLoop), (.hold, .transportHold), (.clear, .transportClear)] {
                entry(sub, Strings.text(words)) { Actions.end(behavior, channel: number, keeping: content) }
                sub.items.last?.state = cell.endBehavior == behavior ? .on : .off
            }
        }
        // "Grade ▸ (None and each grade; `channel N grade G`, which tracks, Spec 2 §3)".
        submenu(Strings.text(.stripGrade)) { sub in
            entry(sub, Strings.text(.stripGradeNone)) { Actions.grade(channel: number, grade: 0) }
            for grade in (model.store.catalog?.grades ?? []).sorted(by: { $0.number < $1.number }) {
                entry(sub, Strings.text(.stripGradeNumbered, grade.number, grade.label)) { Actions.grade(channel: number, grade: grade.number) }
            }
        }
        // "Transition ▸ (each transition; `channel N transition R`)".
        submenu(Strings.text(.stripTransition)) { sub in
            for transition in (model.store.catalog?.transitions ?? []).sorted(by: { $0.number < $1.number }) {
                entry(sub, Strings.text(.stripGradeNumbered, transition.number, transition.label)) {
                    Actions.transition(channel: number, transition: transition.number)
                }
            }
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: Strings.text(.stripSelectOnly)) { [weak model] in model?.selectOnly(number) })
        return menu
    }

    var shownTags: [String] { tags.map(\.text) }
}

/// Spec 10 §7 — "the meter when its content has sound, from the Mach
/// channel, green below −12 dBFS, amber to −3 and red above".
@MainActor
final class MeterView: NSView {
    /// The peak in dBFS; nil for none. Read at the display's pace: the meter is drawn again only when what it draws
    /// changes (Area 20, Adam's order of 2026-12-05: "meters redraw only on level change").
    var level: Double? {
        didSet {
            let now = Shown(level, height: bounds.height)
            guard now != drawn else { return }
            drawn = now
            redraws += 1
            needsDisplay = true
        }
    }

    /// How many times a new level asked for the meter to be drawn, for the test that proves the same one doesn't.
    private(set) var redraws = 0

    /// What the meter draws of a level: its bar's height in whole points and its color, or nothing.
    struct Shown: Equatable {
        var points: Int
        var zone: MeterZone

        init?(_ level: Double?, height: CGFloat) {
            guard let level else { return nil }
            points = Int((height * CGFloat(min(1, max(0, (level + 60) / 60)))).rounded())
            zone = MeterZone.of(dBFS: level)
        }
    }

    private var drawn: Shown?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // Another height draws the same level at another height.
        drawn = Shown(level, height: newSize.height)
        needsDisplay = true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        Palette.well.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
        guard let level else { return }
        // −60 dBFS at the foot, 0 at the top.
        let fraction = CGFloat(min(1, max(0, (level + 60) / 60)))
        switch MeterZone.of(dBFS: level) {
        case .green: Palette.outputting.setFill()
        case .amber: Palette.browsing.setFill()
        case .red: Palette.live.setFill()
        }
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height * fraction), xRadius: 2, yRadius: 2).fill()
        setAccessibilityValue(String(format: "%.0f dBFS", level))
    }
}

/// Spec 10 §7, "The channel strip".
@MainActor
final class StripView: Surface {
    private let model: ShowModel
    private let mach: MachLink?
    let clearAll = FlatButton(Strings.text(.clearsClearAll), style: .danger)
    let clearPopups = FlatButton(Strings.text(.clearsClearPopups), style: .plain)
    let clearSelected = FlatButton(Strings.text(.stripClearSelected), style: .plain)
    let all = FlatButton(Strings.text(.stripAll), style: .bare)
    let none = FlatButton(Strings.text(.stripNone), style: .bare)
    /// The view: all channels, or one stack's, as §4's picker button.
    let view = FlatButton("", style: .plain)
    private let scroll = NSScrollView()
    private let document = Surface()
    private(set) var cells: [StripCellView] = []
    /// Spec 10 §4 as corrected 2026-12-06 — the strip holds its content 12 from each edge: Clear All's row (28), 8,
    /// All, None and the view (24), 12, then the cells.
    static let headerHeight: CGFloat = Kit.inset + Kit.Height.regular + Kit.controlGap + Kit.Height.small + Kit.rowGap
    /// Spec 10 §7 as corrected 2026-12-05 — the strip keeps "its header and one cell" when the tabbed panel is dragged.
    static var leastHeight: CGFloat { headerHeight + StripCellView.height + Kit.Space.small }
    /// Clear Popups' place, kept while it is hidden (Spec 10 §7 as corrected: "in a place kept for it").
    static let clearPopupsWidth: CGFloat = 112
    /// Spec 10 §15 — the keyboard's focus among the channels' cells: ⌥ with the arrows moves it, ⌥Return or ⌥Space
    /// selects that channel alone, as a click on its thumbnail does, and ⌃Return opens the cell's menu.
    private(set) lazy var focus: FocusGroup = {
        let group = FocusGroup(owner: document)
        group.entries = { [weak self] in
            (self?.cells ?? []).map { cell in
                FocusEntry(key: "\(cell.cell.number)", view: cell, activate: { [weak self, weak cell] in
                    guard let self, let cell else { return }
                    self.originUntil = [cell.cell.number: self.model.now + 5]
                    self.model.selectOnly(cell.cell.number)
                }, menu: { [weak cell] in cell?.menuNow })
            }
        }
        return group
    }()

    override var acceptsFirstResponder: Bool { !cells.isEmpty }

    override func becomeFirstResponder() -> Bool {
        focus.became(active: true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        focus.became(active: false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !focus.handle(event) { super.keyDown(with: event) }
    }

    /// Spec 10 §7, "Drops" — how long a drag has been over which cell, and what that cell says meanwhile.
    private var hover = DropHover()
    private(set) var hovering: (channel: Int, text: String)?

    init(model: ShowModel, mach: MachLink?) {
        self.model = model
        self.mach = mach
        super.init(frame: .zero)
        // "Clear All has no hold-to-confirm: it is the panic button." §4's danger button, at the regular size.
        for button in [clearAll, clearPopups, clearSelected] { button.textSize = .body }
        for button in [all, none] { button.textSize = .secondary }
        clearAll.onPress = { [weak model] in model?.send(Actions.clearAll()) }
        clearPopups.onPress = { [weak model] in
            guard let model else { return }
            model.send(Actions.clearPopups(slots: model.store.catalog?.settings?.popups ?? 0))
        }
        clearSelected.onPress = { [weak model] in
            guard let model else { return }
            model.send(Actions.clearSelected(model.selection.channels))
        }
        all.onPress = { [weak model] in model?.selectAll() }
        none.onPress = { [weak model] in model?.selectNone() }
        view.textSize = .secondary
        view.leading = true
        view.dropMenu = NSMenu()
        view.setAccessibilityLabel(Strings.text(.stripView))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        for sub in [clearAll, clearPopups, clearSelected, all, none, view, scroll] as [NSView] { addSubview(sub) }
        // The strip takes the drags, not its cells: the cells are made again whenever a channel changes, and the
        // 0.3 seconds must outlast that.
        registerForDraggedTypes(Dragging.withFiles)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func viewed(_ tag: Int) {
        model.show(stripStack: tag == 0 ? nil : tag)
    }

    /// Draws the strip again, keeping the keyboard's focus on the control it was on (Spec 10 §15).
    func refresh() {
        // While a button is held the strip stays as it is; the next tick after the press draws it (`tick`).
        if holdsPress {
            redrawWaiting = true
            return
        }
        FocusKeeper.keeping(in: self) { redraw() }
        focus.place()
    }

    private func redraw() {
        let away = model.store.cannotSend
        let reason = ShowWording.unavailable(away)
        clearAll.isEnabled = away == nil
        clearAll.reason = reason
        // "It leaves popups up (Spec 6 §7), so while any popup slot is set, Clear Popups shows beside it."
        clearPopups.isHidden = !model.store.popups.values.contains(where: \.isSet)
        clearPopups.isEnabled = away == nil
        clearPopups.reason = reason
        // "enabled only with a selection and heavier when there is one".
        let selected = !model.selection.channels.isEmpty
        clearSelected.isEnabled = selected && away == nil
        clearSelected.reason = reason
        clearSelected.style = selected ? .strong : .plain
        let choices = [(Strings.text(.stripViewAll), 0)] + (model.store.catalog?.stacks ?? []).sorted(by: { $0.number < $1.number }).map {
            (Strings.text(.previewStack, $0.number, $0.label), $0.number)
        }
        if choices.map(\.0) != viewChoices.map(\.0) || choices.map(\.1) != viewChoices.map(\.1) {
            viewChoices = choices
            let menu = NSMenu()
            for (title, tag) in choices {
                let entry = ClosureMenuItem(title: title) { [weak self] in self?.viewed(tag) }
                entry.tag = tag
                menu.addItem(entry)
            }
            view.dropMenu = menu
        }
        let chosen = model.settings.stripStack ?? 0
        for entry in view.dropMenu?.items ?? [] { entry.state = entry.tag == chosen ? .on : .off }
        let title = choices.first { $0.1 == chosen }?.0 ?? ""
        if view.title != title { view.title = title }
        // In place (Area 20, Adam's order of 2026-12-05): a channel's cell keeps its view and takes what it shows now,
        // its parts brought up to date where they stand.
        var kept = Dictionary(cells.map { ($0.cell.number, $0) }, uniquingKeysWith: { first, _ in first })
        cells = model.stripCells.map { cell in
            let origin = originUntil[cell.number] ?? 0
            if let view = kept.removeValue(forKey: cell.number) {
                view.apply(cell, showsOriginUntil: origin)
                return view
            }
            let view = StripCellView(cell, model: model, showsOriginUntil: origin)
            // "A click on the thumbnail also shows, for five seconds under the label, what put the content there".
            view.onThumbnail = { [weak self] channel in
                guard let self else { return }
                self.originUntil = [channel: self.model.now + 5]
            }
            return view
        }
        kept.values.forEach { $0.removeFromSuperview() }
        // The cells in the strip's order among the document's views, which is VoiceOver's and the keyboard's order too.
        let ordered: [NSView] = cells + document.subviews.filter { !($0 is StripCellView) }
        if !document.subviews.elementsEqual(ordered, by: ===) { document.subviews = ordered }
        refreshNotes()
        needsLayout = true
        draw()
    }

    // MARK: - Drops (Spec 10 §7)

    /// The cells' words about drops, and the hover's, without making the cells again.
    func refreshNotes() {
        for cell in cells {
            let number = cell.cell.number
            cell.show(note: model.imports.stripNotes[number], hover: hovering?.channel == number ? hovering?.text : nil)
        }
    }

    /// The channel whose cell is under a point of the strip.
    func channel(at point: NSPoint) -> Int? {
        guard scroll.frame.contains(point) else { return nil }
        let inside = document.convert(point, from: self)
        return cells.first { $0.frame.contains(inside) }?.cell.number
    }

    /// A drag is over `channel`'s cell, or over none. "a cell takes the tile
    /// only once it has hovered there for 0.3 seconds, showing the live red
    /// and "Goes live on 2 Foreground" meanwhile".
    @discardableResult
    func dragOver(_ payload: DragPayload, channel: Int?) -> DropPlan {
        let plan = channel.map { model.plan(payload, ontoChannel: $0) } ?? .none
        let held = plan.isAccepted ? channel : nil
        hover.over(held, at: model.now)
        let words = held.flatMap { number in ImportWording.hover(plan, label: model.channelLabel(number)).map { (number, $0) } }
        if words?.0 != hovering?.channel || words?.1 != hovering?.text {
            hovering = words.map { (channel: $0.0, text: $0.1) }
            refreshNotes()
        }
        return plan
    }

    /// The drag left the strip, or ended.
    func dragLeft() {
        hover.over(nil, at: model.now)
        guard hovering != nil else { return }
        hovering = nil
        refreshNotes()
    }

    /// The drag was let go over `channel`'s cell. Says whether the cell took
    /// it: one that hasn't held it for its 0.3 seconds takes nothing, "so a
    /// drag that overshoots a cue doesn't go to air." A drop the cell
    /// refuses is taken at once, since all it does is say why.
    @discardableResult
    func drop(_ payload: DragPayload, channel: Int) -> Bool {
        let plan = model.plan(payload, ontoChannel: channel)
        defer { dragLeft() }
        switch plan {
        case .none:
            return false
        case .refused:
            model.land(plan, onChannel: channel)
            return true
        default:
            guard hover.takes(channel, at: model.now) else { return false }
            model.land(plan, onChannel: channel)
            return true
        }
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let payload = Dragging.payload(from: info.draggingPasteboard) else { return [] }
        let plan = dragOver(payload, channel: channel(at: convert(info.draggingLocation, from: nil)))
        if case .refused = plan { return .generic }
        return plan.isAccepted ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { dragLeft() }
    override func draggingEnded(_ sender: NSDraggingInfo) { dragLeft() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let payload = Dragging.payload(from: sender.draggingPasteboard),
              let channel = channel(at: convert(sender.draggingLocation, from: nil)) else {
            dragLeft()
            return false
        }
        return drop(payload, channel: channel)
    }

    /// The channel whose provenance shows, and until when on the app's clock.
    private var originUntil: [Int: TimeInterval] = [:]

    func tick() {
        // A redraw that waited for a press: the press is over.
        if redrawWaiting, !holdsPress {
            redrawWaiting = false
            refresh()
        }
        for cell in cells { cell.tick() }
    }

    /// A redraw asked for while a button was held (`holdsPress`), to make on the next tick after it is let go.
    private var redrawWaiting = false

    func draw() {
        for cell in cells { cell.draw(mach: mach) }
    }

    /// The view picker's choices as last made: made again only when the stacks change (Area 20: in place).
    private var viewChoices: [(String, Int)] = []

    override func layout() {
        super.layout()
        let pad = Kit.inset
        let w = bounds.width - 2 * pad
        let regular = Kit.Height.regular
        // "Clear All, wide, §4's danger button and set apart by a gap from Clear Selected", which sits at the far side;
        // Clear Popups "shows beside it, in a place kept for it". Under them, All, None and the view.
        let top = pad
        let clearAllWidth = max(112, clearAll.fitting.width + 2 * Kit.Space.large)
        clearAll.frame = NSRect(x: pad, y: top, width: clearAllWidth, height: regular)
        clearPopups.frame = NSRect(x: clearAll.frame.maxX + Kit.Space.small, y: top, width: max(Self.clearPopupsWidth, clearPopups.fitting.width), height: regular)
        let selectedWidth = max(clearSelected.fitting.width, FlatButton(clearSelected.title, style: .strong).fitting.width)
        clearSelected.frame = NSRect(x: pad + w - selectedWidth, y: top, width: selectedWidth, height: regular)
        let rowTop = top + regular + Kit.controlGap
        // All and None are borderless: placed by their words, All's at the panel's 12 under Clear All's edge.
        var x = pad - all.wordsInset
        for button in [all, none] {
            let size = button.fitting
            button.frame = NSRect(x: x, y: rowTop, width: size.width, height: Kit.Height.small)
            x += size.width
        }
        let viewWidth = min(180, max(view.fitting.width, 120))
        view.frame = NSRect(x: pad + w - viewWidth, y: rowTop, width: viewWidth, height: Kit.Height.small)
        scroll.frame = NSRect(x: pad, y: Self.headerHeight, width: w, height: max(0, bounds.height - Self.headerHeight - pad))
        let width = scroll.contentSize.width
        for (index, cell) in cells.enumerated() {
            cell.frame = NSRect(x: 0, y: CGFloat(index) * (StripCellView.height + Kit.Space.small), width: width, height: StripCellView.height)
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, CGFloat(cells.count) * (StripCellView.height + Kit.Space.small)))
    }
}

/// Spec 10 §6, "Tiles" — one item of the pool.
@MainActor
final class PoolTileView: Surface, NSDraggingSource {
    /// Spec 10 §6, "The header" — "tile size": the three sizes a tile is drawn at.
    static func size(_ size: ViewSettings.TileSize) -> NSSize {
        switch size {
        case .small: return NSSize(width: 108, height: 82)
        // Wide enough for a tile's kind line at Spec 10 §4's secondary size in a translation 40% longer (Area 22).
        case .medium: return NSSize(width: 152, height: 106)
        case .large: return NSSize(width: 190, height: 130)
        }
    }

    /// The size of the collapsed panel's one strip, whatever the header's choice.
    static let size = size(.medium)
    /// Spec 10 §6, "A tile's menu".
    var makeMenu: (() -> NSMenu?)?
    private var pressedAt: NSPoint?
    let tile: PoolTile
    private let picture = NSImageView()
    private let glyph = Kit.label("", .title)
    let name = Kit.content(Kit.label("", .small, weight: .medium))
    let kind = Kit.label("", .small)
    private let duration = Kit.label("", .small, weight: .medium, digits: .tabular)
    private var overlay: TagView?
    var onClick: ((_ clicks: Int, NSEvent) -> Void)?

    /// Whether the tile is drawn selected; with `tile`, what the pool compares to keep the view (Area 20).
    let isSelected: Bool

    init(_ tile: PoolTile, isSelected: Bool, machineRoot: URL?) {
        self.tile = tile
        self.isSelected = isSelected
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        radius = Kit.Corner.regular
        fill = isSelected ? Palette.strong : Palette.raised
        if isSelected {
            outline = Palette.selection
            outlineWidth = 1.5
        }
        picture.wantsLayer = true
        picture.layer?.backgroundColor = Palette.well.cgColor
        picture.layer?.cornerRadius = 5
        picture.layer?.masksToBounds = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setAccessibilityElement(false)
        // "for audio its kind glyph and duration".
        glyph.stringValue = tile.kind == .audio || tile.kind == .audioSet ? "♪" : ""
        glyph.textColor = Palette.dimText
        glyph.alignment = .center
        glyph.setAccessibilityElement(false)
        if let file = tile.tile, let root = machineRoot {
            picture.image = PictureStore.shared.picture(at: root.appendingPathComponent(file)) { [weak self] in self?.picture.image = $0 }
        }
        name.stringValue = tile.name
        var kindText = ShowWording.kind(tile.kind)
        if tile.isOnThisMac { kindText += " · " + Strings.text(.poolThisMac) }
        kind.stringValue = kindText
        kind.textColor = Palette.dimText
        duration.stringValue = tile.durationMs.map { TimeText.clock(ms: $0) } ?? ""
        duration.textColor = Palette.text
        duration.alignment = .right
        for view in [picture, glyph, name, kind, duration] as [NSView] { addSubview(view) }
        // "A missing item keeps its place with a striped, red-dashed overlay."
        switch tile.overlay {
        case .none: break
        case .missing: overlay = TagView(Strings.text(.tagMissing), style: .dashedRed)
        case .deleted: overlay = TagView(Strings.text(.tagDeleted), style: .dashedRed)
        }
        if let overlay {
            addSubview(overlay)
            outline = Palette.live
            isDashed = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(([tile.name, kindText, duration.stringValue] + (overlay.map { [$0.text] } ?? [])).filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // The picture takes what the two lines of words under it leave, at any of the three sizes.
        let pictureHeight = max(20, bounds.height - 44)
        picture.frame = NSRect(x: 6, y: 6, width: bounds.width - 12, height: pictureHeight)
        glyph.frame = NSRect(x: 6, y: 6 + (pictureHeight - 24) / 2, width: bounds.width - 12, height: 24)
        duration.frame = NSRect(x: 6, y: 6 + pictureHeight - 16, width: bounds.width - 16, height: 13)
        name.frame = NSRect(x: 7, y: pictureHeight + 9, width: bounds.width - 14, height: 14)
        kind.frame = NSRect(x: 7, y: pictureHeight + 24, width: bounds.width - 14, height: 13)
        if let overlay {
            let size = overlay.fitting
            overlay.frame = NSRect(x: (bounds.width - size.width) / 2, y: 6 + (pictureHeight - size.height) / 2, width: size.width, height: size.height)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return showMenu(event) }
        pressedAt = convert(event.locationInWindow, from: nil)
        onClick?(event.clickCount, event)
    }

    override func rightMouseDown(with event: NSEvent) { showMenu(event) }

    private func showMenu(_ event: NSEvent) {
        if let menu = makeMenu?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    /// The tile's menu as it stands now, for a test and for ⌃Return (Spec 10 §15).
    var menuNow: NSMenu? { makeMenu?() }

    // A tile is dragged onto a cue, or onto a channel's cell (Spec 10 §6, §7).
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .generic] : []
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard abs(point.x - pressedAt.x) + abs(point.y - pressedAt.y) > 5 else { return }
        self.pressedAt = nil
        Dragging.begin(dragPayload, from: self, event: event)
    }

    /// What a drag of the tile carries.
    var dragPayload: DragPayload { .media(tile.id) }

    override func accessibilityPerformPress() -> Bool {
        onClick?(1, NSEvent())
        return true
    }
}

/// Spec 10 §6, "The Media pool panel" — "sits under the grid behind a
/// divider ... the panel has no tabs and is headed "Media"."
@MainActor
final class PoolView: Surface {
    private let model: ShowModel
    var machineRoot: URL?
    private let title = Kit.heading(Strings.text(.poolTitle))
    let search = Kit.search(placeholder: Strings.text(.poolSearch))
    let kind = PickerPopUp()
    let sort = PickerPopUp()
    /// "tile size".
    let size = PickerPopUp()
    let usedInList = FlatButton(Strings.text(.poolUsedInList), style: .bare)
    let replaced = FlatButton(Strings.text(.poolReplaced), style: .bare)
    let importMedia = FlatButton(Strings.text(.poolImport), style: .plain)
    let rail = RowList()
    private let scroll = NSScrollView()
    private let document = Surface()
    private(set) var tiles: [PoolTileView] = []
    /// The window, which opens the file dialogs and the Defaults… panel.
    weak var host: ShowWindowView?
    /// Spec 10 §15 — the keyboard's focus among the tiles: ⌥ with the arrows moves it, ⌥Return or ⌥Space selects the
    /// tile as a click does, and ⌃Return opens its menu, which fires it.
    private(set) lazy var focus: FocusGroup = {
        let group = FocusGroup(owner: document)
        group.entries = { [weak self] in
            (self?.tiles ?? []).map { tile in
                FocusEntry(key: tile.tile.id, view: tile, activate: { [weak tile] in tile?.onClick?(1, NSEvent()) }, menu: { [weak tile] in tile?.menuNow })
            }
        }
        return group
    }()

    override var acceptsFirstResponder: Bool { !tiles.isEmpty }

    override func becomeFirstResponder() -> Bool {
        focus.became(active: true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        focus.became(active: false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !focus.handle(event) { super.keyDown(with: event) }
    }
    /// What the pool says for a few seconds about something tried there (Spec 10 §10).
    let notice = NoticeLabel()
    /// "the selected item's details", under the header's controls.
    let details = Kit.content(Kit.label("", .small))
    /// "The header shows the jobs as the `media` topic reports them, each
    /// file's progress and outcome, and keeps refusals, with their reasons,
    /// until dismissed."
    private(set) var jobs: [ImportRowView] = []
    let moreJobs = Kit.label("", .small)
    let dismissAll = FlatButton(Strings.text(.importDismissAll), style: .bare)
    /// Spec 10 §4 as corrected 2026-12-06 — the header's row (24), 12 from the top; the tiles 12 under it.
    static let headerHeight: CGFloat = Kit.inset + Kit.Height.small
    /// Spec 10 §6, "The divider" — collapsed, the panel "shows the pool's header and one strip of the twenty most
    /// recently used items": this height, 12 over and under the strip.
    static let collapsedHeight: CGFloat = headerHeight + Kit.inset + PoolTileView.size.height + Kit.inset

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        fill = Palette.panel
        search.target = self
        search.action = #selector(searched)
        for (popup, action) in [(kind, #selector(kindPicked)), (sort, #selector(sortPicked)), (size, #selector(sizePicked))] {
            popup.font = AppFonts.font(.secondary)
            popup.isBordered = false
            popup.target = self
            popup.action = action
        }
        for key in [StringKey.poolKindAll, .kindVideo, .kindImage, .kindAudio] { kind.addItem(withTitle: Strings.text(key)) }
        kind.setAccessibilityLabel(Strings.text(.poolKindAll))
        for key in [StringKey.poolSortName, .poolSortDate] { sort.addItem(withTitle: Strings.text(key)) }
        sort.setAccessibilityLabel(Strings.text(.poolSortName))
        for key in [StringKey.poolSizeSmall, .poolSizeMedium, .poolSizeLarge] { size.addItem(withTitle: Strings.text(key)) }
        size.setAccessibilityLabel(Strings.text(.poolSize))
        usedInList.textSize = .small
        replaced.textSize = .small
        usedInList.onPress = { [weak self] in self?.toggleUsed() }
        replaced.onPress = { [weak model] in model?.setPool { $0.replacedOnly.toggle() } }
        // "Import… (⌘I, a file dialog)".
        importMedia.onPress = { [weak self] in self?.host?.importMedia() }
        details.textColor = Palette.dimText
        details.setAccessibilityLabel(Strings.text(.poolDetails))
        notice.maximumNumberOfLines = 1
        notice.lineBreakMode = .byTruncatingTail
        moreJobs.textColor = Palette.dimText
        dismissAll.textSize = .small
        dismissAll.onPress = { [weak model] in model?.imports.dismissAll() }
        // "Files dropped on the pool from outside".
        registerForDraggedTypes([.fileURL])
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        for view in [title, search, kind, sort, size, usedInList, replaced, importMedia, notice, details, moreJobs, dismissAll, rail, scroll] as [NSView] { addSubview(view) }
        refresh()
    }

    // MARK: Files from the Finder (Spec 10 §6, "Importing")

    /// Lands a drag on the pool, as letting go of it would. Says whether the pool took it.
    @discardableResult
    func accept(_ payload: DragPayload) -> Bool {
        let plan = model.planOnPool(payload)
        guard plan != .none else { return false }
        model.landOnPool(plan)
        return true
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let payload = Dragging.payload(from: info.draggingPasteboard) else { return [] }
        let plan = model.planOnPool(payload)
        isMarked = plan.isAccepted
        // Under the lock the files may be let go here, and the pool then says why nothing is imported.
        if case .refused = plan { return .generic }
        return plan.isAccepted ? .copy : []
    }

    private var isMarked = false { didSet { if isMarked != oldValue { needsDisplay = true } } }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { isMarked = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isMarked = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isMarked = false
        guard let payload = Dragging.payload(from: sender.draggingPasteboard) else { return false }
        return accept(payload)
    }

    // MARK: A tile's menu (Spec 10 §6)

    /// "A tile's menu: Fire to Channel N (its drop channel); Fire to… (a
    /// channel); Defaults… ...; Replace with… ...; Reveal in Finder; Delete… (§10)."
    func tileMenu(for id: String, at anchor: NSView?) -> NSMenu {
        MenuBuilder.menu(model.tileMenu(for: id)) { [weak self, weak anchor] entry in
            guard let self else { return }
            switch entry.kind {
            case .fireTo(let channel): self.model.goLive(media: id, on: channel)
            case .defaults: self.host?.showDefaults(of: id, at: anchor ?? self)
            case .replace: self.host?.replace(media: id)
            case .reveal: self.host?.reveal(media: id)
            case .deleteMedia: self.model.deleteMedia(id)
            default: break
            }
        }
    }

    /// The imports the header has room for: what must be read first, then
    /// what is under way, then what ended well.
    private func shownJobs(limit: Int) -> [ImportRow] {
        let rows = model.imports.rows
        let ordered = rows.filter(\.staysUntilDismissed) + rows.filter { !$0.isOver } + rows.filter { $0.isOver && !$0.staysUntilDismissed }
        return Array(ordered.prefix(limit))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func searched() { model.setPool { $0.search = self.search.stringValue } }
    @objc private func kindPicked() {
        let kinds: [ViewSettings.PoolKind] = [.all, .video, .image, .audio]
        model.setPool { $0.kind = kinds[max(0, min(3, self.kind.indexOfSelectedItem))] }
    }
    @objc private func sortPicked() { model.setPool { $0.sort = self.sort.indexOfSelectedItem == 1 ? .dateAdded : .name } }

    private static let sizes: [ViewSettings.TileSize] = [.small, .medium, .large]

    @objc private func sizePicked() {
        let picked = Self.sizes[max(0, min(2, size.indexOfSelectedItem))]
        model.change { $0.poolTileSize = picked }
    }

    /// The size the tiles are drawn at: the header's choice, and the middle one in the collapsed panel's strip.
    private var tileSize: NSSize {
        PoolTileView.size(model.settings.panel == .collapsed ? .medium : model.settings.poolTileSize)
    }

    /// "a "used in this list" filter over the browsed list's references".
    private func toggleUsed() {
        if model.poolFilter.usedIn != nil {
            model.setPool { $0.usedIn = nil }
        } else {
            var ids: Set<String> = []
            for section in model.grid.sections {
                guard let uuid = section.listUuid, let list = model.store.lists[uuid]?.list else { continue }
                for cue in list.cues {
                    for case .channelWrite(let write) in cue.commands.map(\.command) {
                        if case .media(let media) = write.content { ids.insert(media.ref) }
                        if case .slide(let ref, _) = write.content { ids.insert(ref) }
                    }
                }
            }
            model.setPool { $0.usedIn = ids }
        }
    }

    func refresh() {
        let filter = model.poolFilter
        usedInList.isOn = filter.usedIn != nil
        replaced.isOn = filter.replacedOnly
        kind.selectItem(at: [ViewSettings.PoolKind.all, .video, .image, .audio].firstIndex(of: filter.kind) ?? 0)
        sort.selectItem(at: filter.sort == .dateAdded ? 1 : 0)
        size.selectItem(at: Self.sizes.firstIndex(of: model.settings.poolTileSize) ?? 1)
        let collapsed = model.settings.panel == .collapsed
        let cannotImport = model.cannotImport
        importMedia.isEnabled = cannotImport == nil
        importMedia.reason = cannotImport.map(EditWording.reason)
        notice.show(model.notices[.pool])
        // "Single click selects and shows the item's size, duration, codec, sound and alpha, and its defaults, in the header."
        let selected = model.selectedMedia.flatMap { id in model.store.media.first { $0.id == id } }
        details.stringValue = selected.map { ImportWording.details($0) } ?? ""
        details.toolTip = details.stringValue
        details.isHidden = selected == nil || collapsed || !notice.isHidden
        for job in jobs { job.removeFromSuperview() }
        let limit = collapsed ? 1 : 3
        jobs = shownJobs(limit: limit).map { ImportRowView($0, model: model) }
        for job in jobs { addSubview(job) }
        let hidden = model.imports.rows.count - jobs.count
        moreJobs.isHidden = hidden <= 0
        moreJobs.stringValue = hidden > 0 ? Strings.counted(.importMore, hidden) : ""
        dismissAll.isHidden = hidden <= 0 || !model.imports.rows.contains(where: \.isOver)
        // "The folder rail shows the default import folder pinned at the top, then the media root's folders as a tree."
        var rows: [RowView] = []
        var all = RowContent(title: Strings.text(.poolAllMedia), isSelected: filter.folder == nil)
        all.spoken = all.title
        let allRow = RowView(all)
        allRow.onClick = { [weak model] _ in model?.setPool { $0.folder = nil } }
        rows.append(allRow)
        for folder in MediaPool.folders(model.store.media) {
            var content = RowContent(indent: CGFloat(folder.split(separator: "/").count - 1) * 12, title: LibraryTreeName.last(folder), isSelected: filter.folder == folder)
            content.spoken = folder
            let row = RowView(content)
            row.onClick = { [weak model] _ in model?.setPool { $0.folder = folder } }
            // "Folders are the user's ...: the pool makes, renames and moves none, and the rail's menu offers Reveal in Finder."
            row.makeMenu = { [weak self] in
                let menu = NSMenu()
                menu.addItem(ClosureMenuItem(title: Strings.text(.menuReveal)) { self?.host?.reveal(mediaFolder: folder) })
                return menu
            }
            rows.append(row)
        }
        allRow.makeMenu = { [weak self] in
            let menu = NSMenu()
            menu.addItem(ClosureMenuItem(title: Strings.text(.menuReveal)) { self?.host?.reveal(mediaFolder: "") })
            return menu
        }
        rail.set(rows)
        rail.isHidden = collapsed

        // "collapsed, which shows the pool's header and one strip of the twenty most recently used items". Area 20,
        // stage 3 — a tile whose item and selection are as they were stays the same view; only a changed or new one is made.
        let shown = collapsed ? model.recentTiles : model.poolTiles
        var kept: [String: PoolTileView] = [:]
        for view in tiles { kept[view.tile.id] = view }
        tiles = shown.map { tile in
            let selected = tile.id == model.selectedMedia
            if let view = kept.removeValue(forKey: tile.id), view.tile == tile, view.isSelected == selected { return view }
            let view = PoolTileView(tile, isSelected: selected, machineRoot: machineRoot)
            view.onClick = { [weak self, weak view] clicks, event in
                guard let self, let view else { return }
                // "Single click selects ... Double-click writes it live to its drop channel ... There is no single-click firing."
                if clicks >= 2 {
                    if !self.model.goLive(media: tile.id) { self.askChannel(for: tile, at: view, event) }
                } else {
                    self.model.select(media: tile.id)
                }
            }
            view.makeMenu = { [weak self, weak view] in self?.tileMenu(for: tile.id, at: view) }
            return view
        }
        for (_, view) in kept { view.removeFromSuperview() }
        // The tiles stand in the pool's order, for VoiceOver and the keyboard; anything else the document holds after them.
        let placed = Set(tiles.map(ObjectIdentifier.init))
        let ordered: [NSView] = tiles + document.subviews.filter { !placed.contains(ObjectIdentifier($0)) && !($0 is PoolTileView) }
        if !document.subviews.elementsEqual(ordered, by: ===) { document.subviews = ordered }
        focus.place()
        needsLayout = true
    }

    /// "asking for a channel when that is "Ask"".
    private func askChannel(for tile: PoolTile, at view: NSView, _ event: NSEvent) {
        let menu = NSMenu()
        for channel in (model.store.catalog?.channels ?? []).sorted(by: { $0.number < $1.number }) {
            menu.addItem(ClosureMenuItem(title: Strings.text(.stripChannel, channel.number, channel.label)) { [weak model] in
                model?.goLive(media: tile.id, on: channel.number)
            })
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        // Spec 10 §4 as corrected 2026-12-06 — the header's row (24) 12 from the top and sides, every control on its
        // middle; 8 between controls, 12 between groups.
        let pad = Kit.inset, control = Kit.Height.small, rowY = Kit.inset
        let within = Kit.controlGap, group = Kit.rowGap
        let titleWidth = Kit.width(of: title)
        title.frame = NSRect(x: pad, y: rowY + (control - 14) / 2, width: titleWidth, height: 14)
        let importSize = importMedia.fitting
        importMedia.frame = NSRect(x: w - pad - importSize.width, y: rowY, width: importSize.width, height: control)
        var right = importMedia.frame.minX - group
        for button in [replaced, usedInList] {
            let size = button.fitting
            button.frame = NSRect(x: right - size.width, y: rowY, width: size.width, height: control)
            right -= size.width + within
        }
        right += within - group
        size.frame = NSRect(x: right - 92, y: rowY, width: 92, height: control)
        sort.frame = NSRect(x: size.frame.minX - within - 104, y: rowY, width: 104, height: control)
        kind.frame = NSRect(x: sort.frame.minX - within - 72, y: rowY, width: 72, height: control)
        let searchX = title.frame.maxX + group
        search.frame = NSRect(x: searchX, y: rowY, width: max(60, min(220, kind.frame.minX - group - searchX)), height: control)
        // Under the controls: what was tried and couldn't be, or the selected item's details; then the imports.
        var top = Self.headerHeight
        if !notice.isHidden {
            notice.frame = NSRect(x: pad, y: top + within, width: w - 2 * pad, height: 16)
            top += within + 16
        } else if !details.isHidden {
            details.frame = NSRect(x: pad, y: top + within, width: w - 2 * pad, height: 15)
            top += within + 16
        }
        for job in jobs {
            job.frame = NSRect(x: pad, y: top, width: w - 2 * pad, height: ImportRowView.height)
            top += ImportRowView.height
        }
        if !moreJobs.isHidden {
            let allWidth = dismissAll.isHidden ? 0 : dismissAll.fitting.width
            dismissAll.frame = NSRect(x: w - pad - allWidth + dismissAll.wordsInset, y: top + 1, width: allWidth, height: 20)
            moreJobs.frame = NSRect(x: pad, y: top + 3, width: max(0, w - 2 * pad - allWidth), height: 15)
            top += ImportRowView.height
        }
        // The folder rail and the tiles, 12 under the header: the rail's rows 4 in from the panel's edge, their words at
        // 12; the tiles 12 apart, 12 from the panel's far edge.
        let railWidth: CGFloat = rail.isHidden ? 0 : 150
        let railTop = top + pad - 2
        rail.frame = NSRect(x: 0, y: railTop, width: railWidth, height: max(0, bounds.height - railTop))
        scroll.frame = NSRect(x: railWidth, y: top, width: w - railWidth, height: max(0, bounds.height - top))
        let width = scroll.contentSize.width
        let gap = group
        let first: CGFloat = railWidth > 0 ? Kit.Space.tight : pad
        var x = first
        var y: CGFloat = pad
        let each = tileSize
        for tile in tiles {
            if x + each.width > width - pad, x > first {
                x = first
                y += each.height + gap
            }
            tile.frame = NSRect(origin: NSPoint(x: x, y: y), size: each)
            x += each.width + gap
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, y + each.height + pad))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Palette.hairline.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        // Files held over the pool that it would take.
        if isMarked {
            Palette.selection.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            path.lineWidth = 2
            path.stroke()
        }
    }

    // "Double-click toggles collapsed and default."
    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2, convert(event.locationInWindow, from: nil).y < Self.headerHeight else { return }
        model.change { $0.panel = PoolDivider.toggled($0.panel) }
    }
}

/// The last part of a folder's path: its own name.
enum LibraryTreeName {
    static func last(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
}
