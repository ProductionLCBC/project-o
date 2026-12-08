// OCore — Spec 1 §6 and §7, the end action a media write or a pool item names (Area 27).

/// Spec 1 §6 as corrected 2026-12-08 (Area 27) — "`end` is an end action other than the loop, `{"action": "hold" |
/// "clear", "transition": {"ref", "ms"}, "offsetMs"}`, `transition` and `offsetMs` only with `clear` and each, `ms` too,
/// left out when it falls back (Spec 3 §4); a write has `loop` or `end`, never both, `loop` staying the loop so an older
/// app still loops". Spec 1 §7 — an item's `defaults.end` is "the same object a media write's `end` is".
///
/// `transition` is none for the fallback (Spec 3 §4: the item's, else the channel's transition at the clear's start) and
/// `offsetMs` none for the clear's transition's length (Spec 4 §6). Unknown keys survive a round trip, the transition
/// object's too.
public struct EndAction: Codable, Equatable, Sendable {
    /// Spec 1 §6 — `"action": "hold" | "clear"`: the loop is `loop`, never an `end`.
    public enum Action: String, Codable, Equatable, Sendable {
        case hold
        case clear

        /// The instance's end behavior this action starts as (Spec 3 §4).
        public var endBehavior: EndBehavior { self == .hold ? .hold : .clear }
    }

    public var action: Action
    public var transition: TransitionSetting?
    public var offsetMs: Int?
    public var extra: [String: JSONValue]
    /// The transition object's unknown keys (Spec 1 §8).
    public var transitionExtra: [String: JSONValue]

    public init(action: Action, transition: TransitionSetting? = nil, offsetMs: Int? = nil,
                extra: [String: JSONValue] = [:], transitionExtra: [String: JSONValue] = [:]) {
        self.action = action
        self.transition = transition
        self.offsetMs = offsetMs
        self.extra = extra
        self.transitionExtra = transitionExtra
    }

    /// Spec 1 §6 — "`transition` and `offsetMs` only with `clear`": a hold that names either is a bad value (Spec 2 §8,
    /// Spec 8 §5).
    public var isWellFormed: Bool { action == .clear || (transition == nil && offsetMs == nil) }

    private enum CodingKeys: String, CodingKey, CaseIterable { case action, transition, offsetMs }

    /// Spec 1 §6 — the transition object, `{ref, ms}`, with its unknown keys.
    private struct TransitionObject: Codable {
        var ref: Int
        var ms: Int?
        var extra: [String: JSONValue]

        init(ref: Int, ms: Int?, extra: [String: JSONValue]) {
            self.ref = ref
            self.ms = ms
            self.extra = extra
        }

        private enum CodingKeys: String, CodingKey, CaseIterable { case ref, ms }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ref = try c.decode(Int.self, forKey: .ref)
            ms = try c.decodeIfPresent(Int.self, forKey: .ms)
            extra = try decoder.unknownKeys(besides: CodingKeys.known)
        }

        func encode(to encoder: Encoder) throws {
            try encoder.encode(unknownKeys: extra)
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ref, forKey: .ref)
            try c.encodeIfPresent(ms, forKey: .ms)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(Action.self, forKey: .action)
        let t = try c.decodeIfPresent(TransitionObject.self, forKey: .transition)
        transition = t.map { TransitionSetting(ref: $0.ref, ms: $0.ms) }
        transitionExtra = t?.extra ?? [:]
        offsetMs = try c.decodeIfPresent(Int.self, forKey: .offsetMs)
        extra = try decoder.unknownKeys(besides: CodingKeys.known)
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        if let transition {
            try c.encode(TransitionObject(ref: transition.ref, ms: transition.ms, extra: transitionExtra), forKey: .transition)
        }
        try c.encodeIfPresent(offsetMs, forKey: .offsetMs)
    }
}
