// OApp — Spec 10 §12, the operator lock in the app: Lock Station, the unlock sheet, the passcode, the administrator's
// reset and the API token (Area 18).

import Foundation
import OCore

/// Spec 10 §12 — "Forgot Passcode… asks macOS for an administrator's name and
/// password (Authorization Services, the `system.privilege.admin` right)".
/// What macOS gave: the authorization's external form, or nothing.
public enum AdminAuthorization: Equatable, Sendable {
    case granted(Data)
    /// The operator cancelled the system's dialog.
    case cancelled
    /// The system refused, or the name and password weren't an administrator's.
    case failed
}

/// The seam over Authorization Services (OApp imports no Security). The
/// authorization stays alive until `release` is called, after the engine has
/// checked it.
@MainActor
public protocol AdminAuthorizer: AnyObject {
    func authorize(_ done: @escaping @MainActor (AdminAuthorization, _ release: @escaping @MainActor () -> Void) -> Void)
}

/// Spec 10 §1 — why a lock control is disabled, each with its sentence (`LockWording.cannot`).
public enum LockCannot: Equatable, Sendable {
    case unavailable(Unavailable)
    /// The `engine` topic's `passcode` is null: "refused ... with `keychain` while the passcode can't be read".
    case passcodeUnread
    /// Nothing to forget: no passcode is set and the station isn't locked.
    case noPasscode
}

/// Spec 10 §12 — the operator lock as the operator meets it. The engine decides
/// everything; this holds what the sheets and Settings ▸ Roles and lock show
/// while it does: which sheet is open and on which window, what the last
/// answer said, the countdown after five wrong passcodes, and the token while
/// it is shown. A passcode passes through here on its way to the engine and is
/// never kept.
@MainActor
public final class LockModel {
    /// Spec 10 §4 — "every confirmation and file dialog is a sheet on the main window, apart from Settings' own,
    /// which are sheets on the Settings window".
    public enum Host: Equatable, Sendable {
        case window
        case settings
    }

    public enum Sheet: Equatable, Sendable {
        /// "The unlock sheet opens with its passcode field focused ...: the field, Unlock, and Forgot Passcode…".
        case unlock
        /// Set or Change Passcode…; "Setting a passcode asks for it twice, and changing one asks for the current one
        /// first" (Spec 10 §12 as corrected 2026-11-29).
        case passcode(PasscodeSheet)
        /// "The app then says the passcode was removed and the station unlocked, and that locking needs a new one."
        case reset
    }

    public struct PasscodeSheet: Equatable, Sendable {
        /// A passcode is set: the sheet asks for the current one first.
        public var asksCurrent: Bool
        /// Opened by Lock Station or Lock Now with no passcode set: the station locks once it is set.
        public var thenLock: Bool

        public init(asksCurrent: Bool, thenLock: Bool) {
            self.asksCurrent = asksCurrent
            self.thenLock = thenLock
        }
    }

    /// What the last try came to, in the sheet or on the page.
    public enum Problem: Equatable, Sendable {
        case wrongPasscode
        case wrongCurrent
        case currentMissing
        case tooShort
        case mismatch
        /// "after five, it says when to try again".
        case tooMany
        case refused(EngineRejection)
        case notSent(Unavailable)
    }

    /// Spec 10 §12 — "`badValue` for a passcode under four characters".
    public static let shortest = 4

    private unowned let model: ShowModel
    public private(set) var sheet: Sheet?
    public private(set) var host: Host = .window
    public private(set) var problem: Problem?
    /// Counts each wrong passcode: "A wrong passcode shakes the field" (or, under Reduce Motion, outlines it red).
    public private(set) var shakes = 0
    /// Until when, on the app's clock, `unlock` and a change of passcode wait (`retryMs`).
    public private(set) var retryUntil: TimeInterval?
    public private(set) var isSending = false
    /// Spec 10 §11 — the token while Show shows it.
    public private(set) var shownToken: String?
    public private(set) var tokenProblem: EngineRejection?
    private var tick: (any ClockTask)?

    /// Called after any change: the main window's sheets and the Settings page each watch.
    private var observers: [() -> Void] = []
    public var authorizer: (any AdminAuthorizer)?
    /// Copy puts the token on the pasteboard, which is AppKit's.
    public var copy: ((String) -> Void)?
    /// "⌘Q, ⌘2 and Lock Station commit an open field first" (Spec 10 §10); the window sets it.
    public var commitOpenField: (() -> Void)?

    init(model: ShowModel) {
        self.model = model
    }

    private var store: ShowStore { model.store }
    public var isLocked: Bool { store.engine.lock }
    /// Spec 10 §3 as corrected 2026-11-29 — true or false, or nil while the passcode's item can't be read.
    public var passcodeIsSet: Bool? { store.engine.passcode }

    // MARK: - What each control may do now

    /// Lock Station or Unlock Station… (⌃⌘L), and the lock tag. Locked, it always opens the unlock sheet, which holds
    /// Forgot Passcode…, the way out even when the passcode can't be read.
    public var cannotUseStation: LockCannot? {
        if let away = store.cannotSend { return .unavailable(away) }
        if !isLocked, passcodeIsSet == nil { return .passcodeUnread }
        return nil
    }

    /// Settings ▸ Roles and lock — "Under the lock, Lock Now and the library mode show disabled with the reason".
    public var cannotLockNow: LockCannot? {
        if let away = store.cannotSend { return .unavailable(away) }
        if isLocked { return .unavailable(.locked) }
        if passcodeIsSet == nil { return .passcodeUnread }
        return nil
    }

    public var cannotSetPasscode: LockCannot? {
        if let away = store.cannotSend { return .unavailable(away) }
        if passcodeIsSet == nil { return .passcodeUnread }
        return nil
    }

    public var cannotForget: LockCannot? {
        if let away = store.cannotSend { return .unavailable(away) }
        if !isLocked, passcodeIsSet == false { return .noPasscode }
        return nil
    }

    /// Spec 10 §12 — "Show and Copy for the token" work under the lock; "New Token…" doesn't.
    public var cannotShowToken: LockCannot? { store.cannotSend.map(LockCannot.unavailable) }

    public var cannotRenewToken: LockCannot? {
        if let away = store.cannotSend { return .unavailable(away) }
        if isLocked { return .unavailable(.locked) }
        return nil
    }

    /// Spec 10 §11 — "New Token…, while LAN clients are connected ("2 clients will be disconnected")" asks first.
    public var renewQuestion: SettingsQuestion? {
        store.engine.lanClients > 0 ? .lanClients(store.engine.lanClients) : nil
    }

    public var stationTitle: String { LockWording.station(locked: isLocked) }
    public var passcodeTitle: String { Strings.text(passcodeIsSet == true ? .settingsChangePasscode : .settingsSetPasscode) }

    // MARK: - The countdown (Spec 10 §12: "after five, it says when to try again")

    /// The milliseconds left before `unlock` may be tried again, rounded up; nil when it may.
    public var remainingMs: Int? {
        guard let retryUntil else { return nil }
        let left = Int(((retryUntil - model.now) * 1000).rounded(.up))
        return left > 0 ? left : nil
    }

    public var isWaiting: Bool { remainingMs != nil }

    /// What the sheet or the page says under the field.
    public var problemWords: String? { problem.map { LockWording.problem($0, remainingMs: remainingMs) } }

    // MARK: - Locking (Spec 10 §12)

    /// Lock Station ⌃⌘L and the lock tag: unlocked, it locks; locked, it opens the unlock sheet.
    public func station(from host: Host) {
        guard cannotUseStation == nil else { return }
        if isLocked { openUnlock(from: host) } else { lockNow(from: host) }
    }

    /// "Locking is an edit, `edit machine operatorLock.enabled true` ... Lock Station (⌃⌘L) sends it, first asking
    /// for a passcode when none is set."
    public func lockNow(from host: Host) {
        guard cannotLockNow == nil else { return }
        if passcodeIsSet == false {
            openPasscode(from: host, thenLock: true)
            return
        }
        sendLock(from: host)
    }

    private func sendLock(from host: Host) {
        commitOpenField?()
        problem = nil
        let sent = model.settingsEdit(SettingsEdits.machine("operatorLock.enabled", .bool(true))) { [weak self] outcome in
            guard let self, outcome.kind == .rejected else { return }
            let rejection = outcome.rejection ?? EngineRejection(code: "", message: "")
            self.problem = .refused(rejection)
            if host == .window { self.model.say(.rejected(rejection), at: .top) }
            self.changed()
        }
        if !sent { problem = .notSent(store.cannotSend ?? .engineAway) }
        changed()
    }

    // MARK: - Unlocking (Spec 10 §12)

    public func openUnlock(from host: Host) {
        self.host = host
        if retryUntil == nil { problem = nil }
        sheet = .unlock
        changed()
    }

    /// `{"type": "unlock", "passcode": "…"}`. Nothing is sent while the minute after five wrong passcodes runs.
    public func unlock(_ passcode: String) {
        guard !isWaiting, !isSending else { return }
        send(.unlock(passcode: passcode), wrong: .wrongPasscode) { [weak self] _ in
            guard let self else { return }
            if self.sheet == .unlock { self.sheet = nil }
        }
    }

    // MARK: - The passcode (Spec 10 §12)

    public func openPasscode(from host: Host, thenLock: Bool = false) {
        guard cannotSetPasscode == nil else { return }
        self.host = host
        if retryUntil == nil { problem = nil }
        sheet = .passcode(PasscodeSheet(asksCurrent: passcodeIsSet == true, thenLock: thenLock))
        changed()
    }

    /// `{"type": "passcode", "new": "…", "old": "…"}`, once the two new ones agree and are four characters long;
    /// the station locks after when Lock Station opened the sheet.
    public func setPasscode(current: String?, new: String, confirm: String) {
        guard case .passcode(let open)? = sheet, !isSending else { return }
        if open.asksCurrent, (current ?? "").isEmpty { return say(.currentMissing) }
        let typed = new.precomposedStringWithCanonicalMapping
        if typed.count < Self.shortest { return say(.tooShort) }
        if typed != confirm.precomposedStringWithCanonicalMapping { return say(.mismatch) }
        if open.asksCurrent, isWaiting { return }
        let host = self.host
        send(.passcode(new: new, old: open.asksCurrent ? current : nil), wrong: .wrongCurrent) { [weak self] _ in
            guard let self else { return }
            if case .passcode? = self.sheet { self.sheet = nil }
            if open.thenLock { self.sendLock(from: host) }
        }
    }

    // MARK: - The forgotten passcode (Spec 10 §12)

    /// Forgot Passcode…: macOS asks for an administrator; the engine checks what it gave.
    public func forgot(from host: Host? = nil) {
        guard cannotForget == nil, let authorizer else { return }
        if let host { self.host = host }
        problem = nil
        changed()
        authorizer.authorize { [weak self] result, release in
            guard let self else { return release() }
            switch result {
            case .granted(let form):
                self.send(.resetPasscode(authorization: form), wrong: nil, after: release) { [weak self] _ in
                    guard let self else { return }
                    self.retryUntil = nil
                    self.sheet = .reset
                }
            case .cancelled:
                release()
            case .failed:
                release()
                self.say(.refused(EngineRejection(code: "notAdmin", message: "")))
            }
        }
    }

    public func close() {
        sheet = nil
        if retryUntil == nil { problem = nil }
        changed()
    }

    // MARK: - The token (Spec 10 §11, Network; §12)

    public func showToken() {
        askToken(.token) { [weak self] token in self?.shownToken = token }
    }

    public func hideToken() {
        guard shownToken != nil else { return }
        shownToken = nil
        changed()
    }

    /// Copy puts it on the pasteboard without showing it (Area 18 reading).
    public func copyToken() {
        askToken(.token) { [weak self] token in self?.copy?(token) }
    }

    /// "New Token… ... Makes a new token, closes every LAN connection so clients sign in with the new one": shown
    /// once made, to hand to the remotes (Area 18 reading). Asking first while clients are connected is Settings'.
    public func renewToken() {
        guard cannotRenewToken == nil else { return }
        askToken(.newToken) { [weak self] token in self?.shownToken = token }
    }

    private func askToken(_ request: EngineRequest, then use: @escaping @MainActor (String) -> Void) {
        guard store.cannotSend == nil, let transmit = model.transmit else { return }
        tokenProblem = nil
        transmit(request) { [weak self] reply in
            guard let self else { return }
            if let outcome = reply?.outcome, outcome.kind == .ok, let token = outcome.token {
                use(token)
            } else {
                self.tokenProblem = reply?.outcome?.rejection ?? EngineRejection(code: "keychain", message: "")
            }
            self.changed()
        }
    }

    // MARK: - Sending (Spec 10 §12's refusals)

    /// Sends a lock request; `wrong` is what a `badPasscode` means here, and a `tooManyAttempts` starts the countdown.
    private func send(_ request: EngineRequest, wrong: Problem?, after: (@MainActor () -> Void)? = nil,
                      done: @escaping @MainActor (CommandOutcome) -> Void) {
        guard let transmit = model.transmit, store.cannotSend == nil else {
            return say(.notSent(store.cannotSend ?? .engineAway))
        }
        isSending = true
        problem = nil
        changed()
        transmit(request) { [weak self] reply in
            after?()
            guard let self else { return }
            self.isSending = false
            guard let outcome = reply?.outcome else { return self.say(.notSent(.engineAway)) }
            guard outcome.kind == .rejected else {
                self.problem = nil
                done(outcome)
                return self.changed()
            }
            let rejection = outcome.rejection ?? EngineRejection(code: "", message: "")
            switch rejection.code {
            case "badPasscode" where wrong != nil:
                self.shakes += 1
                self.say(wrong ?? .wrongPasscode)
            case "tooManyAttempts":
                self.shakes += 1
                self.wait(ms: outcome.retryMs ?? 60_000)
                self.say(.tooMany)
            default:
                self.say(.refused(rejection))
            }
        }
    }

    private func say(_ problem: Problem) {
        self.problem = problem
        changed()
    }

    /// "after five, it says when to try again": the countdown on the app's clock, redrawn each second.
    private func wait(ms: Int) {
        retryUntil = model.now + Double(ms) / 1000
        tick?.cancel()
        tick = model.later(1) { [weak self] in self?.ticked() }
    }

    private func ticked() {
        tick = nil
        if isWaiting {
            tick = model.later(min(1, Double(remainingMs ?? 0) / 1000)) { [weak self] in self?.ticked() }
        } else {
            retryUntil = nil
            if problem == .tooMany { problem = nil }
        }
        changed()
    }

    // MARK: - The store

    /// The lock went off from elsewhere: the unlock sheet has nothing left to do.
    func storeChanged(_ changes: Set<StoreChange>) {
        guard changes.contains(.engine) || changes.contains(.connection) else { return }
        if sheet == .unlock, !isLocked { sheet = nil }
        changed()
    }

    /// Runs `changed` after every change of the sheet, the problem, the countdown or the token.
    public func observe(_ changed: @escaping () -> Void) {
        observers.append(changed)
    }

    private func changed() {
        for observer in observers { observer() }
    }
}

/// Spec 10 §12 — the lock's words, from the app's catalog (Spec 10 §15).
@MainActor
public enum LockWording {
    /// "Lock Station ⌃⌘L, which reads Unlock Station… while the lock is on" (Spec 10 §4).
    public static func station(locked: Bool) -> String {
        Strings.text(locked ? .menuUnlock : .menuLock)
    }

    public static func cannot(_ cannot: LockCannot) -> String {
        switch cannot {
        case .unavailable(let reason): return UnavailableWording.sentence(for: reason)
        case .passcodeUnread: return Strings.text(.unavailablePasscodeUnread)
        case .noPasscode: return Strings.text(.unavailableNoPasscode)
        }
    }

    public static func problem(_ problem: LockModel.Problem, remainingMs: Int?) -> String {
        switch problem {
        case .wrongPasscode: return Strings.text(.lockWrongPasscode)
        case .wrongCurrent: return Strings.text(.lockWrongCurrent)
        case .currentMissing: return Strings.text(.lockCurrentMissing)
        case .tooShort: return Strings.text(.lockTooShort, LockModel.shortest)
        case .mismatch: return Strings.text(.lockMismatch)
        case .tooMany: return remainingMs.map { Strings.text(.lockTooMany, countdown(ms: $0)) } ?? Strings.text(.rejectedTooManyAttempts)
        case .refused(let rejection): return EditWording.rejection(rejection)
        case .notSent(let reason): return UnavailableWording.sentence(for: reason)
        }
    }

    /// The time left as minutes and seconds, "0:42", rounded up.
    public static func countdown(ms: Int) -> String {
        let seconds = max(0, (ms + 999) / 1000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// "The app then says the passcode was removed and the station unlocked, and that locking needs a new one."
    public static var resetDone: String { Strings.text(.lockResetDone) }
}
