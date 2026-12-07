// OApp — Spec 7 §2 and Spec 10 §6 as corrected 2026-12-07 (Area 25): a list's
// sections as the show grid, the cue grid's band and the text editor draw them.

import Foundation
import OCore

/// Spec 7 §2 — "A section is a run of a list's cues seen and edited as one":
/// where it starts and how many cues it spans, its name as its first cue spells
/// it, its identity, and its color. Found by OCore's `Sections`, so the app and
/// the engine agree on every section.
public struct SectionSpan: Equatable, Sendable {
    public var name: String
    /// Its first cue's position, from 0, and how many cues it spans.
    public var first: Int
    public var count: Int
    public var identity: UUID?
    /// "the section's own hue, its first cue's `sectionHue`", when it is one of the eight.
    public var own: SectionHue?
    /// "its name's, from `library.json`'s `sectionHues` under the name's key".
    public var named: SectionHue?
    /// "the automatic hue Spec 10 §6 gives the name".
    public var automatic: SectionHue

    /// The color drawn: "A section takes its own hue, else its name's, else an automatic one" (Spec 10 §6).
    public var resolved: SectionHue { own ?? named ?? automatic }
    /// The color's place in the palette of eight.
    public var hue: Int { resolved.index }
    /// The section's last cue's position.
    public var last: Int { first + count - 1 }

    public func contains(_ index: Int) -> Bool { index >= first && index <= last }

    /// Spec 10 §6 — "NAME is the section's name without a number at its end, so Verse 1's says Color for Every "Verse"."
    public var menuName: String { Self.menuName(name) }

    public static func menuName(_ name: String) -> String {
        var trimmed = name.trimmingCharacters(in: .whitespaces)
        while let last = trimmed.last, last.isNumber { trimmed.removeLast() }
        trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? name : trimmed
    }

    /// Every section of `cues`, in order, colored with the library's `names` (`library.json`'s `sectionHues`).
    public static func of(_ cues: [Cue], names: [String: String]) -> [SectionSpan] {
        Sections.runs(of: cues).map { run in
            SectionSpan(name: run.name, first: run.range.lowerBound, count: run.range.count, identity: run.identity, own: run.ownHue,
                        named: SectionHue(name: names[SectionHue.key(run.name)]), automatic: SectionHue.automatic(for: run.name))
        }
    }

    /// The section the cue at `index` is in; nil for a cue in no section.
    public static func at(_ index: Int, in spans: [SectionSpan]) -> SectionSpan? {
        spans.first { $0.contains(index) }
    }

    /// Spec 11 §4 — "Join with Section Before (`… section join`), enabled when the section just before has the same
    /// name", as the engine checks it (Spec 5 §4).
    public static func canJoin(_ span: SectionSpan, in spans: [SectionSpan]) -> Bool {
        guard let before = spans.last(where: { $0.first < span.first }) else { return false }
        return before.last == span.first - 1 && before.name.lowercased() == span.name.lowercased()
    }
}
