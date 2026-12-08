// OEngine — Spec 10 §2 as corrected 2026-12-08 (Area 28), "When the app ends".

import Foundation
import OCore

/// Spec 10 §2 as corrected 2026-12-08 (Area 28) — "When a connection that
/// named the app closes with neither `bye` nor `stop` before it, the app has
/// crashed or been forced to quit, and the engine opens it again from the path
/// it gave, noting "Opened the app again after it ended" in the command log
/// (Spec 9 §2). It does so at once for the first three ends within two
/// minutes, then five seconds after each, as the app starts the engine
/// (G-164). "At once" is as soon as macOS has let the ended app go, since it
/// won't open an app it still counts as running; while it refuses, the engine
/// tries again every half second for ten seconds, then writes the failure in
/// its log (corrected 2026-12-08 after Adam's try of Area 28's build). The
/// outputs never stop ... An engine that no app has named, as one started by
/// hand, opens nothing."
///
/// The cadence is the app's own (`RestartCadence`, choice U-7). The clock,
/// the wait, the look at macOS and the opening are seams: the process looks
/// and opens with the system's workspace; a test records. The note is written
/// once the app has opened; an app that couldn't be opened is a line in the
/// engine log, not the note (Area 28 reading). The ten seconds count from the
/// first look, the wait for macOS among them; an app macOS still counts as
/// running at their end hasn't ended, and is left as it is, with a line in the
/// engine log (Area 28 reading).
public final class AppReopener: @unchecked Sendable {
    /// Opens the app at a path once, then says why it didn't open, or nil when it opened.
    public typealias Open = @Sendable (_ path: String, _ done: @escaping @Sendable (_ refused: String?) -> Void) -> Void
    /// Says whether macOS still counts the app at a path as running.
    public typealias Running = @Sendable (_ path: String, _ answer: @escaping @Sendable (_ running: Bool) -> Void) -> Void

    /// Spec 10 §2 as corrected 2026-12-08 — "while it refuses, the engine tries again every half second".
    public static let retryEvery = 0.5
    /// Spec 10 §2 as corrected 2026-12-08 — "for ten seconds, then writes the failure in its log".
    public static let tryingFor = 10.0
    /// How often the engine looks whether macOS has let the ended app go. In
    /// Adam's try it let go some fifteen milliseconds after the app's connection closed.
    public static let lookEvery = 0.05

    private let lock = NSLock()
    private var cadence = RestartCadence()
    private var _open: Open?
    private var _running: Running?
    private var _note: (@Sendable (String) -> Void)?
    private var _failed: (@Sendable (String) -> Void)?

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

    /// What says whether macOS still counts the app as running; nil opens without looking.
    public var running: Running? {
        get { lock.lock(); defer { lock.unlock() }; return _running }
        set { lock.lock(); _running = newValue; lock.unlock() }
    }

    /// The note each opening writes in the command log.
    public var note: (@Sendable (String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _note }
        set { lock.lock(); _note = newValue; lock.unlock() }
    }

    /// The line the engine log gets when the app wasn't opened again.
    public var failed: (@Sendable (String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _failed }
        set { lock.lock(); _failed = newValue; lock.unlock() }
    }

    /// The app at `path` ended: it opens again as soon as macOS has let it go,
    /// or five seconds later when three ends lie in the two minutes before this one.
    public func appEnded(path: String) {
        lock.lock()
        let wait = cadence.ended(at: now())
        let opens = _open != nil
        lock.unlock()
        guard opens else { return }
        let begin: @Sendable () -> Void = { [self] in
            whenLetGo(path, until: now() + Self.tryingFor)
        }
        if wait > 0 { after(wait, begin) } else { begin() }
    }

    /// Looks until macOS has let the ended app go, then opens it.
    private func whenLetGo(_ path: String, until deadline: Double) {
        guard let running else {
            attempt(path, until: deadline, tries: 1)
            return
        }
        running(path) { [self] still in
            if !still {
                attempt(path, until: deadline, tries: 1)
            } else if now() < deadline {
                after(Self.lookEvery) { [self] in whenLetGo(path, until: deadline) }
            } else {
                failed?("the app at \(path) closed its connection, and macOS still counted it as running ten seconds later: it was left as it is")
            }
        }
    }

    /// Opens the app, and while macOS refuses, tries again every half second until the deadline.
    private func attempt(_ path: String, until deadline: Double, tries: Int) {
        guard let open else { return }
        open(path) { [self] refused in
            guard let refused else {
                note?(path)
                return
            }
            if now() + Self.retryEvery <= deadline {
                after(Self.retryEvery) { [self] in attempt(path, until: deadline, tries: tries + 1) }
            } else {
                failed?("could not open the app again at \(path) in \(tries) \(tries == 1 ? "try" : "tries") over ten seconds: \(refused)")
            }
        }
    }
}
