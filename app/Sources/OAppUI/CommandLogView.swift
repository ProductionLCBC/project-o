// OAppUI — Spec 10 §9 as corrected 2026-12-08 (Area 28): the command log, a panel over the command bar of what the
// engine runs; drawn in docs/mockups/command-log.mockup.html.

import AppKit
import OApp
import OCore

/// Spec 10 §9 as corrected 2026-12-08 (Area 28) — "While the command bar is on, in show mode, a panel at the top of
/// the center, over the bar, shows what the engine runs: each line of its command log as the `commands` topic sends it
/// (§3, Spec 2 §9), whatever its source ..., and each refusal, from any source, as it happens."
///
/// "Its first row, 12 points from its top and sides, holds "Command Log" and the count of lines ...; then, at the
/// right, Sources (a picker button), a search field and the – button. Under that row, the lines, the newest at the
/// foot, by the bar." The lines are a table (§15: "The command log is a table whose rows say their time, source,
/// command and result"), one row a line, each drawn by a `CommandLogLineView`.
@MainActor
final class CommandLogView: Surface, NSTableViewDataSource, NSTableViewDelegate {
    private let model: ShowModel
    let title = Kit.label(Strings.text(.logTitle), .body, weight: .semibold)
    let count = Kit.label("", .body, color: Palette.dimText, digits: .tabular)
    /// "Sources opens a menu of checkable items: Show All, then Cue, Macro, ..., then Notes".
    let sources = PickerPopUp(pullsDown: true)
    let search = ShowSearchField(frame: .zero)
    /// "The – button collapses the log to its first row and + opens it again, so the button never moves".
    let collapse = FlatButton("", style: .bare)
    let table = CommandLogTable()
    let scroll = NSScrollView()
    /// The rows shown, as the model made them last.
    private(set) var rows: [CommandLogModel.Row] = []
    /// The selected lines, by what they are, so a line that comes or goes never moves the selection.
    private(set) var selected: Set<Int> = []
    /// "puts its command in the bar, unsent, the bar taking the focus with the caret at the end": the window's.
    var onPutInBar: ((String) -> Void)?
    /// Where ⌘C puts the lines; a test gives a pasteboard of its own.
    var pasteboard: () -> NSPasteboard = { .general }
    /// How a line's menu is shown, at a point in the table; a test reads the menu in its place.
    var showMenu: (NSMenu, NSView, NSPoint) -> Void = { menu, view, point in
        menu.popUp(positioning: nil, at: point, in: view)
    }

    // MARK: Following (G-148)

    /// Whether the lines stand at their foot: the operator hasn't scrolled back from it.
    private(set) var isPinned = true
    /// When the pointer last moved over the lines, on the app's clock.
    private var lastMove = -Double.infinity
    private var catchUp: (any ClockTask)?
    private var tracking: NSTrackingArea?

    // MARK: What was drawn last, so only what changed is drawn again

    private var shownFilter: CommandLogFilter?
    private var shownSearch: String?
    private var shownOpen: Bool?
    /// The numbers the count's words were made from.
    private var countFor: (shown: Int, total: Int)?
    private(set) var columns = CommandLogLineView.Columns()
    /// A change came while the panel was hidden: it is drawn when it shows again.
    private(set) var isStale = false
    private var isReloading = false
    private var timeWords: [String: String] = [:]
    private var widths: [String: CGFloat] = [:]

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        fill = Palette.panel
        title.setAccessibilityLabel(Strings.text(.logTitle))
        sources.textSize = .body
        sources.setAccessibilityLabel(Strings.text(.logSourcesLabel))
        sources.target = self
        sources.action = #selector(sourceChosen)
        search.placeholderString = Strings.text(.logSearchPlaceholder)
        Kit.dressSearch(search)
        search.setAccessibilityLabel(Strings.text(.logSearchPlaceholder))
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searched)
        // "Escape clears it (G-145)."
        search.onEscape = { [weak self] in
            self?.search.stringValue = ""
            self?.model.searchCommandLog("")
        }
        collapse.symbolSize = AppFonts.Size.secondary.points
        collapse.onPress = { [weak self] in
            guard let self else { return }
            self.model.setCommandLogOpen(!self.model.settings.commandLogOpen)
        }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line"))
        column.resizingMask = []
        table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil
        table.rowHeight = CGFloat(CommandLogLayout.lineHeight)
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.focusRingType = .none
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = false
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(tableClicked)
        table.log = self
        table.setAccessibilityLabel(Strings.text(.logTitle))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        for view in [title, count, sources, search, collapse, scroll] as [NSView] { addSubview(view) }
        // The operator scrolling: the log holds still while scrolled back from its foot, and follows again at it.
        NotificationCenter.default.addObserver(forName: NSScrollView.didLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Drawing what the model holds

    /// Draws again what changed: the first row, and the lines. Hidden, the panel only notes that it is stale; "While
    /// the bar is off, and in edit mode, the panel isn't there".
    func refresh() {
        guard !isHiddenOrHasHiddenAncestor else {
            isStale = true
            return
        }
        isStale = false
        let settings = model.settings
        let open = settings.commandLogOpen
        let filter = settings.commandLogFilter
        let query = model.commandLogSearch
        // A change of what is shown starts the log at its foot again, following.
        let reset = filter != shownFilter || query != shownSearch || open != shownOpen
        if filter != shownFilter { buildSources(filter) }
        if open != shownOpen {
            collapse.symbol = open ? "minus" : "plus"
            collapse.title = Strings.text(open ? .logCollapse : .logOpen)
            // "collapsed, Sources and the search are disabled and keep what they hold."
            sources.isEnabled = open
            search.isEnabled = open
            scroll.isHidden = !open
            needsLayout = true
        }
        if search.stringValue != query, search.currentEditor() == nil { search.stringValue = query }
        shownFilter = filter
        shownSearch = query
        shownOpen = open
        let fresh = model.commandLogRows
        // ""312 lines", or "12 of 312 lines" while the filter or the search hides some".
        let shown = fresh.reduce(0) { $0 + ($1.entry.isMark ? 0 : 1) }
        let total = model.store.commandLog.count
        // A fold counting on changes neither number: the words aren't made again.
        if countFor?.shown != shown || countFor?.total != total {
            countFor = (shown, total)
            count.stringValue = CommandLogWording.count(shown: shown, total: total)
            needsLayout = true
        }
        if reset { isPinned = true }
        // Collapsed, the lines don't show: the count alone is kept, and they are drawn again as the log opens.
        guard open else { return }
        show(fresh, force: reset)
    }

    /// The panel showed again: what changed while it was hidden is drawn now.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        if isStale { refresh() }
    }

    /// The rows, drawn again where they changed, and the lines placed: at the foot while following, else where they stood.
    private func show(_ fresh: [CommandLogModel.Row], force: Bool) {
        let measured = measure(fresh)
        let anchor = topAnchor()
        let sameLines = fresh.count == rows.count && zip(fresh, rows).allSatisfy { $0.id == $1.id }
        let before = rows
        rows = fresh
        isReloading = true
        if sameLines, measured == columns {
            // A fold counting on, a cue's label: only the rows that changed are drawn again, their views told the new
            // words where the table has made them (a fader's thirty a second remake nothing); a row not made yet is
            // made from them when it shows.
            for index in fresh.indices where fresh[index] != before[index] {
                if let line = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? CommandLogLineView { dress(line, row: index) }
            }
        } else {
            columns = measured
            table.reloadData()
        }
        let chosen = IndexSet(rows.indices.filter { selected.contains(rows[$0].id) })
        if table.selectedRowIndexes != chosen { table.selectRowIndexes(chosen, byExtendingSelection: false) }
        isReloading = false
        place(anchor: anchor, force: force)
    }

    /// §4's Log line: "The time in tabular digits and the source, both at secondary size and dim, each column as wide as
    /// its longest words, 12 apart".
    private func measure(_ rows: [CommandLogModel.Row]) -> CommandLogLineView.Columns {
        var columns = CommandLogLineView.Columns()
        for row in rows where !row.entry.isMark {
            columns.time = max(columns.time, width(time(row.entry.line.ts), CommandLogLineView.timeFont))
            if row.depth == 0 { columns.source = max(columns.source, width(CommandLogWording.source(row), CommandLogLineView.sourceFont)) }
        }
        return columns
    }

    /// A line's time words, kept by its `ts`: a line's time is formatted once, not each time the log is drawn.
    private func time(_ ts: String) -> String {
        if let words = timeWords[ts] { return words }
        if timeWords.count > 4 * CommandLogModel.capacity { timeWords = [:] }
        let words = CommandLogWording.time(ts)
        timeWords[ts] = words
        return words
    }

    private func width(_ words: String, _ font: NSFont) -> CGFloat {
        let key = font.fontName + "\u{1}" + words
        if let width = widths[key] { return width }
        if widths.count > 4 * CommandLogModel.capacity { widths = [:] }
        let width = ceil((words as NSString).size(withAttributes: [.font: font]).width)
        widths[key] = width
        return width
    }

    /// Spec 10 §9, "Sources" — "Show All, then Cue, Macro, Key, OSC, API, Command Bar, App, Auto, Startup and
    /// Shutdown, Restore and Engine, then Notes". "Its button reads "All Sources", one source's words, or "4 Sources"."
    private func buildSources(_ filter: CommandLogFilter) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // A pull-down shows its first item: the button's words.
        menu.addItem(NSMenuItem(title: CommandLogWording.sourcesButton(filter), action: nil, keyEquivalent: ""))
        let all = NSMenuItem(title: Strings.text(.logSourcesShowAll), action: nil, keyEquivalent: "")
        all.state = filter.showsEverySource ? .on : .off
        all.tag = SourceItem.showAll
        menu.addItem(all)
        menu.addItem(.separator())
        for item in CommandLogFilter.items {
            let entry = NSMenuItem(title: SourceWords.item(item), action: nil, keyEquivalent: "")
            entry.state = filter.isChecked(item) ? .on : .off
            entry.tag = SourceItem.source
            entry.representedObject = item
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let notes = NSMenuItem(title: Strings.text(.logSourcesNotes), action: nil, keyEquivalent: "")
        notes.state = filter.notes ? .on : .off
        notes.tag = SourceItem.notes
        menu.addItem(notes)
        sources.menu = menu
        sources.needsDisplay = true
        needsLayout = true
    }

    /// The tags of Sources' items.
    private enum SourceItem {
        static let showAll = 1
        static let source = 2
        static let notes = 3
    }

    @objc private func sourceChosen() {
        guard let item = sources.selectedItem else { return }
        choose(item)
    }

    /// Chooses one of Sources' items, as picking it in the menu does.
    func choose(_ item: NSMenuItem) {
        switch item.tag {
        case SourceItem.showAll: model.setCommandLogFilter { $0.showAll() }
        case SourceItem.source:
            guard let source = item.representedObject as? String else { return }
            model.setCommandLogFilter { $0.toggle(source) }
        case SourceItem.notes: model.setCommandLogFilter { $0.notes.toggle() }
        default: break
        }
    }

    /// Sources' item with these words, for a test.
    func sourcesItem(_ title: String) -> NSMenuItem? {
        sources.menu?.items.dropFirst().first { $0.title == title }
    }

    @objc private func searched() {
        model.searchCommandLog(search.stringValue)
    }

    // MARK: - Following (G-148)

    /// "The log follows the newest line, unless it has been scrolled back from its foot or the pointer has moved over
    /// it in the last second: then it holds still and catches up when the pointer leaves or rests, as the grid does".
    private var holdsForThePointer: Bool { model.now - lastMove < 1 }

    /// Whether the log follows its newest line now.
    var isFollowing: Bool { isPinned && !holdsForThePointer }

    /// The rows in view from the top, and where the first of them stood.
    private struct Anchor {
        var ids: [Int]
        var offset: CGFloat
    }

    private func topAnchor() -> Anchor? {
        guard !rows.isEmpty else { return nil }
        let clip = scroll.contentView.bounds
        let range = table.rows(in: clip)
        guard range.length > 0 else { return nil }
        let indexes = range.location..<min(rows.count, range.location + range.length)
        return Anchor(ids: indexes.map { rows[$0].id }, offset: table.rect(ofRow: range.location).minY - clip.minY)
    }

    /// At the foot while following; else the lines that were in view stay where they stood, "without moving the lines
    /// shown while it is scrolled back or under the pointer" (§4, Area 28).
    private func place(anchor: Anchor?, force: Bool) {
        guard model.settings.commandLogOpen else { return }
        if isPinned, force || !holdsForThePointer {
            scrollToFoot()
            return
        }
        if let anchor { restore(anchor) }
        if isPinned { scheduleCatchUp() }
    }

    private func restore(_ anchor: Anchor) {
        let height = CGFloat(CommandLogLayout.lineHeight)
        for (place, id) in anchor.ids.enumerated() {
            guard let index = rows.firstIndex(where: { $0.id == id }) else { continue }
            scroll(to: table.rect(ofRow: index).minY - anchor.offset - CGFloat(place) * height)
            return
        }
    }

    private var documentHeight: CGFloat { CGFloat(rows.count) * CGFloat(CommandLogLayout.lineHeight) }

    private func scroll(to y: CGFloat) {
        let clip = scroll.contentView
        let top = max(0, min(y, documentHeight - clip.bounds.height))
        guard clip.bounds.minY != top else { return }
        clip.scroll(to: NSPoint(x: 0, y: top))
        scroll.reflectScrolledClipView(clip)
    }

    private func scrollToFoot() {
        scroll(to: documentHeight)
    }

    /// Whether the lines stand at their foot.
    var isAtFoot: Bool {
        scroll.contentView.bounds.maxY >= documentHeight - 2
    }

    private func scrolled() {
        isPinned = isAtFoot
        if isPinned { scheduleCatchUp() }
    }

    private func scheduleCatchUp() {
        catchUp?.cancel()
        let wait = max(0, 1 - (model.now - lastMove)) + 0.02
        catchUp = model.later(wait) { [weak self] in self?.caughtUp() }
    }

    private func caughtUp() {
        catchUp = nil
        guard isPinned else { return }
        if holdsForThePointer { return scheduleCatchUp() }
        scrollToFoot()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: scroll.frame, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { pointerMoved() }
    override func mouseExited(with event: NSEvent) { pointerLeft() }

    /// The pointer moved over the lines: the log holds still for a second.
    func pointerMoved() {
        lastMove = model.now
    }

    /// "catches up when the pointer leaves".
    func pointerLeft() {
        lastMove = -.infinity
        catchUp?.cancel()
        catchUp = nil
        if isPinned, model.settings.commandLogOpen { scrollToFoot() }
    }

    // MARK: - The table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let line = (tableView.makeView(withIdentifier: CommandLogLineView.identifier, owner: nil) as? CommandLogLineView) ?? CommandLogLineView()
        dress(line, row: row)
        line.isSelected = tableView.isRowSelected(row)
        return line
    }

    /// A row's view given its words and its VoiceOver sentence.
    private func dress(_ line: CommandLogLineView, row: Int) {
        let item = rows[row]
        line.show(words(item), columns: columns)
        let parent = item.entry.parent.flatMap { model.store.commandLog.entry($0) }
        line.setAccessibilityLabel(CommandLogWording.voice(item, parent: parent))
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = CommandLogRowView()
        view.isMark = rows.indices.contains(row) && rows[row].entry.isMark
        return view
    }

    /// A mark is no line: it can't be selected.
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && !rows[row].entry.isMark
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading else { return }
        selected = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
    }

    /// What a row shows, in words.
    func words(_ row: CommandLogModel.Row) -> CommandLogLineView.Words {
        let entry = row.entry
        if entry.isMark { return CommandLogLineView.Words(mark: CommandLogWording.mark(entry)) }
        var words = CommandLogLineView.Words()
        words.time = time(entry.line.ts)
        words.source = CommandLogWording.source(row)
        words.command = CommandLogWording.command(entry.line)
        words.extras = [CommandLogWording.count(entry), CommandLogWording.fired(entry)].compactMap { $0 }
        words.result = CommandLogWording.result(entry.line)
        words.tone = CommandLogWording.tone(entry.line)
        words.isNote = entry.line.kind == .note
        words.isContext = row.isContext
        words.depth = row.depth
        words.timeTooltip = CommandLogWording.timeTooltip(entry)
        words.wholeCommand = CommandLogWording.commandWords(entry)
        return words
    }

    // MARK: - A click, the selection, the menu and the copy (G-146, G-147)

    @objc private func tableClicked() {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        clicked(row: table.clickedRow, modifiers: flags)
    }

    /// "A click on a line selects it and puts its command in the bar, unsent, the bar taking the focus with the caret at
    /// the end ...; a note puts nothing there. ⇧-click and ⌘-click select lines without touching the bar, the log taking
    /// the focus (G-146)." The table has selected what the click selects.
    private func clicked(row: Int, modifiers: NSEvent.ModifierFlags) {
        guard rows.indices.contains(row), !rows[row].entry.isMark else { return }
        if !modifiers.isDisjoint(with: [.shift, .command]) {
            window?.makeFirstResponder(table)
            return
        }
        if let text = CommandLogWording.barText(rows[row].entry), let onPutInBar {
            onPutInBar(text)
        } else {
            window?.makeFirstResponder(table)
        }
    }

    /// Clicks a row as the pointer would, with ⇧ or ⌘ or neither: the table's selection, then what the click does.
    func click(row: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard rows.indices.contains(row), !rows[row].entry.isMark else { return }
        if modifiers.contains(.shift), let anchor = table.selectedRowIndexes.last {
            let range = min(anchor, row)...max(anchor, row)
            table.selectRowIndexes(IndexSet(range.filter { !rows[$0].entry.isMark }), byExtendingSelection: false)
        } else if modifiers.contains(.command) {
            if table.isRowSelected(row) { table.deselectRow(row) } else { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: true) }
        } else {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        clicked(row: row, modifiers: modifiers)
    }

    /// The selected rows, as shown.
    var selectedRows: [CommandLogModel.Row] { rows.filter { selected.contains($0.id) && !$0.entry.isMark } }

    /// The line the keyboard's focus is on: the last one selected.
    private var focusedRow: CommandLogModel.Row? {
        let index = table.selectedRow
        return rows.indices.contains(index) && !rows[index].entry.isMark ? rows[index] : nil
    }

    /// "⌘C copies the selected lines as they are shown, one a row, a tab between the columns and two spaces a level
    /// before a command (G-147)."
    func copySelected() {
        let chosen = selectedRows
        guard !chosen.isEmpty else { return }
        let board = pasteboard()
        board.clearContents()
        board.setString(CommandLogWording.copyText(chosen), forType: .string)
    }

    /// "⌥Return puts the focused line's command in the bar" (§15).
    func putFocusedInBar() {
        guard let row = focusedRow, let text = CommandLogWording.barText(row.entry) else { return }
        onPutInBar?(text)
    }

    /// "A line's menu, on a secondary click or ⌃Return, holds Copy and Put in Command Bar."
    func lineMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copy = ClosureMenuItem(title: Strings.text(.logMenuCopy), key: "c") { [weak self] in self?.copySelected() }
        copy.isEnabled = !selectedRows.isEmpty
        let put = ClosureMenuItem(title: Strings.text(.logMenuPutInBar), key: "\r", modifiers: [.option]) { [weak self] in self?.putFocusedInBar() }
        put.isEnabled = selectedRows.count == 1 && focusedRow.flatMap { CommandLogWording.barText($0.entry) } != nil
        menu.addItem(copy)
        menu.addItem(put)
        return menu
    }

    /// A secondary click on a row: it is selected, unless it already was, and its menu opens.
    func menu(forRow row: Int) -> NSMenu? {
        guard rows.indices.contains(row), !rows[row].entry.isMark else { return nil }
        if !table.isRowSelected(row) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        return lineMenu()
    }

    /// Spec 10 §15 — "In the command log (§9), ⌥Return puts the focused line's command in the bar, ⌃Return opens the
    /// line's menu, and ⌘C copies the selected lines"; and, as in any focused list, "⌥ with the arrows moves the
    /// selection". Says whether the key was the log's.
    func handle(_ event: NSEvent) -> Bool {
        let stroke = KeyTap.stroke(event)
        guard let name = stroke.name else { return false }
        if stroke.command {
            guard name.key == "c", !name.alt, !name.ctrl, !name.shift else { return false }
            copySelected()
            return true
        }
        if name.alt, !name.ctrl, !name.shift {
            switch name.key {
            case "up": moveSelection(by: -1)
            case "down": moveSelection(by: 1)
            case "return", "space": putFocusedInBar()
            default: return false
            }
            return true
        }
        if name.ctrl, !name.alt, !name.shift, name.key == "return" {
            guard let row = focusedRow, let index = rows.firstIndex(where: { $0.id == row.id }) else { return true }
            let rect = table.rect(ofRow: index)
            showMenu(lineMenu(), table, NSPoint(x: rect.minX + 120, y: rect.maxY))
            return true
        }
        return false
    }

    /// "⌥ with the arrows moves the selection", over the lines, past a mark.
    private func moveSelection(by step: Int) {
        guard !rows.isEmpty else { return }
        var index = table.selectedRow
        if index < 0 { index = step > 0 ? -1 : rows.count }
        repeat { index += step } while rows.indices.contains(index) && rows[index].entry.isMark
        guard rows.indices.contains(index) else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        isPinned = isAtFoot
    }

    // MARK: - Layout (Spec 10 §9; §4's spacing rule)

    override func layout() {
        super.layout()
        let w = bounds.width
        let margin = CGFloat(CommandLogLayout.margin)
        let rowHeight = CGFloat(CommandLogLayout.rowControls)
        let gap = Kit.controlGap
        collapse.frame = NSRect(x: w - margin - rowHeight, y: margin, width: rowHeight, height: rowHeight)
        var right = collapse.frame.minX - gap
        let titleWidth = Kit.width(of: title)
        let countWidth = Kit.width(of: count)
        let pickerWidth = max(112, sources.fitting.width)
        // The search gives way first, down to half its width, and the count's words after it.
        let room = right - margin - titleWidth - gap - countWidth - gap - pickerWidth - gap
        let searchWidth = max(100, min(200, room))
        search.frame = NSRect(x: right - searchWidth, y: margin, width: searchWidth, height: rowHeight)
        right = search.frame.minX - gap
        sources.frame = NSRect(x: right - pickerWidth, y: margin, width: pickerWidth, height: rowHeight)
        right = sources.frame.minX - gap
        let labelHeight: CGFloat = 17
        let labelY = margin + (rowHeight - labelHeight) / 2
        title.frame = NSRect(x: margin, y: labelY, width: titleWidth, height: labelHeight)
        count.frame = NSRect(x: title.frame.maxX + gap, y: labelY, width: max(0, min(countWidth, right - title.frame.maxX - gap)), height: labelHeight)
        let inset = CGFloat(CommandLogLayout.listInset)
        let listTop = margin + rowHeight + margin
        scroll.frame = NSRect(x: inset, y: listTop, width: max(0, w - 2 * inset), height: max(0, bounds.height - listTop - margin))
        table.tableColumns.first?.width = scroll.contentSize.width
        // A height the divider or the window changed keeps the newest line at the foot while the log follows.
        if isFollowing, shownOpen == true { scrollToFoot() }
    }
}

/// The lines' table: the log's keys and its menu, and Edit ▸ Copy.
@MainActor
final class CommandLogTable: NSTableView {
    weak var log: CommandLogView?

    /// The arrows, Space and Return belong to the show keys (§9) and reach the window; Tab moves the focus on.
    override func keyDown(with event: NSEvent) {
        if log?.handle(event) == true { return }
        if KeyTap.stroke(event).name?.key == "tab" { return super.keyDown(with: event) }
        nextResponder?.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        log?.menu(forRow: row(at: convert(event.locationInWindow, from: nil)))
    }

    /// Edit ▸ Copy, ⌘C.
    @objc func copy(_ sender: Any?) {
        log?.copySelected()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return !(log?.selectedRows.isEmpty ?? true) }
        return super.validateUserInterfaceItem(item)
    }
}

/// A row's ground: the raised fill under the pointer, the selection's tint with its blue edge (§4's list row).
@MainActor
final class CommandLogRowView: NSTableRowView {
    var isMark = false
    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }
    private var tracking: NSTrackingArea?

    override var isSelected: Bool {
        didSet {
            for case let line as CommandLogLineView in subviews { line.isSelected = isSelected }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered, !isMark, !isSelected else { return }
        Palette.raised.setFill()
        bounds.fill()
    }

    /// "Selected, as a list row": the blue tint, a 2-point blue edge at its left.
    override func drawSelection(in dirtyRect: NSRect) {
        guard !isMark else { return }
        Palette.selectionTint.setFill()
        bounds.fill()
        Palette.selection.setFill()
        NSRect(x: 0, y: 0, width: 2, height: bounds.height).fill()
    }
}

/// Spec 10 §4's Log line — "a list row, its words at the panel's 12. The time in tabular digits and the source, both
/// at secondary size and dim, each column as wide as its longest words, 12 apart; the command in SF Mono at body size in
/// the text color, indented 16 points a level, then, dim at secondary size, a fold's count ("×84") and the cue a line
/// fired ("→ cue 3 · Verse 1"); the result at secondary size, ending at the far 12 ... A line too long for its row cuts
/// its command short with "…" first, down to a third of the row, then the reason; its tooltip gives it whole. A note's
/// words are dim, in SF Pro; a line shown only for a line under it is dim; a new run's mark is its words, dim at small
/// size, centered on a hairline. Selected, as a list row, every word in the text color".
@MainActor
final class CommandLogLineView: NSView, NSViewToolTipOwner {
    static let identifier = NSUserInterfaceItemIdentifier("CommandLogLine")
    static let timeFont = AppFonts.font(.secondary, digits: .tabular)
    static let sourceFont = AppFonts.font(.secondary)
    static let commandFont = AppFonts.font(.body, digits: .mono)
    static let noteFont = AppFonts.font(.body)
    static let extraFont = AppFonts.font(.secondary, digits: .tabular)
    static let resultFont = AppFonts.font(.secondary)
    static let markFont = AppFonts.font(.small)
    /// The row's words stand 8 in from its sides, so at the panel's 12 (the list is 4 in).
    static let inset: CGFloat = 8
    static let columnGap = Kit.Space.regular
    static let indent: CGFloat = 16

    /// The time and source columns' widths, the longest words of the rows shown.
    struct Columns: Equatable {
        var time: CGFloat = 0
        var source: CGFloat = 0
    }

    /// What a row says.
    struct Words: Equatable {
        var time = ""
        var source = ""
        var command = ""
        var extras: [String] = []
        var result: String?
        var tone = CommandLogWording.Tone.dim
        var isNote = false
        var isContext = false
        var depth = 0
        var mark: String?
        var timeTooltip = ""
        var wholeCommand = ""

        init() {}

        init(mark: String) {
            self.mark = mark
        }
    }

    /// Where each of a row's words is drawn, and how much of the command and the result shows.
    struct Places: Equatable {
        var time = NSRect.zero
        var source = NSRect.zero
        var command = NSRect.zero
        var extras: [NSRect] = []
        var result = NSRect.zero
        /// The command's own area, its indent and what follows it included: its tooltip's.
        var commandArea = NSRect.zero
        var commandCut = false
        var resultCut = false
    }

    private(set) var words = Words()
    private(set) var columns = Columns()
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(_ words: Words, columns: Columns) {
        guard words != self.words || columns != self.columns else { return }
        self.words = words
        self.columns = columns
        needsDisplay = true
        needsLayout = true
    }

    private static func size(_ text: String, _ font: NSFont) -> NSSize {
        let size = (text as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    /// The row's words placed in `width`: "cuts its command short with "…" first, down to a third of the row, then the reason".
    static func places(_ words: Words, columns: Columns, width: CGFloat, height: CGFloat) -> Places {
        var places = Places()
        func line(_ x: CGFloat, _ w: CGFloat, _ font: NSFont) -> NSRect {
            let h = ceil(font.ascender - font.descender + font.leading)
            return NSRect(x: x, y: floor((height - h) / 2), width: max(0, w), height: h)
        }
        let timeX = inset
        places.time = line(timeX, columns.time, timeFont)
        let sourceX = timeX + columns.time + columnGap
        places.source = line(sourceX, columns.source, sourceFont)
        let commandX = sourceX + columns.source + columnGap
        let right = width - inset
        let room = max(0, right - commandX)
        let indent = CGFloat(words.depth) * Self.indent
        let commandFont = words.isNote ? noteFont : Self.commandFont
        let commandWidth = size(words.command, commandFont).width
        let extraWidths = words.extras.map { size($0, extraFont).width }
        let extrasWidth = extraWidths.reduce(0) { $0 + Kit.Space.small + $1 }
        let resultWidth = words.result.map { size($0, resultFont).width } ?? 0
        let resultNeeds = words.result == nil ? 0 : columnGap + resultWidth
        var area = indent + commandWidth + extrasWidth
        var resultRoom = resultWidth
        if area + resultNeeds > room {
            // The command gives way first, down to a third of the row; the result after it.
            area = min(room, max(room - resultNeeds, min(area, width / 3)))
            resultRoom = max(0, min(resultWidth, room - area - (words.result == nil ? 0 : columnGap)))
        }
        let commandRoom = max(0, min(commandWidth, area - indent - extrasWidth))
        places.commandCut = commandRoom < commandWidth
        places.resultCut = resultRoom < resultWidth
        places.command = line(commandX + indent, commandRoom, commandFont)
        places.commandArea = NSRect(x: commandX, y: 0, width: area, height: height)
        var x = places.command.maxX
        for extra in extraWidths {
            x += Kit.Space.small
            let fits = max(0, min(extra, commandX + area - x))
            places.extras.append(line(x, fits, extraFont))
            x += extra
        }
        places.result = line(right - resultRoom, resultRoom, resultFont)
        return places
    }

    var places: Places { Self.places(words, columns: columns, width: bounds.width, height: bounds.height) }

    override func layout() {
        super.layout()
        removeAllToolTips()
        guard words.mark == nil else { return }
        let placed = places
        addToolTip(placed.time, owner: self, userData: nil)
        addToolTip(placed.commandArea, owner: self, userData: nil)
        if words.result != nil { addToolTip(placed.result, owner: self, userData: nil) }
    }

    /// "The time ... its tooltip to the millisecond (G-142)"; a fold's, its first and last times; the command's and the
    /// result's, the whole of each.
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        tooltip(at: point) ?? ""
    }

    func tooltip(at point: NSPoint) -> String? {
        guard words.mark == nil else { return nil }
        let placed = places
        if placed.time.insetBy(dx: 0, dy: -8).contains(point) { return words.timeTooltip }
        if placed.commandArea.contains(point) {
            // The count's tooltip "gives the first and last times".
            if let index = words.extras.firstIndex(where: { $0.hasPrefix("×") }), placed.extras.indices.contains(index),
               placed.extras[index].insetBy(dx: 0, dy: -8).contains(point) { return words.timeTooltip }
            return words.wholeCommand
        }
        if placed.result.insetBy(dx: 0, dy: -8).contains(point) { return words.result }
        return nil
    }

    private func color(_ color: NSColor) -> NSColor { isSelected ? Palette.text : color }

    private func draw(_ text: String, in rect: NSRect, font: NSFont, color: NSColor, alignment: NSTextAlignment = .left) {
        guard rect.width > 0, !text.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    override func draw(_ dirtyRect: NSRect) {
        if let mark = words.mark { return drawMark(mark) }
        let placed = places
        draw(words.time, in: placed.time, font: Self.timeFont, color: color(Palette.dimText))
        draw(words.source, in: placed.source, font: Self.sourceFont, color: color(Palette.dimText))
        let quiet = words.isNote || words.isContext
        draw(words.command, in: placed.command, font: words.isNote ? Self.noteFont : Self.commandFont, color: color(quiet ? Palette.dimText : Palette.text))
        for (extra, rect) in zip(words.extras, placed.extras) { draw(extra, in: rect, font: Self.extraFont, color: color(Palette.dimText)) }
        if let result = words.result {
            let tone: NSColor
            switch words.isContext ? .dim : words.tone {
            case .dim: tone = Palette.dimText
            case .amber: tone = Palette.browsingText
            case .red: tone = Palette.liveText
            }
            draw(result, in: placed.result, font: Self.resultFont, color: color(tone), alignment: .right)
        }
    }

    /// "a new run's mark is its words, dim at small size, centered on a hairline".
    private func drawMark(_ mark: String) {
        let line = floor(bounds.height / 2)
        Palette.hairlineStrong.setFill()
        NSRect(x: Self.inset, y: line, width: max(0, bounds.width - 2 * Self.inset), height: 1).fill()
        let size = Self.size(mark, Self.markFont)
        let width = min(size.width, max(0, bounds.width - 4 * Self.inset))
        let words = NSRect(x: floor((bounds.width - width) / 2), y: floor((bounds.height - size.height) / 2), width: width, height: size.height)
        Palette.panel.setFill()
        words.insetBy(dx: -Self.inset, dy: 0).fill()
        draw(mark, in: words, font: Self.markFont, color: Palette.dimText, alignment: .center)
    }
}
