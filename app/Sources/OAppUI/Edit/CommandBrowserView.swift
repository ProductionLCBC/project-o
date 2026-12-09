// OAppUI — Spec 11 §4 as corrected 2026-12-08 for Area 29 (G-185 to G-208): the palette's command browser, a search
// field over a tree of every command, the picked command's form beside it with its canonical text under it, a line at
// the foot for any command typed, and Edit… opening it at a command, filled in.

import AppKit
import OApp
import OCore

/// One row of the browser's tree: a group, a command, or a field the search found under an object (G-193).
@MainActor
final class BrowserNode: NSObject {
    let title: String
    let leaf: CommandLeaf?
    let hit: FieldHit?
    var children: [BrowserNode]

    init(title: String, leaf: CommandLeaf? = nil, hit: FieldHit? = nil, children: [BrowserNode] = []) {
        self.title = title
        self.leaf = leaf
        self.hit = hit
        self.children = children
    }

    /// Spec 11 §4 — a marked row "can't be picked"; a field found under an object opens its Set a Field.
    var canPick: Bool { hit != nil || leaf?.canPick == true }
}

/// The tree, which hands Return to the panel: Return adds the command picked (Spec 11 §4).
@MainActor
final class BrowserOutline: NSOutlineView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
            return
        }
        super.keyDown(with: event)
    }
}

/// A field whose words can be typed or picked from a menu beside it: a map's key (G-197), a section's name.
@MainActor
final class ComboField: NSView {
    let field = ShowField(kind: .edit)
    let menuButton = FlatButton("", style: .bare)

    override var isFlipped: Bool { true }

    init(options: [String], onPick: @escaping @MainActor (String) -> Void) {
        super.init(frame: .zero)
        Kit.dressField(field)
        menuButton.chevron = true
        menuButton.drawsChevron = true
        let menu = NSMenu()
        for option in options { menu.addItem(ClosureMenuItem(title: option) { onPick(option) }) }
        menuButton.dropMenu = menu
        menuButton.isEnabled = !options.isEmpty
        addSubview(field)
        addSubview(menuButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        field.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - button - Kit.Space.tight), height: bounds.height)
        menuButton.frame = NSRect(x: bounds.width - button, y: 0, width: button, height: bounds.height)
    }
}

/// Spec 11 §4 — "Add Command opens a search field over a tree of the commands ... Picking one shows its small form with
/// pickers beside the tree and its canonical text under the form as it is filled". G-203: 760 by 560 points on Spec 10
/// §4's rule, the tree 240 wide, a taller form scrolling within its column.
@MainActor
final class CommandBrowserView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSTextFieldDelegate {
    /// From the search's top to the canonical text's foot, at the panel's inner width.
    static let size = NSSize(width: 736, height: 424)
    static let treeWidth: CGFloat = 240
    static let labelWidth: CGFloat = 128
    static let rowHeight: CGFloat = 28
    /// The foot's typed line, told apart from the form's fields.
    static let typedLineKey = "browser.typedLine"

    private let model: ShowModel
    let scope: CommandScope
    /// What the pickers read; a list's cues, its versions and the snapshots come in as their queries answer.
    private(set) var context: BrowserContext
    private var all: [CommandBranch]
    private(set) var nodes: [BrowserNode] = []
    let search = ShowSearchField()
    let outline = BrowserOutline()
    private let treeScroll = NSScrollView()
    /// Spec 10 §4, "Well" — the tree and the canonical text sit in wells.
    private let treeWell = Surface()
    /// "No command matches “…”." in the tree's well when the search finds nothing.
    let noMatch = Kit.label("", .secondary, color: Palette.dimText)
    let formTitle = Kit.content(Kit.label("", .body, weight: .semibold))
    private var titleTag: TagView?
    private let rowsScroll = NSScrollView()
    private let rowsView = Surface()
    private let canonWell = Surface()
    /// The command's canonical text (Spec 2 §4) as the form is filled, what it still needs, or what is wrong.
    let canon = Kit.label("", .secondary, color: Palette.dimText)
    private(set) var state: FormState?
    private(set) var leaf: CommandLeaf?
    /// The rows the form shows now.
    private(set) var formRows: [FormRow] = []
    /// The controls the form shows, by the key of the value each holds.
    private(set) var controls: [String: [NSView]] = [:]
    private var asked: Set<BrowserQuery> = []
    /// The line at the panel's foot: what is typed there is sent in place of the form's command.
    var typedLine: () -> String = { "" }
    /// Something changed: the panel says whether Add would work.
    var onChange: (() -> Void)?
    var onReturn: (() -> Void)?
    /// Choose… on Import: the path picked, or nil when the dialog is cancelled. A test hands one in.
    var choosePath: () -> String? = {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
    /// What has the focus when the panel opens: the search, or the typed line when it opens with a command's text there.
    var firstFocus: NSView?

    override var isFlipped: Bool { true }

    /// The tree for a cue's commands, a macro's (§9) or a key binding's (Spec 10 §11).
    init(model: ShowModel, scope: CommandScope) {
        self.model = model
        self.scope = scope
        context = model.browserContext
        all = CommandCatalog.groups(context: context, scope: scope)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        search.placeholderString = Strings.text(.editBrowserSearch)
        Kit.dressSearch(search)
        search.setAccessibilityLabel(Strings.text(.editBrowserSearch))
        search.delegate = self
        search.sendsSearchStringImmediately = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 26
        outline.indentationPerLevel = 12
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.dataSource = self
        outline.delegate = self
        outline.backgroundColor = Palette.well
        outline.focusRingType = .none
        outline.setAccessibilityLabel(Strings.text(.editBrowserHeading))
        outline.onReturn = { [weak self] in self?.onReturn?() }
        treeScroll.documentView = outline
        treeScroll.hasVerticalScroller = true
        treeScroll.autohidesScrollers = true
        treeScroll.borderType = .noBorder
        treeScroll.scrollerStyle = .overlay
        treeScroll.drawsBackground = false
        for well in [treeWell, canonWell] {
            well.fill = Palette.well
            well.radius = Kit.Corner.regular
            well.outline = Palette.hairline
        }
        treeWell.addSubview(treeScroll)
        noMatch.maximumNumberOfLines = 3
        noMatch.lineBreakMode = .byWordWrapping
        noMatch.isHidden = true
        rowsScroll.documentView = rowsView
        rowsScroll.hasVerticalScroller = true
        rowsScroll.autohidesScrollers = true
        rowsScroll.borderType = .noBorder
        rowsScroll.drawsBackground = false
        rowsScroll.scrollerStyle = .overlay
        canon.maximumNumberOfLines = 2
        canon.lineBreakMode = .byCharWrapping
        canon.cell?.wraps = true
        canonWell.addSubview(canon)
        for view in [search, treeWell, noMatch, formTitle, rowsScroll, canonWell] as [NSView] { addSubview(view) }
        show(all)
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Spec 11 §4 — the search has the focus when the browser opens.
        if let window { window.makeFirstResponder(firstFocus ?? search) }
    }

    // MARK: - The tree

    private func show(_ groups: [CommandBranch]) {
        nodes = groups.map { group in
            BrowserNode(title: group.title, children: group.leaves.map { leaf in
                BrowserNode(title: leaf.title, leaf: leaf, children: leaf.hits.map { BrowserNode(title: $0.words, leaf: leaf, hit: $0) })
            })
        }
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        noMatch.isHidden = !nodes.isEmpty
        noMatch.stringValue = Strings.text(.editBrowserNoMatch, search.stringValue)
        if let leaf, let node = node(for: leaf.kind) {
            let row = outline.row(forItem: node)
            if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        }
    }

    private func node(for kind: CommandLeaf.Kind) -> BrowserNode? {
        for group in nodes { if let node = group.children.first(where: { $0.leaf?.kind == kind }) { return node } }
        return nil
    }

    func controlTextDidChange(_ notification: Notification) {
        if (notification.object as? NSSearchField) === search {
            filter(search.stringValue)
        } else if (notification.object as? NSTextField)?.identifier?.rawValue == Self.typedLineKey {
            refreshCanon()
        } else if let field = notification.object as? NSTextField, let key = field.identifier?.rawValue {
            typed(field.stringValue, into: key)
        }
    }

    /// "a search field over a tree": the commands, an object's actions, and its fields' words and paths (G-193).
    func filter(_ query: String) {
        show(CommandCatalog.filter(all, query, context: context))
    }

    /// The search's ↓ moves into the tree; Escape empties it.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === search else { return false }
        if selector == #selector(NSResponder.moveDown(_:)) {
            window?.makeFirstResponder(outline)
            step(1)
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)), !search.stringValue.isEmpty {
            search.stringValue = ""
            filter("")
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            onReturn?()
            return true
        }
        return false
    }

    /// Moves the selection to the next row that can be picked.
    private func step(_ direction: Int) {
        var row = outline.selectedRow
        repeat {
            row += direction
            if row < 0 || row >= outline.numberOfRows { return }
        } while (outline.item(atRow: row) as? BrowserNode)?.canPick != true
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? BrowserNode)?.children.count ?? nodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? BrowserNode)?.children[index] ?? nodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? BrowserNode)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? BrowserNode else { return nil }
        return TreeRow(node: node)
    }

    /// G-187 — "shown dimmed with its version, and not picked"; a Test row is picked.
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? BrowserNode)?.canPick == true
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let node = outline.item(atRow: outline.selectedRow) as? BrowserNode, let leaf = node.leaf else { return }
        choose(leaf, field: node.hit?.path)
    }

    /// Picks a command by its kind, as a click in the tree does; false when the tree doesn't offer it or it can't be picked.
    @discardableResult
    func select(_ kind: CommandLeaf.Kind, field: String? = nil) -> Bool {
        guard let node = node(for: kind), let leaf = node.leaf, leaf.canPick else { return false }
        let target = field.flatMap { path in node.children.first { $0.hit?.path == path } } ?? node
        let row = outline.row(forItem: target)
        if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        choose(leaf, field: field)
        return true
    }

    /// Picks a command by its title, as a click in the tree does.
    @discardableResult
    func select(_ title: String) -> Bool {
        for group in nodes {
            if let leaf = group.children.first(where: { $0.title == title })?.leaf { return select(leaf.kind) }
        }
        return false
    }

    // MARK: - The form

    private func choose(_ leaf: CommandLeaf, field: String?) {
        if leaf == self.leaf, field == nil, state != nil { return }
        self.leaf = leaf
        var state = CommandForms.start(leaf.kind, context: context)
        if let field {
            state = CommandForms.set("action", .text(EditFormAction.set.rawValue), in: state, context: context)
            state = CommandForms.set("field", .text(field), in: state, context: context)
        }
        self.state = state
        askWhatItNeeds()
        render()
    }

    /// Opens at `state`, the form a command opened as (G-190).
    @discardableResult
    func open(_ state: FormState) -> Bool {
        guard let node = node(for: state.leaf), let leaf = node.leaf, leaf.canPick else { return false }
        self.leaf = leaf
        self.state = state
        let row = outline.row(forItem: node)
        if row >= 0 {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
        askWhatItNeeds()
        render()
        return true
    }

    /// Sets one of the form's values, as its control does.
    func set(_ key: String, _ value: CommandValue) {
        guard let state else { return }
        self.state = CommandForms.set(key, value, in: state, context: context)
        askWhatItNeeds()
        render()
    }

    /// Types into one of the form's fields, as a person does: the form is laid out again only when its rows change.
    func typed(_ text: String, into key: String) {
        guard let state else { return }
        self.state = CommandForms.set(key, .text(text), in: state, context: context)
        if let next = self.state, CommandForms.rows(next, context: context) != formRows {
            render()
        } else {
            refreshCanon()
        }
    }

    /// Fills a field, as typing in it does, for a test.
    func type(_ text: String, into key: String) {
        if let field = controls[key]?.compactMap({ $0 as? NSTextField ?? ($0 as? ComboField)?.field }).first { field.stringValue = text }
        typed(text, into: key)
    }

    /// Asks the engine what the form waits on: a list's cues, its kept versions, the snapshots.
    private func askWhatItNeeds() {
        guard let state else { return }
        for query in context.needs(state) where !asked.contains(query) {
            asked.insert(query)
            model.ask(query, context: context) { [weak self] answer in
                guard let self else { return }
                self.context.take(query, answer)
                if let state = self.state {
                    var settled = state
                    settled = CommandForms.set("", .bool(false), in: settled, context: self.context)
                    settled.values[""] = nil
                    self.state = settled
                }
                self.render()
            }
        }
    }

    /// The command the form makes now, or what it needs, or what is wrong.
    var result: FormResult? { state.map { CommandForms.build($0, context: context) } }

    /// What Add sends: the typed line's command when something is typed there, else the form's.
    var command: Command? {
        let line = typedLine().trimmingCharacters(in: .whitespaces)
        if !line.isEmpty {
            if case .success(let entry) = CommandText.parse(line, options: model.editing.parseOptions) { return entry.command }
            return nil
        }
        return result?.command
    }

    /// What the canonical text says now: the command, or why there is none.
    enum Canon: Equatable {
        case command(String)
        case problem(String)
        case none(String)
    }

    var canonical: Canon {
        let line = typedLine().trimmingCharacters(in: .whitespaces)
        if !line.isEmpty {
            switch CommandText.parse(line, options: model.editing.parseOptions) {
            case .success(let entry): return .command(CommandText.print(entry) ?? line)
            case .failure(let rejection): return .problem(rejection.message)
            }
        }
        switch result {
        case .command(let command)?: return .command(CommandText.print(command) ?? "")
        case .needs(let text)?: return .none(text)
        case .bad(let text)?: return .problem(text)
        case nil: return .none(Strings.text(.editBrowserPick))
        }
    }

    func refreshCanon() {
        switch canonical {
        case .command(let text):
            canon.stringValue = text
            canon.font = AppFonts.font(.secondary, .regular, digits: .mono)
            canon.textColor = Palette.text
        case .problem(let text):
            canon.stringValue = text
            canon.font = AppFonts.font(.secondary)
            canon.textColor = Palette.liveText
        case .none(let text):
            canon.stringValue = text
            canon.font = AppFonts.font(.secondary)
            canon.textColor = Palette.dimText
        }
        canon.setAccessibilityLabel(canon.stringValue)
        onChange?()
    }

    /// Lays the form out again from its values.
    private func render() {
        let focused = (window?.firstResponder as? NSTextView).flatMap { editor in
            controls.first { $0.value.contains { ($0 as? NSTextField)?.currentEditor() === editor || ($0 as? ComboField)?.field.currentEditor() === editor } }?.key
        }
        for view in rowsView.subviews { view.removeFromSuperview() }
        controls = [:]
        placed = []
        targets = []
        titleTag?.removeFromSuperview()
        titleTag = nil
        formTitle.stringValue = leaf.map { $0.title.replacingOccurrences(of: "…", with: "") } ?? ""
        if let tag = leaf?.tag {
            let view = TagView(tag)
            addSubview(view)
            titleTag = view
        }
        formRows = state.map { CommandForms.rows($0, context: context) } ?? []
        if state == nil || formRows.isEmpty {
            // "Pick a command in the tree." before one is picked; "Nothing to set." for a command with no values.
            let message = Kit.label(Strings.text(state == nil ? .editBrowserPick : .editBrowserNothingToSet), .secondary,
                                    color: Palette.dimText)
            rowsView.addSubview(message)
            placed.append(Placed(label: nil, views: [], note: nil, heading: nil, message: message))
        }
        if let state { for row in formRows { build(row, state) } }
        needsLayout = true
        layoutRows()
        if let focused, let field = controls[focused]?.compactMap({ $0 as? NSTextField ?? ($0 as? ComboField)?.field }).first {
            window?.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        }
        refreshCanon()
    }

    /// What the rows view lays out: each row's label, its controls and their widths.
    private struct Placed {
        var label: NSView?
        var views: [(NSView, FormControl.Width)]
        var note: NSTextField?
        var heading: NSTextField?
        var message: NSTextField?
    }

    private var placed: [Placed] = []

    private func build(_ row: FormRow, _ state: FormState) {
        if row.isHeading {
            let heading = Kit.label(row.label, .small, weight: .semibold, color: Palette.dimText)
            rowsView.addSubview(heading)
            placed.append(Placed(label: nil, views: [], note: nil, heading: heading))
            return
        }
        if let note = row.note {
            let text = Kit.label(note, .secondary, color: Palette.dimText)
            text.maximumNumberOfLines = 0
            text.lineBreakMode = .byWordWrapping
            text.cell?.wraps = true
            rowsView.addSubview(text)
            placed.append(Placed(label: nil, views: [], note: text, heading: nil))
            return
        }
        let off = row.later != nil || (row.check.map { !state.flag($0) } ?? false)
        var label: NSView?
        if let check = row.check {
            let box = KitToggle(row.label)
            box.state = state.flag(check) ? .on : .off
            box.isEnabled = row.later == nil
            box.setAccessibilityLabel(row.label)
            let target = ClosureTarget { [weak self, weak box] in self?.set(check, .bool(box?.state == .on)) }
            box.target = target
            box.action = #selector(ClosureTarget.fire)
            targets.append(target)
            controls[check, default: []].append(box)
            label = box
        } else if !row.label.isEmpty {
            label = Kit.label(row.label, .secondary, color: off ? Palette.faintText : Palette.dimText)
        }
        if let label { rowsView.addSubview(label) }
        var views: [(NSView, FormControl.Width)] = []
        for control in row.controls {
            let view = make(control, state, label: row.label, enabled: control.enabled && !off)
            if row.later != nil { view.alphaValue = 0.5 }
            rowsView.addSubview(view)
            views.append((view, control.width))
            if control.holdsValue || control.key == "text" || control.key == "body" { controls[control.key, default: []].append(view) }
        }
        placed.append(Placed(label: label, views: views, note: nil, heading: nil))
    }

    private var targets: [ClosureTarget] = []

    /// One control of a row, showing the value under its key and setting it.
    private func make(_ control: FormControl, _ state: FormState, label: String, enabled: Bool) -> NSView {
        let key = control.key
        let value = state.values[key]
        switch control.kind {
        case .pick(let choices):
            let popup = PickerPopUp()
            popup.menu?.autoenablesItems = false
            var selected: NSMenuItem?
            for (index, choice) in choices.enumerated() {
                if choice.separatorBefore, index > 0 { popup.menu?.addItem(.separator()) }
                let item = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
                item.tag = index
                item.isEnabled = choice.canPick
                item.indentationLevel = choice.indent
                var words = choice.title
                if let detail = choice.detail, !choice.isGroup { words += "  " + detail }
                if let later = choice.later { words += "  " + CommandCatalog.version(later) }
                if words != choice.title || choice.isGroup {
                    let text = NSMutableAttributedString(string: choice.title, attributes: [
                        .font: AppFonts.font(.body, choice.isGroup ? .semibold : .regular),
                        .foregroundColor: choice.canPick || choice.isGroup ? Palette.text : Palette.faintText,
                    ])
                    if let detail = choice.detail, !choice.isGroup {
                        text.append(NSAttributedString(string: "  " + detail, attributes: [
                            .font: AppFonts.font(.secondary, .regular, digits: detail.contains(".") || detail.contains("#") ? .mono : .proportional),
                            .foregroundColor: Palette.faintText,
                        ]))
                    }
                    if let later = choice.later {
                        text.append(NSAttributedString(string: "  " + CommandCatalog.version(later), attributes: [
                            .font: AppFonts.font(.small), .foregroundColor: Palette.faintText,
                        ]))
                    }
                    item.attributedTitle = text
                }
                item.setAccessibilityLabel(words)
                popup.menu?.addItem(item)
                if choice.value == value { selected = item }
            }
            if let selected { popup.select(selected) }
            popup.isEnabled = enabled && !choices.isEmpty
            popup.setAccessibilityLabel(label)
            let target = ClosureTarget { [weak self, weak popup] in
                guard let index = popup?.selectedItem?.tag, choices.indices.contains(index) else { return }
                self?.set(key, choices[index].value)
            }
            popup.target = target
            popup.action = #selector(ClosureTarget.fire)
            targets.append(target)
            return popup
        case .combo(let options):
            let combo = ComboField(options: options) { [weak self] option in self?.type(option, into: key) }
            combo.field.stringValue = state.text(key) ?? ""
            combo.field.identifier = NSUserInterfaceItemIdentifier(key)
            combo.field.delegate = self
            combo.field.isEnabled = enabled
            combo.menuButton.isEnabled = enabled && combo.menuButton.isEnabled
            combo.field.setAccessibilityLabel(label)
            combo.menuButton.setAccessibilityLabel(label)
            return combo
        case .segments(let choices):
            let titles = choices.map { choice in choice.later.map { choice.title + " " + CommandCatalog.version($0) } ?? choice.title }
            let segments = SegmentedView(titles)
            segments.selected = choices.firstIndex { $0.value == value }
            for (index, segment) in segments.segments.enumerated() where index < choices.count {
                segment.isEnabled = enabled && choices[index].canPick
            }
            segments.onSelect = { [weak self] index in
                guard choices.indices.contains(index), choices[index].canPick else { return }
                self?.set(key, choices[index].value)
            }
            segments.setAccessibilityLabel(label)
            return segments
        case .check(let title):
            let box = KitToggle(title)
            box.state = state.flag(key) ? .on : .off
            box.isEnabled = enabled
            let target = ClosureTarget { [weak self, weak box] in self?.set(key, .bool(box?.state == .on)) }
            box.target = target
            box.action = #selector(ClosureTarget.fire)
            targets.append(target)
            return box
        case .field(let placeholder, let numeric):
            return field(key, state, placeholder: placeholder, digits: numeric ? .tabular : .proportional, numeric: numeric, enabled: enabled, label: label)
        case .typed:
            return field(key, state, placeholder: "", digits: .mono, numeric: false, enabled: enabled, label: label)
        case .variables(let names):
            let button = FlatButton(Strings.text(.editPresetVariables), style: .plain)
            button.textSize = .secondary
            let menu = NSMenu()
            for name in names {
                menu.addItem(ClosureMenuItem(title: name) { [weak self] in
                    guard let self, let state = self.state else { return }
                    self.type((state.text(key) ?? "") + name, into: key)
                    self.render()
                })
            }
            button.dropMenu = menu
            button.isEnabled = enabled
            button.setAccessibilityLabel(Strings.text(.editPresetVariables))
            return button
        case .addField:
            let button = FlatButton(Strings.text(.editBrowserAddField), style: .plain)
            button.textSize = .secondary
            button.isEnabled = enabled
            button.onPress = { [weak self] in self?.set("addField", .bool(true)) }
            return button
        case .choose:
            let button = FlatButton(Strings.text(.editBrowserChoose), style: .plain)
            button.textSize = .secondary
            button.isEnabled = true
            button.onPress = { [weak self] in
                guard let self, let path = self.choosePath() else { return }
                self.set(key, .text(path))
            }
            return button
        case .color(let none):
            let well = FormColorWell(label: label)
            if let line = state.text(key), let parts = OApp.FormColor.value(line)?.objectValue {
                func part(_ name: String) -> Double { parts[name]?.doubleValue ?? 0 }
                well.color = Palette.content(red: part("r"), green: part("g"), blue: part("b"), alpha: part("a"))
            }
            well.isEnabled = enabled
            well.onChoose = { [weak self] color in
                let rgb = color.usingColorSpace(.sRGB) ?? color
                self?.set(key, .text(OApp.FormColor.text(red: Double(rgb.redComponent), green: Double(rgb.greenComponent),
                                                    blue: Double(rgb.blueComponent), alpha: Double(rgb.alphaComponent))))
            }
            guard none else { return well }
            let box = KitToggle(Strings.text(.editBrowserNone))
            box.state = (state.text(key) ?? "").isEmpty ? .on : .off
            box.isEnabled = enabled
            let target = ClosureTarget { [weak self, weak box] in
                self?.set(key, .text(box?.state == .on ? "" : OApp.FormColor.text(red: 1, green: 1, blue: 1, alpha: 1)))
            }
            box.target = target
            box.action = #selector(ClosureTarget.fire)
            targets.append(target)
            let pair = Surface()
            pair.addSubview(well)
            pair.addSubview(box)
            well.frame = NSRect(x: 0, y: 2, width: 44, height: 24)
            box.frame = NSRect(x: 44 + Kit.controlGap, y: 0, width: box.fittingSize.width, height: Self.rowHeight)
            pair.frame.size = NSSize(width: box.frame.maxX, height: Self.rowHeight)
            return pair
        case .unit(let text):
            return Kit.label(text, .secondary, color: Palette.dimText)
        case .tag(let text):
            return TagView(text)
        }
    }

    private func field(_ key: String, _ state: FormState, placeholder: String, digits: AppFonts.Digits, numeric: Bool, enabled: Bool,
                       label: String) -> NSTextField {
        let field = ShowField(kind: .edit)
        Kit.dressField(field, digits: digits)
        if digits == .mono { field.font = AppFonts.font(.secondary, .regular, digits: .mono) }
        if numeric { field.alignment = .right }
        field.stringValue = state.text(key) ?? ""
        field.placeholderString = placeholder
        field.identifier = NSUserInterfaceItemIdentifier(key)
        field.delegate = self
        field.isEnabled = enabled
        field.setAccessibilityLabel(label.isEmpty ? placeholder : label)
        let returned = ClosureTarget { [weak self] in self?.onReturn?() }
        field.target = returned
        field.action = #selector(ClosureTarget.fire)
        targets.append(returned)
        return field
    }

    // MARK: - Layout

    /// The width a control takes, as the Area 29 mockup draws it.
    static func width(_ width: FormControl.Width, of view: NSView) -> CGFloat? {
        switch width {
        case .short:
            if let label = view as? NSTextField, !label.isEditable { return Kit.width(of: label) }
            if let button = view as? FlatButton { return max(Self.rowHeight, button.fitting.width) }
            if let tag = view as? TagView { return tag.fitting.width }
            if let segments = view as? SegmentedView { return segments.fitting.width }
            if let popup = view as? NSPopUpButton {
                // Its widest choice, so it holds still as the choice changes, with the slack its drawn words need.
                let font = popup.font ?? AppFonts.font(.secondary, .medium)
                let widest = popup.itemArray.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
                return ceil(widest) + 10 + 22 + Kit.Space.tight
            }
            return view.frame.width > 0 ? view.frame.width : view.fittingSize.width
        case .number: return 72
        case .medium: return 140
        case .wide: return 220
        case .full: return nil
        }
    }

    private func layoutRows() {
        let width = Self.size.width - Self.treeWidth - Kit.inset
        // The mockup's 128, widened to the form's longest label where a language runs longer, up to half the column.
        let labels = placed.compactMap { $0.label as? NSTextField }
        let labelWidth = min(width / 2, max(Self.labelWidth, labels.map { Kit.width(of: $0) }.max() ?? 0))
        let left = labelWidth + Kit.controlGap
        var y: CGFloat = 0
        for row in placed {
            if let message = row.message {
                message.frame = NSRect(x: 0, y: y + (Self.rowHeight - 16) / 2, width: width, height: 16)
                y += Self.rowHeight + Kit.rowGap
                continue
            }
            if let heading = row.heading {
                heading.frame = NSRect(x: 0, y: y, width: width, height: 16)
                y += 16 + Kit.rowGap
                continue
            }
            if let note = row.note {
                let height = max(16, ceil(note.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width - left, height: 200)).height ?? 16))
                note.frame = NSRect(x: left, y: y, width: width - left, height: height)
                y += height + Kit.rowGap
                continue
            }
            if let label = row.label {
                let isBox = label is KitToggle
                label.frame = isBox ? NSRect(x: 0, y: y, width: labelWidth, height: Self.rowHeight)
                    : NSRect(x: 0, y: y + (Self.rowHeight - 16) / 2, width: labelWidth, height: 16)
            }
            // A row with no label runs from the controls' column; the widths fixed first, the full ones sharing what's left.
            var fixed = row.views.map { Self.width($0.1, of: $0.0).map { max(24, $0) } }
            let gaps = CGFloat(max(0, row.views.count - 1)) * Kit.controlGap
            // A row wider than the column takes the room from its menus and wide fields, each in its share, none under
            // a number field's 72, rather than clip what comes last (a rider's scope).
            let over = fixed.compactMap { $0 }.reduce(0, +) + gaps - (width - left)
            let give = row.views.indices.filter { [.medium, .wide].contains(row.views[$0].1) }
            let giving = give.compactMap { fixed[$0] }.reduce(0, +)
            if over > 0, giving > 0 {
                for index in give { if let w = fixed[index] { fixed[index] = max(72, (w - over * w / giving).rounded(.down)) } }
            }
            let flexible = fixed.filter { $0 == nil }.count
            let room = width - left - gaps - fixed.compactMap { $0 }.reduce(0, +)
            var x = left
            for ((view, _), size) in zip(row.views, fixed) {
                let w = size ?? max(24, flexible > 0 ? room / CGFloat(flexible) : 0)
                let isLabel = (view as? NSTextField).map { !$0.isEditable } ?? false
                let height: CGFloat = isLabel ? 16 : (view is TagView ? Kit.Height.tag : Self.rowHeight)
                view.frame = NSRect(x: x, y: y + (Self.rowHeight - height) / 2, width: min(w, max(24, width - x)), height: height)
                x += w + Kit.controlGap
            }
            y += Self.rowHeight + Kit.rowGap
        }
        rowsView.frame = NSRect(x: 0, y: 0, width: width, height: max(rowsScroll.contentSize.height, y - Kit.rowGap))
    }

    override func layout() {
        super.layout()
        let tree = Self.treeWidth
        search.frame = NSRect(x: 0, y: 0, width: tree, height: Self.rowHeight)
        treeWell.frame = NSRect(x: 0, y: Self.rowHeight + Kit.rowGap, width: tree, height: bounds.height - Self.rowHeight - Kit.rowGap)
        treeScroll.frame = treeWell.bounds.insetBy(dx: 1, dy: Kit.Space.tight)
        outline.tableColumns.first?.width = treeScroll.contentSize.width - Kit.Space.tight
        noMatch.frame = NSRect(x: Kit.inset, y: treeWell.frame.minY + Kit.inset, width: tree - 2 * Kit.inset, height: 48)
        let x = tree + Kit.inset
        let width = bounds.width - x
        let titleWidth = min(width - (titleTag.map { $0.fitting.width + Kit.controlGap } ?? 0),
                             ceil(formTitle.cell?.cellSize.width ?? 0) + 4)
        formTitle.frame = NSRect(x: x, y: (Self.rowHeight - 18) / 2, width: max(0, titleWidth), height: 18)
        if let tag = titleTag {
            let size = tag.fitting
            tag.frame = NSRect(x: formTitle.frame.maxX + Kit.controlGap, y: (Self.rowHeight - size.height) / 2, width: size.width, height: size.height)
        }
        let canonHeight: CGFloat = 44
        canonWell.frame = NSRect(x: x, y: bounds.height - canonHeight, width: width, height: canonHeight)
        canon.frame = NSRect(x: 8, y: 6, width: width - 16, height: canonHeight - 12)
        rowsScroll.frame = NSRect(x: x, y: Self.rowHeight + Kit.rowGap, width: width,
                                  height: canonWell.frame.minY - Kit.rowGap - (Self.rowHeight + Kit.rowGap))
        layoutRows()
    }
}

/// One row of the tree: a group's name; a command, its detail and its mark; a field found under an object, its path dim.
@MainActor
final class TreeRow: NSView {
    let title: NSTextField

    override var isFlipped: Bool { true }

    init(node: BrowserNode) {
        let isGroup = node.leaf == nil
        if let hit = node.hit {
            title = Kit.label(hit.words, .secondary, color: Palette.text)
        } else {
            title = Kit.label(node.title, isGroup ? .secondary : .body, weight: isGroup ? .semibold : .regular,
                              color: isGroup ? Palette.dimText : (node.canPick ? Palette.text : Palette.faintText))
        }
        super.init(frame: .zero)
        addSubview(title)
        if let hit = node.hit {
            let path = Kit.label(hit.path, .small, color: Palette.faintText, digits: .mono)
            addSubview(path)
            setAccessibilityLabel(Strings.text(.editBrowserHit, hit.words, hit.path))
        } else if let leaf = node.leaf {
            if let detail = leaf.detail { addSubview(Kit.label(detail, .secondary, color: Palette.faintText)) }
            if let tag = leaf.tag { addSubview(TagView(tag)) }
            setAccessibilityLabel(leaf.accessibilityTitle)
        } else {
            setAccessibilityLabel(node.title)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for view in subviews {
            let tag = view as? TagView
            let size = tag?.fitting ?? NSSize(width: Kit.width(of: view as? NSTextField ?? title), height: 16)
            if let tag {
                tag.frame = NSRect(x: bounds.width - size.width - 8, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
                continue
            }
            let room = bounds.width - x - 8
            view.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: max(0, min(size.width + 2, room)), height: 16)
            x += size.width + Kit.controlGap
        }
    }
}

/// The browser in its panel: the tree and the form, the canonical text, a line for any command typed, the warning when
/// a cue's command would change the library, and Add, Use Command or Save.
@MainActor
enum CommandBrowser {
    /// `insert` puts the command where it goes, a cue's or a macro's.
    static func panel(model: ShowModel, macro: Int?, opening: Command? = nil, insert: @escaping @MainActor (Command) -> Void) -> (PromptView, CommandBrowserView) {
        panel(model: model, scope: macro.map(CommandScope.macro) ?? .cue, action: Strings.text(.editFormAdd), opening: opening, insert: insert)
    }

    /// The browser for `scope`, its button `action`: Add in a cue or a macro, Use Command for a key binding (Spec 10 §11),
    /// Save when `opening` names the command Edit… or Change Command… opened it at (G-190), under `heading`.
    static func panel(model: ShowModel, scope: CommandScope, action: String, heading: String? = nil, opening: Command? = nil,
                      insert: @escaping @MainActor (Command) -> Void) -> (PromptView, CommandBrowserView) {
        let panel = PromptView(heading: heading ?? Strings.text(opening == nil ? .editBrowserHeading : .editBrowserEditHeading),
                               width: CommandBrowserView.size.width + 2 * Kit.inset)
        panel.save.title = opening == nil ? action : Strings.text(.promptSave)
        let browser = CommandBrowserView(model: model, scope: scope)
        panel.addRow("", browser, height: CommandBrowserView.size.height)
        // "a line at the browser's foot takes any command typed in canonical text (Spec 2 §4)".
        let typed = panel.text("", "", placeholder: Strings.text(.editBrowserTypedPlaceholder))
        typed.font = AppFonts.font(.secondary, .regular, digits: .mono)
        typed.setAccessibilityLabel(Strings.text(.editBrowserTyped))
        typed.delegate = browser
        typed.identifier = NSUserInterfaceItemIdentifier(CommandBrowserView.typedLineKey)
        browser.typedLine = { [weak typed] in typed?.stringValue ?? "" }
        // G-205 — a cue's command that changes the library is typed at the foot, with the warning.
        let warning = Kit.label("⚠ " + Strings.text(.editCommandsChangesLibrary), .secondary, color: Palette.browsingText)
        warning.isHidden = true
        panel.foot = warning
        browser.onChange = { [weak panel, weak browser, weak warning] in
            guard let browser else { return }
            let command = browser.command
            panel?.save.isEnabled = command != nil
            warning?.isHidden = !(browser.scope == .cue && command.map(MacroCheck.changesLibrary) == true)
        }
        browser.onReturn = { [weak panel] in panel?.commit() }
        if let opening {
            // G-190 — "Edit opens the palette's browser at the command's form, filled in"; G-207 — one with no form opens
            // "with nothing picked and the command's canonical text in the line at the browser's foot".
            if let state = CommandForms.open(opening, context: browser.context), browser.open(state) {
                browser.firstFocus = browser.search
            } else {
                typed.stringValue = CommandText.print(opening) ?? ""
                browser.firstFocus = typed
            }
        }
        browser.refreshCanon()
        panel.onSave = { [weak browser] in
            guard let browser else { return nil }
            switch browser.canonical {
            case .command:
                guard let command = browser.command else { return .invalid(Strings.text(.editBrowserPick)) }
                insert(command)
                return nil
            case .problem(let text): return .invalid(Strings.text(.editFormInvalid, text))
            case .none(let text): return .invalid(text)
            }
        }
        return (panel, browser)
    }
}
