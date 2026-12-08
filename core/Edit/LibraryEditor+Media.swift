// OCore — Spec 5 §3 and §6, the defaults of media index entries, which Spec 7 §7 gives Area 8.

import Foundation

extension Editor {
    /// Spec 5 §3 — "Media index entries are named by id (`media sha256:…`).
    /// Only their `defaults` can be edited; the rest is read from the file
    /// (Spec 1 §7). An edit writes whichever index tier holds the entry: the
    /// library index, or the machine index for media that exists only on
    /// this machine (M11)." Spec 8 §5 — "after an edit changes
    /// `defaults.trimInMs`. The new in-point gives the poster a new name":
    /// a video's `poster` names the frame at its new in-point in the same
    /// edit, and the media worker then makes that frame and its tile.
    ///
    /// `set` takes a value of the field's type in its range (Spec 5 §6, check
    /// 4; Spec 2 §8's ±60 dB gain and ±1000 ms offset); a grade or channel it
    /// names exists (check 5). `unset` puts a field back to none (`loop` to
    /// false), as an import leaves it. Each inverts to `set` with the value
    /// before.
    mutating func editMedia(_ id: String, _ action: EditAction) throws -> (EditCommand, EditCommand?) {
        guard let (entry, tier) = MediaResolver.entry(for: id, library: library.mediaIndex, machine: machine.mediaLocal) else {
            throw reject(.unknownObject, "\(id) isn't in either media index")
        }
        let field: String
        let value: JSONValue
        switch action {
        case .set(let path, let given):
            field = try mediaField(path)
            value = given
        case .unset(let path):
            field = try mediaField(path)
            value = field == "loop" ? .bool(false) : .null
        default:
            throw reject(.badValue, "\(action.verb) doesn't apply to media: only its defaults are set and unset")
        }
        var defaults = entry.defaults
        let previous = Self.mediaDefault(field, of: defaults)
        try setMediaDefault(field, value, in: &defaults, of: entry)
        let logged = EditCommand(.media(id), action)
        guard defaults != entry.defaults else { return (logged, nil) }
        var updated = entry
        updated.defaults = defaults
        var paths = ["defaults." + field]
        if field == "trimInMs", updated.kind == .video, updated.poster != nil {
            updated.poster = MediaPosters.posterPath(of: updated)
            if updated.poster != entry.poster { paths.append("poster") }
        }
        switch tier {
        case .library:
            if let i = library.mediaIndex.position(of: id) { library.mediaIndex.entries[i] = updated }
        case .machine:
            if let i = machine.mediaLocal.position(of: id) { machine.mediaLocal.entries[i] = updated }
        }
        changes.append(LibraryChange(object: "media", address: ["media": .string(id)], paths: paths))
        return (logged, EditCommand(.media(id), .set(path: "defaults." + field, value: previous)))
    }

    /// Spec 5 §6, check 3 — the path names one of the defaults; the entry's
    /// other fields are "read from the file".
    func mediaField(_ path: String) throws -> String {
        let fields = ["trimInMs", "trimOutMs", "loop", "gain", "grade", "syncOffsetMs", "defaultChannel", "thumbnailMs", "end"]
        if path.hasPrefix("defaults.") {
            let field = String(path.dropFirst("defaults.".count))
            guard fields.contains(field) else { throw reject(.unknownPath, "a media item's defaults have no \(field)") }
            return field
        }
        let fromFile = ["id", "path", "kind", "size", "modified", "durationMs", "fps", "width", "height", "hasAudio", "hasAlpha",
                        "codec", "poster", "addedAt", "folder", "deletedAt", "defaults"]
        if fromFile.contains(path) {
            throw reject(.readOnlyField, "a media item's \(path) is read from its file; only its defaults are edited")
        }
        throw reject(.unknownPath, "a media item has no field \(path)")
    }

    /// A default's value as the index writes it.
    static func mediaDefault(_ field: String, of d: MediaDefaults) -> JSONValue {
        func number(_ n: Int?) -> JSONValue { n.map { .number(Double($0)) } ?? .null }
        switch field {
        case "trimInMs": return number(d.trimInMs)
        case "trimOutMs": return number(d.trimOutMs)
        case "loop": return .bool(d.loop)
        case "gain": return d.gain.map { .number($0) } ?? .null
        case "grade": return number(d.grade)
        case "syncOffsetMs": return number(d.syncOffsetMs)
        case "thumbnailMs": return number(d.thumbnailMs)
        case "end": return d.end.flatMap { try? JSONCoding.encode($0) } ?? .null
        default: return number(d.defaultChannel)
        }
    }

    /// Spec 8 §5 as corrected 2026-12-08 (Area 27) — "`defaults.end` is null or the end action a media write's `end` is
    /// (Spec 1 §6): `action` `hold` or `clear`; with `clear` only, a `transition` that applies to pixels (Spec 1 §2) with
    /// an `ms` of 0 or more, and an `offsetMs` of 0 or more and no longer than the item's `durationMs` where it has one.
    /// Anything else is refused with `badValue`, and a transition that doesn't exist with `unknownReference` (Spec 5
    /// §6)." On a still it is kept and does nothing (G-129).
    func endDefault(_ value: JSONValue, of entry: MediaEntry) throws -> EndAction? {
        if value.isNull { return nil }
        guard case .object = value, let end = try? JSONCoding.decode(EndAction.self, from: value) else {
            throw reject(.badValue, "defaults.end is null or an end action: action hold or clear, then with clear a transition and an offset")
        }
        guard end.isWellFormed else { throw reject(.badValue, "only an end action that clears has a transition and an offset") }
        if let t = end.transition {
            guard let transition = library.transition(t.ref) else { throw reject(.unknownReference, "there is no transition \(t.ref)") }
            guard transition.type.appliesToPixels else {
                throw reject(.badValue, "transition \(t.ref) applies to text only; a clear needs one that applies to pixels")
            }
            if let ms = t.ms, ms < 0 { throw reject(.badValue, "the clear's transition length is 0 or more") }
        }
        if let offset = end.offsetMs {
            guard offset >= 0 else { throw reject(.badValue, "defaults.end's offset is 0 or more") }
            if let duration = entry.durationMs, offset > duration {
                throw reject(.badValue, "defaults.end's offset \(offset) ms is longer than the item, \(duration) ms")
            }
        }
        return end
    }

    /// Spec 5 §6, checks 4 and 5 — one default, typed and range-checked.
    func setMediaDefault(_ field: String, _ value: JSONValue, in d: inout MediaDefaults, of entry: MediaEntry) throws {
        func integer() throws -> Int? {
            if value.isNull { return nil }
            guard let n = value.doubleValue, n.rounded() == n, abs(n) < 1e12 else {
                throw reject(.badValue, "defaults.\(field) is a whole number or null, not \(CommandPrinter.valueText(value))")
            }
            return Int(n)
        }
        switch field {
        case "trimInMs", "trimOutMs":
            let ms = try integer()
            if let ms {
                guard ms >= 0 else { throw reject(.badValue, "defaults.\(field) is 0 or more") }
                if let duration = entry.durationMs, ms > duration {
                    throw reject(.badValue, "defaults.\(field) \(ms) is past the item's end, \(duration) ms")
                }
            }
            if field == "trimInMs" { d.trimInMs = ms } else { d.trimOutMs = ms }
            if let inMs = d.trimInMs, let outMs = d.trimOutMs, outMs <= inMs {
                throw reject(.badValue, "the out-point \(outMs) ms comes before the in-point \(inMs) ms")
            }
        case "loop":
            guard let b = value.boolValue else { throw reject(.badValue, "defaults.loop is true or false") }
            d.loop = b
        case "gain":
            if value.isNull {
                d.gain = nil
            } else {
                guard let db = value.doubleValue, db >= -60, db <= 60 else { throw reject(.badValue, "defaults.gain is within ±60 dB, or null") }
                d.gain = db
            }
        case "grade":
            let n = try integer()
            if let n, library.grade(n) == nil { throw reject(.unknownReference, "there is no grade \(n)") }
            d.grade = n
        case "syncOffsetMs":
            let n = try integer()
            if let n, abs(n) > 1000 { throw reject(.badValue, "defaults.syncOffsetMs is within ±1000 ms, or null") }
            d.syncOffsetMs = n
        case "thumbnailMs":
            // Spec 8 §5 as corrected 2026-12-07 (Area 26) — "a whole number from 0 to the item's `durationMs`, or null,
            // and only a video has one".
            let ms = try integer()
            if let ms {
                guard entry.kind == .video else { throw reject(.badValue, "only a video has a thumbnail frame; this item is its own picture") }
                guard ms >= 0 else { throw reject(.badValue, "defaults.thumbnailMs is 0 or more") }
                if let duration = entry.durationMs, ms > duration {
                    throw reject(.badValue, "defaults.thumbnailMs \(ms) is past the item's end, \(duration) ms")
                }
            }
            d.thumbnailMs = ms
        case "end":
            d.end = try endDefault(value, of: entry)
        default:
            let n = try integer()
            if let n, library.channel(n) == nil { throw reject(.unknownReference, "there is no channel \(n)") }
            d.defaultChannel = n
        }
    }
}
