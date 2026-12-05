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
/// from) and the Cues and Text pages (Spec 11 §13, Area 20: "a store change
/// folds each changed list at most once"). It is a reference the window's
/// model holds, read on the main thread; its lock only keeps it sound if a
/// caller ever reads it elsewhere.
public final class FoldCache: @unchecked Sendable {
    private let lock = NSLock()
    private var counted = 0

    public init() {}

    /// How many folds have run, for the tests: a fold the cache answered from what it kept doesn't count.
    public var folds: Int {
        lock.lock()
        defer { lock.unlock() }
        return counted
    }

    /// One list folded from its top, as `CueFold.steps` folds it.
    public func steps(of list: List, catalog: Catalog, media: [MediaItem]) -> [CueView.Step] {
        lock.lock()
        defer { lock.unlock() }
        counted += 1
        return CueFold.steps(of: list, catalog: catalog, media: media)
    }
}
