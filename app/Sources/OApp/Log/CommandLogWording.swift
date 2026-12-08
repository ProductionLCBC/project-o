// OApp — Spec 10 §9 as corrected 2026-12-08 (Area 28), the command log's words: a line's time, source, command and result.

import Foundation
import OCore

/// Spec 10 §9 as corrected 2026-12-08 (Area 28), "A line" — "its time, its
/// source, its command and its result", and what a click, a copy and
/// VoiceOver make of it.
@MainActor
public enum CommandLogWording {
    /// Reading 14's colors: "done" and "no change" dim, "stepped on" amber, "blocked" and "refused" red.
    public enum Tone: Equatable, Sendable {
        case dim
        case amber
        case red
    }

    // MARK: - The time (G-142)

    /// "The time is the clock time of the line's `ts`, to the second": "9:14:03 AM", as the system formats it.
    public static func time(_ ts: String, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        format(ts, template: "jmmss", locale: locale, timeZone: timeZone)
    }

    /// "and its tooltip to the millisecond": "9:14:03.482 AM".
    public static func timeToTheMillisecond(_ ts: String, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        format(ts, template: "jmmssSSS", locale: locale, timeZone: timeZone)
    }

    /// A fold's tooltip: "its tooltip gives the first and last times".
    public static func timeTooltip(_ entry: CommandLogModel.Entry, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let last = timeToTheMillisecond(entry.line.ts, locale: locale, timeZone: timeZone)
        guard entry.count > 1 else { return last }
        return Strings.text(.logFoldTimes, timeToTheMillisecond(entry.firstTs, locale: locale, timeZone: timeZone), last)
    }

    /// "Engine started again · 9:20:11": the clock time without its AM or PM, as §9's example has it.
    public static func mark(_ entry: CommandLogModel.Entry, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        guard let date = LogClock.date(entry.line.ts) else { return Strings.text(.logMark, entry.line.ts) }
        let pattern = (DateFormatter.dateFormat(fromTemplate: "jmmss", options: 0, locale: locale) ?? "H:mm:ss")
            .replacingOccurrences(of: "a", with: "")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{202F}\u{00A0}")))
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return Strings.text(.logMark, formatter.string(from: date))
    }

    private static func format(_ ts: String, template: String, locale: Locale, timeZone: TimeZone) -> String {
        guard let date = LogClock.date(ts) else { return ts }
        return formatter(template: template, locale: locale, timeZone: timeZone).string(from: date)
    }

    /// One formatter for each pattern, locale and zone, kept: making one is what costs, and a fader's fold asks for
    /// three each burst (its time, and its tooltip's first and last). A change of the Mac's region, clock or zone
    /// makes another.
    private static var formatters: [String: DateFormatter] = [:]

    private static func formatter(template: String, locale: Locale, timeZone: TimeZone) -> DateFormatter {
        let key = [template, locale.identifier, "\(locale.hourCycle)", timeZone.identifier].joined(separator: "\u{1}")
        if let kept = formatters[key] { return kept }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[key] = formatter
        return formatter
    }

    // MARK: - The source (G-143)

    /// "The source is its words (§15), on a line that sits under no other (G-143)."
    public static func source(_ row: CommandLogModel.Row) -> String {
        row.depth == 0 ? SourceWords.log(row.entry.line.source) : ""
    }

    // MARK: - The command (G-154)

    /// "The command is its canonical text, a media hash cut to its first 12 hex characters as the bar shows it (Spec 2
    /// §2; G-154)." A refusal's is what was sent; a note's, its words.
    public static func command(_ line: CommandLogLine) -> String {
        line.kind == .note ? line.text : shortened(line.text)
    }

    /// Spec 2 §2 — "Hashes may be abbreviated to their first 12 hex characters in the command bar and are expanded on
    /// parse". Words inside quotes are a text's own and stay whole.
    public static func shortened(_ text: String) -> String {
        guard text.contains("sha256:") else { return text }
        var out = ""
        var quoted = false
        var escaped = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if quoted {
                out.append(character)
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { quoted = false }
                index = text.index(after: index)
                continue
            }
            if character == "\"" {
                quoted = true
                out.append(character)
                index = text.index(after: index)
                continue
            }
            if text[index...].hasPrefix("sha256:") {
                let hexStart = text.index(index, offsetBy: 7)
                var hexEnd = hexStart
                while hexEnd < text.endIndex, text[hexEnd].isHexDigit { hexEnd = text.index(after: hexEnd) }
                let hex = text[hexStart..<hexEnd]
                out += "sha256:" + hex.prefix(12)
                index = hexEnd
                continue
            }
            out.append(character)
            index = text.index(after: index)
        }
        return out
    }

    /// "that line names the cue after its command, "→ cue 3 · Verse 1", from the record's `cue` and `label`".
    public static func fired(_ entry: CommandLogModel.Entry) -> String? {
        guard let fire = entry.fired, let cue = fire.cue else { return nil }
        guard let label = fire.label, !label.isEmpty else { return Strings.text(.logFiredUnlabeled, cue) }
        return Strings.text(.logFired, cue, label)
    }

    /// "then the count, "×84"".
    public static func count(_ entry: CommandLogModel.Entry) -> String? {
        entry.count > 1 ? Strings.text(.logFold, entry.count) : nil
    }

    // MARK: - The result (G-153)

    /// ""done" for `ok`, "no change" for `noop`, "stepped on", "blocked", or "refused" with the engine's reason". The
    /// reason as the bar shows it: the engine's sentence, else its code. A note has none.
    public static func result(_ line: CommandLogLine) -> String? {
        switch line.result {
        case "ok"?: return Strings.text(.logResultOk)
        case "noop"?: return Strings.text(.logResultNoop)
        case "stepped"?, "steppedOn"?: return Strings.text(.logResultStepped)
        case "blocked"?: return Strings.text(.logResultBlocked)
        case "rejected"?:
            guard let reason = line.reason else { return Strings.text(.logResultRefused) }
            let rejection = EngineRejection(reason: reason)
            let words = rejection.message.isEmpty ? rejection.code : rejection.message
            return words.isEmpty ? Strings.text(.logResultRefused) : Strings.text(.logResultRefusedBecause, words)
        case let other?: return other
        case nil: return nil
        }
    }

    public static func tone(_ line: CommandLogLine) -> Tone {
        switch line.result {
        case "stepped"?, "steppedOn"?: return .amber
        case "blocked"?, "rejected"?: return .red
        default: return .dim
        }
    }

    // MARK: - The count and Sources (§9, "The panel" and "The filter and the search")

    /// ""312 lines", or "12 of 312 lines" while the filter or the search hides some".
    public static func count(shown: Int, total: Int) -> String {
        shown == total ? Strings.counted(.logCount, total) : Strings.counted(.logCountOf, total, shown)
    }

    /// "Its button reads "All Sources", one source's words, or "4 Sources"."
    public static func sourcesButton(_ filter: CommandLogFilter) -> String {
        let checked = filter.checked
        if checked.count == CommandLogFilter.items.count { return Strings.text(.logSourcesAll) }
        if checked.count == 1, let only = checked.first { return SourceWords.item(only) }
        return Strings.counted(.logSourcesCount, checked.count)
    }

    // MARK: - What a click, a copy, the search and VoiceOver make of a line

    /// "A click on a line ... puts its command in the bar, unsent ... a note puts nothing there." A refusal's is what
    /// was sent.
    public static func barText(_ entry: CommandLogModel.Entry) -> String? {
        guard !entry.isMark, entry.line.kind != .note else { return nil }
        return command(entry.line)
    }

    /// The words a line shows after its command: the count, then the cue it fired.
    public static func commandWords(_ entry: CommandLogModel.Entry) -> String {
        [command(entry.line), count(entry), fired(entry)].compactMap { $0 }.joined(separator: " ")
    }

    /// "⌘C copies the selected lines as they are shown, one a row, a tab between the columns and two spaces a level
    /// before a command (G-147)."
    public static func copyText(_ rows: [CommandLogModel.Row], locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        rows.compactMap { row -> String? in
            guard !row.entry.isMark else { return nil }
            return [time(row.entry.line.ts, locale: locale, timeZone: timeZone), source(row),
                    String(repeating: "  ", count: row.depth) + commandWords(row.entry), result(row.entry.line) ?? ""].joined(separator: "\t")
        }.joined(separator: "\n")
    }

    /// "The search field keeps the lines whose words hold what is typed": what the line shows, its time aside.
    public static func searchWords(_ entry: CommandLogModel.Entry, depth: Int) -> String {
        [depth == 0 ? SourceWords.log(entry.line.source) : nil, commandWords(entry), result(entry.line)].compactMap { $0 }.joined(separator: " ")
    }

    /// Spec 10 §15 — a line as VoiceOver reads it: its time, source, command and result, and what ran it.
    public static func voice(_ row: CommandLogModel.Row, parent: CommandLogModel.Entry? = nil,
                             locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let entry = row.entry
        if entry.isMark { return mark(entry, locale: locale, timeZone: timeZone) }
        let when = time(entry.line.ts, locale: locale, timeZone: timeZone)
        let from = SourceWords.log(entry.line.source)
        if entry.line.kind == .note { return Strings.text(.logVoiceNote, when, from, entry.line.text) }
        var words = Strings.text(.logVoiceRow, when, from, commandWords(entry), result(entry.line) ?? "")
        if entry.count > 1 { words += ", " + Strings.counted(.logVoiceTimes, entry.count) }
        if let parent, let ran = ranBy(parent) { words += ", " + ran }
        return words
    }

    /// What a line under another was run by, for VoiceOver: "in cue 3, Verse 1" or "in macro 4".
    private static func ranBy(_ parent: CommandLogModel.Entry) -> String? {
        if let number = parent.line.macroNumber { return Strings.text(.logVoiceInMacro, number) }
        guard let fire = parent.fired, let cue = fire.cue else { return nil }
        guard let label = fire.label, !label.isEmpty else { return Strings.text(.logVoiceInCueUnlabeled, cue) }
        return Strings.text(.logVoiceInCue, cue, label)
    }
}
