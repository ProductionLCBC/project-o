// OEngine — the harness's stand-in for Authorization Services (Spec 4 §14, Spec 10 §12).

import Foundation

/// An administrator's check for the tests: the forms it takes, and what it was asked.
public final class FakeAdministratorCheck: AdministratorCheck, @unchecked Sendable {
    private let lock = NSLock()
    private var accepted: Set<Data>
    private var asked: [Data] = []

    /// `accepting` are the external forms that hold the right.
    public init(accepting: Set<Data> = []) {
        accepted = accepting
    }

    /// Every form it was asked about, in order.
    public var checks: [Data] { lock.lock(); defer { lock.unlock() }; return asked }

    public func accept(_ form: Data) {
        lock.lock()
        accepted.insert(form)
        lock.unlock()
    }

    public func holdsAdministratorRight(_ externalForm: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        asked.append(externalForm)
        return accepted.contains(externalForm)
    }
}
