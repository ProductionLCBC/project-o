// OAppUI — Spec 11 §4 as corrected 2026-12-07 (Area 26): the media inspector, in the content popover and in
// Defaults… (Spec 10 §6), and Spec 10 §4's trim scrubber.

import AppKit
import OApp
import OCore

/// Spec 10 §4 as corrected 2026-12-07 (Area 26), "Trim scrubber" — "the scrubber's row, track and seek head, 28 points
/// high, spanning the item's whole length ...; an In handle and an Out handle, each a bracket 22 points high, a 3-point
/// bar with 6-point feet turned inward, in the text color, dim while its point is a fallback and red while the pair is
/// broken; the track between them in the text color. A held handle is 26 high, its bar 4 wide, and the head grows on it
/// as on a held head. To VoiceOver, three sliders: the head, In and Out".
@MainActor
final class TrimScrubberView: NSView {
    enum Part: Equatable { case head, `in`, out }

    static let height: CGFloat = 28
    /// Room at either end for the head's circle, so the track's ends are the item's start and end.
    static let inset: CGFloat = 9

    var lengthMs = 0 { didSet { needsDisplay = true } }
    var headMs = 0.0 { didSet { needsDisplay = true } }
    var inMs = 0 { didSet { needsDisplay = true } }
    var outMs = 0 { didSet { needsDisplay = true } }
    var inIsOwn = true { didSet { needsDisplay = true } }
    var outIsOwn = true { didSet { needsDisplay = true } }
    /// Spec 11 §4 as corrected 2026-12-07 (G-108) — "a small mark in the dim color on the scrubber stands where it is".
    var thumbnailMs: Int? { didSet { needsDisplay = true } }
    var isBroken = false { didSet { needsDisplay = true } }
    var isEnabled = true { didSet { needsDisplay = true } }
    /// The part a press holds, until it is let go.
    private(set) var held: Part?
    /// A press or a drag on a part, at a time on the item.
    var onMove: ((Part, Double) -> Void)?
    var onLetGo: (() -> Void)?
    /// A key-down while it has the focus: the inspector's keys (Spec 10 §9, item 6). True when taken.
    var onKey: ((NSEvent) -> Bool)?
    /// VoiceOver's three sliders' words and steps.
    var spoken: (Part) -> String = { _ in "" }
    var stepped: ((Part, Int) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }

    private var trackWidth: CGFloat { max(1, bounds.width - 2 * Self.inset) }
    func x(_ ms: Double) -> CGFloat { Self.inset + CGFloat(lengthMs > 0 ? min(1, max(0, ms / Double(lengthMs))) : 0) * trackWidth }
    func ms(_ x: CGFloat) -> Double { Double((x - Self.inset) / trackWidth) * Double(lengthMs) }

    /// The part a press at `x` takes: a handle within 7 points of it, the nearer one; else the head.
    func part(at x: CGFloat) -> Part {
        let (inX, outX) = (self.x(Double(inMs)), self.x(Double(outMs)))
        let (toIn, toOut) = (abs(x - inX), abs(x - outX))
        if min(toIn, toOut) <= 7 { return toOut < toIn || (toOut == toIn && x >= outX) ? .out : .in }
        return .head
    }

    // MARK: Presses

    func press(at x: CGFloat) {
        guard isEnabled, lengthMs > 0 else { return }
        held = part(at: x)
        onMove?(held ?? .head, ms(x))
        needsDisplay = true
    }

    func drag(to x: CGFloat) {
        guard let held else { return }
        onMove?(held, ms(x))
    }

    func letGo() {
        held = nil
        needsDisplay = true
        onLetGo?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press(at: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseDragged(with event: NSEvent) { drag(to: convert(event.locationInWindow, from: nil).x) }
    override func mouseUp(with event: NSEvent) { letGo() }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        needsDisplay = true
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        needsDisplay = true
        return resigned
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let mid = bounds.height / 2
        let track = NSBezierPath(roundedRect: NSRect(x: Self.inset, y: mid - 2, width: trackWidth, height: 4), xRadius: 2, yRadius: 2)
        (isEnabled ? Palette.strongPressed : Palette.raisedHover).setFill()
        track.fill()
        guard isEnabled, lengthMs > 0 else { return }
        let (inX, outX) = (x(Double(inMs)), x(Double(outMs)))
        if !isBroken, outX > inX {
            Palette.text.setFill()
            NSRect(x: inX, y: mid - 2, width: outX - inX, height: 4).fill()
        }
        for (part, at, own) in [(Part.in, inX, inIsOwn), (Part.out, outX, outIsOwn)] {
            let color = isBroken ? Palette.live : (own ? Palette.text : Palette.dimText)
            color.setFill()
            let isHeld = held == part
            let height: CGFloat = isHeld ? 26 : 22, bar: CGFloat = isHeld ? 4 : 3
            let top = mid - height / 2
            // The bar at the point, its feet turned inward: In's to the right, Out's to the left.
            let barX = part == .in ? at - 1.5 : at - bar + 1.5
            NSRect(x: barX, y: top, width: bar, height: height).fill()
            let footX = part == .in ? barX : barX + bar - 6
            NSRect(x: footX, y: top, width: 6, height: 2.5).fill()
            NSRect(x: footX, y: top + height - 2.5, width: 6, height: 2.5).fill()
        }
        if let thumbnail = thumbnailMs {
            Palette.dimText.setFill()
            let at = x(Double(thumbnail))
            NSBezierPath(roundedRect: NSRect(x: at - 1, y: mid - 9, width: 2, height: 5), xRadius: 1, yRadius: 1).fill()
            NSBezierPath(roundedRect: NSRect(x: at - 1, y: mid + 4, width: 2, height: 5), xRadius: 1, yRadius: 1).fill()
        }
        // The head: a round 14-point head in the text color, 18 while held, ringed in the panel's color.
        let size: CGFloat = held != nil ? 18 : 14
        let head = NSRect(x: x(headMs) - size / 2, y: mid - size / 2, width: size, height: size)
        Palette.panel.setFill()
        NSBezierPath(ovalIn: head.insetBy(dx: -2, dy: -2)).fill()
        Palette.text.setFill()
        NSBezierPath(ovalIn: head).fill()
        if window?.firstResponder === self {
            Palette.selection.setStroke()
            let ring = NSBezierPath(ovalIn: head.insetBy(dx: -4, dy: -4))
            ring.lineWidth = 2 * Look.outlineScale
            ring.stroke()
        }
    }

    // MARK: VoiceOver: three sliders

    private lazy var handles: [Slider] = [Slider(self, .in), Slider(self, .out)]

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { Strings.text(.inspectorHead) }
    override func accessibilityValue() -> Any? { spoken(.head) }
    override func accessibilityPerformIncrement() -> Bool { stepped?(.head, 1); return isEnabled }
    override func accessibilityPerformDecrement() -> Bool { stepped?(.head, -1); return isEnabled }
    override func accessibilityChildren() -> [Any]? { isEnabled ? handles : [] }

    /// In or Out to VoiceOver: a slider with its time, stepping a second (G-102).
    /// VoiceOver asks on the main thread, where the scrubber lives.
    final class Slider: NSAccessibilityElement {
        nonisolated(unsafe) private weak var owner: TrimScrubberView?
        let part: Part
        private let label: String

        @MainActor
        init(_ owner: TrimScrubberView, _ part: Part) {
            self.owner = owner
            self.part = part
            label = Strings.text(part == .in ? .inspectorIn : .inspectorOut)
            super.init()
            setAccessibilityParent(owner)
        }

        override func accessibilityRole() -> NSAccessibility.Role? { .slider }
        override func accessibilityLabel() -> String? { label }
        override func accessibilityValue() -> Any? {
            nonisolated(unsafe) let owner = self.owner
            let part = self.part
            let said: String? = MainActor.assumeIsolated { owner?.spoken(part) }
            return said
        }
        override func accessibilityFrameInParentSpace() -> NSRect {
            nonisolated(unsafe) let owner = self.owner
            let part = self.part
            return MainActor.assumeIsolated {
                guard let owner else { return .zero }
                let at = owner.x(Double(part == .in ? owner.inMs : owner.outMs))
                return NSRect(x: at - 6, y: 0, width: 12, height: owner.bounds.height)
            }
        }
        override func accessibilityPerformIncrement() -> Bool { step(1) }
        override func accessibilityPerformDecrement() -> Bool { step(-1) }

        private func step(_ n: Int) -> Bool {
            nonisolated(unsafe) let owner = self.owner
            let part = self.part
            MainActor.assumeIsolated { owner?.stepped?(part, n) }
            return true
        }
    }
}

/// A time field of the inspector's: Return applies it and saves, Tab applies it and moves on, Escape puts it back.
@MainActor
final class TrimField: ShowField {
    var onTab: (() -> Void)?

    override func textDidEndEditing(_ notification: Notification) {
        let movement = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
        super.textDidEndEditing(notification)
        if movement == .tab || movement == .backtab { onTab?() }
    }
}

/// Spec 11 §4 as corrected 2026-12-07 (Area 26) — "The media inspector ... Top to bottom: The picture ...; The
/// scrubber ...; In and Out, a row each: the field, then Set In or Set Out ... Out's row ends with the length between
/// the points in force; At the end: Loop, a checkbox, on a row headed "At the end", where Area 27's end action will
/// stand." 480 points wide, its rows 12 apart, its controls 8 (Spec 10 §4, Spacing).
@MainActor
final class MediaInspectorView: Surface {
    static let width: CGFloat = 480
    static let pictureHeight: CGFloat = 270
    static let labelWidth: CGFloat = 84
    static let fieldWidth: CGFloat = 96
    static let timeWidth: CGFloat = 52
    static let height: CGFloat = pictureHeight + 4 * (Kit.rowGap + Kit.Height.regular)
    /// Its height: and in Defaults… the Thumbnail row (G-108).
    var wantedHeight: CGFloat { Self.height + (session.inspector.showsThumbnail ? Kit.rowGap + Kit.Height.regular : 0) }
    /// "its reason in red where the length stands for three seconds" (G-97).
    static let refusalSeconds: TimeInterval = 3

    /// The label column: its words and 8 points, at least 84, so the inspector's fields and the panel's rows under it
    /// (Defaults…'s Gain to Drop channel) stand on one line, however long the words of a language are.
    var labelColumn: CGFloat = labelWidth { didSet { needsLayout = true } }

    /// The column that holds every one of `labels` at Spec 10 §4's secondary size, with the inspector's own.
    static func column(for labels: [String]) -> CGFloat {
        let all = labels + [Strings.text(.inspectorIn), Strings.text(.inspectorOut), Strings.text(.inspectorThumbnail), Strings.text(.transportAtEnd)]
        let widest = all.map { Kit.width(of: Kit.label($0, .secondary)) }.max() ?? 0
        return max(labelWidth, ceil(widest) + Kit.controlGap)
    }

    let session: InOutSession
    private let model: ShowModel
    private let machineRoot: URL?
    private let item: MediaItem?

    let picture = NSImageView()
    let posterTag = TagView(Strings.text(.inspectorPoster))
    let missing = TagView(Strings.text(.tagMissing), style: .dashedRed)
    let glyph = Kit.label("", .title, color: Palette.dimText)
    let headTime = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let lengthTime = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let scrubber = TrimScrubberView()
    let inLabel = Kit.label(Strings.text(.inspectorIn), .secondary, color: Palette.dimText)
    let outLabel = Kit.label(Strings.text(.inspectorOut), .secondary, color: Palette.dimText)
    let endLabel = Kit.label(Strings.text(.transportAtEnd), .secondary, color: Palette.dimText)
    let inField = TrimField(kind: .edit)
    let outField = TrimField(kind: .edit)
    let setIn = FlatButton(Strings.text(.inspectorSetIn))
    let setOut = FlatButton(Strings.text(.inspectorSetOut))
    let length = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let loop = KitToggle(Strings.text(.editContentFormLoop))
    /// Spec 11 §4 as corrected 2026-12-07 (G-108 to G-113) — "Thumbnail, in Defaults… alone ...: the field ..., then Set
    /// Thumbnail".
    let thumbnailLabel = Kit.label(Strings.text(.inspectorThumbnail), .secondary, color: Palette.dimText)
    let thumbnailField = TrimField(kind: .edit)
    let setThumbnail = FlatButton(Strings.text(.inspectorSetThumbnail))
    /// Return: Save; Escape: Cancel (the popover's).
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    /// The refusal said now, and until when.
    private(set) var refusal: InOutInspector.Refusal?
    private var refusalUntil: TimeInterval = 0
    private var shownFile: String?

    init(session: InOutSession, model: ShowModel, machineRoot: URL?) {
        self.session = session
        self.model = model
        self.machineRoot = machineRoot
        item = model.store.media.first { $0.id == session.inspector.media.ref }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.backgroundColor = Palette.picture.cgColor
        picture.layer?.cornerRadius = Kit.Corner.small
        picture.setAccessibilityElement(false)
        glyph.alignment = .center
        lengthTime.alignment = .right
        length.alignment = .right
        for field in [inField, outField] {
            Kit.dressField(field, digits: .tabular)
            field.alignment = .right
        }
        inField.setAccessibilityLabel(Strings.text(.inspectorIn))
        outField.setAccessibilityLabel(Strings.text(.inspectorOut))
        loop.setAccessibilityLabel(Strings.text(.editContentFormLoop))
        Kit.dressField(thumbnailField, digits: .tabular)
        thumbnailField.alignment = .right
        thumbnailField.setAccessibilityLabel(Strings.text(.inspectorThumbnail))
        if session.inspector.showsThumbnail {
            for view in [thumbnailLabel, thumbnailField, setThumbnail] as [NSView] { addSubview(view) }
        }
        for view in [picture, glyph, posterTag, missing, headTime, scrubber, lengthTime, inLabel, inField, setIn, outLabel, outField, setOut, length,
                     endLabel, loop] as [NSView] { addSubview(view) }
        wire()
        session.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var inspector: InOutInspector { session.inspector }

    private func wire() {
        scrubber.onMove = { [weak self] part, ms in
            guard let self else { return }
            switch part {
            case .head: self.session.change { $0.moveHead(to: ms); return nil }
            case .in: self.session.change { $0.drag(.in, to: ms); return nil }
            case .out: self.session.change { $0.drag(.out, to: ms); return nil }
            }
        }
        scrubber.onLetGo = { [weak self] in self?.refresh() }
        scrubber.onKey = { [weak self] event in self?.key(event) ?? false }
        scrubber.spoken = { [weak self] part in
            guard let self else { return "" }
            switch part {
            case .head: return TrimClock.text(ms: Int(self.inspector.shownMs.rounded()))
            case .in: return TrimClock.text(ms: self.inspector.inForce)
            case .out: return TrimClock.text(ms: min(self.inspector.outForce, self.inspector.lengthMs ?? 0))
            }
        }
        // VoiceOver's step: a second (G-102).
        scrubber.stepped = { [weak self] part, n in
            guard let self else { return }
            switch part {
            case .head: self.session.change { $0.step(seconds: n); return nil }
            case .in: self.say(self.session.change { $0.drag(.in, to: Double($0.inForce + 1000 * n)); return nil })
            case .out: self.say(self.session.change { $0.drag(.out, to: Double($0.outForce + 1000 * n)); return nil })
            }
        }
        setIn.onPress = { [weak self] in self?.say(self?.session.change { $0.setIn() }) }
        setOut.onPress = { [weak self] in self?.say(self?.session.change { $0.setOut() }) }
        for (field, point) in [(inField, InOutInspector.Point.in), (outField, .out)] {
            let returned = ClosureTarget { [weak self, weak field] in
                guard let self, let field else { return }
                // "Return applies the field's time and saves".
                if self.apply(field, point) { self.onSave?() }
            }
            field.target = returned
            field.action = #selector(ClosureTarget.fire)
            targets.append(returned)
            field.onTab = { [weak self, weak field] in
                guard let self, let field else { return }
                _ = self.apply(field, point)
            }
            field.onEscape = { [weak self] in
                // "Escape puts the field back".
                self?.showFields(force: true)
                self?.window?.makeFirstResponder(self?.scrubber)
            }
        }
        // The Thumbnail row (G-108): Set Thumbnail, and its field as In's and Out's.
        setThumbnail.onPress = { [weak self] in self?.say(self?.session.change { $0.setThumbnail() }) }
        let thumbnailReturned = ClosureTarget { [weak self] in
            guard let self else { return }
            if self.applyThumbnail() { self.onSave?() }
        }
        thumbnailField.target = thumbnailReturned
        thumbnailField.action = #selector(ClosureTarget.fire)
        targets.append(thumbnailReturned)
        thumbnailField.onTab = { [weak self] in _ = self?.applyThumbnail() }
        thumbnailField.onEscape = { [weak self] in
            self?.showFields(force: true)
            self?.window?.makeFirstResponder(self?.scrubber)
        }
        let looped = ClosureTarget { [weak self] in
            guard let self, !self.inspector.loopsByDefault else { return }
            self.session.change { $0.loop = self.loop.state == .on; return nil }
        }
        loop.target = looped
        loop.action = #selector(ClosureTarget.fire)
        targets.append(looped)
    }

    private var targets: [ClosureTarget] = []

    /// Applies what a field holds; false when it was refused.
    @discardableResult
    func apply(_ field: NSTextField, _ point: InOutInspector.Point) -> Bool {
        let refused = session.change { $0.type(point, field.stringValue) }
        say(refused)
        showFields(force: true)
        return refused == nil
    }

    /// Spec 10 §9 as corrected 2026-12-07 — "I and O set In and Out, ⌥I and ⌥O clear them, ← and → (with ⌥ too) move the
    /// head a frame, and ⇧← and ⇧→ a second"; Return saves and Escape cancels, as the popover's.
    func key(_ event: NSEvent) -> Bool {
        guard inspector.isTimed else { return false }
        let flags = event.modifierFlags.intersection([.option, .shift, .control, .command])
        let letter = event.charactersIgnoringModifiers?.lowercased()
        switch event.keyCode {
        case 123, 124:
            guard !flags.contains(.control), !flags.contains(.command) else { return false }
            let n = event.keyCode == 123 ? -1 : 1
            if flags.contains(.shift) { session.change { $0.step(seconds: n); return nil } } else { session.change { $0.step(frames: n); return nil } }
            return true
        case 36, 76:
            guard flags.isEmpty else { return false }
            onSave?()
            return true
        case 53:
            guard flags.isEmpty else { return false }
            onCancel?()
            return true
        default:
            break
        }
        // "in Defaults… T sets the thumbnail frame and ⌥T puts the poster's back" (G-113).
        if letter == "t", flags.isEmpty || flags == [.option], inspector.showsThumbnail {
            if flags == [.option] { session.change { $0.clearThumbnail(); return nil } } else { say(session.change { $0.setThumbnail() }) }
            return true
        }
        guard flags.isEmpty || flags == [.option], letter == "i" || letter == "o" else { return false }
        let point: InOutInspector.Point = letter == "i" ? .in : .out
        if flags == [.option] {
            session.change { $0.clear(point); return nil }
        } else {
            say(session.change { point == .in ? $0.setIn() : $0.setOut() })
        }
        return true
    }

    /// A refusal, "in red where the length stands for three seconds".
    private func say(_ refused: InOutInspector.Refusal?) {
        guard let refused else {
            refusal = nil
            refresh()
            return
        }
        refusal = refused
        refusalUntil = model.now + Self.refusalSeconds
        refresh()
        model.later(Self.refusalSeconds) { [weak self] in
            guard let self, self.model.now >= self.refusalUntil else { return }
            self.refusal = nil
            self.refresh()
        }
    }

    static func words(_ refusal: InOutInspector.Refusal) -> String {
        switch refusal {
        case .inAtOrAfterOut(let out): return Strings.text(.inspectorRefuseInAfterOut, TrimClock.text(ms: out))
        case .outAtOrBeforeIn(let at): return Strings.text(.inspectorRefuseOutBeforeIn, TrimClock.text(ms: at))
        case .pastEnd(let length): return Strings.text(.inspectorRefusePastEnd, TrimClock.text(ms: length))
        case .notATime: return Strings.text(.inspectorRefuseNotATime)
        case .still: return Strings.text(.inspectorStill)
        case .notVideo: return Strings.text(.inspectorNotVideo)
        }
    }

    /// The fields, as the inspector holds the points; a field being typed in is left alone unless `force`.
    private func showFields(force: Bool = false) {
        for (field, value, point) in [(inField, inspector.inMs, InOutInspector.Point.in), (outField, inspector.outMs, .out)] {
            let editing = field.currentEditor() != nil
            if force || !editing { field.stringValue = value.map { TrimClock.text(ms: $0) } ?? "" }
            field.placeholderString = inspector.isTimed ? inspector.placeholder(point) : ""
        }
        if force || thumbnailField.currentEditor() == nil { thumbnailField.stringValue = inspector.thumbnailMs.map { TrimClock.text(ms: $0) } ?? "" }
        thumbnailField.placeholderString = inspector.takesThumbnail ? inspector.thumbnailPlaceholder : ""
    }

    /// Applies what the Thumbnail field holds; false when it was refused.
    @discardableResult
    func applyThumbnail() -> Bool {
        let refused = session.change { $0.type(thumbnail: thumbnailField.stringValue) }
        say(refused)
        showFields(force: true)
        return refused == nil
    }

    /// Takes what the session holds, into the views that are there.
    func refresh() {
        let inspector = self.inspector
        let timed = inspector.isTimed
        // The picture: the engine's last, else the pool tile; audio its glyph; a missing item the missing overlay.
        if item?.isMissing == true {
            picture.image = nil
        } else if let file = session.picture?.file ?? (inspector.kind == .audio ? nil : item?.tile), file != shownFile, let root = machineRoot {
            shownFile = file
            let shown = PictureStore.shared.picture(at: root.appendingPathComponent(file)) { [weak self] image in
                guard let self, self.shownFile == file else { return }
                self.picture.image = image
            }
            // "a new frame replaces the last only once it is read, so the picture never blanks".
            if let shown { picture.image = shown }
        }
        missing.isHidden = item?.isMissing != true
        glyph.isHidden = inspector.kind != .audio
        glyph.stringValue = inspector.kind == .audio ? "♪" : ""
        posterTag.isHidden = !inspector.posterStoodIn
        headTime.stringValue = timed && inspector.hasLength ? TrimClock.text(ms: Int(inspector.shownMs.rounded())) : "–:––"
        lengthTime.stringValue = inspector.lengthMs.map { TrimClock.text(ms: $0) } ?? "–:––"
        for label in [headTime, lengthTime] { label.textColor = timed && inspector.hasLength ? Palette.dimText : Palette.faintText }
        scrubber.isEnabled = timed && inspector.hasLength
        scrubber.lengthMs = inspector.lengthMs ?? 0
        scrubber.headMs = inspector.shownMs
        scrubber.inMs = inspector.inForce
        scrubber.outMs = min(inspector.outForce, inspector.lengthMs ?? inspector.outForce)
        scrubber.inIsOwn = inspector.purpose == .defaults || inspector.inMs != nil
        scrubber.outIsOwn = inspector.purpose == .defaults || inspector.outMs != nil
        scrubber.isBroken = inspector.isBroken
        scrubber.thumbnailMs = inspector.scrubberThumbnailMs
        showFields()
        // The Thumbnail row: "only a video has one".
        let thumbnailReason = inspector.takesThumbnail ? nil : Strings.text(.inspectorNotVideo)
        thumbnailField.isEnabled = inspector.takesThumbnail
        thumbnailField.toolTip = thumbnailReason
        if setThumbnail.isEnabled != inspector.takesThumbnail { setThumbnail.isEnabled = inspector.takesThumbnail }
        setThumbnail.reason = thumbnailReason
        setThumbnail.toolTip = inspector.takesThumbnail ? "\(Strings.text(.inspectorSetThumbnail)) (T)" : thumbnailReason
        let stillReason = timed ? nil : Strings.text(.inspectorStill)
        for field in [inField, outField] {
            field.isEnabled = timed
            field.toolTip = stillReason
            field.layer?.borderColor = (inspector.isBroken ? Palette.live : Palette.hairlineStrong).cgColor
        }
        for button in [setIn, setOut] {
            if button.isEnabled != timed { button.isEnabled = timed }
            button.reason = stillReason
        }
        setIn.toolTip = timed ? "\(Strings.text(.inspectorSetIn)) (I)" : stillReason
        setOut.toolTip = timed ? "\(Strings.text(.inspectorSetOut)) (O)" : stillReason
        loop.state = inspector.showsLoop ? .on : .off
        loop.isEnabled = timed && !inspector.loopsByDefault
        loop.toolTip = !timed ? stillReason : (inspector.loopsByDefault ? Strings.text(.inspectorLoopsByDefault) : nil)
        loop.setAccessibilityHelp(loop.toolTip)
        // Out's row ends with the length, or a refusal's reason in red, or "In is after Out".
        if let refusal {
            length.attributedStringValue = NSAttributedString(string: Self.words(refusal), attributes: [.foregroundColor: Palette.liveText, .font: AppFonts.font(.secondary)])
        } else if inspector.isBroken {
            length.attributedStringValue = NSAttributedString(string: Strings.text(.inspectorBroken), attributes: [.foregroundColor: Palette.liveText, .font: AppFonts.font(.secondary)])
        } else if timed {
            let words = NSMutableAttributedString(string: Strings.text(.inspectorLength) + " ", attributes: [.foregroundColor: Palette.dimText, .font: AppFonts.font(.secondary)])
            let value = inspector.hasLength || inspector.outMs != nil ? TrimClock.text(ms: inspector.lengthBetween) : "–:––"
            words.append(NSAttributedString(string: value, attributes: [.foregroundColor: Palette.text, .font: AppFonts.font(.body, digits: .tabular)]))
            length.attributedStringValue = words
        } else {
            length.stringValue = ""
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = Self.width, row = Kit.Height.regular, gap = Kit.controlGap
        picture.frame = NSRect(x: 0, y: 0, width: w, height: Self.pictureHeight)
        glyph.frame = NSRect(x: 0, y: Self.pictureHeight / 2 - 14, width: w, height: 28)
        let posterWidth = posterTag.fitting.width
        posterTag.frame = NSRect(x: 8, y: 8, width: posterWidth, height: Kit.Height.tag)
        let missingWidth = missing.fitting.width
        missing.frame = NSRect(x: (w - missingWidth) / 2, y: (Self.pictureHeight - Kit.Height.tag) / 2, width: missingWidth, height: Kit.Height.tag)
        var y = Self.pictureHeight + Kit.rowGap
        headTime.frame = NSRect(x: 0, y: y + (row - 16) / 2, width: Self.timeWidth, height: 16)
        lengthTime.frame = NSRect(x: w - Self.timeWidth, y: y + (row - 16) / 2, width: Self.timeWidth, height: 16)
        let trackX = Self.timeWidth + gap - TrimScrubberView.inset
        scrubber.frame = NSRect(x: trackX, y: y, width: w - 2 * trackX, height: TrimScrubberView.height)
        y += row + Kit.rowGap
        let buttonX = labelColumn + Self.fieldWidth + gap
        for (label, field, button) in [(inLabel, inField, setIn), (outLabel, outField, setOut)] {
            label.frame = NSRect(x: 0, y: y + (row - 16) / 2, width: labelColumn - gap, height: 16)
            field.frame = NSRect(x: labelColumn, y: y, width: Self.fieldWidth, height: row)
            button.frame = NSRect(x: buttonX, y: y, width: max(72, button.fitting.width), height: row)
            if label === outLabel {
                let x = button.frame.maxX + Kit.rowGap
                length.frame = NSRect(x: x, y: y + (row - 17) / 2, width: w - x, height: 17)
            }
            y += row + Kit.rowGap
        }
        if inspector.showsThumbnail {
            thumbnailLabel.frame = NSRect(x: 0, y: y + (row - 16) / 2, width: labelColumn - gap, height: 16)
            thumbnailField.frame = NSRect(x: labelColumn, y: y, width: Self.fieldWidth, height: row)
            setThumbnail.frame = NSRect(x: buttonX, y: y, width: max(72, setThumbnail.fitting.width), height: row)
            y += row + Kit.rowGap
        }
        endLabel.frame = NSRect(x: 0, y: y + (row - 16) / 2, width: labelColumn - gap, height: 16)
        loop.frame = NSRect(x: labelColumn, y: y + (row - 18) / 2, width: max(60, loop.fittingSize.width), height: 18)
    }

    override var isFlipped: Bool { true }
}
