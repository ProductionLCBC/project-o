// OApp — Spec 10 §6, §15 and Spec 11 §4, §10 as corrected 2026-12-07 (Area
// 25): a section's words, in the menus and for VoiceOver.

import Foundation
import OCore

/// The words for a section's colors and its start.
@MainActor
public enum SectionWording {
    /// Spec 10 §6 — "Color ▸ offers Automatic, then the eight hues", by their names (Spec 7 §2: teal, violet, magenta,
    /// indigo, lime, sky, slate and lilac).
    public static func hue(_ hue: SectionHue?) -> String {
        guard let hue else { return Strings.text(.sectionHueAutomatic) }
        switch hue {
        case .teal: return Strings.text(.sectionHueTeal)
        case .violet: return Strings.text(.sectionHueViolet)
        case .magenta: return Strings.text(.sectionHueMagenta)
        case .indigo: return Strings.text(.sectionHueIndigo)
        case .lime: return Strings.text(.sectionHueLime)
        case .sky: return Strings.text(.sectionHueSky)
        case .slate: return Strings.text(.sectionHueSlate)
        case .lilac: return Strings.text(.sectionHueLilac)
        }
    }

    /// Spec 10 §15 — cells say ""starts a section" at a section's first cue"; Spec 11 §10, the cue headers too.
    public static var startsSection: String { Strings.text(.gridCueStartsSection) }

    /// Spec 11 §10 — "the band is a row of buttons, one a section, each saying its name and its cues ("Chorus,
    /// section, cues 9 to 10")".
    public static func band(_ span: SectionSpan) -> String {
        Strings.text(.editBandSection, span.name, span.first + 1, span.last + 1)
    }

    /// Spec 11 §10 — "the color button says "Section color" and the color".
    public static var colorButton: String { Strings.text(.editSectionColor) }
}
