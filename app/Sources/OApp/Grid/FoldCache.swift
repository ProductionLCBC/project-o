// OApp — Spec 10 §6 and Spec 11 §4: the folds of the lists the window shows, kept until what they read changes.

import Foundation
import OCore

/// Spec 10 §6, "The chips" — "from the app's own fold of the list, made with
/// OCore's projection over the documents it holds". Spec 10 §18 as corrected
/// 2026-12-05 (Area 20) — "a list is folded once and kept; a changed list, a
/// catalog change to what its fold reads, and a media item going missing or
/// replaced fold it again, and an equal catalog at a new revision, a pool
/// tile, a thumbnail, a `live` or `channels` event and a search don't".
///
/// One cache serves the show grid, edit mode's grid (its list where it came
/// from) and the Cues and Text pages (Spec 11 §13 as corrected 2026-12-05:
/// "a store change folds each changed list at most once"). It is a reference
/// the window's model holds, read on the main thread; its lock only keeps it
/// sound if a caller ever reads it elsewhere.
///
/// What a fold reads, and so what makes the cache fold again:
///
/// - **the roots**: OCore's library and machine as `CueFold.roots` builds
///   them, from the catalog without its revision, its list summaries and
///   what couldn't be read, and from each media item without its pool tile
///   and its count of uses; built once while those compare equal;
/// - **the list itself**: its every cue. Two versions of each list are kept,
///   since the Text page folds its own copy while an edit waits, and the grid
///   the store's.
public final class FoldCache: @unchecked Sendable {
    /// What the roots are built from: the catalog and the media as far as a fold reads them.
    private struct Reads: Equatable {
        var catalog: Catalog
        var media: [Media]

        /// A media item as a fold reads it: the entry, its index, its presence and what replaced it.
        struct Media: Equatable {
            var entry: MediaEntry
            var index: String
            var presence: String
            var replacedBy: String?
        }

        /// The keys Spec 10 §3's `media` answer puts beside each index entry, which the entry, read from the same
        /// object, keeps among its unknown keys: a fold reads the item's own fields for them, or nothing.
        static let answerKeys = ["index", "presence", "replacedBy", "uses", "tile"]

        init(catalog: Catalog, media: [MediaItem]) {
            var read = catalog
            read.rev = 0
            read.lists = []
            read.issues = []
            self.catalog = read
            self.media = media.map { item in
                var entry = item.entry
                for key in Self.answerKeys { entry.extra[key] = nil }
                return Media(entry: entry, index: item.index, presence: item.presence, replacedBy: item.replacedBy)
            }
        }
    }

    private struct Kept {
        var list: List
        var steps: [CueView.Step]
    }

    /// How many versions of one list are kept.
    static let versions = 2
    /// How many lists are kept at most; the ones read longest ago go first.
    static let lists = 64

    private let lock = NSLock()
    private var counted = 0
    private var reads: Reads?
    private var roots: (library: Library, machine: Machine, missing: Set<String>)?
    /// Each list's folds, newest first, by its uuid; and the order the lists were last read in, oldest first.
    private var kept: [UUID: [Kept]] = [:]
    private var order: [UUID] = []

    public init() {}

    /// How many folds have run, for the tests: a fold the cache answered from what it kept doesn't count.
    public var folds: Int {
        lock.lock()
        defer { lock.unlock() }
        return counted
    }

    /// One list folded from its top, as `CueFold.steps` folds it: from what
    /// the cache keeps while the list, the catalog and the media read the
    /// same, and folded again when one of them changes.
    public func steps(of list: List, catalog: Catalog, media: [MediaItem]) -> [CueView.Step] {
        lock.lock()
        defer { lock.unlock() }
        let read = Reads(catalog: catalog, media: media)
        if read != reads {
            // Everything kept was folded over other roots.
            reads = read
            roots = nil
            kept = [:]
            order = []
        }
        touch(list.uuid)
        if let found = kept[list.uuid]?.first(where: { $0.list == list }) { return found.steps }
        let base: (library: Library, machine: Machine, missing: Set<String>)
        if let roots {
            base = roots
        } else {
            let built = CueFold.roots(catalog: catalog, media: media)
            base = (built.library, built.machine, CueFold.missing(media))
            roots = base
        }
        // As `CueFold.steps` folds it: the list in the roots it belongs to, so a command that names it finds it.
        var library = base.library
        var machine = base.machine
        if list.provenance == nil { library.lists = [list] } else { machine.localLists = [list] }
        let steps = CueView.fold(list, library: library, machine: machine, missing: base.missing)
        counted += 1
        var versions = kept[list.uuid] ?? []
        versions.insert(Kept(list: list, steps: steps), at: 0)
        kept[list.uuid] = Array(versions.prefix(Self.versions))
        return steps
    }

    /// Marks a list as read now, letting go of the one read longest ago when too many are kept.
    private func touch(_ uuid: UUID) {
        if let at = order.firstIndex(of: uuid) { order.remove(at: at) }
        order.append(uuid)
        while order.count > Self.lists { kept[order.removeFirst()] = nil }
    }
}
