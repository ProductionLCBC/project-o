// OAppUI — Spec 11 §4, "The cue grid": the list's cues across and the channels down, drawn in one view.

import AppKit
import OApp
import OCore

/// Spec 11 §4, "The cue grid" — "fills the workspace: the list's cues
/// across, in order, and the channels down, read from left to right as the
/// list plays, as a video editor's timeline is."
///
/// The whole grid is drawn here, from `CueGridModel`, and nothing of it is a
/// child view: the band, the headers and the channel column "stay in place
/// while the grid scrolls", which is a matter of where each part is drawn.
/// `CueGridGeometry` says where a part sits and what is under the pointer.
@MainActor
final class CueGridView: Surface, EditFocus, NSViewToolTipOwner {
    private let model: ShowModel
    var machineRoot: URL? { didSet { needsDisplay = true } }
    weak var host: ShowWindowView?
    /// Opens the content popover on the selected cell (Spec 11 §4); the inspector owns it.
    var onEditContent: (() -> Void)?
    /// Spec 11 §4, "Attributes" — opens an attribute chip's popover, hanging from a lane's cell (the rectangle, in this
    /// view); the inspector owns the chip.
    var onEditAttribute: ((CueAttribute.Kind, NSRect) -> Void)?

    /// How far the grid is scrolled, across and down, under its fixed parts.
    private(set) var scrollX: Double = 0
    private(set) var scrollY: Double = 0
    /// The cell a drag is over, while it would take the drop.
    private var dropCell: (cue: Int, row: Int)? { didSet { needsDisplay = true } }
    /// A header being dragged to a new place: the cue, and the place it would land ahead of.
    private var reorder: (cue: Int, before: Int)? { didSet { needsDisplay = true } }
    private var pressed: (point: NSPoint, cue: Int)?
    /// Nil while out of date (`rebuildAccessibility`).
    private var elements: [NSAccessibilityElement]?

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        fill = Palette.panel
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Strings.text(.editCuesGrid))
        registerForDraggedTypes(Dragging.withFiles)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var grid: CueGridModel { model.editing.grid }
    private var selection: CueGridSelection { model.editing.selection }

    var geometry: CueGridGeometry {
        // Spec 11 §4, "Attributes" — "On, an open row gets a lane under its cells for each of the four".
        CueGridGeometry(column: model.settings.gridZoom, cues: grid.headers.count, folded: grid.rows.map(\.isFolded),
                        lanes: grid.rows.map { $0.showsLanes ? $0.lanes.count : 0 })
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }
    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    // MARK: - Keeping up with the model

    func refresh() {
        clampScroll()
        // "The grid scrolls to keep the selection in view" when the selection moves; an engine event that leaves it
        // where it was leaves the grid scrolled where the operator put it.
        if selection != scrolledFor {
            scrolledFor = selection
            keepSelectionInView()
        }
        rebuildAccessibility()
        placeToolTips()
        needsDisplay = true
    }

    /// The selection the grid last scrolled to show.
    private var scrolledFor: CueGridSelection?

    /// Spec 11 §4 — a popover that hangs from the selected cell shows it first.
    func scrollSelectionIntoView() {
        keepSelectionInView()
        needsDisplay = true
    }

    private func clampScroll() {
        let g = geometry
        scrollX = min(max(0, scrollX), max(0, g.width - Double(bounds.width)))
        scrollY = min(max(0, scrollY), max(0, g.height - Double(bounds.height)))
    }

    /// "The grid scrolls to keep the selection in view".
    private func keepSelectionInView() {
        guard bounds.width > 0, let lead = selection.lead ?? selection.first(in: grid.headers.map(\.uuid)), let cue = grid.cue(of: lead) else { return }
        let g = geometry
        scrollX = g.scrollX(toShow: cue, from: scrollX, viewWidth: Double(bounds.width))
        if case .channel(let channel) = selection.row, let row = grid.row(of: channel) {
            scrollY = g.scrollY(toShow: row, from: scrollY, viewHeight: Double(bounds.height))
        }
        clampScroll()
    }

    override func layout() {
        super.layout()
        clampScroll()
        rebuildAccessibility()
        placeToolTips()
    }

    // MARK: - Help on hover

    /// Spec 11 §4, "Attributes" — the toggles' tooltip. Placed again whenever the rows move under the fixed channel column.
    private func placeToolTips() {
        removeAllToolTips()
        let g = geometry
        let left = CueGridGeometry.channelColumn
        let top = CueGridGeometry.band + g.header
        for (index, row) in grid.rows.enumerated() where row.exists {
            let y = g.y(row: index) - scrollY
            let toggle = NSRect(x: left - CueGridGeometry.eyeWidth - CueGridGeometry.attributesWidth, y: y, width: CueGridGeometry.attributesWidth, height: g.cellHeight(index))
            if toggle.maxY > top, toggle.minY < Double(bounds.height) { addToolTip(toggle, owner: self, userData: nil) }
        }
    }

    /// The help the pointer finds at a point of the grid.
    func help(at point: NSPoint) -> String? {
        switch geometry.hit(x: Double(point.x), y: Double(point.y), scrollX: scrollX, scrollY: scrollY) {
        case .lanesToggle(let row) where grid.rows.indices.contains(row) && grid.rows[row].exists:
            return Strings.text(.editCuesAttributes)
        default:
            return nil
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        help(at: point) ?? ""
    }

    // MARK: - The pointer

    private func hit(_ event: NSEvent) -> CueGridGeometry.Hit {
        let point = convert(event.locationInWindow, from: nil)
        return geometry.hit(x: Double(point.x), y: Double(point.y), scrollX: scrollX, scrollY: scrollY)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.control) { return showMenu(event) }
        let flags = event.modifierFlags
        pressed = nil
        selectOnUp = nil
        switch hit(event) {
        case .cell(let cue, let row):
            model.editing.click(cue: cue, row: .channel(grid.rows[row].channel), shift: flags.contains(.shift), command: flags.contains(.command))
            // "A double-click on a cell opens the popover too; on a text write it opens the Text page on this cue's
            // chunk instead", on that channel (Spec 11 §4, §5).
            if event.clickCount == 2, !flags.contains(.shift), !flags.contains(.command) {
                let channel = grid.rows[row].channel
                if model.editing.writesText(channel: channel), model.editing.cannotOpen == nil {
                    model.editing.openTextOnSelection(channel: channel)
                } else {
                    onEditContent?()
                }
            }
        case .header(let cue):
            // "A drag that starts on a selected header ... moves every selected cue": a plain press on one of several
            // selected headers keeps them, and selects that cue alone only when it comes up without a drag.
            let plain = !flags.contains(.shift) && !flags.contains(.command)
            if plain, selection.isMulti, selection.cues.contains(grid.headers[cue].uuid) {
                selectOnUp = cue
            } else {
                model.editing.click(cue: cue, row: .header, shift: flags.contains(.shift), command: flags.contains(.command))
            }
            pressed = (convert(event.locationInWindow, from: nil), cue)
        case .band(let cue):
            // "A click on a band selects its run's cues ... and a band drags as its headers do".
            model.editing.clickBand(cue: cue, shift: flags.contains(.shift), command: flags.contains(.command))
            pressed = (convert(event.locationInWindow, from: nil), cue)
        case .add:
            model.editing.newCue(atEnd: true)
        case .fold(let row):
            model.editing.toggleFold(row: row)
        case .eye(let row):
            // A row for a channel number no channel has has no eye: its name answers the click.
            if grid.rows[row].exists { model.editing.toggleHidden(row: row) } else { model.editing.select(row: .channel(grid.rows[row].channel)) }
        case .lanesToggle(let row):
            // Spec 11 §4, "Attributes" — "A "No channel" row has no toggle": its name answers the click, as for the eye.
            if grid.rows[row].exists { model.editing.toggleLanes(row: row) } else { model.editing.select(row: .channel(grid.rows[row].channel)) }
        case .channel(let row):
            model.editing.select(row: .channel(grid.rows[row].channel))
        case .lane(let cue, let row, let lane):
            clickLane(cue: cue, row: row, lane: lane, shift: flags.contains(.shift), command: flags.contains(.command))
        case .corner, .nothing:
            break
        }
    }

    /// A selected header pressed among several: selected alone if the press ends without a drag.
    private var selectOnUp: Int?

    /// Spec 11 §4, "Attributes" (corrected 2026-12-06) — "A click on a lane's cell selects its cue and channel, as a
    /// click on the cell does, and opens the same popover as that attribute's chip in the inspector (below), hanging
    /// from the lane's cell ... ⇧ and ⌘ only select." VoiceOver's press on a lane's cell comes here too (Spec 11 §10).
    private func clickLane(cue: Int, row: Int, lane: Int, shift: Bool = false, command: Bool = false) {
        guard let kind = model.editing.clickLane(cue: cue, row: row, lane: lane, shift: shift, command: command) else { return }
        // The grid keeps the new selection in view first, so the popover points where the lane's cell now is.
        refresh()
        onEditAttribute?(kind, laneRect(cue: cue, row: row, lane: lane))
        // The cell the popover hangs from is tinted while it is open, as the mockup draws it.
        anchoredLane = (cue, row, lane)
        needsDisplay = true
    }

    /// The lane's cell an open chip popover hangs from.
    private var anchoredLane: (cue: Int, row: Int, lane: Int)?

    /// The window closed its popover: the lane's cell is no longer tinted.
    func promptClosed() {
        guard anchoredLane != nil else { return }
        anchoredLane = nil
        needsDisplay = true
    }

    /// A lane's cell in the view, for its popover.
    func laneRect(cue: Int, row: Int, lane: Int) -> NSRect {
        let g = geometry
        let top = g.y(row: row) - scrollY + g.cellHeight(row) + Double(lane) * CueGridGeometry.laneHeight
        return NSRect(x: g.x(cue: cue) - scrollX, y: top, width: g.column, height: CueGridGeometry.laneHeight)
    }

    /// "Headers drag to a new place".
    override func mouseDragged(with event: NSEvent) {
        guard let pressed, model.editing.cannotEdit == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard reorder != nil || abs(point.x - pressed.point.x) > 5 else { return }
        let g = geometry
        let content = Double(point.x) - CueGridGeometry.channelColumn + scrollX
        let before = min(g.cues, max(0, Int((content / g.column).rounded())))
        reorder = (pressed.cue, before)
    }

    override func mouseUp(with event: NSEvent) {
        let alone = selectOnUp
        defer {
            pressed = nil
            selectOnUp = nil
        }
        guard let drop = reorder else {
            if let alone { model.editing.click(cue: alone, row: .header) }
            return
        }
        reorder = nil
        model.editing.drop(cue: drop.cue, before: drop.before)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        showMenu(event)
    }

    private func showMenu(_ event: NSEvent) {
        let found = hit(event)
        // Spec 11 §4, "Attributes" (G-62) — "A right-click or ⌃-click on the toggle opens that menu".
        if case .lanesToggle(let row) = found, let menu = lanesMenu(row: row) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        // Spec 11 §4 as corrected 2026-12-07 (Area 25) — the band's "menu, on a right-click or ⌃-click".
        if case .band(let cue) = found {
            showBandMenu(cue: cue, event: event)
            return
        }
        // The menu acts on the selection: a cue outside it is selected first.
        switch found {
        case .cell(let cue, let row):
            if !selection.cues.contains(grid.headers[cue].uuid) || selection.row != .channel(grid.rows[row].channel) {
                model.editing.click(cue: cue, row: .channel(grid.rows[row].channel))
            }
        case .header(let cue):
            if !selection.cues.contains(grid.headers[cue].uuid) || selection.row != .header { model.editing.click(cue: cue, row: .header) }
        default:
            return
        }
        NSMenu.popUpContextMenu(menuNow, with: event, for: self)
    }

    /// Spec 11 §4 as corrected 2026-12-07 (Area 25) — the band's menu: "Duplicate Section; Join with Section Before
    /// (`… section join`), enabled when the section just before has the same name; Color ▸ and Color for Every "NAME"
    /// ▸". Its section's cues are selected first, as a click on the band selects them, so the colors act on it.
    func bandMenu(cue: Int) -> NSMenu {
        let lead = grid.headers.indices.contains(cue) ? grid.headers[cue].uuid : nil
        if let lead, !selection.cues.contains(lead) { model.editing.clickBand(cue: cue) }
        let editing = model.editing
        return MenuBuilder.menu(editing.sectionMenu(cue: cue, place: .band)) { [weak editing] entry in editing?.performSection(entry, cue: cue) }
    }

    private func showBandMenu(cue: Int, event: NSEvent?) {
        let menu = bandMenu(cue: cue)
        if let event {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: CueGridGeometry.channelColumn, y: CueGridGeometry.band), in: self)
        }
    }

    /// "A header's menu: Fire; New Cue After; Duplicate; Section ▸ ...;
    /// Move Earlier; Move Later; Delete; Open in Text Editor ... A cell's
    /// menu starts with Write…, or Edit Content… on a write, then Clear and
    /// Hold (below), then the header's items." For the selection as it stands.
    var menuNow: NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let editing = model.editing
        let cannot = editing.cannotEdit
        func add(_ key: StringKey, enabled: Bool = true, _ run: @escaping @MainActor () -> Void) {
            let item = ClosureMenuItem(title: Strings.text(key), run)
            item.isEnabled = enabled
            if !enabled, let cannot { item.toolTip = EditModeWording.readOnly(cannot) }
            menu.addItem(item)
        }
        let canEdit = cannot == nil
        if case .channel(let channel) = selection.row, !selection.isMulti {
            let says = editing.selectedCues.first.map { CueSays.about(channel, in: $0) }
            let exists = grid.row(of: channel).map { grid.rows[$0].exists } ?? false
            add(says?.writesContent == true ? .editMenuEditContent : .editMenuWrite, enabled: canEdit && exists) { [weak self] in self?.onEditContent?() }
            add(.editStateClear, enabled: canEdit && exists) { [weak editing] in editing?.set(.clear) }
            add(.editStateHold, enabled: canEdit) { [weak editing] in editing?.set(.hold) }
            // Spec 11 §4 — "then Attributes ▸ with the row's toggle menu ... on a channel's row": the menu's keyboard
            // path (§10). The view is the app's, so a read-only list has it too.
            if let row = grid.row(of: channel), let lanes = lanesMenu(row: row) {
                let item = NSMenuItem(title: Strings.text(.editCuesAttributes), action: nil, keyEquivalent: "")
                item.submenu = lanes
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        var canFire = false
        if case .fires = editing.fireNote { canFire = true }
        add(.editFire, enabled: canFire) { [weak editing] in editing?.fire() }
        menu.addItem(.separator())
        add(.editMenuNewCueAfter, enabled: canEdit) { [weak editing] in editing?.newCue(atEnd: false) }
        add(.editMenuDuplicate, enabled: canEdit) { [weak editing] in editing?.duplicate() }
        // Spec 11 §4 as corrected 2026-12-07 (Area 25) — "Section ▸ Duplicate Section ..., Start Section Here ..., Join
        // with Section Before ..., Color ▸ and Color for Every "NAME" ▸", on the lead cue; with several cues selected,
        // the colors go to each section they are in, and the rest wait for one cue.
        if let lead = editing.selectedCues.first.flatMap({ grid.cue(of: $0.uuid.uuidString.lowercased()) }) {
            var entries = editing.sectionMenu(cue: lead, place: .header)
            if selection.isMulti {
                for index in entries.indices where [.duplicateSection, .startSection, .joinSection].contains(entries[index].kind) {
                    entries[index].isEnabled = false
                }
            }
            let item = NSMenuItem(title: Strings.text(.menuSection), action: nil, keyEquivalent: "")
            item.submenu = MenuBuilder.menu(entries) { [weak editing] entry in editing?.performSection(entry, cue: lead) }
            menu.addItem(item)
        }
        add(.editMenuMoveEarlier, enabled: canEdit) { [weak editing] in editing?.moveSelected(earlier: true) }
        add(.editMenuMoveLater, enabled: canEdit) { [weak editing] in editing?.moveSelected(earlier: false) }
        add(.editMenuDelete, enabled: canEdit) { [weak editing] in editing?.deleteCues() }
        menu.addItem(.separator())
        // "Open in Text Editor, on this cue's chunk", even on a read-only list, whose page says why.
        let text = ClosureMenuItem(title: Strings.text(.editCuesOpenText)) { [weak editing] in editing?.openTextOnSelection() }
        text.isEnabled = editing.cannotOpen == nil
        menu.addItem(text)
        return menu
    }

    /// Spec 11 §4, "Attributes" (Adam, 2026-12-06, G-62, G-63) — a row's toggle menu: "a checked item for each of the
    /// four, all checked at first, so the toggle opens and closes the checked lanes alone"; that channel's own. Nil for a
    /// "No channel" row, which has no toggle.
    func lanesMenu(row: Int) -> NSMenu? {
        guard grid.rows.indices.contains(row), grid.rows[row].exists else { return nil }
        let menu = NSMenu(title: Strings.text(.editCuesAttributes))
        menu.autoenablesItems = false
        let checked = model.editing.laneKinds(row: row)
        for kind in CueAttribute.Kind.allCases {
            let item = ClosureMenuItem(title: EditModeWording.name(kind)) { [weak model] in model?.editing.toggleLaneKind(row: row, kind) }
            item.state = checked.contains(kind) ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// The toggle's menu from VoiceOver's menu action, beside the toggle.
    private func showLanesMenu(row: Int) {
        guard let menu = lanesMenu(row: row) else { return }
        let g = geometry
        let point = NSPoint(x: CueGridGeometry.channelColumn - CueGridGeometry.eyeWidth - CueGridGeometry.attributesWidth, y: g.y(row: row) - scrollY + g.cellHeight(row))
        menu.popUp(positioning: nil, at: point, in: self)
    }

    // MARK: - Scrolling and zoom

    /// Scrolls the grid to `x` across and `y` down, held to what it can show: for the renders of a scrolled grid.
    func scroll(toX x: Double, y: Double = 0) {
        scrollX = x
        scrollY = y
        clampScroll()
        rebuildAccessibility()
        placeToolTips()
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let scale: Double = event.hasPreciseScrollingDeltas ? 1 : 12
        scrollX -= Double(event.scrollingDeltaX) * scale
        scrollY -= Double(event.scrollingDeltaY) * scale
        clampScroll()
        rebuildAccessibility()
        placeToolTips()
        needsDisplay = true
    }

    /// "a pinch on the grid does the same".
    override func magnify(with event: NSEvent) {
        model.editing.pinch(by: Double(event.magnification))
    }

    // MARK: - The keys (Spec 11 §2, "Keys")

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        let shift = flags.contains(.shift)
        switch event.keyCode {
        case 123: model.editing.move(.left, extend: shift)
        case 124: model.editing.move(.right, extend: shift)
        case 126: model.editing.move(.up, extend: shift)
        case 125: model.editing.move(.down, extend: shift)
        // "Delete or Forward Delete returns the selected cells to Hold ... With the header row selected it deletes the selected cues".
        case 51, 117: model.editing.delete()
        case 36, 76:
            // ⌃Return opens the selected thing's menu, and ⌥Return activates it (Spec 10 §15).
            // Spec 11 §2 — "Return opens the selected cell's content (§4)".
            if flags.contains(.control) {
                menuNow.popUp(positioning: nil, at: selectionAnchor, in: self)
            } else if case .channel = selection.row {
                onEditContent?()
            } else {
                super.keyDown(with: event)
            }
        default: super.keyDown(with: event)
        }
    }

    /// Where the selected cell or header sits in the view, for a menu or a popover.
    var selectionAnchor: NSPoint {
        let rect = selectionRect ?? NSRect(x: CueGridGeometry.channelColumn, y: CueGridGeometry.band, width: 10, height: 10)
        return NSPoint(x: rect.minX + 8, y: rect.maxY)
    }

    /// The selected cell's rectangle, or the first selected cue's header's.
    var selectionRect: NSRect? {
        guard let uuid = selection.first(in: grid.headers.map(\.uuid)), let cue = grid.cue(of: uuid) else { return nil }
        let g = geometry
        let x = g.x(cue: cue) - scrollX
        if case .channel(let channel) = selection.row, let row = grid.row(of: channel) {
            // The cell itself, above the row's lanes, which a popover hangs from (Spec 11 §4).
            return NSRect(x: x, y: g.y(row: row) - scrollY, width: g.column, height: g.cellHeight(row))
        }
        return NSRect(x: x, y: CueGridGeometry.band, width: g.column, height: g.header)
    }

    // MARK: - Drops (Spec 11 §4, "Drops")

    private func cell(under info: NSDraggingInfo) -> (cue: Int, row: Int)? {
        let point = convert(info.draggingLocation, from: nil)
        guard case .cell(let cue, let row) = geometry.hit(x: Double(point.x), y: Double(point.y), scrollX: scrollX, scrollY: scrollY) else { return nil }
        // "The headers and a "No channel" row take no drop."
        return grid.rows[row].exists ? (cue, row) : nil
    }

    /// Whether a cell would take what is dragged: one media item, or one file to import.
    private func takes(_ payload: DragPayload) -> Bool {
        guard model.editing.cannotEdit == nil else { return false }
        switch payload {
        case .media: return true
        case .files(let paths): return paths.count == 1 && model.cannotImport == nil
        default: return false
        }
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let payload = Dragging.payload(from: info.draggingPasteboard), takes(payload), let cell = cell(under: info) else {
            dropCell = nil
            return []
        }
        // "The cell under the pointer is outlined while it would take the drop."
        if dropCell?.cue != cell.cue || dropCell?.row != cell.row { dropCell = cell }
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropCell = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropCell = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropCell = nil }
        guard let payload = Dragging.payload(from: sender.draggingPasteboard), let cell = cell(under: sender) else { return false }
        return accept(payload, cue: cell.cue, row: cell.row)
    }

    /// Lands a drag on a cell, as letting go of it there would.
    @discardableResult
    func accept(_ payload: DragPayload, cue: Int, row: Int) -> Bool {
        guard takes(payload), grid.headers.indices.contains(cue), grid.rows.indices.contains(row), grid.rows[row].exists else { return false }
        let channel = grid.rows[row].channel
        switch payload {
        case .media(let id):
            // "A media item dragged from the Browser onto a cell writes it there".
            model.editing.pick(media: id, cue: cue, channel: channel)
            model.editing.click(cue: cue, row: .channel(channel))
            return true
        case .files:
            // "A file from the Finder dropped on a cell is imported, then written, as on a cue in show mode ...,
            // without the channel popover, since the cell names the channel."
            guard let section = model.editing.section else { return false }
            let header = grid.headers[cue]
            guard let drop = model.land(model.plan(payload, ontoCue: header, in: section), onCue: header, in: section) else { return false }
            model.write(drop, into: header, in: section, channel: channel)
            model.editing.click(cue: cue, row: .channel(channel))
            return true
        default:
            return false
        }
    }

    // MARK: - VoiceOver (Spec 11 §10)

    /// "The cue grid is a table. Its column headers are the cues ...; its row
    /// headers are the channels ...; and a cell says what the cue does
    /// there". Each is an element of its own, in the grid's reading order.
    /// The grid's parts to VoiceOver are out of date: they are built again when next asked for, so a layout, a scroll
    /// or a change of the list costs nothing until VoiceOver reads them (Adam's order of 2026-12-05, Area 20: "in
    /// place ... VoiceOver elements").
    private func rebuildAccessibility() {
        elements = nil
    }

    /// The grid's parts to VoiceOver, built when asked for.
    private var shownElements: [NSAccessibilityElement] {
        if let elements { return elements }
        let built = buildElements()
        elements = built
        return built
    }

    private func buildElements() -> [NSAccessibilityElement] {
        let g = geometry
        let catalog = model.store.catalog
        var built: [NSAccessibilityElement] = []
        func element(_ label: String, _ rect: NSRect, role: NSAccessibility.Role, menu: (@MainActor () -> Void)? = nil, press: (@MainActor () -> Void)? = nil) {
            let element = PressElement()
            element.onPress = press
            element.onShowMenu = menu
            element.setAccessibilityRole(role)
            element.setAccessibilityLabel(label)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
            built.append(element)
        }
        // Spec 11 §10 as corrected 2026-12-07 (Area 25) — "the band is a row of buttons, one a section, each saying its
        // name and its cues ("Chorus, section, cues 9 to 10"), with VoiceOver's menu action opening its menu".
        for run in grid.runs {
            element(SectionWording.band(run), NSRect(x: g.x(cue: run.first) - scrollX, y: 0, width: g.column * Double(run.count), height: CueGridGeometry.band),
                    role: .button, menu: { [weak self] in self?.showBandMenu(cue: run.first, event: nil) },
                    press: { [weak self] in self?.model.editing.clickBand(cue: run.first) })
        }
        for (index, header) in grid.headers.enumerated() {
            element(EditModeWording.header(header), NSRect(x: g.x(cue: index) - scrollX, y: CueGridGeometry.band, width: g.column, height: g.header), role: .button)
        }
        let left = CueGridGeometry.channelColumn
        let eye = CueGridGeometry.eyeWidth
        let toggle = CueGridGeometry.attributesWidth
        for (rowIndex, row) in grid.rows.enumerated() {
            let y = g.y(row: rowIndex) - scrollY
            element(EditModeWording.rowSpoken(row), NSRect(x: 0, y: y, width: left - (row.exists ? eye + toggle : 0), height: g.cellHeight(rowIndex)),
                    role: .staticText)
            if row.exists {
                // Spec 11 §10 as corrected 2026-12-06 — "A row's Attributes toggle is a button that says its state".
                // "with VoiceOver's menu action opening its menu" (G-62).
                element(EditModeWording.attributesToggle(row), NSRect(x: left - eye - toggle, y: y, width: toggle, height: g.cellHeight(rowIndex)), role: .button,
                        menu: { [weak self] in self?.showLanesMenu(row: rowIndex) },
                        press: { [weak self] in self?.model.editing.toggleLanes(row: rowIndex) })
                element(EditModeWording.eye(row), NSRect(x: left - eye, y: y, width: eye, height: g.cellHeight(rowIndex)), role: .button)
            }
            for (cue, cell) in grid.cells[rowIndex].enumerated() {
                element(EditModeWording.cell(cell, cue: cue + 1, row: row, catalog: catalog),
                        NSRect(x: g.x(cue: cue) - scrollX, y: y, width: g.column, height: g.cellHeight(rowIndex)), role: .button)
            }
            // "each lane's header is an element that says its attribute and the channel's default, and each lane's cell
            // what it shows at that cue ..., or the default, a press opening its popover as a click does".
            for (index, lane) in row.lanes.prefix(g.laneCount(rowIndex)).enumerated() {
                let laneY = y + g.cellHeight(rowIndex) + Double(index) * CueGridGeometry.laneHeight
                element(EditModeWording.laneHeader(lane, catalog: catalog), NSRect(x: 0, y: laneY, width: left, height: CueGridGeometry.laneHeight), role: .staticText)
                for (cue, mark) in lane.marks.enumerated() where cue < grid.headers.count {
                    element(EditModeWording.trackingSpoken(mark, kind: lane.kind, cue: grid.headers[cue].number, row: row,
                                                           from: mark.settingCue(at: cue).map { grid.headers[$0].number }, catalog: catalog),
                            NSRect(x: g.x(cue: cue) - scrollX, y: laneY, width: g.column, height: CueGridGeometry.laneHeight), role: .button,
                            press: { [weak self] in self?.clickLane(cue: cue, row: rowIndex, lane: index) })
                }
            }
        }
        return built
    }

    override func accessibilityChildren() -> [Any]? { shownElements }

    /// What VoiceOver reads, in order, for a test.
    var spoken: [String] { shownElements.compactMap { $0.accessibilityLabel() } }

    // MARK: - Drawing

    private func picture(_ file: String?) -> NSImage? {
        guard let file, let root = machineRoot else { return nil }
        return PictureStore.shared.picture(at: root.appendingPathComponent(file)) { [weak self] _ in self?.needsDisplay = true }
    }

    private func text(_ string: String, in rect: NSRect, size: AppFonts.Size = .small, weight: AppFonts.Weight = .regular, color: NSColor,
                      alignment: NSTextAlignment = .left, lines: Int = 1, mono: Bool = false) {
        guard rect.width > 4, rect.height > 4, !string.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        let font = AppFonts.font(size, weight, digits: mono ? .tabular : .proportional)
        let options: NSString.DrawingOptions = lines == 1 ? [.usesLineFragmentOrigin, .truncatesLastVisibleLine] : [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        (string as NSString).draw(with: rect, options: options, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style], context: nil)
    }

    /// Draws a picture to fill `rect`, cut to its shape.
    private func fillPicture(_ image: NSImage, in rect: NSRect) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = max(rect.width / size.width, rect.height / size.height)
        let drawn = NSRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
        image.draw(in: drawn, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    /// The small mark that says a cell carries attribute writes: a diamond, so it isn't told by color alone.
    private func mark(at center: NSPoint) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: center.x, y: center.y - 4))
        path.line(to: NSPoint(x: center.x + 4, y: center.y))
        path.line(to: NSPoint(x: center.x, y: center.y + 4))
        path.line(to: NSPoint(x: center.x - 4, y: center.y))
        path.close()
        Palette.browsing.setFill()
        path.fill()
    }

    private func drawTile(_ cell: CueGridCell, in tile: NSRect, showsText: Bool) {
        let shape = NSBezierPath(roundedRect: tile, xRadius: 4, yRadius: 4)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        var missing = false
        switch cell.content {
        case .media(_, let item)?:
            Palette.strong.setFill()
            tile.fill()
            if let image = picture(item?.tile) { fillPicture(image, in: tile) }
            if let item { missing = item.overlay != .none } else { missing = true }
            if showsText {
                let name = item?.name ?? Strings.text(.editCellMissing)
                Palette.pictureShadow.setFill()
                NSRect(x: tile.minX, y: tile.maxY - 18, width: tile.width, height: 18).fill()
                text(name, in: NSRect(x: tile.minX + 6, y: tile.maxY - 16, width: tile.width - 12, height: 14), color: Palette.onPicture)
            }
        case .text(let words)?:
            Palette.picture.setFill()
            tile.fill()
            if showsText {
                text(words, in: tile.insetBy(dx: 8, dy: 6), weight: .semibold, color: Palette.onPicture, alignment: .center, lines: 3)
            }
        case .slide?, .input?:
            Palette.strong.setFill()
            tile.fill()
            if showsText, let content = cell.content {
                text(EditModeWording.content(content), in: NSRect(x: tile.minX + 6, y: tile.midY - 7, width: tile.width - 12, height: 14), color: Palette.dimText, alignment: .center)
            }
        case nil:
            break
        }
        NSGraphicsContext.restoreGraphicsState()
        var isText = false
        if case .text? = cell.content { isText = true }
        (missing ? Palette.live : (isText ? Palette.markLine : Palette.hairline)).setStroke()
        shape.lineWidth = 1
        if missing { shape.setLineDash([4, 3], count: 2, phase: 0) }
        shape.stroke()
        guard showsText else { return }
        // "A badge in the tile's corner gives the transition rider's duration, and a mark beside it says the write carries other riders."
        var right = tile.maxX - 4
        if let ms = cell.badgeMs {
            let words = EditModeWording.badge(ms: ms)
            let width = ceil((words as NSString).size(withAttributes: [.font: AppFonts.font(.small)]).width) + 10
            let badge = NSRect(x: right - width, y: tile.minY + 4, width: width, height: 16)
            Palette.pictureShadow.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 8, yRadius: 8).fill()
            text(words, in: NSRect(x: badge.minX, y: badge.minY + 1.5, width: width, height: 13), color: Palette.text, alignment: .center)
            right = badge.minX - 4
        }
        if cell.hasMark { mark(at: NSPoint(x: right - 5, y: tile.minY + 12)) }
    }

    private func drawCell(_ cell: CueGridCell, in rect: NSRect, folded: Bool, showsText: Bool) {
        let mid = rect.midY
        let bar = Palette.holdBar
        switch cell.state {
        case .write:
            if cell.hasTail {
                bar.setFill()
                NSRect(x: rect.maxX - 8, y: mid - 1.5, width: 8, height: 3).fill()
            }
            if folded {
                // "In a folded row a write is a strip of its tile".
                let strip = NSRect(x: rect.minX + 5, y: mid - 6, width: rect.width - 10, height: 12)
                let path = NSBezierPath(roundedRect: strip, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
                if case .text? = cell.content {
                    Palette.picture.setFill()
                    path.fill()
                    Palette.markLine.setStroke()
                } else {
                    Palette.strong.setFill()
                    path.fill()
                    if case .media(_, let item)? = cell.content, let image = picture(item?.tile) {
                        NSGraphicsContext.saveGraphicsState()
                        path.addClip()
                        fillPicture(image, in: strip)
                        NSGraphicsContext.restoreGraphicsState()
                    }
                    Palette.hairline.setStroke()
                }
                path.lineWidth = 1
                path.stroke()
                if cell.hasMark { mark(at: NSPoint(x: strip.maxX - 6, y: mid)) }
            } else {
                let width = rect.width - 12
                drawTile(cell, in: NSRect(x: rect.minX + 6, y: rect.minY + 6, width: width, height: width * 9 / 16), showsText: showsText)
            }
        case .hold:
            // "a bar through the cell while the channel holds something there, and nothing while it holds nothing".
            if cell.isHolding {
                bar.setFill()
                NSRect(x: rect.minX, y: mid - 1.5, width: rect.width, height: 3).fill()
            }
            if cell.hasMark { mark(at: NSPoint(x: rect.midX, y: mid)) }
        case .clear:
            // "the bar ends at a cap in the cell's middle, with the word "Clear"".
            if cell.endsBar {
                bar.setFill()
                NSRect(x: rect.minX, y: mid - 1.5, width: rect.width / 2, height: 3).fill()
            }
            let capHeight: CGFloat = folded ? 12 : 16
            Palette.dimText.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.midX - 1, y: mid - capHeight / 2, width: 2, height: capHeight), xRadius: 1, yRadius: 1).fill()
            if !folded, showsText {
                text(Strings.text(.editCuesClear), in: NSRect(x: rect.midX + 8, y: mid - 7, width: rect.width / 2 - 10, height: 14), color: Palette.dimText)
            }
            if cell.hasMark { mark(at: NSPoint(x: rect.midX - 10, y: mid)) }
        }
    }

    /// Spec 11 §4, "Tracking" (G-45) — one lane's mark at one cue: "the cue that sets the attribute shows a block with
    /// its value ...; a line carries it through each cue after that holds it"; "A `once` value's block is outlined and
    /// its line dashed"; "a redundant write's block is amber".
    private func drawLane(_ mark: TrackingLane.Mark, in rect: NSRect, showsText: Bool) {
        let mid = rect.midY
        switch mark {
        case .none:
            break
        case .carried(_, let isOnce):
            let line = NSBezierPath()
            line.move(to: NSPoint(x: rect.minX, y: mid))
            line.line(to: NSPoint(x: rect.maxX, y: mid))
            line.lineWidth = 2
            if isOnce { line.setLineDash([4, 3], count: 2, phase: 0) }
            Palette.markLine.setStroke()
            line.stroke()
        case .set(let attribute, let isRedundant):
            let block = NSRect(x: rect.minX + 3, y: rect.minY + 3, width: rect.width - 3, height: rect.height - 6)
            let shape = NSBezierPath(roundedRect: block, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
            let once = attribute.scope == .once
            if isRedundant {
                (once ? Palette.browsingTint : Palette.browsingTintPressed).setFill()
                shape.fill()
                Palette.browsingEdge.setStroke()
            } else {
                (once ? Palette.panel : Palette.strong).setFill()
                shape.fill()
                (once ? Palette.dimText : Palette.hairlineStrong).setStroke()
            }
            shape.lineWidth = 1
            if once { shape.setLineDash([3, 2], count: 2, phase: 0) }
            shape.stroke()
            if showsText {
                text(EditModeWording.value(attribute, catalog: model.store.catalog), in: NSRect(x: block.minX + 6, y: block.midY - 7, width: block.width - 10, height: 14),
                     color: isRedundant ? Palette.browsingText : Palette.text)
            }
        }
    }

    /// Spec 11 §4, "Attributes" (corrected 2026-12-06) — the row's toggle: "Spec 10 §4's small icon button, its symbol
    /// dim while off and in the text color on the strong fill while on". Centered in its slot beside the eye.
    private func drawAttributesToggle(on: Bool, in slot: NSRect) {
        let side = Kit.Height.small
        let box = NSRect(x: slot.midX - side / 2, y: slot.midY - side / 2, width: side, height: side)
        if on {
            let shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
            Palette.strong.setFill()
            shape.fill()
            Palette.hairlineStrong.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
        guard let symbol = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: AppFonts.Size.small.points, weight: .regular)) else { return }
        let tint = on ? Palette.text : Palette.dimText
        let tinted = NSImage(size: symbol.size, flipped: false) { bounds in
            symbol.draw(in: bounds)
            tint.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: box.midX - symbol.size.width / 2, y: box.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
    }

    /// Spec 11 §4, "Attributes" (as corrected 2026-12-06, G-71) — "Each lane's header, in the channel column, names its
    /// attribute at the label's edge", dim.
    private func drawLaneHeader(_ lane: TrackingLane, in rect: NSRect) {
        let labelX = CGFloat(CueGridGeometry.labelX)
        text(EditModeWording.name(lane.kind), in: NSRect(x: labelX, y: rect.midY - 7, width: rect.maxX - labelX - 8, height: 14), color: Palette.dimText)
    }

    /// Spec 11 §4, "Attributes" (G-69, G-70, G-72) — "Where nothing written holds, the lane shows the channel's default
    /// ...: its words where it begins to hold (the list's first cue, a reset, or a `once` value falling back to it) ...
    /// drawn quiet, its words in the dim color with no box and no line after them, so a line in a lane always means a
    /// written value has taken over from the default." At a cue that only holds it, nothing.
    private func drawDefault(_ lane: TrackingLane, begins: Bool, in rect: NSRect, showsText: Bool) {
        guard begins, showsText else { return }
        drawDefaultWords(lane, in: rect)
    }

    /// The default's words where it begins, at a written block's words' edge.
    private func drawDefaultWords(_ lane: TrackingLane, in rect: NSRect, clearing: Bool = false) {
        let words = EditModeWording.laneDefault(lane, catalog: model.store.catalog)
        let width = min(ceil((words as NSString).size(withAttributes: [.font: AppFonts.font(.small)]).width) + 1, rect.width - 14)
        if clearing {
            // Pinned over its own words, still showing in part beside the channel column: the lane's well under the
            // pinned words alone, so the selected column's wash beside them stays.
            Palette.well.setFill()
            NSRect(x: rect.minX + 3, y: rect.minY + 3, width: width + 6 + CGFloat(Kit.Space.tight), height: rect.height - 6).fill()
        }
        text(words, in: NSRect(x: rect.minX + 9, y: rect.midY - 7, width: width, height: 14), color: Palette.dimText)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let g = geometry
        let grid = self.grid
        let column = CGFloat(g.column)
        let headerTop = CGFloat(CueGridGeometry.band)
        let headerHeight = CGFloat(g.header)
        let top = headerTop + headerHeight
        let left = CGFloat(CueGridGeometry.channelColumn)
        let selected = Set(grid.headers.indices.filter { selection.cues.contains(grid.headers[$0].uuid) })
        let showsText = g.showsText
        func x(_ cue: Int) -> CGFloat { CGFloat(g.x(cue: cue) - scrollX) }
        let visible = grid.headers.indices.filter { x($0) + column > left && x($0) < bounds.width }

        // The cells, under the fixed parts.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: left, y: top, width: max(0, bounds.width - left), height: max(0, bounds.height - top))).addClip()
        for (rowIndex, row) in grid.rows.enumerated() {
            let y = CGFloat(g.y(row: rowIndex) - scrollY)
            let height = CGFloat(g.cellHeight(rowIndex))
            let lanes = g.laneCount(rowIndex)
            guard y + CGFloat(g.rowHeight(rowIndex)) > top, y < bounds.height else { continue }
            // Spec 11 §4, "Attributes" — the row's lanes, under its cells.
            if lanes > 0 {
                let laneHeight = CGFloat(CueGridGeometry.laneHeight)
                let area = NSRect(x: left, y: y + height, width: max(0, bounds.width - left), height: laneHeight * CGFloat(lanes))
                Palette.well.setFill()
                area.fill()
                // "a selected cue's blue wash runs through them".
                Palette.selectionWash.setFill()
                for cue in visible where selected.contains(cue) {
                    NSRect(x: x(cue), y: area.minY, width: column, height: area.height).fill()
                }
                // The lane's cell a chip popover hangs from, while it is open.
                if let anchor = anchoredLane, anchor.row == rowIndex, anchor.lane < lanes, host?.prompt != nil {
                    Palette.selectionTint.setFill()
                    NSRect(x: x(anchor.cue), y: area.minY + laneHeight * CGFloat(anchor.lane), width: column, height: laneHeight).fill()
                }
                for (index, lane) in row.lanes.prefix(lanes).enumerated() {
                    let laneY = y + height + laneHeight * CGFloat(index)
                    for cue in visible where cue < lane.marks.count {
                        let rect = NSRect(x: x(cue), y: laneY, width: column, height: laneHeight)
                        if lane.marks[cue] == .none {
                            // G-69 — the default, where nothing written holds.
                            drawDefault(lane, begins: lane.startsDefault(at: cue), in: rect, showsText: showsText)
                        } else {
                            drawLane(lane.marks[cue], in: rect, showsText: showsText)
                        }
                    }
                    // G-65 — "the block of a value, or the default's words, that still carries into the first column in
                    // view stays pinned at the lanes' left edge, as a timeline's header does, until its line ends or the
                    // next block pushes it off".
                    if let pin = lane.pinned(firstInView: g.firstCue(scrollX: scrollX)),
                       let pinned = g.pinnedX(from: pin.from, end: pin.end, scrollX: scrollX) {
                        let rect = NSRect(x: CGFloat(pinned), y: laneY, width: column, height: laneHeight)
                        if lane.marks[pin.from] == .none {
                            // The default's words alone; cleared under only while its own words still show in part.
                            let ownShows = g.x(cue: pin.from) - scrollX + g.column > CueGridGeometry.channelColumn
                            if showsText { drawDefaultWords(lane, in: rect, clearing: ownShows) }
                        } else {
                            // Over the line it pins above: the lane's well under the block first.
                            Palette.well.setFill()
                            NSRect(x: rect.minX + 3, y: rect.minY + 3, width: rect.width - 3, height: rect.height - 6).fill()
                            drawLane(lane.marks[pin.from], in: rect, showsText: showsText)
                        }
                    }
                }
                // "A hidden row's lanes dim with its cells".
                if row.isHidden {
                    Palette.dimmed.setFill()
                    area.fill()
                }
                Palette.hairline.setFill()
                NSRect(x: left, y: area.maxY - 1, width: area.width, height: 1).fill()
            }
            for cue in visible {
                let rect = NSRect(x: x(cue), y: y, width: column, height: height)
                if selected.contains(cue) {
                    Palette.selectionWash.setFill()
                    rect.fill()
                }
                drawCell(grid.cells[rowIndex][cue], in: rect, folded: row.isFolded, showsText: showsText)
                // Spec 11 §4 — a hidden row's "cells dim".
                if row.isHidden {
                    Palette.dimmed.setFill()
                    rect.fill()
                }
                Palette.hairline.setFill()
                NSRect(x: rect.maxX - 1, y: y, width: 1, height: height).fill()
                NSRect(x: rect.minX, y: rect.maxY - 1, width: column, height: 1).fill()
                let isSelected = selected.contains(cue) && selection.row == .channel(row.channel)
                let isDrop = dropCell?.cue == cue && dropCell?.row == rowIndex
                if isDrop {
                    Palette.selectionTint.setFill()
                    rect.fill()
                }
                if isSelected || isDrop {
                    Palette.selection.setStroke()
                    let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
                    path.lineWidth = 2 * Look.outlineScale
                    path.stroke()
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        // The channel column, fixed at the left.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: 0, y: top, width: left, height: max(0, bounds.height - top))).addClip()
        for (rowIndex, row) in grid.rows.enumerated() {
            let y = CGFloat(g.y(row: rowIndex) - scrollY)
            let height = CGFloat(g.cellHeight(rowIndex))
            let lanes = g.laneCount(rowIndex)
            guard y + CGFloat(g.rowHeight(rowIndex)) > top, y < bounds.height else { continue }
            let rect = NSRect(x: 0, y: y, width: left, height: height)
            (selection.row == .channel(row.channel) ? Palette.raised : Palette.panel).setFill()
            rect.fill()
            // Spec 11 §4, "Attributes" — "each lane's header has room to name its attribute at the label's edge and show
            // the channel's default at the column's right as a quiet tag".
            if lanes > 0 {
                let laneHeight = CGFloat(CueGridGeometry.laneHeight)
                Palette.panel.setFill()
                NSRect(x: 0, y: rect.maxY, width: left, height: laneHeight * CGFloat(lanes)).fill()
                for (index, lane) in row.lanes.prefix(lanes).enumerated() {
                    drawLaneHeader(lane, in: NSRect(x: 0, y: rect.maxY + laneHeight * CGFloat(index), width: left, height: laneHeight))
                }
                Palette.hairline.setFill()
                NSRect(x: 0, y: rect.maxY + laneHeight * CGFloat(lanes) - 1, width: left, height: 1).fill()
            }
            // The fold control: an arrow that points across while the row is folded and down while it is open.
            let arrow = NSBezierPath()
            if row.isFolded {
                arrow.move(to: NSPoint(x: 12, y: rect.midY - 4))
                arrow.line(to: NSPoint(x: 17, y: rect.midY))
                arrow.line(to: NSPoint(x: 12, y: rect.midY + 4))
            } else {
                arrow.move(to: NSPoint(x: 10, y: rect.midY - 2.5))
                arrow.line(to: NSPoint(x: 18, y: rect.midY - 2.5))
                arrow.line(to: NSPoint(x: 14, y: rect.midY + 3))
            }
            arrow.close()
            Palette.dimText.setFill()
            arrow.fill()
            text(String(row.channel), in: NSRect(x: 24, y: rect.midY - 7, width: 18, height: 14), color: Palette.dimText, alignment: .right, mono: true)
            let eye = CGFloat(CueGridGeometry.eyeWidth)
            let toggle = CGFloat(CueGridGeometry.attributesWidth)
            let labelX = CGFloat(CueGridGeometry.labelX)
            text(EditModeWording.row(row), in: NSRect(x: labelX, y: rect.midY - 7, width: left - labelX - 8 - (row.exists ? eye - 6 + toggle : 0), height: 14),
                 color: !row.exists ? Palette.browsing : (row.isFolded || row.isHidden ? Palette.dimText : Palette.text))
            // Spec 11 §4, "Attributes" — "beside its eye, an Attributes toggle ... Spec 10 §4's small icon button, its
            // symbol dim while off and in the text color on the strong fill while on; it stays drawn and takes clicks on a
            // folded row". A "No channel" row has none.
            if row.exists {
                drawAttributesToggle(on: row.showsLanes, in: NSRect(x: left - eye - toggle, y: rect.midY - toggle / 2, width: toggle, height: toggle))
            }
            // Spec 11 §4 — "an eye that hides the channel from the Preview monitor's picture alone, as a timeline hides a track".
            if row.exists, let symbol = NSImage(systemSymbolName: row.isHidden ? "eye.slash" : "eye", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: AppFonts.Size.small.points, weight: .regular)) {
                let tint = row.isHidden ? Palette.browsing : Palette.dimText
                let tinted = NSImage(size: symbol.size, flipped: false) { bounds in
                    symbol.draw(in: bounds)
                    tint.set()
                    bounds.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: NSRect(x: left - eye + (eye - symbol.size.width) / 2, y: rect.midY - symbol.size.height / 2,
                                       width: symbol.size.width, height: symbol.size.height))
            }
            Palette.hairline.setFill()
            NSRect(x: 0, y: rect.maxY - 1, width: left, height: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // The band and the headers, fixed at the top.
        Palette.panel.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: top).fill()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: left, y: 0, width: max(0, bounds.width - left), height: top)).addClip()
        // Spec 11 §4 as corrected 2026-12-07 (Area 25) — "over each section (Spec 7 §2), a rule of its color (Spec 10 §6)
        // that stops 4 points short of the section's end, so two neighbors part, and at its start the section's name in a
        // tag of that color, 8 points in, held at the band's left edge while any of the section is in view".
        for run in grid.runs {
            let rect = NSRect(x: x(run.first), y: 0, width: column * CGFloat(run.count), height: headerTop)
            guard rect.maxX > left, rect.minX < bounds.width else { continue }
            let hue = SectionMark.color(run.hue) ?? Palette.faintText
            hue.setFill()
            NSRect(x: rect.minX, y: 0, width: max(0, rect.width - SectionMark.ruleGap), height: SectionMark.ruleHeight).fill()
            let tagX = max(rect.minX, left) + SectionMark.bandTagX
            let tag = SectionMark.rect(for: run.name, at: NSPoint(x: tagX, y: SectionMark.bandTagY), maxWidth: rect.maxX - SectionMark.ruleGap - tagX)
            SectionMark.draw(run.name, hue: hue, in: tag)
            Palette.hairline.setFill()
            NSRect(x: rect.maxX - 1, y: 0, width: 1, height: headerTop).fill()
        }
        for cue in visible {
            let header = grid.headers[cue]
            let rect = NSRect(x: x(cue), y: headerTop, width: column, height: headerHeight)
            if selected.contains(cue) {
                Palette.selectionTint.setFill()
                rect.fill()
            }
            // The line with its number, the live dot and its trigger.
            let number = String(header.number)
            text(number, in: NSRect(x: rect.minX + 8, y: rect.minY + 7, width: column - 16, height: 14), color: Palette.dimText, mono: true)
            let numberWidth = ceil((number as NSString).size(withAttributes: [.font: AppFonts.font(.small, .regular, digits: .tabular)]).width)
            if header.isLive {
                Palette.live.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.minX + 8 + numberWidth + 5, y: rect.minY + 10.5, width: 7, height: 7)).fill()
            }
            if showsText {
                // The trigger takes what the number and the dot leave of the line.
                let from = rect.minX + 8 + numberWidth + (header.isLive ? 18 : 6)
                text(ShowWording.trigger(header), in: NSRect(x: from, y: rect.minY + 7, width: max(0, rect.maxX - 8 - from), height: 14),
                     color: header.isArmed ? Palette.browsing : Palette.dimText, alignment: .right)
            }
            // "the cue's thumbnail on the thumbnail stack ..., which stands where a title would".
            let thumb = NSRect(x: rect.minX + 8, y: rect.minY + 26, width: column - 16, height: (column - 16) * 9 / 16)
            let shape = NSBezierPath(roundedRect: thumb, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
            Palette.well.setFill()
            shape.fill()
            if let image = picture(header.thumbnail) {
                NSGraphicsContext.saveGraphicsState()
                shape.addClip()
                let size = image.size
                let scale = min(thumb.width / max(1, size.width), thumb.height / max(1, size.height))
                image.draw(in: NSRect(x: thumb.midX - size.width * scale / 2, y: thumb.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
                NSGraphicsContext.restoreGraphicsState()
            } else if showsText, let words = header.text {
                // Until the engine's file arrives, the cue's text on black, as the show grid shows it.
                text(words, in: thumb.insetBy(dx: 6, dy: 4), color: Palette.dimText, alignment: .center, lines: 3)
            }
            Palette.hairline.setStroke()
            shape.lineWidth = 1
            shape.stroke()
            if showsText {
                text(header.label, in: NSRect(x: rect.minX + 8, y: thumb.maxY + 4, width: column - 16, height: 14),
                     color: selected.contains(cue) ? Palette.text : Palette.dimText)
            }
            Palette.hairline.setFill()
            NSRect(x: rect.maxX - 1, y: headerTop, width: 1, height: headerHeight).fill()
            // "The live cue's header is underlined in red; a selected cue's is underlined in blue".
            if header.isLive {
                Palette.live.setFill()
                NSRect(x: rect.minX, y: rect.maxY - (selected.contains(cue) ? 4 : 2), width: column - 1, height: 2).fill()
            }
            if selected.contains(cue) {
                Palette.selection.setFill()
                NSRect(x: rect.minX, y: rect.maxY - 2, width: column - 1, height: 2).fill()
                if selection.row == .header, window?.firstResponder === self {
                    Palette.selection.setStroke()
                    let ring = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
                    ring.lineWidth = 2 * Look.outlineScale
                    ring.stroke()
                }
            }
        }
        // "After the last cue, a + header adds a cue at the end."
        let addX = x(grid.headers.count)
        if addX < bounds.width {
            let box = NSRect(x: addX + (CGFloat(CueGridGeometry.addColumn) - 36) / 2, y: headerTop + (headerHeight - 36) / 2, width: 36, height: 36)
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            Palette.hairlineStrong.setStroke()
            path.lineWidth = 1
            path.setLineDash([3, 2], count: 2, phase: 0)
            path.stroke()
            text("+", in: NSRect(x: box.minX, y: box.midY - 12, width: 36, height: 22), size: .title, color: Palette.dimText, alignment: .center)
        }
        // A header being dragged: where it would land.
        if let reorder {
            Palette.selection.setFill()
            NSRect(x: x(reorder.before) - 1, y: headerTop, width: 2, height: headerHeight).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // The corner, and the lines where the fixed parts meet what scrolls.
        Palette.panel.setFill()
        NSRect(x: 0, y: 0, width: left, height: top).fill()
        // Spec 10 §4 — "Section heading | Small, semibold, small capitals tracked 6%, dim".
        let heading = NSAttributedString(string: Strings.text(.editCuesChannelHeading).uppercased(), attributes: [
            .kern: Kit.headingTracking, .font: AppFonts.font(.small, .semibold), .foregroundColor: Palette.dimText,
        ])
        heading.draw(at: NSPoint(x: 12, y: headerTop + (headerHeight - 13) / 2))
        Palette.hairline.setFill()
        NSRect(x: 0, y: headerTop - 1, width: bounds.width, height: 1).fill()
        NSRect(x: 0, y: top - 1, width: bounds.width, height: 1).fill()
        Palette.hairlineStrong.setFill()
        NSRect(x: left - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// One of the grid's parts to VoiceOver whose press does what a click does: a row's Attributes toggle, and a lane's cell,
/// "a press opening its popover as a click does" (Spec 11 §10 as corrected 2026-12-06).
private final class PressElement: NSAccessibilityElement {
    var onPress: (@MainActor () -> Void)?
    /// A row's Attributes toggle: "VoiceOver's menu action opening its menu" (Spec 11 §10, G-62).
    var onShowMenu: (@MainActor () -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        MainActor.assumeIsolated { onPress() }
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let onShowMenu else { return false }
        MainActor.assumeIsolated { onShowMenu() }
        return true
    }
}
