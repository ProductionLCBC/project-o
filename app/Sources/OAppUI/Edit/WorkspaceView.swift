// OAppUI — Spec 11 §2 and §4, the workspace: the page's editing space; on the Cues page, the cue grid under its header.

import AppKit
import OApp
import OCore

/// Spec 11 §2 — "Workspace: the page's editing space; on the Cues page, the
/// cue grid (§4)". Spec 11 §4, "The list" — "The workspace's header names
/// the list, its cue count and its version, and holds the zoom slider
/// (below), Open in Text Editor (§5) and Renumber…".
@MainActor
final class WorkspaceView: PanelView {
    private let model: ShowModel
    /// "its cue count and its version", then why the list is read-only, or that another shares its number.
    let meta = Kit.content(Kit.label("", .secondary))
    let zoom = KitSlider(value: CueGridZoom.standard, minValue: CueGridZoom.range.lowerBound, maxValue: CueGridZoom.range.upperBound, target: nil, action: nil)
    /// Spec 11 §4, "View" (Adam, 2026-12-06, G-64) — "A View menu in the workspace's header says whose view of the rows
    /// the grid shows: Shared View, the one every list uses, or This List's View".
    let viewPicker = PickerPopUp()
    let openText = FlatButton(Strings.text(.editCuesOpenText), style: .plain)
    let renumber = FlatButton(Strings.text(.editCuesRenumber), style: .plain)
    /// What stands in the workspace when there is no grid to show: no list chosen, a page not built yet, a list deleted.
    let message = Kit.label("", .body)
    /// "A page whose object is deleted under it says "Deleted", with Undo while that delete is the history's top group."
    let undo = FlatButton(Strings.text(.menuUndo), style: .plain)
    let grid: CueGridView
    /// Spec 11 §6 — the Stacks page's workspace (G-30).
    let stacks: StackWorkspaceView
    /// Spec 11 §7 — the Channels page's workspace (G-31).
    let channels: ChannelWorkspaceView
    /// Spec 11 §8 — the Presets page's workspace (G-32).
    let presets: PresetWorkspaceView
    /// Spec 11 §9 — the Objects page's workspace.
    let objects: ObjectWorkspaceView
    /// Spec 11 §5 — the Text page's workspace: the document and the fields column beside it (G-46).
    let text: TextWorkspaceView
    /// Spec 11 §5, "Which text" — "The header's channel picker lists the channels, those whose `usualContent` is text first."
    let channelPicker = PickerPopUp()
    /// Spec 11 §5, "The sheet view" (G-50) — "A Sheet toggle in the page's header".
    let sheetToggle = ChoiceBox(Strings.text(.textSheet))
    /// In the sheet view, "Cue removed" with "Add as New Cue and Copy" stand in the header.
    let addRemoved = FlatButton(Strings.text(.textAddAsNewCue), style: .plain)
    let copyRemoved = FlatButton(Strings.text(.textCopy), style: .plain)
    /// Spec 11 §2, "Rejections and warnings" — on a page with no inspector, the notice line stands in this header.
    let notice = Kit.content(Kit.label("", .secondary, weight: .medium))
    var machineRoot: URL? {
        didSet {
            grid.machineRoot = machineRoot
            presets.machineRoot = machineRoot
            objects.machineRoot = machineRoot
            text.machineRoot = machineRoot
        }
    }
    /// The window, which opens the popovers the page's controls ask for.
    weak var host: ShowWindowView? {
        didSet {
            grid.host = host
            channels.host = host
            objects.host = host
            presets.host = host
        }
    }

    init(model: ShowModel) {
        self.model = model
        grid = CueGridView(model: model)
        stacks = StackWorkspaceView(model: model)
        channels = ChannelWorkspaceView(model: model)
        presets = PresetWorkspaceView(model: model)
        objects = ObjectWorkspaceView(model: model)
        text = TextWorkspaceView(model: model)
        super.init(title: "")
        Kit.content(title)
        meta.textColor = Palette.dimText
        zoom.controlSize = .small
        zoom.target = self
        zoom.action = #selector(zoomed)
        zoom.isContinuous = true
        zoom.setAccessibilityLabel(Strings.text(.editCuesZoom))
        zoom.toolTip = Strings.text(.editCuesZoom)
        viewPicker.controlSize = .small
        viewPicker.font = AppFonts.font(.secondary)
        viewPicker.addItems(withTitles: [Strings.text(.editCuesViewShared), Strings.text(.editCuesViewList)])
        viewPicker.target = self
        viewPicker.action = #selector(pickedView)
        viewPicker.setAccessibilityLabel(Strings.text(.editCuesView))
        viewPicker.toolTip = Strings.text(.editCuesViewHelp)
        // Spec 11 §4 — the header's "Open in Text Editor (§5)": the Text page on this list, at the selected cue's chunk.
        openText.onPress = { [weak model] in model?.editing.openTextOnSelection() }
        openText.textSize = .secondary
        renumber.textSize = .secondary
        renumber.onPress = { [weak self] in self?.askRenumber() }
        message.textColor = Palette.faintText
        message.alignment = .center
        message.maximumNumberOfLines = 2
        message.lineBreakMode = .byWordWrapping
        message.cell?.wraps = true
        undo.onPress = { [weak model] in model?.undo() }
        notice.isHidden = true
        channelPicker.controlSize = .small
        channelPicker.font = AppFonts.font(.secondary)
        channelPicker.target = self
        channelPicker.action = #selector(pickedChannel)
        channelPicker.setAccessibilityLabel(Strings.text(.textChannelPicker))
        sheetToggle.font = AppFonts.font(.secondary)
        sheetToggle.onToggle = { [weak model] on in model?.editing.text.setSheet(on) }
        // ⇧Tab out of the text editor reaches the header's channel picker, where the keyboard can take it.
        text.onTabBack = { [weak self] in
            guard let self else { return false }
            return self.window?.makeFirstResponder(self.channelPicker) ?? false
        }
        addRemoved.textSize = .secondary
        copyRemoved.textSize = .secondary
        addRemoved.onPress = { [weak model] in model?.editing.text.addRemovedAsNewCue() }
        copyRemoved.onPress = { [weak self] in
            guard let self, let text = self.model.editing.text.copyRemoved() else { return }
            self.text.sheet.pasteboard.clearContents()
            self.text.sheet.pasteboard.setString(text, forType: .string)
        }
        for view in [meta, zoom, viewPicker, openText, renumber, grid, stacks, channels, presets, objects, text, channelPicker, sheetToggle,
                     addRemoved, copyRemoved, notice, message, undo] as [NSView] {
            addSubview(view)
        }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func zoomed() {
        model.editing.zoom(to: zoom.doubleValue)
    }

    /// Spec 11 §4 — the zoom changed, from the slider, a pinch or a key: the grid and the slider alone are redrawn
    /// (Area 20: "zoom and dividers redraw only what they move").
    func zoomChanged() {
        zoom.doubleValue = model.settings.gridZoom
        zoom.setAccessibilityValueDescription(Strings.text(.editCuesZoomValue, Int(model.settings.gridZoom)))
        if !grid.isHidden { grid.refresh() }
    }

    /// "Choosing This List's View gives the list a view of its own ... Choosing Shared View again forgets the list's own view."
    @objc private func pickedView() {
        model.editing.useListView(viewPicker.indexOfSelectedItem == 1)
    }

    @objc private func pickedChannel() {
        guard let item = channelPicker.selectedItem else { return }
        model.editing.text.choose(channel: item.tag)
    }

    /// "Renumber… (`edit list N renumber M`, or Swap for a taken number)": a small panel with the number.
    private func askRenumber() {
        guard let list = model.editing.list else { return }
        let panel = PromptView(heading: Strings.text(.editCuesRenumber), width: 240)
        let field = panel.text(Strings.text(.editCuesRenumber), String(list.number), placeholder: String(list.number))
        panel.onSave = { [weak model] in
            guard let model, let number = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), number > 0 else { return nil }
            // A list that shares its number is read-only here, and the offer is to renumber the other, which comes first.
            if model.editing.cannotEdit == .renumberToEdit { model.editing.renumberOther(to: number) } else { model.editing.renumber(to: number) }
            return nil
        }
        panel.finish()
        host?.present(panel, at: renumber)
    }

    func refresh() {
        let editing = model.editing
        if editing.page == .stacks {
            refreshStacks()
            return
        }
        if editing.page == .channels {
            refreshChannels()
            return
        }
        if editing.page == .presets {
            refreshPresets()
            return
        }
        if editing.page == .objects {
            refreshObjects()
            return
        }
        if editing.page == .text {
            refreshText()
            return
        }
        text.isHidden = true
        for view in [channelPicker, sheetToggle, addRemoved, copyRemoved] as [NSView] { view.isHidden = true }
        objects.isHidden = true
        stacks.isHidden = true
        channels.isHidden = true
        presets.isHidden = true
        notice.isHidden = true
        let onCues = editing.page == .cues
        let deleted = onCues && editing.isListDeleted
        let hasList = onCues && editing.listUuid != nil && !deleted
        undo.isHidden = !(deleted && editing.canUndoDelete)
        title.stringValue = hasList ? editing.grid.title : EditModeWording.page(editing.page)
        title.isHidden = false
        var words: [String] = []
        if hasList, let version = editing.grid.version { words.append(EditModeWording.meta(cues: editing.grid.cueCount, version: version)) }
        // "A page that is read-only says why in its workspace's header (§1)."
        let cannot = hasList ? editing.cannotEdit : nil
        if let cannot { words.append(EditModeWording.readOnly(cannot)) }
        if hasList, cannot == nil, let number = editing.grid.listNumber, sharesNumber(number) { words.append(EditModeWording.sharedNumber(number)) }
        meta.stringValue = words.joined(separator: " · ")
        meta.textColor = cannot == nil ? Palette.dimText : Palette.browsing
        for view in [zoom, viewPicker, openText, renumber] as [NSView] { view.isHidden = !hasList }
        viewPicker.selectItem(at: editing.hasListView ? 1 : 0)
        zoom.doubleValue = model.settings.gridZoom
        zoom.setAccessibilityValueDescription(Strings.text(.editCuesZoomValue, Int(model.settings.gridZoom)))
        // "the other's opens read-only, offering to renumber the first".
        let offersOther = cannot == .renumberToEdit
        renumber.title = Strings.text(offersOther ? .editCuesRenumberOther : .editCuesRenumber)
        renumber.isEnabled = cannot == nil || offersOther
        renumber.reason = cannot.map(EditModeWording.readOnly)
        grid.isHidden = !hasList
        if hasList {
            grid.refresh()
            // "An empty list shows, with its + header, "No cues yet. Add one with +, or paste the song's text in the text editor"".
            message.stringValue = editing.grid.cueCount == 0 ? Strings.text(.editCuesEmpty) : ""
        } else if deleted {
            message.stringValue = Strings.text(.editDeleted)
        } else {
            message.stringValue = onCues ? Strings.text(.editCuesNoList) : Strings.text(.editPageLater)
        }
        message.isHidden = message.stringValue.isEmpty
        needsLayout = true
    }

    /// Spec 11 §6 and G-30 — the header names the stack, with a picker of every stack and the stack's menu; the slots
    /// and the stack's fields fill the body.
    private func refreshStacks() {
        let page = model.editing.stackPage
        for view in [meta, zoom, viewPicker, openText, renumber, grid, undo, channels, presets, objects, text, channelPicker, sheetToggle, addRemoved, copyRemoved] as [NSView] { view.isHidden = true }
        title.stringValue = page.stack.map { EditModel.name(of: $0) } ?? EditModeWording.page(.stacks)
        title.isHidden = false
        NoticeLine.show(model.editing.notice, in: notice, from: self)
        stacks.isHidden = page.stack == nil
        stacks.refresh()
        message.stringValue = page.stacks.isEmpty ? Strings.text(.editStackNone) : ""
        message.isHidden = message.stringValue.isEmpty
        needsLayout = true
    }

    /// Spec 11 §7 and G-31 — the header names the page and holds its menu; the list and the form fill the body.
    private func refreshChannels() {
        let page = model.editing.channelPage
        for view in [meta, zoom, viewPicker, openText, renumber, grid, undo, stacks, presets, objects, text, channelPicker, sheetToggle, addRemoved, copyRemoved] as [NSView] { view.isHidden = true }
        title.stringValue = page.channel.map { EditModel.name(of: $0) } ?? EditModeWording.page(.channels)
        title.isHidden = false
        NoticeLine.show(model.editing.notice, in: notice, from: self)
        channels.isHidden = page.channel == nil
        channels.refresh()
        message.stringValue = page.rows.isEmpty ? Strings.text(.editChannelNone) : ""
        message.isHidden = message.stringValue.isEmpty
        needsLayout = true
    }

    /// Spec 11 §8 and G-32 — "a header naming the preset, with a picker of every preset and the preset's menu".
    private func refreshPresets() {
        let page = model.editing.presetPage
        for view in [meta, zoom, viewPicker, openText, renumber, grid, undo, stacks, channels, objects, notice, text, channelPicker, sheetToggle, addRemoved, copyRemoved] as [NSView] { view.isHidden = true }
        title.stringValue = page.preset.map { EditModel.name(of: $0) } ?? EditModeWording.page(.presets)
        title.isHidden = false
        presets.isHidden = page.preset == nil
        presets.refresh()
        message.stringValue = page.presets.isEmpty ? Strings.text(.editPresetNone) : ""
        message.isHidden = message.stringValue.isEmpty
        needsLayout = true
    }

    /// Spec 11 §9 — the header names the selected object, with the notice line; its editor and what it shares fill the body.
    private func refreshObjects() {
        let editing = model.editing
        for view in [meta, zoom, viewPicker, openText, renumber, grid, undo, stacks, channels, presets, text, channelPicker, sheetToggle, addRemoved, copyRemoved] as [NSView] { view.isHidden = true }
        title.stringValue = editing.selectedObject.map { editing.objectName($0) } ?? EditModeWording.page(.objects)
        title.isHidden = false
        NoticeLine.show(editing.notice, in: notice, from: self)
        objects.isHidden = false
        objects.refresh()
        message.isHidden = true
        needsLayout = true
    }

    /// Spec 11 §5 — the header names the list, its cue count and version, and
    /// why it is read-only; the channel picker stands at its right; the
    /// document and the fields column fill the body.
    private func refreshText() {
        let editing = model.editing
        for view in [zoom, viewPicker, openText, renumber, grid, undo, stacks, channels, presets, objects] as [NSView] { view.isHidden = true }
        let deleted = editing.isListDeleted
        let hasList = editing.listUuid != nil && !deleted && editing.list != nil
        title.stringValue = hasList ? editing.grid.title : EditModeWording.page(.text)
        title.isHidden = false
        var words: [String] = []
        // The cues as the document shows them, the editor's own split or merge included before the list comes back.
        if hasList, let version = editing.grid.version {
            words.append(EditModeWording.meta(cues: editing.text.list?.cues.count ?? editing.grid.cueCount, version: version))
        }
        let cannot = hasList ? editing.cannotEdit : nil
        if let cannot { words.append(EditModeWording.readOnly(cannot)) }
        meta.stringValue = words.joined(separator: " · ")
        meta.textColor = cannot == nil ? Palette.dimText : Palette.browsing
        meta.isHidden = false
        // The page's own notice ("Select within one cue."), else the edit's; in the sheet view, else what the caret's
        // cue would say beside its chunk (G-50).
        let tag = editing.text.isSheet ? sheetTag() : nil
        if let said = editing.text.notice ?? tag {
            notice.stringValue = said
            notice.textColor = editing.text.removed != nil && editing.text.notice == nil ? Palette.live : Palette.browsing
            notice.toolTip = said
            notice.isHidden = false
        } else {
            NoticeLine.show(editing.notice, in: notice, from: self)
        }
        let showsRemoved = editing.text.isSheet && editing.text.removed != nil
        addRemoved.isHidden = !showsRemoved
        copyRemoved.isHidden = !showsRemoved
        sheetToggle.isHidden = !hasList
        sheetToggle.state = editing.text.isSheet ? .on : .off
        if !notice.isHidden { meta.isHidden = true }
        channelPicker.removeAllItems()
        for channel in editing.text.channels {
            channelPicker.addItem(withTitle: TextWording.channel(channel))
            channelPicker.lastItem?.tag = channel.number
        }
        channelPicker.selectItem(withTag: editing.text.channel)
        channelPicker.isHidden = !hasList
        text.isHidden = !hasList
        if hasList { text.refresh() }
        message.stringValue = hasList ? "" : (deleted ? Strings.text(.editDeleted) : Strings.text(.textNoList))
        message.isHidden = message.stringValue.isEmpty
        undo.isHidden = !(deleted && editing.canUndoDelete)
        needsLayout = true
    }

    /// G-50 — "What the chunks say beside their text ("On the confidence screen", "Changed elsewhere", "Cue removed"
    /// with Add as New Cue and Copy) the page's header says for the cue with the caret."
    private func sheetTag() -> String? {
        let editor = model.editing.text
        if editor.removed != nil { return Strings.text(.textCueRemoved) }
        guard let caret = editor.caret, let chunk = editor.document.chunk(caret) else { return nil }
        let tags = TextWording.tags(chunk, editor: editor)
        return tags.isEmpty ? nil : tags.joined(separator: " · ")
    }

    /// Whether another master has this list's number: "that list's page says "Another list shares number 57"".
    private func sharesNumber(_ number: Int) -> Bool {
        (model.store.catalog?.lists.filter { $0.number == number && !$0.local }.count ?? 0) > 1
    }

    override func layout() {
        super.layout()
        let h = Self.headerHeight
        var right = bounds.width - 12
        if !channelPicker.isHidden {
            let width = min(220, channelPicker.fittingSize.width + 8)
            channelPicker.frame = NSRect(x: right - width, y: (h - 22) / 2, width: width, height: 22)
            right -= width + 12
        }
        if !sheetToggle.isHidden {
            let width = sheetToggle.fittingSize.width + 4
            sheetToggle.frame = NSRect(x: right - width, y: (h - 20) / 2, width: width, height: 20)
            right -= width + 12
        }
        for button in [copyRemoved, addRemoved] where !button.isHidden {
            let size = button.fitting
            button.frame = NSRect(x: right - size.width, y: (h - 24) / 2, width: size.width, height: 24)
            right -= size.width + 8
        }
        for button in [renumber, openText] where !button.isHidden {
            let size = button.fitting
            button.frame = NSRect(x: right - size.width, y: (h - 24) / 2, width: size.width, height: 24)
            right -= size.width + 8
        }
        if !zoom.isHidden {
            zoom.frame = NSRect(x: right - 96, y: (h - 18) / 2, width: 96, height: 18)
            right -= 96 + 12
        }
        if !viewPicker.isHidden {
            let width = min(200, viewPicker.fittingSize.width + 8)
            viewPicker.frame = NSRect(x: right - width, y: (h - 22) / 2, width: width, height: 22)
            right -= width + 12
        }
        let titleWidth = min(Kit.width(of: title), max(0, right - 12 - 40))
        title.frame = NSRect(x: 12, y: (h - 16) / 2, width: titleWidth, height: 16)
        meta.frame = NSRect(x: title.frame.maxX + 10, y: (h - 16) / 2, width: max(0, right - title.frame.maxX - 16), height: 16)
        // The notice line beside the title, on a page with no inspector.
        notice.frame = NSRect(x: title.frame.maxX + 14, y: (h - 15) / 2, width: max(0, right - title.frame.maxX - 20), height: 15)
        // The page that shows: a hidden one is placed when it shows, since each refresh that shows a page lays the
        // workspace out again, and a divider's drag lays out none it hides (Area 20: "dividers redraw only what they move").
        for page in [grid, stacks, channels, presets, objects, text] as [NSView] where !page.isHidden && page.frame != body {
            page.frame = body
        }
        let width = min(360, bounds.width - 40)
        // Under the grid's band and headers, where an empty list has nothing.
        let top = grid.isHidden ? body.midY - 18 : body.minY + CGFloat(CueGridGeometry.band + grid.geometry.header) + 28
        message.frame = NSRect(x: (bounds.width - width) / 2, y: top, width: width, height: 36)
        let undoWidth = undo.fitting.width
        undo.frame = NSRect(x: (bounds.width - undoWidth) / 2, y: top + 30, width: undoWidth, height: 24)
    }
}
