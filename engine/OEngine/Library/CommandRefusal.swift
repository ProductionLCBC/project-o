// OEngine — Spec 2 §8 and §9 as corrected 2026-12-08 (Area 28), a refusal on the `commands` topic.

import Foundation
import OCore

/// Spec 2 §9 as corrected 2026-12-08 (Area 28) — the `commands` topic "also
/// sends each refusal, from any source, as it happens: the line the command
/// would have been, with `result: "rejected"` and its `reason`, the `source`
/// and `ts`, and the `seq` of the last line logged before it, without
/// `group`, `kind` or `undo`; with `command` and `text` when it parsed, else
/// `text` alone, what was sent (an OSC message as its address and arguments,
/// an API command that didn't read as its JSON), cut at 1,000 characters. A
/// refusal is never written, and no answer holds one."
public struct CommandRefusal: Equatable, Sendable {
    /// "cut at 1,000 characters".
    public static let textLimit = 1000

    public var ts: String
    /// The `seq` of the last line logged before it; the log sets it (`CommandLog.refuse`).
    public var seq: Int
    public var source: CommandSource
    /// The command, when what was sent parsed.
    public var command: Command?
    /// The command's canonical text, or what was sent.
    public var text: String
    public var rejection: Rejection

    public init(ts: String, seq: Int = 0, source: CommandSource, command: Command? = nil, text: String, rejection: Rejection) {
        self.ts = ts
        self.seq = seq
        self.source = source
        self.command = command
        self.text = text.count > Self.textLimit ? String(text.prefix(Self.textLimit)) : text
        self.rejection = rejection
    }

    /// A command that parsed and was refused: its object and its canonical
    /// text, or, for one outside the vocabulary that has none, its JSON as sent.
    public init(ts: String, source: CommandSource, command: Command, rejection: Rejection) {
        let text = CommandText.print(command) ?? (try? JSONCoding.encode(command)).map(JSONCanonical.line) ?? command.cmd
        self.init(ts: ts, source: source, command: command, text: text, rejection: rejection)
    }

    /// Spec 2 §8 as corrected 2026-12-08 — "A group refused whole is refused
    /// for each of its commands, each with the group's reason, which names the
    /// command that failed (G-158)."
    public static func group(_ group: CommandGroup, _ rejection: Rejection, ts: String) -> [CommandRefusal] {
        group.commands.map { CommandRefusal(ts: ts, source: group.source, command: $0.command, rejection: rejection) }
    }

    /// Spec 2 §9 — the refusal as the `commands` topic sends it.
    public var event: JSONValue {
        var members: [String: JSONValue] = [
            "type": .string("event"), "topic": .string("commands"), "ts": .string(ts), "seq": .number(Double(seq)),
            "source": (try? JSONCoding.encode(source)) ?? .object(["kind": .string(source.kind.rawValue)]),
            "result": .string("rejected"), "reason": .string("\(rejection.reason.rawValue): \(rejection.message)"),
            "text": .string(text),
        ]
        if let command, let object = try? JSONCoding.encode(command) { members["command"] = object }
        return .object(members)
    }

    /// Spec 2 §9 — "an OSC message as its address and arguments": the address,
    /// then each argument with its type as Spec 2 §6 writes them (`s:"engine"`,
    /// `i:30`).
    public static func text(of message: OSCMessage) -> String {
        ([message.address] + message.arguments.map(Self.text(of:))).joined(separator: " ")
    }

    static func text(of argument: OSCArgument) -> String {
        switch argument {
        case .int32(let value): return "i:\(value)"
        case .float32(let value): return "f:\(value)"
        case .string(let value): return "s:" + JSONCanonical.line(.string(value))
        case .blob(let data): return "b:\(data.count) bytes"
        case .int64(let value): return "h:\(value)"
        case .double(let value): return "d:\(value)"
        case .timetag(let value): return "t:\(value)"
        case .bool(let value): return value ? "T" : "F"
        case .null: return "N"
        case .impulse: return "I"
        }
    }
}
