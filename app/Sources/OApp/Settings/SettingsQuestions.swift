// OApp — Spec 10 §11, the ask-first rules, the confirmation of an output on
// the app's own screen, and Spec 10 §9's key recorder (Area 17).

import Foundation
import OCore

/// Spec 10 §11, the "Asks first" column — "A change that would disturb
/// something on air asks first". Each question is a sheet on the Settings
/// window (Spec 10 §11 as corrected 2026-11-28); Cancel is its default.
public enum SettingsQuestion: Equatable, Sendable {
    /// "Changing the device, format, color range or genlock of an output that is presenting, or removing it."
    case outputPresenting(output: Int, removing: Bool)
    /// Spec 10 §11 as corrected — "An edit that needs another tick ... Settings asks first", with Save and Restart.
    case needsRestart(rate: FrameRate)
    /// "Changing the device or channels of an audio output a channel with sound feeds now, or removing it."
    case audioOutputInUse(audioOutput: Int, removing: Bool)
    /// "Replacing the table on import."
    case replaceKeys(count: Int)
    /// "Changing the media root, saying that media not found there will show missing."
    case mediaRoot
    /// "Changing the library mode."
    case libraryMode
    /// "Lowering the timer or popup count below a timer that runs or a popup that is set."
    case lowerCount(timers: Bool, losing: [Int])
    /// "Changing the OSC in port or out targets while OSC has arrived in the last ten minutes."
    case oscInUse
    /// "changing the API port, or New Token…, while LAN clients are connected ("2 clients will be disconnected")".
    case lanClients(Int)

    /// The words of the sheet: its title and its line, from the app's catalog (Spec 10 §15).
    @MainActor public var words: (title: String, body: String) {
        switch self {
        case .outputPresenting(let output, let removing):
            return removing ? (Strings.text(.settingsQRemoveOutput, output), Strings.text(.settingsQRemoveOutputBody))
                : (Strings.text(.settingsQChangeOutput, output), Strings.text(.settingsQChangeOutputBody))
        case .needsRestart(let rate):
            return (Strings.text(.settingsQRestart), Strings.text(.settingsQRestartBody, OutputPacing.words(rate)))
        case .audioOutputInUse(let number, let removing):
            return (Strings.text(removing ? .settingsQRemoveAudio : .settingsQChangeAudio, number), Strings.text(.settingsQAudioBody))
        case .replaceKeys(let count):
            return (Strings.text(.settingsQReplaceKeys), Strings.counted(.settingsQReplaceKeysBody, count, count))
        case .mediaRoot:
            return (Strings.text(.settingsQMediaRoot), Strings.text(.settingsQMediaRootBody))
        case .libraryMode:
            return (Strings.text(.settingsQLibraryMode), Strings.text(.settingsQLibraryModeBody))
        case .lowerCount(let timers, let losing):
            let numbers = ListFormatter.localizedString(byJoining: losing.map(String.init))
            return timers ? (Strings.text(.settingsQLowerTimers), Strings.text(.settingsQLowerTimersBody, numbers))
                : (Strings.text(.settingsQLowerPopups), Strings.text(.settingsQLowerPopupsBody, numbers))
        case .oscInUse:
            return (Strings.text(.settingsQOsc), Strings.text(.settingsQOscBody))
        case .lanClients(let count):
            return (Strings.text(.settingsQLan), Strings.counted(.settingsQLanBody, count, count))
        }
    }

    /// The button that goes ahead; Cancel is the other, and the default.
    @MainActor public var goAhead: String {
        switch self {
        case .needsRestart: return Strings.text(.settingsQSaveRestart)
        case .outputPresenting(_, let removing), .audioOutputInUse(_, let removing): return Strings.text(removing ? .settingsQRemove : .settingsQChange)
        case .replaceKeys: return Strings.text(.settingsQReplace)
        default: return Strings.text(.settingsQChange)
        }
    }
}

/// What the engine reports now that the ask-first rules read (Spec 10 §3's topics).
public struct SettingsFacts: Equatable, Sendable {
    public var presenting: Set<Int> = []
    /// Audio outputs a channel with sound feeds now.
    public var sounding: Set<Int> = []
    public var tick: FrameRate = OutputPacing.idleRate
    public var runningTimers: Set<Int> = []
    public var setPopups: Set<Int> = []
    /// Seconds since OSC last arrived, or nil.
    public var oscAgo: TimeInterval?
    public var lanClients = 0

    public init() {}
}

/// Spec 10 §11 — the question an edit asks first, or nil when it goes at once.
public enum SettingsAskFirst {
    public static func output(_ output: Output, path: String, outputs: [Output], value: JSONValue, facts: SettingsFacts) -> SettingsQuestion? {
        let first = path.split(separator: ".").first.map(String.init) ?? path
        if first == "format" {
            // Settings sends a format whole, or its rate.
            var edited = output
            if path == "format", let format = try? JSONCoding.decode(VideoFormat.self, from: value) { edited.format = format }
            if path == "format.rate", let rate = try? JSONCoding.decode(FrameRate.self, from: value) { edited.format.rate = rate }
            let all = outputs.map { $0.uuid == output.uuid ? edited : $0 }
            if let rate = OutputPacing.restartTick(all, running: facts.tick) { return .needsRestart(rate: rate) }
        }
        if ["device", "format", "colorRange", "genlock", "kind"].contains(first), facts.presenting.contains(output.number) {
            return .outputPresenting(output: output.number, removing: false)
        }
        return nil
    }

    public static func removeOutput(_ number: Int, facts: SettingsFacts) -> SettingsQuestion? {
        facts.presenting.contains(number) ? .outputPresenting(output: number, removing: true) : nil
    }

    public static func audioOutput(_ number: Int, path: String, facts: SettingsFacts) -> SettingsQuestion? {
        let first = path.split(separator: ".").first.map(String.init) ?? path
        guard ["device", "channels", "kind"].contains(first), facts.sounding.contains(number) else { return nil }
        return .audioOutputInUse(audioOutput: number, removing: false)
    }

    public static func removeAudioOutput(_ number: Int, facts: SettingsFacts) -> SettingsQuestion? {
        facts.sounding.contains(number) ? .audioOutputInUse(audioOutput: number, removing: true) : nil
    }

    public static func machine(_ path: String, value: JSONValue, settings: MachineSettings, facts: SettingsFacts) -> SettingsQuestion? {
        switch path {
        case "mediaRoot": return value.stringValue == settings.mediaRoot ? nil : .mediaRoot
        case "libraryMode": return value.stringValue == settings.libraryMode.rawValue ? nil : .libraryMode
        case "timers", "popups":
            guard let count = value.intValue else { return nil }
            let timers = path == "timers"
            let losing = (timers ? facts.runningTimers : facts.setPopups).filter { $0 > count }.sorted()
            return losing.isEmpty ? nil : .lowerCount(timers: timers, losing: losing)
        case "network.oscInPort", "network.oscOutTargets":
            return (facts.oscAgo.map { $0 < 600 } ?? false) ? .oscInUse : nil
        case "network.apiPort":
            return facts.lanClients > 0 ? .lanClients(facts.lanClients) : nil
        default:
            return nil
        }
    }

    static func EditPathParts(_ path: String) -> [String]? {
        let parts = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        return parts.contains("") ? nil : parts
    }
}

/// Spec 10 §9 — "The key recorder (§11) takes every key: it records the next
/// press, for up to ten seconds ("Press a key…"), and says what that key
/// already does ("⇧⎋ is Clear all"). Plain Escape cancels it"; as corrected
/// 2026-11-28 — "A ⌘-combination or a reserved key (below) isn't recorded:
/// the recorder says why ... and keeps listening for the rest of its ten
/// seconds". A value: the view hands it each press and the time.
public struct KeyRecorder: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case listening(until: TimeInterval)
        case recorded(KeyName)
        case cancelled
        case timedOut
    }

    /// What the recorder says now: why a key wasn't taken, or what the recorded key already does.
    public enum Note: Equatable, Sendable {
        case commandKey
        case cantBind
        case navigation(String)
        case reserved(String)
        case taken(key: String, command: String)

        /// Spec 10 §15 — from the app's catalog.
        @MainActor public var words: String {
            switch self {
            case .commandKey: return Strings.text(.settingsRecCommand)
            case .cantBind: return Strings.text(.settingsRecCantBind)
            case .navigation(let key): return Strings.text(.settingsRecNavigation, key)
            case .reserved(let key): return Strings.text(.settingsRecReserved, key)
            case .taken(let key, let command): return Strings.text(.settingsRecTaken, key, command)
            }
        }
    }

    public static let seconds: TimeInterval = 10
    public private(set) var state: State
    public private(set) var message: Note?

    public init(now: TimeInterval) {
        state = .listening(until: now + Self.seconds)
    }

    /// One press: its key name (nil for a key outside the grammar), whether ⌘ was held, and the bindings now.
    public mutating func press(_ name: KeyName?, command: Bool, now: TimeInterval, bindings: [KeyBinding]) {
        guard case .listening(let until) = state else { return }
        if now >= until {
            state = .timedOut
            return
        }
        if command {
            message = .commandKey
            return
        }
        guard let name else {
            message = .cantBind
            return
        }
        if name.text == "escape" {
            state = .cancelled
            message = nil
            return
        }
        if name.isReserved {
            message = name.isArrow || name.key == "space" || name.key == "return" ? .navigation(name.text) : .reserved(name.text)
            return
        }
        state = .recorded(name)
        if let taken = bindings.first(where: { $0.device == "keyboard" && $0.key == name.text }) {
            message = .taken(key: name.text, command: CommandText.print(taken.command) ?? taken.command.cmd)
        } else {
            message = nil
        }
    }

    /// Ten seconds without a key.
    public mutating func tick(now: TimeInterval) {
        if case .listening(let until) = state, now >= until { state = .timedOut }
    }

    /// "Press a key…" with the seconds it still listens, from `now` on the app's clock.
    public func secondsLeft(now: TimeInterval) -> Int {
        if case .listening(let until) = state { return max(0, Int((until - now).rounded(.up))) }
        return 0
    }
}

/// Spec 10 §11 — "An output on the app's own screen (S3). ... Keep this
/// screen as output 2? Reverting in 15 s. ... Revert is its default, on
/// Return and on Escape; Keep needs a click, or ⌥Return on it. Without Keep
/// within 15 seconds, the app sends the inverses its edit's result named
/// (§3), and the screen comes back; if the revert is refused, because the
/// lock came on meanwhile, it sends `releaseScreen` instead (§9). Either way
/// it notes `outputConfirm` (§3)." A value: what to send, decided from the
/// result and the clock.
public struct OutputConfirmation: Equatable, Sendable {
    public static let seconds: TimeInterval = 15
    public let output: Int
    public let deadline: TimeInterval
    /// The edits to put back, last applied first, as one group.
    public let inverses: [Command]
    public private(set) var ended: Bool = false

    public init(output: Int, applied: [AppliedEdit], now: TimeInterval) {
        self.output = output
        deadline = now + Self.seconds
        inverses = applied.reversed().compactMap { edit in
            edit.inverse.flatMap { try? JSONCoding.decode(GuardedCommand.self, from: $0).command }
        }
    }

    public func secondsLeft(now: TimeInterval) -> Int { max(0, Int((deadline - now).rounded(.up))) }

    /// What ends it: Keep, Revert (Return, Escape or the button), or the time running out.
    public enum Ending: Equatable, Sendable { case keep, revert, timedOut }

    /// The revert to send: the inverses as one group, or nil for Keep.
    public mutating func end(_ how: Ending) -> Sending? {
        guard !ended else { return nil }
        ended = true
        guard how != .keep, !inverses.isEmpty else { return nil }
        return Sending(inverses)
    }

    /// "Either way it notes `outputConfirm` (§3)": `output`; `kept`.
    public func note(kept: Bool) -> [String: JSONValue] {
        ["event": .string("outputConfirm"), "output": .number(Double(output)), "kept": .bool(kept)]
    }
}
