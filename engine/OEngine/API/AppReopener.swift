// OEngine — Spec 10 §2 as corrected 2026-12-08 (Area 28), "When the app ends".

import Foundation
import OCore

/// Spec 10 §2 as corrected 2026-12-08 (Area 28) — "When a connection that
/// named the app closes with neither `bye` nor `stop` before it, the app has
/// crashed or been forced to quit, and the engine opens it again from the path
/// it gave, noting "Opened the app again after it ended" in the command log
/// (Spec 9 §2). It does so at once for the first three ends within two
/// minutes, then five seconds after each, as the app starts the engine
/// (G-164). The outputs never stop ... An engine that no app has named, as one
/// started by hand, opens nothing."
///
/// The cadence is the app's own (`RestartCadence`, choice U-7). The clock,
/// the wait and the opening are seams: the process opens with the system's
/// workspace; a test records. The note is written once the app has opened;
/// an app that couldn't be opened is a line in the engine log, not the note
/// (Area 28 reading).
public final class AppReopener: @unchecked Sendable {
    /// Opens the app at a path, then says whether it opened.
    public typealias Open = @Sendable (_ path: String, _ done: @escaping @Sendable (Bool) -> Void) -> Void

    private let lock = NSLock()
    private var cadence = RestartCadence()
    private var _open: Open?
    private var _note: (@Sendable (String) -> Void)?

    /// Seconds on a clock that only moves forward. Set before the first end.
    public var now: @Sendable () -> Double
    /// Runs the work after the given seconds, off the caller's thread. Set before the first end.
    public var after: @Sendable (Double, @escaping @Sendable () -> Void) -> Void

    public init(now: @escaping @Sendable () -> Double = { Double(MonotonicClock.now().nanoseconds) / 1_000_000_000 },
                after: @escaping @Sendable (Double, @escaping @Sendable () -> Void) -> Void = { seconds, work in
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: work)
                }) {
        self.now = now
        self.after = after
    }

    /// What opens the app at a path; nil opens nothing.
    public var open: Open? {
        get { lock.lock(); defer { lock.unlock() }; return _open }
        set { lock.lock(); _open = newValue; lock.unlock() }
    }

    /// The note each opening writes in the command log.
    public var note: (@Sendable (String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _note }
        set { lock.lock(); _note = newValue; lock.unlock() }
    }

    /// The app at `path` ended: it opens again now, or after five seconds when
    /// three ends lie in the two minutes before this one.
    public func appEnded(path: String) {
        lock.lock()
        let wait = cadence.ended(at: now())
        let open = _open
        let note = _note
        lock.unlock()
        guard let open else { return }
        let reopen: @Sendable () -> Void = {
            open(path) { opened in
                if opened { note?(path) }
            }
        }
        if wait > 0 { after(wait, reopen) } else { reopen() }
    }
}
