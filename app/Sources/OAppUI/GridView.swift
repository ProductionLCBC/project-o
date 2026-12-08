// OAppUI — Spec 10 §6, the cue grid.

import AppKit
import OApp
import OCore

/// Pictures the engine wrote under the machine root (cue thumbnails, pool
/// tiles), read off the main thread and kept by path, so the main thread
/// never waits on a file (Spec 10 §1).
@MainActor
final class PictureStore {
    static let shared = PictureStore()
    private var pictures: [String: NSImage] = [:]
    private var loading: Set<String> = []
    private var waiting: [String: [(NSImage) -> Void]] = [:]
    /// Edit mode's pictures (Spec 11 §3), newest last: each answer is a new file and the engine keeps only each
    /// canvas's newest two, so only the newest are kept here, enough for a connection's eight canvases. A grade's video
    /// playing (G-43) brings one every few frames.
    private var renders: [String] = []
    static let rendersKept = 16

    /// The picture at `url` when it has been read; otherwise nil, and `ready` is called once it has.
    func picture(at url: URL, ready: @escaping (NSImage) -> Void) -> NSImage? {
        let key = url.path
        if let picture = pictures[key] { return picture }
        waiting[key, default: []].append(ready)
        guard !loading.contains(key) else { return nil }
        loading.insert(key)
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.loading.remove(key)
                    guard let data, let picture = NSImage(data: data) else {
                        self.waiting[key] = nil
                        return
                    }
                    self.pictures[key] = picture
                    if key.contains("/thumbnails/render/") { self.keepRender(key) } else { self.keepNewestVersion(key) }
                    for call in self.waiting.removeValue(forKey: key) ?? [] { call(picture) }
                }
            }
        }
        return nil
    }

    /// Forgets a file that was written again.
    func forget(_ url: URL) {
        pictures[url.path] = nil
    }

    /// An edit-mode picture read: the oldest go past the newest sixteen.
    private func keepRender(_ key: String) {
        renders.removeAll { $0 == key }
        renders.append(key)
        while renders.count > Self.rendersKept {
            pictures[renders.removeFirst()] = nil
        }
    }

    /// How many edit-mode pictures are kept, for the tests.
    var rendersHeld: Int { renders.filter { pictures[$0] != nil }.count }

    /// Spec 4 §10 — a cue thumbnail is `thumbnails/<stack>/<cue uuid>-<library version>.png`, "a stale version
    /// removed when the new one is written": a version read before is forgotten when its cue's next one is read, or
    /// typing in the text editor, which makes a cue's and every later cue's next version a few times a second (Spec
    /// 11 §5), would keep every one of them.
    private func keepNewestVersion(_ key: String) {
        let url = URL(fileURLWithPath: key)
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().lastPathComponent == "thumbnails", folder.lastPathComponent != "pool",
              let dash = url.lastPathComponent.range(of: "-", options: .backwards) else { return }
        let prefix = folder.appendingPathComponent(String(url.lastPathComponent[..<dash.lowerBound]) + "-").path
        for other in pictures.keys where other != key && other.hasPrefix(prefix) && !other.dropFirst(prefix.count).contains("/") {
            pictures[other] = nil
        }
    }

    /// How many cue thumbnails are kept, for the tests.
    var thumbnailsHeld: Int {
        pictures.keys.filter { URL(fileURLWithPath: $0).deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "thumbnails" }.count
    }
}

/// Spec 10 §6, "The chips" — "each state with its own shape: filled blue for
/// a new value, outlined gray for held, amber with a diagonal stripe for a
/// redundant write, and struck through for a clear. A dot on a chip marks
/// attribute writes, listed on hover." The cue cell draws them (Area 20).
@MainActor
enum ChipDrawing {
    static let size = NSSize(width: 20, height: 16)
    private static let font = AppFonts.font(.small, .semibold, digits: .tabular)

    /// What a chip looks like: drawn once into a picture for each (Area 20, Adam's order of 2026-12-05: "chips' drawing
    /// cached"), since laying out its number as text was most of what a cell's drawing cost.
    private struct Kind: Hashable {
        var channel: Int
        var state: ChipState
        var dotted: Bool
        var contrast: Bool
        var scale: CGFloat
    }

    private static var pictures: [Kind: NSImage] = [:]

    /// Draws one chip in `bounds`, in the cell's flipped coordinates, from its picture.
    static func draw(_ chip: CueChip, in bounds: NSRect) {
        let scale = max(1, abs(NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a ?? 2))
        let kind = Kind(channel: chip.channel, state: chip.state, dotted: !chip.attributes.isEmpty, contrast: Look.increasesContrast, scale: scale)
        guard let picture = pictures[kind] ?? render(chip, scale: scale) else { return drawShapes(chip, in: bounds) }
        pictures[kind] = picture
        picture.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The chip drawn into a picture at the screen's scale, in the same flipped coordinates as a cell's.
    private static func render(_ chip: CueChip, scale: CGFloat) -> NSImage? {
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        drawShapes(chip, in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: size)
    }

    /// Draws one chip's shapes and number in `bounds`, in flipped coordinates.
    static func drawShapes(_ chip: CueChip, in bounds: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        // Spec 10 §4 — "Chip | Tag height, 4-point corners, small size, semibold; its four states as §6 draws them, a new
        // value's digits in the gut color on its blue".
        let path = NSBezierPath(roundedRect: rect, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
        var text = Palette.dimText
        switch chip.state {
        case .new:
            Palette.selection.setFill()
            path.fill()
            text = Palette.onSolid
        case .held:
            Palette.dimText.setStroke()
            path.lineWidth = Look.outlineScale
            path.stroke()
        case .redundant:
            Palette.browsingTintPressed.setFill()
            path.fill()
            Palette.browsing.setStroke()
            path.lineWidth = 1
            path.stroke()
            let stripe = NSBezierPath()
            stripe.move(to: NSPoint(x: rect.minX + 2, y: rect.maxY - 2))
            stripe.line(to: NSPoint(x: rect.maxX - 2, y: rect.minY + 2))
            stripe.lineWidth = 1.5
            stripe.stroke()
            text = Palette.browsingText
        case .clear:
            Palette.dimText.setStroke()
            path.lineWidth = Look.outlineScale
            path.stroke()
        }
        let number = "\(chip.channel)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: text]
        let size = number.size(withAttributes: attributes)
        number.draw(at: NSPoint(x: bounds.minX + (bounds.width - size.width) / 2, y: bounds.minY + (bounds.height - size.height) / 2), withAttributes: attributes)
        if chip.state == .clear {
            // Struck through.
            Palette.dimText.setStroke()
            let strike = NSBezierPath()
            strike.move(to: NSPoint(x: rect.minX - 1, y: rect.midY + 3))
            strike.line(to: NSPoint(x: rect.maxX + 1, y: rect.midY - 3))
            strike.lineWidth = 1.5
            strike.stroke()
        }
        if !chip.attributes.isEmpty {
            // "A dot on a chip marks attribute writes".
            Palette.text.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 5, y: bounds.minY, width: 5, height: 5)).fill()
        }
    }
}

/// A tag as `TagView` draws one (its fill, its outline, its words), drawn by the cue cell (Area 20).
@MainActor
enum TagDrawing {
    static let height: CGFloat = 16
    private static let font = AppFonts.font(.small, .medium)

    private static func look(_ style: TagView.Style) -> (fill: NSColor, outline: NSColor?, text: NSColor) {
        switch style {
        case .quiet: return (Palette.strong, nil, Palette.dimText)
        case .red: return (Palette.liveTint, nil, Palette.liveText)
        case .amber: return (Palette.browsingTint, nil, Palette.browsingText)
        case .dashedRed: return (Palette.liveTint, Palette.live, Palette.liveText)
        }
    }

    /// The tag's width: its words, as a label measures them, and its margins.
    static func width(_ text: String) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width + 4) + 2 + 10
    }

    static func draw(_ text: String, style: TagView.Style, in rect: NSRect) {
        let look = look(style)
        let width = Look.outlineScale
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: look.outline == nil ? 0 : width / 2, dy: look.outline == nil ? 0 : width / 2), xRadius: 4, yRadius: 4)
        look.fill.setFill()
        path.fill()
        if let outline = look.outline {
            outline.setStroke()
            path.lineWidth = width
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.stroke()
        }
        CueCellView.drawLine(text, in: NSRect(x: rect.minX + 5, y: rect.minY + 1, width: rect.width - 10, height: 14), font: font, color: look.text)
    }
}

/// Spec 10 §6, "A cue cell". Adam's answer at Area 20's second stop
/// (2026-12-05): the cell draws its picture, its words, its chips and its
/// tags itself, one view in place of a dozen; the drop's word, which has a
/// Cancel button, is a view of its own, made the first time the cell has
/// one. What it shows, says and offers on hover is as before.
@MainActor
final class CueCellView: Surface, NSViewToolTipOwner {
    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — a cell's height at a width, for the parts it shows.
    static func height(cellWidth: Double, settings: ViewSettings) -> CGFloat {
        CGFloat(CueTileSize.height(cellWidth: cellWidth, parts: CueTileSize.Parts(settings)))
    }
    /// Spec 10 §4 — "Corners. 4 points for small things: ... a thumbnail inside a cell".
    static let pictureCorner = Kit.Corner.small
    /// Spec 10 §4 — "The live cue's red outline is 3 points, heavier than any focus ring".
    static let liveOutline: CGFloat = 3

    private static let labelFont = AppFonts.font(.secondary, .semibold)
    private static let triggerFont = AppFonts.font(.small, .regular, digits: .tabular)
    private static let noteFont = AppFonts.font(.small, .regular)
    private static let textFont = AppFonts.font(.secondary, .medium)
    private static let moreFont = AppFonts.font(.small, .medium, digits: .tabular)
    /// The margin a wrapping label keeps on each side of its words: its cell's two points and its text's.
    private static let textMargin: CGFloat = 4

    /// What the cell shows, and the section it belongs to; `apply` changes both in place (Spec 10 §18, Area 20).
    private(set) var cell: CueCell
    private(set) var section: GridSection
    private let model: ShowModel
    private let machineRoot: URL?
    /// The view settings the cell was made for: which parts it has. The grid makes its cells again when those change;
    /// the cells' width and Changes Only it reads from the model as they stand, and follows in place (Area 24).
    let settings: ViewSettings
    var onMenu: ((CueCellView, NSEvent) -> Void)?
    /// Spec 10 §6, "Double-click" — the second press of a double-click, which fired nothing.
    var onDoubleClick: ((CueCellView) -> Void)?
    /// What a drag let go here would do, and doing it.
    var planDrop: ((CueCellView, DragPayload) -> DropPlan)?
    var performDrop: ((CueCellView, DropPlan) -> Void)?
    private(set) var isMarked = false { didSet { needsDisplay = true } }

    /// What the cell draws, worked out from the cue when it changes.
    private struct Words {
        var label = ""
        var trigger = ""
        var triggerColor: NSColor?
        var triggerWidth: CGFloat = 0
        var note = ""
        var text = ""
        var tags: [(text: String, style: TagView.Style, width: CGFloat)] = []
        /// The chips the line may show; what each says is worked out when a tooltip or VoiceOver asks (`chipWords`),
        /// not as the cell is shown (Area 20: most chips are never asked about). How many fit is the layout's.
        var chips: [CueChip] = []
        var help: String?
        /// Spec 10 §6 as corrected 2026-12-07 (Area 25) — at a section's first cue, its name for the start's tag, and
        /// the tag's width, measured when the name changes.
        var start: String?
        var startWidth: CGFloat = 0
    }

    /// Spec 10 §6 — what a chip says to its tooltip and VoiceOver.
    private func chipWords(_ chip: CueChip) -> String {
        ShowWording.chip(chip, label: model.channelLabel(chip.channel))
    }

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — "+N" "lists them on hover, and VoiceOver hears it as a button that
    /// says how many more and which": the chips the line has no room for.
    private var moreWords: String {
        let rest = words.chips.dropFirst(places.chips.count)
        return Strings.text(.gridMoreSpoken, rest.count, ListFormatter.localizedString(byJoining: rest.map(chipWords)))
    }

    /// Where each part is drawn, worked out when the cell is laid out.
    private struct Places {
        var picture = NSRect.zero
        var label = NSRect.zero
        var trigger = NSRect.zero
        var note = NSRect.zero
        var tags: [NSRect] = []
        var chips: [NSRect] = []
        /// "+N", where it ends the chip line, and its words.
        var more: (rect: NSRect, text: String)?
        /// The section's start's tag (Spec 10 §6 as corrected 2026-12-07).
        var start: NSRect?
    }

    private var words = Words()
    private var places = Places()
    /// The thumbnail, and the file it shows or waits for.
    private var picture: NSImage?
    private var pictureFile: String?
    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — whether the picture shown is the changes-only kind.
    private var showingChangesOnly = false
    /// The size the parts were last placed for: a new width places and draws them again.
    private var laidOutSize = NSSize.zero
    /// The drop's word, once the cell has had one.
    private var madeNote: DropNoteView?

    /// Spec 10 §6, "Drops on the grid" — what the cell says about a drop: an
    /// import's progress with Cancel, or why nothing was written. A view of
    /// its own, made the first time it is asked for.
    var dropNote: DropNoteView {
        if let madeNote { return madeNote }
        let note = DropNoteView()
        note.onCancel = { [weak model] row in model?.imports.cancel(row: row) }
        addSubview(note)
        madeNote = note
        needsLayout = true
        return note
    }

    /// Where a field over the cell goes when its words are edited in place:
    /// over the picture, or over the whole cell when the grid is compact.
    var editRect: NSRect { settings.showsThumbnails ? places.picture : bounds }

    init(cell: CueCell, section: GridSection, model: ShowModel, machineRoot: URL?) {
        self.cell = cell
        self.section = section
        self.model = model
        self.machineRoot = machineRoot
        settings = model.settings
        super.init(frame: .zero)
        radius = Kit.Corner.regular
        registerForDraggedTypes(Dragging.withFiles)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        show(cell, in: section, was: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Spec 10 §18 as corrected 2026-12-05 (Area 20) — "a fire updates
    /// exactly the cells whose live or armed state changed, and every other
    /// cell ... stays the same view, untouched": the cell takes what it shows
    /// now and keeps its picture, its focus and its drop note. Says whether
    /// anything it shows changed.
    @discardableResult
    func apply(_ cell: CueCell, in section: GridSection) -> Bool {
        let was = (cell: self.cell, section: self.section)
        self.cell = cell
        self.section = section
        // The section's other fields (its live dot, its count) are the header's; a cell shows only these, and the
        // picture Changes Only picks (Area 24).
        guard cell != was.cell || section.refusal != was.section.refusal || section.isRemoved != was.section.isRemoved
                || model.settings.showsChangesOnly != showingChangesOnly else {
            refreshNote()
            return false
        }
        show(cell, in: section, was: was)
        return true
    }

    /// Works out what the cell shows from `cell`, and has it drawn and laid out again.
    private func show(_ cell: CueCell, in section: GridSection, was: (cell: CueCell, section: GridSection)?) {
        let old = was?.cell
        if old?.matchesSearch != cell.matchesSearch {
            fill = cell.matchesSearch ? Palette.searchMatch : Palette.raised
        }
        // "a red outline on the live cue, with no tag, and nothing else in the grid drawn as an outline of its weight".
        if old?.isLive != cell.isLive {
            outline = cell.isLive ? Palette.live : nil
            outlineWidth = cell.isLive ? Self.liveOutline : 1
        }
        let alpha: CGFloat = section.refusal != nil || section.isRemoved ? 0.5 : 1
        if alphaValue != alpha { alphaValue = alpha }

        // "a note glyph, with the note on hover", when the notes aren't shown.
        words.label = !settings.showsNotes && !cell.note.isEmpty ? cell.label + "  ✎" : cell.label
        words.note = settings.showsNotes ? cell.note : ""
        words.text = cell.text ?? ""
        words.tags = []
        if cell.missingMedia { words.tags.append((Strings.text(.tagMissing), .dashedRed, 0)) }
        if cell.keptUnknown { words.tags.append((Strings.text(.tagUnknownCommand), .amber, 0)) }
        words.tags = words.tags.map { ($0.text, $0.style, TagDrawing.width($0.text)) }
        words.chips = settings.showsChips ? cell.chips : []
        // "the name's tag shows while Section Names is on, ... and with it off the wider edge alone marks the start"
        // (corrected at Area 25's approval, G-86): the edge is drawn from `startsSection`, the tag from this.
        let start = cell.startsSection && settings.showsSectionNames ? cell.section : nil
        if start != words.start {
            words.start = start
            words.startWidth = start.map(SectionMark.width(of:)) ?? 0
        }
        // Spec 10 §6 as corrected 2026-12-06 (Area 24) — "With Changes Only on ..., a cell shows the engine's
        // changes-only picture of the cue instead".
        let changesOnly = model.settings.showsChangesOnly
        let file = changesOnly ? cell.changesThumbnail : cell.thumbnail
        if settings.showsThumbnails, file != pictureFile || changesOnly != showingChangesOnly || old == nil { showPicture(file) }
        showingChangesOnly = changesOnly
        refreshTrigger()
        refreshNote()

        var help: [String] = []
        if let refusal = section.refusal { help.append(ShowWording.refusal(refusal)) }
        if !cell.note.isEmpty { help.append(cell.note) }
        words.help = help.isEmpty ? nil : help.joined(separator: "\n")
        // Spec 10 §15 — "cells say their number, label, section, "starts a section" at a section's first cue (Area 25),
        // trigger, and "live" or "armed"".
        let sectionWords = (cell.section ?? "").isEmpty ? "" : Strings.text(.gridCueSection, cell.section ?? "")
        let startWords = cell.startsSection ? SectionWording.startsSection : ""
        let armed = cell.isArmed ? Strings.text(.gridCueArmed) : ""
        setAccessibilityLabel(([ShowWording.cue(cell), sectionWords, startWords, words.trigger, armed] + words.tags.map(\.text))
            .filter { !$0.isEmpty }.joined(separator: ", "))
        setAccessibilityHelp(help.joined(separator: ". "))
        setAccessibilityEnabled(section.refusal == nil)
        needsLayout = true
        needsDisplay = true
    }

    /// The thumbnail: shown at once when it has been read; otherwise the
    /// picture already shown stays until the new one is read, and the cue's
    /// text shows only while there is none. A picture that arrives for a file
    /// the cell no longer names is dropped.
    private func showPicture(_ file: String?) {
        pictureFile = file
        guard let file, let root = machineRoot else {
            picture = nil
            needsDisplay = true
            return
        }
        let shown = PictureStore.shared.picture(at: root.appendingPathComponent(file)) { [weak self] read in
            guard let self, self.pictureFile == file else { return }
            self.picture = read
            self.needsDisplay = true
        }
        if let shown { picture = shown }
        needsDisplay = true
    }

    /// What the cell says about a drop on it, from the model: nothing, most of the time.
    func refreshNote() {
        let note = section.listUuid.flatMap { model.imports.cueNotes[MediaImports.key(list: $0, cue: cell.uuid)] }
        guard note != nil || madeNote != nil else { return }
        let name = note?.row.flatMap { row in model.imports.rows.first { $0.id == row }?.name } ?? ""
        dropNote.show(note.map { ImportWording.note($0) }, row: note?.row, name: name)
    }

    /// The trigger's words; the armed cue's count down (Spec 10 §6: "Auto 0:08" in amber).
    func refreshTrigger() {
        let trigger = ShowWording.trigger(cell, armedMs: cell.isArmed ? model.countdownMs : nil)
        let color = cell.isArmed ? Palette.browsing : Palette.dimText
        guard trigger != words.trigger || color != words.triggerColor else { return }
        // The trigger shows whole, and the label takes what is left: words of another width lay the cell out again.
        words.trigger = trigger
        words.triggerColor = color
        words.triggerWidth = Self.measure(trigger, font: Self.triggerFont)
        needsLayout = true
        needsDisplay = true
    }

    // MARK: Drops (Spec 10 §6, "Drops on the grid")

    /// Lands a drag here, as letting go of it would. Says whether the cell took it.
    @discardableResult
    func accept(_ payload: DragPayload) -> Bool {
        guard let plan = planDrop?(self, payload), plan != .none else { return false }
        performDrop?(self, plan)
        return true
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let payload = Dragging.payload(from: info.draggingPasteboard), let plan = planDrop?(self, payload) else { return [] }
        isMarked = plan.isAccepted
        // A drop the cell refuses may be let go here, and the cell then says why nothing happened.
        if case .refused = plan { return .generic }
        return plan.isAccepted ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { isMarked = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isMarked = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isMarked = false
        guard let payload = Dragging.payload(from: sender.draggingPasteboard) else { return false }
        return accept(payload)
    }

    // MARK: Laying out and drawing

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24), "The cells' size" — "Its parts stand 8 points from its edges and
    /// from each other, 11 at the left, where the section's edge stands: the picture, as wide as the cell inside those
    /// margins, with 4-point corners; the chip line and the label line, 16 points high each; and with Notes on the note
    /// line, 14 high, 4 under the label."
    override func layout() {
        super.layout()
        if bounds.size != laidOutSize {
            laidOutSize = bounds.size
            needsDisplay = true
        }
        let inset = CGFloat(CueTileSize.inset)
        let left = CGFloat(CueTileSize.leftInset)
        let line = CGFloat(CueTileSize.lineHeight)
        let width = bounds.width
        let right = width - inset
        var y = inset
        var placed = Places()
        if settings.showsThumbnails {
            let picture = CueTileSize.picture(cellWidth: Double(width))
            placed.picture = NSRect(x: left, y: y, width: CGFloat(picture.width), height: CGFloat(picture.height))
            // The cue's text, shown only while no picture has come, is placed when it is drawn (`textPlace`): a step of
            // the size lays out every cell, most of them out of view (Area 24).
            // "The tags stand at the picture's top right corner, 4 points in".
            for (index, tag) in words.tags.enumerated() {
                placed.tags.append(NSRect(x: placed.picture.maxX - tag.width - 4, y: placed.picture.minY + 4 + CGFloat(index) * (TagDrawing.height + 4),
                                          width: tag.width, height: TagDrawing.height))
            }
            // Spec 10 §6 as corrected 2026-12-07 — "the section's name in a tag of its color at the picture's top left, 4
            // points in", stopping 4 short of the first tag at the top right.
            if words.start != nil {
                let tags = words.tags.first.map { $0.width + SectionMark.pictureInset } ?? 0
                placed.start = SectionMark.rect(width: words.startWidth,
                                                at: NSPoint(x: placed.picture.minX + SectionMark.pictureInset, y: placed.picture.minY + SectionMark.pictureInset),
                                                maxWidth: placed.picture.width - SectionMark.pictureInset * 2 - tags)
            }
            y += placed.picture.height + inset
        }
        // "or in Compact at the chip line's start, the chips following 8 points after it, or with Chips off at the label
        // line's, the label following 8 after it, the name cut short with an ellipsis where it doesn't fit" (a chip's
        // width at least stays for what follows it).
        var startWidth: CGFloat = 0
        if !settings.showsThumbnails, words.start != nil {
            placed.start = SectionMark.rect(width: words.startWidth, at: NSPoint(x: left, y: y), maxWidth: max(0, right - left - CGFloat(ChipLine.chipWidth) * 2))
            startWidth = (placed.start?.width ?? 0) + SectionMark.gapAfter
        }
        if settings.showsChips {
            // "in Compact, at the chip line's right end, the chips filling what is left of it 8 points short of them".
            var tagWidths: [Double] = []
            if !settings.showsThumbnails {
                var x = right
                for tag in words.tags {
                    placed.tags.append(NSRect(x: x - tag.width, y: y, width: tag.width, height: TagDrawing.height))
                    x -= tag.width + CGFloat(ChipLine.tagGap)
                    tagWidths.append(Double(tag.width))
                }
            }
            // "The chips fill one line at the cell's width; when the rest don't fit, "+N" ends the line, inside the cell".
            let room = ChipLine.room(cellWidth: Double(width), tags: tagWidths) - Double(startWidth)
            let fit = ChipLine.fit(count: words.chips.count, room: room) { Double(Self.measure(Strings.text(.gridMore, $0), font: Self.moreFont)) }
            var x = left + startWidth
            startWidth = 0
            for _ in 0..<fit.shown {
                placed.chips.append(NSRect(x: x, y: y, width: ChipDrawing.size.width, height: ChipDrawing.size.height))
                x += CGFloat(ChipLine.chipWidth + ChipLine.gap)
            }
            if fit.more > 0 {
                let text = Strings.text(.gridMore, fit.more)
                placed.more = (NSRect(x: x, y: y, width: Self.measure(text, font: Self.moreFont), height: ChipDrawing.size.height), text)
            }
            y += line + inset
        }
        // "the trigger, the app's own words, always shows whole, 8 points from the label, and the cue's label takes what
        // is left, cut short with an ellipsis, down to nothing at the smallest sizes in a long language".
        let room = right - left
        let triggerWidth = settings.showsTriggers ? min(words.triggerWidth, room) : 0
        // A point lower than the label's place, so the trigger's smaller words share the label's baseline.
        placed.trigger = NSRect(x: right - triggerWidth, y: y + 1, width: triggerWidth, height: line - 1)
        var labelEnd = placed.trigger.minX - (triggerWidth > 0 ? 8 : 0)
        if !settings.showsThumbnails, !settings.showsChips {
            // "or with Chips off at the label line's, before the trigger".
            for tag in words.tags {
                placed.tags.append(NSRect(x: labelEnd - tag.width, y: y, width: tag.width, height: TagDrawing.height))
                labelEnd -= tag.width + CGFloat(ChipLine.tagGap)
            }
            if !words.tags.isEmpty { labelEnd -= 8 - CGFloat(ChipLine.tagGap) }
        }
        // With Chips off in Compact, the start's tag stands at the label line's start: it needs this line's place.
        if startWidth > 0, var start = placed.start {
            start.origin.y = y
            placed.start = start
        }
        placed.label = NSRect(x: left + startWidth, y: y, width: max(0, labelEnd - left - startWidth), height: line)
        placed.note = NSRect(x: left, y: y + line + CGFloat(CueTileSize.noteGap), width: room, height: CGFloat(CueTileSize.noteHeight))
        places = placed
        // The drop's word lies along the foot of the picture, or along the top of a compact cell, over the chips.
        madeNote?.frame = settings.showsThumbnails ? NSRect(x: placed.picture.minX + 3, y: placed.picture.maxY - 25, width: placed.picture.width - 6, height: 22)
                                                   : NSRect(x: inset, y: 2, width: width - inset * 2, height: 22)
        // The help on hover: the cell's, and each chip's own, and "+N"'s list.
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
        for rect in placed.chips + [placed.more?.rect].compactMap({ $0 }) { addToolTip(rect, owner: self, userData: nil) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // "the section's color as the left edge, 3 points wide and 3 in from the cell's side; at a section's first cue
        // ..., the edge 5 points wide and 2 in" (Spec 10 §6 as corrected 2026-12-07).
        let hue = SectionMark.color(cell.hue)
        if let hue {
            hue.setFill()
            let edge = SectionMark.edge(starts: cell.startsSection, height: bounds.height)
            NSBezierPath(roundedRect: edge, xRadius: edge.width / 2, yRadius: edge.width / 2).fill()
        }
        if settings.showsThumbnails {
            let well = NSBezierPath(roundedRect: places.picture, xRadius: Self.pictureCorner, yRadius: Self.pictureCorner)
            Palette.well.setFill()
            well.fill()
            if let picture {
                NSGraphicsContext.saveGraphicsState()
                well.addClip()
                picture.draw(in: Self.fit(picture.size, in: places.picture), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            } else if !words.text.isEmpty {
                // "Until a file arrives, the cell shows the cue's text, if it has any, on black."
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                style.lineBreakMode = .byWordWrapping
                NSAttributedString(string: words.text, attributes: [.font: Self.textFont, .foregroundColor: Palette.text, .paragraphStyle: style])
                    .draw(with: textPlace, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
        for (index, tag) in words.tags.enumerated() where index < places.tags.count { TagDrawing.draw(tag.text, style: tag.style, in: places.tags[index]) }
        if let start = words.start, let rect = places.start, let hue { SectionMark.draw(start, hue: hue, in: rect) }
        for (index, chip) in words.chips.enumerated() where index < places.chips.count { ChipDrawing.draw(chip, in: places.chips[index]) }
        if let more = places.more { Self.drawLine(more.text, in: more.rect, font: Self.moreFont, color: Palette.dimText) }
        Self.drawLine(words.label, in: places.label, font: Self.labelFont, color: Palette.text)
        if settings.showsTriggers {
            Self.drawLine(words.trigger, in: places.trigger, font: Self.triggerFont, color: words.triggerColor ?? Palette.dimText, alignment: .right)
        }
        if !words.note.isEmpty { Self.drawLine(words.note, in: places.note, font: Self.noteFont, color: Palette.dimText) }
        // A drag the cell would take: the selection's blue, inside the live cue's red when it is that one.
        if isMarked {
            Palette.selection.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 6, yRadius: 6)
            path.lineWidth = 2
            path.stroke()
        }
    }

    /// Where the cue's text stands while no picture has come: "the cue's text, if it has any, on black", in the middle
    /// of the picture's place, as it would on the screen, wrapping within the margins a label keeps on each side (its
    /// cell's and its text's).
    private var textPlace: NSRect {
        let room = places.picture.insetBy(dx: 8 + Self.textMargin, dy: 8)
        let height = min(room.height, ceil(Self.textHeight(words.text, width: room.width)))
        return NSRect(x: room.minX, y: room.minY + (room.height - height) / 2, width: room.width, height: height)
    }

    /// One line of words in `rect`, cut short with an ellipsis where it doesn't fit, as a label draws it.
    static func drawLine(_ text: String, in rect: NSRect, font: NSFont, color: NSColor, alignment: NSTextAlignment = .left) {
        guard !text.isEmpty, rect.width > 4 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        // From the top of its place, as a label draws its line.
        let line = ceil(font.ascender - font.descender + font.leading)
        let box = NSRect(x: rect.minX + 2, y: rect.minY, width: rect.width - 4, height: max(line, rect.height))
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            .draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// The width a line of words takes, as a label measures it.
    static func measure(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width + 4) + 2
    }

    /// The height the cue's text takes over the picture, four lines at most.
    private static func textHeight(_ text: String, width: CGFloat) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let line = textFont.ascender - textFont.descender + textFont.leading
        let measured = NSAttributedString(string: text, attributes: [.font: textFont, .paragraphStyle: style])
            .boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin]).height
        return min(measured, line * 4)
    }

    /// A picture's size fitted inside a rectangle, its shape kept and centred.
    private static func fit(_ size: NSSize, in rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let fitted = NSSize(width: size.width * scale, height: size.height * scale)
        return NSRect(x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    // MARK: Help and VoiceOver

    /// The help the pointer finds at a point of the cell: a chip's words over a chip, else the cell's.
    func help(at point: NSPoint) -> String? {
        for (index, rect) in places.chips.enumerated() where rect.contains(point) && index < words.chips.count { return chipWords(words.chips[index]) }
        if let more = places.more, more.rect.contains(point) { return moreWords }
        return words.help
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        help(at: point) ?? ""
    }

    /// Each chip a VoiceOver element of its own, as when each was a view, and the drop's word while it shows.
    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        for (index, chip) in words.chips.enumerated() where index < places.chips.count {
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.image)
            element.setAccessibilityLabel(chipWords(chip))
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(places.chips[index])
            children.append(element)
        }
        // Spec 10 §6 as corrected 2026-12-06 (Area 24) — "VoiceOver hears it as a button that says how many more and which".
        if let more = places.more {
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(moreWords)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(more.rect)
            children.append(element)
        }
        if let madeNote, !madeNote.isHidden { children.append(madeNote) }
        return children
    }

    // MARK: What the cell shows, as the tests and the audits read it

    /// The picture shown now.
    var shownPicture: NSImage? { picture }
    /// What the cell shows as its label and its trigger, as the operator reads them.
    var labelWords: String { words.label }
    var triggerWords: String { words.trigger }
    var shownTags: [String] { words.tags.map(\.text) }

    /// Spec 10 §18 — "nothing is clipped": the app's own words on the cell (the trigger, the tags) that wouldn't show whole.
    var clippedWords: [String] {
        var clipped: [String] = []
        if settings.showsTriggers, !words.trigger.isEmpty, places.trigger.width + 0.5 < words.triggerWidth { clipped.append(words.trigger) }
        for (index, tag) in words.tags.enumerated() where index < places.tags.count && places.tags[index].minX < 0 { clipped.append(tag.text) }
        return clipped
    }

    /// Where each chip is on the cell, and what it says (Spec 10 §6, "The chips").
    var chipPlaces: [(rect: NSRect, words: String)] {
        zip(places.chips, words.chips).map { ($0, chipWords($1)) }
    }

    /// Where "+N" is, what it shows, and what it says on hover and to VoiceOver; nil while every chip fits (Area 24).
    var morePlace: (rect: NSRect, text: String, words: String)? {
        places.more.map { ($0.rect, $0.text, moreWords) }
    }

    /// Where the picture is, for the tests of its shape (Area 24).
    var pictureRect: NSRect { places.picture }

    /// Where the section's start tag is, nil where none is drawn, and where the label is (Area 25, G-86).
    var startTagRect: NSRect? { places.start }
    var labelRect: NSRect { places.label }

    /// Which picture the cell shows: the changes-only kind or the full one (Area 24).
    var showsChangesOnlyPicture: Bool { showingChangesOnly }

    /// The file the cell shows or waits for.
    var shownFile: String? { pictureFile }

    // "Clicking a cue fires it, on the press".
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            _ = model.press(cue: cell, in: section, secondary: true)
            onMenu?(self, event)
            return
        }
        model.follow.buttonDown = true
        press(option: event.modifierFlags.contains(.option))
    }

    /// A press of the main button, as the pointer makes one. "Its first
    /// press has already fired the cue, as every press does; ⌥-double-click,
    /// or the cue's menu, edits without firing."
    func press(option: Bool = false) {
        if model.press(cue: cell, in: section, option: option) == .doubleClick { onDoubleClick?(self) }
    }

    override func mouseUp(with event: NSEvent) {
        model.follow.buttonDown = false
        model.pointerRested()
    }

    override func rightMouseDown(with event: NSEvent) {
        _ = model.press(cue: cell, in: section, secondary: true)
        onMenu?(self, event)
    }

    override func accessibilityPerformPress() -> Bool {
        model.press(cue: cell, in: section) == .fire
    }
}

/// Spec 10 §6, "A list header".
@MainActor
final class ListHeaderView: Surface {
    static let height: CGFloat = 34
    private let dot = DotView()
    let title = Kit.content(Kit.label("", .body, weight: .semibold))
    let detail = Kit.label("", .secondary)
    private var tags: [TagView] = []
    /// The section the header names; `apply` changes it in place (Spec 10 §18, Area 20).
    private(set) var section: GridSection
    /// Spec 10 §6, "A list header" — its menu.
    var makeMenu: (() -> NSMenu?)?

    init(_ section: GridSection) {
        self.section = section
        super.init(frame: .zero)
        dot.color = Palette.live
        detail.textColor = Palette.dimText
        for view in [dot, title, detail] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        registerForDraggedTypes(Dragging.own)
        show(section)
    }

    /// Spec 10 §18 as corrected 2026-12-05 (Area 20) — "a list's edit touches
    /// only that list's cells and its header": the header takes its section as
    /// it is now, and changes only when what it shows differs (its cues aren't
    /// what it shows). Says whether anything changed.
    @discardableResult
    func apply(_ section: GridSection) -> Bool {
        var old = self.section
        var new = section
        old.cells = []
        new.cells = []
        self.section = section
        guard old != new else { return false }
        show(section)
        return true
    }

    private func show(_ section: GridSection) {
        dot.isHidden = !section.isLive
        title.stringValue = section.title.isEmpty && section.isMissing ? Strings.text(.tagMissing) : section.title
        title.textColor = section.isMissing ? Palette.live : (section.isRemoved ? Palette.dimText : Palette.text)
        var parts: [String] = []
        if !section.isMissing { parts.append(Strings.counted(.gridCues, section.cueCount)) }
        if !section.ccli.isEmpty { parts.append(Strings.text(.gridCcli, section.ccli)) }
        detail.stringValue = parts.joined(separator: " · ")
        for tag in tags { tag.removeFromSuperview() }
        tags = []
        if section.isRemoved { tags.append(TagView(Strings.text(.gridRemoved), style: .amber)) }
        if section.isLocal { tags.append(TagView(Strings.text(.tagLocal), style: .quiet)) }
        if section.isUpdated { tags.append(TagView(Strings.text(.tagUpdated), style: .amber)) }
        if section.isMissing, !section.title.isEmpty { tags.append(TagView(Strings.text(.tagMissing), style: .red)) }
        if let refusal = section.refusal { tags.append(TagView(ShowWording.refusal(refusal), style: .amber)) }
        for tag in tags { addSubview(tag) }
        setAccessibilityLabel(([title.stringValue] + (section.isLive ? [Strings.text(.tagLive)] : []) + tags.map(\.text) + [detail.stringValue])
            .filter { !$0.isEmpty }.joined(separator: ", "))
        needsLayout = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        dot.frame = NSRect(x: x, y: 13, width: 9, height: 9)
        if section.isLive { x += 15 }
        // The tags and the count are the app's wording and show whole; the title takes what is left.
        let fixed = tags.reduce(CGFloat(0)) { $0 + $1.fitting.width + 6 } + Kit.width(of: detail) + 14
        let titleWidth = min(Kit.width(of: title), max(40, bounds.width - x - fixed))
        title.frame = NSRect(x: x, y: 9, width: titleWidth, height: 18)
        x += titleWidth + 10
        for tag in tags {
            let size = tag.fitting
            tag.frame = NSRect(x: x, y: 10, width: size.width, height: size.height)
            x += size.width + 6
        }
        detail.frame = NSRect(x: x + 2, y: 11, width: Kit.width(of: detail), height: 15)
    }

    var shownTags: [String] { tags.map(\.text) }

    // MARK: Drops (Spec 10 §6, "Drops on the grid")

    /// "A list dragged from the Library window onto a playlist's list header
    /// is inserted above it": what a drag let go here would do, and doing it.
    var planDrop: ((DragPayload) -> DropPlan)?
    var performDrop: ((DropPlan) -> Void)?
    private(set) var isMarked = false { didSet { needsDisplay = true } }

    /// Lands a drag here, as letting go of it would. Says whether the header took it.
    @discardableResult
    func accept(_ payload: DragPayload) -> Bool {
        guard let plan = planDrop?(payload), plan != .none else { return false }
        performDrop?(plan)
        return true
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let payload = Dragging.payload(from: info.draggingPasteboard), let plan = planDrop?(payload) else { return [] }
        isMarked = plan.isAccepted
        if case .refused = plan { return .generic }
        return plan.isAccepted ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { isMarked = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isMarked = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isMarked = false
        guard let payload = Dragging.payload(from: sender.draggingPasteboard) else { return false }
        return accept(payload)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // The line the list would be inserted on: above this header.
        if isMarked {
            Palette.selection.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
        }
    }

    /// The header's menu as it stands now, for a test and for ⌃Return (Spec 10 §15).
    var menuNow: NSMenu? { makeMenu?() }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = makeMenu?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = makeMenu?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}

/// The grid's scrolling content: each section's header and its cells, wrapped to the width.
@MainActor
final class GridDocument: Surface {
    private(set) var headers: [(view: NSView, section: GridSection)] = []
    private(set) var cells: [CueCellView] = []
    private var settings = ViewSettings()
    private weak var model: ShowModel?
    private var tracking: NSTrackingArea?

    /// "and below the last list when dropped past it": where the last list ends, and what a drag let go under it does.
    private var contentBottom: CGFloat = 0
    private var planPastEnd: ((DragPayload) -> DropPlan)?
    private var performDrop: ((DropPlan) -> Void)?

    /// Lands a drag on the space past the last list. Says whether it was taken.
    @discardableResult
    func acceptPastEnd(_ payload: DragPayload) -> Bool {
        guard let plan = planPastEnd?(payload), plan != .none else { return false }
        performDrop?(plan)
        return true
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard convert(info.draggingLocation, from: nil).y > contentBottom, let payload = Dragging.payload(from: info.draggingPasteboard),
              let plan = planPastEnd?(payload) else { return [] }
        if case .refused = plan { return .generic }
        return plan.isAccepted ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard convert(sender.draggingLocation, from: nil).y > contentBottom, let payload = Dragging.payload(from: sender.draggingPasteboard) else { return false }
        return acceptPastEnd(payload)
    }

    /// Spec 10 §15 — "The grid is a collection whose cells say their number, label, section, trigger, and "live" or "armed"."
    private func speakAsCollection() {
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(Strings.text(.gridLabel))
    }

    func set(_ grid: GridModel, model: ShowModel, machineRoot: URL?, onMenu: @escaping (CueCellView, NSEvent) -> Void,
             onDoubleClick: @escaping (CueCellView) -> Void, headerMenu: @escaping (ListHeaderView) -> NSMenu?,
             headerDrop: @escaping (DragPayload, _ item: String?) -> DropPlan, performDrop: @escaping (DropPlan) -> Void,
             cueDrop: @escaping (CueCellView, DragPayload) -> DropPlan, landOnCue: @escaping (CueCellView, DropPlan) -> Void) {
        self.model = model
        if !isSpeaking {
            speakAsCollection()
            registerForDraggedTypes(Dragging.own)
            isSpeaking = true
        }
        planPastEnd = { headerDrop($0, nil) }
        self.performDrop = performDrop
        // The cells' parts follow the view settings they draw, and their chips name the channels: when either changes,
        // or the machine root the pictures are read from, every cell is made again. Spec 10 §18 as corrected 2026-12-06
        // (Area 24) — "a setting the cells don't draw makes none again"; the width and Changes Only they follow in place.
        let labels = model.store.catalog?.channels.map { "\($0.number) \($0.label)" } ?? []
        if CellLook(model.settings) != CellLook(settings) || labels != channelLabels || machineRoot != self.machineRoot {
            for (view, _) in headers { view.removeFromSuperview() }
            for cell in cells { cell.removeFromSuperview() }
            headers = []
            cells = []
        }
        settings = model.settings
        channelLabels = labels
        self.machineRoot = machineRoot

        // Spec 10 §18 as corrected 2026-12-05 (Area 20) — "the grid updated in place": what is there already, by the
        // playlist item (or the library's list) and the cue, takes what it shows now; only what is new is made, and
        // only what has gone is removed.
        var oldHeaders: [String: (view: NSView, section: GridSection)] = [:]
        for header in headers { oldHeaders[Self.key(header.section)] = header }
        var oldCells: [String: CueCellView] = [:]
        for cell in cells { oldCells[Self.key(cell.section) + "/" + cell.cell.uuid] = cell }
        var newHeaders: [(view: NSView, section: GridSection)] = []
        var newCells: [CueCellView] = []
        for section in grid.sections {
            switch section.kind {
            case .header:
                if let old = oldHeaders.removeValue(forKey: Self.key(section)), let heading = old.view as? NSTextField {
                    if old.section.title != section.title { heading.stringValue = section.title }
                    newHeaders.append((heading, section))
                } else {
                    let heading = Kit.heading(section.title)
                    addSubview(heading)
                    newHeaders.append((heading, section))
                }
            case .list:
                let header: ListHeaderView
                if let old = oldHeaders.removeValue(forKey: Self.key(section))?.view as? ListHeaderView {
                    header = old
                    header.apply(section)
                } else {
                    header = ListHeaderView(section)
                    // Spec 10 §6, "A list header" — its menu.
                    header.makeMenu = { [weak header] in header.flatMap(headerMenu) }
                    addSubview(header)
                }
                // A list from the Library lands above the header it is let go on.
                if let item = section.itemUuid, !section.isRemoved {
                    header.planDrop = { headerDrop($0, item) }
                    header.performDrop = performDrop
                } else {
                    header.planDrop = nil
                    header.performDrop = nil
                }
                newHeaders.append((header, section))
                for cell in section.cells {
                    if let view = oldCells.removeValue(forKey: Self.key(section) + "/" + cell.uuid) {
                        view.apply(cell, in: section)
                        newCells.append(view)
                        continue
                    }
                    let view = CueCellView(cell: cell, section: section, model: model, machineRoot: machineRoot)
                    view.onMenu = onMenu
                    view.onDoubleClick = onDoubleClick
                    view.planDrop = cueDrop
                    view.performDrop = landOnCue
                    addSubview(view)
                    newCells.append(view)
                }
            }
        }
        for (_, header) in oldHeaders { header.view.removeFromSuperview() }
        for (_, cell) in oldCells { cell.removeFromSuperview() }
        headers = newHeaders
        cells = newCells
        // Spec 10 §15 — the grid is a collection read in its order: the views stand in the grid's order whatever was
        // kept or made, each header before its cells, then anything else the grid holds (the focus ring).
        var ordered: [NSView] = []
        var next = 0
        for header in newHeaders {
            ordered.append(header.view)
            for _ in header.section.cells where header.section.kind == .list && next < newCells.count {
                ordered.append(newCells[next])
                next += 1
            }
        }
        let placedNow = Set(ordered.map(ObjectIdentifier.init))
        ordered += subviews.filter { !placedNow.contains(ObjectIdentifier($0)) }
        if !subviews.elementsEqual(ordered, by: ===) { subviews = ordered }
        arrange(width: superview?.bounds.width ?? bounds.width, contentChanged: true)
    }

    /// Where a section belongs, which its views are kept by: the playlist item, or the library's list, or a header's words.
    private static func key(_ section: GridSection) -> String {
        (section.kind == .header ? "h:" : "l:") + (section.itemUuid ?? section.listUuid ?? section.title)
    }

    /// Spec 10 §6, "The grid header" — the parts a cell draws, from the View menu: what makes every cell again.
    private struct CellLook: Equatable {
        var thumbnails: Bool
        var chips: Bool
        var triggers: Bool
        var notes: Bool
        var sectionNames: Bool

        init(_ settings: ViewSettings) {
            thumbnails = settings.showsThumbnails
            chips = settings.showsChips
            triggers = settings.showsTriggers
            notes = settings.showsNotes
            sectionNames = settings.showsSectionNames
        }
    }

    /// Spec 10 §6 — what makes every cell again: the channels the chips name, and where the pictures are read from.
    private var channelLabels: [String] = []
    private var machineRoot: URL?
    private var isSpeaking = false

    /// Spec 10 §4 as corrected 2026-12-06 — the cells 12 from the panel's sides, 12 apart.
    static let margin = Kit.inset
    static let gap = Kit.rowGap
    /// The first line's place under the grid's header.
    static let topMargin: CGFloat = 12
    /// A section's name: its line, 8 down, and the room under it (Spec 10 §6 as corrected 2026-12-07).
    static let sectionHeight: CGFloat = 30
    /// Between a list's header and its first row of cells.
    static let headerGap: CGFloat = 4

    /// How many cells `cellWidth` wide a row holds at `width`.
    static func columns(width: CGFloat, cellWidth: CGFloat) -> Int {
        max(1, Int((width - 2 * GridDocument.margin + gap) / (cellWidth + gap)))
    }

    /// The view settings as they stand: the cells' width moves with the slider before the grid is built again (Area 24).
    private var current: ViewSettings { model?.settings ?? settings }

    /// The column count and the cells' size the cells were last placed for: a width that keeps all three moves no cell.
    /// Spec 10 §18 as corrected 2026-12-06 (Area 24) — "a step of the size places every cell again and makes none again".
    private var placedFor: (columns: Int, cellWidth: CGFloat, cellHeight: CGFloat)?
    /// How many times the cells were placed: what the test that a divider's step places none reads (Area 22).
    private(set) var placements = 0

    /// Lays everything out for a width and takes the height that needs. A change of width alone that keeps the column
    /// count only widens the list headers: no cue cell is placed again (Area 22, "the right column's divider": "a step
    /// ... places no cue cell again while the grid keeps its column count").
    func arrange(width: CGFloat, contentChanged: Bool = false) {
        let margin = Self.margin
        let gap = Self.gap
        let settings = current
        // "the cells shrink to fit two a row, and the size chosen comes back as the grid widens again".
        let shown = CueTileSize.shown(settings.cueWidth, gridWidth: Double(width))
        let cellWidth = CGFloat(shown)
        let cellHeight = CueCellView.height(cellWidth: shown, settings: settings)
        let columns = Self.columns(width: width, cellWidth: cellWidth)
        if !contentChanged, let placedFor, placedFor.columns == columns, placedFor.cellWidth == cellWidth, placedFor.cellHeight == cellHeight {
            // The whole frame, so a header first laid out at no width (its origin moved by AppKit) comes back to the margin.
            let headerWidth = max(0, width - margin * 2)
            for (view, _) in headers where view.frame.minX != margin || view.frame.width != headerWidth {
                view.frame = NSRect(x: margin, y: view.frame.minY, width: headerWidth, height: view.frame.height)
            }
            let size = NSSize(width: width, height: max(contentBottom + 18 + 8, superview?.bounds.height ?? 0))
            if frame.size != size { frame.size = size }
            return
        }
        placedFor = (columns, cellWidth, cellHeight)
        placements += 1
        var y = Self.topMargin
        var index = 0
        for (view, section) in headers {
            if section.kind == .header {
                view.frame = NSRect(x: margin, y: y + 8, width: max(0, width - margin * 2), height: 14)
                y += Self.sectionHeight
                continue
            }
            view.frame = NSRect(x: margin, y: y, width: max(0, width - margin * 2), height: ListHeaderView.height)
            y += ListHeaderView.height + Self.headerGap
            var x = margin
            var placed = false
            for _ in section.cells {
                if x + cellWidth > width - margin + 1, x > margin {
                    x = margin
                    y += cellHeight + gap
                }
                cells[index].frame = NSRect(x: x, y: y, width: cellWidth, height: cellHeight)
                x += cellWidth + gap
                index += 1
                placed = true
            }
            y += (placed ? cellHeight : 0) + 18
        }
        contentBottom = y - 18
        frame = NSRect(x: 0, y: 0, width: width, height: max(y + 8, superview?.bounds.height ?? 0))
    }

    /// Where a cue's cell is, with its list's header when it is the list's first cue (Spec 10 §6: "by the least amount").
    func span(ofLiveCell grid: GridModel) -> ClosedRange<Double>? {
        guard let cell = cells.first(where: { $0.cell.isLive }) else { return nil }
        var top = cell.frame.minY
        if cell.cell.number == 1, let header = headers.first(where: { $0.section.itemUuid == cell.section.itemUuid && $0.section.listUuid == cell.section.listUuid }) {
            top = header.view.frame.minY
        }
        return Double(top - 6)...Double(cell.frame.maxY + 6)
    }

    func top(ofItem uuid: String) -> CGFloat? {
        headers.first { $0.section.itemUuid == uuid }?.view.frame.minY
    }

    /// Where a cue's cell sits, for scrolling to it: in the playlist's item, or in the one list a library context shows.
    func span(ofCue cue: String, item: String?, list: String) -> ClosedRange<Double>? {
        guard let cell = cells.first(where: { $0.cell.uuid == cue && $0.section.listUuid == list && (item == nil || $0.section.itemUuid == item) }) else { return nil }
        return Double(cell.frame.minY - 6)...Double(cell.frame.maxY + 6)
    }

    // "It never scrolls while the pointer has moved over the grid in the last second".
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard let model else { return }
        model.follow.pointerMoved(inside: true, at: model.now)
    }

    override func mouseExited(with event: NSEvent) {
        guard let model else { return }
        model.follow.pointerMoved(inside: false, at: model.now)
        model.pointerRested()
    }
}

/// Spec 10 §6 — the grid: its header over its scrolling cells.
@MainActor
final class GridView: Surface {
    private let model: ShowModel
    var machineRoot: URL?
    let title = Kit.content(Kit.label("", .title, weight: .semibold))
    let detail = Kit.label("", .secondary)
    /// "From the library: Next stops at its last cue", on a line of its own.
    let fromLibrary = Kit.label(Strings.text(.gridFromLibrary), .secondary)
    private var browsing: TagView?
    let search = Kit.search(placeholder: Strings.text(.gridSearch))
    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — "the size slider in the grid's header sets it, from 160 to 480
    /// points"; like edit mode's zoom it has no typed field (§4).
    let size = KitSlider(value: CueTileSize.standard, minValue: CueTileSize.least, maxValue: CueTileSize.ceiling,
                         target: nil, action: nil)
    /// "While Changes Only is on and Compact off, a quiet "Changes only" tag follows the count."
    let changesTag = TagView(Strings.text(.gridChangesOnly), style: .quiet)
    let view = FlatButton(Strings.text(.gridView), style: .plain)
    let scroll = NSScrollView()
    let document = GridDocument()
    let empty = Kit.label(Strings.text(.gridEmpty), .body)
    private var firstLine: FirstLineView?
    /// Spec 10 §14, "The last state" — the banner about what the engine put back, or didn't.
    private(set) var restoreLine: RestoreLineView?
    /// Spec 10 §4 as corrected 2026-12-06 — the header's row, 12 from the top; the cells' document holds its first
    /// line 12 under it.
    static let headerHeight: CGFloat = Kit.inset + Kit.Height.regular
    /// Spec 10 §4 — "The grid keeps at least its header and one row of cues"; §9 as corrected 2026-12-08 (G-150), "so the
    /// grid keeps its header and one row of cells". The least the pool and the command log leave it: its header, then as
    /// `GridDocument.arrange` lays the first list out, its first line 12 down, a section's name over it (Spec 10 §6 as
    /// corrected 2026-12-07), the list's header, its first row of cells whole, and 12 under them.
    static func leastHeight(cellHeight: CGFloat) -> CGFloat {
        headerHeight + GridDocument.topMargin + GridDocument.sectionHeight + ListHeaderView.height + GridDocument.headerGap + cellHeight + Kit.inset
    }
    /// The window, which opens the fields in place and the small panels (Spec 10 §10).
    weak var host: ShowWindowView?
    /// What the grid says for a few seconds beside what was tried (Spec 10 §10).
    let notice = NoticeLabel()
    /// Spec 10 §15 — the keyboard's focus among the list headers and the cues: ⌥ with the arrows moves it, ⌥Return or
    /// ⌥Space presses the cue as a click does, ⌃Return opens the cue's menu or the header's.
    private(set) lazy var focus: FocusGroup = {
        let group = FocusGroup(owner: document)
        group.entries = { [weak self] in self?.focusEntries ?? [] }
        return group
    }()

    private var focusEntries: [FocusEntry] {
        var entries: [FocusEntry] = []
        var next = 0
        for (view, section) in document.headers {
            guard section.kind == .list else { continue }
            let place = section.itemUuid ?? section.listUuid ?? section.title
            if let header = view as? ListHeaderView {
                entries.append(FocusEntry(key: "h:" + place, view: header, activate: {}, menu: { [weak header] in header?.menuNow }))
            }
            for _ in section.cells where document.cells.indices.contains(next) {
                let cell = document.cells[next]
                next += 1
                entries.append(FocusEntry(key: "c:" + place + "/" + cell.cell.uuid, view: cell, activate: { [weak cell] in cell?.press() },
                                          menu: { [weak self, weak cell] in cell.flatMap { self?.cueMenu(for: $0) } }))
            }
        }
        return entries
    }

    override var acceptsFirstResponder: Bool { !document.cells.isEmpty }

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

    init(model: ShowModel) {
        self.model = model
        super.init(frame: .zero)
        // It draws nothing but its surface: in the running app its layer draws that (Area 22, the dividers).
        drawnByLayer = true
        fill = Palette.window
        detail.textColor = Palette.dimText
        fromLibrary.textColor = Palette.browsing
        empty.textColor = Palette.dimText
        empty.alignment = .center
        search.target = self
        search.action = #selector(searched)
        size.controlSize = .small
        size.target = self
        size.action = #selector(sized)
        size.isContinuous = true
        size.setAccessibilityLabel(Strings.text(.gridSize))
        size.toolTip = Strings.text(.gridSize)
        view.onPress = { [weak self] in self?.showViewMenu() }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        for sub in [title, detail, changesTag, fromLibrary, notice, search, size, view, scroll, empty] as [NSView] { addSubview(sub) }
        refresh()
    }

    @objc private func sized() {
        model.setCueWidth(size.doubleValue)
    }

    /// Spec 10 §6 as corrected 2026-12-06 (Area 24) — "and so do a pinch on the grid".
    override func magnify(with event: NSEvent) {
        model.pinchCues(by: Double(event.magnification))
    }

    /// The cells' size changed, from the slider, a pinch or the View menu: the cells are placed again at it and the
    /// slider follows; nothing is built or made again (Spec 10 §18 as corrected 2026-12-06, Area 24).
    func cueSizeChanged() {
        showSize()
        document.arrange(width: scroll.contentSize.width)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func searched() {
        model.search(grid: search.stringValue)
        // "it highlights the cues whose label or text matches and scrolls to the first".
        if let first = document.cells.first(where: { $0.cell.matchesSearch }) {
            scrollBy(FollowLive.leastScroll(toShow: Double(first.frame.minY - 8)...Double(first.frame.maxY + 8), in: visibleSpan))
        }
    }

    /// The search field takes the cursor (⌘F).
    func focusSearch() {
        window?.makeFirstResponder(search)
    }

    func refresh() {
        let grid = model.grid
        title.stringValue = grid.title
        var parts: [String] = []
        if let date = ShowWording.serviceDate(grid.serviceDate) { parts.append(date) }
        let count = ShowWording.count(grid)
        if !count.isEmpty { parts.append(count) }
        detail.stringValue = parts.joined(separator: " · ")
        fromLibrary.isHidden = !grid.isFromLibrary
        browsing?.removeFromSuperview()
        browsing = nil
        if model.isBrowsing {
            // "the grid's header says "Browsing"".
            let tag = TagView(Strings.text(.gridBrowsing), style: .amber)
            addSubview(tag)
            browsing = tag
        }
        // "the grid's edge ... turn[s] amber"; otherwise the hairline every panel has (Spec 10 §4).
        outline = model.isBrowsing ? Palette.browsing : Palette.hairline
        outlineWidth = model.isBrowsing ? 2 : 1
        empty.isHidden = grid.context != nil
        scroll.isHidden = grid.context == nil
        view.isHidden = grid.context == nil
        search.isHidden = grid.context == nil
        size.isHidden = grid.context == nil
        changesTag.isHidden = grid.context == nil || !model.settings.showsChangesOnly
        showSize()

        firstLine?.removeFromSuperview()
        firstLine = nil
        if let line = model.firstWindowLine {
            let view = FirstLineView(line) { [weak model] in model?.dismissFirstLine() }
            addSubview(view)
            firstLine = view
        }
        let banner = model.restoreBanner
        if banner != restoreLine?.banner {
            restoreLine?.removeFromSuperview()
            restoreLine = nil
            if let banner {
                let view = RestoreLineView(banner, model: model)
                addSubview(view)
                restoreLine = view
            }
        }
        notice.show(model.notices[.grid])
        document.set(grid, model: model, machineRoot: machineRoot,
                     onMenu: { [weak self] cell, event in self?.showCueMenu(cell, event) },
                     onDoubleClick: { [weak self] cell in self?.doubleClicked(cell) },
                     headerMenu: { [weak self] header in self?.headerMenu(for: header) },
                     headerDrop: { [weak model] payload, item in
                         // Only a playlist takes a list among its items.
                         guard let model, case .playlist(let playlist)? = model.grid.context else { return .none }
                         return model.plan(payload, onto: .listHeader(playlist: playlist, item: item))
                     },
                     performDrop: { [weak model] plan in model?.perform(plan, at: .grid) },
                     cueDrop: { [weak model] cell, payload in model?.plan(payload, ontoCue: cell.cell, in: cell.section) ?? .none },
                     landOnCue: { [weak self] cell, plan in self?.landed(plan, on: cell) })
        focus.place()
        needsLayout = true
    }

    /// The cells' words about drops changed; nothing else did.
    func refreshNotes() {
        for cell in document.cells { cell.refreshNote() }
    }

    /// Spec 10 §6, "Drops on the grid" — a drag was let go on a cue: "The
    /// channel popover opens at the drop", or the cell says why it took nothing.
    func landed(_ plan: DropPlan, on cell: CueCellView) {
        guard let drop = model.land(plan, onCue: cell.cell, in: cell.section) else { return }
        host?.chooseChannel(for: drop, cue: cell)
    }

    /// Once a second: the armed cue's countdown.
    func tick() {
        for cell in document.cells where cell.cell.isArmed { cell.refreshTrigger() }
    }

    private var visibleSpan: ClosedRange<Double> {
        let visible = scroll.contentView.bounds
        return Double(visible.minY)...Double(visible.maxY)
    }

    private func scrollBy(_ delta: Double) {
        guard delta != 0 else { return }
        let visible = scroll.contentView.bounds
        let y = min(max(0, visible.minY + CGFloat(delta)), max(0, document.frame.height - visible.height))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Spec 10 §6 — "The grid scrolls only when the live cue is out of view, and by the least amount."
    func scrollToLive() {
        layoutSubtreeIfNeeded()
        guard let span = document.span(ofLiveCell: model.grid) else { return }
        scrollBy(FollowLive.leastScroll(toShow: span, in: visibleSpan))
    }

    /// Spec 11 §2, "Leaving it" — "the grid browses where its list came from
    /// ... and scrolls to it, firing nothing": the cue edit mode had selected, by the least amount.
    func scrollTo(cue: String, item: String?, list: String) {
        layoutSubtreeIfNeeded()
        guard let span = document.span(ofCue: cue, item: item, list: list) else { return }
        scrollBy(FollowLive.leastScroll(toShow: span, in: visibleSpan))
    }

    /// Spec 10 §5 — "Click an item to browse its playlist and scroll the grid to that list."
    func scrollTo(item uuid: String) {
        layoutSubtreeIfNeeded()
        guard let top = document.top(ofItem: uuid) else { return }
        scrollBy(Double(top - 8) - visibleSpan.lowerBound)
    }

    /// Spec 10 §6 — "the View menu: chips, trigger glyph, notes, section names (the tag at a section's first cue, below;
    /// Area 25), Compact, which drops the thumbnails, and Changes Only (below), which is disabled while Compact is on"
    /// (corrected 2026-12-06, Area 24, and at Area 25's approval, G-86).
    func viewMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ key: StringKey, _ on: Bool, enabled: Bool = true, _ change: @escaping (inout ViewSettings) -> Void) {
            let item = ClosureMenuItem(title: Strings.text(key)) { [weak model] in model?.change(change) }
            item.state = on ? .on : .off
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let settings = model.settings
        item(.gridViewChips, settings.showsChips) { $0.showsChips.toggle() }
        item(.gridViewTriggers, settings.showsTriggers) { $0.showsTriggers.toggle() }
        item(.gridViewNotes, settings.showsNotes) { $0.showsNotes.toggle() }
        item(.gridViewSectionNames, settings.showsSectionNames) { $0.showsSectionNames.toggle() }
        menu.addItem(.separator())
        item(.gridViewCompact, settings.isCompact) { $0.showsThumbnails.toggle() }
        item(.gridViewChangesOnly, settings.changesOnly, enabled: !settings.isCompact) { $0.changesOnly.toggle() }
        return menu
    }

    private func showViewMenu() {
        viewMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // MARK: - A cue's menu and its edits (Spec 10 §6, §10)

    private func showCueMenu(_ cell: CueCellView, _ event: NSEvent) {
        NSMenu.popUpContextMenu(cueMenu(for: cell), with: event, for: cell)
    }

    /// Spec 10 §6, "A cue's menu".
    func cueMenu(for cell: CueCellView) -> NSMenu {
        MenuBuilder.menu(Menus.cue(model.cueContext(cell.cell, in: cell.section))) { [weak self, weak cell] entry in
            guard let cell else { return }
            self?.perform(entry, cue: cell)
        }
    }

    /// Says beside the grid why an edit wasn't sent, when it wasn't.
    private func say(_ cannot: CannotEdit?) {
        if let cannot { model.say(.notSent(cannot), at: .grid) }
    }

    private func perform(_ entry: MenuEntry, cue view: CueCellView) {
        let (cell, section) = (view.cell, view.section)
        switch entry.kind {
        case .fire:
            if let sending = model.fire(cell, in: section) { model.send(sending) }
        case .editText:
            editText(view)
        case .editCue:
            // "Edit Cue in a cue's menu, opens the Cues page on that cue" (Spec 11 §2).
            host?.enterEdit(cue: cell, in: section)
        case .note:
            host?.present(Prompts.note(cell, in: section, model: model), at: view)
        case .triggerGo:
            say(model.trigger(.go, cell: cell, in: section))
        case .triggerTime:
            host?.present(Prompts.triggerTime(cell, in: section, model: model), at: view)
        case .advanceAfter:
            host?.present(Prompts.advanceAfter(cell, in: section, model: model).panel, at: view)
        case .duplicateSection:
            say(model.duplicateSection(cell: cell, in: section))
        // Spec 10 §6 as corrected 2026-12-07 (Area 25) — Color ▸ and Color for Every "NAME" ▸.
        case .sectionColor(let hue):
            say(model.sectionColor(hue, cell: cell, in: section))
        case .nameColor(let hue):
            say(model.nameColor(hue, cell: cell, in: section))
        case .hold:
            model.send(Actions.hold())
        default:
            break
        }
    }

    /// Spec 10 §6, "Double-click" — "on a cue with a text write on the text
    /// channel ... edits that text in place (§10); on any other cue it opens
    /// edit mode's Cues page on it (Spec 11 §2)".
    private func doubleClicked(_ view: CueCellView) {
        if model.textBody(of: view.cell, in: view.section) != nil { editText(view) } else { host?.enterEdit(cue: view.cell, in: view.section) }
    }

    /// Spec 10 §10, "In-place text" — "opens a field over the cell holding
    /// the body of its text write. Return makes a new line; ⌘Return commits,
    /// and so does a click outside ... Escape cancels."
    func editText(_ view: CueCellView) {
        guard let body = model.textBody(of: view.cell, in: view.section) else { return }
        if let cannot = model.cueContext(view.cell, in: view.section).edit { return say(cannot) }
        let (cell, section) = (view.cell, view.section)
        host?.editInPlace(over: view, rect: view.editRect, text: body, kind: .inPlaceText, label: Strings.text(.fieldText, cell.number)) { [weak model] in
            model?.commitText($0, cell: cell, in: section)
        }
    }

    /// Spec 10 §6, "A list header" — its menu.
    func headerMenu(for header: ListHeaderView) -> NSMenu? {
        let section = header.section
        return MenuBuilder.menu(model.headerMenu(for: section)) { [weak self] entry in self?.perform(entry, header: section) }
    }

    private func perform(_ entry: MenuEntry, header section: GridSection) {
        switch entry.kind {
        case .removeItem:
            if case .playlist(let playlist)? = model.grid.context, let item = section.itemUuid { model.removeItem(item, from: playlist, at: .grid) }
        case .showInLibrary:
            if let list = section.listUuid { model.showInLibrary(list: list) }
        case .openInTextEditor:
            // Spec 11 §2 — "Open in Text Editor, in a list header's menu ..., opens the Text page on that list."
            if let list = section.listUuid, let context = model.grid.context { model.editing.openText(list: list, from: context, item: section.itemUuid) }
        case .grade(let channel, let grade):
            say(model.grade(grade, channel: channel, in: section))
        case .restoreVersion:
            if let list = section.listUuid { host?.restoreVersion(of: list) }
        default:
            break
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        var top: CGFloat = 0
        if let firstLine {
            firstLine.frame = NSRect(x: 0, y: 0, width: w, height: FirstLineView.height)
            top = FirstLineView.height
        }
        if let restoreLine {
            let height = restoreLine.height(width: w)
            restoreLine.frame = NSRect(x: 0, y: top, width: w, height: height)
            top += height
        }
        // Spec 10 §4 as corrected 2026-12-06 — the header's row (28) 12 from the top and sides: the title and its count
        // at the left, the search field and View at the right, on the row's middle; 8 between them, 12 between groups.
        let pad = Kit.inset
        let row = Kit.Height.regular
        let rowY = top + pad
        let viewSize = view.fitting
        view.frame = NSRect(x: w - pad - viewSize.width, y: rowY, width: viewSize.width, height: row)
        // Spec 10 §6 as corrected 2026-12-06 (Area 24) — the size slider beside View, its group's other control, 8
        // apart; the search field a group of its own, 12 before it (Spec 10 §4, "Spacing"). As wide as edit mode's zoom.
        let sliderWidth: CGFloat = 96
        size.frame = NSRect(x: view.frame.minX - Kit.controlGap - sliderWidth, y: rowY + (row - 18) / 2, width: sliderWidth, height: 18)
        let searchWidth: CGFloat = min(220, max(120, w * 0.24))
        search.frame = NSRect(x: size.frame.minX - Kit.rowGap - searchWidth, y: rowY, width: searchWidth, height: row)
        // The count, "Browsing" and "Changes only" are the app's wording and show whole; the title takes what is left.
        let changes = changesTag.isHidden ? 0 : changesTag.fitting.width + Kit.controlGap
        let fixed = Kit.width(of: detail) + (browsing.map { $0.fitting.width + Kit.controlGap } ?? 0) + changes + 2 * Kit.rowGap
        let titleWidth = min(Kit.width(of: title), max(60, search.frame.minX - pad - fixed))
        title.frame = NSRect(x: pad, y: rowY + (row - 22) / 2, width: titleWidth, height: 22)
        var x = pad + titleWidth + Kit.rowGap
        if let browsing {
            let size = browsing.fitting
            browsing.frame = NSRect(x: x, y: rowY + (row - size.height) / 2, width: size.width, height: size.height)
            x += size.width + Kit.controlGap
        }
        detail.frame = NSRect(x: x, y: rowY + (row - 16) / 2, width: Kit.width(of: detail), height: 16)
        if !changesTag.isHidden {
            let size = changesTag.fitting
            changesTag.frame = NSRect(x: detail.frame.maxX + Kit.controlGap, y: rowY + (row - size.height) / 2, width: size.width, height: size.height)
        }
        // Under the row: the note that the list is the library's, then what the grid says about an edit, each 8 under.
        let noteHeight: CGFloat = fromLibrary.isHidden ? 0 : 16 + Kit.controlGap
        fromLibrary.frame = NSRect(x: pad, y: top + Self.headerHeight + Kit.controlGap, width: w - 2 * pad, height: 16)
        let noticeHeight = notice.height(width: w - 2 * pad)
        notice.frame = NSRect(x: pad, y: top + Self.headerHeight + noteHeight + Kit.controlGap, width: w - 2 * pad, height: noticeHeight)
        let headerHeight = Self.headerHeight + noteHeight + (noticeHeight > 0 ? noticeHeight + Kit.controlGap : 0)
        scroll.frame = NSRect(x: 0, y: top + headerHeight, width: w, height: max(0, bounds.height - top - headerHeight))
        // Spec 10 §6 as corrected 2026-12-06 (Area 24) — the top of the size's range follows the grid's width.
        model.gridLaidOut(width: Double(scroll.contentSize.width))
        showSize()
        document.arrange(width: scroll.contentSize.width)
        empty.frame = NSRect(x: pad, y: bounds.height / 2 - 10, width: w - 2 * pad, height: 20)
    }

    /// The slider shows the width the cells show, its top "the width at which two cells fill a row of the grid as it
    /// stands" (Spec 10 §6 as corrected 2026-12-06, Area 24).
    private func showSize() {
        let largest = model.largestCueWidth
        if size.maxValue != largest { size.maxValue = largest }
        let shown = model.shownCueWidth
        if size.doubleValue != shown { size.doubleValue = shown }
        size.setAccessibilityValueDescription(Strings.text(.gridSizeValue, Int(shown)))
    }
}

/// Spec 10 §13, "The first window" — "names each new output ("Output 1 is
/// DELL U2720Q"), with Settings ▸ Outputs a click away, beside the UX spec's
/// line that these defaults are the operator's to rename, number and extend,
/// until dismissed."
@MainActor
final class FirstLineView: Surface {
    static let height: CGFloat = 40
    let text = Kit.content(Kit.label("", .secondary))
    let settings = FlatButton(Strings.text(.firstSettings), style: .plain)
    let dismiss = FlatButton(Strings.text(.firstDismiss), style: .bare)

    init(_ line: FirstWindowLine, onDismiss: @escaping () -> Void) {
        super.init(frame: .zero)
        fill = Palette.selectionTint
        var sentences: [String] = []
        for output in line.outputs { sentences.append(Strings.text(.firstOutput, output.number, output.device)) }
        sentences.append(Strings.text(.firstDefaults))
        text.stringValue = sentences.joined(separator: "  ·  ")
        text.toolTip = text.stringValue
        // Spec 10 §13 — "with Settings ▸ Outputs a click away" (Area 17).
        settings.onPress = { SettingsEntry.open?(.outputs) }
        dismiss.onPress = onDismiss
        for view in [text, settings, dismiss] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let dismissSize = dismiss.fitting
        dismiss.frame = NSRect(x: bounds.width - 14 - dismissSize.width, y: 8, width: dismissSize.width, height: 24)
        let settingsSize = settings.fitting
        settings.frame = NSRect(x: dismiss.frame.minX - 8 - settingsSize.width, y: 8, width: settingsSize.width, height: 24)
        text.frame = NSRect(x: 20, y: 12, width: max(0, settings.frame.minX - 32), height: 16)
    }
}

/// Spec 10 §14, "The last state" — "a banner says "Picked up where the
/// engine stopped, at 09:41. Video started again from the top." It names
/// what didn't come back, and says that timers came back unset ..., with Set
/// Timers Again"; or it says why nothing was put back, and offers "Fire 3
/// Verse 2 again". "Dismissed, it stays away for that run".
@MainActor
final class RestoreLineView: Surface {
    let banner: RestoreBanner
    let text = Kit.content(Kit.label("", .secondary))
    let setTimers = FlatButton(Strings.text(.restoreTimersAgain), style: .plain)
    let fireAgain = FlatButton(style: .plain)
    let dismiss = FlatButton(Strings.text(.firstDismiss), style: .bare)

    init(_ banner: RestoreBanner, model: ShowModel) {
        self.banner = banner
        super.init(frame: .zero)
        fill = Palette.browsingTint
        text.stringValue = StateWording.banner(banner).joined(separator: " ")
        text.maximumNumberOfLines = 3
        text.lineBreakMode = .byWordWrapping
        text.cell?.wraps = true
        text.toolTip = text.stringValue
        let away = model.store.cannotSend
        if case .setAgain = banner.timers {
            setTimers.isEnabled = away == nil
            setTimers.reason = ShowWording.unavailable(away)
            setTimers.onPress = { [weak model] in model?.setTimersAgain() }
        } else {
            setTimers.isHidden = true
        }
        if let fire = banner.fireAgain {
            fireAgain.title = StateWording.fireAgain(fire)
            // "its Make Live and the restore banner's Fire Again (§14) are disabled with "Rename to fire"" (§6).
            fireAgain.isEnabled = away == nil && fire.sending != nil
            fireAgain.reason = fire.refusal.map(ShowWording.refusal) ?? ShowWording.unavailable(away)
            fireAgain.onPress = { [weak model] in model?.fireAgain() }
        } else {
            fireAgain.isHidden = true
        }
        dismiss.onPress = { [weak model] in model?.dismissRestoreBanner() }
        for view in [text, setTimers, fireAgain, dismiss] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Strings.text(.restoreLabel))
        // VoiceOver hears it when it appears.
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var buttonsWidth: CGFloat {
        var width = dismiss.fitting.width + 14
        for button in [setTimers, fireAgain] where !button.isHidden { width += button.fitting.width + 8 }
        return width
    }

    /// The height its words need at a width: the banner grows rather than cut a sentence short.
    func height(width: CGFloat) -> CGFloat {
        let room = max(80, width - 32 - buttonsWidth)
        let needed = ceil(text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 200)).height ?? 16)
        return max(40, needed + 24)
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 14
        for button in [dismiss, fireAgain, setTimers] where !button.isHidden {
            let size = button.fitting
            button.frame = NSRect(x: right - size.width, y: 8, width: size.width, height: 24)
            right -= size.width + 8
        }
        text.frame = NSRect(x: 20, y: 12, width: max(0, right - 26), height: max(16, bounds.height - 24))
    }
}
