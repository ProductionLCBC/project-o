// OCore — Spec 5 §4 and §6 for key bindings (Spec 10 §9, §11, Area 17): a
// binding named by its device and key, and the keys document's array.
// Machine-level, so they pass on a `readOnlyMasters` machine (Spec 5 §7).

import Foundation

extension Editor {
    /// Spec 1 §3 as corrected 2026-11-28 — "In v1 only the keyboard's rows
    /// are bound and edited one at a time".
    static let keyboard = "keyboard"

    /// Spec 10 §11 — "a changed command `edit keys keyboard "f5" command
    /// {…}`, a changed key `… key "f6"`, a removed row `… remove`".
    mutating func editKey(device: String, key: String, _ action: EditAction) throws -> (EditCommand, EditCommand?) {
        // Spec 10 §11 as corrected 2026-11-28 — "Key bindings of other devices (MIDI, Stream Deck) and the
        // scheduler's rows are kept as data: a single-row edit of one is `notInV1`".
        guard device == Editor.keyboard else {
            throw reject(.notInV1, "a \(device) binding is kept as data until MIDI and Stream Deck come, after v1; v1 edits the keyboard's")
        }
        guard let index = machine.keys.firstIndex(where: { $0.device == device && $0.key == key }) else {
            throw reject(.unknownObject, "the keyboard has no binding for \(key)")
        }
        let address = EditAddress.key(device: device, key: key)
        let logged = EditCommand(address, action)
        let binding = machine.keys[index]

        switch action {
        case .set("command", let value):
            let entry = try bindingCommand(value, for: key)
            if entry.command == binding.command, entry.extra == binding.commandExtras { return (logged, nil) }
            machine.keys[index].command = entry.command
            machine.keys[index].commandExtras = entry.extra
            changes.append(Editor.keysChanged)
            return (logged, EditCommand(address, .set(path: "command", value: encode(GuardedCommand(binding.command, extra: binding.commandExtras)))))

        case .set("key", let value):
            guard let text = value.stringValue else { throw reject(.badValue, "a key is a key name, not \(CommandPrinter.valueText(value))") }
            if text == key { return (logged, nil) }
            try checkKeyName(text)
            try refuseTaken(text, besides: index)
            machine.keys[index].key = text
            changes.append(Editor.keysChanged)
            return (logged, EditCommand(.key(device: device, key: text), .set(path: "key", value: .string(key))))

        case .set("device", _):
            throw reject(.readOnlyField, "a binding's device and key are what name it; remove it and insert another")

        case .set(let path, _), .unset(let path):
            throw reject(.unknownPath, "a keyboard binding has a key and a command, not \(path)")

        case .remove(nil, nil):
            // Spec 5 §4 — its inverse is "`edit.insert` of the removed value at its old position".
            machine.keys.remove(at: index)
            changes.append(Editor.keysChanged)
            return (logged, EditCommand(.keys, .insert(path: "bindings", at: index, value: encode(binding))))

        default:
            throw reject(.badValue, "\(action.verb) does not apply to a key binding" + (action.verb == "delete" ? "; remove it" : ""))
        }
    }

    /// Spec 10 §11 — "a new row `edit keys insert bindings K {"device":
    /// "keyboard", "key": "f5", "command": {…}}` ... and an import `edit keys
    /// bindings [...]`, the whole table as one edit".
    mutating func editKeys(_ action: EditAction) throws -> (EditCommand, EditCommand?) {
        let logged = EditCommand(.keys, action)
        switch action {
        case .insert("bindings", let at, let value):
            try position(at, upTo: machine.keys.count, "bindings'")
            let binding = try readBinding(value, at: "the new binding")
            guard binding.device == Editor.keyboard else {
                throw reject(.notInV1, "a \(binding.device) binding is kept as data until MIDI and Stream Deck come, after v1; v1 adds the keyboard's")
            }
            guard let key = binding.key, binding.when == nil else { throw reject(.badValue, "a keyboard binding names its key") }
            if !context.restoring {
                try checkKeyName(key)
                try refuseTaken(key, besides: nil)
                _ = try bindingCommand(encode(GuardedCommand(binding.command, extra: binding.commandExtras)), for: key)
            }
            machine.keys.insert(binding, at: at)
            changes.append(Editor.keysChanged)
            return (logged, EditCommand(.key(device: Editor.keyboard, key: key), .remove(path: nil, at: nil)))

        case .remove("bindings", let at?):
            try position(at, upTo: machine.keys.count - 1, "bindings'")
            let binding = machine.keys[at]
            guard binding.device == Editor.keyboard else {
                throw reject(.notInV1, "a \(binding.device) binding is kept as data until MIDI and Stream Deck come, after v1")
            }
            machine.keys.remove(at: at)
            changes.append(Editor.keysChanged)
            return (logged, EditCommand(.keys, .insert(path: "bindings", at: at, value: encode(binding))))

        case .set("bindings", let value):
            guard let rows = value.arrayValue else { throw reject(.badValue, "bindings is an array of bindings") }
            var bindings: [KeyBinding] = []
            for (index, row) in rows.enumerated() { bindings.append(try readBinding(row, at: "binding \(index)")) }
            if !context.restoring {
                // Spec 10 §11 as corrected 2026-11-28 — "an import takes them [other devices' rows] as data, unchecked".
                var seen: Set<String> = []
                for binding in bindings where binding.device == Editor.keyboard {
                    guard let key = binding.key else { throw reject(.badValue, "a keyboard binding names its key") }
                    try checkKeyName(key)
                    if !seen.insert(key).inserted {
                        throw reject(.duplicate, "the keyboard's \(key) is bound twice; a key is bound once per device")
                    }
                    _ = try bindingCommand(encode(GuardedCommand(binding.command, extra: binding.commandExtras)), for: key)
                }
            }
            if bindings == machine.keys { return (logged, nil) }
            let old = machine.keys
            machine.keys = bindings
            changes.append(Editor.keysChanged)
            return (logged, EditCommand(.keys, .set(path: "bindings", value: encode(old))))

        case .set(let path, _), .unset(let path):
            throw reject(.unknownPath, "the key bindings document has bindings, not \(path)")

        default:
            throw reject(.badValue, "\(action.verb) does not apply to the key bindings; insert, remove or set their bindings")
        }
    }

    /// Spec 5 §2 — the `library` event's entry for the keys document.
    static var keysChanged: LibraryChange { LibraryChange(object: "keys", address: [:], paths: ["bindings"]) }

    /// Spec 10 §9 — "The engine refuses a binding of a reserved key, or a
    /// key name outside this grammar, with `badValue` (Spec 5 §6)".
    func checkKeyName(_ text: String) throws {
        switch KeyName.bindable(text) {
        case .success: return
        case .failure(.reserved):
            throw reject(.badValue, "\(text) is reserved: the menus, the keyboard's navigation and plain escape can't be bound")
        case .failure(.notAKeyName):
            throw reject(.badValue, "\(text) isn't a key name: a key such as f5, space or shift+escape, its modifiers in the order ctrl, alt, shift")
        }
    }

    /// Spec 5 §6, check 6 — "a key within its device" is unique.
    func refuseTaken(_ key: String, besides index: Int?) throws {
        for (i, binding) in machine.keys.enumerated() where i != index && binding.device == Editor.keyboard && binding.key == key {
            throw reject(.duplicate, "the keyboard's \(key) is bound already, to \(CommandText.print(binding.command) ?? binding.command.cmd)")
        }
    }

    /// A binding's command: in the vocabulary, with no guard, and checked as
    /// the machine's own (its stacks and outputs exist here); an edit it
    /// holds is checked as it would apply (Spec 5 §6, check 8).
    func bindingCommand(_ value: JSONValue, for key: String) throws -> GuardedCommand {
        guard value["cmd"]?.stringValue != nil else { throw reject(.badValue, "a binding's command is a command object") }
        let entry: GuardedCommand = try read(value, "the command for \(key)")
        if entry.when != nil { throw reject(.badValue, "a key binding's command takes no guard") }
        guard !context.restoring else { return entry }
        do {
            try checkCueCommand(entry, holder: .key, portable: false)
        } catch var rejection as Rejection {
            rejection.message = "the command for \(key): " + rejection.message
            throw rejection
        }
        return entry
    }

    func readBinding(_ value: JSONValue, at what: String) throws -> KeyBinding {
        if let problem = EditFields.binding.problem(with: value) { throw reject(.badValue, "\(what) \(problem)") }
        return try read(value, what)
    }
}
