// OCore — Spec 3 §4, write semantics and the channel verbs.

extension Fold {
    // MARK: - Transition selection

    /// Spec 3 §4 — "The effect's transition is, in order: the write's `once`
    /// rider, else the channel's current transition attribute (tracked or
    /// default). A `cut` emits a transition effect with zero duration."
    /// A `track` rider has already become the attribute by the time the
    /// effect is built, so any rider wins here.
    ///
    /// Spec 1 §8 — a reference to a transition that does not exist degrades to
    /// "the channel default transition", as that transition is defined (its own
    /// duration, not the rider's); when the channel default is missing too, to
    /// a zero-second cut (Adam, Area 2 review), which Spec 3 §4 defines as the
    /// zero-duration effect. The ref carried is the one that plays, or the one
    /// the cue asked for when nothing does.
    func selectTransition(rider: TransitionRider?, attribute: Tracked<TransitionSetting>, channel number: Int) -> (ref: Int, ms: Int) {
        let setting = rider.map { TransitionSetting(ref: $0.ref, ms: $0.ms) } ?? attribute.value
        if let object = context.library.transition(setting.ref) {
            return (setting.ref, max(0, setting.ms ?? object.ms))
        }
        let fallback = defaults(for: number).transition
        if let object = context.library.transition(fallback) {
            return (fallback, max(0, object.ms))
        }
        return (setting.ref, 0)
    }

    /// Spec 3 §4 — "The same order applies to the audio transition." A missing
    /// audio transition degrades the same way: the channel's default audio
    /// transition as defined, else a zero-second cut with no offset.
    func selectAudioTransition(rider: TransitionRider?, attribute: Tracked<TransitionSetting>, channel number: Int) -> (ref: Int, ms: Int, offsetMs: Int) {
        let setting = rider.map { TransitionSetting(ref: $0.ref, ms: $0.ms) } ?? attribute.value
        if let object = context.library.audioTransition(setting.ref) {
            return (setting.ref, max(0, setting.ms ?? object.ms), object.offsetMs)
        }
        let fallback = defaults(for: number).audioTransition
        if let object = context.library.audioTransition(fallback) {
            return (fallback, max(0, object.ms), object.offsetMs)
        }
        return (setting.ref, 0, 0)
    }

    /// Spec 4 §11 as corrected 2026-11-27 — "The offset applies only when the channel's outgoing or incoming content
    /// has sound": the delay a J cut puts before the picture's transition, from the pool entries the two resolve to.
    func pictureDelayMs(audioOffsetMs: Int, from: ContentInstance, to: ContentInstance) -> Int {
        guard audioOffsetMs < 0 else { return 0 }
        func hasSound(_ instance: ContentInstance) -> Bool {
            guard let ref = instance.media?.ref else { return false }
            return MediaResolver.resolve(ref, library: context.library, machine: context.machine)?.entry.hasAudio ?? false
        }
        return hasSound(from) || hasSound(to) ? -audioOffsetMs : 0
    }

    // MARK: - Decoder budget

    /// Spec 3 §4 — "Each media write counts against the channel's cap: the
    /// incoming instance plus any outgoing instance still mid-transition. ...
    /// A write that would exceed the cap drops the oldest outgoing instance
    /// and emits `steppedOn` with the dropped ref."
    ///
    /// Reading of the spec: only media instances enter `outgoing`, but any
    /// write over media records it; a same-ref restart keeps its decoder and
    /// adds nothing; a cut records an outgoing instance that ends on the
    /// landing frame, which is why row 14's second write still sees B.
    mutating func replaceContent(of channel: inout ChannelState, number: Int, with to: ContentInstance,
                                 transitionMs: Int, restart: Bool) -> [String] {
        channel.outgoing.removeAll { $0.endsAtFrame <= frame }
        if let current = channel.content.media, !restart {
            channel.outgoing.append(OutgoingInstance(instance: current,
                                                     endsAtFrame: frame + context.rate.frames(forMs: transitionMs)))
        }
        var stepped: [String] = []
        if to.media != nil {
            let cap = max(1, context.library.channel(number)?.decoderCap ?? context.machine.decoderCapDefault)
            while 1 + channel.outgoing.count > cap, !channel.outgoing.isEmpty {
                stepped.append(channel.outgoing.removeFirst().instance.ref)
            }
        }
        channel.content = to
        return stepped
    }

    // MARK: - Write

    /// Spec 3 §4 — "A write replaces the channel's content instance, applies
    /// its riders, and emits a `transition` effect that tells the engine what
    /// to animate between." Per kind: media restarts on the same ref; identical
    /// text is a `noop`; the same slide with a new build is a `build` effect;
    /// the same input is a `noop`; `empty` is the clear.
    ///
    /// Reading of the spec: an identical-content write still applies its
    /// riders (§9 row 5 writes `text "y"` over `y` with `grade 6 once`), so
    /// only a write that changes nothing at all is a `noop`.
    ///
    /// Spec 3 §4 (corrected by Spec 6 §10) — "If the fields and the
    /// provenance are identical to the current ones, the result is `noop`: no
    /// state change, no transition. Identical fields from another cue or list
    /// update the provenance alone, with no transition (Spec 6 §5)." That
    /// update is an `applied` effect: state changed, nothing to animate.
    mutating func write(_ number: Int, _ write: ChannelWrite, command: Command, source: CommandSource) -> Bool {
        guard var channel = state.channels[number] else { return false }
        if isBlocked(channel, source: source) {
            effects.append(.blocked(channel: number, command: command))
            return true
        }
        let current = channel.content
        var newContent: ContentInstance?
        var restart = false
        var buildChange: (from: Int?, to: Int?)?
        var provenanceOnly = false

        switch write.content {
        case .media(let m):
            // Spec 3 §4 — Media: "`startedAtFrame` set to the frame the write
            // lands on, `transport: playing`, and `inMs`, `outMs`, `loop`,
            // `gainOverride`, `syncOffsetMs` taken from the content expression,
            // falling back to the pool item's defaults, then to none.
            // `endBehavior` starts as `loop` when the expression says loop,
            // otherwise `hold`." As Spec 8 corrected it, the defaults are "of
            // the pool item the ref resolves to (Spec 8 §2)": through both
            // indexes' `replaced` maps, then the machine index first (Spec 1
            // §7). The expression's `loop` can ask for a loop, not refuse the
            // pool's (`end hold` does that).
            //
            // Spec 3 §4 as corrected 2026-12-08 — "The end action is the expression's own, `loop`, `end hold` or
            // `end clear` (Spec 2 §2), else the pool item's, `defaults.loop` and else `defaults.end` (Spec 1 §7),
            // else `hold`. ... `loop` is true when it is Loop. A Clear's settings fall back part by part".
            let found = context.media(m.ref)
            let pool = found.entry?.defaults
            let end = Self.endAction(write: m, item: pool)
            restart = current.media?.ref == m.ref
            newContent = .media(MediaInstance(
                ref: m.ref, inMs: m.inMs ?? pool?.trimInMs, outMs: m.outMs ?? pool?.trimOutMs, loop: end.behavior == .loop,
                gainOverride: m.gain ?? pool?.gain, syncOffsetMs: m.syncOffsetMs ?? pool?.syncOffsetMs,
                startedAtFrame: frame, transport: .playing,
                endBehavior: end.behavior, endTransition: end.transition, endOffsetMs: end.offsetMs, missing: found.missing))
        case .text(let fields):
            // Spec 3 §4 — Text: "If the fields and the provenance are identical
            // to the current ones, the result is `noop` ... Identical fields
            // from another cue or list update the provenance alone, with no
            // transition. Fields not written are absent."
            if case .text(let t) = current, t.fields == fields {
                newContent = nil
                provenanceOnly = channel.provenance != provenance(source)
            } else {
                newContent = .text(TextInstance(fields: fields))
            }
        case .slide(let ref, let build):
            // Spec 3 §4 — Slide: "`build` from the rider or the slide's final
            // state. The same slide ref with a different build changes only
            // `build` and emits a `build` effect; the same slide and build is a `noop`."
            let target = write.riders.build ?? build
            if let s = current.slide, s.ref == ref {
                if s.build != target {
                    buildChange = (s.build, target)
                    var updated = s
                    updated.build = target
                    channel.content = .slide(updated)
                }
            } else {
                newContent = .slide(SlideInstance(ref: ref, build: target, missing: context.media(ref).missing))
            }
        case .input(let input):
            // Spec 3 §4 — Input: "writing the same input is a `noop`."
            if case .input(let i) = current, i.input == input {
                newContent = nil
            } else {
                newContent = .input(InputInstance(input: input))
            }
        case .empty:
            newContent = current.isEmpty ? nil : .empty
        }

        var acted = false
        let contentChanged = newContent != nil

        // Riders first, so a `track` rider is the attribute the effect uses.
        var riderEffectsStart = effects.count
        if applyRiders(write.riders, to: &channel, number: number, contentChanged: contentChanged) {
            acted = true
        }
        let riderEffects = Array(effects[riderEffectsStart...])
        effects.removeSubrange(riderEffectsStart...)
        riderEffectsStart = effects.count

        if let to = newContent {
            let transition = selectTransition(rider: write.riders.transition, attribute: channel.attributes.transition, channel: number)
            let audio = selectAudioTransition(rider: write.riders.audioTransition, attribute: channel.attributes.audioTransition, channel: number)
            // Spec 3 §4 as corrected 2026-11-27 — the outgoing ends "after the delay a J cut puts before the
            // picture's transition".
            let delay = pictureDelayMs(audioOffsetMs: audio.offsetMs, from: current, to: to)
            let stepped = replaceContent(of: &channel, number: number, with: to, transitionMs: transition.ms + delay, restart: restart)
            channel.provenance = provenance(source)
            effects.append(.transition(TransitionEffect(
                channel: number, from: current, to: to, transition: transition.ref, ms: transition.ms,
                audioTransition: audio.ref, audioMs: audio.ms, audioOffsetMs: audio.offsetMs, restart: restart, pictureDelayMs: delay)))
            for ref in stepped {
                effects.append(.steppedOn(channel: number, dropped: ref))
            }
            acted = true
        } else if let change = buildChange {
            channel.provenance = provenance(source)
            effects.append(.build(channel: number, from: change.from, to: change.to))
            acted = true
        } else if provenanceOnly {
            // Spec 6 §5 — "Song B's copyright slide therefore never shows song
            // A's title just because their fields match."
            channel.provenance = provenance(source)
            effects.append(.applied(command))
            acted = true
        }
        effects.append(contentsOf: riderEffects)

        state.channels[number] = channel
        return acted
    }

    /// Spec 3 §4 as corrected 2026-12-08 — a media write's end action: the expression's own, else the pool item's
    /// `defaults.loop`, else its `defaults.end`, else `hold`; a Clear's transition and offset each fall back on their
    /// own (G-123), the expression's, else the item's, else none.
    static func endAction(write m: MediaContent, item pool: MediaDefaults?)
        -> (behavior: EndBehavior, transition: TransitionSetting?, offsetMs: Int?) {
        let behavior: EndBehavior
        if m.loop {
            behavior = .loop
        } else if let own = m.end {
            behavior = own.action.endBehavior
        } else if pool?.loop == true {
            behavior = .loop
        } else if let item = pool?.end {
            behavior = item.action.endBehavior
        } else {
            behavior = .hold
        }
        // The item's settings stand behind the write's only when the item's own end is a Clear: a Hold's are
        // refused by validation and never written (Spec 2 §8, Spec 8 §5).
        let item = pool?.end?.action == .clear ? pool?.end : nil
        let own = m.end?.action == .clear ? m.end : nil
        return (behavior, own?.transition ?? item?.transition, own?.offsetMs ?? item?.offsetMs)
    }

    // MARK: - Clear and reset

    /// Spec 3 §3 rule 5 — "`channel N clear` writes `empty` and leaves every
    /// attribute as it was ... The clear itself dissolves to transparent using
    /// the channel's current transition attribute."
    ///
    /// As corrected 2026-12-08 for Area 27 — "or with a transition of its own: `channel N clear transition R
    /// [DURATION]` uses that transition, at that length or its own, for this clear alone, and changes no attribute,
    /// `once` values included; its sound goes with the channel's audio transition". A transition of its own that is
    /// missing degrades to the channel's transition attribute (Spec 1 §8).
    mutating func clear(_ number: Int, transition own: TransitionSetting? = nil, command: Command, source: CommandSource) -> Bool {
        guard var channel = state.channels[number] else { return false }
        if isBlocked(channel, source: source) {
            effects.append(.blocked(channel: number, command: command))
            return true
        }
        let current = channel.content
        guard !current.isEmpty else { return false }
        let rider = own.flatMap { t in
            context.library.transition(t.ref) == nil ? nil : TransitionRider(ref: t.ref, ms: t.ms, scope: .once)
        }
        let transition = selectTransition(rider: rider, attribute: channel.attributes.transition, channel: number)
        let audio = selectAudioTransition(rider: nil, attribute: channel.attributes.audioTransition, channel: number)
        let delay = pictureDelayMs(audioOffsetMs: audio.offsetMs, from: current, to: .empty)
        _ = replaceContent(of: &channel, number: number, with: .empty, transitionMs: transition.ms + delay, restart: false)
        channel.provenance = provenance(source)
        state.channels[number] = channel
        effects.append(.transition(TransitionEffect(
            channel: number, from: current, to: .empty, transition: transition.ref, ms: transition.ms,
            audioTransition: audio.ref, audioMs: audio.ms, audioOffsetMs: audio.offsetMs, pictureDelayMs: delay)))
        return true
    }

    /// Spec 3 §3 rule 6 — "`channel N reset` resets one channel's attributes
    /// and leaves its content."
    mutating func reset(_ number: Int) -> Bool {
        resetAttributes(of: number)
    }

    /// Spec 3 §3 rule 6 — "`system clearall` writes `empty` to every channel
    /// and resets every tracked attribute to default." The clear uses each
    /// channel's current transition, then the attributes reset. Lock does not
    /// apply (Spec 2 §3, passes).
    mutating func clearAll(command: Command) {
        var acted = false
        for number in state.channels.keys.sorted() {
            if clear(number, command: command, source: CommandSource(kind: .engine)) { acted = true }
            if resetAttributes(of: number) { acted = true }
        }
        if !acted { effects.append(.noop(command)) }
    }

    // MARK: - Attribute writes without content

    /// Spec 3 §4 — "Attribute writes without content (`channel N grade 5`,
    /// `channel N gain -6`, `channel N transition 2 500`) change only the
    /// attribute, with origin `tracked`, and emit an `attribute` effect. A
    /// grade change carries an optional duration." With the attribute's
    /// tracking switch off the write is `once` (§3 rule 7).
    mutating func attributeWrite(_ number: Int, _ value: AttributeValue, ms: Int?, command: Command, source: CommandSource) -> Bool {
        guard var channel = state.channels[number] else { return false }
        if isBlocked(channel, source: source) {
            effects.append(.blocked(channel: number, command: command))
            return true
        }
        let tracking = context.machine.tracking
        var riders = Riders()
        let attribute: ChannelAttribute
        switch value {
        case .grade(let ref):
            riders.grade = GradeRider(ref: ref, ms: ms, scope: effectiveScope(.track, trackingOn: tracking.grade))
            attribute = .grade
        case .transition(let setting):
            riders.transition = TransitionRider(ref: setting.ref, ms: setting.ms, scope: effectiveScope(.track, trackingOn: tracking.transition))
            attribute = .transition
        case .audioTransition(let setting):
            riders.audioTransition = TransitionRider(ref: setting.ref, ms: setting.ms, scope: effectiveScope(.track, trackingOn: tracking.audioTransition))
            attribute = .audioTransition
        case .gain(let db):
            riders.gain = GainRider(db: db, scope: effectiveScope(.track, trackingOn: tracking.gain))
            attribute = .gain
        case .chase(let on):
            riders.chase = on ? ChaseRider(scope: effectiveScope(.track, trackingOn: tracking.chase)) : nil
            attribute = .chase
        }
        let before = channel.attributes
        let effectsBefore = effects.count
        let changed = applyRiders(riders, to: &channel, number: number, contentChanged: false)
        guard changed else { return false }
        state.channels[number] = channel
        if effects.count == effectsBefore {
            // The value is unchanged but its origin is now tracked (or once):
            // Spec 3 §3's "redundant" write. Still an attribute write, so
            // still an `attribute` effect with old equal to new.
            let value = current(attribute, in: before)
            effects.append(.attribute(channel: number, attribute: attribute, old: value, new: value, ms: ms))
        }
        return true
    }

    /// The current value of one attribute, as an `AttributeValue`.
    func current(_ attribute: ChannelAttribute, in attributes: ChannelAttributes) -> AttributeValue {
        switch attribute {
        case .grade: return .grade(attributes.grade.value)
        case .transition: return .transition(attributes.transition.value)
        case .audioTransition: return .audioTransition(attributes.audioTransition.value)
        case .gain: return .gain(attributes.gain.value)
        case .chase: return .chase(attributes.chase.value)
        }
    }

    // MARK: - Transport, end behavior, lock, freeze, build

    /// Spec 3 §4 — "`play`, `pause` and `stop` change `transport`; `stop` also
    /// resets the playhead by setting `startedAtFrame` to the landing frame
    /// and `transport: stopped`. These are `noop` on non-media content."
    mutating func transport(_ number: Int, _ mode: TransportMode, command: Command) -> Bool {
        guard var channel = state.channels[number], var media = channel.content.media else { return false }
        switch mode {
        case .play: media.transport = .playing
        case .pause: media.transport = .paused
        case .stop:
            media.transport = .stopped
            media.startedAtFrame = frame
        }
        guard channel.content != .media(media) else { return false }
        channel.content = .media(media)
        state.channels[number] = channel
        effects.append(.applied(command))
        return true
    }

    /// Spec 3 §4 as corrected 2026-11-30 — "`seek DURATION` moves the engine's playhead to that position past the
    /// in-point ... it emits a `seek` effect with the position and changes nothing in the state but a `stopped`
    /// transport, which becomes `paused` so the frame sought shows ... `seek` is also `noop` on missing media and on a
    /// still."
    mutating func seek(_ number: Int, ms: Int) -> Bool {
        guard var channel = state.channels[number], var media = channel.content.media, !media.missing else { return false }
        if MediaResolver.resolve(media.ref, library: context.library, machine: context.machine)?.entry.kind == .image { return false }
        if media.transport == .stopped {
            media.transport = .paused
            channel.content = .media(media)
            state.channels[number] = channel
        }
        effects.append(.seek(channel: number, ms: max(0, ms)))
        return true
    }

    /// Spec 3 §4 as corrected 2026-12-08 — "`end loop | hold | clear [transition R [DURATION]] [offset DURATION]`
    /// sets the end action: `end clear` sets `endBehavior` to `clear` and the clear's settings whole, `endTransition`
    /// and `endOffsetMs` to what it names and to none where it names nothing, so the command means the same whatever
    /// came before; `end loop` and `end hold` set `endBehavior` and keep the clear's settings. Each is `applied`, or
    /// `noop` when it changes nothing. ... These are `noop` on non-media content."
    mutating func endBehavior(_ number: Int, _ mode: EndBehavior, transition: TransitionSetting?, offsetMs: Int?,
                              command: Command) -> Bool {
        guard var channel = state.channels[number], var media = channel.content.media else { return false }
        let before = media
        media.endBehavior = mode
        if mode == .clear {
            media.endTransition = transition
            media.endOffsetMs = offsetMs
        }
        guard media != before else { return false }
        channel.content = .media(media)
        state.channels[number] = channel
        effects.append(.applied(command))
        return true
    }

    /// Spec 3 §3 rule 9 — "Lock is not tracked. It is operator state, set only
    /// by `channel N lock` and `unlock`." Spec 3 §8 — "`channel N lock` and
    /// `unlock` are themselves never blocked."
    mutating func lock(_ number: Int, _ locked: Bool, command: Command) -> Bool {
        guard var channel = state.channels[number] else { return false }
        channel.lock = locked
        state.channels[number] = channel
        effects.append(.applied(command))
        return true
    }

    /// Spec 2 §3 — `channel N freeze on`, `off`: "Live sources only (v1.5)".
    /// Sets `frozen` on an input instance; `noop` on anything else.
    mutating func freeze(_ number: Int, _ switchState: SwitchState, command: Command) -> Bool {
        guard var channel = state.channels[number], case .input(var input) = channel.content else { return false }
        let frozen: Bool
        switch switchState {
        case .on: frozen = true
        case .off: frozen = false
        case .toggle: frozen = !input.frozen
        }
        guard frozen != input.frozen else { return false }
        input.frozen = frozen
        channel.content = .input(input)
        state.channels[number] = channel
        effects.append(.applied(command))
        return true
    }

    /// Spec 3 §3 rule 8 — "A `build` rider or `channel N build K` changes the
    /// build index of the current slide; it has no meaning for other content
    /// kinds and is ignored with a `noop` effect."
    mutating func build(_ number: Int, _ build: Int, command: Command) -> Bool {
        guard var channel = state.channels[number], var slide = channel.content.slide, slide.build != build else { return false }
        let from = slide.build
        slide.build = build
        channel.content = .slide(slide)
        state.channels[number] = channel
        effects.append(.build(channel: number, from: from, to: build))
        return true
    }
}
