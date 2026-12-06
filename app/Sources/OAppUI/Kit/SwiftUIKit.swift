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

/// Spec 10 §4 — "Segmented control | A well with 2 points inside; each segment 4-point corners; the chosen one the strong
/// fill with text words, the rest dim words", in SwiftUI: the Settings window's pairs and choices (Area 22; they were
/// the system's segmented picker). Each segment is drawn as the AppKit segmented control's (`FlatButton.drawn(.segment)`).
struct KitSegments<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    init(selection: Binding<Value>, options: [(value: Value, title: String)]) {
        _selection = selection
        self.options = options
    }

    /// A segment's look, chosen or not: the AppKit control's.
    @MainActor
    static func look(chosen: Bool) -> FlatButton.Drawn { FlatButton.drawn(.segment, .rest, isOn: chosen) }

    var body: some View {
        HStack(spacing: Kit.Space.well) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let chosen = option.value == selection
                let look = Self.look(chosen: chosen)
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(AppFonts.ui(.body, look.weight))
                        .foregroundColor(Palette.ui(look.words))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: Kit.Corner.small).fill(look.fill.map(Palette.ui) ?? Palette.uiNone))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(Kit.Space.well)
        .frame(height: Kit.Height.regular)
        .background(RoundedRectangle(cornerRadius: Kit.Corner.regular).fill(Palette.ui(Palette.well)))
    }
}

/// Spec 10 §4 — "Field | Text, search and number fields: the well, a strong hairline edge, 6-point corners, body size;
/// ... placeholders faint", for a SwiftUI text field.
@MainActor
enum KitField {
    static let height = Kit.Height.regular
    static let fill = Palette.well
    static var edge: NSColor { Palette.hairlineStrong }
}

extension View {
    /// A SwiftUI text field drawn as §4's field.
    @MainActor
    func kitField() -> some View {
        textFieldStyle(.plain)
            .font(AppFonts.ui(.body))
            .foregroundColor(Palette.ui(Palette.text))
            .padding(.horizontal, Kit.Space.small)
            .frame(height: KitField.height)
            .background(RoundedRectangle(cornerRadius: Kit.Corner.regular).fill(Palette.ui(KitField.fill)))
            .overlay(RoundedRectangle(cornerRadius: Kit.Corner.regular).stroke(Palette.ui(KitField.edge), lineWidth: 1))
    }

    /// Spec 10 §4 — "List row | 26 points high, body size; ... selected, the blue tint with a 2-point blue edge at its
    /// left and text words", for a SwiftUI row (the Settings window's sidebar).
    @MainActor
    func kitListRow(selected: Bool) -> some View {
        frame(height: 26)
            .background(selected ? Palette.ui(Palette.selectionTint) : Palette.uiNone)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Palette.ui(Palette.selection)).frame(width: 2) }
            }
    }

    /// Spec 10 §4's look for a SwiftUI window or sheet: body size in the text color, the kit's buttons, the selection's
    /// blue as the tint (Area 22).
    @MainActor
    func kitLook() -> some View {
        font(AppFonts.ui(.body))
            .foregroundColor(Palette.ui(Palette.text))
            .tint(Palette.ui(Palette.selection))
            .buttonStyle(KitButtonStyle())
    }
}

/// Spec 10 §4 — "Section heading | Small, semibold, small capitals tracked 6%, dim", as `Kit.heading` draws it.
struct KitHeading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(AppFonts.ui(.small, .semibold))
            .kerning(Kit.headingTracking)
            .foregroundColor(Palette.ui(Palette.dimText))
    }
}
