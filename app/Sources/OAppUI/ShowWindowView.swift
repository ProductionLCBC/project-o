// OAppUI — Spec 10 §4, the main window's regions, laid out; and the menu bar.

import AppKit
import OApp
import OCore

/// Spec 10 §4, "Regions" — the top bar; the left column, "Playlists window
/// over Library window"; the center, "Cue grid over the Media pool panel";
/// the right column, "Preview, next row, tabbed panel, channel strip".
///
/// Built so edit mode can take the center and the right column and put its
/// edit bar under the top bar (Spec 11 §2): each region is its own view,
/// placed here and nowhere else.
@MainActor
final class ShowWindowView: Surface, NSPopoverDelegate {
    let model: ShowModel
    let mach: MachLink?
    let banner: BannerView
    let topBar: TopBarView
    let left: LeftColumnView
    let grid: GridView
    let pool: PoolView
    let preview: PreviewView
    let nextRow: NextRowView
    let tabs: TabsView
    let strip: StripView
    // Spec 11 §2 — edit mode's regions, which take the window under the top bar while it is in edit mode: the
    // Browser (whose Playlists and Library tabs are `left`, laid over it), the workspace, the monitors and the inspector.
    let browser: BrowserView
    let workspace: WorkspaceView
    let previewPanel: PreviewPanelView
    let programPanel: ProgramPanelView
    let inspector: InspectorView
    /// Spec 11 §6 and G-30 — the Stacks page's inspector, where the Cues page's stands.
    let presetInspector: PresetInspectorView
    /// Spec 11 §2 — the Stacks, Channels and Presets pages' own list, in the Browser's place.
    let pageList: PageListView
    /// Spec 11 §2, "The lock" — "an open field's unsent text is offered in a sheet with Copy": what was offered last.
    private(set) var unsentText: String?
    /// Spec 10 §4 — the columns' widths, "200 to 360" and "340 to 480"; Spec 10 §6 — the pool's divider.
    let leftDivider = DividerView(axis: .columns, label: Strings.text(.dividerLeft))
    let rightDivider = DividerView(axis: .columns, label: Strings.text(.dividerRight))
    let poolDivider = DividerView(axis: .rows, label: Strings.text(.dividerPool))
    /// Spec 10 §7 as corrected 2026-12-05 (Area 22) — "the divider between it and the strip sets" the tabbed panel's height.
    let tabsDivider = DividerView(axis: .rows, label: Strings.text(.dividerTabs))
    /// Spec 11 §2 — "The gaps beside the Browser, the monitors and the inspector drag to resize them".
    let browserDivider = DividerView(axis: .columns, label: Strings.text(.editDividerBrowser))
    let monitorsDivider = DividerView(axis: .columns, label: Strings.text(.editDividerMonitors))
    let inspectorDivider = DividerView(axis: .rows, label: Strings.text(.editDividerInspector))
    /// What a divider's column or panel measured when its drag began.
    private var dragStart = 0.0
    /// The show grid changed while edit mode hid it, and is refreshed when it shows again (Spec 11 §13, Area 20).
    private var gridIsStale = false
    /// The left column's split as it was last laid out after a divider moved (`refresh`).
    private var leftSplitShown: Double?
    /// The pool's height while its divider is being dragged; it snaps to a state when the drag ends.
    private var poolDragHeight: CGFloat?
    private var outputPopover: NSPopover?
    private var slow: Timer?
    private var pictures: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    var machineRoot: URL? {
        didSet {
            grid.machineRoot = machineRoot
            pool.machineRoot = machineRoot
            browser.machineRoot = machineRoot
            workspace.machineRoot = machineRoot
            previewPanel.machineRoot = machineRoot
            inspector.machineRoot = machineRoot
        }
    }
    /// Spec 10 §9 — the keys' model, the command bar "across the top of the center when on", and the keys overlay while it is up.
    let keys: KeysModel
    let commandBar: CommandBarView
    /// Spec 10 §9 as corrected 2026-12-08 (Area 28) — the command log over the bar, and "A divider under the log sets
    /// its height".
    let commandLog: CommandLogView
    let logDivider = DividerView(axis: .rows, label: Strings.text(.dividerLog))
    /// The most the log's divider may give it now: what leaves the grid its header and one row of cells.
    private var logRoom = CGFloat(CommandLogLayout.standardHeight)
    private(set) var keysOverlay: KeysOverlayView?
    /// Whether the system gave the app ⌃⌥⌘⎋ as a system-wide key; the overlay says so when it didn't.
    var releaseKeyRegistered = true
    /// What a keyboard layout prints on a key, for the overlay, where a test gives a layout of its own; nil is the Mac's current one.
    var layoutLabel: ((UInt16) -> String?)?
    /// Spec 10 §10 — the field open in place, if one is, and the small panel open in a popover.
    private(set) var inlineEditor: InlineEditor?
    private(set) var prompt: PromptView?
    private var promptPopover: NSPopover?
    /// Spec 10 §10 — the list of channels a drop on a cue opened, while it is open.
    private(set) var picker: ChannelPickerView?
    /// Spec 10 §4 — "every confirmation and file dialog is a sheet on the
    /// main window": how files are chosen, as a seam the app fills with the
    /// system's dialog and a test with its own answer.
    var chooseFiles: ((FileChoice, @escaping @MainActor ([String]) -> Void) -> Void)?
    /// Reveal in Finder, as a seam: a test shows nothing in the Finder.
    var reveal: ((URL) -> Void)?
    /// Spec 10 §14 — the sheet of versions or snapshots up now, if one is.
    private(set) var sheetView: PickerSheetView?
    private var sheetWindow: NSWindow?

    init(model: ShowModel, keys: KeysModel, mach: MachLink?, banner: BannerView) {
        self.model = model
        self.keys = keys
        self.mach = mach
        self.banner = banner
        topBar = TopBarView(model: model)
        left = LeftColumnView(model: model)
        grid = GridView(model: model)
        pool = PoolView(model: model)
        preview = PreviewView(model: model, mach: mach)
        nextRow = NextRowView(model: model, keys: keys)
        tabs = TabsView(model: model)
        strip = StripView(model: model, mach: mach)
        commandBar = CommandBarView(keys: keys)
        commandLog = CommandLogView(model: model)
        browser = BrowserView(model: model)
        workspace = WorkspaceView(model: model)
        previewPanel = PreviewPanelView(model: model)
        programPanel = ProgramPanelView(model: model, keys: keys, mach: mach)
        inspector = InspectorView(model: model)
        presetInspector = PresetInspectorView(model: model)
        pageList = PageListView(model: model)
        super.init(frame: .zero)
        fill = Palette.gut
        for panel in [grid, commandLog, commandBar, pool] as [Surface] { dress(panel, asPanel: true) }
        dress(left, asPanel: true)
        // Spec 10 §4 — "The right column is four panels, as edit mode's monitors are".
        for panel in [preview, nextRow, tabs, strip] as [Surface] { dress(panel, asPanel: true) }
        previewPanel.mach = mach
        for view in [grid, commandLog, commandBar, pool, browser, left, workspace, previewPanel, programPanel, inspector, presetInspector, pageList, preview, nextRow, tabs,
                     strip, topBar, banner, leftDivider, rightDivider, poolDivider, logDivider, tabsDivider, browserDivider, monitorsDivider, inspectorDivider] as [NSView] {
            addSubview(view)
        }
        for view in [browser, workspace, previewPanel, programPanel, inspector, presetInspector, pageList] as [NSView] { view.isHidden = true }
        browser.host = self
        workspace.host = self
        inspector.host = self
        presetInspector.host = self
        pageList.host = self
        workspace.grid.onEditContent = { [weak self] in self?.inspector.editContent() }
        // Spec 11 §4, "Attributes" — a lane's cell "opens the same popover as that attribute's chip in the inspector,
        // hanging from the lane's cell".
        workspace.grid.onEditAttribute = { [weak self] kind, rect in
            guard let self else { return }
            self.inspector.showChip(kind, at: self.workspace.grid, rect: rect)
        }
        // Spec 11 §2 — Show and Edit in the top bar, and its page picker.
        topBar.onShow = { [weak self] in self?.leaveEdit() }
        topBar.onEdit = { [weak self] in self?.enterEdit() }
        topBar.onPage = { [weak self] page in self?.model.editing.show(page: page) }
        // "Edit on a macro tile opens Objects on that macro (Spec 10 §7)"; the page itself comes with the small editors.
        // Spec 10 §7 — a macro tile's Edit opens edit mode's macro editor on it.
        tabs.onEditMacro = { [weak self] number in
            self?.model.editing.selectObject(ObjectKey(.macro, number))
            self?.enterEdit(page: .objects)
        }
        // "the grid browses where its list came from ... and scrolls to it, firing nothing".
        model.onRevealCue = { [weak self] item, list, cue in self?.grid.scrollTo(cue: cue, item: item, list: list) }
        model.editing.onLocked = { [weak self] in self?.offerUnsentText() }
        commandBar.isHidden = !keys.showsCommandBar
        commandLog.isHidden = commandBar.isHidden
        commandLog.onPutInBar = { [weak self] text in self?.putInCommandBar(text) }
        // Each mode's regions shown or hidden from the start, so a change that leaves the mode alone places nothing.
        placeModes()
        // The window opens the fields in place and the panels the regions' edits ask for (Spec 10 §10).
        left.host = self
        grid.host = self
        pool.host = self
        tabs.transport.host = self
        // The digits waiting, the command bar's lines and the table the overlay lists.
        keys.onChange = { [weak self] in self?.keysChanged() }
        topBar.onKeys = { [weak self] in self?.toggleKeys() }
        // Spec 10 §8 — "the lock tag while the lock is on, which opens the unlock sheet (§12)"; Spec 10 §10 — "⌘Q, ⌘2
        // and Lock Station commit an open field first" (Area 18).
        topBar.onLockTag = { [weak self] in self?.model.lock.station(from: .window) }
        model.lock.commitOpenField = { [weak self] in _ = self?.commitOpenField() }
        // "Popup 1" while a slot is set, which opens the Popups tab (Spec 10 §8).
        topBar.onPopupTag = { [weak self] in
            guard let self else { return }
            if self.model.settings.tabbedPanelCollapsed { self.model.change { $0.tabbedPanelCollapsed = false } }
            self.tabs.show(.popups)
        }
        // "A click lists how many documents are waiting ..., with Reveal in Finder for the machine folder" (Spec 10 §14).
        topBar.onRevealMachine = { [weak self] in
            if let root = self?.machineRoot { self?.reveal?(root) }
        }
        // Spec 10 §8 as corrected 2026-11-30 — "Show Log, which reveals the engine's logs in the Finder": the machine
        // root's `logs` folder (Spec 9 §8), or the root while no log has been written.
        topBar.onShowLog = { [weak self] in
            guard let root = self?.machineRoot else { return }
            let logs = root.appendingPathComponent("logs", isDirectory: true)
            self?.reveal?(FileManager.default.fileExists(atPath: logs.path) ? logs : root)
        }
        leftDivider.onBegin = { [weak self] in self?.dragStart = self?.model.settings.leftColumnWidth ?? 0 }
        leftDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let start = self.dragStart
            self.model.resize { $0.leftColumnWidth = start + Double(delta) }
        }
        rightDivider.onBegin = { [weak self] in self?.dragStart = self?.model.settings.rightColumnWidth ?? 0 }
        rightDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let start = self.dragStart
            self.model.resize { $0.rightColumnWidth = start - Double(delta) }
        }
        // "The divider snaps to three states": it follows the pointer while it is dragged and snaps when it is let go.
        poolDivider.onBegin = { [weak self] in self?.dragStart = Double(self?.pool.frame.height ?? 0) }
        poolDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            self.poolDragHeight = max(PoolView.collapsedHeight, CGFloat(self.dragStart) - delta)
            self.needsLayout = true
        }
        poolDivider.onEnd = { [weak self] in
            guard let self, let height = self.poolDragHeight else { return }
            self.poolDragHeight = nil
            let center = Double(self.grid.frame.height + self.pool.frame.height)
            self.model.change { $0.panel = PoolDivider.snap(height: Double(height), center: center, collapsed: Double(PoolView.collapsedHeight)) }
        }
        poolDivider.onDoubleClick = { [weak self] in self?.model.change { $0.panel = PoolDivider.toggled($0.panel) } }
        // Spec 10 §9 as corrected 2026-12-08 (Area 28) — "A divider under the log sets its height, from its first row and
        // two lines to leaving the grid its header and one row of cells"; `view.json` keeps it.
        logDivider.onBegin = { [weak self] in self?.dragStart = Double(self?.commandLog.frame.height ?? 0) }
        logDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let held = min(Double(self.logRoom), self.dragStart + Double(delta))
            self.model.resize { $0.commandLogHeight = held }
        }
        // The tabbed panel's height, held by `TabsView.height(available:)`; `view.json` keeps where the drag ends.
        tabsDivider.onBegin = { [weak self] in self?.dragStart = Double(self?.tabs.frame.height ?? 0) }
        tabsDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let start = self.dragStart
            let available = self.rightColumnAvailable
            let held = max(TabsView.leastHeight, min(CGFloat(start) + delta, available - StripView.leastHeight))
            self.model.resize { $0.tabsHeight = Double(held) }
        }
        // Edit mode's: each starts from the size the panel has now, as laid out, and `view.json` keeps where it ends.
        browserDivider.onBegin = { [weak self] in self?.dragStart = Double(self?.browser.frame.width ?? 0) }
        browserDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let start = self.dragStart
            self.model.resize { $0.editBrowserWidth = start + Double(delta) }
        }
        monitorsDivider.onBegin = { [weak self] in self?.dragStart = Double(self?.previewPanel.frame.width ?? 0) }
        monitorsDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let start = self.dragStart
            self.model.resize { $0.editMonitorsWidth = start - Double(delta) }
        }
        inspectorDivider.onBegin = { [weak self] in self?.dragStart = Double(self?.inspector.frame.height ?? 0) }
        inspectorDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let start = self.dragStart
            self.model.resize { $0.editInspectorHeight = start - Double(delta) }
        }
        left.onShowItem = { [weak self] item in self?.grid.scrollTo(item: item) }
        topBar.onOutput = { [weak self] dot, anchor in self?.showOutput(dot, at: anchor) }
        model.onChange = { [weak self] changes in self?.refresh(changes) }
        model.onFollowLive = { [weak self] in self?.grid.scrollToLive() }
        // Spec 10 §15 — what VoiceOver is told as the show moves.
        model.onAnnounce = { [weak self] announcement in self?.say(AnnounceWording.text(announcement)) }
        // Spec 11 §10 — the text editor's words: "Select within one cue.", and later what a split, merge or moved break did.
        model.editing.text.onSay = { [weak self] words in self?.say(words) }
        // The regions the keyboard's focus rests in, by name.
        for (list, name) in [(left.playlists, StringKey.focusPlaylists), (left.library, .focusLibrary), (pool.rail, .focusPoolFolders)] {
            list.setAccessibilityLabel(Strings.text(name))
        }
        mach?.onChange = { [weak self] in self?.drawPictures() }
        // "While another app is active, the whole bar says ..." (Spec 10 §8).
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.topBar.activeElsewhere = NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.topBar.activeElsewhere = nil }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Spec 10 §4, "Focus" — "The grid, the pool, the right column and the
    /// top bar never take typing; text fields do". The regions hold the keys
    /// whenever no field does, so the window never hands them to a field by
    /// itself; the show keys of §9 are read from here.
    override var acceptsFirstResponder: Bool { true }

    /// A key nothing took ends here, quietly: the Mac's alert sound has no
    /// place in a show. Tab and ⇧Tab go on to the window, which moves the
    /// focus with them (Spec 10 §15).
    override func keyDown(with event: NSEvent) {
        let stroke = KeyTap.stroke(event)
        if !stroke.command, let name = stroke.name, name.key == "tab", name.isReserved { super.keyDown(with: event) }
    }

    // MARK: - The keys (Spec 10 §9)

    private func keysChanged() {
        nextRow.refresh()
        if model.mode == .edit { programPanel.refresh() }
        commandBar.refresh()
        // The command bar is show mode's: edit mode's layout has no place for it. The command log comes and goes with
        // it: "While the bar is off, and in edit mode, the panel isn't there and the grid takes its place."
        if model.mode == .show, commandBar.isHidden == keys.showsCommandBar {
            commandBar.isHidden = !keys.showsCommandBar
            commandLog.isHidden = commandBar.isHidden
            needsLayout = true
        }
        if let keysOverlay { keysOverlay.show(overlayModel) }
    }

    private var overlayModel: KeysOverlay {
        let given = layoutLabel
        return KeysOverlay.make(table: keys.table, releaseKeyRegistered: releaseKeyRegistered) { code in
            given.map { $0(code) } ?? KeyboardLayout.label(code: code)
        }
    }

    var isShowingKeys: Bool { keysOverlay != nil }

    /// Whether a popover of the window's is open (Spec 10 §9, "When bindings fire", 6).
    var hasPopover: Bool { (outputPopover?.isShown ?? false) || prompt != nil || picker != nil }

    // MARK: - Fields in place and small panels (Spec 10 §10)

    /// Opens a field in place over `anchor`, or over `rect` of it. A field
    /// already open commits first, and stays if it can't.
    func editInPlace(over anchor: NSView, rect: NSRect? = nil, text: String, kind: FieldKind = .edit, label: String, placeholder: String = "",
                     commit: @escaping (String) -> CannotEdit?) {
        if let open = inlineEditor, !open.commitNow() { return }
        let editor = InlineEditor(text: text, kind: kind, label: label, placeholder: placeholder, commit: commit)
        var frame = convert(rect ?? anchor.bounds, from: anchor)
        if kind != .inPlaceText { frame.size.height = max(frame.height, 24) }
        editor.frame = frame.intersection(bounds.insetBy(dx: 2, dy: 2))
        editor.onClose = { [weak self, weak editor] in
            if self?.inlineEditor === editor { self?.inlineEditor = nil }
        }
        // Under the keys overlay, over everything else.
        if let keysOverlay { addSubview(editor, positioned: .below, relativeTo: keysOverlay) } else { addSubview(editor) }
        inlineEditor = editor
        editor.focus()
    }

    /// Spec 10 §10 — "⌘Q, ⌘2 and Lock Station commit an open field first."
    /// Says whether nothing is left open: a field whose text can't be saved
    /// stays, with its reason, and what was asked for waits.
    @discardableResult
    func commitOpenField() -> Bool {
        inlineEditor?.commitNow() ?? true
    }

    /// Shows a small panel in a popover beside `anchor`.
    func present(_ panel: PromptView, at anchor: NSView?, rect: NSRect? = nil) {
        closePrompt()
        panel.finish()
        panel.onClose = { [weak self] in self?.closePrompt() }
        prompt = panel
        promptAnchor = anchor
        popUp(panel, at: anchor, rect: rect, focus: panel.firstField)
    }

    /// The view the open panel hangs from, for the tests: a popover can't be seen offscreen.
    private(set) weak var promptAnchor: NSView?

    /// Spec 11 §4 — the content popover "hangs from that cell in the grid,
    /// scrolled into view, so what is edited sits beside its cue"; with no
    /// cell in view, from `fallback`.
    func presentAtSelectedCell(_ panel: PromptView, fallback: NSView?) {
        let grid = workspace.grid
        grid.scrollSelectionIntoView()
        if let rect = grid.selectionRect, grid.bounds.intersects(rect) {
            present(panel, at: grid, rect: rect)
        } else {
            present(panel, at: fallback)
        }
    }

    /// A window that is on no screen shows no popover; the panel is the same
    /// either way. The popover points at where `anchor` is now and hangs
    /// from the window's own view: a cell or a tile is made again whenever
    /// the engine says something changed, and a panel hung from one would
    /// close under the operator's hands.
    private func popUp(_ panel: NSView, at anchor: NSView?, rect: NSRect? = nil, focus: NSView?) {
        guard let anchor, anchor.window === window, window?.isVisible == true else { return }
        let controller = NSViewController()
        controller.view = panel
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = panel.frame.size
        popover.behavior = .semitransient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        popover.show(relativeTo: convert(rect ?? anchor.bounds, from: anchor), of: self, preferredEdge: .maxX)
        promptPopover = popover
        if let focus { panel.window?.makeFirstResponder(focus) }
        // Spec 11 §4 — text opens "with the cursor at its end".
        if let text = focus as? NSTextView { text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0)) }
    }

    func closePrompt() {
        let open = promptPopover
        promptPopover = nil
        prompt = nil
        picker = nil
        defaultsPanel = nil
        workspace.grid.promptClosed()
        open?.close()
    }

    /// A popover the system closed by itself, on a click elsewhere: the
    /// panel is forgotten, so the keys are the window's again (Spec 10 §9,
    /// "When bindings fire", 6, holds only while one is open).
    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === promptPopover else { return }
        promptPopoverClosed()
    }

    func promptPopoverClosed() {
        promptPopover = nil
        prompt = nil
        picker = nil
        defaultsPanel = nil
        workspace.grid.promptClosed()
    }

    // MARK: - Drops on a cue, and the pool's dialogs (Spec 10 §6, §10)

    /// "The channel popover opens at the drop, with the drop channel ...
    /// picked ... Return or a click sends". The list has the keys while it
    /// is open, so the arrows move its pick and fire nothing (§9).
    func chooseChannel(for drop: CueDrop, cue view: CueCellView) {
        closePrompt()
        let (cell, section) = (view.cell, view.section)
        let heading: String
        switch drop.source {
        case .media(let id):
            let name = model.store.media.first { $0.id == id }.map { MediaPool.name(of: $0.entry) } ?? ""
            heading = Strings.text(.channelsMedia, name, cell.number)
        case .file(let path):
            heading = Strings.text(.channelsFile, (path as NSString).lastPathComponent, cell.number)
        }
        let list = ChannelPickerView(heading: heading, channels: model.store.catalog?.channels ?? [], picked: drop.picked)
        list.finish()
        list.onChoose = { [weak self] channel in self?.model.write(drop, into: cell, in: section, channel: channel) }
        list.onClose = { [weak self] in self?.closePrompt() }
        picker = list
        popUp(list, at: view, focus: list)
    }

    /// Import… (⌘I): "a file dialog", then the files are imported as files dropped on the pool are.
    func importMedia() {
        if let cannot = model.cannotImport { return model.say(.notSent(cannot), at: .pool) }
        chooseFiles?(.importMedia) { [weak self] paths in
            guard let self, !paths.isEmpty else { return }
            self.model.landOnPool(self.model.planOnPool(.files(paths)))
        }
    }

    /// "Replace with… (a file dialog: the app imports the file and sends
    /// `media replace OLD NEW` when the import's `done` names the new id, Spec 8 §6)".
    func replace(media id: String) {
        guard let item = model.store.media.first(where: { $0.id == id }) else { return }
        if let cannot = model.cannotEdit(media: id) { return model.say(.notSent(cannot), at: .pool) }
        chooseFiles?(.replace(name: MediaPool.name(of: item.entry))) { [weak self] paths in
            guard let self, let path = paths.first else { return }
            if let cannot = self.model.imports.importFile(path, replacing: id) { self.model.say(.notSent(cannot), at: .pool) }
        }
    }

    /// "Defaults… (a popover editing its trim in and out, loop, gain, grade, sync offset and default channel ...)".
    private(set) var defaultsPanel: DefaultsPanel?

    func showDefaults(of id: String, at anchor: NSView?) {
        guard let item = model.store.media.first(where: { $0.id == id }) else { return }
        let made = Prompts.mediaDefaults(item, model: model, machineRoot: machineRoot)
        present(made.panel, at: anchor)
        defaultsPanel = made
    }

    /// Reveal in Finder, for a media item's file.
    func reveal(media id: String) {
        if let url = model.location(ofMedia: id, machineRoot: machineRoot) { reveal?(url) }
    }

    /// Reveal in Finder, for one of the media root's folders.
    func reveal(mediaFolder folder: String) {
        if let root = model.mediaRoot(machineRoot: machineRoot) { reveal?(folder.isEmpty ? root : root.appendingPathComponent(folder)) }
    }

    // MARK: - Sheets to choose from (Spec 10 §14)

    /// Puts a sheet of things to choose from on the main window (Spec 10
    /// §4: "every confirmation and file dialog is a sheet on the main window").
    func present(sheet view: PickerSheetView) {
        closeSheet()
        view.onClose = { [weak self] in self?.closeSheet() }
        sheetView = view
        // A window that is on no screen shows no sheet; what it would hold is the same either way.
        guard let window, window.isVisible else { return }
        let controller = NSViewController()
        controller.view = view
        let sheet = NSWindow(contentViewController: controller)
        sheet.styleMask = [.titled]
        sheet.appearance = NSAppearance(named: .darkAqua)
        sheet.setContentSize(view.frame.size)
        window.beginSheet(sheet)
        sheetWindow = sheet
    }

    func closeSheet() {
        if let sheetWindow { window?.endSheet(sheetWindow) }
        sheetWindow = nil
        sheetView = nil
    }

    /// Spec 10 §14, "A list's versions" — Restore a Version…, from a list's menu or its header's.
    func restoreVersion(of listUuid: String) {
        model.versions(ofList: listUuid) { [weak self] title, versions, onAir in
            guard let self else { return }
            let cannot = self.model.cannotEdit(listUuid: listUuid)
            self.present(sheet: Sheets.versions(title: title, versions: versions, onAir: onAir, cannot: cannot) { [weak self] version in
                // The question that follows names the version whole, and is a sheet of its own.
                self?.closeSheet()
                self?.model.restore(version, ofList: listUuid)
            })
        }
    }

    /// Spec 10 §14, "Snapshots" — Restore a Snapshot…: the sheet of
    /// snapshots, which "shows it working until its result" and then says a
    /// refusal "with its reason in plain words".
    func restoreSnapshot() {
        if let cannot = model.cannotRestore { return model.say(.notSent(cannot), at: .top) }
        model.snapshots { [weak self] snapshots in
            guard let self else { return }
            let machine = self.model.store.catalog?.settings?.uuid.uuidString ?? self.model.store.hello?.machine
            let sheet = Sheets.snapshots(snapshots, thisMachine: machine, cannot: self.model.cannotRestore) { [weak self] snapshot in
                guard let self else { return }
                self.model.restore(snapshot, began: { [weak self] in
                    self?.sheetView?.show(status: Strings.text(.snapshotsWorking))
                    self?.sheetView?.buttons.forEach { $0.isEnabled = false }
                }, ended: { [weak self] rejection in
                    guard let sheet = self?.sheetView else { return }
                    sheet.buttons.forEach { $0.isEnabled = true }
                    if let rejection {
                        sheet.show(status: StateWording.refusal(rejection), isProblem: true)
                    } else {
                        sheet.show(status: Strings.text(.snapshotsRestored))
                    }
                })
            }
            self.present(sheet: sheet)
        }
    }

    /// What the window last told VoiceOver, for a test; the newest last.
    private(set) var spoken: [String] = []

    /// Spec 10 §15 — an announcement: VoiceOver reads it over whatever it was reading.
    func say(_ words: String) {
        spoken.append(words)
        if spoken.count > 20 { spoken.removeFirst(spoken.count - 20) }
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Spec 10 §15 — the system's Increase Contrast and Reduce Motion, as they stand: "Increase Contrast thickens
    /// borders and outlines", and Reduce Motion "shows the transition bar's end state instead of running it".
    func follow(increaseContrast: Bool, reduceMotion: Bool) {
        Look.increasesContrast = increaseContrast
        model.reducesMotion = reduceMotion
        refreshAll()
        var waiting: [NSView] = [self]
        while let view = waiting.popLast() {
            view.needsDisplay = true
            waiting.append(contentsOf: view.subviews)
        }
    }

    /// "The keys overlay (Help ▸ Keys, ⌘/, or ? in the top bar)".
    func showKeys() {
        guard keysOverlay == nil else { return }
        // Digits that were waiting are no longer seen: they don't wait under the overlay.
        keys.clearDigits()
        let overlay = KeysOverlayView(overlayModel)
        overlay.onClose = { [weak self] in self?.hideKeys() }
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        keysOverlay = overlay
        (window as? MainWindow)?.handKeysBack()
        NSAccessibility.post(element: overlay, notification: .layoutChanged)
    }

    /// "Escape or a click closes it."
    func hideKeys() {
        keysOverlay?.removeFromSuperview()
        keysOverlay = nil
    }

    func toggleKeys() {
        if isShowingKeys { hideKeys() } else { showKeys() }
    }

    /// ⌘K: "The command bar ... ⌘K focuses it."
    func focusCommandBar() {
        guard keys.showsCommandBar else { return }
        window?.makeFirstResponder(commandBar.field)
    }

    /// Spec 10 §9 as corrected 2026-12-08 (Area 28; G-146) — a line of the command log "puts its command in the bar,
    /// unsent, the bar taking the focus with the caret at the end, so Return sends it and Escape leaves it ... What a
    /// click puts in the bar doesn't join ↑ and ↓'s commands, which are those sent."
    func putInCommandBar(_ text: String) {
        guard keys.showsCommandBar, model.mode == .show else { return }
        keys.typeInBar(text)
        commandBar.refresh()
        let field = commandBar.field
        if window?.firstResponder !== field.currentEditor() { window?.makeFirstResponder(field) }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    /// Spec 10 §4 as corrected 2026-12-08 (Area 28) — "View ▸ Command Log ... opens or collapses it".
    func toggleCommandLog() {
        guard keys.showsCommandBar, model.mode == .show else { return }
        model.setCommandLogOpen(!model.settings.commandLogOpen)
    }

    /// The focus moved: the top bar says what a focused field's keys do (Spec 10 §8).
    func focusChanged() {
        topBar.fieldHint = KeyTap.fieldKind(window?.firstResponder).map { KeyWording.hint($0.hint) }
    }

    // MARK: - Edit mode (Spec 11 §2)

    /// "Mode ▸ Edit (⌘2) or Edit in the top bar opens the last page on what
    /// show mode had in hand". A field open in place commits first (Spec 10 §10).
    func enterEdit() {
        guard model.mode == .show, commitOpenField() else { return }
        closePrompt()
        model.editing.open()
    }

    /// "a double-click on a cue that isn't a text cue, or Edit Cue in a cue's menu, opens the Cues page on that cue".
    func enterEdit(cue: CueCell, in section: GridSection) {
        guard model.mode == .show, commitOpenField() else { return }
        closePrompt()
        model.editing.open(cue: cue, in: section)
    }

    /// Opens edit mode on one of its pages, as Edit on a macro tile and Edit in Stack Editor do.
    func enterEdit(page: EditPage) {
        guard commitOpenField() else { return }
        closePrompt()
        if model.mode == .edit { model.editing.show(page: page) } else { model.editing.open(page: page) }
    }

    /// "Show in the top bar, Escape with nothing else to close (below), or
    /// Mode ▸ Show (⌘1) returns to show mode ... An open field commits first".
    func leaveEdit() {
        guard model.mode == .edit else { return }
        closePrompt()
        let left = model.editing.leave { [weak self] in
            guard let self else { return true }
            guard self.commitOpenField() else { return false }
            // A field of edit mode's commits as the cursor leaves it; what can't be sent keeps edit mode open.
            if let editor = self.window?.firstResponder as? NSText, editor.isDescendant(of: self.inspector) || editor.isFieldEditor || editor is any TextEditorField {
                self.window?.makeFirstResponder(self)
            }
            if case .notSent? = self.model.editing.notice { return false }
            return true
        }
        if left { window?.makeFirstResponder(self) }
    }

    /// "When it comes on from elsewhere, edit mode closes to show mode on
    /// the same cue, and an open field's unsent text is offered in a sheet
    /// with Copy, since the engine would refuse it."
    private func offerUnsentText() {
        closePrompt()
        guard let editor = window?.firstResponder as? NSText,
              editor.isDescendant(of: inspector) || editor is any TextEditorField
                || (editor.isFieldEditor && (editor.delegate as? NSView)?.isDescendant(of: inspector) == true) else { return }
        // Spec 11 §5 — the text editor's chunk has sent what it could; what waits to be sent is what the lock refuses.
        let text = editor is any TextEditorField ? (model.editing.text.unsent ?? "") : editor.string
        guard !text.isEmpty else { return }
        unsentText = text
        window?.makeFirstResponder(self)
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = UnavailableWording.sentence(for: .locked)
        alert.informativeText = text
        alert.addButton(withTitle: Strings.text(.fieldCopy))
        alert.addButton(withTitle: Strings.text(.cancel))
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }

    /// What `placeModes` decided from, last time: a change that leaves it the same shows and hides nothing (Area 22: a
    /// divider's step showed and hid every region again).
    private struct Placed: Equatable {
        var mode: WindowMode
        var page: EditPage
        var commandBar: Bool
        var browserTab: BrowserTab
    }

    private var placed: Placed?
    /// How many times the regions were placed: what the test that a divider's step places none reads.
    private(set) var placements = 0

    /// Shows or hides each mode's regions, and tells the left column which tab of the Browser it is.
    private func placeModes() {
        let now = Placed(mode: model.mode, page: model.editing.page, commandBar: keys.showsCommandBar, browserTab: model.settings.browserTab)
        guard now != placed else { return }
        placed = now
        placements += 1
        let editing = model.mode == .edit
        for view in [grid, pool, preview, nextRow, tabs, strip, leftDivider, rightDivider, poolDivider, tabsDivider] as [NSView] { view.isHidden = editing }
        commandBar.isHidden = editing || !keys.showsCommandBar
        commandLog.isHidden = commandBar.isHidden
        // Shown again by the layout while the log is open.
        if editing { logDivider.isHidden = true }
        for view in [workspace, previewPanel, programPanel, browserDivider, monitorsDivider] as [NSView] {
            view.isHidden = !editing
        }
        // Spec 11 §2, "Where a page's parts sit" — the Browser is the Cues and Text pages'; the other pages put their own
        // list in its place; the Cues and Presets pages have an inspector, each its own.
        let page = model.editing.page
        browser.isHidden = !editing || !page.usesBrowser
        pageList.isHidden = !editing || page.usesBrowser
        inspector.isHidden = !editing || page != .cues
        presetInspector.isHidden = !editing || page != .presets
        inspectorDivider.isHidden = !editing || !page.hasInspector
        // Spec 10 §4 — "Both modes draw their regions alike ... on the darker ground between panels". In edit mode the
        // left column is laid over the Browser's panel, which draws the chrome itself.
        fill = Palette.gut
        dress(left, asPanel: !editing)
        let tab = editing && page.usesBrowser ? model.settings.browserTab : nil
        left.isHidden = tab == .media || (editing && !page.usesBrowser)
        if left.tab != tab { left.tab = tab }
    }

    /// Edit mode's regions, each with how it is redrawn.
    private var editRegions: [(view: NSView, refresh: () -> Void)] {
        [(browser, { [unowned self] in browser.refresh() }), (left, { [unowned self] in left.refresh() }),
         (workspace, { [unowned self] in workspace.refresh() }), (previewPanel, { [unowned self] in previewPanel.refresh() }),
         (programPanel, { [unowned self] in programPanel.refresh() }), (inspector, { [unowned self] in inspector.refresh() }),
         (presetInspector, { [unowned self] in presetInspector.refresh() }), (pageList, { [unowned self] in pageList.refresh() })]
    }

    /// Edit mode's regions that were hidden when a change came: each is redrawn when it shows again.
    private var staleEditRegions: Set<ObjectIdentifier> = []

    /// Adam's order of 2026-12-05 (Area 20) — "a hidden region refreshes when it shows again": the regions that show
    /// are redrawn, and the others when they next show.
    private func refreshEdit() {
        for region in editRegions {
            if region.view.isHiddenOrHasHiddenAncestor {
                staleEditRegions.insert(ObjectIdentifier(region.view))
            } else {
                staleEditRegions.remove(ObjectIdentifier(region.view))
                region.refresh()
            }
        }
    }

    /// The regions that were hidden when a change came and show now.
    private func refreshShownStale() {
        guard !staleEditRegions.isEmpty else { return }
        for region in editRegions where !region.view.isHiddenOrHasHiddenAncestor {
            if staleEditRegions.remove(ObjectIdentifier(region.view)) != nil { region.refresh() }
        }
    }

    /// Redraws the regions a change touches.
    func refresh(_ changes: Set<ShowModel.Change>) {
        let editing = model.mode == .edit
        // A grade's pictures as they come while its video plays: the stage alone (Spec 11 §9, G-43).
        if changes == [.stage] {
            if editing { workspace.objects.stage.refresh() }
            return
        }
        // Spec 10 §9 as corrected 2026-12-08 (Area 28) — a line that comes draws the log alone: "the bar and the grid
        // never move as lines come" (§4). Hidden, the log draws when it shows again.
        if changes.contains(.commandLog) {
            commandLog.refresh()
            if changes == [.commandLog] { return }
        }
        // Spec 10 §7 as corrected 2026-12-07 (G-88) — the seek step: Back and Ahead take it in place, nothing else.
        if changes.contains(.seekStep) {
            tabs.transport.showStep()
            if changes == [.seekStep] { return }
        }
        // The cue grid's zoom: the grid and its slider alone (Area 20: "zoom and dividers redraw only what they move").
        if changes == [.gridZoom] {
            if editing { workspace.zoomChanged() }
            return
        }
        // The show grid's cells' size (Area 24): its cells placed again and its slider, with the regions placed again in
        // case the grid's least height moved the pool's divider; nothing is built or made again.
        if changes.contains(.cueSize) {
            if editing { gridIsStale = true } else { grid.cueSizeChanged() }
            needsLayout = true
            if changes == [.cueSize] { return }
        }
        if changes.contains(.layout) || changes.contains(.edit) { placeModes() }
        // A region placeModes showed again, when no change redraws edit mode's regions anyway.
        if changes.contains(.layout), !changes.contains(.edit) { refreshShownStale() }
        if editing {
            if changes.contains(.edit) {
                refreshEdit()
                topBar.refresh()
            } else {
                if changes.contains(.gridZoom) { workspace.zoomChanged() }
                // Show mode's changes that edit mode's regions show too: the pool's items, what is live, the outputs.
                if changes.contains(.pool) { browser.refresh() }
                if !changes.isDisjoint(with: [.right, .top, .grid]) { programPanel.refresh() }
            }
        }
        if changes.contains(.top) { topBar.refresh() }
        if changes.contains(.left) { left.refresh() }
        if changes.contains(.grid) {
            // Spec 11 §13 as corrected 2026-12-05 (Area 20) — "While edit mode is open the show grid it hides isn't
            // refreshed, and it is refreshed once on the way back".
            if editing { gridIsStale = true } else { grid.refresh() }
            topBar.refresh()
        }
        if !editing, gridIsStale {
            gridIsStale = false
            grid.refresh()
        }
        if changes.contains(.pool) { pool.refresh() }
        if changes.contains(.right) {
            preview.refresh()
            nextRow.refresh()
            // The tab drawn once: by its fold when that changes, else by itself.
            let collapsed = PanelCollapseRule.isCollapsed(windowHeight: Double(bounds.height), setting: model.settings.tabbedPanelCollapsed)
            if tabs.isCollapsed != collapsed { tabs.isCollapsed = collapsed } else { tabs.refresh() }
        }
        if changes.contains(.strip) { strip.refresh() }
        // A cell's word about a drop: the cells stay as they are, and say it.
        if changes.contains(.dropNotes) {
            if !changes.contains(.grid) { grid.refreshNotes() }
            if !changes.contains(.strip) { strip.refreshNotes() }
        }
        if changes.contains(.layout) {
            // A divider moved: the regions are placed again and the lines between them redrawn. The left column's split
            // is drawn inside it, so the column is laid out and drawn again when that moved; a region whose frame a
            // divider changes AppKit lays out and draws again itself (Area 20: "dividers redraw only what they move").
            if model.settings.leftSplit != leftSplitShown {
                leftSplitShown = model.settings.leftSplit
                left.needsLayout = true
                left.needsDisplay = true
            }
            // The ground is one fill under the panels: moving them asks nothing of it (Area 22: each step of a divider
            // marked the whole window).
        }
        needsLayout = true
    }

    func refreshAll() {
        refresh([.top, .left, .grid, .pool, .right, .strip])
    }

    // MARK: - Clocks

    /// Starts what moves without an event: the countdowns four times a second, the pictures at the display's pace.
    /// Spec 10 §2 — the engine sends a stack's newest frame "at most 30 a second" on its own clock. Read on the
    /// display's refresh, each frame shows within a refresh of its arrival; read on a 30 Hz timer of the app's own,
    /// the two clocks beat, and some frames showed twice and others never (Adam's try, 2026-11-24).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        slow?.invalidate()
        pictures?.invalidate()
        pictures = nil
        guard window != nil else { return }
        let slowTimer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(slowTimer, forMode: .common)
        slow = slowTimer
        let link = displayLink(target: self, selector: #selector(pictureStep(_:)))
        link.add(to: .main, forMode: .common)
        pictures = link
    }

    @objc private func pictureStep(_ link: CADisplayLink) {
        drawPictures()
    }

    /// What counts on the app's clock between events (Spec 10 §3).
    func tick() {
        topBar.refresh()
        if model.mode == .edit {
            // The armed countdown under the Program picture counts on the app's clock too.
            programPanel.refresh()
            return
        }
        grid.tick()
        strip.tick()
        // Spec 10 §7 as corrected 2026-11-30 — the Transport tab's times, in place: never its controls made again.
        tabs.refreshTransport()
        tabs.redrawIfWaiting()
    }

    func drawPictures() {
        mach?.poll()
        if model.mode == .edit {
            programPanel.draw()
            previewPanel.draw()
            return
        }
        preview.draw()
        strip.draw()
        // The seek head moves at the display's pace while media plays, not four times a second.
        tabs.transport.stepHead()
    }

    // MARK: - Layout (Spec 10 §4)

    override func layout() {
        super.layout()
        let w = bounds.width
        let bannerHeight = banner.isHidden ? 0 : banner.fittingSize.height
        banner.frame = NSRect(x: 0, y: 0, width: w, height: bannerHeight)
        if model.mode == .edit {
            // Spec 11 §2 — "Edit mode keeps the main window and lays it out its own way".
            let settings = model.settings
            let frame = EditFrame.make(width: Double(w), height: Double(bounds.height), top: Double(bannerHeight), browser: settings.editBrowserWidth,
                                       monitors: settings.editMonitorsWidth, inspector: settings.editInspectorHeight,
                                       hasInspector: model.editing.page.hasInspector)
            func rect(_ box: EditFrame.Box) -> NSRect { NSRect(x: box.x, y: box.y, width: box.width, height: box.height) }
            topBar.frame = rect(frame.topBar)
            browser.frame = rect(frame.browser)
            workspace.frame = rect(frame.workspace)
            previewPanel.frame = rect(frame.preview)
            programPanel.frame = rect(frame.program)
            inspector.frame = rect(frame.inspector)
            presetInspector.frame = rect(frame.inspector)
            pageList.frame = rect(frame.browser)
            // The dividers sit in the gaps, a few points either side of each.
            let thick = DividerView.thickness
            let gap = CGFloat(EditFrame.gap)
            browserDivider.frame = NSRect(x: browser.frame.maxX + gap / 2 - thick / 2, y: browser.frame.minY, width: thick, height: browser.frame.height)
            monitorsDivider.frame = NSRect(x: previewPanel.frame.minX - gap / 2 - thick / 2, y: workspace.frame.minY, width: thick,
                                           height: workspace.frame.height)
            inspectorDivider.frame = NSRect(x: inspector.frame.minX, y: inspector.frame.minY - gap / 2 - thick / 2, width: inspector.frame.width, height: thick)
            // The Playlists and Library tabs are show mode's own two windows, laid over the Browser's body.
            left.frame = browser.frame.insetBy(dx: 1, dy: 1).offsetBy(dx: 0, dy: 0)
            left.frame.origin.y += PanelView.headerHeight
            left.frame.size.height -= PanelView.headerHeight
            keysOverlay?.frame = bounds
            // Edit mode's ground has no right column's panel: show mode draws its own again when it comes back.
            if groundDrawn != nil {
                groundDrawn = nil
                needsDisplay = true
            }
            return
        }
        topBar.frame = NSRect(x: 0, y: bannerHeight, width: w, height: TopBarView.height)
        // Spec 10 §4 — "each a panel ... on the darker ground between panels, 4 points apart". A column's width is its
        // share of the window, gaps included: its panel stands 4 points in from the window's edge and half a gap in
        // from the divider's line, so the dividers sit in the gaps.
        let gap = CGFloat(EditFrame.gap)
        let top = bannerHeight + TopBarView.height + gap
        let height = max(0, bounds.height - gap - top)
        // "Left column ... 248 points wide by default, 200 to 360"; "Right column ... 380 points wide by default, 340 to 480".
        let leftWidth = CGFloat(ViewSettings.clampedLeft(model.settings.leftColumnWidth))
        let rightWidth = CGFloat(ViewSettings.clampedRight(model.settings.rightColumnWidth))
        left.frame = NSRect(x: gap, y: top, width: leftWidth - gap - gap / 2, height: height)
        let centerWidth = max(200, w - leftWidth - rightWidth)
        let centerX = leftWidth + gap / 2
        let centerInner = centerWidth - gap
        // "The grid keeps at least its header and one row of cues".
        let wanted = poolDragHeight ?? CGFloat(PoolDivider.height(model.settings.panel, center: Double(height), collapsed: Double(PoolView.collapsedHeight)))
        // What the grid keeps at least: its header and one row of cues.
        let gridLeast = GridView.leastHeight(cellHeight: CueCellView.height(cellWidth: model.shownCueWidth, settings: model.settings))
        // Spec 10 §9 as corrected 2026-12-08 (Area 28) — the center is "the command log over the bar (§9); then the cue
        // grid over the Media pool panel". "When the window is too short for both, the pool gives way first, then the
        // log, down to its first row and two lines, so the grid keeps its header and one row of cells; the height set
        // comes back as the room does (G-150)."
        let barHeight = commandBar.isHidden ? 0 : CommandBarView.height
        var logHeight: CGFloat = 0
        if !commandLog.isHidden {
            logRoom = max(CGFloat(CommandLogLayout.minimumHeight),
                          height - gap - barHeight - gap - gridLeast - gap - PoolView.headerHeight)
            logHeight = model.settings.commandLogOpen
                ? min(CGFloat(CommandLogLayout.clamped(model.settings.commandLogHeight)), logRoom)
                : CGFloat(CommandLogLayout.collapsedHeight)
        }
        commandLog.frame = NSRect(x: centerX, y: top, width: centerInner, height: logHeight)
        // "The command bar ... is a panel across the center when on, under the command log (below) and over the grid."
        let barTop = top + (logHeight > 0 ? logHeight + gap : 0)
        commandBar.frame = NSRect(x: centerX, y: barTop, width: centerInner, height: barHeight)
        let gridTop = barTop + (barHeight > 0 ? barHeight + gap : 0)
        let poolHeight = min(wanted, max(PoolView.headerHeight, top + height - gridTop - gap - gridLeast))
        pool.frame = NSRect(x: centerX, y: top + height - poolHeight, width: centerInner, height: poolHeight)
        grid.frame = NSRect(x: centerX, y: gridTop, width: centerInner, height: max(0, pool.frame.minY - gap - gridTop))

        let half = DividerView.thickness / 2
        leftDivider.frame = NSRect(x: leftWidth - half, y: top, width: DividerView.thickness, height: height)
        rightDivider.frame = NSRect(x: leftWidth + centerWidth - half, y: top, width: DividerView.thickness, height: height)
        poolDivider.frame = NSRect(x: centerX, y: pool.frame.minY - gap / 2 - half, width: centerInner, height: DividerView.thickness)
        // Collapsed, the log has no height of its own to set.
        logDivider.isHidden = commandLog.isHidden || !model.settings.commandLogOpen
        logDivider.frame = NSRect(x: centerX, y: commandLog.frame.maxY + gap / 2 - half, width: centerInner, height: DividerView.thickness)

        // Spec 10 §4 — "The right column is four panels ...: the preview, the next row, the tabbed panel and the strip, each
        // with its own edge, 4 points apart." The tabbed panel keeps one height, whatever it shows (§7 as corrected).
        let rx = leftWidth + centerWidth + gap / 2
        let rw = rightWidth - gap / 2 - gap
        var y = top
        let pictureWidth = rw - 2 * Kit.Space.regular
        let previewHeight = model.settings.multiviewer ? min(height * 0.42, rw * 0.9) : pictureWidth * 9 / 16 + PreviewView.chrome
        preview.frame = NSRect(x: rx, y: y, width: rw, height: previewHeight)
        y += previewHeight + gap
        nextRow.frame = NSRect(x: rx, y: y, width: rw, height: NextRowView.height)
        y += NextRowView.height + gap
        rightColumnAvailable = max(0, top + height - y - gap)
        // "While it is less than 1000 points high the tabbed panel collapses to its tab bar ... and the strip takes the space".
        let collapsed = PanelCollapseRule.isCollapsed(windowHeight: Double(bounds.height), setting: model.settings.tabbedPanelCollapsed)
        if tabs.isCollapsed != collapsed { tabs.isCollapsed = collapsed }
        let tabsHeight = tabs.height(available: rightColumnAvailable)
        tabs.frame = NSRect(x: rx, y: y, width: rw, height: tabsHeight)
        tabsDivider.frame = NSRect(x: rx, y: tabs.frame.maxY + gap / 2 - half, width: rw, height: DividerView.thickness)
        tabsDivider.isHidden = collapsed
        y += tabsHeight + gap
        strip.frame = NSRect(x: rx, y: y, width: rw, height: max(0, top + height - y))
        keysOverlay?.frame = bounds
        // The ground, drawn again only when it moves (Area 20, Adam's order of 2026-12-05: "the layout stops redrawing
        // the top bar and right column"): every refresh lays the window out.
        let ground = Ground(bounds: bounds)
        if ground != groundDrawn {
            groundDrawn = ground
            needsDisplay = true
        }
    }

    /// The right column's height under the next row: what the tabbed panel and the strip share.
    private(set) var rightColumnAvailable: CGFloat = 0

    /// The window's ground as it was last drawn.
    private struct Ground: Equatable {
        var bounds: NSRect
    }

    private var groundDrawn: Ground?

    /// Spec 10 §4 — "Both modes draw their regions alike: each a panel with a hairline outline and rounded corners".
    /// The grid keeps its own outline, which turns amber while it browses.
    private func dress(_ view: Surface, asPanel: Bool) {
        view.radius = asPanel ? Kit.Corner.regular : 0
        view.wantsLayer = true
        view.layer?.cornerRadius = asPanel ? Kit.Corner.regular : 0
        view.layer?.masksToBounds = asPanel
        if view !== grid { view.outline = asPanel ? Palette.hairline : nil }
        if asPanel { view.fill = Palette.panel }
        // The panels a column's divider resizes, which draw nothing else of their own, are drawn by their layers.
        view.drawnByLayer = asPanel && [grid, preview, nextRow, tabs, strip].contains { $0 === view }
    }

    // MARK: - An output's details (Spec 10 §8)

    /// "A click opens the output's details (its device, format, reference,
    /// state, and its presented, late and dropped counts from `metrics`)
    /// with a Stack ▸ menu that switches its live stack (`output N stack M`)."
    func outputDetails(for dot: OutputDot) -> OutputDetailsView? {
        guard let output = model.store.catalog?.outputs.first(where: { $0.number == dot.number }) else { return nil }
        let details = OutputDetails.make(output: output, dot: dot, status: model.store.outputs[dot.number], devices: model.store.devices,
                                         metrics: model.store.metrics)
        return OutputDetailsView(details, stacks: model.store.catalog?.stacks ?? [], cannotSend: model.store.cannotSend, onStack: { [weak self] stack in
            self?.model.send(Actions.outputStack(output: dot.number, stack: stack))
            self?.outputPopover?.close()
        }, onScreen: { [weak self] screen, putBack in
            self?.onScreen?(screen, putBack)
            self?.outputPopover?.close()
        })
    }

    /// Spec 10 §8 — an output's Release This Screen and Put Back on This
    /// Screen: the screen, and whether it is put back. The app's controller
    /// holds the released screens (§9), so it takes them.
    var onScreen: ((String, Bool) -> Void)?

    private func showOutput(_ dot: OutputDot, at anchor: NSView) {
        guard let view = outputDetails(for: dot) else { return }
        outputPopover?.close()
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        outputPopover = popover
    }
}

/// Spec 10 §4, "Menus" — "The menu bar holds every app-level action, with
/// these shortcuts." An entry whose area hasn't been built is there and
/// disabled, so the bar is the spec's from the first build.
@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    private weak var controller: AppController?
    private var updates: [() -> Void] = []
    let menu = NSMenu()

    init(controller: AppController?) {
        self.controller = controller
        super.init()
        build()
    }

    private var model: ShowModel? { controller?.model }
    private var view: ShowWindowView? { controller?.windowController.regions }

    private func add(_ title: StringKey, to items: [NSMenuItem]) {
        let top = NSMenuItem()
        let sub = NSMenu(title: Strings.text(title))
        sub.autoenablesItems = false
        sub.delegate = self
        for item in items { sub.addItem(item) }
        top.submenu = sub
        menu.addItem(top)
    }

    /// `reason` says why a disabled item is (Spec 10 §1, "shows disabled with the reason"): its tooltip while disabled.
    private func item(_ title: StringKey, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], state: (() -> Bool)? = nil,
                      enabled: (() -> Bool)? = nil, named: (() -> String)? = nil, reason: (() -> String?)? = nil,
                      _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: Strings.text(title), key: key, modifiers: modifiers, run)
        if let enabled { item.isAllowed = { enabled() } }
        updates.append { [weak item] in
            if let state { item?.state = state() ? .on : .off }
            if let enabled { item?.isEnabled = enabled() }
            if let named { item?.title = named() }
            if let reason { item?.toolTip = item?.isEnabled == false ? reason() : nil }
        }
        return item
    }

    /// An item the menu doesn't show whose key still works: a second key for the item before it.
    private func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    /// Why an edit can't be made now, in words: the lock, the engine away, read-only masters.
    private func why(_ reason: Unavailable?) -> String? {
        reason.map { UnavailableWording.sentence(for: $0) }
    }

    /// Spec 11 §2 — "The pages are picked in the top bar's page picker, and
    /// in the View menu with ⌥⌘1 to ⌥⌘6"; each opens edit mode on it from show mode.
    private func editPages() -> [NSMenuItem] {
        let keys: [EditPage: StringKey] = [.cues: .editPageCues, .text: .editPageText, .stacks: .editPageStacks, .channels: .editPageChannels,
                                           .presets: .editPagePresets, .objects: .editPageObjects]
        return EditPage.allCases.compactMap { page in
            guard let key = keys[page] else { return nil }
            return item(key, key: String(page.shortcut), modifiers: [.option, .command],
                        state: { [weak self] in self?.model?.mode == .edit && self?.model?.editing.page == page },
                        enabled: { [weak self] in page.isBuilt && self?.model?.editing.cannotOpen == nil }) { [weak self] in self?.view?.enterEdit(page: page) }
        }
    }

    /// The field being typed in, whose own typing ⌘Z undoes (Spec 10 §10).
    private var typingField: NSTextView? {
        NSApplication.shared.keyWindow?.firstResponder as? NSTextView ?? controller?.windowController.window.firstResponder as? NSTextView
    }

    /// Spec 10 §10, "Undo and redo" — "Edit ▸ Undo and Redo send `undo` and
    /// `redo` ... While a text field has the focus, ⌘Z and ⇧⌘Z undo its own
    /// typing instead (Spec 5 §8)". The text editor is the exception (Spec 11
    /// §5, choice A-5): it keeps no undo of its own, so the menu is the
    /// library's there, named from the history, and "Edit ▸ Undo, naming it,
    /// still undoes it"; ⌘Z itself the editor takes first.
    private func history(undo: Bool) -> NSMenuItem {
        item(undo ? .menuUndo : .menuRedo, key: "z", modifiers: undo ? [.command] : [.shift, .command],
             enabled: { [weak self] in
                 if self?.typingField is TextEditorField, let model = self?.model {
                     return undo ? model.undoStep != nil || (model.cannotUndo == nil && model.editing.text.unsent != nil) : model.redoStep != nil
                 }
                 if let field = self?.typingField { return undo ? field.undoManager?.canUndo ?? false : field.undoManager?.canRedo ?? false }
                 return (undo ? self?.model?.undoStep : self?.model?.redoStep) != nil
             },
             named: { [weak self] in
                 if let field = self?.typingField, !(field is TextEditorField) { return Strings.text(undo ? .menuUndo : .menuRedo) }
                 return EditWording.menuTitle(undo: undo, step: undo ? self?.model?.undoStep : self?.model?.redoStep)
             },
             { [weak self] in
                 if self?.typingField is TextEditorField {
                     self?.model?.editing.text.undoFromMenu(undo: undo)
                 } else if let field = self?.typingField {
                     if undo { field.undoManager?.undo() } else { field.undoManager?.redo() }
                 } else if undo {
                     self?.model?.undo()
                 } else {
                     self?.model?.redo()
                 }
             })
    }

    /// Spec 10 §4's Edit menu — "in edit mode's text editor, Split Cue Return, Move Line to Previous Cue ⌥⌘↑, Move
    /// Line to Next Cue ⌥⌘↓ and Paste as Two-Line Cues ⌥⌘V (Spec 11 §5)": there always, enabled while the editor has
    /// the focus.
    private func textEditorItems() -> [NSMenuItem] {
        let up = String(utf16CodeUnits: [unichar(NSUpArrowFunctionKey)], count: 1)
        let down = String(utf16CodeUnits: [unichar(NSDownArrowFunctionKey)], count: 1)
        return [
            .separator(),
            item(.menuSplitCue, key: "\r", modifiers: [], enabled: { [weak self] in self?.view?.workspace.text.isEditing ?? false }) { [weak self] in
                self?.view?.workspace.text.splitAtCaret()
            },
            item(.menuMoveLinePrevious, key: up, modifiers: [.option, .command],
                 enabled: { [weak self] in self?.view?.workspace.text.canMoveLineAtCaret(previous: true) ?? false }) { [weak self] in
                self?.view?.workspace.text.moveLineAtCaret(previous: true)
            },
            item(.menuMoveLineNext, key: down, modifiers: [.option, .command],
                 enabled: { [weak self] in self?.view?.workspace.text.canMoveLineAtCaret(previous: false) ?? false }) { [weak self] in
                self?.view?.workspace.text.moveLineAtCaret(previous: false)
            },
            item(.menuPasteTwoLines, key: "v", modifiers: [.option, .command],
                 enabled: { [weak self] in self?.view?.workspace.text.canPasteTwoLines ?? false }) { [weak self] in
                self?.view?.workspace.text.pasteAsTwoLineCues()
            },
        ]
    }

    private func standard(_ title: StringKey, _ action: Selector, key: String) -> NSMenuItem {
        NSMenuItem(title: Strings.text(title), action: action, keyEquivalent: key)
    }

    private func build() {
        let quit = NSMenuItem(title: Strings.text(.menuQuit), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(.appName, to: [
            item(.menuAbout) { [weak self] in self?.controller?.showAbout() },
            .separator(),
            // Spec 10 §11 — "Settings (⌘,)" (Area 17).
            item(.menuSettings, key: ",") { [weak self] in self?.controller?.showSettings() },
            // Spec 10 §4 — "Lock Station ⌃⌘L, which reads Unlock Station… while the lock is on (§12)" (Area 18).
            item(.menuLock, key: "l", modifiers: [.control, .command],
                 enabled: { [weak self] in self?.model?.lock.cannotUseStation == nil },
                 named: { [weak self] in self?.model?.lock.stationTitle ?? Strings.text(.menuLock) },
                 reason: { [weak self] in self?.model?.lock.cannotUseStation.map { LockWording.cannot($0) } }) { [weak self] in
                self?.model?.lock.station(from: .window)
            },
            .separator(),
            quit,
        ])
        // Spec 10 §5 — "New playlist: the window's + button or ⌘N"; "New List (⇧⌘N, or New List Here)".
        let newPlaylist = item(.menuNewPlaylist, key: "n", enabled: { [weak self] in self?.model?.cannotEditMachine == nil },
                               reason: { [weak self] () -> String? in self?.why(self?.model?.cannotEditMachine) }) { [weak self] in
            self?.view?.left.beginNewPlaylist()
        }
        let newList = item(.menuNewList, key: "n", modifiers: [.shift, .command], enabled: { [weak self] in self?.model?.cannotEditMasters == nil },
                           reason: { [weak self] () -> String? in self?.why(self?.model?.cannotEditMasters) }) { [weak self] in
            self?.view?.left.newList()
        }
        // Spec 10 §6, "The header" — "Import… (⌘I, a file dialog)".
        let importMedia = item(.menuImportMedia, key: "i", enabled: { [weak self] in self?.model?.cannotImport == nil },
                               reason: { [weak self] () -> String? in self?.model?.cannotImport.map { EditWording.reason($0) } }) { [weak self] in
            self?.view?.importMedia()
        }
        // Spec 10 §12 — Take Snapshot works under the lock; the restore pickers don't.
        let takeSnapshot = item(.menuTakeSnapshot, enabled: { [weak self] in self?.model?.store.cannotSend == nil }) { [weak self] in
            self?.model?.takeSnapshot()
        }
        let restoreSnapshot = item(.menuRestoreSnapshot, enabled: { [weak self] in self?.model?.cannotRestore == nil },
                                   reason: { [weak self] () -> String? in self?.why(self?.model?.cannotEditMachine) }) { [weak self] in
            self?.view?.restoreSnapshot()
        }
        add(.menuFile, to: [newPlaylist, newList, importMedia, .separator(), takeSnapshot, restoreSnapshot])
        let edit: [NSMenuItem] = [
            history(undo: true), history(undo: false), .separator(),
            standard(.menuCut, #selector(NSText.cut(_:)), key: "x"), standard(.menuCopy, #selector(NSText.copy(_:)), key: "c"),
            standard(.menuPaste, #selector(NSText.paste(_:)), key: "v"), standard(.menuSelectAll, #selector(NSText.selectAll(_:)), key: "a"),
            .separator(),
            item(.menuFindInList, key: "f", enabled: { [weak self] in self?.model?.grid.context != nil }) { [weak self] in self?.view?.grid.focusSearch() },
        ] + textEditorItems()
        add(.menuEdit, to: edit)
        // The text items find their target along the responder chain: AppKit enables Cut, Copy, Paste and Select All
        // by asking it, and leaves Undo, Redo and Find in List, whose targets are their own, as the app set them.
        menu.items.last?.submenu?.autoenablesItems = true
        add(.menuView, to: [
            item(.menuMultiviewer, key: "m", modifiers: [.option, .command], state: { [weak self] in self?.model?.settings.multiviewer ?? false }) { [weak self] in
                self?.model?.change { $0.multiviewer.toggle() }
            },
            item(.menuShowArchived, state: { [weak self] in self?.model?.settings.showsArchivedPlaylists ?? false }) { [weak self] in
                self?.model?.change { $0.showsArchivedPlaylists.toggle() }
            },
            .separator(),
            item(.menuCompactGrid, state: { [weak self] in self?.model?.settings.isCompact ?? false }) { [weak self] in
                self?.model?.change { $0.showsThumbnails.toggle() }
            },
            // Spec 10 §4 as corrected 2026-12-06 (Area 24) — "Changes-Only Thumbnails, disabled while Compact Grid is on;
            // Larger Cues ⌘+, which ⌘= reaches too; Smaller Cues ⌘− (§6)".
            item(.menuChangesOnly, state: { [weak self] in self?.model?.settings.changesOnly ?? false },
                 enabled: { [weak self] in !(self?.model?.settings.isCompact ?? true) }) { [weak self] in
                self?.model?.change { $0.changesOnly.toggle() }
            },
            // Spec 10 §4 as corrected at Area 25's approval (2026-12-07, G-86) — "Section Names (§6, Area 25)".
            item(.menuSectionNames, state: { [weak self] in self?.model?.settings.showsSectionNames ?? true }) { [weak self] in
                self?.model?.change { $0.showsSectionNames.toggle() }
            },
            item(.menuLargerCues, key: "+", enabled: { [weak self] in self?.model?.canEnlargeCues ?? false }) { [weak self] in
                self?.model?.largerCues()
            },
            // Spec 10 §6 as corrected at Area 24's approval — "Larger Cues (⌘+, or ⌘= without Shift, as Zoom In takes in
            // Apple's apps)": a "+" item answers only ⌘⇧= and the keypad's +, so its twin on ⌘= is kept out of sight.
            hidden(item(.menuLargerCues, key: "=", enabled: { [weak self] in self?.model?.canEnlargeCues ?? false }) { [weak self] in
                self?.model?.largerCues()
            }),
            item(.menuSmallerCues, key: "-", enabled: { [weak self] in self?.model?.canShrinkCues ?? false }) { [weak self] in
                self?.model?.smallerCues()
            },
            .separator(),
            item(.menuCollapsePanel, state: { [weak self] in self?.model?.settings.tabbedPanelCollapsed ?? false }) { [weak self] in
                self?.model?.change { $0.tabbedPanelCollapsed.toggle() }
            },
            // Spec 10 §4 as corrected 2026-12-08 (Area 28) — "Command Log, checked while the command log is open, which
            // opens or collapses it, disabled while the command bar is off and in edit mode (§9, Area 28)".
            item(.menuCommandLog, state: { [weak self] in self?.model?.settings.commandLogOpen ?? false },
                 enabled: { [weak self] in (self?.view?.keys.showsCommandBar ?? false) && self?.model?.mode == .show }) { [weak self] in
                self?.view?.toggleCommandLog()
            },
            item(.menuResetLayout) { [weak self] in self?.model?.resetLayout() },
            .separator(),
            item(.menuFullScreen) { [weak self] in self?.controller?.windowController.window.toggleFullScreen(nil) },
            .separator(),
        ] + editPages())
        add(.menuGo, to: [
            item(.menuBackToLive, key: "l", enabled: { [weak self] in self?.model?.store.live.isSomethingLive ?? false && self?.model?.mode == .show }) { [weak self] in
                self?.model?.backToLive()
            },
            item(.menuGoToCue, key: "j", enabled: { [weak self] in self?.model?.nextRow.goToEnabled ?? false }) { [weak self] in
                guard let view = self?.view else { return }
                // The go-to field is under the Program monitor in edit mode (Spec 11 §2).
                let field = view.model.mode == .edit ? view.programPanel.goTo : view.nextRow.goTo
                field.window?.makeFirstResponder(field)
            },
            item(.menuHoldAutoAdvance, enabled: { [weak self] in self?.model?.nextRow.showsHold ?? false }) { [weak self] in self?.model?.send(Actions.hold()) },
            // "The command bar, off by default (`commandBar`) ... ⌘K focuses it."
            item(.menuCommandBar, key: "k", enabled: { [weak self] in (self?.view?.keys.showsCommandBar ?? false) && self?.model?.mode == .show }) { [weak self] in
                self?.view?.focusCommandBar()
            },
        ])
        // Spec 10 §4 — "Mode: Show ⌘1; Edit ⌘2 (choice U-13)"; Spec 11 §2 — "While operator lock is on, Mode ▸ Edit
        // ... [is] disabled with the reason".
        add(.menuMode, to: [
            item(.menuShow, key: "1", state: { [weak self] in self?.model?.mode != .edit }) { [weak self] in self?.view?.leaveEdit() },
            item(.menuEditMode, key: "2", state: { [weak self] in self?.model?.mode == .edit },
                 enabled: { [weak self] in self?.model?.editing.cannotOpen == nil },
                 reason: { [weak self] in self?.why(self?.model?.editing.cannotOpen) }) { [weak self] in self?.view?.enterEdit() },
        ])
        add(.menuHelp, to: [
            // "The keys overlay (Help ▸ Keys, ⌘/, or ? in the top bar)".
            item(.menuKeys, key: "/", state: { [weak self] in self?.view?.isShowingKeys ?? false }) { [weak self] in self?.view?.toggleKeys() },
            // Spec 10 §9, "Fixed keys" — ⌃⌥⌘⎋, here too, so it is there when the system didn't give the app the key.
            item(.menuReleaseOutput, key: "\u{1B}", modifiers: [.control, .option, .command]) { [weak self] in self?.controller?.releaseThisScreen() },
        ])
        refresh()
    }

    /// Brings every entry's tick and its enabling up to date.
    func refresh() {
        for update in updates { update() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
    }

    /// The menus' titles, and the entries one menu shows, for a test.
    var titles: [String] { menu.items.compactMap { $0.submenu?.title } }

    func entries(of title: String) -> [NSMenuItem] {
        menu.items.first { $0.submenu?.title == title }?.submenu?.items.filter { !$0.isSeparatorItem && !$0.isHidden } ?? []
    }
}

/// What a file dialog is asked for (Spec 10 §6).
enum FileChoice: Equatable {
    /// Import…: any number of files and folders.
    case importMedia
    /// Replace with…: one file, to take the place of the item named.
    case replace(name: String)
}
