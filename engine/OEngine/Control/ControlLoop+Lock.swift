// OEngine — Spec 10 §12, the operator lock turned off: what the control loop does with an unlock or a reset.

import Foundation
import OCore

extension ControlLoop {
    /// Spec 10 §12 — what turns the lock off once the engine's keeper has
    /// checked it: the right passcode (`unlock`) or an administrator's
    /// authorization (`resetPasscode`), each with the requester's source.
    public enum LockAction: Sendable {
        case unlock(source: CommandSource)
        case reset(source: CommandSource)
    }

    /// Spec 10 §12 — "Turning the lock off writes `machine.json` and sends a
    /// `library` event with cause `lock`". Any thread: the next build applies
    /// it before its groups, and `answered` (whether the station was locked)
    /// runs once that build's events have gone.
    public func lockRequested(_ action: LockAction, answered: @escaping @Sendable (Bool) -> Void) {
        screenLock.lock()
        pendingLock.append((action, answered))
        screenLock.unlock()
    }

    /// The unlocks and resets handed in since the last build, applied in the
    /// order they came. Spec 10 §12 — the notes `unlocked` and
    /// `passcodeReset`, "with the requester's source and no secret". An
    /// unlock of a station that isn't locked is answered and changes nothing,
    /// with no note and no event (Area 18 reading).
    func absorbLock(frame: Int64, now: MonotonicTime) {
        screenLock.lock()
        let pending = pendingLock
        pendingLock = []
        screenLock.unlock()
        for (action, answered) in pending {
            let wasLocked = machine.settings.operatorLock.enabled
            switch action {
            case .unlock(let source):
                if wasLocked {
                    commandLog.note(["event": .string("unlocked")], text: "Unlocked the station", source: source, ts: variables.timestamp())
                    turnTheLockOff(source: source, now: now)
                }
            case .reset(let source):
                commandLog.note(["event": .string("passcodeReset"), "unlocked": .bool(wasLocked)],
                                text: wasLocked ? "An administrator reset the passcode and unlocked the station" : "An administrator reset the passcode",
                                source: source, ts: variables.timestamp())
                if wasLocked { turnTheLockOff(source: source, now: now) }
            }
            lastLockAnswers.append { answered(wasLocked) }
        }
    }

    /// Spec 10 §12 and Spec 5 §2 — the lock off and `machine.json` written
    /// within the second, the revision one more ("every unlock"), and one
    /// `library` event with cause `lock`, carrying the note's `seq`.
    private func turnTheLockOff(source: CommandSource, now: MonotonicTime) {
        let before = (library: library, machine: machine)
        machine.settings.operatorLock.enabled = false
        lastRootsChanged = true
        documents?.noteEdits(before: before, library: library, machine: machine, executed: [], now: now)
        revision += 1
        lastLibraryEvents.append(LibraryEvent(rev: revision, cause: .lock, source: source,
                                              changed: [LibraryChange(object: "machine", address: [:], paths: ["operatorLock.enabled"])],
                                              seq: commandLog.lastSeq))
        log.info("the station was unlocked")
    }
}
