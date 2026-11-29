// OEngine — Spec 10 §12, the passcode and the API token: the one owner of the Keychain's two items.

import Foundation
import OCore

/// Spec 10 §12 — "The Keychain (R2). Only the engine reads or writes it: two
/// generic-password items under the service "Project O", with the machine's
/// uuid in their account names, holding the passcode as a salted hash
/// (PBKDF2) with the attempt count, and the API token". Spec 10 §2 — "At
/// launch the engine reads its two Keychain items, the token and the passcode
/// (§12), on a background thread, and makes the token if there is none".
///
/// One serial thread reaches the store, so a prompt after an update comes one
/// item at a time and the writes land in the order they were made; another
/// does the requests' work (PBKDF2), so nothing slow runs on the control or
/// render thread, and an answer never waits on the attempt count's write. The
/// passcode's hash is kept in memory, "so an unlock never waits on a Keychain
/// prompt in the middle of a service". The control thread reads the keeper's
/// facts under its lock.
///
/// Area 18 readings, taken by Adam with the plan: the passcode is read first,
/// then the token; a new passcode and a new token are adopted only once they
/// are in the Keychain (Spec 10 §12 as corrected 2026-11-29); a count write
/// is the item as memory holds it when the write runs, one at a time.
public final class SecretKeeper: @unchecked Sendable {
    /// What a request's work came to, for the hub to answer and note.
    public enum Outcome: Equatable, Sendable {
        /// `passcode`: in the Keychain now; `changed` is false for the first passcode.
        case passcodeSet(changed: Bool)
        /// `unlock`: the right passcode.
        case verified
        /// A wrong passcode, from `unlock` or from `passcode`'s `old`: the
        /// count in a row now, and the refusals it started (`retryMs`).
        case wrong(attempts: Int, retryMs: Int?)
        /// `resetPasscode`: the passcode forgotten.
        case reset
        /// `token` and `newToken`.
        case token(String)
        /// Refused for another reason, with the milliseconds left for `tooManyAttempts`.
        case refused(Rejection, retryMs: Int?)
    }

    /// What the keeper holds of the passcode.
    enum Passcode: Equatable {
        case reading
        case unreadable(String)
        case notSet
        case set(PasscodeHash)
    }

    /// What it holds of the token.
    enum Token: Equatable {
        case reading
        case unreadable(String)
        case read(String)
    }

    /// Spec 10 §12 — "`badValue` for a passcode under four characters".
    public static let shortest = 4

    private let store: any SecretStore
    private let machine: UUID
    private let administrator: any AdministratorCheck
    private let log: EngineLog
    private let now: @Sendable () -> MonotonicTime
    private let iterations: Int
    private let lock = NSLock()
    private var passcode: Passcode = .reading
    private var lockout = Lockout(attempts: 0, now: .zero)
    private var token: Token = .reading
    private var tokenOutcome: ApiToken.Outcome?
    private var tokenWaiters: [@Sendable (ApiToken.Outcome) -> Void] = []
    private var countWriteQueued = false
    /// Every read, write and delete of the store, in order.
    private let keychain = DispatchQueue(label: "o.engine.keychain", qos: .utility)
    /// The requests' work, in the order it came.
    private let work = DispatchQueue(label: "o.engine.passcode", qos: .userInitiated)

    /// `iterations` is a new hash's PBKDF2 count (`PasscodeHash.iterations`;
    /// the tests give a low one); `now` is engine time.
    public init(store: any SecretStore, machine: UUID, administrator: any AdministratorCheck, log: EngineLog,
                iterations: Int = PasscodeHash.iterations, now: @escaping @Sendable () -> MonotonicTime = { MonotonicClock.now() }) {
        self.store = store
        self.machine = machine
        self.administrator = administrator
        self.log = log
        self.iterations = iterations
        self.now = now
    }

    private var passcodeAccount: String { SecretAccount.passcode(machine: machine) }

    // MARK: - Launch (Spec 10 §2)

    /// Spec 10 §2 — reads both items on the Keychain's thread and returns at
    /// once: the passcode, then the token, made when there is none.
    public func start() {
        keychain.async { [self] in
            let read: Passcode
            var attempts = 0
            switch store.read(account: passcodeAccount) {
            case .found(let data):
                if let item = PasscodeItem.read(data) {
                    read = .set(item.hash)
                    attempts = item.attempts
                } else {
                    read = .unreadable("the passcode's Keychain item isn't one this version reads")
                }
            case .missing:
                read = .notSet
            case .unreadable(let why):
                read = .unreadable(why)
            }
            lock.lock()
            // An administrator's reset while the read waited stands (Spec 10 §12).
            if passcode == .reading {
                passcode = read
                lockout = Lockout(attempts: attempts, now: now())
            }
            lock.unlock()
            switch read {
            case .set: log.info(attempts >= Lockout.limit
                                ? "the passcode was read from the Keychain, with \(attempts) wrong passcodes in a row: unlocking waits a minute"
                                : "the passcode was read from the Keychain")
            case .notSet: log.info("no passcode is set")
            case .unreadable(let why): log.error("the passcode's Keychain item can't be read (\(why)): locking and unlocking are off")
            case .reading: break
            }
            let outcome = ApiToken.load(from: store, machine: machine)
            lock.lock()
            switch outcome {
            case .read(let value), .made(let value): token = .read(value)
            case .unreadable(let why): token = .unreadable(why)
            }
            tokenOutcome = outcome
            let waiting = tokenWaiters
            tokenWaiters = []
            lock.unlock()
            for then in waiting { then(outcome) }
        }
    }

    /// Spec 10 §2 — "Until it has the token, the LAN listener stays closed":
    /// `then` is called once the launch read has the token's outcome, at once
    /// when it already has, on whichever thread has it.
    public func whenTokenRead(_ then: @escaping @Sendable (ApiToken.Outcome) -> Void) {
        lock.lock()
        if let tokenOutcome {
            lock.unlock()
            then(tokenOutcome)
            return
        }
        tokenWaiters.append(then)
        lock.unlock()
    }

    // MARK: - Facts (any thread)

    /// Spec 10 §12 — what the lock edit is checked against: "refused with
    /// `noPasscode` until a passcode is set and with `keychain` while the
    /// passcode can't be read".
    public var standing: PasscodeStanding {
        lock.lock()
        defer { lock.unlock() }
        switch passcode {
        case .reading: return .unknown("the Keychain hasn't been read yet")
        case .unreadable(let why): return .unknown(why)
        case .notSet: return .notSet
        case .set: return .set
        }
    }

    /// Spec 10 §3 as corrected 2026-11-29 — the `engine` topic's `passcode`:
    /// "true or false, or null while its Keychain item hasn't been read or
    /// can't be read".
    public var isSet: Bool? {
        switch standing {
        case .set: return true
        case .notSet: return false
        case .unknown: return nil
        }
    }

    /// Spec 10 §3 — the `keychain` badge: "an item can't be read".
    public var keychainUnreadable: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .unreadable = passcode { return true }
        if case .unreadable = token { return true }
        return false
    }

    /// The wrong passcodes in a row now.
    public var attempts: Int {
        lock.lock()
        defer { lock.unlock() }
        return lockout.attempts
    }

    // MARK: - The requests (Spec 10 §12)

    /// Spec 10 §12 — `passcode`: "Sets the passcode, or changes it; `old` is
    /// needed when one is set. Answered once the new passcode is in the
    /// Keychain". `then` is called on the keeper's threads.
    public func setPasscode(new: String, old: String?, then: @escaping @Sendable (Outcome) -> Void) {
        work.async { [self] in
            // "A passcode under four characters, or no `old` when one is set, isn't a wrong passcode."
            guard new.precomposedStringWithCanonicalMapping.count >= Self.shortest else {
                return then(.refused(Rejection(reason: .badValue, message: "a passcode has \(Self.shortest) characters at least"), retryMs: nil))
            }
            lock.lock()
            let current = passcode
            let left = lockout.remaining(at: now())
            lock.unlock()
            let changed: Bool
            switch current {
            case .reading, .unreadable:
                return then(.refused(keychainRefusal(current), retryMs: nil))
            case .notSet:
                changed = false
            case .set(let hash):
                guard let old else {
                    return then(.refused(Rejection(reason: .badValue, message: "changing the passcode needs the current one as \"old\""), retryMs: nil))
                }
                if let left { return then(tooMany(left)) }
                guard hash.matches(old) else { return then(wrongPasscode()) }
                changed = true
            }
            guard let made = PasscodeHash.make(new, iterations: iterations) else {
                return then(.refused(Rejection(reason: .badValue, message: "that passcode can't be hashed"), retryMs: nil))
            }
            let item = PasscodeItem(hash: made, attempts: 0)
            keychain.async { [self] in
                guard store.write(item.data(), account: passcodeAccount) else {
                    log.error("the new passcode could not be written to the Keychain; the passcode is as it was")
                    return then(.refused(Rejection(reason: .keychain, message: "the new passcode could not be written to the Keychain"), retryMs: nil))
                }
                lock.lock()
                passcode = .set(made)
                lockout.succeeded()
                lock.unlock()
                log.info(changed ? "the passcode was changed" : "a passcode was set")
                then(.passcodeSet(changed: changed))
            }
        }
    }

    /// Spec 10 §12 — `unlock`: the passcode checked against the hash in
    /// memory. A wrong one is counted and answered at once; the count's write
    /// waits on nothing. Turning the lock off is the control loop's.
    public func unlock(passcode offered: String, then: @escaping @Sendable (Outcome) -> Void) {
        work.async { [self] in
            lock.lock()
            let current = passcode
            let left = lockout.remaining(at: now())
            lock.unlock()
            switch current {
            case .reading, .unreadable:
                then(.refused(keychainRefusal(current), retryMs: nil))
            case .notSet:
                // Spec 10 §12 as corrected 2026-11-29 — "Unlocking a station locked with no passcode set ... is refused
                // with `noPasscode`, and Forgot Passcode… is the way out."
                then(.refused(Rejection(reason: .noPasscode, message: "no passcode is set; an administrator can reset the lock"), retryMs: nil))
            case .set(let hash):
                if let left { return then(tooMany(left)) }
                guard hash.matches(offered) else { return then(wrongPasscode()) }
                lock.lock()
                let counted = lockout.attempts > 0
                lockout.succeeded()
                lock.unlock()
                if counted { writeCount() }
                then(.verified)
            }
        }
    }

    /// Spec 10 §12 — `resetPasscode`: "removes it and turns the lock off,
    /// given an administrator's authorization ..., even while the Keychain
    /// can't be read": the passcode is forgotten at once, and the item removed
    /// when the Keychain lets it, a removal that fails logged.
    public func reset(authorization: Data, then: @escaping @Sendable (Outcome) -> Void) {
        work.async { [self] in
            guard administrator.holdsAdministratorRight(authorization) else {
                return then(.refused(Rejection(reason: .notAdmin, message: "that authorization doesn't hold an administrator's right"), retryMs: nil))
            }
            lock.lock()
            passcode = .notSet
            lockout.succeeded()
            lock.unlock()
            let account = passcodeAccount
            keychain.async { [self] in
                if !store.delete(account: account) {
                    log.error("the forgotten passcode's Keychain item could not be removed; it comes back at the next launch")
                }
            }
            log.info("an administrator reset the passcode")
            then(.reset)
        }
    }

    /// Spec 10 §12 — `token`: "Answers the API token".
    public func currentToken(then: @escaping @Sendable (Outcome) -> Void) {
        lock.lock()
        let held = token
        lock.unlock()
        switch held {
        case .read(let value): then(.token(value))
        case .reading: then(.refused(Rejection(reason: .keychain, message: "the token hasn't been read from the Keychain yet"), retryMs: nil))
        case .unreadable(let why): then(.refused(Rejection(reason: .keychain, message: "the token's Keychain item can't be read: \(why)"), retryMs: nil))
        }
    }

    /// Spec 10 §12 — `newToken`: "Makes a new token ... and answers it once it
    /// is in the Keychain"; one that can't be written changes nothing. Closing
    /// the LAN's connections is the hub's.
    public func newToken(then: @escaping @Sendable (Outcome) -> Void) {
        work.async { [self] in
            let made = ApiToken.make()
            keychain.async { [self] in
                guard store.write(Data(made.utf8), account: SecretAccount.token(machine: machine)) else {
                    log.error("the new API token could not be written to the Keychain; the token is as it was")
                    return then(.refused(Rejection(reason: .keychain, message: "the new token could not be written to the Keychain"), retryMs: nil))
                }
                lock.lock()
                token = .read(made)
                tokenOutcome = .read(made)
                lock.unlock()
                log.info("a new API token was made and written to the Keychain")
                then(.token(made))
            }
        }
    }

    // MARK: - Helpers

    private func keychainRefusal(_ current: Passcode) -> Rejection {
        if case .unreadable(let why) = current {
            return Rejection(reason: .keychain, message: "the passcode's Keychain item can't be read: \(why)")
        }
        return Rejection(reason: .keychain, message: "the passcode hasn't been read from the Keychain yet")
    }

    private func tooMany(_ left: Int) -> Outcome {
        .refused(Rejection(reason: .tooManyAttempts, message: "too many wrong passcodes; try again in \((left + 999) / 1000) s"), retryMs: left)
    }

    /// A wrong passcode: one more in the row, the refusals from the fifth on,
    /// and the item written with the count, never waited for.
    private func wrongPasscode() -> Outcome {
        lock.lock()
        let retry = lockout.failed(at: now())
        let attempts = lockout.attempts
        lock.unlock()
        writeCount()
        return .wrong(attempts: attempts, retryMs: retry)
    }

    /// Spec 10 §12 — "The engine keeps the count in memory and writes it with
    /// the passcode in the Keychain on its background thread, so a restart
    /// doesn't reset it ... A write of the count that fails or waits on a
    /// prompt never delays an answer": one write queued at a time, of the item
    /// as memory holds it when the write runs.
    private func writeCount() {
        lock.lock()
        guard !countWriteQueued else {
            lock.unlock()
            return
        }
        countWriteQueued = true
        lock.unlock()
        keychain.async { [self] in
            lock.lock()
            countWriteQueued = false
            var item: PasscodeItem?
            if case .set(let hash) = passcode { item = PasscodeItem(hash: hash, attempts: lockout.attempts) }
            lock.unlock()
            guard let item else { return }
            if !store.write(item.data(), account: passcodeAccount) {
                log.warning("the passcode's attempt count could not be written to the Keychain")
            }
        }
    }

    /// The tests' wait: the requests' work and the Keychain's thread done. Never while a write is held.
    public func settle() {
        work.sync {}
        keychain.sync {}
        work.sync {}
        keychain.sync {}
    }
}
