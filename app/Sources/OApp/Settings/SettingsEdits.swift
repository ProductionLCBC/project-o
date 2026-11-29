// OApp — Spec 10 §11, the Settings window: its pages, the edit each control
// sends when it commits, and the questions asked first (Area 17).

import Foundation
import OCore

/// Spec 10 §11 — "Settings (⌘,) is its own window in SwiftUI, with a sidebar
/// of pages (S11)", in the table's order.
public enum SettingsPage: String, CaseIterable, Sendable {
    case outputs, audioOutputs, keyBindings, media, startup, rolesAndLock, variables, tracking, thumbnailsAndEngine, network, commandBar

    /// Spec 10 §15 — every string from the app's catalog.
    @MainActor public var title: String {
        switch self {
        case .outputs: return Strings.text(.settingsPageOutputs)
        case .audioOutputs: return Strings.text(.settingsPageAudioOutputs)
        case .keyBindings: return Strings.text(.settingsPageKeyBindings)
        case .media: return Strings.text(.settingsPageMedia)
        case .startup: return Strings.text(.settingsPageStartup)
        case .rolesAndLock: return Strings.text(.settingsPageRolesAndLock)
        case .variables: return Strings.text(.settingsPageVariables)
        case .tracking: return Strings.text(.settingsPageTracking)
        case .thumbnailsAndEngine: return Strings.text(.settingsPageThumbnailsAndEngine)
        case .network: return Strings.text(.settingsPageNetwork)
        case .commandBar: return Strings.text(.settingsPageCommandBar)
        }
    }
}

/// Spec 10 §11 — "Each change is an edit of a machine object or the machine
/// settings (C1), sent when the control commits": the edit each control
/// sends, in the object form the engine logs (Spec 5 §4).
public enum SettingsEdits {
    static func send(_ edits: [EditCommand]) -> Sending { Sending(edits.map(Command.edit)) }

    /// A machine setting at its path: "`edit machine network.oscInPort 8001`" (Spec 5 §3).
    public static func machine(_ path: String, _ value: JSONValue) -> Sending {
        send([EditCommand(.machine, .set(path: path, value: value))])
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "The media root is sent as the
    /// path from the machine root, as first run writes it (§13)".
    public static func mediaRoot(_ folder: String, machineRoot: String) -> Sending {
        machine("mediaRoot", .string(relativePath(folder, from: machineRoot)))
    }

    /// The path from `root` to `folder`, both absolute: `../library/media` in the default layout.
    public static func relativePath(_ folder: String, from root: String) -> String {
        let to = folder.split(separator: "/").map(String.init)
        let from = root.split(separator: "/").map(String.init)
        var common = 0
        while common < min(to.count, from.count), to[common] == from[common] { common += 1 }
        let up = Array(repeating: "..", count: from.count - common)
        let parts = up + to[common...]
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    /// An output's field: label, format, color range, genlock (Spec 10 §11).
    public static func output(_ number: Int, _ path: String, _ value: JSONValue) -> Sending {
        send([EditCommand(.numbered(.output, number), .set(path: path, value: value))])
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "add one from the devices the
    /// engine reports (`devices`), on stack 1 with first run's transitions
    /// (§13)": a screen at its current mode, full range; a DeckLink port at
    /// the first mode it plays, limited range, free-running (Spec 10 §13).
    public static func addOutput(screen: DetectedScreen) -> Sending {
        var mode = screen.mode
        mode.interlaced = false
        return add(kind: "display", device: screen.device, label: screen.name, format: mode, colorRange: "full", genlock: .null)
    }

    public static func addOutput(port: DetectedPort, format: VideoFormat) -> Sending {
        add(kind: "sdi", device: port.device, label: port.name, format: format, colorRange: "limited", genlock: .string("freeRun"))
    }

    static func add(kind: String, device: String, label: String, format: VideoFormat, colorRange: String, genlock: JSONValue) -> Sending {
        let body: JSONValue = .object([
            "kind": .string(kind), "device": .string(device), "label": .string(label),
            "format": (try? JSONCoding.encode(format)) ?? .null, "colorRange": .string(colorRange), "genlock": genlock,
            "defaultStack": .number(1), "transitions": .object(["switch": .number(1), "blackout": .number(2)]),
        ])
        return send([EditCommand(.numbered(.output, nil), .create(body: body, folder: nil, title: nil))])
    }

    /// An output's device: one of its own kind is one edit; one of the other
    /// kind is one group that empties the device, sets the kind, then names
    /// the new device, with genlock cleared or set for the kind (the Area 17
    /// reading: each step is an output the engine accepts).
    public static func device(of output: Output, to device: String) -> Sending {
        let kind = device.hasPrefix(DetectedPort.devicePrefix) ? OutputKind.sdi : .display
        let address = EditAddress.numbered(.output, output.number)
        guard kind != output.kind else { return send([EditCommand(address, .set(path: "device", value: .string(device)))]) }
        var edits: [EditCommand] = []
        if output.genlock != nil { edits.append(EditCommand(address, .set(path: "genlock", value: .null))) }
        edits.append(EditCommand(address, .set(path: "device", value: .string(""))))
        edits.append(EditCommand(address, .set(path: "kind", value: .string(kind.rawValue))))
        edits.append(EditCommand(address, .set(path: "device", value: .string(device))))
        if kind == .sdi { edits.append(EditCommand(address, .set(path: "genlock", value: .string("freeRun")))) }
        return send(edits)
    }

    public static func remove(_ type: NumberedType, _ number: Int) -> Sending {
        send([EditCommand(.numbered(type, number), .delete)])
    }

    public static func renumber(_ type: NumberedType, _ number: Int, to: Int) -> Sending {
        send([EditCommand(.numbered(type, number), .renumber(to: to))])
    }

    /// An audio output's field: label, kind, device, channels, delay, fallback (Spec 10 §11).
    public static func audioOutput(_ number: Int, _ path: String, _ value: JSONValue) -> Sending {
        send([EditCommand(.numbered(.audioOutput, number), .set(path: path, value: value))])
    }

    public static func addAudioOutput(device uid: String, label: String) -> Sending {
        let body: JSONValue = .object(["device": .string(uid), "label": .string(label)])
        return send([EditCommand(.numbered(.audioOutput, nil), .create(body: body, folder: nil, title: nil))])
    }

    // MARK: - Key bindings (Spec 10 §11)

    /// "a new row `edit keys insert bindings K {"device": "keyboard", "key": "f5", "command": {…}}`".
    public static func insertBinding(key: String, command: Command, at: Int) -> Sending {
        let row: JSONValue = .object(["device": .string("keyboard"), "key": .string(key),
                                      "command": (try? JSONCoding.encode(GuardedCommand(command))) ?? .null])
        return send([EditCommand(.keys, .insert(path: "bindings", at: at, value: row))])
    }

    /// "a changed command `edit keys keyboard "f5" command {…}`".
    public static func bindingCommand(key: String, _ command: Command) -> Sending {
        send([EditCommand(.key(device: "keyboard", key: key), .set(path: "command", value: (try? JSONCoding.encode(GuardedCommand(command))) ?? .null))])
    }

    /// "a changed key `… key "f6"`".
    public static func bindingKey(key: String, to new: String) -> Sending {
        send([EditCommand(.key(device: "keyboard", key: key), .set(path: "key", value: .string(new)))])
    }

    /// "a removed row `… remove`".
    public static func removeBinding(key: String) -> Sending {
        send([EditCommand(.key(device: "keyboard", key: key), .remove(path: nil, at: nil))])
    }

    /// "an import `edit keys bindings [...]`, the whole table as one edit":
    /// the `bindings` of a keys document as export writes it (Spec 10 §11 as
    /// corrected 2026-11-28), or nil when the file holds none.
    public static func importBindings(from document: JSONValue) -> Sending? {
        guard let rows = document["bindings"]?.arrayValue else { return nil }
        return send([EditCommand(.keys, .set(path: "bindings", value: .array(rows)))])
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "export writes the keys document,
    /// as `keys.json` holds it with its header (Spec 1 §5)": sorted keys, two
    /// spaces, LF.
    public static func exportDocument(_ bindings: [KeyBinding]) -> Data? {
        Writer.save(.keys(bindings)).operations.compactMap { operation -> Data? in
            if case .replace(_, let data) = operation { return data }
            return nil
        }.first
    }
}
