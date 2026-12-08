// OApp — Spec 11 §5, "Paste": a pasted lyric sheet read as the cues it makes.

import Foundation

/// The words a paste recognizes. Spec 11 §10 — "The section names, repeat
/// marks and SongSelect's footer are matched on paste as the catalog lists
/// them, English in v1, so a translated catalog brings its own."
public struct LyricWords: Equatable, Sendable {
    /// E3's section names, each written as a section line's section is written (G-52).
    public var sections: [String]
    /// The letter of a repeat mark: the "x" of "2x" and "x2". "×" is one too, in any catalog.
    public var repeatMark: String
    /// How SongSelect's footer begins: "A closing block that starts with a line beginning "CCLI Song #"".
    public var footer: String

    public init(sections: [String], repeatMark: String, footer: String) {
        self.sections = sections
        self.repeatMark = repeatMark
        self.footer = footer
    }

    /// Spec 11 §5, "Section lines" — "The names are E3's ... (Intro, Verse,
    /// Verse 1, Pre-Chorus, Chorus, Bridge, Tag, Interlude, Instrumental,
    /// Outro, Ending)".
    public static let english = LyricWords(sections: ["Intro", "Verse", "Pre-Chorus", "Chorus", "Bridge", "Tag", "Interlude", "Instrumental", "Outro", "Ending"],
                                           repeatMark: "x", footer: "CCLI Song #")

    /// The words as the app's catalog lists them; English where it lists none.
    @MainActor
    public static var catalog: LyricWords {
        func listed(_ key: StringKey) -> String? {
            let text = Strings.text(key).trimmingCharacters(in: .whitespaces)
            return text.isEmpty || text == key.rawValue ? nil : text
        }
        let names = listed(.textPasteSectionNames)?.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return LyricWords(sections: names.flatMap { $0.isEmpty ? nil : $0 } ?? english.sections,
                          repeatMark: listed(.textPasteRepeatMark) ?? english.repeatMark,
                          footer: listed(.textPasteSongSelectFooter) ?? english.footer)
    }
}

/// Spec 11 §5, "Paste" (E2, E3, choices A-4 and A-15) — what a pasted text
/// makes: its chunks, each a cue's text and section, and what SongSelect's
/// footer says. Pure: `TextPaste` makes the edits from it.
public struct LyricSheet: Equatable, Sendable {
    /// How the text breaks into cues.
    public enum Breaking: Equatable, Sendable {
        /// ⌘V in the document: "a run of blank lines is one break", and a section line is one.
        case paragraphs
        /// ⌘V in the sheet view (G-52), and Every Line a Cue: "a blank line only parts the text, making no cue of its own".
        case everyLine
        /// Paste as Two-Line Cues (A-15), and Two Lines per Cue: "a cue of every two lines within each paragraph, an odd
        /// last line alone".
        case twoLines
    }

    /// One cue's text and section. A bare section's chunk has no text: "makes one empty cue in that section, which clears".
    public struct Chunk: Equatable, Sendable {
        public var text: String
        public var section: String?
        /// Spec 11 §5 as corrected 2026-12-07 (Area 25) — which section the paste makes the chunk's cue part of,
        /// counted from 0: a section line "starts a section of its own with the chunks after it", and each copy a
        /// repeat makes has "a section identity of its own". Nil for text no section line has named.
        public var run: Int?

        public init(_ text: String, section: String? = nil, run: Int? = nil) {
            self.text = text
            self.section = section
            self.run = run
        }
    }

    public var chunks: [Chunk] = []
    /// How many sections the paste makes, each a `run` of its chunks, and so how many identities it needs.
    public var sections = 0
    /// The text opens with a break, a section line or a blank line, so even its first chunk is a cue of its own:
    /// "as if typed with a split at each break".
    public var leadingBreak = false
    /// The spaces the text's first line starts with, and those its last line ends with, which the lines lose and
    /// a paste into a chunk keeps where the text meets what is on either side of the caret.
    public var leadingSpace = ""
    public var trailingSpace = ""
    /// "A paste of more than four lines with no blank lines and no section lines asks how to break it".
    public var hasBreaks = false
    /// How many lines of lyrics it has.
    public var lines = 0
    /// The text ends with a line end, so what follows the caret goes on a line of its own after it.
    public var endsWithLine = false
    /// "its song number fills the list's CCLI number and its © line its copyright, where they are empty".
    public var ccli: String?
    public var copyright: String?

    public init() {}

    // MARK: - Lines

    /// Every line end a paste brings, as one: CRLF and CR (Word's paragraphs), the Unicode line and paragraph
    /// separators, the vertical tab (Word's soft return), the form feed and the next-line control.
    private static let lineEnds: [String] = ["\r\n", "\r", "\u{2028}", "\u{2029}", "\u{0B}", "\u{0C}", "\u{85}"]

    /// "Paste ... takes plain text": the text with one kind of line end.
    public static func plain(_ text: String) -> String {
        var plain = text
        // CRLF first: a Swift string holds it as one character, and NSString's search, which this is, finds the CR in it.
        for end in lineEnds { plain = plain.replacingOccurrences(of: end, with: "\n") }
        return plain
    }

    /// Spaces of every kind, a no-break space among them, and the zero-width marks Word leaves.
    private static let spaces = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}"))

    private static func trimmed(_ line: some StringProtocol) -> String {
        line.trimmingCharacters(in: spaces)
    }

    /// "A line that is empty or only spaces is blank".
    public static func isBlank(_ line: some StringProtocol) -> Bool {
        trimmed(line).isEmpty
    }

    // MARK: - Section lines and repeat marks

    private static func markPattern(_ words: LyricWords) -> String {
        "(?:" + NSRegularExpression.escapedPattern(for: words.repeatMark) + "|×)"
    }

    /// A repeat mark, "(2x)", "2x" or "x2", in brackets or not: its count.
    private static func mark(in text: String, words: LyricWords, wholeLine: Bool) -> (count: Int, start: String.Index)? {
        let mark = markPattern(words)
        let body = "[\\(\\[]?\\s*(?:(\\d{1,2})\\s*\(mark)|\(mark)\\s*(\\d{1,2}))\\s*[\\)\\]]?$"
        let pattern = wholeLine ? "^" + body : "(?:^|(?<=\\s))" + body
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let digits = [1, 2].compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }.first
        guard let count = digits.flatMap(Int.init), let start = Range(match.range, in: text)?.lowerBound else { return nil }
        return (count, start)
    }

    /// Spec 11 §5, "Repeats" — "A repeat mark on its own line ... ("(2x)", "2x", "x2")": how many times the section runs.
    public static func repeats(_ line: String, words: LyricWords) -> Int? {
        let text = trimmed(line)
        guard !text.isEmpty else { return nil }
        return mark(in: text, words: words, wholeLine: true)?.count
    }

    /// The section names, folded for matching: "PRE-CHORUS", "Pre Chorus" and "prechorus" are one name.
    private static func folded(_ name: some StringProtocol) -> String {
        String(name.lowercased().filter { !" -–_".contains($0) })
    }

    /// Spec 11 §5, "Section lines" — "A line that is only a section name ...
    /// case-insensitive, with an optional number ..., with spaces around them
    /// or none, and may end in a colon or sit in brackets or parentheses
    /// ("Verse 1:", "[Chorus]", " CHORUS 2 "). The section is written as E3
    /// spells it, with its number ("PRE-CHORUS 1" sets "Pre-Chorus 1"; G-52)";
    /// and a repeat mark "at the end of a section line". Nil for a line of lyrics.
    public static func section(_ line: String, words: LyricWords) -> (section: String, repeats: Int)? {
        var text = trimmed(line)
        var repeats = 1
        // A colon, brackets and a repeat mark come off in whichever order they were put on: "[Verse 2:]", "Chorus (x3):".
        var changed = true
        while changed, !text.isEmpty {
            changed = false
            if text.hasSuffix(":") {
                text = trimmed(text.dropLast())
                changed = true
            }
            if let (count, start) = mark(in: text, words: words, wholeLine: false), start > text.startIndex {
                repeats = count
                text = trimmed(text[..<start])
                changed = true
            }
            if let first = text.first, let last = text.last, text.count > 1, (first == "[" && last == "]") || (first == "(" && last == ")") {
                text = trimmed(text.dropFirst().dropLast())
                changed = true
            }
        }
        var name = Substring(text)
        var number: Int?
        let digits = name.reversed().prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 2 {
            number = Int(String(digits.reversed()))
            name = name.dropLast(digits.count)
        }
        let key = folded(name)
        guard !key.isEmpty, let spelled = words.sections.first(where: { folded($0) == key }) else { return nil }
        return (number.map { "\(spelled) \($0)" } ?? spelled, repeats)
    }

    // MARK: - Reading a paste

    /// Reads a pasted text as Spec 11 §5's paste rules break it.
    public static func read(_ pasted: String, breaking: Breaking, words: LyricWords) -> LyricSheet {
        var sheet = LyricSheet()
        let text = plain(pasted)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        sheet.endsWithLine = text.hasSuffix("\n") && !isBlank(text)

        // "SongSelect's footer. A closing block that starts with a line beginning "CCLI Song #" isn't lyrics".
        let footer = words.footer.lowercased()
        if let at = lines.lastIndex(where: { trimmed($0).lowercased().hasPrefix(footer) }) {
            let first = trimmed(lines[at]).dropFirst(words.footer.count)
            let number = first.drop { !($0.isASCII && $0.isNumber) }.prefix { $0.isASCII && $0.isNumber }
            if !number.isEmpty { sheet.ccli = String(number) }
            sheet.copyright = lines[at...].map { trimmed($0) }.first { $0.hasPrefix("©") }
            lines.removeSubrange(at...)
            // "A sheet that ends in that footer opens with the song's title alone on its first line, before a blank
            // line; that line isn't lyrics either, and is dropped too (G-47)."
            if let title = lines.firstIndex(where: { !isBlank($0) }), title + 1 < lines.count, isBlank(lines[title + 1]),
               Self.section(lines[title], words: words) == nil, repeats(lines[title], words: words) == nil {
                lines[title] = ""
            }
        }

        var paragraph: [String] = []
        var section: String?
        var run: Int?
        var sectionRepeats = 1
        var sectionStart = 0
        var repeatFrom = 0
        var sawText = false
        var blankSinceText = false
        var sawLine = false
        var lastText: String?

        func flush() {
            guard !paragraph.isEmpty else { return }
            switch breaking {
            case .paragraphs:
                sheet.chunks.append(Chunk(paragraph.joined(separator: "\n"), section: section, run: run))
            case .everyLine:
                sheet.chunks += paragraph.map { Chunk($0, section: section, run: run) }
            case .twoLines:
                sheet.chunks += stride(from: 0, to: paragraph.count, by: 2).map {
                    Chunk(paragraph[$0..<min($0 + 2, paragraph.count)].joined(separator: "\n"), section: section, run: run)
                }
            }
            paragraph = []
        }

        /// "A section line with no text before the next section line or the end ... makes one empty cue in that section".
        func bare() {
            if let section, sheet.chunks.count == sectionStart { sheet.chunks.append(Chunk("", section: section, run: run)) }
        }

        /// "repeats that section's cues so it runs that many times in a row", "each copy with new uuids and a section
        /// identity of its own" (as corrected 2026-12-07): each copy's sections are numbered anew. Area 25 reading: lines
        /// after a repeat mark inside a section go on in the last copy.
        func repeatSince(_ count: Int) {
            guard count > 1, repeatFrom < sheet.chunks.count else { return }
            let stretch = Array(sheet.chunks[repeatFrom...])
            for _ in 1..<count {
                var renumbered: [Int: Int] = [:]
                for chunk in stretch {
                    var copy = chunk
                    if let old = chunk.run {
                        if renumbered[old] == nil {
                            renumbered[old] = sheet.sections
                            sheet.sections += 1
                        }
                        copy.run = renumbered[old]
                    }
                    sheet.chunks.append(copy)
                }
                if let current = run, let last = renumbered[current] { run = last }
            }
            repeatFrom = sheet.chunks.count
        }

        func closeSection() {
            flush()
            bare()
            repeatSince(sectionRepeats)
            sectionRepeats = 1
        }

        for line in lines {
            if isBlank(line) {
                flush()
                if sawText { blankSinceText = true }
                // A blank line before anything else is a break at the caret, as typed (Area 10 reading).
                if !sawLine { sheet.leadingBreak = true }
                continue
            }
            if let named = Self.section(line, words: words) {
                if !sawLine { sheet.leadingBreak = true }
                sawLine = true
                closeSection()
                sheet.hasBreaks = true
                section = named.section
                run = sheet.sections
                sheet.sections += 1
                sectionRepeats = named.repeats
                sectionStart = sheet.chunks.count
                repeatFrom = sectionStart
                continue
            }
            if let count = repeats(line, words: words) {
                sawLine = true
                flush()
                bare()
                repeatSince(count)
                continue
            }
            if !sawLine, !sheet.leadingBreak { sheet.leadingSpace = String(line.prefix(while: isSpace)) }
            sawLine = true
            if blankSinceText { sheet.hasBreaks = true }
            blankSinceText = false
            sawText = true
            sheet.lines += 1
            paragraph.append(trimmed(line))
            lastText = line
        }
        closeSection()
        // The last line's spaces meet what followed the caret only when the text ends on that line.
        if let lastText, !sheet.endsWithLine, let last = lines.last(where: { !isBlank($0) }), last == lastText,
           Self.section(last, words: words) == nil, repeats(last, words: words) == nil {
            sheet.trailingSpace = String(String(last.reversed().prefix(while: isSpace)).reversed())
        }
        return sheet
    }

    private static func isSpace(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { spaces.contains($0) }
    }
}
