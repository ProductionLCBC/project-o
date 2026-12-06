// OAppUI — Spec 10 §7, the right column: the preview, the next row and the tabbed panel.

import AppKit
import IOSurface
import OApp
import OCore

/// A picture the engine drew, shown as it is: the surface is the layer's
/// content, so the app renders nothing of the show itself (ARCHITECTURE.md).
@MainActor
final class SurfaceView: NSView {
    private var shown: IOSurfaceRef?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Palette.well.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Spec 10 §2 — "the engine writes the next frame into the oldest of the
    /// three": each new frame comes in another surface. Read at the display's
    /// pace (`ShowWindowView`), the same surface comes back only while no
    /// newer frame has arrived, so nothing is composited again for it.
    func set(_ surface: IOSurfaceRef?) {
        guard surface !== shown else { return }
        shown = surface
        layer?.contents = surface
    }

    var hasPicture: Bool { shown != nil }
}

/// Spec 10 §7, "The preview" — "shows the selected stack's surface (§2),
/// starting from the thumbnail stack, with a stack picker and the outputs it
/// feeds ("preview only" when none). The multiviewer ... shows every stack
/// instead".
@MainActor
final class PreviewView: Surface {
    private let model: ShowModel
    private let mach: MachLink?
    private var tiles: [(stack: Int, frame: Surface, picture: SurfaceView, label: NSTextField, blackout: NSTextField)] = []
    /// The stack picker: §4's picker button, holding the stack shown and opening a menu of the stacks.
    let picker = FlatButton("", style: .plain)
    let feeds = Kit.content(Kit.label("", .secondary))
    let multiviewer = FlatButton(style: .bare)
    /// What the panel adds to its picture's height: 12 above, 8 between, the picker's row of 24, 12 below (Spec 10 §4).
    static let chrome: CGFloat = Kit.Space.regular + Kit.Space.small + Kit.Height.small + Kit.Space.regular

    init(model: ShowModel, mach: MachLink?) {
        self.model = model
        self.mach = mach
        super.init(frame: .zero)
        picker.textSize = .secondary
        picker.leading = true
        picker.dropMenu = NSMenu()
        feeds.textColor = Palette.dimText
        feeds.alignment = .left
        multiviewer.title = Strings.text(.menuMultiviewer)
        multiviewer.textSize = .secondary
        multiviewer.onPress = { [weak model] in model?.change { $0.multiviewer.toggle() } }
        for view in [picker, feeds, multiviewer] as [NSView] { addSubview(view) }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func picked(_ stack: Int) {
        model.change { $0.previewStack = stack }
    }

    private func outputs(feeding stack: Int) -> [String] {
        model.outputDots.filter { $0.stack == stack }.map { "\($0.number) \($0.label)" }
    }

    /// The picker's items as last made: they are made again only when the stacks change (Area 20: in place).
    private var pickerItems: [(title: String, tag: Int)] = []

    func refresh() {
        let stacks = (model.store.catalog?.stacks ?? []).sorted { $0.number < $1.number }
        let selected = model.previewStack
        let items = stacks.map { (title: Strings.text(.previewStack, $0.number, $0.label), tag: $0.number) }
        if items.map(\.title) != pickerItems.map(\.title) || items.map(\.tag) != pickerItems.map(\.tag) {
            pickerItems = items
            let menu = NSMenu()
            for item in items {
                let stack = item.tag
                let entry = ClosureMenuItem(title: item.title) { [weak self] in self?.picked(stack) }
                entry.tag = stack
                menu.addItem(entry)
            }
            picker.dropMenu = menu
        }
        for entry in picker.dropMenu?.items ?? [] { entry.state = entry.tag == selected ? .on : .off }
        let chosen = items.first { $0.tag == selected }?.title ?? ""
        if picker.title != chosen { picker.title = chosen }
        picker.setAccessibilityLabel(Strings.text(.previewPicker))
        multiviewer.isOn = model.settings.multiviewer
        let feeding = outputs(feeding: selected)
        feeds.stringValue = feeding.isEmpty ? Strings.text(.previewOnly) : Strings.text(.previewFeeds, ListFormatter.localizedString(byJoining: feeding))

        // One tile, or with the multiviewer every stack, "assigned or not, in a grid by stack number (S5)".
        let shown = model.settings.multiviewer ? stacks.map(\.number) : (stacks.contains { $0.number == selected } ? [selected] : [])
        // In place (Area 20, Adam's order of 2026-12-05): each stack keeps its tile, and its picture stays up while the
        // tile's words and marks are brought up to date.
        var kept = Dictionary(tiles.map { ($0.stack, $0) }, uniquingKeysWith: { first, _ in first })
        let placed = tiles.map(\.stack)
        tiles = shown.map { number in
            let tile = kept.removeValue(forKey: number) ?? makeTile(number)
            // "stays outlined in green as the blackout target": green for the selected preview (Spec 10 §4).
            let outline = number == selected ? Palette.outputting : nil
            if tile.frame.outline != outline { tile.frame.outline = outline }
            let stack = stacks.first { $0.number == number }
            let feeding = outputs(feeding: number)
            let name = Strings.text(.previewStack, number, stack?.label ?? "")
            let words = model.settings.multiviewer ? "\(name) · \(feeding.isEmpty ? Strings.text(.previewOnly) : ListFormatter.localizedString(byJoining: feeding))" : ""
            if tile.label.stringValue != words { tile.label.stringValue = words }
            // "a blacked-out stack's tile is dimmed and labeled "Blackout"".
            let isBlack = model.store.stacks[number]?.blackout ?? false
            tile.blackout.isHidden = !isBlack
            tile.picture.alphaValue = isBlack ? 0.35 : 1
            tile.frame.setAccessibilityLabel(Strings.text(.previewLabel, number, stack?.label ?? "") + (isBlack ? ", " + Strings.text(.previewBlackout) : ""))
            return tile
        }
        for tile in kept.values { tile.frame.removeFromSuperview() }
        // The tiles in stack order among the preview's views, which is VoiceOver's order too.
        let frames = tiles.map(\.frame) as [NSView]
        let ordered = subviews.filter { view in !frames.contains { $0 === view } } + frames
        if !subviews.elementsEqual(ordered, by: ===) { subviews = ordered }
        if placed != shown || multiviewerPlaced != model.settings.multiviewer {
            multiviewerPlaced = model.settings.multiviewer
            needsLayout = true
        }
        draw()
    }

    /// Whether the tiles were last placed for the multiviewer, whose tiles carry a label line.
    private var multiviewerPlaced: Bool?

    private func makeTile(_ number: Int) -> (stack: Int, frame: Surface, picture: SurfaceView, label: NSTextField, blackout: NSTextField) {
        let frame = Surface()
        frame.radius = Kit.Corner.regular
        frame.fill = Palette.picture
        frame.outlineWidth = 2
        let picture = SurfaceView()
        let label = Kit.label("", .small, color: Palette.dimText)
        Kit.content(label)
        let blackout = Kit.label(Strings.text(.previewBlackout), .secondary, weight: .semibold, color: Palette.browsing)
        blackout.alignment = .center
        frame.addSubview(picture)
        frame.addSubview(label)
        frame.addSubview(blackout)
        frame.setAccessibilityElement(true)
        frame.setAccessibilityRole(.image)
        return (number, frame, picture, label, blackout)
    }

    /// Shows each tile's newest surface; called at the display's pace.
    func draw() {
        for tile in tiles { tile.picture.set(mach?.preview(stack: tile.stack)) }
    }

    /// "one column for one stack, two for up to four, three for up to nine, four beyond that".
    static func columns(for stacks: Int) -> Int {
        switch stacks {
        case ...1: return 1
        case ...4: return 2
        case ...9: return 3
        default: return 4
        }
    }

    override func layout() {
        super.layout()
        // Spec 10 §4 — the panel holds its content 12 from its edge.
        let pad = Kit.Space.regular
        let w = bounds.width - 2 * pad
        let captionY = bounds.height - pad - Kit.Height.small
        let columns = Self.columns(for: tiles.count)
        let gap = Kit.Space.small
        let tileWidth = (w - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let rows = max(1, Int(ceil(Double(tiles.count) / Double(columns))))
        let tileHeight = min(tileWidth * 9 / 16 + (model.settings.multiviewer ? 16 : 0), (captionY - Kit.Space.small - pad - gap * CGFloat(rows - 1)) / CGFloat(rows))
        for (index, tile) in tiles.enumerated() {
            let (row, column) = (index / columns, index % columns)
            tile.frame.frame = NSRect(x: pad + CGFloat(column) * (tileWidth + gap), y: pad + CGFloat(row) * (tileHeight + gap), width: tileWidth, height: tileHeight)
            let labelHeight: CGFloat = model.settings.multiviewer ? 16 : 0
            tile.picture.frame = NSRect(x: 3, y: 3, width: tileWidth - 6, height: tileHeight - 6 - labelHeight)
            tile.label.frame = NSRect(x: 6, y: tileHeight - 17, width: tileWidth - 12, height: 14)
            tile.blackout.frame = NSRect(x: 0, y: tile.picture.frame.midY - 8, width: tileWidth, height: 16)
        }
        let button = multiviewer.fitting
        let control = Kit.Height.small
        // Multiviewer is borderless: placed by its words, which end at the picture's edge (Spec 10 §4 as corrected).
        multiviewer.frame = NSRect(x: pad + w - button.width + multiviewer.wordsInset, y: captionY, width: button.width, height: control)
        picker.frame = NSRect(x: pad, y: captionY, width: min(max(picker.fitting.width, 120), w * 0.5), height: control)
        feeds.frame = NSRect(x: picker.frame.maxX + Kit.controlGap, y: captionY + (control - 16) / 2,
                             width: max(0, multiviewer.frame.minX + multiviewer.wordsInset - picker.frame.maxX - 2 * Kit.controlGap), height: 16)
    }

    override func mouseDown(with event: NSEvent) {
        // "a click on a tile selects that stack".
        let point = convert(event.locationInWindow, from: nil)
        if let tile = tiles.first(where: { $0.frame.frame.contains(point) }) {
            let stack = tile.stack
            model.change { $0.previewStack = stack }
        }
    }

    var shownStacks: [Int] { tiles.map(\.stack) }
}

/// Spec 10 §7, "The next row" — "Last (`previous`), a large Next (`next`) and the go-to field"; as corrected 2026-12-05
/// (Area 22): "Last, Next and Hold are §4's large buttons, Next a strong one"; and 2026-12-06, on Adam's word ("have it
/// fill the space and then hold splits it"; "the border around next above and below is not at all even"): "the row is
/// two rows, 12 points from every edge of the panel. On the first, Last, then Next filling the rest of the row; Hold,
/// while it shows, takes half of Next's room. On the second, under Last and one width with it, the go-to field, and
/// beside it, under Next, the line that says why nothing happened or shows the title while digits wait".
@MainActor
final class NextRowView: Surface, NSTextFieldDelegate {
    private let model: ShowModel
    private let keys: KeysModel
    let last = FlatButton(Strings.text(.nextLast), style: .plain)
    let next = FlatButton(Strings.text(.nextNext), style: .strong)
    let hold = FlatButton(Strings.text(.nextHold), style: .amber)
    let goTo = ShowField(kind: .goTo)
    let line = Kit.content(Kit.label("", .secondary))
    /// 12, the buttons 40, 8, the go-to field and its line 28, 12.
    static let height: CGFloat = Kit.inset + Kit.Height.large + Kit.controlGap + Kit.Height.regular + Kit.inset
    /// The first column, Last over the go-to field: one width for both, so Next and the line start on one edge.
    static let firstColumn: CGFloat = 92

    init(model: ShowModel, keys: KeysModel) {
        self.model = model
        self.keys = keys
        super.init(frame: .zero)
        goTo.onEscape = { [weak self] in self?.refresh() }
        for button in [last, next, hold] { button.textSize = .title }
        last.onPress = { [weak model] in model?.send(Actions.previous()) }
        next.onPress = { [weak model] in model?.send(Actions.next()) }
        hold.onPress = { [weak model] in model?.send(Actions.hold()) }
        goTo.placeholderString = Strings.text(.nextGoto)
        Kit.dressField(goTo, digits: .tabular)
        goTo.alignment = .center
        goTo.delegate = self
        goTo.target = self
        goTo.action = #selector(went)
        goTo.setAccessibilityLabel(Strings.text(.nextGoto))
        // One line, kept for it: a long list title in it may end in an ellipsis (it is the library's words).
        line.maximumNumberOfLines = 1
        for view in [last, next, hold, goTo, line] as [NSView] { addSubview(view) }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func refresh() {
        let row = model.nextRow
        let reason = ShowWording.unavailable(row.unavailable) ?? Strings.text(.whyNothingLive)
        next.isEnabled = row.nextEnabled
        next.reason = reason
        last.isEnabled = row.lastEnabled
        last.reason = reason
        goTo.isEnabled = row.goToEnabled
        goTo.toolTip = row.goToEnabled ? nil : reason
        // Spec 10 §9, "Digit entry" — "an unbound digit key ... goes into the go-to field": the digits waiting
        // show there while the cursor is elsewhere, and leave it when they fire, time out or are cleared.
        if goTo.currentEditor() == nil, goTo.stringValue != keys.digits.digits, showsWaitingDigits || keys.digits.isWaiting {
            goTo.stringValue = keys.digits.digits
        }
        showsWaitingDigits = goTo.currentEditor() == nil && keys.digits.isWaiting
        hold.isHidden = !row.showsHold
        // "the row says why for three seconds"; else, "while digits wait, it shows the live list's title".
        if let why = model.why {
            line.stringValue = ShowWording.why(why)
            line.textColor = Palette.browsing
        } else if !goTo.stringValue.isEmpty {
            line.stringValue = row.goToTitle
            line.textColor = Palette.dimText
        } else {
            line.stringValue = ""
        }
        needsLayout = true
    }

    /// Digits only (Area 13 reading).
    func controlTextDidChange(_ notification: Notification) {
        let digits = goTo.stringValue.filter(\.isNumber)
        if digits != goTo.stringValue { goTo.stringValue = digits }
        refresh()
    }

    /// Whether the field is showing digits typed with no field focused, which the keys' model holds.
    private var showsWaitingDigits = false

    @objc private func went() {
        // "fires `cue N` in the live list on Return"; Return on an empty field does nothing.
        if let number = Int(goTo.stringValue), number > 0 { model.send(Actions.goTo(cue: number)) }
        goTo.stringValue = ""
        // "A single-line field that acts on Return ... hands the focus back to the window when it acts".
        goTo.handKeysBack()
        refresh()
    }

    /// Escape, should the field be given it: what the key tap does first for every field of the window's (Spec 10 §9).
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        goTo.escape()
        return true
    }

    /// Types a cue number and presses Return, as the operator would.
    func go(to number: String) {
        goTo.stringValue = number
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        went()
    }

    override func layout() {
        super.layout()
        let pad = Kit.inset
        let gap = Kit.controlGap
        let right = bounds.width - pad
        let large = Kit.Height.large
        let column = max(Self.firstColumn, last.fitting.width)
        // The first row: Last, then Next to the far edge; Hold, while it shows, takes half of that room.
        last.frame = NSRect(x: pad, y: pad, width: column, height: large)
        let room = max(0, right - last.frame.maxX - gap)
        let half = floor((room - gap) / 2)
        hold.frame = NSRect(x: right - half, y: pad, width: half, height: large)
        next.frame = NSRect(x: last.frame.maxX + gap, y: pad, width: hold.isHidden ? room : half, height: large)
        // The second row: the go-to field under Last, the line beside it under Next, on the field's middle.
        let second = pad + large + gap
        goTo.frame = NSRect(x: pad, y: second, width: column, height: Kit.Height.regular)
        line.frame = NSRect(x: goTo.frame.maxX + gap, y: second + (Kit.Height.regular - 16) / 2, width: max(0, right - goTo.frame.maxX - gap), height: 16)
    }
}

/// Spec 10 §7, "The tabbed panel" — "four tabs and collapses to its tab bar with its – button (+ opens it again)";
/// as corrected 2026-12-05 (Area 22): "Its tab bar is §4's segmented control. Open, it keeps one height for every tab
/// and every state of the Transport tab ... A tab taller than the panel scrolls inside it."
@MainActor
final class TabsView: Surface {
    enum Tab: Int, CaseIterable {
        case transport, clears, macros, popups
    }

    private let model: ShowModel
    private(set) var tab = Tab.clears
    /// The tab bar: §4's segmented control.
    let bar = SegmentedView([Strings.text(.tabTransport), Strings.text(.tabClears), Strings.text(.tabMacros), Strings.text(.tabPopups)])
    let collapse = FlatButton(style: .bare)
    /// What a tab shows, in a scroll view the panel's height holds.
    private let scroller = NSScrollView()
    private let content = Surface()
    /// The controls of the tab shown, for a test to press and read.
    private(set) var controls: [FlatButton] = []
    private(set) var labels: [NSTextField] = []
    private var drafts: [Int: String] = [:]
    private var clearAfter: [Int: Int?] = [:]
    /// Spec 10 §7 — a macro tile's Edit: "edit mode's macro editor, which also makes, renames and removes macros, Spec 11 §9".
    var onEditMacro: ((Int) -> Void)?
    private var durations: [Int: String] = [:]
    private var counting: [Int: Bool] = [:]
    /// The popup and timer rows' draft fields, kept from one drawing to the next by row ("popup 2", "timer 1"), so
    /// the one being typed in keeps the caret while the engine talks: "a text field that no event changes" (Spec 10
    /// §7; Adam's try of 2026-11-29 found it lost every second while a timer ran).
    private var draftFields: [String: DraftField] = [:]
    private var draftsDrawn: Set<String> = []
    /// Spec 10 §7 as corrected 2026-11-30 — the Transport tab, "made once and updated in place ..., so a press is never
    /// lost to a redraw": it stays on the panel, hidden under the other tabs.
    let transport: TransportView
    /// Spec 10 §4 and §7 as corrected 2026-12-06 — the tab bar, a regular segmented control 12 from the panel's top and
    /// sides: where what the tab shows begins, its own first row 12 under the bar.
    static let barHeight = Kit.inset + Kit.Height.regular
    /// Folded to its bar: 12 over it and 12 under it.
    static var collapsedHeight: CGFloat { barHeight + Kit.inset }
    /// A row of Clears or Macros tiles.
    static let tileHeight: CGFloat = 56
    /// Spec 10 §7 as corrected — "it starts at the Transport tab's height with one channel".
    static var defaultHeight: CGFloat { barHeight + TransportView.oneChannelHeight }
    /// Spec 10 §7 as corrected — the divider drags "from the tab bar and two rows of tiles".
    static var leastHeight: CGFloat { barHeight + 2 * Kit.Space.regular + 2 * tileHeight + Kit.Space.small }
    /// Folded to its bar, or open; drawn again when it changes. The window draws the tab again on every change the
    /// right column hears (`ShowWindowView.refresh`): the Transport tab follows the selection that way, and the draft
    /// fields stay (`draftField`).
    var isCollapsed = false { didSet { if isCollapsed != oldValue { refresh() } } }

    init(model: ShowModel) {
        self.model = model
        transport = TransportView(model: model)
        super.init(frame: .zero)
        fill = Palette.panel
        radius = Kit.Corner.regular
        content.addSubview(transport)
        bar.fills = true
        bar.setAccessibilityLabel(Strings.text(.tabsLabel))
        bar.onSelect = { [weak self] index in self?.show(Tab(rawValue: index) ?? .clears) }
        addSubview(bar)
        collapse.textSize = .body
        collapse.onPress = { [weak model] in model?.change { $0.tabbedPanelCollapsed.toggle() } }
        addSubview(collapse)
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.borderType = .noBorder
        scroller.documentView = content
        addSubview(scroller)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ tab: Tab) {
        self.tab = tab
        refresh()
    }

    /// The height the panel takes in a column `available` points high: its bar alone when collapsed, else the one height
    /// the divider set (Spec 10 §7 as corrected), held between the least and what leaves the strip its own least.
    func height(available: CGFloat) -> CGFloat {
        if isCollapsed { return Self.collapsedHeight }
        let wanted = model.settings.tabsHeight.map { CGFloat($0) } ?? Self.defaultHeight
        return max(Self.leastHeight, min(wanted, available - StripView.leastHeight))
    }

    /// The height of what the tab shown holds, which may run past the panel and scroll.
    var contentHeight: CGFloat {
        if isCollapsed { return 0 }
        let pad = Kit.Space.regular
        switch tab {
        case .transport: return transport.wantedHeight
        case .clears: return Self.tilesHeight(model.clearsTiles.count)
        case .macros: return Self.tilesHeight(max(1, model.store.catalog?.macros.count ?? 0))
        case .popups:
            let settings = model.store.catalog?.settings
            // A labeled slot's label takes a line of its own above its row; the timers have a heading.
            let labeled = ((settings?.popupSlots ?? []) + (settings?.timerSlots ?? [])).filter { !$0.label.isEmpty }.count
            let timers = settings?.timers ?? 0
            return 2 * pad + CGFloat((settings?.popups ?? 0) + timers) * Self.rowHeight + CGFloat(labeled) * 16 + (timers > 0 ? 24 : 0)
        }
    }

    /// Whether the tab shown runs past the panel, and scrolls inside it.
    var scrolls: Bool { contentHeight > bounds.height - Self.barHeight + 0.5 }

    /// A popup or timer row: small controls in a row 36 points high.
    static let rowHeight: CGFloat = 36

    private static func tilesHeight(_ count: Int) -> CGFloat {
        let rows = CGFloat((count + 2) / 3)
        return 2 * Kit.Space.regular + rows * tileHeight + max(0, rows - 1) * Kit.Space.small
    }

    /// Draws the panel again, keeping the keyboard's focus on the control it was on (Spec 10 §15). While one of the
    /// tab's buttons is held the panel stays as it is, and the next tick after the press draws it (`redrawIfWaiting`).
    func refresh() {
        if content.holdsPress {
            redrawWaiting = true
            return
        }
        FocusKeeper.keeping(in: self) { redraw() }
    }

    /// A redraw asked for while a button was held, to make once it is let go.
    private var redrawWaiting = false

    /// From the window's clock: the redraw that waited for a press, now that it is over.
    func redrawIfWaiting() {
        guard redrawWaiting, !content.holdsPress else { return }
        redrawWaiting = false
        refresh()
    }

    private func redraw() {
        bar.selected = isCollapsed ? nil : tab.rawValue
        collapse.title = isCollapsed ? "+" : "–"
        collapse.setAccessibilityLabel(Strings.text(isCollapsed ? .tabExpand : .tabCollapse))
        // The draft fields stay where they are: taking one off the window would end its typing. The Transport tab
        // stays too, its controls updated in place.
        for view in content.subviews where !(view is DraftField) && view !== transport { view.removeFromSuperview() }
        controls = []
        labels = []
        draftsDrawn = []
        // The popups' clear-after menus went with their rows: their targets go too (Area 20: one was kept per slot at
        // every redraw, and never let go).
        targets = []
        scroller.isHidden = isCollapsed
        transport.isHidden = isCollapsed || tab != .transport
        if !isCollapsed {
            switch tab {
            case .transport: refreshTransport()
            case .clears: buildClears()
            case .macros: buildMacros()
            case .popups: buildPopups()
            }
        }
        // A row no longer drawn (another tab, or a slot removed) takes its field away.
        for (key, field) in draftFields where !draftsDrawn.contains(key) {
            field.removeFromSuperview()
            draftFields[key] = nil
        }
        needsLayout = true
    }

    /// Row `key`'s draft field: the one already there, else a new one, on the panel at `frame`.
    private func draftField(_ key: String, text: String, label: String, frame: NSRect, changed: @escaping (String) -> Void) -> DraftField {
        draftsDrawn.insert(key)
        let field = draftFields[key] ?? DraftField(text: text, label: label, changed: changed)
        draftFields[key] = field
        field.placeholderString = label
        field.setAccessibilityLabel(label)
        field.frame = frame
        if field.superview !== content { content.addSubview(field) }
        return field
    }

    private func button(_ title: String, style: FlatButton.Style = .plain, frame: NSRect, _ sending: @escaping () -> Sending?) -> FlatButton {
        let button = FlatButton(title, style: style)
        button.frame = frame
        let away = model.store.cannotSend
        button.isEnabled = away == nil
        button.reason = ShowWording.unavailable(away)
        button.onPress = { [weak model] in
            if let sending = sending() { model?.send(sending) }
        }
        content.addSubview(button)
        controls.append(button)
        return button
    }

    private func text(_ string: String, frame: NSRect, color: NSColor? = nil, mono: Bool = false) -> NSTextField {
        // These hold what the engine reported (a popup's text, a timer's value) beside the app's own words.
        let label = Kit.content(Kit.label(string, .secondary, color: color ?? Palette.dimText, digits: mono ? .tabular : .proportional))
        label.frame = frame
        content.addSubview(label)
        labels.append(label)
        return label
    }

    private var contentWidth: CGFloat { max(200, bounds.width - 2 * Kit.Space.regular) }

    // "Transport, for the selected channels."
    /// Spec 10 §7 as corrected 2026-11-30 — the Transport tab takes what the model says now, in place: from the
    /// window's clock and the display's refresh as well as from changes, its controls never made again.
    func refreshTransport() {
        guard tab == .transport, !isCollapsed else { return }
        transport.update()
        controls = transport.shownControls
        labels = transport.shownLabels
        transport.frame = NSRect(x: 0, y: 0, width: contentWidth, height: transport.wantedHeight)
        needsLayout = true
    }

    // "Clears: tiles that each send one command (choice U-4)".
    private func buildClears() {
        for (index, tile) in model.clearsTiles.enumerated() {
            let made = button(ShowWording.tile(tile.kind), frame: tileFrame(index)) { tile.sending }
            made.lit = tile.lit
            made.textSize = .body
            if !tile.isEnabled {
                made.isEnabled = false
                made.reason = ShowWording.unavailable(model.store.cannotSend)
            }
            made.setAccessibilityValue(tile.lit == .all ? "on" : (tile.lit == .some ? "mixed" : "off"))
            made.menu = clearsMenu(tile)
        }
    }

    /// Spec 10 §7 as corrected 2026-11-28 — "A tile's menu offers Bind a Key…, which opens Settings ▸ Key bindings
    /// with a new row for the tile's command; on Clear Popups it is disabled with the reason, "A key sends one
    /// command, and this clears each popup with its own", since a binding holds one command."
    func clearsMenu(_ tile: ClearsTile) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let command = tile.kind == .clearPopups ? nil : tile.sending.commands.first
        let bind = ClosureMenuItem(title: Strings.text(.editMacroBindKey)) { if let command { SettingsEntry.bind?(command) } }
        if command == nil {
            bind.isEnabled = false
            bind.toolTip = Strings.text(.clearsBindOneCommand)
        } else if let cannot = model.cannotEditMachine {
            bind.isEnabled = false
            bind.toolTip = UnavailableWording.sentence(for: cannot)
        }
        menu.addItem(bind)
        return menu
    }

    /// Tile `index` of three to a row (Spec 10 §4: tiles 6-point corners, 8 apart, 12 in from the panel's edge).
    private func tileFrame(_ index: Int) -> NSRect {
        let third = (contentWidth - 2 * Kit.Space.small) / 3
        return NSRect(x: CGFloat(index % 3) * (third + Kit.Space.small), y: Kit.Space.regular + CGFloat(index / 3) * (Self.tileHeight + Kit.Space.small),
                      width: third, height: Self.tileHeight)
    }

    // "Macros: the macros of both roots by number, each a tile with its label and color".
    private func buildMacros() {
        let w = contentWidth
        let macros = model.store.catalog?.macros ?? []
        guard !macros.isEmpty else {
            let label = text(Strings.text(.macrosNone), frame: NSRect(x: 0, y: 30, width: w, height: 16), color: Palette.dimText)
            label.alignment = .center
            return
        }
        for (index, macro) in macros.enumerated() {
            let frame = tileFrame(index)
            let title = macro.tileLabel.isEmpty ? (macro.label.isEmpty ? "\(macro.number)" : macro.label) : macro.tileLabel
            let made = button(title, frame: frame) { Actions.macro(macro.number) }
            made.textSize = .body
            made.setAccessibilityLabel(Strings.text(.macrosTile, macro.number, macro.label))
            made.menu = macroMenu(macro.number)
            // The macro's own color, as a stripe at the tile's left edge, as a cue's section color stands at its cell's.
            let stripe = Surface(frame: NSRect(x: frame.minX, y: frame.minY + Kit.Space.small, width: 3, height: frame.height - 2 * Kit.Space.small))
            stripe.radius = 1.5
            stripe.fill = Palette.content(red: Double(macro.color.r), green: Double(macro.color.g), blue: Double(macro.color.b))
            content.addSubview(stripe)
        }
    }

    /// Spec 10 §7 — "A tile's menu: Run; Bind a Key… (Settings ▸ Key bindings
    /// with a new row for it); Edit (edit mode's macro editor ...)". Bind a
    /// Key… is Area 17's, refused under the lock as every edit is (Spec 10
    /// §12); Edit is disabled under the lock with the reason (Spec 11 §2).
    func macroMenu(_ number: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let run = ClosureMenuItem(title: Strings.text(.editMacroRun)) { [weak model] in model?.send(Actions.macro(number)) }
        run.isEnabled = model.store.cannotSend == nil
        menu.addItem(run)
        let bind = ClosureMenuItem(title: Strings.text(.editMacroBindKey)) { SettingsEntry.bind?(.macro(number)) }
        let cannotBind = model.cannotEditMachine
        bind.isEnabled = cannotBind == nil
        bind.toolTip = cannotBind.map(UnavailableWording.sentence)
        menu.addItem(bind)
        let edit = ClosureMenuItem(title: Strings.text(.editMacroEdit)) { [weak self] in self?.onEditMacro?(number) }
        let cannot = model.editing.cannotOpen
        edit.isEnabled = cannot == nil
        edit.toolTip = cannot.map(UnavailableWording.sentence)
        menu.addItem(edit)
        return menu
    }

    // "Popups, one row per popup slot ... Below, the timers (P9): one row per timer slot".
    /// Each row 36 points high, its controls §4's small ones (Area 22).
    private func buildPopups() {
        let w = contentWidth
        let settings = model.store.catalog?.settings
        let small = Kit.Height.small
        let gap = Kit.Space.tight
        var y = Kit.Space.regular
        func row(_ top: CGFloat) -> CGFloat { top + (Self.rowHeight - small) / 2 }
        for slot in stride(from: 1, through: settings?.popups ?? 0, by: 1) {
            let status = model.store.popups[slot]
            // Spec 10 §7 as corrected 2026-11-29 — "its number and its label".
            y = labelLine(SlotWording.label(settings?.popupSlots, slot), at: y, width: w)
            let r = row(y)
            _ = text("\(slot)", frame: NSRect(x: 0, y: r + 4, width: 14, height: 16), mono: true)
            // "the slot's current text, read-only on one line with the time left on its clear-after".
            var current = status?.isSet == true ? (status?.text ?? "") : Strings.text(.popupEmpty)
            if let left = status?.clearInMs, left > 0, let at = model.store.popupAt[slot] {
                current += "  " + TimeText.clock(ms: max(0, left - Int((model.now - at) * 1000)), roundUp: true)
            }
            let shown = text(current, frame: NSRect(x: 18, y: r + 4, width: w * 0.24, height: 16), color: status?.isSet == true ? Palette.text : Palette.dimText)
            shown.setAccessibilityLabel(SlotWording.popup(slot, settings: settings) + ": " + current)
            // "then the operator's draft in a text field that no event changes"; then the clear-after, a picker button.
            let after = FlatButton(ShowWording.clearAfter(clearAfter[slot] ?? nil), style: .plain)
            after.textSize = .secondary
            after.leading = true
            let afterWidth = max(64, after.fitting.width)
            let send = FlatButton(Strings.text(.popupSend), style: .plain)
            send.textSize = .secondary
            let clear = FlatButton(Strings.text(.transportClear), style: .plain)
            clear.textSize = .secondary
            let buttons = afterWidth + send.fitting.width + clear.fitting.width + 3 * gap
            let fieldX = 18 + w * 0.24 + gap
            let field = draftField("popup \(slot)", text: drafts[slot] ?? "", label: Strings.text(.popupDraft, slot),
                                   frame: NSRect(x: fieldX, y: r, width: max(40, w - fieldX - buttons - gap), height: small)) { [weak self] in self?.drafts[slot] = $0 }
            after.frame = NSRect(x: field.frame.maxX + gap, y: r, width: afterWidth, height: small)
            after.setAccessibilityLabel(Strings.text(.popupClearAfter))
            let menu = NSMenu()
            for choice in PopupClearAfter.choices {
                let item = ClosureMenuItem(title: ShowWording.clearAfter(choice)) { [weak self, weak after] in
                    self?.clearAfter[slot] = choice
                    after?.title = ShowWording.clearAfter(choice)
                }
                item.state = choice == (clearAfter[slot] ?? nil) ? .on : .off
                menu.addItem(item)
            }
            after.dropMenu = menu
            content.addSubview(after)
            send.frame = NSRect(x: after.frame.maxX + gap, y: r, width: send.fitting.width, height: small)
            let sendMade = button(send.title, frame: send.frame) { [weak self] in
                guard let self, let draft = self.drafts[slot], !draft.isEmpty else { return nil }
                // "Send empties the draft and hands the focus back to the window (§9)."
                self.drafts[slot] = ""
                field.stringValue = ""
                field.handKeysBack()
                return Actions.popupSend(slot: slot, text: draft, clearAfterSeconds: self.clearAfter[slot] ?? nil)
            }
            sendMade.textSize = .secondary
            field.onReturn = { [weak sendMade] in sendMade?.press() }
            let clearMade = button(clear.title, frame: NSRect(x: sendMade.frame.maxX + gap, y: r, width: clear.fitting.width, height: small)) { Actions.popupClear(slot: slot) }
            clearMade.textSize = .secondary
            y += Self.rowHeight
        }
        let timers = settings?.timers ?? 0
        if timers > 0 {
            let heading = Kit.heading(Strings.text(.timersHeading))
            heading.frame = NSRect(x: 0, y: y + 6, width: w, height: 16)
            content.addSubview(heading)
            labels.append(heading)
            y += 24
        }
        for slot in stride(from: 1, through: timers, by: 1) {
            let status = model.store.timers[slot]
            y = labelLine(SlotWording.label(settings?.timerSlots, slot), at: y, width: w)
            let r = row(y)
            _ = text("\(slot)", frame: NSRect(x: 0, y: r + 4, width: 14, height: 16), mono: true)
            let value = text(status?.text ?? "", frame: NSRect(x: 18, y: r + 4, width: 56, height: 16), color: Palette.text, mono: true)
            value.setAccessibilityLabel(SlotWording.timer(slot, settings: settings) + ": " + (status?.text ?? ""))
            let up = counting[slot] ?? (status?.direction == "up")
            let running = status?.isRunning ?? false
            let direction = SegmentedView([Strings.text(.timerDown), Strings.text(.timerUp)], small: true)
            direction.selected = up ? 1 : 0
            direction.setAccessibilityLabel(Strings.text(.timerDirection, slot))
            direction.onSelect = { [weak self] index in
                self?.counting[slot] = index == 1
                self?.refresh()
            }
            let setWidth = FlatButton(Strings.text(.timerSet)).fitting.width
            let startTitle = Strings.text(running ? .transportPause : .timerStart)
            let startWidth = max(FlatButton(Strings.text(.timerStart)).fitting.width, FlatButton(Strings.text(.transportPause)).fitting.width)
            let resetWidth = FlatButton(Strings.text(.timerReset)).fitting.width
            let tail = direction.fitting.width + setWidth + startWidth + resetWidth + 4 * gap
            // "a duration field that no event changes".
            let field = draftField("timer \(slot)", text: durations[slot] ?? "", label: Strings.text(.timerDuration, slot),
                                   frame: NSRect(x: 78, y: r, width: max(40, w - 78 - tail), height: small)) { [weak self] in self?.durations[slot] = $0 }
            direction.frame = NSRect(x: field.frame.maxX + gap, y: r, width: direction.fitting.width, height: small)
            content.addSubview(direction)
            // "Set (`timer N set DURATION [up]`)": the grammar's spellings (Area 13 reading).
            let set = button(Strings.text(.timerSet), frame: NSRect(x: direction.frame.maxX + gap, y: r, width: setWidth, height: small)) { [weak self] in
                guard let self, let ms = DurationText.ms(self.durations[slot] ?? "") else { return nil }
                // Spec 10 §9 — "A single-line field that acts on Return (... a popup or timer row ...) hands the focus back".
                field.handKeysBack()
                return Actions.timerSet(slot: slot, ms: ms, up: up)
            }
            set.textSize = .secondary
            // Return in the duration field is Set (Area 13 reading: the row's field acts as its first button does).
            field.onReturn = { [weak set] in set?.press() }
            let start = button(startTitle, frame: NSRect(x: set.frame.maxX + gap, y: r, width: startWidth, height: small)) {
                running ? Actions.timerPause(slot: slot) : Actions.timerStart(slot: slot)
            }
            start.textSize = .secondary
            let reset = button(Strings.text(.timerReset), frame: NSRect(x: start.frame.maxX + gap, y: r, width: resetWidth, height: small)) { Actions.timerReset(slot: slot) }
            reset.textSize = .secondary
            y += Self.rowHeight
        }
    }

    /// A slot's label on a line above its row, when it has one; the row's place below it.
    private func labelLine(_ label: String, at y: CGFloat, width: CGFloat) -> CGFloat {
        guard !label.isEmpty else { return y }
        let line = text(label, frame: NSRect(x: 0, y: y, width: width, height: 15), color: Palette.dimText)
        line.font = AppFonts.font(.small, .medium)
        return y + 16
    }

    private var targets: [ClosureTarget] = []
    /// How many menu targets the panel holds, for the test that proves a redraw lets the old ones go.
    var keptTargets: Int { targets.count }

    override func layout() {
        super.layout()
        let w = bounds.width
        let control = Kit.Height.regular
        // Spec 10 §4 as corrected 2026-12-06 — 12 from the panel's top and sides; the – button on the bar's middle.
        collapse.frame = NSRect(x: w - Kit.inset - control, y: Kit.inset, width: control, height: control)
        bar.frame = NSRect(x: Kit.inset, y: Kit.inset, width: max(0, collapse.frame.minX - Kit.controlGap - Kit.inset), height: control)
        // The panel's one height holds a scroll view; what the tab shows is as tall as it is, scrolling past the panel.
        scroller.frame = NSRect(x: 0, y: Self.barHeight, width: w, height: max(0, bounds.height - Self.barHeight))
        let page = NSRect(x: 0, y: 0, width: w, height: max(scroller.frame.height, contentHeight))
        if content.frame != page { content.frame = page }
        // What the tab shows is laid out from its own left edge, 12 points in from the panel's (Spec 10 §4).
        if content.bounds.origin.x != -Kit.Space.regular { content.setBoundsOrigin(NSPoint(x: -Kit.Space.regular, y: 0)) }
    }
}

/// A thin bar that shows how far something has run, with no way to move it: a strip cell's transition bar (Spec 10 §7).
@MainActor
final class ProgressBar: NSView {
    var fraction = 0.0 { didSet { needsDisplay = true } }
    var color = Palette.selection { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.strong.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        color.setFill()
        let width = bounds.width * CGFloat(min(1, max(0, fraction)))
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: bounds.height), xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

/// A text field that holds the operator's draft: "a text field that no event changes" (Spec 10 §7).
@MainActor
final class DraftField: ShowField, NSTextFieldDelegate {
    private let changed: (String) -> Void
    var onReturn: (() -> Void)?

    init(text: String, label: String, changed: @escaping (String) -> Void) {
        self.changed = changed
        // Spec 10 §9 — a popup or timer row's field: Return acts, and Escape "leaves the field and keeps the text".
        super.init(kind: .row)
        stringValue = text
        placeholderString = label
        Kit.dressField(self)
        setAccessibilityLabel(label)
        delegate = self
        target = self
        action = #selector(returned)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ notification: Notification) {
        changed(stringValue)
    }

    @objc private func returned() {
        changed(stringValue)
        onReturn?()
    }

    /// Types into it, as the operator would.
    func type(_ text: String) {
        stringValue = text
        changed(text)
    }
}

/// A target for a control that runs a closure.
@MainActor
final class ClosureTarget: NSObject {
    private let run: () -> Void

    init(_ run: @escaping () -> Void) {
        self.run = run
    }

    @objc func fire() {
        run()
    }
}
