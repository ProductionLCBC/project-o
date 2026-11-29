// OEngine — Spec 10 §12, the five wrong passcodes in a row.

import Foundation

/// Spec 10 §12 as corrected 2026-11-29 — "After five wrong passcodes in a
/// row, counting `unlock` and `passcode`'s `old` together, both are refused
/// with `tooManyAttempts` for 60 seconds, the fifth wrong one's answer
/// included ... each wrong passcode after them starts another 60 seconds,
/// until a right one, or the administrator's reset, puts the count back to
/// nothing"; "an engine that reads a count of five or more starts a full 60
/// seconds then, since engine time is monotonic and the item keeps no time of
/// day". A value over engine time: whoever holds it decides when to ask, and
/// a request refused while the refusals run is never counted here.
public struct Lockout: Equatable, Sendable {
    public static let limit = 5
    public static let refusalNanoseconds: Int64 = 60_000_000_000

    /// The wrong passcodes in a row.
    public private(set) var attempts: Int
    /// When the refusals end, in engine time; nil while none run.
    public private(set) var until: MonotonicTime?

    /// The count as the Keychain item kept it, read at `now`.
    public init(attempts: Int, now: MonotonicTime) {
        self.attempts = max(0, attempts)
        until = self.attempts >= Self.limit ? now.advanced(by: Self.refusalNanoseconds) : nil
    }

    /// The milliseconds left while the refusals run, rounded up; nil when none run.
    public func remaining(at now: MonotonicTime) -> Int? {
        guard let until, now < until else { return nil }
        return Int((until - now + 999_999) / 1_000_000)
    }

    /// A wrong passcode, at `now`: one more in the row, and from the fifth
    /// on, 60 seconds of refusals from now, whose milliseconds it answers.
    public mutating func failed(at now: MonotonicTime) -> Int? {
        attempts += 1
        guard attempts >= Self.limit else { return nil }
        until = now.advanced(by: Self.refusalNanoseconds)
        return remaining(at: now)
    }

    /// A right passcode, or the administrator's reset: the count back to nothing.
    public mutating func succeeded() {
        attempts = 0
        until = nil
    }
}
