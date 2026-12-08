// OAppUI — Spec 10 §6, §7 and §10: what a cell says about a drop, the list of channels a drop on a cue opens, and the pool header's imports.

import AppKit
import OApp
import OCore

/// A list that has the keys while it is in a popover or a sheet: "a list
/// that has the focus in a sheet or popover, takes every key but ⇧⎋" (Spec
/// 10 §9, "When bindings fire", 3).
@MainActor
protocol KeyList: NSView {}

/// What a cue's cell or a strip's cell says about a drop: the words, and
/// Cancel while a file is on its way in (Spec 10 §6: "the cell shows the
/// import's progress ..., with Cancel").
@MainActor
final class DropNoteView: Surface {
    let label = Kit.label("", .small, weight: .medium)
    let cancel = FlatButton(Strings.text(.cancel), style: .plain)
    /// The row of the pool's jobs that Cancel lets go of.
    private(set) var row: Int?
    var onCancel: ((Int) -> Void)?

    init() {
        super.init(frame: .zero)
        radius = 5
        fill = Palette.overlay
        label.textColor = Palette.text
        label.lineBreakMode = .byTruncatingTail
        cancel.textSize = .small
        cancel.onPress = { [weak self] in
            guard let self, let row = self.row else { return }
            self.onCancel?(row)
        }
        addSubview(label)
        addSubview(cancel)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// What it shows now, so showing the same again touches nothing (Spec 10 §18 as corrected 2026-12-05, Area 20).
    private var shown: (text: String?, row: Int?, name: String, live: Bool)?

    /// Shows words, or nothing. `row` offers Cancel for that import; `live` draws it in the live red (Spec 10 §7).
    func show(_ text: String?, row: Int? = nil, name: String = "", live: Bool = false) {
        if let shown, shown.text == text, shown.row == row, shown.name == name, shown.live == live { return }
        shown = (text, row, name, live)
        let changed = text != label.stringValue || isHidden != (text == nil)
        self.row = row
        label.stringValue = text ?? ""
        label.toolTip = text
        isHidden = text == nil
        cancel.isHidden = row == nil
        cancel.setAccessibilityLabel(Strings.text(.dropCancel, name))
        fill = live ? Palette.live : Palette.overlay
        label.textColor = live ? Palette.onSolid : Palette.text
        needsLayout = true
        // VoiceOver hears a cell's word when it appears or changes, not at every step of a progress.
        if changed, let text, row == nil {
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    var text: String { isHidden ? "" : label.stringValue }

    override func layout() {
        super.layout()
        let cancelWidth = cancel.isHidden ? 0 : cancel.fitting.width
        cancel.frame = NSRect(x: bounds.width - cancelWidth - 3, y: max(0, (bounds.height - 18) / 2), width: cancelWidth, height: 18)
        label.frame = NSRect(x: 6, y: max(0, (bounds.height - 14) / 2), width: max(0, bounds.width - 12 - cancelWidth - (cancelWidth > 0 ? 4 : 0)), height: 14)
    }
}

/// Spec 10 §10 — "A pool tile dropped on a cue (S7) opens a popover of
/// channels with the item's drop channel picked (§6). Return or a click
/// sends ...". The channels as a list: a click on one chooses it, the arrows
/// move the pick, Return chooses the picked one, Escape closes.
@MainActor
final class ChannelPickerView: Surface, KeyList {
    let heading = Kit.content(Kit.label("", .secondary, weight: .semibold))
    private(set) var rows: [FlatButton] = []
    private let channels: [Int]
    /// The channel Return would choose; nil until one is picked, when the drop channel is "Ask".
    private(set) var picked: Int?
    var onChoose: ((Int) -> Void)?
    var onClose: (() -> Void)?
    private let width: CGFloat = 280

    init(heading text: String, channels: [Channel], picked: Int?) {
        let sorted = channels.sorted { $0.number < $1.number }
        self.channels = sorted.map(\.number)
        self.picked = sorted.contains { $0.number == picked } ? picked : nil
        super.init(frame: .zero)
        fill = Palette.panel
        heading.stringValue = text
        heading.maximumNumberOfLines = 3
        heading.lineBreakMode = .byWordWrapping
        heading.cell?.wraps = true
        addSubview(heading)
        for channel in sorted {
            let number = channel.number
            let row = FlatButton(Strings.text(.channelsRow, number, channel.label), style: .bare) { [weak self] in self?.choose(number) }
            row.isOnRaised = true
            row.textSize = .secondary
            rows.append(row)
            addSubview(row)
        }
        mark()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func mark() {
        for (row, channel) in zip(rows, channels) {
            row.isOn = channel == picked
            row.setAccessibilityValue(channel == picked ? "1" : "0")
        }
    }

    /// Sizes the panel to what it holds.
    func finish() {
        let inner = width - 28
        let headingHeight = ceil(heading.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 120)).height ?? 17)
        var y: CGFloat = 14
        heading.frame = NSRect(x: 14, y: y, width: inner, height: headingHeight)
        y += headingHeight + 8
        for row in rows {
            row.frame = NSRect(x: 10, y: y, width: width - 20, height: 26)
            y += 28
        }
        frame.size = NSSize(width: width, height: y + 10)
    }

    /// A click on a channel, or Return on the picked one.
    func choose(_ channel: Int) {
        guard channels.contains(channel) else { return }
        onChoose?(channel)
        onClose?()
    }

    /// The arrows move the pick, and stop at the ends.
    func move(_ delta: Int) {
        guard !channels.isEmpty else { return }
        let now = picked.flatMap { channels.firstIndex(of: $0) }
        let next = now.map { min(channels.count - 1, max(0, $0 + delta)) } ?? (delta > 0 ? 0 : channels.count - 1)
        picked = channels[next]
        mark()
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 36, 76:
            // "Return ... sends": the picked channel; with none picked, Return waits for a pick.
            if let picked { choose(picked) }
        case 53: onClose?()
        default: break
        }
    }

    /// The channels' titles, for a test.
    var titles: [String] { rows.map(\.title) }
}

/// One row of the pool header's imports: "each file's progress and outcome",
/// with Cancel while something waits on it and Dismiss once it is over
/// (Spec 10 §6, "Importing").
@MainActor
final class ImportRowView: Surface {
    static let height: CGFloat = 22
    let label = Kit.content(Kit.label("", .secondary))
    let button = FlatButton(style: .bare)
    let row: ImportRow

    init(_ row: ImportRow, model: ShowModel) {
        self.row = row
        super.init(frame: .zero)
        label.stringValue = ImportWording.row(row)
        label.toolTip = label.stringValue
        // A refusal is the line to read; what ended well is quiet.
        label.textColor = row.staysUntilDismissed ? Palette.browsing : Palette.dimText
        button.textSize = .small
        let id = row.id
        if row.canCancel {
            button.title = Strings.text(.cancel)
            button.setAccessibilityLabel(Strings.text(.dropCancel, row.name))
            button.onPress = { [weak model] in model?.imports.cancel(row: id) }
        } else if row.isOver {
            button.title = Strings.text(.importDismiss)
            button.setAccessibilityLabel(Strings.text(.importDismissLabel, row.name))
            button.onPress = { [weak model] in model?.imports.dismiss(row: id) }
        } else {
            button.isHidden = true
        }
        addSubview(label)
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width = button.isHidden ? 0 : button.fitting.width
        button.frame = NSRect(x: bounds.width - width, y: 1, width: width, height: 20)
        label.frame = NSRect(x: 0, y: 3, width: max(0, bounds.width - width - (width > 0 ? 8 : 0)), height: 16)
    }
}

/// A number field with its unit after it, 96 points wide as the media inspector's fields are (Spec 10 §6 as corrected
/// 2026-12-07, G-99: "gain in dB and the offset in ms after their fields"). Return in it saves the panel.
@MainActor
final class UnitFieldRow: Surface {
    let field = ShowField(kind: .edit)
    let unit: NSTextField
    var onReturn: (() -> Void)?
    private var returned: ClosureTarget?

    init(unit text: String) {
        unit = Kit.label(text, .secondary, color: Palette.dimText)
        super.init(frame: .zero)
        Kit.dressField(field, digits: .tabular)
        field.alignment = .right
        let returned = ClosureTarget { [weak self] in self?.onReturn?() }
        field.target = returned
        field.action = #selector(ClosureTarget.fire)
        self.returned = returned
        unit.setAccessibilityElement(false)
        addSubview(field)
        addSubview(unit)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 0, y: 0, width: MediaInspectorView.fieldWidth, height: bounds.height)
        unit.frame = NSRect(x: MediaInspectorView.fieldWidth + Kit.controlGap, y: (bounds.height - 16) / 2, width: max(0, bounds.width - MediaInspectorView.fieldWidth - Kit.controlGap), height: 16)
    }
}

extension PromptView {
    /// A checkbox row.
    @discardableResult
    func checkbox(_ label: String, _ isOn: Bool) -> NSButton {
        let box = KitToggle(Strings.text(.defaultsOn))
        box.state = isOn ? .on : .off
        addRow(label, box)
        return box
    }

    /// A row that chooses one of a few things.
    @discardableResult
    func popup(_ label: String, _ titles: [String], selected: Int) -> NSPopUpButton {
        let popup = PickerPopUp()
        popup.addItems(withTitles: titles)
        popup.selectItem(at: min(max(0, selected), max(0, titles.count - 1)))
        addRow(label, popup)
        return popup
    }
}

/// The fields of the Defaults… panel, for a test to set.
@MainActor
struct DefaultsPanel {
    let panel: PromptView
    /// Spec 10 §6 as corrected 2026-12-07 (Area 26) — "the media inspector (Spec 11 §4) for the item's own in-point,
    /// out-point and loop".
    let inspector: MediaInspectorView
    var trimIn: ShowField { inspector.inField }
    var trimOut: ShowField { inspector.outField }
    /// Spec 11 §4 as corrected 2026-12-08 (Area 27) — "In Defaults…, Loop, Hold and Clear".
    var endAction: NSPopUpButton { inspector.endAction }
    let gain: ShowField
    let grade: NSPopUpButton
    let syncOffset: ShowField
    let channel: NSPopUpButton
}

extension Prompts {
    private nonisolated static func plain(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// A number as it was typed, with the Mac's decimal mark or a point; nil for anything else.
    private nonisolated static func number(_ text: String) -> Double? {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.number(from: text)?.doubleValue ?? Double(text)
    }

    /// A number field with its unit after it, for a row of Defaults… (G-99: "the units after the fields").
    private static func unitField(_ panel: PromptView, _ label: String, _ value: String, unit: String) -> ShowField {
        let row = UnitFieldRow(unit: unit)
        row.field.stringValue = value
        row.field.setAccessibilityLabel(label)
        row.onReturn = { [weak panel] in panel?.commit() }
        row.field.onEscape = { [weak panel] in panel?.onClose?() }
        panel.addRow(label, row)
        return row.field
    }

    /// Spec 10 §6 as corrected 2026-12-07 (Area 26) — "Defaults… (... a popover, 504 points wide, holding the media
    /// inspector (Spec 11 §4) for the item's own in-point, out-point and loop, then its gain, grade, sync offset and
    /// default channel, each on a row with its words at the left, gain in dB and the offset in ms after their fields;
    /// Save sends what changed as one group of `edit media sha256:… defaults.FIELD` edits, Spec 8 §5, `trimOutMs` before
    /// `trimInMs` whenever the new in-point is at or past the old out-point ...; Cancel and Escape send nothing)". An
    /// empty field is no default.
    static func mediaDefaults(_ item: MediaItem, model: ShowModel, machineRoot: URL?) -> DefaultsPanel {
        let defaults = item.entry.defaults
        let panel = PromptView(heading: Strings.text(.defaultsHeading, MediaPool.name(of: item.entry)), width: MediaInspectorView.width + 2 * Kit.inset)
        panel.holdsSpacingRule(labelWidth: MediaInspectorView.labelWidth - 6)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let session = InOutSession(inspector: InOutInspector(defaults: item.entry, transitions: model.store.catalog?.transitions ?? []), model: model,
                                   pixels: Int(MediaInspectorView.width * scale))
        let inspector = MediaInspectorView(session: session, model: model, machineRoot: machineRoot)
        panel.addRow("", inspector, height: MediaInspectorView.height)
        inspector.onSave = { [weak panel] in panel?.commit() }
        inspector.onCancel = { [weak panel] in panel?.onClose?() }
        if session.inspector.isTimed { panel.focus = inspector.scrubber }
        session.start()
        let gain = unitField(panel, Strings.text(.defaultsGain), defaults.gain.map(plain) ?? "", unit: Strings.text(.defaultsUnitDb))
        let grades = (model.store.catalog?.grades ?? []).sorted { $0.number < $1.number }
        let grade = panel.popup(Strings.text(.defaultsGrade), [Strings.text(.promptNone)] + grades.map { Strings.text(.channelsRow, $0.number, $0.label) },
                                selected: (grades.firstIndex { $0.number == defaults.grade }).map { $0 + 1 } ?? 0)
        let sync = unitField(panel, Strings.text(.defaultsSyncOffset), defaults.syncOffsetMs.map(String.init) ?? "", unit: Strings.text(.defaultsUnitMs))
        let channels = (model.store.catalog?.channels ?? []).sorted { $0.number < $1.number }
        let channel = panel.popup(Strings.text(.defaultsChannel), [Strings.text(.defaultsMachine)] + channels.map { Strings.text(.channelsRow, $0.number, $0.label) },
                                  selected: (channels.firstIndex { $0.number == defaults.defaultChannel }).map { $0 + 1 } ?? 0)
        let id = item.id
        panel.onSave = { [weak model, weak inspector, weak gain, weak grade, weak sync, weak channel] in
            guard let model, let inspector else { return nil }
            // What is typed in In or Out and not yet applied is applied first, refused in place as Return would be.
            for (field, point) in [(inspector.inField, InOutInspector.Point.in), (inspector.outField, .out)]
            where field.stringValue != (point == .in ? session.inspector.inMs : session.inspector.outMs).map({ TrimClock.text(ms: $0) }) ?? "" {
                if let refused = session.change({ $0.type(point, field.stringValue) }) {
                    return .invalid(MediaInspectorView.words(refused))
                }
            }
            // The clear's length and Starts, typed and not yet applied (Area 27).
            if let refused = inspector.applyTypedClear() { return .invalid(MediaInspectorView.words(refused)) }
            // The Thumbnail field's time, typed and not yet applied (G-108).
            if inspector.thumbnailField.stringValue != (session.inspector.thumbnailMs.map { TrimClock.text(ms: $0) } ?? ""),
               let refused = session.change({ $0.type(thumbnail: inspector.thumbnailField.stringValue) }) {
                return .invalid(MediaInspectorView.words(refused))
            }
            if let refused = session.inspector.saveRefusal { return .invalid(MediaInspectorView.words(refused)) }
            var new = session.inspector.defaults(from: defaults)
            let bad = PromptView.PromptProblem.invalid(Strings.text(.defaultsBad))
            let typed: (ShowField?) -> String = { field in (field?.stringValue ?? "").trimmingCharacters(in: .whitespaces) }
            let gainText = typed(gain)
            if gainText.isEmpty {
                new.gain = nil
            } else {
                guard let value = number(gainText) else { return bad }
                new.gain = value
            }
            let syncText = typed(sync)
            if syncText.isEmpty {
                new.syncOffsetMs = nil
            } else {
                guard let value = number(syncText), value == value.rounded() else { return bad }
                new.syncOffsetMs = Int(value)
            }
            let gradeIndex = grade?.indexOfSelectedItem ?? 0
            new.grade = gradeIndex > 0 && gradeIndex <= grades.count ? grades[gradeIndex - 1].number : nil
            let channelIndex = channel?.indexOfSelectedItem ?? 0
            new.defaultChannel = channelIndex > 0 && channelIndex <= channels.count ? channels[channelIndex - 1].number : nil
            return model.setDefaults(new, of: id).map(PromptView.PromptProblem.cannot)
        }
        // One label column for the inspector's rows and the panel's, wide enough for the longest words.
        let column = MediaInspectorView.column(for: [Strings.text(.defaultsGain), Strings.text(.defaultsGrade), Strings.text(.defaultsSyncOffset),
                                                     Strings.text(.defaultsChannel)])
        inspector.labelColumn = column
        panel.holdsSpacingRule(labelWidth: column - 6)
        panel.finish()
        return DefaultsPanel(panel: panel, inspector: inspector, gain: gain, grade: grade, syncOffset: sync, channel: channel)
    }
}
