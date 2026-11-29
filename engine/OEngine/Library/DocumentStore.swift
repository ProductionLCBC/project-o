// OEngine — Spec 5 §2, writing: the control thread's side of the writer.

import Foundation
import OCore

/// Spec 5 §2 — "The engine writes a changed document with Spec 1 §5's atomic
/// write within one second of each change, and at most once a second ...
/// Typing therefore writes at most once a second, and the last keystroke
/// always lands." The control thread's bookkeeping: which documents have
/// unwritten edits, when each may be written next, and the plan of each
/// write, Spec 1 §4's version cadence included (`SavePlanner`), so "A list's
/// version rises in memory, on the control thread, and the background queue
/// only carries out the plans". An edit's file work (folders, moves, deletes)
/// is queued at once, in the order the edit made it (Spec 7 §2).
///
/// Only the control thread touches it.
final class DocumentStore {
    /// Spec 5 §2 — "at most once a second".
    static let interval: Int64 = 1_000_000_000

    let writer: DocumentWriter
    let log: EngineLog
    private let wallMilliseconds: @Sendable () -> Int64
    /// Spec 9 §6 — the kept versions of every list.
    private(set) var kept: KeptVersions
    /// Documents with unwritten edits, and when the first of them was made.
    private(set) var dirty: [DocumentRef: MonotonicTime] = [:]
    private var lastIssued: [DocumentRef: MonotonicTime] = [:]
    /// The sequence number of the last piece of work queued for each document.
    private(set) var issuedSeq: [DocumentRef: Int] = [:]
    /// Documents with a file on disk: loaded, or written since.
    private var onDisk: Set<DocumentRef>
    /// Spec 7 §3 — where each playlist's file is. A retitled playlist's
    /// `documentPaths` names its new file before the save renames it.
    private var playlistFiles: [UUID: String]
    private var reverts: [Int: Revert] = [:]
    private var failing: Set<DocumentRef> = []
    /// Spec 5 §10 — documents whose writes, or whose files' removal, the
    /// queue hasn't reported yet: unwritten edits, for a scan.
    private var inFlight: Set<DocumentRef> = []
    private var removing: Set<DocumentRef> = []
    /// Spec 7 §2 — spare files and the three-second window.
    private(set) var reload: ReloadState
    /// Spec 9 §2 — the arriving files kept since the control loop last asked,
    /// for its `conflict` notes: the document that lost and where the
    /// arriving file was kept, each by its root and path.
    private var keptConflicts: [(document: String, kept: String)] = []

    /// The conflicts kept since this was last asked.
    func takeKeptConflicts() -> [(document: String, kept: String)] {
        defer { keptConflicts.removeAll() }
        return keptConflicts
    }

    /// Spec 5 §8 — "When a document is reloaded from disk (§10), every undo
    /// and redo step that touches it is dropped": the documents a reload
    /// changed or took away since this was last asked.
    private var reloaded: Set<DocumentRef> = []
    /// Spec 9 §7 — what every writer knows of the disk. Set once, at launch.
    var status: DiskStatus?
    /// When the waiting documents were last tried on a full disk.
    private var lastFullTry: MonotonicTime?

    /// Spec 9 §7 — the `saving` topic's `unsaved`: "the documents waiting to
    /// be written past their second", with those whose write failed.
    func unsavedCount(now: MonotonicTime) -> Int {
        var refs = failing
        for (ref, since) in dirty where now - since > Self.interval { refs.insert(ref) }
        return refs.count
    }
    /// Spec 9 §6 (plan) — what scans found while a restore was read, in order.
    private var heldScans: [DiskDelta] = []

    func takeReloaded() -> Set<DocumentRef> {
        defer { reloaded.removeAll() }
        return reloaded
    }

    /// What a planned save changed in memory, put back if it fails.
    private struct Revert {
        var ref: DocumentRef
        var recorded: String?
        var planned: String
        var wasOnDisk: Bool
    }

    init(writer: DocumentWriter, library: Library, machine: Machine, kept: KeptVersions, reload: ReloadState, log: EngineLog,
         wallMilliseconds: @escaping @Sendable () -> Int64) {
        self.writer = writer
        self.kept = kept
        self.reload = reload
        self.log = log
        self.wallMilliseconds = wallMilliseconds
        var onDisk: Set<DocumentRef> = [.keys, .mediaIndex, .mediaLocal, .libraryInfo, .channels, .textStyles, .grades, .transitions,
                                        .audioTransitions, .stacks, .outputs, .audioOutputs, .machineSettings]
        for preset in library.presets where library.documentPaths["preset/\(preset.number)"] != nil { onDisk.insert(.preset(preset.number)) }
        for list in library.lists where library.documentPaths[FileLayout.documentKey(list: list.uuid)] != nil { onDisk.insert(.list(list.uuid)) }
        for macro in library.macros where library.documentPaths["macro/\(macro.number)"] != nil { onDisk.insert(.libraryMacro(macro.number)) }
        for macro in machine.macros where machine.documentPaths["macro/\(macro.number)"] != nil { onDisk.insert(.machineMacro(macro.number)) }
        var playlistFiles: [UUID: String] = [:]
        for playlist in machine.playlists {
            guard let path = machine.documentPaths[FileLayout.documentKey(playlist: playlist.uuid)] else { continue }
            onDisk.insert(.playlist(playlist.uuid))
            playlistFiles[playlist.uuid] = path
        }
        for list in machine.localLists where machine.documentPaths[Self.localKey(list.uuid)] != nil { onDisk.insert(.localList(list.uuid)) }
        self.onDisk = onDisk
        self.playlistFiles = playlistFiles
    }

    static func localKey(_ uuid: UUID) -> String {
        "local/" + uuid.uuidString.lowercased()
    }

    // MARK: - What is waiting (Spec 9 §7)

    /// Spec 9 §7 — the documents with edits that aren't on disk: changed and
    /// not yet handed to the queue, handed and not yet reported, or failed.
    var waiting: Set<DocumentRef> {
        Set(dirty.keys).union(inFlight).union(failing)
    }

    /// Spec 9 §2 and §7 — the documents the engine "couldn't write", for the
    /// `stop` note's `unsaved` and the answer to the request that stopped it:
    /// each by its root and its path in it, as a snapshot names documents
    /// (Spec 9 §3), sorted.
    func unsaved(library: Library, machine: Machine) -> [String] {
        waiting.map { path(of: $0, library: library, machine: machine) }.sorted()
    }

    /// A document's file, by its root and its path in it.
    func path(of ref: DocumentRef, library: Library, machine: Machine) -> String {
        switch ref {
        case .list(let uuid):
            let path = library.documentPaths[FileLayout.documentKey(list: uuid)] ?? library.list(uuid: uuid).map { FileLayout.path(for: .list($0)) }
            return "library/" + (path ?? "lists/" + uuid.uuidString.lowercased())
        case .libraryMacro(let number):
            return "library/" + (library.documentPaths["macro/\(number)"] ?? library.macro(number).map { FileLayout.path(for: .macro($0)) } ?? "macros/\(number)")
        case .playlist(let uuid):
            let path = playlistFiles[uuid] ?? machine.documentPaths[FileLayout.documentKey(playlist: uuid)]
            return "machine/" + (path ?? "playlists/" + uuid.uuidString.lowercased())
        case .localList(let uuid):
            return "machine/" + (machine.documentPaths[Self.localKey(uuid)] ?? "lists-local/" + uuid.uuidString.lowercased())
        case .machineMacro(let number):
            return "machine/" + (machine.documentPaths["macro/\(number)"] ?? machine.macro(number).map { FileLayout.path(for: .macro($0)) } ?? "macros/\(number)")
        case .keys:
            return "machine/" + FileLayout.path(for: .keys(machine.keys))
        case .mediaIndex:
            return "library/" + FileLayout.path(for: .mediaIndex(library.mediaIndex))
        case .mediaLocal:
            return "machine/" + FileLayout.path(for: .mediaLocal(machine.mediaLocal))
        case .libraryInfo: return "library/" + FileLayout.path(for: .library(library.info))
        case .channels: return "library/" + FileLayout.path(for: .channels(library.channels))
        case .textStyles: return "library/" + FileLayout.path(for: .textStyles(library.textStyles))
        case .grades: return "library/" + FileLayout.path(for: .grades(library.grades))
        case .transitions: return "library/" + FileLayout.path(for: .transitions(library.transitions))
        case .audioTransitions: return "library/" + FileLayout.path(for: .audioTransitions(library.audioTransitions))
        case .preset(let number):
            return "library/" + (library.documentPaths["preset/\(number)"] ?? library.preset(number).map { FileLayout.path(for: .preset($0)) }
                ?? "presets/\(number)")
        case .stacks: return "machine/" + FileLayout.path(for: .stacks(machine.stacks))
        case .outputs: return "machine/" + FileLayout.path(for: .outputs(machine.outputs))
        case .audioOutputs: return "machine/" + FileLayout.path(for: .audioOutputs(machine.audioOutputs))
        case .machineSettings: return "machine/" + FileLayout.path(for: .machine(machine.settings))
        }
    }

    // MARK: - Kept versions (Spec 9 §6)

    /// Spec 9 §6 — the lists with edits that aren't on disk, so a restore
    /// keeps the document in memory under a number of its own and not under
    /// the number of the file it differs from.
    var unwrittenLists: Set<UUID> {
        var lists: Set<UUID> = []
        for ref in waiting {
            if case .list(let uuid) = ref { lists.insert(uuid) }
        }
        return lists
    }

    /// Spec 9 §6 — versions the worker found in a list's folder that the
    /// engine didn't know, as a sync brings them after launch: "no save
    /// writes over a kept version", so they count from now.
    func noteKept(list uuid: UUID, versions: Set<Int>) {
        for version in versions where kept.lists[uuid]?[version] == nil { kept.lists[uuid, default: [:]][version] = 0 }
    }

    // MARK: - After an applied group

    /// Spec 5 §2 — the documents an applied group changed have unwritten
    /// edits from now; its file work goes to the queue at once, in order. A
    /// document whose file the group removed and then made again is written
    /// as a new file.
    func noteEdits(before: (library: Library, machine: Machine), library: Library, machine: Machine,
                   executed: [ExecutedCommand], now: MonotonicTime) {
        for ref in DocumentChanges.between(before, (library, machine)) where dirty[ref] == nil {
            dirty[ref] = now
        }
        var removed: [DocumentRef] = []
        for line in executed where line.result == .ok {
            for change in line.structure {
                if let ref = queue(change) { removed.append(ref) }
            }
        }
        for ref in removed where DocumentChanges.exists(ref, library: library, machine: machine) && dirty[ref] == nil {
            dirty[ref] = now
        }
        followNumbers(library: library, machine: machine)
    }

    /// Spec 5 §2 — "a renumbered object ... renames its file": a preset or a
    /// macro is named here by its number, and the edit that changed the
    /// number carried its file's path to the new one (`documentPaths`). So the
    /// file on disk belongs to the new number from now, and its next save
    /// renames it, where a document with no file would be written beside it.
    private func followNumbers(library: Library, machine: Machine) {
        for ref in Array(onDisk) {
            switch ref {
            case .preset(let number) where library.documentPaths["preset/\(number)"] == nil: onDisk.remove(ref)
            case .libraryMacro(let number) where library.documentPaths["macro/\(number)"] == nil: onDisk.remove(ref)
            case .machineMacro(let number) where machine.documentPaths["macro/\(number)"] == nil: onDisk.remove(ref)
            default: break
            }
        }
        for preset in library.presets where library.documentPaths["preset/\(preset.number)"] != nil { onDisk.insert(.preset(preset.number)) }
        for macro in library.macros where library.documentPaths["macro/\(macro.number)"] != nil { onDisk.insert(.libraryMacro(macro.number)) }
        for macro in machine.macros where machine.documentPaths["macro/\(macro.number)"] != nil { onDisk.insert(.machineMacro(macro.number)) }
    }

    /// The file a per-object document is saved from, which the save renames
    /// to the document's own name: nil when the document has no file yet, and
    /// nil when its old name is the name another document of its kind is
    /// about to take. Two presets with one label that swap numbers each have
    /// the other's old name; each is then written whole under its own, and
    /// neither save moves the file the other just wrote.
    private func fileToRename(_ ref: DocumentRef, recorded: String?, others: [String]) -> String? {
        guard onDisk.contains(ref), let recorded, !others.contains(recorded) else { return nil }
        return recorded
    }

    /// Spec 7 §2 — one structure change as file operations; the document
    /// whose file it removed, if any. A list or playlist never written yet
    /// has no file to move or remove.
    private func queue(_ change: StructureChange) -> DocumentRef? {
        switch change {
        case .makeFolder(let path):
            submit(change, .library, [.makeFolder(path: "lists/" + path)])
        case .renameFolder(let from, let to):
            submit(change, .library, [.renameFolder(from: "lists/" + from, to: "lists/" + to)])
        case .removeFolder(let path):
            submit(change, .library, [.removeFolder(path: "lists/" + path)])
        case .moveList(let uuid, let from, let to):
            if onDisk.contains(.list(uuid)) { submit(change, .library, [.move(from: from, to: to)]) }
        case .removeList(let uuid, let path):
            dirty.removeValue(forKey: .list(uuid))
            reload.pending.removeValue(forKey: uuid)
            guard onDisk.remove(.list(uuid)) != nil else { return nil }
            removing.insert(.list(uuid))
            submit(change, .library, [.remove(path: path)])
            return .list(uuid)
        case .removePlaylist(let uuid, let path):
            dirty.removeValue(forKey: .playlist(uuid))
            let file = playlistFiles.removeValue(forKey: uuid) ?? path
            guard onDisk.remove(.playlist(uuid)) != nil else { return nil }
            removing.insert(.playlist(uuid))
            submit(change, .machine, [.remove(path: file)])
            return .playlist(uuid)
        case .keepVersion(let uuid, let version, let data):
            // Spec 9 §6 — "in the same write as the restored list and ahead of it": kept now, and the
            // list's own save is due in this build, whatever its last write's second says.
            kept.lists[uuid, default: [:]][version] = wallMilliseconds()
            lastIssued.removeValue(forKey: .list(uuid))
            submit(change, .library, [.create(path: FileLayout.versionPath(list: uuid, version: version), data: data)])
        case .removeDocument(let ref, let path):
            dirty.removeValue(forKey: ref)
            if case .localList(let uuid) = ref { reload.pending.removeValue(forKey: uuid) }
            guard onDisk.remove(ref) != nil else { return nil }
            removing.insert(ref)
            submit(change, ref.inLibrary ? .library : .machine, [.remove(path: path)])
            return ref
        }
        return nil
    }

    private func submit(_ change: StructureChange, _ root: DocumentWriter.Root, _ operations: [FileOperation]) {
        writer.submit(.structure(change, root, operations))
    }

    // MARK: - Writing what is due

    /// Spec 5 §2 — write every document whose unwritten edits are due: at
    /// once when it hasn't been written for a second, else a second after its
    /// last write. `everything` writes them all now (the engine stops). A
    /// list whose file went within the last three seconds waits to see
    /// whether it moved (Spec 7 §2). Returns whether the roots changed: a
    /// list's version, a file's name.
    @discardableResult
    ///
    /// Spec 9 §7 — "Edits keep applying, and the documents they change wait
    /// to be written (choice G-10). Every 30 seconds the engine tries the
    /// waiting writes again": while the disk is full, every waiting document
    /// is tried together, thirty seconds after the last try.
    func writeDue(library: inout Library, machine: inout Machine, now: MonotonicTime, everything: Bool = false) -> Bool {
        var retry = false
        if status?.full == true, !everything {
            guard let last = lastFullTry else {
                lastFullTry = now
                return false
            }
            guard now - last >= DiskStatus.retryInterval else { return false }
            lastFullTry = now
            retry = true
        } else {
            lastFullTry = nil
        }
        let due = dirty.filter { ref, _ in
            if case .list(let uuid) = ref, reload.pending[uuid] != nil, !everything { return false }
            return everything || retry || lastIssued[ref].map { now - $0 >= Self.interval } ?? true
        }
        guard !due.isEmpty else { return false }
        var changed = false
        for (ref, _) in due.sorted(by: { ($0.value, $0.key.description) < ($1.value, $1.key.description) }) {
            dirty.removeValue(forKey: ref)
            guard DocumentChanges.exists(ref, library: library, machine: machine) else { continue }
            write(ref, library: &library, machine: &machine)
            lastIssued[ref] = now
            changed = true
        }
        return changed
    }

    private func write(_ ref: DocumentRef, library: inout Library, machine: inout Machine) {
        switch ref {
        case .list(let uuid):
            guard let index = library.lists.firstIndex(where: { $0.uuid == uuid }) else { return }
            let key = FileLayout.documentKey(list: uuid)
            let recorded = library.documentPaths[key]
            let current = onDisk.contains(ref) ? recorded : nil
            // Spec 1 §4 — the version rises here, before the write happens.
            let save = SavePlanner.saveList(library.lists[index], currentPath: current,
                                            folder: recorded.map(FileLayout.folder(ofListPath:)) ?? "",
                                            kept: kept, now: wallMilliseconds(), taken: Self.takenListPaths(library, except: uuid))
            library.lists[index] = save.list
            library.documentPaths[key] = save.path
            kept = save.kept
            issue(ref, .library, save.plan.operations, path: save.path, recorded: recorded, wasOnDisk: current != nil)
        case .playlist(let uuid):
            guard let playlist = machine.playlist(uuid: uuid) else { return }
            let key = FileLayout.documentKey(playlist: uuid)
            let target = machine.documentPaths[key] ?? FileLayout.playlistPath(for: playlist, taken: Self.takenPlaylistPaths(machine, except: uuid))
            machine.documentPaths[key] = target
            // Spec 7 §3 — the file keeps its name until the title changes; then the save renames it.
            let file = onDisk.contains(ref) ? playlistFiles[uuid] : nil
            var operations: [FileOperation] = []
            if let file, file != target { operations.append(.move(from: file, to: target)) }
            operations.append(.replace(path: target, data: Writer.data(for: .playlist(playlist))))
            issue(ref, .machine, operations, path: target, recorded: file, wasOnDisk: file != nil)
            playlistFiles[uuid] = target
        case .localList(let uuid):
            // A local copy is never edited in v1; a renumber's rewritten reference saves it where its file is.
            guard let list = machine.localList(uuid: uuid) else { return }
            let path = machine.documentPaths[Self.localKey(uuid)] ?? FileLayout.path(for: .list(list))
            machine.documentPaths[Self.localKey(uuid)] = path
            let data = Writer.data(for: .list(list), extras: machine.documentExtras[.list] ?? [:])
            issue(ref, .machine, [.replace(path: path, data: data)], path: path, recorded: path, wasOnDisk: onDisk.contains(ref))
        case .libraryMacro(let number):
            guard let macro = library.macro(number) else { return }
            let recorded = library.documentPaths["macro/\(number)"]
            let others = library.macros.filter { $0.number != number }.map { FileLayout.path(for: .macro($0)) }
            let plan = Writer.save(.macro(macro), extras: library.documentExtras[.macro] ?? [:],
                                   currentPath: fileToRename(ref, recorded: recorded, others: others))
            let path = FileLayout.path(for: .macro(macro))
            library.documentPaths["macro/\(number)"] = path
            issue(ref, .library, plan.operations, path: path, recorded: recorded, wasOnDisk: onDisk.contains(ref))
        case .machineMacro(let number):
            guard let macro = machine.macro(number) else { return }
            let recorded = machine.documentPaths["macro/\(number)"]
            let others = machine.macros.filter { $0.number != number }.map { FileLayout.path(for: .macro($0)) }
            let plan = Writer.save(.macro(macro), extras: machine.documentExtras[.macro] ?? [:],
                                   currentPath: fileToRename(ref, recorded: recorded, others: others))
            let path = FileLayout.path(for: .macro(macro))
            machine.documentPaths["macro/\(number)"] = path
            issue(ref, .machine, plan.operations, path: path, recorded: recorded, wasOnDisk: onDisk.contains(ref))
        case .keys:
            let plan = Writer.save(.keys(machine.keys), extras: machine.documentExtras[.keys] ?? [:])
            issue(ref, .machine, plan.operations, path: FileLayout.path(for: .keys(machine.keys)), recorded: nil, wasOnDisk: true)
        case .mediaIndex:
            // Spec 1 §7 — the library index is "written only by machines in writable library mode".
            guard machine.settings.libraryMode == .writable else {
                log.error("the library media index changed on a readOnlyMasters machine; it is not written")
                return
            }
            let plan = Writer.save(.mediaIndex(library.mediaIndex), extras: library.documentExtras[.mediaIndex] ?? [:])
            issue(ref, .library, plan.operations, path: FileLayout.path(for: .mediaIndex(library.mediaIndex)), recorded: nil, wasOnDisk: true)
        case .mediaLocal:
            let plan = Writer.save(.mediaLocal(machine.mediaLocal), extras: machine.documentExtras[.mediaLocal] ?? [:])
            issue(ref, .machine, plan.operations, path: FileLayout.path(for: .mediaLocal(machine.mediaLocal)), recorded: nil, wasOnDisk: true)
        case .libraryInfo: issueCatalog(ref, .library(library.info), library)
        case .channels: issueCatalog(ref, .channels(library.channels), library)
        case .textStyles: issueCatalog(ref, .textStyles(library.textStyles), library)
        case .grades: issueCatalog(ref, .grades(library.grades), library)
        case .transitions: issueCatalog(ref, .transitions(library.transitions), library)
        case .audioTransitions: issueCatalog(ref, .audioTransitions(library.audioTransitions), library)
        case .preset(let number):
            guard let preset = library.preset(number) else { return }
            let recorded = library.documentPaths["preset/\(number)"]
            let others = library.presets.filter { $0.number != number }.map { FileLayout.path(for: .preset($0)) }
            let plan = Writer.save(.preset(preset), currentPath: fileToRename(ref, recorded: recorded, others: others))
            let path = FileLayout.path(for: .preset(preset))
            library.documentPaths["preset/\(number)"] = path
            issue(ref, .library, plan.operations, path: path, recorded: recorded, wasOnDisk: onDisk.contains(ref))
        case .stacks: issueMachine(ref, .stacks(machine.stacks), machine)
        case .outputs: issueMachine(ref, .outputs(machine.outputs), machine)
        case .audioOutputs: issueMachine(ref, .audioOutputs(machine.audioOutputs), machine)
        case .machineSettings: issueMachine(ref, .machine(machine.settings), machine)
        }
    }

    /// Spec 5 §2 — one of the machine's single documents (`stacks.json`,
    /// `outputs.json`, `machine.json`), which an edit changes, at its fixed name.
    private func issueMachine(_ ref: DocumentRef, _ document: Document, _ machine: Machine) {
        let plan = Writer.save(document, extras: machine.documentExtras[document.kind] ?? [:])
        issue(ref, .machine, plan.operations, path: FileLayout.path(for: document), recorded: nil, wasOnDisk: true)
    }

    /// Spec 9 §6 — one of the library's single documents (`library.json`, a
    /// catalog), which a snapshot restore replaces, at its fixed name.
    private func issueCatalog(_ ref: DocumentRef, _ document: Document, _ library: Library) {
        let plan = Writer.save(document, extras: library.documentExtras[document.kind] ?? [:])
        issue(ref, .library, plan.operations, path: FileLayout.path(for: document), recorded: nil, wasOnDisk: true)
    }

    private func issue(_ ref: DocumentRef, _ root: DocumentWriter.Root, _ operations: [FileOperation], path: String,
                       recorded: String?, wasOnDisk: Bool) {
        let seq = writer.submit(.save(ref, root, operations, path: path))
        reverts[seq] = Revert(ref: ref, recorded: recorded, planned: path, wasOnDisk: wasOnDisk)
        issuedSeq[ref] = seq
        inFlight.insert(ref)
        onDisk.insert(ref)
    }

    /// Spec 7 §2 — "Other files are never replaced": the paths other files
    /// under `lists/` hold.
    static func takenListPaths(_ library: Library, except uuid: UUID) -> Set<String> {
        var taken = Set(library.otherFiles.filter { $0.hasPrefix("lists/") })
        let own = FileLayout.documentKey(list: uuid)
        for (key, path) in library.documentPaths where key.hasPrefix("list/") && key != own { taken.insert(path) }
        return taken
    }

    static func takenPlaylistPaths(_ machine: Machine, except uuid: UUID) -> Set<String> {
        var taken = Set(machine.otherFiles.filter { $0.hasPrefix("playlists/") })
        let own = FileLayout.documentKey(playlist: uuid)
        for (key, path) in machine.documentPaths where key.hasPrefix("playlist/") && key != own { taken.insert(path) }
        return taken
    }

    // MARK: - What the writer reported

    /// The queue's reports since the last build, in the order it made them.
    /// A failed write is logged once and tried again a second later, the
    /// document named where its file still is; a list move that failed
    /// leaves the list where it was (Spec 7 §2: "a move onto one is
    /// refused"). Kept-version copies not made are forgotten. What a scan
    /// found is reloaded (Spec 5 §10), and the lists whose files have been
    /// gone three seconds are deleted. Returns what changed, for one
    /// `library` event with cause `file`.
    ///
    /// Spec 9 §6 (plan) — with `holdingScans`, while a restore is read, what
    /// a scan found waits ("An arriving file is looked at after the restore
    /// applies"); the queue's reports of its own writes are still taken in,
    /// so a document that was written isn't counted unwritten.
    func absorbReports(library: inout Library, machine: inout Machine, now: MonotonicTime, holdingScans: Bool = false) -> [LibraryChange] {
        var changes: [LibraryChange] = []
        if !holdingScans, !heldScans.isEmpty {
            let held = heldScans
            heldScans = []
            for delta in held {
                let outcome = DiskReload.apply(delta, library: library, machine: machine, state: reload,
                                               unwritten: Set(dirty.keys).union(inFlight), deleting: removing, now: now.nanoseconds)
                changes += adopt(outcome, library: &library, machine: &machine, now: now)
            }
        }
        for report in writer.takeReports() {
            switch report {
            case .saved(let seq, let ref, _, let skipped):
                reverts.removeValue(forKey: seq)
                inFlight.remove(ref)
                onDisk.insert(ref)
                // A write that landed after its file went brought the file back.
                if case .list(let uuid) = ref { reload.pending.removeValue(forKey: uuid) }
                for path in skipped {
                    for (uuid, versions) in KeptVersions.reading([path: 0]).lists {
                        for version in versions.keys { kept.lists[uuid]?[version] = nil }
                    }
                }
                if failing.remove(ref) != nil { log.info("wrote \(ref) again") }
            case .saveFailed(let seq, let ref, let reason):
                inFlight.remove(ref)
                if failing.insert(ref).inserted {
                    log.error("could not write \(ref): \(reason); trying again every \(status?.full == true ? "thirty seconds" : "second")")
                }
                if let revert = reverts.removeValue(forKey: seq) { putBack(revert, library: &library, machine: &machine) }
                if dirty[ref] == nil, DocumentChanges.exists(ref, library: library, machine: machine) { dirty[ref] = now }
            case .structured(_, let change):
                removing.subtract(Self.removed(by: change))
            case .structureFailed(_, let change, let reason):
                removing.subtract(Self.removed(by: change))
                log.error("\(DocumentWriter.describe(change)) failed on disk: \(reason)")
                // Spec 9 §6 — a version that wasn't kept isn't one a later restore can name.
                if case .keepVersion(let uuid, let version, _) = change { kept.lists[uuid]?[version] = nil }
                if case .moveList(let uuid, let from, _) = change, let list = library.list(uuid: uuid) {
                    library.documentPaths[FileLayout.documentKey(list: uuid)] = from
                    changes.append(LibraryChange(object: "list", address: ["list": .number(Double(list.number)),
                                                                           "listUuid": .string(uuid.uuidString.lowercased())]))
                }
            case .kept(let path, let about, let document):
                log.warning("\(about) changed on disk while the engine held unwritten edits: the arriving file is kept as \(path), and the engine's document is written")
                keptConflicts.append((document: document, kept: "machine/" + path))
            case .keepFailed(let about, let reason):
                log.error("\(about) changed on disk while the engine held unwritten edits, and the arriving file could not be kept: \(reason)")
            case .scanned(let delta):
                if holdingScans {
                    heldScans.append(delta)
                    continue
                }
                let outcome = DiskReload.apply(delta, library: library, machine: machine, state: reload,
                                               unwritten: Set(dirty.keys).union(inFlight), deleting: removing, now: now.nanoseconds)
                changes += adopt(outcome, library: &library, machine: &machine, now: now)
            }
        }
        if !reload.pending.isEmpty, !holdingScans {
            let outcome = DiskReload.expire(library: library, machine: machine, state: reload,
                                            unwritten: Set(dirty.keys).union(inFlight), now: now.nanoseconds)
            changes += adopt(outcome, library: &library, machine: &machine, now: now)
        }
        return LibraryChange.merged(changes)
    }

    static func removed(by change: StructureChange) -> [DocumentRef] {
        switch change {
        case .removeList(let uuid, _): return [.list(uuid)]
        case .removePlaylist(let uuid, _): return [.playlist(uuid)]
        case .removeDocument(let ref, _): return [ref]
        default: return []
        }
    }

    /// Spec 5 §10 — a reload's roots, its files' places, the arriving files
    /// kept in `conflicts/`, the documents the engine's edits win for written
    /// again, and both logged.
    private func adopt(_ outcome: ReloadOutcome, library: inout Library, machine: inout Machine, now: MonotonicTime) -> [LibraryChange] {
        reloaded.formUnion(DocumentChanges.between((library, machine), (outcome.library, outcome.machine)))
        reloaded.formUnion(outcome.gone)
        library = outcome.library
        machine = outcome.machine
        reload = outcome.state
        for ref in outcome.gone {
            onDisk.remove(ref)
            if case .playlist(let uuid) = ref { playlistFiles.removeValue(forKey: uuid) }
        }
        for (ref, path) in outcome.located {
            onDisk.insert(ref)
            if case .playlist(let uuid) = ref { playlistFiles[uuid] = path }
        }
        for conflict in outcome.conflicts {
            writer.submit(.keep(conflict.data, name: conflict.name, about: conflict.about, document: conflict.document))
        }
        for ref in outcome.rewrite where dirty[ref] == nil { dirty[ref] = now }
        for note in outcome.notes { log.info(note) }
        for warning in outcome.warnings { log.warning(warning) }
        return outcome.changes
    }

    /// A failed save's document is named where its file still is.
    private func putBack(_ revert: Revert, library: inout Library, machine: inout Machine) {
        if !revert.wasOnDisk { onDisk.remove(revert.ref) }
        switch revert.ref {
        case .list(let uuid):
            let key = FileLayout.documentKey(list: uuid)
            if let recorded = revert.recorded, library.documentPaths[key] == revert.planned { library.documentPaths[key] = recorded }
        case .playlist(let uuid):
            if playlistFiles[uuid] == revert.planned { playlistFiles[uuid] = revert.recorded }
        case .libraryMacro(let number):
            if let recorded = revert.recorded, library.documentPaths["macro/\(number)"] == revert.planned { library.documentPaths["macro/\(number)"] = recorded }
        case .machineMacro(let number):
            if let recorded = revert.recorded, machine.documentPaths["macro/\(number)"] == revert.planned { machine.documentPaths["macro/\(number)"] = recorded }
        case .preset(let number):
            if let recorded = revert.recorded, library.documentPaths["preset/\(number)"] == revert.planned { library.documentPaths["preset/\(number)"] = recorded }
        case .localList, .keys, .mediaIndex, .mediaLocal, .libraryInfo, .channels, .textStyles, .grades, .transitions, .audioTransitions,
             .stacks, .outputs, .audioOutputs, .machineSettings:
            break
        }
    }
}
