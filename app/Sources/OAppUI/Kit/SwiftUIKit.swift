// OAppUI — Spec 10 §4 for the SwiftUI views (the Settings window, the first-run and lock sheets): the kit's colors and
// fonts, bridged, so those views make none of their own (Spec 10 §18, Area 22's rule test).

import AppKit
import SwiftUI

extension Palette {
    /// A token of the palette, as SwiftUI draws it.
    static func ui(_ color: NSColor) -> Color { Color(nsColor: color) }
    /// No color at all.
    static var uiNone: Color { Color.clear }
}

extension AppFonts {
    /// A font of the scale, as SwiftUI sets it (Spec 10 §4, "Type").
    static func ui(_ size: Size = .body, _ weight: Weight = .regular, digits: Digits = .proportional) -> Font {
        Font(font(size, weight, digits: digits) as CTFont)
    }
}

/// Spec 10 §4's buttons in SwiftUI: plain, strong and danger, at the regular height, in their states.
struct KitButtonStyle: ButtonStyle {
    var style: FlatButton.Style = .plain
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let state: FlatButton.State = !isEnabled ? .disabled : (configuration.isPressed ? .pressed : .rest)
        return KitButtonBody(label: configuration.label, style: style, state: state)
    }
}

@MainActor
private struct KitButtonBody<Label: View>: View {
    let label: Label
    let style: FlatButton.Style
    let state: FlatButton.State

    var body: some View {
        let drawn = FlatButton.drawn(style, state)
        return label
            .font(AppFonts.ui(.body, drawn.weight))
            .foregroundColor(Palette.ui(drawn.words))
            .padding(.horizontal, Kit.Space.regular)
            .frame(minHeight: Kit.Height.regular)
            .background(RoundedRectangle(cornerRadius: Kit.Corner.regular).fill(drawn.fill.map(Palette.ui) ?? Palette.uiNone))
            .overlay(RoundedRectangle(cornerRadius: Kit.Corner.regular).stroke(drawn.edge.map(Palette.ui) ?? Palette.uiNone, lineWidth: drawn.edgeWidth))
    }
}
