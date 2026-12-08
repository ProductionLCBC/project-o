// OCore — Spec 7 §2, sections: the one way every part of the system finds a
// section, and its color.

import Foundation

/// Spec 7 §2 — "Its color ... A hue is one of eight names: `teal`, `violet`,
/// `magenta`, `indigo`, `lime`, `sky`, `slate` and `lilac`." Spec 10 §6 —
/// "a fixed palette of eight hues that are neither the live red nor the
/// browse amber ... common section names (Verse, Chorus, Bridge, Pre-chorus,
/// Tag, Intro, Outro) always taking teal, violet, magenta, indigo, lime, sky
/// and slate, and other names a hue by a hash of the name's key". The cases
/// are in the palette's order, so `index` is a hue's place in it.
public enum SectionHue: String, CaseIterable, Equatable, Sendable {
    case teal, violet, magenta, indigo, lime, sky, slate, lilac

    /// "a fixed palette of eight hues".
    public static let count = 8

    /// The hue's place in the palette, from 0.
    public var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// The hue at a place in the palette; nil outside it.
    public init?(index: Int) {
        guard Self.allCases.indices.contains(index) else { return nil }
        self = Self.allCases[index]
    }

    /// A name as a file holds it: one of the eight, or nil for an unknown
    /// one, which "counts as none and is kept as written" (Spec 7 §2).
    public init?(name: String?) {
        guard let name, let hue = SectionHue(rawValue: name) else { return nil }
        self = hue
    }

    private static let common: [String: SectionHue] = ["verse": .teal, "chorus": .violet, "bridge": .magenta, "prechorus": .indigo,
                                                         "tag": .lime, "intro": .sky, "outro": .slate]

    /// Spec 7 §2 — "A name's key is the name without its case, its spaces,
    /// hyphens and underscores, or a number at its end, so "Verse 1", "VERSE
    /// 2" and "verse" share one key and one color."
    public static func key(_ name: String) -> String {
        var letters = name.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
        while let last = letters.last, last.isNumber { letters.removeLast() }
        return letters
    }

    /// Spec 10 §6 — the automatic hue: a common name's own, any other name's
    /// from a hash that is the same on every Mac and at every launch (FNV-1a
    /// over the key's UTF-8), which Swift's own hash is not.
    public static func automatic(for name: String) -> SectionHue {
        let key = key(name)
        if let fixed = common[key] { return fixed }
        var hash: UInt32 = 2_166_136_261
        for byte in key.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return allCases[Int(hash % UInt32(count))]
    }

    /// The automatic hue's place in the palette.
    public static func index(for name: String) -> Int { automatic(for: name).index }
}

/// Spec 7 §2 — "A section is a run of a list's cues seen and edited as one":
/// its cues' positions (from 0), its name as its first cue spells it, and
/// what its first cue holds of its identity and its own hue.
public struct SectionRun: Equatable, Sendable {
    public var range: Range<Int>
    public var name: String
    /// The first cue's `sectionUuid`; nil for a section from before identities.
    public var identity: UUID?
    /// "the section's own hue, its first cue's `sectionHue`", as written.
    public var ownHueName: String?

    public init(range: Range<Int>, name: String, identity: UUID?, ownHueName: String?) {
        self.range = range
        self.name = name
        self.identity = identity
        self.ownHueName = ownHueName
    }

    /// The section's first cue's position.
    public var start: Int { range.lowerBound }

    /// The section's own hue, when it has one this app knows.
    public var ownHue: SectionHue? { SectionHue(name: ownHueName) }

    /// Spec 7 §2 — "Its color: the section's own hue ...; else its name's,
    /// from `library.json`'s `sectionHues` under the name's key ...; else the
    /// automatic hue Spec 10 §6 gives the name."
    public func hue(names: [String: String]) -> SectionHue {
        ownHue ?? SectionHue(name: names[SectionHue.key(name)]) ?? SectionHue.automatic(for: name)
    }
}

/// Spec 7 §2 — finding sections in a list's cues. The engine's section verbs,
/// its jumps, the app's grid, band, margin and carry-forward all ask here.
public enum Sections {
    /// Spec 7 §2 — "A cue whose name is empty or only spaces is in no
    /// section." The cue's section name, or nil.
    public static func name(of cue: Cue) -> String? {
        guard let name = cue.section, !name.allSatisfy(\.isWhitespace) else { return nil }
        return name
    }

    /// Spec 7 §2 — "Cues in a row are one section when their names match,
    /// ignoring case, and so do their identities. A cue with no identity
    /// belongs with the cues of its name just before it ... Two sections of
    /// one name side by side stay two." Every section, in order; a cue in no
    /// section is in none of them.
    public static func runs(of cues: [Cue]) -> [SectionRun] {
        var runs: [SectionRun] = []
        for (index, cue) in cues.enumerated() {
            guard let name = name(of: cue) else { continue }
            if var last = runs.last, last.range.upperBound == index, last.name.lowercased() == name.lowercased(),
               cue.sectionUuid == nil || cue.sectionUuid == last.identity {
                last.range = last.range.lowerBound..<(index + 1)
                runs[runs.count - 1] = last
            } else {
                runs.append(SectionRun(range: index..<(index + 1), name: name, identity: cue.sectionUuid, ownHueName: cue.sectionHue))
            }
        }
        return runs
    }

    /// The section the cue at `index` is in; nil for a cue in no section or
    /// an index outside the list.
    public static func run(around index: Int, in cues: [Cue]) -> SectionRun? {
        runs(of: cues).first { $0.range.contains(index) }
    }

    /// Whether the cue at `index` is its section's first cue: where a start
    /// is drawn (Spec 10 §6, Spec 11 §4–§5).
    public static func startsSection(at index: Int, in cues: [Cue]) -> Bool {
        runs(of: cues).contains { $0.start == index }
    }

    /// Spec 3 §5 — "the nearest section of that name ...: the section the
    /// pointer's place is in, else the first after its place, else the last
    /// before it"; with no place, the first. `place` is the live cue's
    /// position, or, for a live cue that is gone, `after` the position its
    /// place follows (-1 at the top, Spec 7 §4). Nil when no section has the
    /// name, ignoring case.
    public static func nearest(named wanted: String, in cues: [Cue], at place: Int? = nil, after: Int? = nil) -> SectionRun? {
        let named = runs(of: cues).filter { $0.name.lowercased() == wanted.lowercased() }
        guard let first = named.first else { return nil }
        if let place {
            if let inside = named.first(where: { $0.range.contains(place) }) { return inside }
            return named.first { $0.start > place } ?? named.last { $0.start < place }
        }
        if let after {
            // A place between two cues is in a section when the cues either side of it are.
            if let inside = named.first(where: { $0.range.contains(after) && $0.range.contains(after + 1) }) { return inside }
            return named.first { $0.start > after } ?? named.last { $0.start <= after }
        }
        return first
    }
}
