// OCore — Spec 2 §5, groups and selection expansion.

import Foundation

/// Spec 2 §5 — "Commands submitted together (a cue's commands, a macro's, a
/// UI expansion) carry a shared `group` id in their log entries, so undo
/// treats them as one step." Spec 2 §9 writes it as `"group": "g-7f1a"`. The
/// engine supplies ids; `init(uuid:)` makes one with eight hex characters,
/// enough for a day of entries (the spec's four would collide).
public struct GroupID: RawRepresentable, Hashable, Codable, Sendable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(uuid: UUID) {
        let hex = uuid.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        self.rawValue = "g-" + hex.prefix(8)
    }

    public static func random() -> GroupID {
        GroupID(uuid: UUID())
    }
}

/// Spec 2 §9 — `fire` "appears only on the first command of a cue group and
/// snapshots the list's title and CCLI number at fire time, since masters
/// change later; CCLI reporting is a query over these lines."
///
/// Spec 2 §9 as corrected 2026-12-08 (Area 28) — "It also keeps, at fire
/// time, `by`, the `seq` of the line that fired the cue ..., the cue's
/// number, `cue`, and its `label`; each is written only when it has a value,
/// so an older line reads as before."
public struct FireRecord: Codable, Equatable, Sendable {
    public var listTitle: String
    public var ccli: String
    /// The `seq` of the line that fired the cue.
    public var by: Int?
    /// The cue's number, its 1-based place in its list (Spec 1 §4).
    public var cue: Int?
    /// The cue's label; nil when it has none.
    public var label: String?
    /// Never written: the place of the line that fired the cue among the
    /// run's executed commands, as the runner marks it. The log turns it into
    /// `by` once that line has its `seq` (`resolved(firstSeq:)`).
    public var firedBy: Int? = nil

    public init(listTitle: String, ccli: String, by: Int? = nil, cue: Int? = nil, label: String? = nil, firedBy: Int? = nil) {
        self.listTitle = listTitle
        self.ccli = ccli
        self.by = by
        self.cue = cue
        self.label = label
        self.firedBy = firedBy
    }

    private enum CodingKeys: String, CodingKey {
        case listTitle, ccli, by, cue, label
    }

    /// The record as logged, for a run whose first line gets `firstSeq`: the
    /// place of the line that fired the cue becomes that line's `seq`.
    public func resolved(firstSeq: Int) -> FireRecord {
        guard let place = firedBy else { return self }
        var logged = self
        logged.by = firstSeq + place
        logged.firedBy = nil
        return logged
    }
}

extension ExecutedCommand {
    /// Spec 2 §9 — the command as its run is logged from `firstSeq`: its fire
    /// record's `by` given (`FireRecord.resolved(firstSeq:)`).
    public func resolvingFire(firstSeq: Int) -> ExecutedCommand {
        guard let fire, fire.firedBy != nil else { return self }
        var logged = self
        logged.fire = fire.resolved(firstSeq: firstSeq)
        return logged
    }
}

extension HeldEdit {
    /// Spec 2 §9 — a held edit of a run logged from `firstSeq`, which runs
    /// later in a run of its own: its fire record's `by` given now, from the
    /// run that fired its cue.
    public func resolvingFire(firstSeq: Int) -> HeldEdit {
        guard let fire, fire.firedBy != nil else { return self }
        var logged = self
        logged.fire = fire.resolved(firstSeq: firstSeq)
        return logged
    }
}

/// Spec 2 §5 — a group: the commands submitted together, the source they
/// share (Spec 2 §5's table) and, for a cue group, the fire record. `client`
/// names who sent it, for Spec 5 §5's typing ("Edits that set the same text,
/// from the same client, fold into one edit per second"): the OSC sender, an
/// API connection, a name in the harness. It is never logged.
public struct CommandGroup: Equatable, Sendable {
    public var id: GroupID
    public var source: CommandSource
    public var commands: [GuardedCommand]
    public var fire: FireRecord?
    public var client: String?

    public init(id: GroupID, source: CommandSource, commands: [GuardedCommand], fire: FireRecord? = nil, client: String? = nil) {
        self.id = id
        self.source = source
        self.commands = commands
        self.fire = fire
        self.client = client
    }

    public init(id: GroupID, source: CommandSource, commands: [Command], fire: FireRecord? = nil, client: String? = nil) {
        self.init(id: id, source: source, commands: commands.map { GuardedCommand($0) }, fire: fire, client: client)
    }
}

/// Spec 2 §5 — "`selected` is a UI token, never a command argument. When the
/// operator presses a button that acts on the selection, the UI expands it to
/// one command per selected channel at that moment (`channel 2 clear`,
/// `channel 5 clear`) and submits them as a group ... Stack selection and
/// channel selection are independent tokens with the same rule."
public enum Selection {
    /// One command per selected number, in number order, each number once.
    public static func expand<S: Sequence>(_ selected: S, _ make: (Int) -> Command) -> [Command] where S.Element == Int {
        Set(selected).sorted().map(make)
    }

    /// The expansion as one group.
    public static func group<S: Sequence>(_ id: GroupID, source: CommandSource, selected: S,
                                          _ make: (Int) -> Command) -> CommandGroup where S.Element == Int {
        CommandGroup(id: id, source: source, commands: expand(selected, make))
    }
}
