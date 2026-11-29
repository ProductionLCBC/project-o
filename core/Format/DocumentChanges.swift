// OCore — Spec 1 §5 and Spec 5 §2: which documents an applied edit changed,
// so the writer saves each one on its own.

import Foundation

/// Spec 1 §5 — "Saves are debounced per document": one document the writer
/// saves on its own. These are the documents the edits change, directly or
/// through the references a renumber or swap rewrites (Spec 1 §4): list
/// masters, macros of either root, playlists, local copies and the key
/// bindings (Area 9); the library's catalogs and presets, and the machine's
/// stacks, outputs and settings (Area 14, Spec 7 §7). Audio outputs and
/// inputs come with Area 17. Spec 8 §2 — the two media indexes, which media
/// edits, imports and the walk change through the one queue.
public enum DocumentRef: Hashable, Sendable, CustomStringConvertible {
    case list(UUID)
    case libraryMacro(Int)
    case playlist(UUID)
    case localList(UUID)
    case machineMacro(Int)
    case keys
    /// `library/media-index.json` (Spec 1 §7).
    case mediaIndex
    /// `machine/media-local.json` (Spec 1 §7).
    case mediaLocal
    /// Spec 9 §6 — the documents a snapshot restore replaces that no edit
    /// changes yet: `library.json`, the five catalogs and the presets.
    case libraryInfo
    case channels
    case textStyles
    case grades
    case transitions
    case audioTransitions
    case preset(Int)
    /// `machine/stacks.json` (Spec 1 §3), which stack and slot edits change.
    case stacks
    /// `machine/outputs.json`: an output's default stack and transitions (Spec 11 §6), and since Area 17 the rest
    /// of it (Spec 10 §11).
    case outputs
    /// `machine/audio-outputs.json` (Spec 1 §3), which Settings edits (Spec 10 §11, Area 17).
    case audioOutputs
    /// `machine/machine.json`: the settings a renumber's rewritten references
    /// reach, the drop channels, the thumbnail stack and the startup and
    /// shutdown macros (Spec 1 §4).
    case machineSettings

    public var description: String {
        switch self {
        case .libraryInfo: return "the library's name"
        case .channels: return "the channels"
        case .textStyles: return "the text styles"
        case .grades: return "the grades"
        case .transitions: return "the transitions"
        case .audioTransitions: return "the audio transitions"
        case .preset(let number): return "preset \(number)"
        case .list(let uuid): return "list " + uuid.uuidString.lowercased()
        case .libraryMacro(let number): return "macro \(number)"
        case .playlist(let uuid): return "playlist " + uuid.uuidString.lowercased()
        case .localList(let uuid): return "local copy " + uuid.uuidString.lowercased()
        case .machineMacro(let number): return "machine macro \(number)"
        case .keys: return "key bindings"
        case .mediaIndex: return "the library media index"
        case .mediaLocal: return "the machine media index"
        case .stacks: return "the stacks"
        case .outputs: return "the outputs"
        case .audioOutputs: return "the audio outputs"
        case .machineSettings: return "the machine settings"
        }
    }

    /// The document lives in the library root (else the machine root).
    public var inLibrary: Bool {
        switch self {
        case .list, .libraryMacro, .mediaIndex, .libraryInfo, .channels, .textStyles, .grades, .transitions, .audioTransitions, .preset:
            return true
        case .playlist, .localList, .machineMacro, .keys, .mediaLocal, .stacks, .outputs, .audioOutputs, .machineSettings: return false
        }
    }
}

/// Spec 5 §2 — "The engine writes a changed document": the documents that
/// differ between the roots before an applied group and after it, created
/// ones included, in the roots' order. A deleted document isn't among them:
/// its file goes by the edit's `StructureChange`. A move alone isn't either:
/// "Moving a list or a folder is a rename on disk, not a save" (Spec 7 §2).
public enum DocumentChanges {
    /// Spec 5 §2 — the documents that differ from `old` to `new`, in the
    /// roots' order: what the writer saves after an applied group.
    public static func between(_ old: (library: Library, machine: Machine),
                               _ new: (library: Library, machine: Machine)) -> [DocumentRef] {
        var out: [DocumentRef] = []
        let lists = Dictionary(old.library.lists.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        for list in new.library.lists where lists[list.uuid] != list { out.append(.list(list.uuid)) }
        let macros = Dictionary(old.library.macros.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        for macro in new.library.macros where macros[macro.number] != macro { out.append(.libraryMacro(macro.number)) }
        let playlists = Dictionary(old.machine.playlists.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        for playlist in new.machine.playlists where playlists[playlist.uuid] != playlist { out.append(.playlist(playlist.uuid)) }
        let locals = Dictionary(old.machine.localLists.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        for list in new.machine.localLists where locals[list.uuid] != list { out.append(.localList(list.uuid)) }
        let machineMacros = Dictionary(old.machine.macros.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        for macro in new.machine.macros where machineMacros[macro.number] != macro { out.append(.machineMacro(macro.number)) }
        // Spec 10 §11 — the key bindings, and the keys document's own unknown keys (Area 17).
        if old.machine.keys != new.machine.keys || old.machine.documentExtras[.keys] != new.machine.documentExtras[.keys] { out.append(.keys) }
        if old.library.mediaIndex != new.library.mediaIndex { out.append(.mediaIndex) }
        if old.machine.mediaLocal != new.machine.mediaLocal { out.append(.mediaLocal) }
        // Spec 9 §6 — what only a snapshot restore changes until the areas that edit them (Spec 7 §7).
        if old.library.info != new.library.info { out.append(.libraryInfo) }
        if old.library.channels != new.library.channels || old.library.documentExtras[.channels] != new.library.documentExtras[.channels] {
            out.append(.channels)
        }
        if old.library.textStyles != new.library.textStyles || old.library.documentExtras[.textStyles] != new.library.documentExtras[.textStyles] {
            out.append(.textStyles)
        }
        if old.library.grades != new.library.grades || old.library.documentExtras[.grades] != new.library.documentExtras[.grades] {
            out.append(.grades)
        }
        if old.library.transitions != new.library.transitions
            || old.library.documentExtras[.transitions] != new.library.documentExtras[.transitions] {
            out.append(.transitions)
        }
        if old.library.audioTransitions != new.library.audioTransitions
            || old.library.documentExtras[.audioTransitions] != new.library.documentExtras[.audioTransitions] {
            out.append(.audioTransitions)
        }
        let presets = Dictionary(old.library.presets.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        for preset in new.library.presets where presets[preset.number] != preset { out.append(.preset(preset.number)) }
        // Spec 11 §6 — what the stack editor edits, and what a renumber rewrites in the machine root.
        if old.machine.stacks != new.machine.stacks || old.machine.documentExtras[.stacks] != new.machine.documentExtras[.stacks] {
            out.append(.stacks)
        }
        if old.machine.outputs != new.machine.outputs || old.machine.documentExtras[.outputs] != new.machine.documentExtras[.outputs] {
            out.append(.outputs)
        }
        // Spec 10 §11 — what Settings' Audio outputs page edits (Area 17).
        if old.machine.audioOutputs != new.machine.audioOutputs
            || old.machine.documentExtras[.audioOutputs] != new.machine.documentExtras[.audioOutputs] {
            out.append(.audioOutputs)
        }
        if old.machine.settings != new.machine.settings || old.machine.documentExtras[.machine] != new.machine.documentExtras[.machine] {
            out.append(.machineSettings)
        }
        return out
    }

    /// Spec 5 §2 — whether the roots hold the document, so a write is still
    /// wanted: a document an edit deleted is removed, not saved.
    public static func exists(_ ref: DocumentRef, library: Library, machine: Machine) -> Bool {
        switch ref {
        case .list(let uuid): return library.list(uuid: uuid) != nil
        case .libraryMacro(let number): return library.macro(number) != nil
        case .playlist(let uuid): return machine.playlist(uuid: uuid) != nil
        case .localList(let uuid): return machine.localList(uuid: uuid) != nil
        case .machineMacro(let number): return machine.macro(number) != nil
        case .preset(let number): return library.preset(number) != nil
        case .keys, .mediaIndex, .mediaLocal, .libraryInfo, .channels, .textStyles, .grades, .transitions, .audioTransitions,
             .stacks, .outputs, .audioOutputs, .machineSettings:
            return true
        }
    }
}
