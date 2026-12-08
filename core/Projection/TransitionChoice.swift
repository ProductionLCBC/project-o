// OCore — Spec 3 §4's transition selection and Spec 4 §6's end-action clear, as pure functions the projection and the
// engine share, so the clear the engine starts early is the clear the projection then runs.

/// Spec 3 §4 — the transition a change plays, after the rider-or-attribute choice, with Spec 1 §8's degrade.
public enum TransitionChoice {
    /// Spec 1 §8 — "a reference to a transition that does not exist degrades to the channel default transition", as
    /// that transition is defined (its own duration, not the rider's); when the channel default is missing too, to a
    /// zero-second cut. The ref carried is the one that plays, or the one asked for when nothing does.
    public static func picture(_ setting: TransitionSetting, channel number: Int, library: Library) -> (ref: Int, ms: Int) {
        if let object = library.transition(setting.ref) {
            return (setting.ref, max(0, setting.ms ?? object.ms))
        }
        let fallback = library.channel(number)?.defaults.transition ?? ChannelDefaults().transition
        if let object = library.transition(fallback) {
            return (fallback, max(0, object.ms))
        }
        return (setting.ref, 0)
    }

    /// Spec 3 §4 — "The same order applies to the audio transition": the channel's default audio transition as
    /// defined, else a zero-second cut with no offset.
    public static func audio(_ setting: TransitionSetting, channel number: Int, library: Library) -> (ref: Int, ms: Int, offsetMs: Int) {
        if let object = library.audioTransition(setting.ref) {
            return (setting.ref, max(0, setting.ms ?? object.ms), object.offsetMs)
        }
        let fallback = library.channel(number)?.defaults.audioTransition ?? ChannelDefaults().audioTransition
        if let object = library.audioTransition(fallback) {
            return (fallback, max(0, object.ms), object.offsetMs)
        }
        return (setting.ref, 0, 0)
    }

    /// Spec 4 §11 as corrected 2026-11-27 — "The offset applies only when the channel's outgoing or incoming content
    /// has sound": the delay a J cut puts before the picture's transition.
    public static func pictureDelayMs(audioOffsetMs: Int, from: ContentInstance, to: ContentInstance, library: Library,
                                      machine: Machine) -> Int {
        guard audioOffsetMs < 0 else { return 0 }
        func hasSound(_ instance: ContentInstance) -> Bool {
            guard let ref = instance.media?.ref else { return false }
            return MediaResolver.resolve(ref, library: library, machine: machine)?.entry.hasAudio ?? false
        }
        return hasSound(from) || hasSound(to) ? -audioOffsetMs : 0
    }

    /// Spec 3 §3 rule 5 as corrected 2026-12-08 — a clear's own transition, when it exists; one that doesn't degrades
    /// to the channel's transition attribute (Spec 1 §8: "for an end action's transition the channel's transition at
    /// the clear's start").
    public static func clearSetting(own: TransitionSetting?, attribute: TransitionSetting, library: Library) -> TransitionSetting {
        guard let own, library.transition(own.ref) != nil else { return attribute }
        return own
    }
}

/// Spec 4 §6 as corrected 2026-12-08 (Area 27), End of media — "A Clear starts at the out-point in force less its
/// offset, never before the in-point. ... the offset is the instance's `endOffsetMs`, else the length of the clear's
/// transition. The clear's transition is the instance's `endTransition`, else the channel's transition attribute at
/// the start, each at its own length unless it names one. ... When the clip has sound and the channel's audio
/// transition starts the picture's transition after the trigger (a J cut, §11), the start comes that much earlier, so
/// the picture still finishes on the last frame (G-121)."
public struct EndClear: Equatable, Sendable {
    /// The transition the clear plays and its length.
    public var transition: Int
    public var ms: Int
    /// How long before the out-point the clear starts: the offset, and a J cut's delay with it.
    public var leadMs: Int
    /// The transition the engine's `channel N clear` names: the instance's own when it exists, else none, the
    /// channel's (a missing one would be refused by validation, Spec 2 §8).
    public var own: TransitionSetting?

    public init(transition: Int, ms: Int, leadMs: Int, own: TransitionSetting?) {
        self.transition = transition
        self.ms = ms
        self.leadMs = leadMs
        self.own = own
    }

    /// The clear a media instance's end action starts on channel `number`, as the state stands now; nil when its end
    /// action isn't Clear or the channel is unknown.
    public static func of(_ instance: MediaInstance, channel number: Int, in state: ShowState, library: Library,
                          machine: Machine) -> EndClear? {
        guard instance.endBehavior == .clear else { return nil }
        return wouldBe(instance, channel: number, in: state, library: library, machine: machine)
    }

    /// Spec 10 §3 as corrected 2026-12-08 — the clear the instance's settings give, whatever its end action: where it
    /// "starts, or would start were Clear its end action". Nil when the channel is unknown.
    public static func wouldBe(_ instance: MediaInstance, channel number: Int, in state: ShowState, library: Library,
                               machine: Machine) -> EndClear? {
        guard let channel = state.channels[number] else { return nil }
        let own = instance.endTransition.flatMap { library.transition($0.ref) == nil ? nil : $0 }
        let setting = TransitionChoice.clearSetting(own: own, attribute: channel.attributes.transition.value, library: library)
        let picture = TransitionChoice.picture(setting, channel: number, library: library)
        let audio = TransitionChoice.audio(channel.attributes.audioTransition.value, channel: number, library: library)
        let delay = TransitionChoice.pictureDelayMs(audioOffsetMs: audio.offsetMs, from: .media(instance), to: .empty,
                                                    library: library, machine: machine)
        let offset = max(0, instance.endOffsetMs ?? picture.ms)
        return EndClear(transition: picture.ref, ms: picture.ms, leadMs: offset + delay, own: own)
    }

    /// The media time the clear starts at: the out-point less the lead, never before the in-point.
    public func startMs(inMs: Double, outMs: Double) -> Double {
        max(inMs, outMs - Double(leadMs))
    }
}
