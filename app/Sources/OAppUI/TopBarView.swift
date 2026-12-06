// OAppUI — Spec 10 §8, the top bar.

import AppKit
import OApp
import OCore

/// Spec 10 §8 — "Status, with a few buttons, the same in show and edit
/// mode ... The buttons are Show and Edit, Back to Live, the output dots,
/// the tags, and ?, each opening or doing what it says; nothing else in the
/// bar is a control".
@MainActor
final class TopBarView: Surface {
    /// Spec 10 §4 — "Top bar ... 44 points high", in both modes (corrected 2026-11-24).
    static let height = CGFloat(EditFrame.topBarHeight)

    private let model: ShowModel
    /// Spec 10 §4 — "The tab bar, Show and Edit, and the three-way control are segmented controls": its two segments, in
    /// the well, in both modes (Area 22: show mode drew them as bare buttons, edit mode in a well of its own).
    let show = FlatButton(style: .segment)
    let edit = FlatButton(style: .segment)
    private let liveDot = DotView()
    let position = Kit.content(Kit.label("", .body, weight: .medium))
    let backToLive = FlatButton(style: .amber)
    /// Spec 10 §8 — "and the lock tag while the lock is on, which opens the unlock sheet (§12)".
    let lockTag = FlatButton(style: .bare)
    var onLockTag: (() -> Void)?
    let countdown = Kit.label("", .body, weight: .semibold, digits: .tabular)
    private var outputs: [(button: FlatButton, dot: DotView)] = []
    /// The tags: a word alone, or a button drawn as one where the tag opens something.
    private var tags: [NSView] = []
    private(set) var tagButtons: [FlatButton] = []
    /// The tags the bar shows, with their words: they are made again only when these change (`redraw`).
    private var tagsShown: [(TopBarTag, String)] = []
    /// Reveal in Finder, for the machine folder (Spec 10 §14, "The saving tag").
    var onRevealMachine: (() -> Void)?
    /// Spec 10 §8 as corrected 2026-11-30 — the Errors tag's Show Log.
    var onShowLog: (() -> Void)?
    let note = Kit.label("", .secondary)
    private let remote = DotView()
    let time = Kit.label("", .secondary, digits: .tabular)
    let keys = FlatButton(style: .bare)
    /// "While another app is active, the whole bar says ...".
    let notActive = Kit.content(Kit.label("", .body, weight: .medium))
    /// The other app's name while this one isn't active; nil while it is.
    var activeElsewhere: String? { didSet { refresh() } }
    /// Opens an output's details, with its Stack ▸ menu.
    var onOutput: ((OutputDot, NSView) -> Void)?
    var onPopupTag: (() -> Void)?
    /// Spec 10 §8 as corrected 2026-11-28 — "Restart waiting" opens Settings ▸ Outputs.
    var onRestartTag: (() -> Void)?
    /// "?, which opens the keys overlay (§9)".
    var onKeys: (() -> Void)?
    /// Spec 10 §8 — "while a text field has the focus, what its keys do (§9)"; nil while none has it.
    let hint = Kit.label("", .secondary, weight: .medium)
    var fieldHint: String? {
        didSet {
            guard fieldHint != oldValue else { return }
            refresh()
        }
    }
    /// The message last read out, so VoiceOver hears each once.
    private var said: String?

    // Spec 11 §2, "The top bar in edit mode" — what the bar holds there and not in show mode.
    /// "Show and Edit, one control with Edit chosen": the well the two buttons sit in.
    private let modeWell = Surface()
    /// "then what the page edits".
    let crumb = Kit.content(Kit.label("", .secondary))
    /// "Center: the page picker: Cues, Text, Stacks, Channels, Presets, Objects."
    let pagePicker = SegmentedView(EditPage.allCases.map { EditModeWording.page($0) })
    /// Spec 11 §2 — "Live ... one toggle beside the page picker ... drawn in the live red while it is on".
    let liveToggle = PillButton(Strings.text(.editLive))
    /// "the saving pill, which reads "Saved" while nothing waits to be written".
    let saved = PillButton()
    /// "the engine pill, a green dot and "Engine"".
    let engine = PillButton()
    /// Show, Edit and a page chosen in the bar; the window acts on them, since leaving commits an open field first.
    var onShow: (() -> Void)?
    var onEdit: (() -> Void)?
    var onPage: ((EditPage) -> Void)?

    /// The bar's height in each mode: 44 points in both (Spec 10 §4, Spec 11 §2).
    static func height(_ mode: WindowMode) -> CGFloat { height }

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        fill = Palette.panel
        show.title = Strings.text(.menuShow)
        show.isOn = true
        show.onPress = { [weak self] in self?.onShow?() }
        edit.title = Strings.text(.menuEditMode)
        edit.onPress = { [weak self] in self?.onEdit?() }
        modeWell.fill = Palette.well
        modeWell.radius = Kit.Corner.regular
        for button in [show, edit] { button.textSize = .body }
        crumb.textColor = Palette.dimText
        pagePicker.setAccessibilityLabel(Strings.text(.editPages))
        pagePicker.onSelect = { [weak self] index in self?.onPage?(EditPage.allCases[index]) }
        liveToggle.onPress = { [weak self] in
            guard let self else { return }
            self.model.editing.setLive(!self.model.editing.isLive)
        }
        liveToggle.setAccessibilityLabel(Strings.text(.editLiveSpoken))
        liveToggle.setAccessibilityRole(.checkBox)
        addSubview(liveToggle)
        saved.onPress = { [weak self] in
            guard let self else { return }
            self.popUp(self.savingMenu, at: self.saved)
        }
        engine.onPress = { [weak self] in
            guard let self else { return }
            self.popUp(self.outputsMenu, at: self.engine)
        }
        for view in [modeWell, crumb, pagePicker, saved, engine] as [NSView] { addSubview(view) }
        liveDot.color = Palette.live
        backToLive.title = Strings.text(.menuBackToLive)
        backToLive.onPress = { [weak model] in model?.backToLive() }
        lockTag.title = Strings.text(.lockTag)
        lockTag.textSize = .small
        lockTag.tagStyle = .red
        lockTag.setAccessibilityLabel(Strings.text(.lockTagSpoken))
        lockTag.onPress = { [weak self] in self?.onLockTag?() }
        countdown.textColor = Palette.browsing
        countdown.alignment = .center
        note.textColor = Palette.dimText
        // Spec 10 §8 — "With no outputs the dots' place says "No outputs" and opens Settings ▸ Outputs".
        note.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(noteClicked)))
        // Spec 10 §4 — the remote dot is neutral: blue keeps its meaning.
        remote.color = Palette.dimText
        remote.setAccessibilityElement(true)
        remote.setAccessibilityRole(.image)
        time.textColor = Palette.dimText
        keys.title = "?"
        keys.setAccessibilityLabel(Strings.text(.menuKeys))
        keys.onPress = { [weak self] in self?.onKeys?() }
        hint.textColor = Palette.selection
        hint.alignment = .center
        notActive.alignment = .center
        notActive.textColor = Palette.browsing
        addSubview(modeWell, positioned: .below, relativeTo: nil)
        for view in [show, edit, liveDot, position, backToLive, lockTag, countdown, hint, note, remote, time, keys, notActive] as [NSView] { addSubview(view) }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The time of day, in the system's short format (Area 13 reading).
    static func clockText(_ date: Date = Date()) -> String {
        clockFormatter.string(from: date)
    }

    /// Made once (Area 20: the bar is drawn at every tick of the clock), following the system's locale as it changes.
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    /// Draws the bar again, keeping the keyboard's focus on the button it was on (Spec 10 §8, §15).
    func refresh() {
        FocusKeeper.keeping(in: self) { redraw() }
    }

    private func redraw() {
        let inactive = activeElsewhere != nil
        notActive.stringValue = activeElsewhere.map { Strings.text(.topNotActive, $0) } ?? ""
        notActive.isHidden = !inactive
        // Spec 11 §2 — in edit mode the bar holds Show and Edit, what is edited, the page picker and a short status.
        let editing = model.mode == .edit
        let status = editing ? EditStatus.make(dots: model.outputDots, tags: model.tags, isConnected: model.store.isConnected) : nil
        show.isOn = !editing
        edit.isOn = editing
        // "While operator lock is on, Mode ▸ Edit, Edit in the top bar and every entry above are disabled with the reason".
        let cannotEdit = model.editing.cannotOpen
        edit.isEnabled = cannotEdit == nil
        edit.reason = cannotEdit.map(UnavailableWording.sentence)
        let browsing = model.isBrowsing && !editing
        // "the top bar, the grid's edge and Back to Live turn amber".
        fill = browsing ? Palette.browsingWash : Palette.panel
        position.stringValue = ShowWording.position(model.livePosition)
        liveDot.isHidden = !model.store.live.isSomethingLive || inactive
        backToLive.isHidden = !browsing || inactive
        // The lock closes edit mode (Spec 10 §10), so the tag is show mode's.
        lockTag.isHidden = !model.lock.isLocked || inactive || editing
        if let ms = model.countdownMs, !editing {
            countdown.stringValue = ShowWording.countdown(ms: ms)
            countdown.isHidden = inactive
        } else {
            countdown.stringValue = ""
            countdown.isHidden = true
        }
        // Spec 10 §10 — "After an undo or a redo, the window says for three seconds what changed"; a refusal of one, too.
        // It takes the place of the line about a focused field's keys while it stands.
        if let notice = model.notices[.top] {
            hint.stringValue = EditWording.notice(notice)
            if case .done = notice { hint.textColor = Palette.text } else { hint.textColor = Palette.browsing }
            hint.isHidden = inactive
            if said != hint.stringValue {
                said = hint.stringValue
                NSAccessibility.post(element: self, notification: .announcementRequested,
                                     userInfo: [.announcement: hint.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        } else {
            said = nil
            hint.stringValue = fieldHint ?? ""
            hint.textColor = Palette.selection
            hint.isHidden = fieldHint == nil || inactive
        }
        time.stringValue = Self.clockText()
        remote.isHollow = !model.isRemoteLit
        remote.color = model.isRemoteLit ? Palette.text : Palette.dimText
        remote.setAccessibilityLabel(Strings.text(.topRemote))

        // One dot an output; in edit mode only "an output that isn't presenting or is blacked out" (Spec 11 §2).
        let dots = status?.dots ?? model.outputDots
        while outputs.count > dots.count {
            let last = outputs.removeLast()
            last.button.removeFromSuperview()
        }
        while outputs.count < dots.count {
            let button = FlatButton(style: .bare)
            let dot = DotView()
            button.addSubview(dot)
            addSubview(button)
            outputs.append((button, dot))
        }
        for (index, dot) in dots.enumerated() {
            let (button, mark) = outputs[index]
            // The text carries the state in words; the dot's shape says it again, so color is never the only signal.
            button.title = "    " + ShowWording.output(dot)
            button.setAccessibilityLabel(ShowWording.output(dot))
            mark.color = dot.state == .presenting ? Palette.outputting : Palette.live
            mark.isHollow = dot.state != .presenting || dot.isBlackedOut
            mark.isSquare = dot.state != .presenting
            button.onPress = { [weak self, weak button] in
                guard let self, let button else { return }
                self.onOutput?(dot, button)
            }
            button.isHidden = inactive
        }
        if let outputsNote = outputsNote, model.store.catalog != nil, !editing {
            note.stringValue = ShowWording.note(outputsNote)
            note.isHidden = inactive
        } else {
            note.stringValue = ""
            note.isHidden = true
        }

        // In place (Area 20, Adam's order of 2026-12-05): the bar is drawn at every tick of the clock, and its tags are
        // made again only when they or their words change.
        let wanted = (status?.tags ?? model.tags).map { ($0, ShowWording.tag($0, settings: model.store.catalog?.settings)) }
        if wanted.map(\.0) != tagsShown.map(\.0) || wanted.map(\.1) != tagsShown.map(\.1) {
            tagsShown = wanted
            tags.forEach { $0.removeFromSuperview() }
            tagButtons = []
            tags = wanted.map { tag, words in
                let view: NSView
                switch tag {
                case .audioLost: view = TagView(words, style: .red)
                case .audioMuted: view = TagView(words, style: .amber)
                // "the tags, ... each opening or doing what it says": these three are buttons.
                case .popup: view = tagButton(words, .quiet) { [weak self] _ in self?.onPopupTag?() }
                case .engine: view = tagButton(words, .amber) { [weak self] button in self?.popUp(self?.engineMenu, at: button) }
                case .errors: view = tagButton(words, .red) { [weak self] button in self?.popUp(self?.errorsMenu, at: button) }
                case .saving(let saving): view = tagButton(words, saving.isRed ? .red : .amber) { [weak self] button in self?.popUp(self?.savingMenu, at: button) }
                case .restartWaiting: view = tagButton(words, .amber) { [weak self] _ in self?.onRestartTag?() }
                }
                addSubview(view)
                return view
            }
        }
        for view in tags { view.isHidden = inactive }
        for view in [show, edit, time, modeWell] as [NSView] { view.isHidden = inactive }
        // Show mode's own: the live position, "?" and the remote dot. Edit mode says the position under its Program monitor.
        for view in [position, keys, remote] as [NSView] { view.isHidden = inactive || editing }
        liveDot.isHidden = inactive || editing || !model.store.live.isSomethingLive

        // Edit mode's own (Spec 11 §2).
        for view in [crumb, pagePicker, liveToggle, saved, engine] as [NSView] { view.isHidden = inactive || !editing }
        let live = model.editing.isLive
        liveToggle.style = live ? .live : .quiet
        liveToggle.dot = live ? .filled(Palette.text) : .hollow(Palette.dimText, square: false)
        liveToggle.setAccessibilityValue(live ? 1 : 0)
        if let status {
            let page = model.editing.page
            crumb.stringValue = page == .cues || page == .text ? EditModeWording.crumb(model.editing.crumb) : EditModeWording.page(page)
            pagePicker.selected = EditPage.allCases.firstIndex(of: page)
            for (index, page) in EditPage.allCases.enumerated() where !page.isBuilt {
                pagePicker.disable(index, reason: Strings.text(.unavailableLater))
            }
            if let saving = status.saving {
                saved.title = StateWording.tag(saving)
                saved.style = saving.isRed ? .red : .amber
            } else {
                saved.title = Strings.text(.editSaved)
                saved.style = .quiet
            }
            engine.title = Strings.text(.editEngine)
            engine.setAccessibilityLabel(EditModeWording.engineSpoken(status.engine))
            switch status.engine {
            case .fine: engine.dot = .filled(Palette.outputting)
            case .attention: engine.dot = .hollow(Palette.browsing, square: false)
            case .away: engine.dot = .hollow(Palette.live, square: true)
            }
        }
        needsLayout = true
    }

    /// Spec 11 §2 — "A click on the engine pill lists every output as show
    /// mode's dots do, each with its details and its Stack ▸ menu", then the
    /// standing badges in the engine tag's words.
    var outputsMenu: NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for dot in model.outputDots {
            menu.addItem(ClosureMenuItem(title: ShowWording.output(dot)) { [weak self] in
                guard let self else { return }
                self.onOutput?(dot, self.engine)
            })
        }
        // Spec 10 §14 as corrected 2026-11-30 — the `errors` badge has its own tag, which edit mode shows too.
        let badges = model.store.engine.badges.filter { $0.kind != "errors" }
        if !badges.isEmpty, !model.outputDots.isEmpty { menu.addItem(.separator()) }
        for badge in badges { menu.addItem(line(StateWording.badge(badge))) }
        return menu
    }

    /// Spec 10 §8 — the note beside the outputs' dots. The screens are asked whether they mirror only when there are no
    /// outputs, the one case the note speaks of (Area 20: the bar is drawn at every tick, and asking takes a while).
    private var outputsNote: OutputsNote? {
        let outputs = model.store.catalog?.outputs ?? []
        guard outputs.isEmpty else { return nil }
        return OutputsNote.make(outputs: outputs, screensAreMirrored: Self.screensAreMirrored)
    }

    /// Spec 10 §13 — a Mac "whose screens are mirrored, which macOS reports as one screen".
    static var screensAreMirrored: Bool {
        NSScreen.screens.contains { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsInMirrorSet(CGDirectDisplayID(number.uint32Value)) != 0
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        notActive.frame = NSRect(x: 12, y: (h - 18) / 2, width: bounds.width - 24, height: 18)
        wrapHint(false)
        if model.mode == .edit { return layoutEdit(h) }
        // Spec 10 §4 as corrected 2026-12-06 — 12 from the bar's ends; 12 between groups, 8 within one; every item on
        // the bar's middle.
        let group = Kit.rowGap, within = Kit.controlGap
        var x = placeModes(h) + group
        liveDot.frame = NSRect(x: x, y: (h - 10) / 2, width: 10, height: 10)
        if !liveDot.isHidden { x += 10 + within }
        // From the right.
        var right = bounds.width - Kit.inset
        keys.frame = NSRect(x: right - Kit.Height.small, y: (h - Kit.Height.small) / 2, width: Kit.Height.small, height: Kit.Height.small)
        right -= Kit.Height.small + group
        let timeWidth = Kit.width(of: time)
        time.frame = NSRect(x: right - timeWidth, y: (h - 16) / 2, width: timeWidth, height: 16)
        right -= timeWidth + group
        remote.frame = NSRect(x: right - 9, y: (h - 9) / 2, width: 9, height: 9)
        right -= 9 + group
        for tag in tags.reversed() {
            let size = (tag as? TagView)?.fitting ?? (tag as? FlatButton)?.fitting ?? .zero
            tag.frame = NSRect(x: right - size.width, y: (h - size.height) / 2, width: size.width, height: size.height)
            right -= size.width + within
        }
        if !tags.isEmpty { right += within - group }
        if !note.isHidden {
            let width = Kit.width(of: note)
            note.frame = NSRect(x: right - width, y: (h - 16) / 2, width: width, height: 16)
            right -= width + group
        }
        for (button, dot) in outputs.reversed() {
            let size = button.fitting
            button.frame = NSRect(x: right - size.width, y: (h - Kit.Height.small) / 2, width: size.width, height: Kit.Height.small)
            dot.frame = NSRect(x: 9, y: 8, width: 10, height: 10)
            right -= size.width + within
        }
        // The middle: the position at the left, Back to Live after it, the countdown centered in what is left.
        let positionWidth = min(Kit.width(of: position), max(80, right - x - group))
        position.frame = NSRect(x: x, y: (h - 17) / 2, width: positionWidth, height: 17)
        x += positionWidth + group
        if !backToLive.isHidden {
            let size = backToLive.fitting
            backToLive.frame = NSRect(x: x, y: (h - Kit.Height.small) / 2, width: size.width, height: Kit.Height.small)
            x += size.width + group
        }
        if !lockTag.isHidden {
            let size = lockTag.fitting
            lockTag.frame = NSRect(x: x, y: (h - size.height) / 2, width: size.width, height: size.height)
            x += size.width + group
        }
        // "Center: the armed countdown ...; and, while a text field has the focus, what its keys do": side by side, centered together.
        let countdownWidth = countdown.isHidden ? 0 : Kit.width(of: countdown)
        let hintWidth = hint.isHidden ? 0 : Kit.width(of: hint)
        let gap: CGFloat = countdownWidth > 0 && hintWidth > 0 ? 18 : 0
        let middle = countdownWidth + gap + hintWidth
        let start = max(x, min((bounds.width - middle) / 2, right - middle - 8))
        countdown.frame = NSRect(x: start, y: (h - 17) / 2, width: countdownWidth, height: 17)
        hint.frame = NSRect(x: start + countdownWidth + gap, y: (h - 16) / 2, width: hintWidth, height: 16)
    }

    /// Show and Edit as one segmented control, at the bar's left, the same in both modes; returns where it ends.
    private func placeModes(_ h: CGFloat) -> CGFloat {
        let control = Kit.Height.small
        let well = Kit.Space.well
        let showWidth = show.fitting.width
        let editWidth = edit.fitting.width
        modeWell.frame = NSRect(x: Kit.inset, y: (h - control) / 2, width: showWidth + editWidth + 3 * well, height: control)
        show.frame = NSRect(x: modeWell.frame.minX + well, y: modeWell.frame.minY + well, width: showWidth, height: control - 2 * well)
        edit.frame = NSRect(x: show.frame.maxX + well, y: show.frame.minY, width: editWidth, height: control - 2 * well)
        return modeWell.frame.maxX
    }

    /// Spec 11 §2, "The top bar in edit mode" — Show and Edit, the Live
    /// toggle beside them (G-44) and what is edited at the left; the page
    /// picker in the middle; at the right the time, the saving pill and the
    /// engine pill, with what needs a look before them.
    private func layoutEdit(_ h: CGFloat) {
        var x = placeModes(h) + Kit.Space.small
        let toggleSize = liveToggle.fitting
        liveToggle.frame = NSRect(x: x, y: (h - toggleSize.height) / 2, width: toggleSize.width, height: toggleSize.height)
        x = liveToggle.frame.maxX + 12
        let picker = pagePicker.fitting
        pagePicker.frame = NSRect(x: floor((bounds.width - picker.width) / 2), y: (h - picker.height) / 2, width: picker.width, height: picker.height)
        var right = bounds.width - 12
        for pill in [engine, saved] {
            let size = pill.fitting
            pill.frame = NSRect(x: right - size.width, y: (h - size.height) / 2, width: size.width, height: size.height)
            right -= size.width + 8
        }
        let timeWidth = Kit.width(of: time)
        time.frame = NSRect(x: right - timeWidth, y: (h - 16) / 2, width: timeWidth, height: 16)
        right -= timeWidth + 12
        for tag in tags.reversed() {
            let size = (tag as? TagView)?.fitting ?? (tag as? FlatButton)?.fitting ?? .zero
            tag.frame = NSRect(x: right - size.width, y: (h - size.height) / 2, width: size.width, height: size.height)
            right -= size.width + 6
        }
        for (button, dot) in outputs.reversed() {
            let size = button.fitting
            button.frame = NSRect(x: right - size.width, y: (h - Kit.Height.small) / 2, width: size.width, height: Kit.Height.small)
            dot.frame = NSRect(x: 9, y: 8, width: 10, height: 10)
            right -= size.width + 2
        }
        // What is edited, then what a focused field's keys do, in the room left before the page picker. The hint is the
        // app's own words and must read whole ("Editing text: Return makes a cue · ⇧Return a line · Esc leaves", Spec 11 §5); the crumb is a
        // title, which may be cut short.
        let hintNeed = hint.isHidden ? 0 : Kit.width(of: hint) + 14
        // The page picker gives way to the right while the hint needs the room, as far as the status at the right allows.
        if hintNeed > 0, pagePicker.frame.minX < x + hintNeed + 12 {
            pagePicker.frame.origin.x = max(pagePicker.frame.minX, min(x + hintNeed + 12, right - 12 - pagePicker.frame.width))
        }
        let limit = min(pagePicker.frame.minX, right) - 12
        let crumbWidth = min(Kit.width(of: crumb), max(0, limit - x - hintNeed))
        crumb.frame = NSRect(x: x, y: (h - 16) / 2, width: crumbWidth, height: 16)
        x += crumbWidth + 14
        let room = max(0, limit - x)
        let single = hint.isHidden ? 0 : Kit.width(of: hint)
        if single <= room {
            hint.frame = NSRect(x: x, y: (h - 16) / 2, width: single, height: 16)
        } else {
            // A longer language than the bar has room for on one line: two lines, never cut (Spec 10 §18).
            wrapHint(true)
            hint.frame = NSRect(x: x, y: (h - 30) / 2, width: room, height: 30)
        }
    }

    /// The hint on one line, or on two in a smaller size where the edit bar's room is short.
    private func wrapHint(_ wrapped: Bool) {
        guard (hint.maximumNumberOfLines == 2) != wrapped else { return }
        hint.maximumNumberOfLines = wrapped ? 2 : 1
        hint.lineBreakMode = wrapped ? .byWordWrapping : .byTruncatingTail
        hint.cell?.wraps = wrapped
        hint.alignment = wrapped ? .left : .center
        hint.font = AppFonts.font(wrapped ? .small : .secondary, .medium)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Palette.hairline.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        // "Click here to come back."
        if activeElsewhere != nil { NSApplication.shared.activate(ignoringOtherApps: true) } else { super.mouseDown(with: event) }
    }

    // MARK: Tags that open something (Spec 10 §8, §14)

    private func tagButton(_ words: String, _ style: TagView.Style, _ press: @escaping (FlatButton) -> Void) -> FlatButton {
        let button = FlatButton(words, style: .bare)
        button.textSize = .small
        button.tagStyle = style
        button.onPress = { [weak button] in
            if let button { press(button) }
        }
        tagButtons.append(button)
        return button
    }

    private func popUp(_ menu: NSMenu?, at button: NSView) {
        menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func line(_ words: String) -> NSMenuItem {
        let item = NSMenuItem(title: words, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// "The engine tag lists the standing badges in plain words".
    var engineMenu: NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for badge in model.store.engine.badges where badge.kind != "errors" { menu.addItem(line(StateWording.badge(badge))) }
        return menu
    }

    /// Spec 10 §8 and §14 as corrected 2026-11-30 — ""Errors (3)" ..., which lists them with their times and Show Log,
    /// which reveals the engine's logs in the Finder"; "each error's time of day and the engine's words, newest first".
    var errorsMenu: NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let errors = model.store.engine.errors {
            for words in StateWording.errors(errors) { menu.addItem(line(words)) }
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: Strings.text(.errorsShowLog)) { [weak self] in self?.onShowLog?() })
        return menu
    }

    /// "A click lists how many documents are waiting, how the disk stands and whether the log is in memory, with
    /// Reveal in Finder for the machine folder".
    var savingMenu: NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for words in StateWording.saving(model.savingDetails) { menu.addItem(line(words)) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: Strings.text(.savingReveal)) { [weak self] in self?.onRevealMachine?() })
        return menu
    }

    /// What the bar shows, for a test.
    var shownOutputs: [String] { outputs.map { $0.button.accessibilityLabel() ?? "" } }
    var shownTags: [String] { tags.map { ($0 as? TagView)?.text ?? ($0 as? FlatButton)?.title ?? "" } }
}
extension TopBarView {
    /// Spec 10 §8 — "No outputs ... opens Settings ▸ Outputs"; the mirrored screens' note is only said.
    @objc func noteClicked() {
        guard outputsNote == .noOutputs else { return }
        SettingsEntry.open?(.outputs)
    }
}

