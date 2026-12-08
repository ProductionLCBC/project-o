// OApp — Spec 10 §7 as corrected 2026-12-08 (Area 27): the Transport tab's clear line and the form it opens, as values.

import Foundation
import OCore

/// Spec 10 §7 as corrected 2026-12-08 (Area 27) — "The clear's line ...: under the segmented control, a row with no
/// label, a button drawn as a pop-up across the tab, naming the clear's transition and length and where it starts,
/// "Dissolve 5.0 s · from 1:25", or "Channel's transition · from 1:25" ... The line stands in every state: enabled while
/// Clear is in force; under Loop and Hold disabled, still naming the clear the channel keeps ...; with several channels,
/// or nothing that plays, disabled and reading "–" (G-126)."
public struct ClearLine: Equatable, Sendable {
    public var words: String
    public var isEnabled: Bool
    /// Why it is disabled, for its tooltip and VoiceOver: under Loop and Hold, "Only a clear has a transition and a start".
    public var reason: String?
    /// "With Clear in force the scrubber draws the clear's ramp from its start to the end".
    public var rampStartMs: Int?
    /// The transition's name, its length and the start, for the words with the name cut short: "a long name is cut short
    /// and "· from 1:25" stays". No name with the channel's transition.
    public var name: String?
    public var length = ""
    public var from = ""

    /// "–": several channels, or nothing that plays.
    public static let none = ClearLine(words: "–", isEnabled: false, reason: nil, rampStartMs: nil)

    @MainActor
    public static func make(panel: TransportPanel, content: ChannelContent?, transitions: [Transition]) -> ClearLine {
        guard case .one = panel, let content, content.isTimed else { return .none }
        let clears = content.endBehavior == .clear
        var line = ClearLine(words: "", isEnabled: clears, reason: clears ? nil : Strings.text(.inspectorOnlyClear),
                             rampStartMs: clears ? content.endStartMs : nil)
        line.from = content.endStartMs.map { TimeText.clock(ms: $0) } ?? "–:––"
        if let setting = content.endTransition {
            let known = transitions.first { $0.number == setting.ref }
            let name = known.flatMap { $0.label.isEmpty ? nil : $0.label } ?? "\(setting.ref)"
            line.name = name
            line.length = (setting.ms ?? known?.ms).map(Self.seconds) ?? "–"
            line.words = Strings.text(.transportClearLine, name, line.length, line.from)
        } else {
            line.words = Strings.text(.transportClearLineChannels, line.from)
        }
        return line
    }

    /// The words with the transition's name cut to its first `count` characters and an ellipsis; the words whole with
    /// the channel's transition, which has no name to cut.
    @MainActor
    public func words(nameCutTo count: Int) -> String {
        guard let name, count < name.count else { return words }
        return Strings.text(.transportClearLine, String(name.prefix(max(1, count))) + "…", length, from)
    }

    /// The words that fit, by `fits`: whole when they do, else with the name cut short until they do, at least to its
    /// first character.
    @MainActor
    public func words(fitting fits: (String) -> Bool) -> String {
        guard let name, !fits(words) else { return words }
        var count = name.count - 1
        while count > 1, !fits(words(nameCutTo: count)) { count -= 1 }
        return words(nameCutTo: count)
    }

    /// A transition's length, "5.0 s": seconds with one decimal, the system's decimal mark.
    @MainActor
    public static func seconds(_ ms: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return Strings.text(.transportLength, formatter.string(from: NSNumber(value: Double(ms) / 1000)) ?? "\(Double(ms) / 1000)")
    }
}

/// Spec 10 §7 as corrected 2026-12-08 (Area 27) — "A click opens a popover titled with the channel, "Clear · 1
/// Background", holding the inspector's Clear with and Starts rows (Spec 11 §4), then Cancel and Set: Set or Return sends
/// `channel N end clear transition R DURATION offset DURATION`, leaving out a part that is empty, and Cancel or Escape
/// sends nothing." It starts from the clear the channel keeps, as the `channels` topic reports it.
public struct ClearForm: Equatable, Sendable {
    public let channel: Int
    /// The transition chosen, nil for "Channel's Transition", with the length typed for it.
    public private(set) var transition: TransitionSetting?
    public private(set) var offsetMs: Int?
    /// The length between the points in force, which the offset may not pass.
    public let durationMs: Int
    /// "On an audio item the transition and its length are disabled" (G-122).
    public let takesTransition: Bool
    public let transitions: [Transition]

    public init(channel: Int, content: ChannelContent, transitions: [Transition]) {
        self.channel = channel
        transition = content.endTransition
        offsetMs = content.endOffsetMs
        durationMs = content.durationMs ?? 0
        takesTransition = content.hasPicture || !content.hasAudio
        self.transitions = transitions.filter { $0.type.appliesToPixels }.sorted { $0.number < $1.number }
    }

    /// "the transition is "Channel's Transition" or any transition that applies to pixels": nil for the channel's. The
    /// same transition chosen again keeps its typed length.
    public mutating func choose(transition ref: Int?) {
        guard takesTransition else { return }
        guard let ref else {
            transition = nil
            return
        }
        if transition?.ref != ref { transition = TransitionSetting(ref: ref, ms: nil) }
    }

    /// "a length field whose placeholder is the transition's own", disabled for the channel's.
    public var lengthPlaceholderMs: Int? {
        transition.flatMap { setting in transitions.first { $0.number == setting.ref }?.ms }
    }
    public var takesLength: Bool { takesTransition && transition != nil }
    /// "the start is "Starts … before the end", whose placeholder is the length", or "Its length" with the channel's.
    public var startPlaceholderMs: Int? {
        transition.flatMap { setting in setting.ms ?? transitions.first { $0.number == setting.ref }?.ms }
    }

    public mutating func type(length typed: String) -> InOutInspector.Refusal? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard takesTransition else { return text.isEmpty ? nil : .audioClear }
        guard let setting = transition else { return text.isEmpty ? nil : .channelSetsLength }
        if text.isEmpty {
            transition = TransitionSetting(ref: setting.ref, ms: nil)
            return nil
        }
        guard let ms = TrimClock.ms(text) else { return .notATime }
        transition = TransitionSetting(ref: setting.ref, ms: ms)
        return nil
    }

    /// "An offset longer than Out less In is refused in place", In standing at 0:00 on the tab's own clock.
    public mutating func type(start typed: String) -> InOutInspector.Refusal? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            offsetMs = nil
            return nil
        }
        guard let ms = TrimClock.ms(text) else { return .notATime }
        if durationMs > 0, ms > durationMs { return .startsBeforeIn(0) }
        offsetMs = ms
        return nil
    }

    /// Set: `channel N end clear [transition R [DURATION]] [offset DURATION]`.
    public var sending: Sending { Actions.endClear(channel: channel, transition: transition, offsetMs: offsetMs) }
}
