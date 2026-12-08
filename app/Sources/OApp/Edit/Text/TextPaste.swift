// OApp — Spec 11 §5, "Paste": the one group a paste sends.

import Foundation
import OCore

/// Spec 11 §5, "No breaks" — the answers to "A paste of more than four lines
/// with no blank lines and no section lines asks how to break it: Every Line a
/// Cue, Two Lines per Cue or Keep in This Cue."
public enum PasteBreaks: Equatable, Sendable {
    case everyLine, twoLines, keep
}

/// Spec 11 §5, "Paste" — what a paste sends: "all in one group (Spec 5 §5)",
/// so "one undo takes it back". Pure; nil when there is nothing to send.
public enum TextPaste {
    /// What a paste sends, and where the caret goes on: the cue whose text the
    /// paste ended in, that text, and the caret's place in it, before what
    /// followed the caret.
    public struct Result: Equatable, Sendable {
        public var sending: Sending
        public var caret: UUID
        public var text: String
        public var at: Int
        /// How many cues it made.
        public var made: Int
    }

    /// "SongSelect's footer ... its song number fills the list's CCLI number
    /// and its © line its copyright, where they are empty".
    static func footer(_ sheet: LyricSheet, list: List) -> [Command] {
        var commands: [Command] = []
        if let ccli = sheet.ccli, list.ccli.isEmpty {
            commands.append(.edit(EditCommand(.list(list.number), .set(path: "ccli", value: .string(ccli)))))
        }
        if let copyright = sheet.copyright, list.copyright.isEmpty {
            commands.append(.edit(EditCommand(.list(list.number), .set(path: "copyright", value: .string(copyright)))))
        }
        return commands
    }

    /// Spec 11 §5 (Adam, 2026-11-28, G-53) — a pasted cue is "labeled by the
    /// start of its text (... its first line, cut at a word to forty
    /// characters at most), or by its section's name when it has no text".
    public static let labelLength = 40

    public static func label(_ text: String, section: String?) -> String {
        let first = text.split(separator: "\n", omittingEmptySubsequences: true).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !first.isEmpty else { return section ?? "" }
        guard first.count > labelLength else { return first }
        let head = first.prefix(labelLength)
        // A word that ends at the limit stays whole; otherwise the cut goes back to the last space, unless there is none.
        if first[head.endIndex] == " " { return String(head) }
        if let space = head.lastIndex(of: " "), space > head.startIndex { return head[..<space].trimmingCharacters(in: .whitespaces) }
        return String(head)
    }

    /// A cue a paste makes: its text in a write with `fields`, or a clear when
    /// it has none ("a bare "Instrumental", makes one empty cue in that
    /// section, which clears"); every other channel held.
    static func cue(_ text: String, uuid: UUID, label: String, section: String?, sectionUuid: UUID? = nil, sectionHue: String? = nil,
                    fields: [String: String], channel: Int) -> Cue {
        guard !text.isEmpty else {
            var cue = TextEdits.newCue(uuid: uuid, label: label, section: section, sectionUuid: sectionUuid, sectionHue: sectionHue, write: nil)
            cue.commands = [GuardedCommand(.channelClear(channel: .number(channel)))]
            return cue
        }
        var fields = fields
        fields["body"] = text
        return TextEdits.newCue(uuid: uuid, label: label, section: section, sectionUuid: sectionUuid, sectionHue: sectionHue,
                                write: ChannelWrite(channel: .number(channel), content: .text(fields: fields)))
    }

    /// Spec 7 §2 as corrected 2026-12-07 (Area 25) — "Edits that make a new section give it an identity no other
    /// section in the list has: ... the cues a pasted section line names; and each copy a repeat makes": a chunk's
    /// section's identity, from `identities`, one for each section the paste makes (`LyricSheet.sections`).
    static func identity(of chunk: LyricSheet.Chunk, in identities: [UUID]) -> UUID? {
        guard let run = chunk.run, identities.indices.contains(run) else { return nil }
        return identities[run]
    }

    /// Spec 11 §5, "Into a list with no cues" — "one cue per chunk, all in
    /// one group (Spec 5 §5), each holding every other channel, labeled by the
    /// start of its text (Adam, 2026-11-28, G-53 ...), or by its section's
    /// name when it has no text, and with its section. Pasting a lyric sheet
    /// into a new list makes the song in one step, and one undo takes it back."
    /// `uuids` holds one for each chunk, in order, and `identities` one for each section the paste makes.
    public static func intoEmpty(_ sheet: LyricSheet, uuids: [UUID], identities: [UUID] = [], list: List, channel: Int) -> Result? {
        guard !sheet.chunks.isEmpty, uuids.count >= sheet.chunks.count else { return nil }
        var commands: [Command] = []
        for (index, chunk) in sheet.chunks.enumerated() {
            let made = cue(chunk.text, uuid: uuids[index], label: label(chunk.text, section: chunk.section), section: chunk.section,
                           sectionUuid: identity(of: chunk, in: identities), fields: [:], channel: channel)
            commands.append(TextEdits.insert(made, at: index, list: list.number))
        }
        commands += footer(sheet, list: list)
        let last = sheet.chunks[sheet.chunks.count - 1].text
        return Result(sending: Sending(commands), caret: uuids[sheet.chunks.count - 1], text: last,
                      at: (last as NSString).length, made: sheet.chunks.count)
    }

    /// Spec 11 §5, "Into a chunk" — "the paste goes in at the caret as if
    /// typed with a split at each break. The chunk keeps the text before the
    /// caret and the first paragraph; each later paragraph becomes a new cue
    /// after it, in a write with the other fields of the chunk's, the last one
    /// also taking the text that followed the caret, each labeled by the start
    /// of its text as above (G-53), with the section a section line gave it, or
    /// the chunk's with its identity and hue (Spec 7 §2). One group, with the
    /// chunk's own edit." (As corrected 2026-12-07, Area 25.)
    ///
    /// `side` is the caret's chunk as typed, `before` and `after` its text on
    /// either side of the selection, `index` its cue's place in the list,
    /// `uuids` one for each new cue, and `identities` one for each section the
    /// paste makes. Area 10 readings: a paste that opens with a section line
    /// breaks at the caret, so its first paragraph is a new cue too; a paste
    /// that ends with a line end puts what followed the caret on a line of its
    /// own.
    public static func intoChunk(_ sheet: LyricSheet, side: TextSide, before: String, after: String, index: Int, uuids: [UUID],
                                 identities: [UUID] = [], list: List, channel: Int) -> Result? {
        var rest = sheet.chunks
        var own = before
        if !sheet.leadingBreak, let first = rest.first {
            // The space the paste began with stays where it meets text on the caret's line.
            own += (own.isEmpty || own.hasSuffix("\n") ? "" : sheet.leadingSpace) + first.text
            rest.removeFirst()
        }
        guard uuids.count >= rest.count else { return nil }
        /// What followed the caret, after the paste's last text: on a line of its own when the paste ended one.
        func ending(_ text: String) -> String {
            guard !text.isEmpty, !after.isEmpty else { return text + after }
            if after.hasPrefix("\n") { return text + after }
            return sheet.endsWithLine ? text + "\n" + after : text + sheet.trailingSpace + after
        }
        var ownAt = (own as NSString).length
        if rest.isEmpty {
            own = ending(own)
        } else if own.hasSuffix("\n") {
            // "The text above stays with the cue", as at a split: the line end at the break goes with it.
            own.removeLast()
            ownAt -= 1
        }
        let ownEdit = TextBreaks.body(own, of: side, list: list.number, channel: channel)
        let fields = TextBreaks.fields(of: side, channel: channel)
        var commands = ownEdit?.commands ?? []
        var caret = side.cue.uuid
        var text = own
        var at = ownAt
        for (offset, chunk) in rest.enumerated() {
            var body = chunk.text
            if offset == rest.count - 1 {
                at = (body as NSString).length
                body = ending(body)
                caret = uuids[offset]
                text = body
            }
            // A section line's chunk is in the section it starts; any other goes on in the chunk's.
            let named = chunk.section != nil
            let section = named ? chunk.section : side.cue.section
            let made = cue(body, uuid: uuids[offset], label: label(body, section: section), section: section,
                           sectionUuid: named ? identity(of: chunk, in: identities) : side.cue.sectionUuid,
                           sectionHue: named ? nil : side.cue.sectionHue, fields: fields, channel: channel)
            commands.append(TextEdits.insert(made, at: index + 1 + offset, list: list.number))
        }
        commands += footer(sheet, list: list)
        guard !commands.isEmpty else { return nil }
        return Result(sending: Sending(commands), caret: caret, text: text, at: at, made: rest.count)
    }
}
