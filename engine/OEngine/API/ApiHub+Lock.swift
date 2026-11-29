// OEngine — Spec 10 §12, the lock's requests on the local socket: passcode, unlock, resetPasscode, token, newToken.

import Foundation
import OCore

extension ApiHub {
    /// Spec 10 §12 — "Unlocking and the passcode are requests on the local
    /// socket (§3), never commands, so a passcode is never in a command, a log
    /// line or a snapshot (Spec 5 §7)"; with them, the token's two.
    static let lockRequests: Set<String> = ["passcode", "unlock", "resetPasscode", "token", "newToken"]

    /// Spec 10 §12 — each request's work goes to the engine's keeper, off the
    /// control thread, and is answered when it is done, in its place among
    /// what the connection carries then: an answer waiting on the Keychain
    /// holds nothing else back. A refusal names the field it wanted, never what
    /// was sent.
    func lockRequest(_ request: Request, engine: Engine) {
        let connection = request.connection
        let id = request.id
        let type = request.type
        guard let keeper = engine.secrets else {
            connection.send(Self.rejected(id, Rejection(reason: .keychain, message: "this engine keeps no passcode or token")))
            return
        }
        let source = CommandSource(kind: sourceKind(of: request))
        let reply = LockReply(hub: self, engine: engine, connection: connection, id: id, type: type, source: source)
        switch type {
        case "passcode":
            // Spec 10 §12 — `{"type": "passcode", "new": "…", "old": "…"}`.
            guard let new = request.members["new"]?.stringValue else {
                return reply.refuse(Rejection(reason: .badValue, message: "passcode names the new passcode as \"new\", a string"))
            }
            let old = request.members["old"]
            guard old == nil || old == .null || old?.stringValue != nil else {
                return reply.refuse(Rejection(reason: .badValue, message: "\"old\" is the current passcode, a string"))
            }
            keeper.setPasscode(new: new, old: old?.stringValue) { reply.take($0) }
        case "unlock":
            // Spec 10 §12 — `{"type": "unlock", "passcode": "…"}`.
            guard let passcode = request.members["passcode"]?.stringValue else {
                return reply.refuse(Rejection(reason: .badValue, message: "unlock names the passcode as \"passcode\", a string"))
            }
            keeper.unlock(passcode: passcode) { reply.take($0) }
        case "resetPasscode":
            // Spec 10 §12 — `{"type": "resetPasscode", "authorization": "…"}`, "the base64 of its external form".
            guard let text = request.members["authorization"]?.stringValue, let form = Data(base64Encoded: text) else {
                return reply.refuse(Rejection(reason: .badValue, message: "resetPasscode names an administrator's authorization as \"authorization\", the base64 of its external form"))
            }
            keeper.reset(authorization: form) { reply.take($0) }
        case "token":
            keeper.currentToken { reply.take($0) }
        case "newToken":
            // Spec 10 §12 — `newToken` is "Refused with `operatorLock`".
            if engine.control.machine.settings.operatorLock.enabled {
                return reply.refuse(Rejection(reason: .operatorLock, message: "the station is locked: a new token waits until it is unlocked"))
            }
            keeper.newToken { reply.take($0) }
        default:
            reply.refuse(Rejection(reason: .badValue, message: "there is no \(type) request"))
        }
    }

    /// Spec 10 §12 — `newToken` "closes every LAN connection so clients sign
    /// in with the new one", and a listener reopened on a new port or campus
    /// name does the same (corrected 2026-11-29); the local socket's stay.
    public func closeLanConnections() {
        for connection in openConnections where connection.origin == .lan { connection.close() }
    }
}

/// One lock request's answer and note, from whichever thread its work ends on.
private struct LockReply: @unchecked Sendable {
    let hub: ApiHub
    let engine: Engine
    let connection: ApiConnection
    let id: JSONValue
    let type: String
    let source: CommandSource

    func refuse(_ rejection: Rejection, retryMs: Int? = nil) {
        var fields = ApiHub.rejectedFields(rejection)
        fields["id"] = id
        fields["type"] = .string("result")
        // Spec 10 §12 as corrected 2026-11-29 — "every `tooManyAttempts` says in `retryMs` how many milliseconds are left".
        if let retryMs { fields["retryMs"] = .number(Double(retryMs)) }
        connection.send(.object(fields))
    }

    func ok(_ extra: [String: JSONValue] = [:]) {
        var fields: [String: JSONValue] = ["id": id, "type": .string("result"), "result": .string("ok")]
        for (key, value) in extra { fields[key] = value }
        connection.send(.object(fields))
    }

    /// Spec 10 §12 — "Each request but `token` writes a note with the requester's source and no secret".
    func note(_ fields: [String: JSONValue], _ text: String) {
        let control = engine.control
        control.commandLog.note(fields, text: text, source: source, ts: control.variables.timestamp())
    }

    func take(_ outcome: SecretKeeper.Outcome) {
        switch outcome {
        case .passcodeSet(let changed):
            note(["event": .string("passcodeSet"), "changed": .bool(changed)],
                 changed ? "Changed the station's passcode" : "Set the station's passcode")
            ok()
        case .verified:
            // Turning the lock off is the control loop's: answered after the build's events (Area 18 reading).
            let reply = self
            engine.control.lockRequested(.unlock(source: source)) { _ in reply.ok() }
        case .wrong(let attempts, let retryMs):
            // Spec 10 §12 as corrected 2026-11-29 — "`unlockFailed` for each wrong passcode, with `request` (`unlock`
            // or `passcode`) and `attempts`, the count so far".
            note(["event": .string("unlockFailed"), "request": .string(type), "attempts": .number(Double(attempts))],
                 "A wrong passcode, \(attempts) in a row")
            if let retryMs {
                refuse(Rejection(reason: .tooManyAttempts, message: "too many wrong passcodes; try again in \((retryMs + 999) / 1000) s"), retryMs: retryMs)
            } else {
                refuse(Rejection(reason: .badPasscode, message: "the passcode is wrong"))
            }
        case .reset:
            let reply = self
            engine.control.lockRequested(.reset(source: source)) { _ in reply.ok() }
        case .token(let token):
            guard type == "newToken" else { return ok(["token": .string(token)]) }
            // Spec 10 §12 — "Makes a new token, closes every LAN connection so clients sign in with the new one, and
            // answers it".
            hub.setToken(token)
            hub.closeLanConnections()
            hub.tokenRenewed?()
            note(["event": .string("tokenRenewed")], "Made a new API token")
            ok(["token": .string(token)])
        case .refused(let rejection, let retryMs):
            refuse(rejection, retryMs: retryMs)
        }
    }
}
