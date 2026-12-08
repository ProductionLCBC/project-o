// OAppUI — Spec 10 §4, the design reference's colors as named tokens, and the screens by the engine's names.

import AppKit
import OCore

/// Spec 10 §4, "Appearance: the design reference" — "The palette Adam approved
/// from the drawn window on 2026-11-17 ..., with each of its variants named";
/// "four colors carry meaning, and only that meaning".
///
/// The kit's colors: no view makes a color of its own (Spec 10 §18, Area 22's
/// rule test), and a color a document gives goes through `content(red:green:blue:alpha:)`.
@MainActor
enum Palette {
    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    // MARK: - The four colors, each for its meaning only

    /// Spec 10 §4 — "Red #F2453D | Live, and errors | red at 14% | red at 50% | #FF8D87".
    static let live = rgb(0xF2453D)
    static let liveTint = rgb(0xF2453D, 0.14)
    /// The tint one step and two steps lighter: a danger button hovered and pressed.
    static let liveTintHover = rgb(0xF2453D, 0.22)
    static let liveTintPressed = rgb(0xF2453D, 0.30)
    static let liveEdge = rgb(0xF2453D, 0.5)
    static let liveText = rgb(0xFF8D87)
    /// Spec 10 §4 — "Green #30C36B | Outputting, and the selected preview | green at 14% | green at 50% | #5BD88E".
    static let outputting = rgb(0x30C36B)
    static let outputtingTint = rgb(0x30C36B, 0.14)
    static let outputtingEdge = rgb(0x30C36B, 0.5)
    static let outputtingText = rgb(0x5BD88E)
    /// Spec 10 §4 — "Amber #F5A623 | Browsing away from live (§6), and warnings | amber at 18% | amber at 50% | #F3C06B".
    static let browsing = rgb(0xF5A623)
    static let browsingTint = rgb(0xF5A623, 0.18)
    static let browsingTintHover = rgb(0xF5A623, 0.26)
    static let browsingTintPressed = rgb(0xF5A623, 0.34)
    static let browsingEdge = rgb(0xF5A623, 0.5)
    static let browsingText = rgb(0xF3C06B)
    /// Spec 10 §4 — "Blue #4C8DFF | Selection, and focus | blue at 16% (a selected row), 6% (a selected column) | blue, 2 points | #8DB6FF".
    static let selection = rgb(0x4C8DFF)
    static let selectionTint = rgb(0x4C8DFF, 0.16)
    static let selectionWash = rgb(0x4C8DFF, 0.06)
    static let selectionText = rgb(0x8DB6FF)
    /// Spec 10 §4, "Readable" — "a word on a solid fill of one of them is in the gut color".
    static let onSolid = rgb(0x060708)

    // MARK: - Surfaces

    /// Spec 10 §4 — "Gut | #060708 | The ground between panels, 4 points wide, in both modes".
    static let gut = rgb(0x060708)
    /// The window color of 2026-11-17, which Spec 10 §4 retires: views still on it move to the gut or the panel in stage 3.
    static let window = rgb(0x0E0F12)
    /// Spec 10 §4 — "Panel | #15171B | A region's panel, the top bar, a sheet, a popover, the Settings window".
    static let panel = rgb(0x15171B)
    /// Spec 10 §4 — "Raised | #1E2127 | What stands on a panel: a cell, a tile, a button, a list row under the pointer".
    static let raised = rgb(0x1E2127)
    /// Spec 10 §4 — "Raised, hover | #252830 | Raised, one step lighter".
    static let raisedHover = rgb(0x252830)
    /// Spec 10 §4 — "Strong | #282C34 | The chosen segment, a strong button, a quiet tag, raised pressed".
    static let strong = rgb(0x282C34)
    /// The name `strong` had before Spec 10 §4 named it; views move onto `strong` in stage 3.
    static var raisedHigh: NSColor { strong }
    /// Spec 10 §4 — "Strong, hover | #2E323B" and "Strong, pressed | #343944 | ... the scrubber's track".
    static let strongHover = rgb(0x2E323B)
    static let strongPressed = rgb(0x343944)
    /// Spec 10 §4 — "Well | #08090B | The inside of a field and of a segmented control".
    static let well = rgb(0x08090B)
    /// Spec 10 §4 — "Picture | #000000 | Under and around a picture: a thumbnail, a preview, a monitor".
    static let picture = rgb(0x000000)
    /// Spec 10 §4 — "Hairline | white at 7%"; "Increase Contrast ... strengthens the hairlines, to white at 20%".
    static var hairline: NSColor { Look.increasesContrast ? hairlineContrast : hairlineRest }
    /// Spec 10 §4 — "Strong hairline | white at 13% | A field's edge, a fixed column's edge, a dashed + row"; 28% under Increase Contrast.
    static var hairlineStrong: NSColor { Look.increasesContrast ? hairlineStrongContrast : hairlineStrongRest }
    private static let hairlineRest = NSColor(white: 1, alpha: 0.07)
    private static let hairlineContrast = NSColor(white: 1, alpha: 0.20)
    private static let hairlineStrongRest = NSColor(white: 1, alpha: 0.13)
    private static let hairlineStrongContrast = NSColor(white: 1, alpha: 0.28)
    /// No fill at all: what a bare control has at rest.
    static let none = NSColor.clear
    /// A panel laid over a cell to say something on it (a drop's note), the cell faintly under it.
    static let overlay = rgb(0x15171B, 0.94)
    /// The ground over the window while the keys overlay shows (Spec 10 §9).
    static let scrim = rgb(0x08090B, 0.78)
    /// Spec 10 §4 — "Hold bar | white at 17% | A held channel's bar through its cells in the cue grid, and a write's tail
    /// (Spec 11 §4), as Adam's drawing of the cue grid has it".
    static let holdBar = NSColor(white: 1, alpha: 0.17)
    /// Spec 10 §4 — "Mark line | white at 30% | A text tile's edge on its black, and a tracked value's line carried
    /// through the cues after it".
    static let markLine = NSColor(white: 1, alpha: 0.30)
    /// Spec 10 §4 — "Dimmed | the panel at 60% | Laid over a hidden row's cells (Spec 11 §4)".
    static let dimmed = rgb(0x15171B, 0.6)
    /// Spec 10 §4 — "Selected words | blue at 45% | Under the selected words of a text editor (Spec 11's Text page)".
    static let selectedText = rgb(0x4C8DFF, 0.45)
    /// A cue whose label or text matches the grid's search (Spec 10 §6): the selection's blue at 10% over a cell.
    static let searchMatch = rgb(0x232C3D)
    /// The top bar while the grid browses away from live (Spec 10 §6: "the top bar ... turn[s] amber"): the panel
    /// warmed by the amber, with Back to Live and the grid's edge in the amber itself.
    static let browsingWash = rgb(0x2B2419)

    // MARK: - Words

    /// Spec 10 §4 — "Text | #ECEEF2 | Every word that must be read".
    static let text = rgb(0xECEEF2)
    /// Spec 10 §4 — "Dim | #9AA0AB | Quieter words that must still be read".
    static let dimText = rgb(0x9AA0AB)
    /// Spec 10 §4 — "Faint | #626975 | Disabled words and placeholders, nothing else".
    static let faintText = rgb(0x626975)
    /// Spec 10 §4, "Transition bar" — "in the text color at 60%".
    static let transitionBar = rgb(0xECEEF2, 0.6)
    /// Spec 10 §4, "Trim scrubber" as corrected 2026-12-08 (Area 27) — the clear's ramp, "a wedge in the dim color at
    /// 35%", on both scrubbers.
    static let ramp = rgb(0x9AA0AB, 0.35)
    /// A picture's own words, drawn over the picture (a text thumbnail's lines on black).
    static let onPicture = rgb(0xFFFFFF)
    /// Spec 10 §4, "Checkbox" — "checked, blue with a white check": the check, a chosen radio button's dot and an on
    /// switch's knob, on the blue.
    static let onSelection = rgb(0xFFFFFF)
    /// The shadow under words drawn over a picture, so they read on a bright one.
    static let pictureShadow = rgb(0x000000, 0.7)

    // MARK: - What a document gives

    /// A color a document gives (a macro's tile color, a text style's color, a grade's tint), in sRGB components from
    /// 0 to 1, as the documents store them (Spec 1 §3). Spec 10 §4: "the colors ... a document gives ... go through the kit too".
    static func content(red: Double, green: Double, blue: Double, alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    /// The components of a color, in sRGB from 0 to 1, for a document (a color well's value, Spec 11 §8).
    static func components(of color: NSColor) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        return (Double(srgb.redComponent), Double(srgb.greenComponent), Double(srgb.blueComponent), Double(srgb.alphaComponent))
    }

    /// Spec 10 §6 — "a fixed palette of eight hues that are neither the live
    /// red nor the browse amber", in `SectionHue`'s order: verse, chorus,
    /// bridge, pre-chorus, tag, intro, outro, and one more for other names.
    static let sections: [NSColor] = [rgb(0x2CB5A9), rgb(0x8B6CF6), rgb(0xD45DB5), rgb(0x5B74E8), rgb(0x9BC53D), rgb(0x3BB6DE), rgb(0x7A8BA8), rgb(0xB07CC6)]

    static func section(_ hue: Int?) -> NSColor? {
        hue.flatMap { sections.indices.contains($0) ? sections[$0] : nil }
    }
}

extension NSScreen {
    /// Spec 10 §2 — the screen as the engine names it, `display:<uuid>`,
    /// with the uuid "as macOS prints it, in capitals".
    var deviceName: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value)) else { return nil }
        return DetectedScreen.devicePrefix + (CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String).uppercased()
    }

    /// The screen with this name, among those the Mac has now.
    static func named(_ device: String) -> NSScreen? {
        screens.first { $0.deviceName == device }
    }
}

/// Spec 10 §2 — the window levels around the engine's outputs, which "sit at
/// the screen-saver window level": a curtain "one level below the outputs",
/// and the main window, raised, "one level above the outputs" (§9).
@MainActor
enum OutputLevels {
    static let output = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
    static let curtain = NSWindow.Level(rawValue: output.rawValue - 1)
    static let aboveOutputs = NSWindow.Level(rawValue: output.rawValue + 1)
}
