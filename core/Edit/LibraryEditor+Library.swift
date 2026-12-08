// OCore — Spec 5 §3 and §6 for `library.json` (Area 25): `edit library
// sectionHues.KEY NAME`, a section name's hue for the whole library. A library
// object, so refused on a `readOnlyMasters` machine (Spec 5 §7).

import Foundation

extension Editor {
    /// Spec 5 §3 as corrected 2026-12-07 — "`library` for `library.json`,
    /// whose one editable part is a section name's hue by its key: `edit
    /// library sectionHues.chorus violet`, and `edit library unset
    /// sectionHues.chorus` for Automatic (Spec 7 §2)." Spec 7 §2 — the name's
    /// hue is "shared by every list in the library and so by every campus".
    mutating func editLibrary(_ action: EditAction) throws -> (EditCommand, EditCommand?) {
        let logged = EditCommand(.library, action)
        switch action {
        case .set, .unset: break
        default: throw reject(.badValue, "\(action.verb) does not apply to library.json; set a section name's hue in it")
        }
        // Spec 5 §6, check 4 as corrected 2026-12-07 — "a key in `library.json`'s `sectionHues` a name's key as Spec 7
        // §2 makes it, never empty": a value check, so `badValue` rather than an unknown path.
        if let path = action.partPath, let parsed = EditPath(path), parsed.components.first == "sectionHues", parsed.components.count == 2 {
            let key = parsed.components[1]
            guard !key.isEmpty, SectionHue.key(key) == key else {
                throw reject(.badValue, "a section name's key has no case, spaces, hyphens, underscores or number at its end: \(SectionHue.key(key)), not \(key)")
            }
        }
        let old = library.info
        // The map is left out of the file while it is empty (Spec 1 §5), so an edit always finds it to put a key in.
        var tree = encode(old)
        if tree["sectionHues"] == nil { tree = tree.setting("sectionHues", to: .object([:])) }
        let part = try editPart(action, table: EditFields.library, tree: tree, of: "library.json", owner: nil)
        guard let inverse = part.inverse else { return (logged, nil) }
        let updated: LibraryInfo = try read(part.tree, "library.json")
        guard updated != old else { return (logged, nil) }
        library.info = updated
        changes.append(LibraryChange(object: "library", address: [:], paths: [part.path]))
        return (logged, EditCommand(.library, inverse))
    }
}
