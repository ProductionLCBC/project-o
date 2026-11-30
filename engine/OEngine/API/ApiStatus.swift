// OEngine — Spec 10 §3, the `engine`, `thumbnails` and `metrics` topics.

import Foundation
import OCore

/// Spec 10 §3, the `engine` topic — "The run; the lock and whether a
/// passcode is set (§12); the LAN listener's state (`open`, `closed` or
/// `waiting`) and client count; the last state this run, put back with what
/// didn't come back, or skipped with Spec 9 §2's reason; and badges. Also
/// remote activity", sent "On subscribe and on change; remote activity at
/// most ten times a second".
///
/// Control side, once a build. The standing event is kept as the topic's
/// current value, so a new subscriber gets it at once; `remote` is an event
/// of its own and is never kept.
final class ApiStatus {
    /// Spec 10 §3 — a `watchdog` or `gpu` badge stands for "a recovery or a
    /// device reset within the last five minutes".
    static let recentNanoseconds: Int64 = 300 * 1_000_000_000
    /// "remote activity at most ten times a second".
    static let remoteIntervalNanoseconds: Int64 = 100_000_000
    /// Spec 10 §3 — `remote` "lists the sources of the commands that arrived
    /// from outside the app ...: `osc`, `api`, `midi`, `streamdeck`".
    static let remoteSources: Set<SourceKind> = [.osc, .api, .midi, .streamdeck]

    private var standing: JSONValue?
    private var watchdogRecoveries = 0
    private var watchdogAt: Int64?
    private var gpuFailures: Int64 = 0
    private var gpuAt: Int64?
    private var remote: Set<String> = []
    private var remoteAt: Int64 = .min
    private var tiles: Set<String>?
    private var metricsSecond: Int64 = -1
    /// Spec 10 §3 as corrected 2026-11-28 — `oscAt`, "when the last OSC command arrived, as an ISO 8601 time", "at
    /// most once a minute while OSC keeps arriving": the minute it is of.
    private var oscAt: String?
    /// Spec 10 §3 as corrected 2026-11-30 — the `errors` badge's `recent`: "the newest twenty".
    static let recentErrors = 20
    /// The `errors` badge as last built, and what it was built from, so it is built again only when that changes.
    private var builtErrors: (count: Int, oldest: Date?, newest: Date?, badge: JSONValue)?
    private let minuteFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func publish(engine: Engine, snapshot: ApiSnapshot, now: MonotonicTime) {
        let control = engine.control
        let publisher = engine.publisher

        // Badges that stand for something recent: remember when it happened.
        let recoveries = engine.watchdog.recoveries
        if recoveries > watchdogRecoveries { watchdogAt = now.nanoseconds }
        watchdogRecoveries = recoveries
        let failures = engine.render.gpuFailures
        if failures > gpuFailures { gpuAt = now.nanoseconds }
        gpuFailures = failures

        var badges: [JSONValue] = []
        func badge(_ kind: String, level: String? = nil) {
            var members: [String: JSONValue] = ["kind": .string(kind)]
            if let level { members["level"] = .string(level) }
            badges.append(.object(members))
        }
        // "`thermal` (serious or critical), `memory` (warning or critical pressure), `watchdog` or `gpu` ..., `clock`
        // (running on a fallback clock, Spec 4 §2) or `keychain` (an item can't be read, §12)".
        let thermal = engine.thermal.level
        if thermal == .serious || thermal == .critical { badge("thermal", level: thermal.rawValue) }
        let memory = engine.pressure.level
        if memory == .warning || memory == .critical { badge("memory", level: memory.rawValue) }
        if let at = watchdogAt, now.nanoseconds - at <= Self.recentNanoseconds { badge("watchdog") }
        if let at = gpuAt, now.nanoseconds - at <= Self.recentNanoseconds { badge("gpu") }
        if let scheduler = engine.scheduler, scheduler.activeClock !== engine.clock { badge("clock") }
        var lan = engine.api.lan
        // Spec 10 §12 — the keeper reads both items, the passcode's and the token's (Area 18).
        if lan.keychainUnreadable || engine.secrets?.keychainUnreadable == true { badge("keychain") }
        if let errors = errorsBadge(engine.log, now: control.variables.now()) { badges.append(errors) }
        // Spec 10 §2 — "the engine retries a refused registration or send every few seconds, and the `engine` topic
        // shows the LAN as waiting meanwhile": a listener that is open while OSC sends are held back is waiting too.
        if lan.state == .open, engine.oscRefused?() == true { lan.state = .waiting }

        let lastState: JSONValue
        switch engine.launchReport?.lastState {
        case .restored(let writtenAt, let left):
            lastState = .object(["restored": .bool(true), "writtenAt": writtenAt.map(JSONValue.string) ?? .null, "left": .array(left.map(\.json))])
        case .skipped(let reason, let writtenAt):
            lastState = .object(["restored": .bool(false), "reason": .string(reason.rawValue), "writtenAt": writtenAt.map(JSONValue.string) ?? .null])
        case .some(.none), nil:
            lastState = .null
        }

        // Spec 10 §3 as corrected 2026-11-28 — `oscAt`, to the minute, so a stream of OSC changes it once a minute.
        let oscArrived = control.lastResults.contains { $0.lines.first?.executed.source.kind == .osc }
            || control.lastRejected.contains { $0.source.kind == .osc }
        if oscArrived {
            let wall = control.variables.now()
            let minute = Date(timeIntervalSince1970: (wall.timeIntervalSince1970 / 60).rounded(.down) * 60)
            oscAt = minuteFormatter.string(from: minute)
        }
        let rate = control.pacing.masterRate
        let fields: [String: JSONValue] = [
            // Spec 10 §3 as corrected 2026-11-28 — "the tick the engine runs at, `tick` as `{num, den}`", "`restart`", "`oscAt`".
            "tick": .object(["num": .number(Double(rate.num)), "den": .number(Double(rate.den))]),
            "restart": .bool(control.restartWaiting),
            "oscAt": oscAt.map(JSONValue.string) ?? .null,
            "run": .string(engine.run.uuidString.lowercased()),
            "lock": .bool(snapshot.machine.settings.operatorLock.enabled),
            // Spec 10 §3 as corrected 2026-11-29 — "`passcode` being true or false, or null while its Keychain item
            // hasn't been read or can't be read".
            "passcode": engine.secrets?.isSet.map(JSONValue.bool) ?? .null,
            "lan": .object(["state": .string(lan.state.rawValue), "clients": .number(Double(lan.clients))]),
            "lastState": lastState,
            "badges": .array(badges),
        ]
        let facts = JSONValue.object(fields)
        if standing != facts {
            standing = facts
            publisher.publish(current: ApiEvents.event("engine", fields, seq: snapshot.seq))
        }

        // "remote activity": the sources of what arrived from outside the app, coalesced.
        for result in control.lastResults {
            if let kind = result.lines.first?.executed.source.kind, Self.remoteSources.contains(kind) { remote.insert(kind.rawValue) }
        }
        for rejected in control.lastRejected where Self.remoteSources.contains(rejected.source.kind) { remote.insert(rejected.source.kind.rawValue) }
        if !remote.isEmpty, remoteAt == .min || now.nanoseconds - remoteAt >= Self.remoteIntervalNanoseconds {
            publisher.publish(ApiEvents.event("engine", ["remote": .array(remote.sorted().map(JSONValue.string))], seq: snapshot.seq))
            remote = []
            remoteAt = now.nanoseconds
        }

        // Spec 10 §3, `thumbnails` — "a pool tile written, with its id and file".
        if let known = tiles {
            let written = snapshot.mediaTiles.subtracting(known)
            if !written.isEmpty, let folder = snapshot.tilesFolder {
                let entries = snapshot.library.mediaIndex.entries + snapshot.machine.mediaLocal.entries
                for entry in entries {
                    guard let name = MediaPosters.tileName(of: entry), written.contains(name) else { continue }
                    publisher.publish(ApiEvents.event("thumbnails", ["id": .string(entry.id),
                                                                     "file": .string(ApiQueries.relative(folder.appendingPathComponent(name), to: engine.machineRoot))],
                                                      seq: snapshot.seq))
                }
            }
        }
        tiles = snapshot.mediaTiles

        publishMetrics(engine: engine, snapshot: snapshot)
    }

    /// Spec 10 §3 as corrected 2026-11-30 — "`errors` ...: the engine logged errors in the last five minutes, with
    /// `count` and `recent`, the newest twenty, each with `at` and `text`, the line as the engine logged it". `recent`
    /// runs newest first, as the app lists them (§14). Read on the wall clock the log's lines are stamped by.
    private func errorsBadge(_ log: EngineLog, now: Date) -> JSONValue? {
        let errors = log.errors(since: now.addingTimeInterval(-Double(Self.recentNanoseconds) / 1_000_000_000))
        guard let oldest = errors.first?.at, let newest = errors.last?.at else {
            builtErrors = nil
            return nil
        }
        if let built = builtErrors, built.count == errors.count, built.oldest == oldest, built.newest == newest { return built.badge }
        let recent = errors.suffix(Self.recentErrors).reversed().map { entry -> JSONValue in
            .object(["at": .string(minuteFormatter.string(from: entry.at)), "text": .string(entry.message)])
        }
        let badge = JSONValue.object(["kind": .string("errors"), "count": .number(Double(errors.count)), "recent": .array(recent)])
        builtErrors = (errors.count, oldest, newest, badge)
        return badge
    }

    private func publishMetrics(engine: Engine, snapshot: ApiSnapshot) {
        let publisher = engine.publisher
        // Spec 4 §13 — the `metrics` topic, "Once a second", while someone listens; worked out off the control thread.
        let second = snapshot.rate.num > 0 ? snapshot.frame * Int64(snapshot.rate.den) / Int64(snapshot.rate.num) : 0
        if second != metricsSecond {
            metricsSecond = second
            if let source = engine.metricsSource, !engine.api.subscribers(of: "metrics").isEmpty {
                let seq = snapshot.seq
                engine.api.workers.async {
                    guard case .object(let members)? = try? JSONCoding.encode(source()) else { return }
                    publisher.publish(ApiEvents.event("metrics", members, seq: seq))
                }
            }
        }
    }
}

/// Spec 10 §2 — the LAN listener as the `engine` topic reports it: "Until it
/// has the token, the LAN listener stays closed and the `engine` topic says
/// so"; "the `engine` topic shows the LAN as waiting meanwhile".
public struct LanStanding: Equatable, Sendable {
    public enum State: String, Sendable {
        case open
        case closed
        case waiting
    }

    public var state: State = .closed
    public var clients = 0
    /// Spec 10 §3 — the `keychain` badge: "an item can't be read".
    public var keychainUnreadable = false

    public init() {}
}
