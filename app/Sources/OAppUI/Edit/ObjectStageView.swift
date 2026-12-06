// OAppUI — Spec 11 §9 as corrected 2026-11-25 (G-37): the Objects page's stage, the rest of the workspace's width given
// to the selected object's preview: a grade beside the item without it, a transition played, an audio transition's
// lanes, a text style's sample, a macro's commands.

import AppKit
import OApp
import OCore

/// Spec 11 §9 — "gives the rest of its width to the object's preview, the stage".
@MainActor
final class ObjectStageView: NSView {
    private let model: ShowModel
    weak var host: ShowWindowView? { didSet { commands.host = host } }
    var machineRoot: URL?
    let heading = Kit.heading("")
    // The pickers over the pictures: a grade's item, or a transition's two.
    let firstName = Kit.label("", .secondary, color: Palette.dimText)
    /// "it opens the media chooser" (Spec 11 §2, G-42): the item's name, and a press opens it.
    let firstPicker = FlatButton("", style: .plain)
    let secondName = Kit.label(Strings.text(.editObjectTo), .secondary, color: Palette.dimText)
    let secondPicker = FlatButton("", style: .plain)
    // Grades: "the item through the grade beside the same item without it".
    let graded = NSImageView()
    let ungraded = NSImageView()
    let gradedCaption = Kit.label("", .small, color: Palette.dimText)
    let ungradedCaption = Kit.label(Strings.text(.editObjectPreviewUngraded), .small, color: Palette.dimText)
    let note = Kit.label("", .secondary, color: Palette.dimText)
    // Transitions: "Play, a loop switch and a scrub bar over the easing curve"; a grade's video (G-43): Play, the loop
    // switch and a scrub bar over the item's length, with the time.
    let player = TransitionPlayerView()
    let play = FlatButton(Strings.text(.editObjectPlay), style: .plain)
    /// Spec 10 §4's checkbox (Area 22: it was the system's).
    let loop = KitToggle(Strings.text(.editObjectLoop))
    let curve = EasingCurveView()
    /// Spec 11 §9 as corrected for Area 22 — the stage's scrubber, Spec 10 §4's: under a grade's video, under the
    /// transition's curve (spanning exactly its width) and under the audio transition's lanes. One shows at a time.
    let scrub = ScrubberView()
    /// The time played, at the scrubber's left, and the whole, at its right: Spec 10 §4's "times at secondary size, dim,
    /// in tabular digits"; a grade's video's as a clock.
    let time = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    let length = Kit.label("", .secondary, color: Palette.dimText, digits: .tabular)
    // Audio transitions: the lanes.
    let lanes = AudioLanesView()
    // Text styles: the sample.
    let sampleField = EditField()
    let sample = StyleSampleView()
    // Macros: the commands.
    let commands: MacroCommandsView
    /// While playing: when the run started, on the system's clock.
    private(set) var startedAt: TimeInterval?
    /// What moves a run: the window's display tick (Spec 11 §13, Area 22 — "while playing they move on the window's
    /// display tick, not a timer").
    private var link: CADisplayLink?
    private var shown: [ObjectIdentifier: String] = [:]
    /// Before and after a transition, the stage holds each picture this long, so the change reads.
    static let holdMs = 500.0
    /// The arrow keys' step on the stage's scrubber: a tenth of a second over a transition's curve or the lanes (their
    /// durations are typed to a tenth, Spec 11 §9), a second along a grade's video.
    static let stepMs = 100
    static let videoStepMs = 1000
    /// The columns either side of the scrubber, which hold its times, and the lanes' names beside the lanes.
    static let side: CGFloat = 64

    override var isFlipped: Bool { true }

    init(model: ShowModel) {
        self.model = model
        commands = MacroCommandsView(model: model)
        super.init(frame: .zero)
        for picker in [firstPicker, secondPicker] {
            picker.textSize = .secondary
            picker.leading = true
            picker.chevron = true
        }
        firstPicker.onPress = { [weak self] in self?.choose(first: true) }
        secondPicker.onPress = { [weak self] in self?.choose(first: false) }
        firstPicker.setAccessibilityLabel(Strings.text(.editObjectPreviewItem))
        secondPicker.setAccessibilityLabel(Strings.text(.editObjectTo))
        for image in [graded, ungraded] {
            image.imageScaling = .scaleProportionallyUpOrDown
            image.setAccessibilityElement(false)
            // The picture's ground, so its place reads before the engine has drawn it; corners as every picture's.
            image.wantsLayer = true
            image.layer?.backgroundColor = Palette.picture.cgColor
            image.layer?.borderColor = Palette.hairline.cgColor
            image.layer?.borderWidth = 1
            image.layer?.cornerRadius = Kit.Corner.small
            image.layer?.masksToBounds = true
        }
        for caption in [gradedCaption, ungradedCaption, note] { caption.alignment = .center }
        note.maximumNumberOfLines = 2
        play.onPress = { [weak self] in self?.togglePlay() }
        loop.onToggle = { [weak model] on in
            // A transition's loop is read as it plays; a grade's video's is the model's.
            if model?.editing.selectedGrade != nil { model?.editing.setGradeLoop(on) }
        }
        scrub.setAccessibilityLabel(Strings.text(.editObjectPosition))
        scrub.onHold = { [weak self] ms in if let ms { self?.seek(toMs: ms) } }
        scrub.onSeek = { [weak self] ms in self?.seek(toMs: ms) }
        time.alignment = .right
        length.alignment = .left
        curve.onScrub = { [weak self] t in
            guard let self, let transition = model.editing.selectedTransition else { return }
            seek(toMs: Int((t * Double(transition.ms)).rounded()))
        }
        sampleField.setAccessibilityLabel(Strings.text(.editObjectSample))
        sampleField.placeholderString = Strings.text(.editObjectSample)
        sampleField.onCommit = { [weak model] text in model?.editing.setStyleSample(text) }
        curve.caption.alignment = .right
        // Two lines where a language's words are longer than the room beside Play and Loop.
        curve.caption.maximumNumberOfLines = 2
        curve.caption.lineBreakMode = .byWordWrapping
        curve.caption.cell?.wraps = true
        for view in [heading, firstName, firstPicker, secondName, secondPicker, graded, ungraded, gradedCaption, ungradedCaption, note, player, play,
                     loop, curve.caption, curve, scrub, time, length, lanes, sampleField, sample, commands] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The chooser for a grade's item, or a transition's first or second (whose black is its first tile).
    func chooser(first: Bool) -> (PromptView, MediaPickerView)? {
        let editing = model.editing
        if editing.selectedGrade != nil {
            return MediaChooser.panel(model: model, machineRoot: machineRoot, selected: editing.gradeMedia, kinds: [.video, .image]) { [weak model] id in
                if let id { model?.editing.setGradeMedia(id) }
            }
        }
        guard editing.selectedTransition != nil else { return nil }
        let media = editing.transitionMedia
        return MediaChooser.panel(model: model, machineRoot: machineRoot, selected: first ? media.from : media.to, kinds: [.video, .image],
                                  extra: Strings.text(.editObjectBlack)) { [weak model] id in
            if first { model?.editing.setTransitionMedia(from: id) } else { model?.editing.setTransitionMedia(to: id) }
        }
    }

    private func choose(first: Bool) {
        guard let (panel, _) = chooser(first: first) else { return }
        host?.present(panel, at: first ? firstPicker : secondPicker)
    }

    /// An item's name, or black.
    private func named(_ id: String?) -> String {
        id.flatMap { id in model.store.media.first { $0.id == id } }.map { MediaPool.name(of: $0.entry) } ?? Strings.text(.editObjectBlack)
    }

    /// An engine picture in an image view, read again only when its file changes.
    private func show(_ picture: PreviewPicture, in view: NSImageView) -> NSImage? {
        let key = ObjectIdentifier(view)
        guard picture.file != shown[key] else { return view.image }
        shown[key] = picture.file
        guard let file = picture.file, let root = machineRoot else {
            view.image = nil
            return nil
        }
        view.image = PictureStore.shared.picture(at: root.appendingPathComponent(file)) { [weak self, weak view] image in
            view?.image = image
            self?.refresh()
        }
        return view.image
    }

    /// A transition's or an audio transition's time, "0.4 s".
    private static func seconds(_ ms: Int) -> String { SecondsText.text(ms: ms) + " s" }

    /// The scrubber over a span, its head where it stands, its times either side, and what VoiceOver says of it.
    private func setScrubber(positionMs: Int, durationMs: Int, video: Bool) {
        scrub.reachesEnd = !video
        scrub.stepMs = video ? Self.videoStepMs : Self.stepMs
        scrub.spokenValue = video
            ? { position, duration in Strings.text(.transportPosition, TimeText.clock(ms: position), TimeText.clock(ms: duration)) }
            : { position, duration in Strings.text(.transportPosition, ObjectStageView.seconds(position), ObjectStageView.seconds(duration)) }
        scrub.set(positionMs: positionMs, durationMs: durationMs)
        showTimes()
    }

    /// The scrubber's times: what is played, or held under the head, and the whole.
    private func showTimes() {
        let video = model.editing.selectedGrade != nil
        let played = scrub.shownMs
        let text = video ? TimeText.clock(ms: played) : Self.seconds(played)
        if time.stringValue != text { time.stringValue = text }
        let whole = video ? TimeText.clock(ms: scrub.durationMs) : Self.seconds(scrub.durationMs)
        if length.stringValue != whole { length.stringValue = whole }
    }

    // MARK: - Showing the model

    func refresh() {
        let editing = model.editing
        let all: [NSView] = [firstName, firstPicker, secondName, secondPicker, graded, ungraded, gradedCaption, ungradedCaption, note, player, play,
                             loop, curve.caption, curve, scrub, time, length, lanes, sampleField, sample, commands]
        // What shows this time; each view is shown or hidden only when that changes, since hiding a field that has the
        // keys takes them from it (the sample's text lost its selection at every redraw, Adam, 2026-11-26).
        var showing: [NSView] = []
        defer {
            for view in all {
                let hidden = !showing.contains { $0 === view }
                if view.isHidden != hidden { view.isHidden = hidden }
            }
        }
        heading.isHidden = editing.selectedObject == nil
        let choices = editing.gradeMediaChoices
        if let grade = editing.selectedGrade {
            Kit.setHeading(heading, Strings.text(.editPreview))
            if choices.isEmpty {
                note.stringValue = Strings.text(.editObjectPreviewNoMedia)
                showing.append(note)
            } else {
                firstName.stringValue = Strings.text(.editObjectPreviewItem)
                firstPicker.title = named(editing.gradeMedia)
                gradedCaption.stringValue = Strings.text(.editObjectPreviewGraded, grade.number)
                showing += [firstName, firstPicker, graded, ungraded, gradedCaption, ungradedCaption]
                _ = show(editing.objectState.graded, in: graded)
                _ = show(editing.objectState.ungraded, in: ungraded)
                // G-43 — "For a video it has Play, a loop switch and a scrub bar over the item's length".
                if let videoMs = editing.gradeVideoMs {
                    showing += [play, loop, scrub, time, length]
                    setScrubber(positionMs: editing.objectState.gradeTimeMs, durationMs: videoMs, video: true)
                    loop.state = editing.objectState.gradeLoop ? .on : .off
                }
            }
            stop()
        } else if let transition = editing.selectedTransition {
            Kit.setHeading(heading, Strings.text(.editPreview))
            let media = editing.transitionMedia
            firstName.stringValue = Strings.text(.editObjectFrom)
            firstPicker.title = named(media.from)
            secondPicker.title = named(media.to)
            showing += [firstName, firstPicker, secondName, secondPicker, player, play, loop, curve.caption, curve, scrub, time, length]
            player.from = show(editing.objectState.fromPicture, in: player.fromView)
            player.to = show(editing.objectState.toPicture, in: player.toView)
            player.color = transition.color.map(FormColor.ns) ?? Palette.picture
            curve.show(easing: transition.easing, ms: transition.ms)
            if startedAt == nil { setProgress(curve.playhead ?? 0) }
        } else if let audio = editing.selectedAudioTransition {
            Kit.setHeading(heading, Strings.text(.editPreview))
            lanes.transition = audio
            curve.caption.stringValue = lanes.accessibilityLabel() ?? ""
            showing += [lanes, play, loop, curve.caption, scrub, time, length]
            let span = lanes.span
            let at = lanes.playhead.map { Int(($0 - span.lowerBound).rounded()) } ?? 0
            setScrubber(positionMs: at, durationMs: Int((span.upperBound - span.lowerBound).rounded()), video: false)
        } else if let style = editing.selectedTextStyle {
            Kit.setHeading(heading, Strings.text(.editPreview))
            sampleField.show(editing.objectState.styleSample ?? "", placeholder: editing.styleSampleText, subject: AnyHashable("style-\(style.number)"))
            sample.values = style.values
            sample.text = editing.styleSampleText
            sample.stackSize = editing.canvasSize
            showing += [sampleField, sample]
            stop()
        } else if editing.selectedMacro != nil {
            Kit.setHeading(heading, Strings.text(.editObjectMacroHeading))
            showing.append(commands)
            commands.refresh()
            stop()
        } else {
            stop()
        }
        let playing = editing.selectedGrade != nil ? editing.isGradePlaying : startedAt != nil
        play.title = Strings.text(playing ? .editObjectStop : .editObjectPlay)
        needsLayout = true
    }

    // MARK: - Playing (Spec 11 §9, "Play, a loop switch and a scrub bar")

    /// Whether a transition's or an audio transition's run is under way.
    var isPlaying: Bool { startedAt != nil }
    /// Whether the window's display tick is moving a run.
    var movesOnDisplayTick: Bool { link != nil }

    /// The length of one run: the hold, the change, the hold.
    private var runMs: Double {
        let editing = model.editing
        if let transition = editing.selectedTransition { return Self.holdMs * 2 + Double(transition.ms) }
        if editing.selectedAudioTransition != nil { return lanes.span.upperBound - lanes.span.lowerBound }
        return 0
    }

    private func togglePlay() {
        // G-43 — a grade's video is played by the model, as fast as its pictures come.
        let editing = model.editing
        if editing.selectedGrade != nil {
            if editing.isGradePlaying { editing.stopGrade() } else { editing.playGrade() }
            return
        }
        if startedAt != nil {
            stop()
        } else {
            startedAt = ProcessInfo.processInfo.systemUptime
            let tick = displayLink(target: self, selector: #selector(step(_:)))
            tick.add(to: .main, forMode: .common)
            link = tick
        }
        play.title = Strings.text(startedAt == nil ? .editObjectPlay : .editObjectStop)
    }

    @objc private func step(_ link: CADisplayLink) { tick() }

    func stop() {
        link?.invalidate()
        link = nil
        startedAt = nil
        if model.editing.selectedAudioTransition == nil { lanes.playhead = nil }
        play.title = Strings.text(.editObjectPlay)
    }

    /// One step of a run: where it is at `now`, on the system's clock.
    func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let startedAt else { return }
        let total = max(1, runMs)
        var elapsed = (now - startedAt) * 1000
        if elapsed > total {
            guard loop.state == .on else {
                show(elapsed: total)
                return stop()
            }
            elapsed = elapsed.truncatingRemainder(dividingBy: total)
        }
        show(elapsed: elapsed)
    }

    /// The stage at a time into the run.
    func show(elapsed: Double) {
        let editing = model.editing
        if let transition = editing.selectedTransition {
            let t = transition.ms > 0 ? (elapsed - Self.holdMs) / Double(transition.ms) : (elapsed >= Self.holdMs ? 1 : 0)
            setProgress(min(1, max(0, t)))
        } else if editing.selectedAudioTransition != nil {
            let span = lanes.span
            let at = min(span.upperBound - span.lowerBound, max(0, elapsed))
            lanes.playhead = span.lowerBound + at
            setScrubber(positionMs: Int(at.rounded()), durationMs: Int((span.upperBound - span.lowerBound).rounded()), video: false)
        }
    }

    private func setProgress(_ t: Double) {
        guard let transition = model.editing.selectedTransition else { return }
        curve.playhead = t
        player.mix = TransitionMix.weights(transition.type, easing: transition.easing, at: t)
        setScrubber(positionMs: Int((t * Double(transition.ms)).rounded()), durationMs: transition.ms, video: false)
    }

    /// Spec 11 §9 — a click, a drag or a key on the scrubber: the run stops and the head goes there; for a grade's
    /// video, "stopped, both pictures are of the scrub bar's time".
    func seek(toMs ms: Int) {
        let editing = model.editing
        // The scrubber's head goes there too, when the seek came from the curve: one place for the head.
        scrub.set(positionMs: ms, durationMs: scrub.durationMs)
        if editing.selectedGrade != nil {
            editing.scrubGrade(toMs: ms)
            showTimes()
            return
        }
        if startedAt != nil { stop() }
        if let transition = editing.selectedTransition {
            let t = transition.ms > 0 ? min(1, max(0, Double(ms) / Double(transition.ms))) : 1
            curve.playhead = t
            player.mix = TransitionMix.weights(transition.type, easing: transition.easing, at: t)
        } else if editing.selectedAudioTransition != nil {
            lanes.playhead = lanes.span.lowerBound + Double(ms)
        }
        showTimes()
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        guard bounds.width > 120 else { return }
        let pad = Kit.Space.large
        let gap = Kit.Space.small
        let inner = max(0, bounds.width - 2 * pad)
        heading.frame = NSRect(x: pad, y: 14, width: inner, height: 14)
        var y: CGFloat = 36
        let regular = Kit.Height.regular
        // The pickers' row.
        if !firstPicker.isHidden {
            let nameWidth = Kit.width(of: firstName) + 6
            firstName.frame = NSRect(x: pad, y: y + (regular - 16) / 2, width: nameWidth, height: 16)
            let pickerWidth = min(280, (inner - nameWidth * 2 - 24) / (secondPicker.isHidden ? 1 : 2))
            firstPicker.frame = NSRect(x: pad + nameWidth, y: y, width: pickerWidth, height: regular)
            if !secondPicker.isHidden {
                let x = firstPicker.frame.maxX + 16
                let secondWidth = Kit.width(of: secondName) + 6
                secondName.frame = NSRect(x: x, y: y + (regular - 16) / 2, width: secondWidth, height: 16)
                secondPicker.frame = NSRect(x: x + secondWidth, y: y, width: pickerWidth, height: regular)
            }
            y += regular + Kit.Space.regular
        }
        // The scrubber's column, between its two times; the curve and the lanes' plot share it (Spec 11 §9: "spanning
        // exactly the curve's width").
        let column = NSRect(x: pad + Self.side + gap, y: 0, width: max(40, inner - 2 * (Self.side + gap)), height: 0)
        func controls(at top: CGFloat) {
            let playWidth = max(80, play.fitting.width + 8)
            play.frame = NSRect(x: pad, y: top, width: playWidth, height: regular)
            let loopSize = loop.fittingSize
            loop.frame = NSRect(x: play.frame.maxX + Kit.Space.regular, y: top + (regular - loopSize.height) / 2, width: loopSize.width, height: loopSize.height)
            let left = loop.frame.maxX + Kit.Space.regular
            let width = max(0, pad + inner - left)
            let lines: CGFloat = Kit.width(of: curve.caption) <= width ? 16 : 32
            curve.caption.frame = NSRect(x: left, y: top + (regular - lines) / 2, width: width, height: lines)
        }
        func scrubber(at top: CGFloat) {
            scrub.frame = NSRect(x: column.minX, y: top, width: column.width, height: ScrubberView.height)
            let line = top + (ScrubberView.height - 16) / 2
            time.frame = NSRect(x: pad, y: line, width: Self.side, height: 16)
            length.frame = NSRect(x: column.maxX + gap, y: line, width: Self.side, height: 16)
        }
        let room = max(0, bounds.height - y - pad)
        if !graded.isHidden {
            // Two pictures side by side, each 16 by 9, a caption under each; for a video, its controls and scrubber under them.
            let below: CGFloat = scrub.isHidden ? 0 : Kit.Space.regular + regular + Kit.Space.small + ScrubberView.height
            let half = (inner - 12) / 2
            let height = min(half * 9 / 16, max(0, room - 22 - below))
            graded.frame = NSRect(x: pad, y: y, width: half, height: height)
            ungraded.frame = NSRect(x: pad + half + 12, y: y, width: half, height: height)
            gradedCaption.frame = NSRect(x: graded.frame.minX, y: graded.frame.maxY + 4, width: half, height: 15)
            ungradedCaption.frame = NSRect(x: ungraded.frame.minX, y: ungraded.frame.maxY + 4, width: half, height: 15)
            if !scrub.isHidden {
                let row = gradedCaption.frame.maxY + Kit.Space.regular
                controls(at: row)
                scrubber(at: row + regular + Kit.Space.small)
            }
            let scale = window?.backingScaleFactor ?? 2
            if half > 0 { model.editing.gradeWidth(Int((half * scale).rounded())) }
        }
        if !player.isHidden {
            // The picture as large as fits over the controls, the curve and its scrubber.
            let below: CGFloat = regular + Kit.Space.regular + 110 + ScrubberView.height
            let height = min(inner * 9 / 16, max(60, room - below))
            let width = height * 16 / 9
            player.frame = NSRect(x: pad + (inner - width) / 2, y: y, width: width, height: height)
            let scale = window?.backingScaleFactor ?? 2
            model.editing.gradeWidth(Int((width * scale).rounded()))
            y = player.frame.maxY + Kit.Space.regular
            controls(at: y)
            y += regular + Kit.Space.regular
            let curveHeight = min(150, max(60, bounds.height - y - pad - ScrubberView.height))
            curve.frame = NSRect(x: column.minX, y: y, width: column.width, height: curveHeight)
            scrubber(at: curve.frame.maxY + Kit.Space.tight)
        }
        if !lanes.isHidden {
            controls(at: y)
            y += regular + Kit.Space.regular
            let lanesHeight = min(320, max(120, bounds.height - y - pad - ScrubberView.height))
            lanes.frame = NSRect(x: pad, y: y, width: inner, height: lanesHeight)
            // The lanes' plot in the scrubber's column, their names in the column beside it.
            lanes.plotMargins = (left: column.minX - pad + ScrubberView.inset, right: pad + inner - column.maxX + ScrubberView.inset)
            scrubber(at: lanes.frame.maxY + Kit.Space.tight)
        }
        if !sample.isHidden {
            sampleField.frame = NSRect(x: pad, y: y, width: min(inner, 520), height: regular)
            y += regular + Kit.Space.small
            let roomLeft = max(0, bounds.height - y - pad)
            let aspect = CGFloat(sample.stackSize.width) / CGFloat(max(1, sample.stackSize.height))
            let height = min(inner / aspect, roomLeft)
            sample.frame = NSRect(x: pad + (inner - height * aspect) / 2, y: y, width: height * aspect, height: height)
        }
        if !commands.isHidden {
            commands.frame = NSRect(x: pad, y: y - 2, width: inner, height: max(commands.wantedHeight, bounds.height - y - pad))
        }
        if !note.isHidden { note.frame = NSRect(x: pad, y: bounds.height / 2 - 18, width: inner, height: 36) }
    }
}

/// Spec 11 §9 — a transition played on the stage: the two engine pictures mixed "as Spec 4 §7 says the channel pass does",
/// by the weights `TransitionMix` gives, over black.
@MainActor
final class TransitionPlayerView: NSView {
    /// Hold the pictures as the engine drew them; the player draws them mixed.
    let fromView = NSImageView()
    let toView = NSImageView()
    var from: NSImage? { didSet { needsDisplay = true } }
    var to: NSImage? { didSet { needsDisplay = true } }
    var color = Palette.picture { didSet { needsDisplay = true } }
    var mix: (outgoing: Double, color: Double, incoming: Double) = (1, 0, 0) { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(Strings.text(.editPreview))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        // Spec 10 §4 — the picture's ground, and "the same corners in both modes" for a picture (Area 22).
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Palette.picture.setFill()
        bounds.fill()
        // Each part added over black by its weight, so the three make the frame.
        func draw(_ image: NSImage?, _ weight: Double) {
            guard let image, weight > 0 else { return }
            image.draw(in: bounds, from: .zero, operation: .plusLighter, fraction: CGFloat(weight), respectFlipped: true, hints: nil)
        }
        draw(from, mix.outgoing)
        if mix.color > 0 {
            let c = Palette.components(of: color)
            Palette.content(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha * mix.color).setFill()
            bounds.fill(using: .plusLighter)
        }
        draw(to, mix.incoming)
        NSGraphicsContext.restoreGraphicsState()
        Palette.hairline.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Kit.Corner.small, yRadius: Kit.Corner.small).stroke()
    }
}

/// Spec 11 §9 — "The stage draws the outgoing and incoming gains over time on two lanes, with the trigger and the
/// picture's cut marked, as Spec 4 §11 applies them, and Play runs a playhead across them." As corrected for Area 22:
/// "The playhead is Spec 10 §4's scrubber under the lanes, its head running through both as on the transition's curve
/// ... The lanes are drawn neutral."
@MainActor
final class AudioLanesView: NSView {
    var transition: AudioTransition? { didSet { needsDisplay = true; refreshSpoken() } }
    /// Where the playhead is, in ms from the trigger; nil before a run or a press.
    var playhead: Double? { didSet { if playhead != oldValue { needsDisplay = true } } }
    /// How far in from the view's edges the plot runs: the stage sets it so the plot spans the scrubber's track.
    var plotMargins: (left: CGFloat, right: CGFloat) = (92, 8) {
        didSet { if plotMargins != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func refreshSpoken() {
        guard let t = transition else { return }
        setAccessibilityLabel(Strings.text(.editObjectPreviewCurve, EditModeWording.audioTransitionType(t.type), SecondsText.text(ms: t.ms) + " s"))
    }

    /// The time the lanes show, in ms from the trigger: a little before it to a little after the last change.
    var span: ClosedRange<Double> {
        guard let t = transition else { return 0...1000 }
        let starts = AudioFade.starts(t)
        let end = Double(max(starts.sound + t.ms, starts.picture))
        let margin = max(200, end * 0.15)
        return -margin...(end + margin)
    }

    /// Where the gains are drawn: the two lanes and the gap between them.
    var plotFrame: NSRect {
        NSRect(x: plotMargins.left, y: 8, width: max(0, bounds.width - plotMargins.left - plotMargins.right), height: max(0, bounds.height - 30))
    }

    private func x(_ ms: Double, in plot: NSRect) -> CGFloat {
        let span = self.span
        return plot.minX + plot.width * CGFloat((ms - span.lowerBound) / (span.upperBound - span.lowerBound))
    }

    /// Where the playhead's line stands, in the view; nil without one.
    var headX: CGFloat? { playhead.map { x($0, in: plotFrame) } }

    override func draw(_ dirtyRect: NSRect) {
        guard let t = transition, bounds.width > 40 else { return }
        let plot = plotFrame
        let span = self.span
        let laneHeight = (plot.height - 12) / 2
        let lanes = [(Strings.text(.editObjectLaneOut), plot.minY), (Strings.text(.editObjectLaneIn), plot.minY + laneHeight + 12)]
        let attributes: [NSAttributedString.Key: Any] = [.font: AppFonts.font(.small), .foregroundColor: Palette.dimText]
        var rects: [NSRect] = []
        for (index, (name, top)) in lanes.enumerated() {
            let lane = NSRect(x: plot.minX, y: top, width: plot.width, height: laneHeight)
            rects.append(lane)
            Palette.well.setFill()
            NSBezierPath(roundedRect: lane, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small).fill()
            (name as NSString).draw(at: NSPoint(x: 0, y: lane.midY - 7), withAttributes: attributes)
            let path = NSBezierPath()
            let steps = 160
            for step in 0...steps {
                let ms = span.lowerBound + (span.upperBound - span.lowerBound) * Double(step) / Double(steps)
                let gains = AudioFade.gains(t, at: ms)
                let gain = index == 0 ? gains.outgoing : gains.incoming
                let point = NSPoint(x: x(ms, in: plot), y: lane.maxY - 3 - (lane.height - 6) * CGFloat(gain))
                if step == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            path.lineWidth = 2
            // Neutral: the outgoing dim, the incoming in the text color (Area 22's mockup).
            (index == 0 ? Palette.dimText : Palette.text).setStroke()
            path.stroke()
        }
        // The trigger and the picture's change, dashed and dim: red and amber keep their meanings.
        let starts = AudioFade.starts(t)
        var marks = [(0.0, Strings.text(.editObjectTrigger))]
        // A J cut moves the picture's change after the trigger.
        if starts.picture > 0 { marks.append((Double(starts.picture), Strings.text(.editObjectPicture))) }
        for (ms, word) in marks {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: x(ms, in: plot), y: plot.minY))
            line.line(to: NSPoint(x: x(ms, in: plot), y: plot.maxY))
            line.setLineDash([3, 3], count: 2, phase: 0)
            Palette.dimText.setStroke()
            line.stroke()
            let label = NSAttributedString(string: word, attributes: [.font: AppFonts.font(.small), .foregroundColor: Palette.dimText])
            label.draw(at: NSPoint(x: x(ms, in: plot) + 3, y: plot.maxY + 4))
        }
        if let playhead, let headX {
            // The head's line through both lanes, in the text color, a dot where it crosses each gain.
            Palette.text.setFill()
            NSRect(x: headX.rounded() - 0.75, y: plot.minY, width: 1.5, height: plot.height).fill()
            let gains = AudioFade.gains(t, at: playhead)
            for (lane, gain) in zip(rects, [gains.outgoing, gains.incoming]) {
                let y = lane.maxY - 3 - (lane.height - 6) * CGFloat(gain)
                NSBezierPath(ovalIn: NSRect(x: headX - 4, y: y - 4, width: 8, height: 8)).fill()
            }
        }
    }
}

/// Spec 11 §9 — "The stage draws a sample in the style on the shape of the thumbnail stack": the app's drawing with the
/// same fonts, an approximation of the engine's raster, scaled from the stack's size to the stage.
@MainActor
final class StyleSampleView: NSView {
    var values: TextStyleValues? { didSet { needsDisplay = true } }
    var text = "" { didSet { needsDisplay = true; setAccessibilityLabel(text) } }
    var stackSize: (width: Int, height: Int) = (1920, 1080) { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The sample as attributed text at a scale from the stack's pixels to the view's points.
    func attributed(scale: CGFloat) -> NSAttributedString? {
        guard let v = values else { return nil }
        let points = v.size.unit == .percent ? CGFloat(v.size.value) / 100 * CGFloat(stackSize.height) : CGFloat(v.size.value)
        let size = max(1, points * scale)
        // The style's face at its weight on a variable face's 'wght' axis; the system's where the Mac lacks the face.
        let face = AppFonts.content(name: v.font, points: size) ?? AppFonts.content(AppFonts.font(.body), points: size)
        let font = AppFonts.content(face, wght: v.weight)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = [TextAlignment.left: NSTextAlignment.left, .center: .center, .right: .right][v.alignment] ?? .center
        paragraph.lineHeightMultiple = CGFloat(v.lineSpacing)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: FormColor.ns(v.color), .paragraphStyle: paragraph,
                                                         .kern: CGFloat(v.letterSpacing) * scale]
        if v.outline.width > 0, v.outline.color.a > 0 {
            attributes[.strokeColor] = FormColor.ns(v.outline.color)
            attributes[.strokeWidth] = -CGFloat(v.outline.width) * scale / size * 100
        }
        if v.shadow.color.a > 0 {
            let shadow = NSShadow()
            shadow.shadowColor = FormColor.ns(v.shadow.color)
            shadow.shadowOffset = NSSize(width: CGFloat(v.shadow.x) * scale, height: -CGFloat(v.shadow.y) * scale)
            shadow.shadowBlurRadius = CGFloat(v.shadow.blur) * scale
            attributes[.shadow] = shadow
        }
        return NSAttributedString(string: v.allCaps ? text.uppercased() : text, attributes: attributes)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The picture's ground, with a picture's corners (Spec 10 §4).
        Palette.picture.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Kit.Corner.small, yRadius: Kit.Corner.small).fill()
        Palette.hairline.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Kit.Corner.small, yRadius: Kit.Corner.small).stroke()
        let scale = bounds.height / CGFloat(max(1, stackSize.height))
        guard let values, let string = attributed(scale: scale) else { return }
        let box = bounds.insetBy(dx: bounds.width * 0.05, dy: bounds.height * 0.05)
        let needed = string.boundingRect(with: NSSize(width: box.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let height = min(box.height, ceil(needed.height))
        let y: CGFloat
        switch values.verticalAlignment {
        case .top: y = box.minY
        case .center: y = box.midY - height / 2
        case .bottom: y = box.maxY - height
        }
        string.draw(with: NSRect(x: box.minX, y: y, width: box.width, height: height), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
