// OCore — Spec 5 §4 and §6 for the machine settings (Spec 10 §11, Area 17):
// `edit machine PATH VALUE`, one part of `machine.json` at a time. Machine-level,
// so they pass on a `readOnlyMasters` machine (Spec 5 §7).

import Foundation

extension Editor {
    /// Spec 5 §3 — "Single documents are named by kind: `machine` for the
    /// machine settings (`edit machine network.oscInPort 8001`)". Spec 10 §11
    /// — the pages' settings, each "an edit of ... the machine settings (C1),
    /// sent when the control commits".
    mutating func editMachine(_ action: EditAction) throws -> (EditCommand, EditCommand?) {
        let logged = EditCommand(.machine, action)
        switch action {
        case .set, .unset, .insert, .remove(_?, _?), .move(_?, _?, _): break
        default: throw reject(.badValue, "\(action.verb) does not apply to the machine settings; set one of them")
        }
        guard let path = action.partPath, let parsed = EditPath(path) else {
            throw reject(.unknownPath, "\(action.partPath ?? "") isn't a path: field names joined by dots")
        }
        try refuseNotInV1(parsed)
        try checkLockPath(parsed, action)
        let old = machine.settings
        let part = try editPart(try slotsAsList(action, old: old), table: EditFields.machine, tree: slotsAsList(encode(old), old),
                                of: "the machine", owner: nil)
        guard let inverse = part.inverse else { return (logged, nil) }
        let updated: MachineSettings = try read(part.tree, "the machine settings")
        guard updated != old else { return (logged, nil) }
        try checkLocking(old: old, updated)
        try checkMachine(old: old, updated)
        machine.settings = updated
        changes.append(LibraryChange(object: "machine", address: [:], paths: [part.path]))
        return (logged, EditCommand(.machine, inverse))
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "What v1 doesn't edit ...: the
    /// machine's `defaultRole` (roles, v1.5), `tracking.chase` (timecode,
    /// v2) and `snapshots` (fixed in v1, Spec 9 §3)."
    func refuseNotInV1(_ path: EditPath) throws {
        switch path.components.first {
        case "defaultRole": throw reject(.notInV1, "roles come after v1; the operator lock is v1's")
        case "snapshots": throw reject(.notInV1, "the snapshot cadence and retention are fixed in v1")
        case "tracking" where path.components.count > 1 && path.components[1] == "chase":
            throw reject(.notInV1, "chase waits for timecode, after v1")
        default: return
        }
    }

    /// Spec 10 §11 as corrected 2026-11-29 — "`operatorLock` as a whole is
    /// `readOnlyField`: only `operatorLock.enabled` is edited, to lock the
    /// station (§12)". Turning it off is `unlock`, a request (Spec 5 §7).
    func checkLockPath(_ path: EditPath, _ action: EditAction) throws {
        guard path.components.first == "operatorLock" else { return }
        guard path.components == ["operatorLock", "enabled"], case .set = action else {
            throw reject(.readOnlyField, "only operatorLock.enabled is edited, to lock the station; the unlock request turns it off")
        }
    }

    /// Spec 10 §12 — "Locking is an edit, `edit machine operatorLock.enabled
    /// true`, from any source (choice U-6), refused with `noPasscode` until a
    /// passcode is set and with `keychain` while the passcode can't be read,
    /// so a station never locks without a way to unlock it." A held edit's
    /// dry run leaves the passcode to when the edit runs (Spec 5 §6, check 8;
    /// Area 18 reading).
    func checkLocking(old: MachineSettings, _ new: MachineSettings) throws {
        guard new.operatorLock.enabled, !old.operatorLock.enabled, !context.dryRun else { return }
        switch context.passcode {
        case .set: return
        case .notSet: throw reject(.noPasscode, "the station can't be locked until a passcode is set")
        case .unknown(let why): throw reject(.keychain, "the station can't be locked while its passcode can't be read: \(why)")
        }
    }

    /// Spec 5 §3 as corrected 2026-11-29 — "`edit machine timers 3` keeps the
    /// first three slots with their labels, adding empty ones to reach a
    /// higher count": a count set on the slots, as the slots it leaves.
    func slotsAsList(_ action: EditAction, old: MachineSettings) throws -> EditAction {
        guard case .set(let path, let value) = action, path == "timers" || path == "popups", let count = value.intValue else { return action }
        guard (1...16).contains(count) else { throw reject(.badValue, "\(path) is 1 to 16 slots") }
        let slots = VariableSlot.resized(path == "timers" ? old.timerSlots : old.popupSlots, to: count)
        return .set(path: path, value: encode(slots))
    }

    /// The settings' tree with the slots as a list, even where `machine.json` writes a count (Spec 1 §3 as corrected
    /// 2026-11-29), so a path names a slot's label by its position.
    func slotsAsList(_ tree: JSONValue, _ settings: MachineSettings) -> JSONValue {
        guard var object = tree.objectValue else { return tree }
        object["timers"] = encode(settings.timerSlots)
        object["popups"] = encode(settings.popupSlots)
        return .object(object)
    }

    /// The settings as an edit leaves them, checked for what the table alone
    /// can't say: what this Mac allows (`MachineChecks`), and the parts that
    /// a whole record's value would otherwise change behind its path.
    func checkMachine(old: MachineSettings, _ new: MachineSettings) throws {
        // Spec 5 §3 as corrected 2026-11-29 — "1 to 16 slots of each, else `badValue`".
        for (name, count) in [("timer", new.timers), ("popup", new.popups)] where !(1...16).contains(count) {
            throw reject(.badValue, "a machine has 1 to 16 \(name) slots")
        }
        if new.network.apiToken != old.network.apiToken {
            throw reject(.readOnlyField, "the machine's network.apiToken names where the token lives and is never edited")
        }
        if new.tracking.chase != old.tracking.chase { throw reject(.notInV1, "chase waits for timecode, after v1") }
        guard !context.restoring else { return }
        // Spec 8 §2 — "setting `mediaRoot` anywhere else is refused with `badValue`"; Spec 10 §11 as corrected
        // 2026-11-28 — "The media root is sent as the path from the machine root".
        if new.mediaRoot != old.mediaRoot, let places = context.checks.places {
            guard !new.mediaRoot.isEmpty else { throw reject(.badValue, "the media root is a folder's path") }
            let resolved = Editor.resolve(new.mediaRoot, from: context.checks.machineRoot)
            if let problem = places.problem(with: resolved) {
                throw reject(.badValue, "media may not live at \(resolved): it \(problem.description)")
            }
        }
        // Spec 6 §4 — the fallback font is one the engine resolves (the `fonts` query, Spec 10 §3).
        if new.fallbackFont != old.fallbackFont, let fonts = context.checks.fonts, !fonts.contains(new.fallbackFont) {
            throw reject(.badValue, "no font is named \(new.fallbackFont) here; the fonts query lists the ones there are")
        }
        if new.timeZone != old.timeZone, let zones = context.checks.timeZones, !zones.contains(new.timeZone) {
            throw reject(.badValue, "\(new.timeZone) isn't a time zone this Mac knows; name one such as America/New_York")
        }
    }

    /// A path the machine settings hold, as an absolute path: an absolute
    /// one as it is, a relative one from the machine root, with `.` and `..`
    /// parts taken out. Without a machine root a relative path stays relative,
    /// and `MediaPlaces` says it can't be checked.
    static func resolve(_ path: String, from root: String?) -> String {
        let joined: String
        if path.hasPrefix("/") {
            joined = path
        } else if let root {
            joined = (root.hasSuffix("/") ? root : root + "/") + path
        } else {
            return path
        }
        var parts: [Substring] = []
        for part in joined.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}
