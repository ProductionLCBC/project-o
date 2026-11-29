// OCore — Spec 5 §4 and §6 for outputs and audio outputs (Spec 10 §11, Area
// 17), on the shelves every numbered object shares. Machine-level, so they
// pass on a `readOnlyMasters` machine (Spec 5 §7). An output's default stack
// and transitions were Area 14's (Spec 11 §6) and are edited the same way.

import Foundation

extension AudioOutput: NumberedObject {}

extension Editor {
    // MARK: - Outputs

    /// Spec 10 §11 — "The outputs (`outputs.json`): add one from the devices
    /// the engine reports (`devices`), on stack 1 with first run's
    /// transitions (§13), remove one, renumber one (`edit output N renumber
    /// M`, Spec 5 §4), and each one's label, device, format, color range and,
    /// for SDI, genlock." A new one without a body is a display with no
    /// device yet, on stack 1, switching with transition 1 (cut) and blacking
    /// out with 2 (dissolve), as first run's are (Spec 10 §13).
    static var outputs: Shelf<Output> {
        var rules = ObjectRules<Output>()
        rules.part = { editor, _, action in
            guard let first = action.partPath.flatMap(EditPath.init)?.components.first, EditFields.outputLater.contains(first) else { return }
            throw editor.reject(.notInV1, "an output's \(first) waits for key and fill, after v1")
        }
        rules.held = { editor, output, verb in
            // Spec 5 §6 as corrected 2026-11-28 — "An edit of the outputs never leaves them as the engine couldn't
            // start with them". A renumber changes no rate; a delete can (60, 30 and 20 are paced at 60, 30 and 20 not).
            guard verb == "deleted", !editor.context.restoring else { return nil }
            let rest = editor.machine.outputs.filter { $0.uuid != output.uuid }
            guard OutputPacing.problem(editor.machine.outputs) == nil, let problem = OutputPacing.problem(rest) else { return nil }
            return Rejection(reason: .badValue, message: "without output \(output.number), \(problem.words)")
        }
        rules.settled = { editor, old, output in try editor.checkOutput(old: old, output) }
        return Shelf(type: .output, table: EditFields.output, read: { $0.machine.outputs }, write: { $0.machine.outputs = $1 },
                     fresh: { Output(number: $0, defaultStack: 1, transitions: OutputTransitions(switch: 1, blackout: 2), uuid: $1) },
                     rules: rules)
    }

    /// Spec 10 §11 and Spec 5 §6 as corrected 2026-11-28 — an output as an
    /// edit leaves it. Only what the edit changes is checked, so an output a
    /// hand-written document holds as v1 wouldn't write it still takes a new
    /// label; an undo puts back exactly what was there (§8) and is checked
    /// for none of it.
    func checkOutput(old: Output?, _ output: Output) throws {
        guard !context.restoring else { return }
        func changed<V: Equatable>(_ part: (Output) -> V) -> Bool { old.map { part($0) != part(output) } ?? true }
        let name = "output \(output.number)"
        // Spec 10 §11, "What v1 doesn't edit" — "an output of kind `ndi` or `multiviewer`, and an output's
        // `keyFillPartner` and `keyMode` (v1.5)".
        if changed({ $0.kind }), output.kind == .ndi || output.kind == .multiviewer {
            throw reject(.notInV1, "\(output.kind.rawValue) outputs come after v1")
        }
        if old == nil, output.keyFillPartner != nil || output.keyMode != .shaped {
            throw reject(.notInV1, "an output's key and fill waits until after v1")
        }
        // An output's kind follows its device: a screen is a display, a DeckLink port SDI (Spec 1 §3, "A stable
        // hardware identifier"). No device yet is either.
        if changed({ $0.kind }) || changed({ $0.device }), !output.device.isEmpty {
            switch output.kind {
            case .display where !output.device.hasPrefix(DetectedScreen.devicePrefix):
                throw reject(.badValue, "\(name) is a display, so its device is a screen (display:…), not \(output.device)")
            case .sdi where !output.device.hasPrefix(DetectedPort.devicePrefix):
                throw reject(.badValue, "\(name) is SDI, so its device is a DeckLink port (decklink:…), not \(output.device)")
            default: break
            }
        }
        // Spec 1 §3 — "`genlock` ... SDI only."
        if changed({ $0.genlock }) || changed({ $0.kind }), output.kind != .sdi, output.genlock != nil {
            throw reject(.badValue, "genlock is SDI only; \(name) is a \(output.kind.rawValue) output")
        }
        // Spec 5 §6, check 6 as corrected 2026-11-28 — "an output's device among the outputs, since two outputs
        // can't share a screen or a port".
        if changed({ $0.device }), !output.device.isEmpty,
           let other = machine.outputs.first(where: { $0.uuid != output.uuid && $0.device == output.device }) {
            throw reject(.duplicate, "output \(other.number) is on \(output.device) already; two outputs can't share a device")
        }
        // Spec 5 §6, check 4 as corrected 2026-11-28 — "a DeckLink mode the port doesn't play while the port is present".
        if output.kind == .sdi, changed({ $0.format }) || changed({ $0.device }) || changed({ $0.kind }),
           let port = context.checks.devices?.ports.first(where: { $0.device == output.device }),
           !port.modes.contains(where: { $0.plays(output.format) }) {
            throw reject(.badValue, "\(port.name) doesn't play \(Editor.words(output.format)); pick one of the modes it plays")
        }
        // Spec 4 §2 — the outputs as the engine would start with them.
        if changed({ $0.format }) {
            var all = machine.outputs
            if let index = all.firstIndex(where: { $0.uuid == output.uuid }) { all[index] = output } else { all.append(output) }
            if let problem = OutputPacing.problem(all) {
                throw reject(.badValue, "with \(name) at \(Editor.words(output.format)), \(problem.words)")
            }
        }
    }

    /// A video format as a person reads it: "1920×1080 at 59.94 Hz, interlaced".
    static func words(_ format: VideoFormat) -> String {
        "\(format.width)×\(format.height) at \(OutputPacing.words(format.rate))" + (format.interlaced ? ", interlaced" : "")
    }

    // MARK: - Audio outputs

    /// Spec 10 §11 — "The audio outputs: add, remove and renumber, and each
    /// one's label, kind (a device or an SDI output's embedded audio),
    /// device, channels, delay (0 to 1000 ms) and fallback device." A new one
    /// without a body names no device yet, on its first two channels.
    static var audioOutputs: Shelf<AudioOutput> {
        var rules = ObjectRules<AudioOutput>()
        rules.settled = { editor, old, audio in try editor.checkAudioOutput(old: old, audio) }
        return Shelf(type: .audioOutput, table: EditFields.audioOutput, read: { $0.machine.audioOutputs },
                     write: { $0.machine.audioOutputs = $1 },
                     fresh: { AudioOutput(number: $0, uuid: $1) }, rules: rules)
    }

    /// Spec 1 §3 and Spec 10 §11 — an audio output as an edit leaves it:
    /// its device fits its kind, an SDI output's embedded audio names an SDI
    /// output, its channels are each used once and, while its device is
    /// present, within the device's count.
    func checkAudioOutput(old: AudioOutput?, _ audio: AudioOutput) throws {
        guard !context.restoring else { return }
        func changed<V: Equatable>(_ part: (AudioOutput) -> V) -> Bool { old.map { part($0) != part(audio) } ?? true }
        let name = "audio output \(audio.number)"
        if changed({ $0.kind }) || changed({ $0.device }) {
            switch (audio.kind, audio.device) {
            case (.device, .sdiOutput(let n)):
                throw reject(.badValue, "\(name) plays to a device, named by its UID, not output \(n); its kind is sdiEmbedded for an SDI output's embedded audio")
            case (.sdiEmbedded, .uid(let uid)):
                throw reject(.badValue, "\(name) is an SDI output's embedded audio, named by the output's number, not \(uid)")
            case (.sdiEmbedded, .sdiOutput(let n)):
                guard let output = machine.output(n), output.kind == .sdi else {
                    throw reject(.unknownReference, "\(name) names output \(n), which isn't an SDI output on this machine")
                }
            case (.device, .uid):
                break
            }
        }
        if changed({ $0.channels }) {
            let repeated = Dictionary(grouping: audio.channels, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
            if !repeated.isEmpty {
                throw reject(.duplicate, "\(name) names channel \(repeated.map(String.init).joined(separator: ", ")) twice; each device channel once")
            }
        }
        if changed({ $0.channels }) || changed({ $0.device }), case .uid(let uid) = audio.device,
           let device = context.checks.devices?.audio.first(where: { $0.uid == uid }),
           let beyond = audio.channels.first(where: { $0 >= device.channels }) {
            throw reject(.badValue, "\(device.name) has \(device.channels) channel\(device.channels == 1 ? "" : "s"), 0 to \(device.channels - 1); \(name) names channel \(beyond)")
        }
    }
}

extension EditAction {
    /// The path a part's verb names, or nil for a verb on the whole object.
    var partPath: String? {
        switch self {
        case .set(let path, _), .unset(let path), .insert(let path, _, _): return path
        case .remove(let path?, _), .move(let path?, _, _): return path
        default: return nil
        }
    }
}

extension VideoFormat {
    /// Spec 4 §10 — whether this mode, one a DeckLink port reports it plays,
    /// is `format`: the same size, scan and rate, whatever the rate's terms.
    func plays(_ format: VideoFormat) -> Bool {
        width == format.width && height == format.height && interlaced == format.interlaced && rate.reduced == format.rate.reduced
    }
}
