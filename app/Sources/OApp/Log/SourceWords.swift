// OApp — Spec 10 §15 as corrected 2026-12-08 (Area 28), "Source words": one table every view reads.

import Foundation
import OCore

/// Spec 10 §15 as corrected 2026-12-08 (Area 28) — "Each source (Spec 2 §5)
/// has its words in one table, which the command log, the strip and the
/// announcements all read". `ui` is "App", "from the app" and the cue
/// alone; `scheduler` is "Auto", "automatically" and "Auto: Verse 2"; and so
/// on. MIDI and Stream Deck (v1.5) and the timeline (v2) "get their words
/// with them": until then they keep what they said before.
@MainActor
public enum SourceWords {
    /// "In the command log and Sources": the line's source column.
    public static func log(_ source: String) -> String {
        switch source {
        case "ui": return Strings.text(.logSourceApp)
        case "key": return Strings.text(.logSourceKey)
        case "commandbar": return Strings.text(.logSourceCommandBar)
        case "osc": return Strings.text(.logSourceOsc)
        case "api": return Strings.text(.logSourceApi)
        case "macro": return Strings.text(.logSourceMacro)
        case "startup": return Strings.text(.logSourceStartup)
        case "shutdown": return Strings.text(.logSourceShutdown)
        case "cue": return Strings.text(.logSourceCue)
        case "scheduler": return Strings.text(.logSourceAuto)
        case "restore": return Strings.text(.logSourceRestore)
        case "engine": return Strings.text(.logSourceEngine)
        default: return source
        }
    }

    /// Sources' item for a source: "one item in Sources, Startup and Shutdown".
    public static func item(_ item: String) -> String {
        item == "startup" ? Strings.text(.logSourceStartupShutdown) : log(item)
    }

    /// "On a strip cell (§7)": "from the app", "from OSC", "automatically" (a
    /// cue's own words are the strip's, §7).
    public static func strip(_ source: String) -> String {
        switch source {
        case "ui": return Strings.text(.stripFromUi)
        case "key": return Strings.text(.stripFromKey)
        case "commandbar": return Strings.text(.stripFromCommandBar)
        case "osc": return Strings.text(.stripFromOsc)
        case "api": return Strings.text(.stripFromApi)
        case "macro": return Strings.text(.stripFromMacro)
        case "startup": return Strings.text(.stripFromStartup)
        case "shutdown": return Strings.text(.stripFromShutdown)
        case "cue": return Strings.text(.stripFromACue)
        case "scheduler": return Strings.text(.stripFromAuto)
        case "restore": return Strings.text(.stripFromRestored)
        case "engine": return Strings.text(.stripFromEngine)
        default: return Strings.text(.stripFromOther, source)
        }
    }

    /// "Announced (above)": the live cue with its source, "the cue alone" for the app's own.
    public static func announced(_ source: String?, cue: String) -> String {
        switch source {
        case nil, "ui"?, "key"?, "commandbar"?: return cue
        case "osc"?: return Strings.text(.announceOsc, cue)
        case "api"?: return Strings.text(.announceApi, cue)
        case "macro"?, "startup"?, "shutdown"?: return Strings.text(.announceMacro, cue)
        // An armed trigger fires as the engine's own `next` (Spec 7 §6); a cue or the timeline holding one is automatic too.
        case "cue"?, "scheduler"?, "engine"?, "timeline"?: return Strings.text(.announceAuto, cue)
        case "restore"?: return Strings.text(.announceRestore, cue)
        case "midi"?: return Strings.text(.announceMidi, cue)
        case "streamdeck"?: return Strings.text(.announceStreamDeck, cue)
        default: return Strings.text(.announceElsewhere, cue)
        }
    }
}
