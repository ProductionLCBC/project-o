import AppKit
import SwiftUI
import XCTest
@testable import OApp
@testable import OAppUI

/// WCAG 2's contrast between two colors, over what they sit on: Spec 10 §4, "Readable" — "5.3:1 or better on every
/// surface", "4.5:1 or better" for a word in one of the four colors.
enum Contrast {
    /// A color as the screen shows it over `ground` (a tint is a color with alpha).
    @MainActor
    static func flatten(_ color: NSColor, over ground: NSColor) -> (Double, Double, Double) {
        let top = Palette.components(of: color)
        let under = Palette.components(of: ground)
        let a = top.alpha
        return (top.red * a + under.red * (1 - a), top.green * a + under.green * (1 - a), top.blue * a + under.blue * (1 - a))
    }

    static func luminance(_ rgb: (Double, Double, Double)) -> Double {
        func channel(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(rgb.0) + 0.7152 * channel(rgb.1) + 0.0722 * channel(rgb.2)
    }

    /// The ratio of `words` over `fill` over `ground` (the panel unless said).
    @MainActor
    static func ratio(_ words: NSColor, on fill: NSColor, over ground: NSColor? = nil) -> Double {
        let base = flatten(fill, over: ground ?? Palette.panel)
        let baseColor = Palette.content(red: base.0, green: base.1, blue: base.2)
        let a = luminance(flatten(words, over: baseColor))
        let b = luminance(base)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// Spec 10 §4 as rewritten 2026-12-05 (Area 22) — the design reference's tokens, scale, sizes and pieces, each in each of
/// its states, read from the same functions the views draw with (Spec 10 §18, Area 22: "each of §4's pieces in each of
/// its states draws as §4's tables say").
@MainActor
final class KitLookTests: XCTestCase {
    private func hex(_ color: NSColor) -> String {
        let c = Palette.components(of: color)
        return String(format: "#%02X%02X%02X", Int((c.red * 255).rounded()), Int((c.green * 255).rounded()), Int((c.blue * 255).rounded()))
    }

    private func alpha(_ color: NSColor) -> Double { (Palette.components(of: color).alpha * 100).rounded() / 100 }

    // MARK: - Colors

    func test_theSurfacesAndWordsAreTheTablesValues() {
        let table: [(NSColor, String)] = [(Palette.gut, "#060708"), (Palette.panel, "#15171B"), (Palette.raised, "#1E2127"), (Palette.raisedHover, "#252830"),
                                          (Palette.strong, "#282C34"), (Palette.strongHover, "#2E323B"), (Palette.strongPressed, "#343944"),
                                          (Palette.well, "#08090B"), (Palette.picture, "#000000"), (Palette.text, "#ECEEF2"), (Palette.dimText, "#9AA0AB"),
                                          (Palette.faintText, "#626975")]
        for (color, value) in table { XCTAssertEqual(hex(color), value) }
        Look.increasesContrast = false
        XCTAssertEqual(alpha(Palette.hairline), 0.07)
        XCTAssertEqual(alpha(Palette.hairlineStrong), 0.13)
        Look.increasesContrast = true
        XCTAssertEqual(alpha(Palette.hairline), 0.20, "Increase Contrast strengthens the hairlines")
        XCTAssertEqual(alpha(Palette.hairlineStrong), 0.28)
        Look.increasesContrast = false
    }

    func test_theFourColorsTheirTintsEdgesAndWords() {
        XCTAssertEqual([hex(Palette.live), hex(Palette.liveText)], ["#F2453D", "#FF8D87"])
        XCTAssertEqual([alpha(Palette.liveTint), alpha(Palette.liveEdge)], [0.14, 0.5])
        XCTAssertEqual([hex(Palette.outputting), hex(Palette.outputtingText)], ["#30C36B", "#5BD88E"])
        XCTAssertEqual([alpha(Palette.outputtingTint), alpha(Palette.outputtingEdge)], [0.14, 0.5])
        XCTAssertEqual([hex(Palette.browsing), hex(Palette.browsingText)], ["#F5A623", "#F3C06B"])
        XCTAssertEqual([alpha(Palette.browsingTint), alpha(Palette.browsingEdge)], [0.18, 0.5])
        XCTAssertEqual([hex(Palette.selection), hex(Palette.selectionText)], ["#4C8DFF", "#8DB6FF"])
        XCTAssertEqual([alpha(Palette.selectionTint), alpha(Palette.selectionWash)], [0.16, 0.06])
        XCTAssertEqual(hex(Palette.onSolid), "#060708")
    }

    /// Spec 10 §4, "Readable" — "Every word that must be read is in the text or the dim color, which read 5.3:1 or better on
    /// every surface ...; a word in one of the four colors sits on its tint or on a panel, where it reads 4.5:1 or better;
    /// a word on a solid fill of one of them is in the gut color".
    func test_everyPairOfWordsAndGroundReads() {
        for surface in [Palette.gut, Palette.panel, Palette.raised, Palette.raisedHover, Palette.strong, Palette.well] {
            for words in [Palette.text, Palette.dimText] {
                XCTAssertGreaterThanOrEqual(Contrast.ratio(words, on: surface), 5.3, "\(hex(words)) on \(hex(surface))")
            }
        }
        let tinted: [(NSColor, NSColor)] = [(Palette.liveText, Palette.liveTint), (Palette.outputtingText, Palette.outputtingTint),
                                            (Palette.browsingText, Palette.browsingTint), (Palette.text, Palette.selectionTint)]
        for (words, tint) in tinted {
            XCTAssertGreaterThanOrEqual(Contrast.ratio(words, on: tint), 4.5, "\(hex(words)) on its tint over a panel")
            XCTAssertGreaterThanOrEqual(Contrast.ratio(words, on: tint, over: Palette.raised), 4.5, "\(hex(words)) on its tint over a cell")
        }
        for colored in [Palette.live, Palette.browsing, Palette.outputting, Palette.selectionText] {
            XCTAssertGreaterThanOrEqual(Contrast.ratio(colored, on: Palette.panel), 4.5, "\(hex(colored)) on a panel")
        }
        XCTAssertGreaterThanOrEqual(Contrast.ratio(Palette.onSolid, on: Palette.live), 4.5, "a lit Clears tile")
        XCTAssertGreaterThanOrEqual(Contrast.ratio(Palette.onSolid, on: Palette.selection), 4.5, "a new value's chip")
    }

    // MARK: - Type, sizes, corners

    func test_theTypeScaleAndTheHeading() {
        XCTAssertEqual(AppFonts.Size.allCases.map(\.points), [11, 12, 13, 16], "Spec 10 §4: body 13, Adam's choice of 2026-12-05")
        XCTAssertEqual(AppFonts.font(.body).pointSize, 13)
        XCTAssertEqual(AppFonts.font(.title, .semibold).pointSize, 16)
        let digits = AppFonts.font(.secondary, digits: .tabular)
        XCTAssertEqual(digits.pointSize, 12)
        XCTAssertEqual((("0:11" as NSString).size(withAttributes: [.font: digits]).width), (("0:88" as NSString).size(withAttributes: [.font: digits]).width),
                       accuracy: 0.01, "tabular digits are one width")
        let heading = Kit.heading("Playlists")
        XCTAssertEqual(heading.stringValue, "PLAYLISTS", "small capitals")
        let attributes = heading.attributedStringValue.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual((attributes[.font] as? NSFont)?.pointSize, 11)
        XCTAssertEqual(hex(attributes[.foregroundColor] as? NSColor ?? .clear), "#9AA0AB", "Section headings are dim")
        XCTAssertEqual(attributes[.kern] as? CGFloat ?? 0, 0.66, accuracy: 0.001, "tracked 6%")
    }

    func test_theSizesTheCornersAndTheSpacing() {
        XCTAssertEqual(Kit.Height.all, [40, 28, 24, 20, 16])
        XCTAssertEqual([Kit.Corner.small, Kit.Corner.regular], [4, 6])
        XCTAssertEqual([Kit.Space.well, Kit.Space.tight, Kit.Space.small, Kit.Space.regular, Kit.Space.large, Kit.Space.section], [2, 4, 8, 12, 16, 24])
        XCTAssertEqual([Kit.panelHeader, Kit.hitArea], [36, 20])
        XCTAssertEqual([Kit.inset, Kit.rowGap, Kit.controlGap], [12, 12, 8], "Spec 10 §4 as corrected 2026-12-06: 12 from every edge, rows 12 apart, controls 8")
    }

    // MARK: - Buttons in their states

    /// Spec 10 §4, "Button" and "States".
    func test_eachButtonStyleInEachState() {
        typealias B = FlatButton
        let plain = B.State.allCases.map { B.drawn(.plain, $0) }
        XCTAssertEqual(plain.map { $0.fill.map(hex) }, ["#1E2127", "#252830", "#282C34", "#1E2127"], "raised, one step lighter, two steps; disabled raised")
        XCTAssertEqual(plain.map { hex($0.words) }, ["#ECEEF2", "#ECEEF2", "#ECEEF2", "#626975"], "disabled: faint words")
        XCTAssertNotNil(plain[0].edge, "a hairline edge")
        XCTAssertNil(plain[3].edge, "disabled: no outline")
        XCTAssertEqual(plain[0].weight, .medium)

        let strong = B.State.allCases.map { B.drawn(.strong, $0) }
        XCTAssertEqual(strong.map { $0.fill.map(hex) }, ["#282C34", "#2E323B", "#343944", "#1E2127"])
        XCTAssertEqual(strong[0].weight, .semibold)
        XCTAssertEqual(B.drawn(.primary, .rest), strong[0], "Next's old name draws as strong: blue keeps its meaning")

        let danger = B.drawn(.danger, .rest)
        XCTAssertEqual([danger.fill.map(alpha), danger.edge.map(alpha)], [0.14, 0.5])
        XCTAssertEqual(hex(danger.words), "#FF8D87")
        XCTAssertEqual(danger.weight, .semibold)
        XCTAssertEqual(B.drawn(.dangerTint, .rest), danger, "one danger style in both modes")
        XCTAssertEqual([B.drawn(.danger, .hover).fill.map(alpha), B.drawn(.danger, .pressed).fill.map(alpha)], [0.22, 0.30])

        let amber = B.drawn(.amber, .rest)
        XCTAssertEqual(amber.fill.map(alpha), 0.18)
        XCTAssertEqual(amber.fill.map(hex), "#F5A623")
        XCTAssertEqual(hex(amber.words), "#F3C06B")

        XCTAssertNil(B.drawn(.bare, .rest).fill, "bare: no fill until hovered")
        XCTAssertEqual(B.drawn(.bare, .hover).fill.map(hex), "#1E2127")
        XCTAssertNil(B.drawn(.bare, .disabled).fill, "none for a bare button")
    }

    func test_selectedLitAndSegments() {
        typealias B = FlatButton
        let chosen = B.drawn(.segment, .rest, isOn: true)
        XCTAssertEqual(chosen.fill.map(hex), "#282C34", "the chosen segment: the strong fill")
        XCTAssertEqual(hex(chosen.words), "#ECEEF2")
        XCTAssertEqual(chosen.weight, .semibold)
        XCTAssertEqual(hex(B.drawn(.segment, .rest).words), "#9AA0AB", "the rest: dim words")
        XCTAssertNil(B.drawn(.segment, .rest).fill)
        let onCell = B.drawn(.plain, .rest, isOn: true, onRaised: true)
        XCTAssertEqual(onCell.fill.map(alpha), 0.16, "selected on a cell: the blue tint")
        XCTAssertEqual(onCell.edge.map(hex), "#4C8DFF")
        XCTAssertEqual(onCell.edgeWidth, 2)
        let lit = B.drawn(.plain, .rest, lit: .all)
        XCTAssertEqual(lit.fill.map(hex), "#F2453D")
        XCTAssertEqual(hex(lit.words), "#060708", "gut words on the red fill")
        let some = B.drawn(.plain, .rest, lit: .some)
        XCTAssertEqual(some.edge.map(hex), "#F2453D")
        XCTAssertEqual(some.edgeWidth, 1.5)
    }

    /// Spec 10 §4 — "Focus | A 2-point blue ring 2 points outside the shape".
    func test_theFocusRingIsTwoPointsOfBlueTwoPointsOutside() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        let button = FlatButton("Next", style: .strong)
        button.frame = NSRect(x: 20, y: 20, width: 80, height: 28)
        window.contentView?.addSubview(button)
        XCTAssertFalse(button.showsFocusRing)
        XCTAssertTrue(window.makeFirstResponder(button))
        XCTAssertTrue(button.showsFocusRing)
        let ring = try XCTUnwrap(button.layer?.sublayers?.first { $0.name == "Kit.focusRing" } as? CAShapeLayer)
        XCTAssertEqual(ring.lineWidth, 2)
        XCTAssertEqual(ring.strokeColor.map { hex(NSColor(cgColor: $0) ?? .clear) }, "#4C8DFF")
        let box = try XCTUnwrap(ring.path?.boundingBox)
        XCTAssertEqual(box.minX, -3, accuracy: 0.01, "its line centered 3 points out: 2 of gap, then 2 of line")
        XCTAssertEqual(box.width, 86, accuracy: 0.01)
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertFalse(button.showsFocusRing)
    }

    // MARK: - The other pieces

    /// Spec 10 §4 — "Checkbox | 14 points square, 4-point corners, the well with a strong hairline edge; checked, blue with
    /// a white check"; the radio button and the switch drawn alike (Area 22, after Adam's drawing of the inspector).
    func test_theCheckboxTheRadioButtonAndTheSwitch() {
        typealias T = KitToggle
        let off = T.drawn(.checkbox, isOn: false)
        XCTAssertEqual(hex(off.fill), "#08090B", "the well")
        XCTAssertEqual(off.edge.map(alpha), 0.13, "a strong hairline edge")
        XCTAssertNil(off.mark)
        XCTAssertEqual(hex(off.words), "#ECEEF2")
        let on = T.drawn(.checkbox, isOn: true)
        XCTAssertEqual(hex(on.fill), "#4C8DFF", "checked, blue")
        XCTAssertEqual(on.mark.map(hex), "#FFFFFF", "with a white check")
        XCTAssertNil(on.edge)
        XCTAssertEqual(hex(T.drawn(.checkbox, isOn: false, isEnabled: false).words), "#626975", "disabled: faint words")
        XCTAssertEqual(hex(T.drawn(.radio, isOn: false).words), "#9AA0AB", "a radio button not chosen: dim words, as a segment's")
        XCTAssertEqual(hex(T.drawn(.radio, isOn: true).words), "#ECEEF2")
        XCTAssertEqual(hex(T.drawn(.radio, isOn: true).fill), "#4C8DFF")
        XCTAssertEqual(hex(T.drawn(.toggleSwitch, isOn: false).fill), "#282C34")
        XCTAssertEqual(T.drawn(.toggleSwitch, isOn: false).mark.map(hex), "#9AA0AB")
        XCTAssertEqual(hex(T.drawn(.toggleSwitch, isOn: true).fill), "#4C8DFF")

        let box = KitToggle("Loop")
        XCTAssertEqual(box.markFrame.size, NSSize(width: 14, height: 14))
        XCTAssertEqual((box.cell as? KitToggleCell)?.markRadius, 4, "4-point corners")
        XCTAssertEqual(box.font?.pointSize, 13, "body size")
        XCTAssertGreaterThanOrEqual(box.fittingSize.height, 20, "clicks over at least 20 points")
        XCTAssertEqual(box.cell?.accessibilityRole(), .checkBox, "VoiceOver hears a checkbox (AppKit answers for a control from its cell)")
        var said: [Bool] = []
        box.onToggle = { said.append($0) }
        box.toggle()
        box.toggle()
        XCTAssertEqual(said, [true, false])
        let radio = KitToggle("Go", kind: .radio)
        XCTAssertEqual(radio.cell?.accessibilityRole(), .radioButton)
        radio.toggle()
        radio.toggle()
        XCTAssertEqual(radio.state, .on, "a radio button stays chosen")
        XCTAssertEqual(KitToggle("", kind: .toggleSwitch).markFrame.size, NSSize(width: 30, height: 18))
    }

    /// Spec 10 §4 — "Slider | The scrubber's track and head, with its typed number field beside it".
    func test_theSliderIsDrawnAsTheScrubber() throws {
        let slider = KitSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
        let cell = try XCTUnwrap(slider.cell as? KitSliderCell, "the kit's cell")
        XCTAssertEqual(cell.headDiameter, 14, "a round 14-point head")
        XCTAssertEqual(cell.track(in: NSRect(x: 0, y: 0, width: 100, height: 20)).height, 4, "a 4-point track")
        XCTAssertEqual(slider.focusRingType, .none, "the kit draws its ring")
        XCTAssertEqual(slider.cell?.accessibilityRole(), .slider, "VoiceOver hears a slider")
        XCTAssertTrue(HeldSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil).cell is KitSliderCell, "edit mode's sliders")
    }

    /// Spec 10 §4 in SwiftUI (the Settings window, Area 22's stage 4): the segmented control draws each segment as the
    /// AppKit one does, the field is the well with a strong hairline edge at the regular height, and a section heading
    /// is `Kit.heading`'s.
    func test_theSwiftUIPiecesDrawAsTheAppKitOnes() {
        XCTAssertEqual(KitSegments<Bool>.look(chosen: true), FlatButton.drawn(.segment, .rest, isOn: true))
        XCTAssertEqual(KitSegments<Bool>.look(chosen: true).fill.map(hex), "#282C34", "the chosen one the strong fill")
        XCTAssertEqual(hex(KitSegments<Bool>.look(chosen: false).words), "#9AA0AB", "the rest dim words")
        XCTAssertEqual(KitField.height, 28)
        XCTAssertEqual(hex(KitField.fill), "#08090B")
        XCTAssertEqual(alpha(KitField.edge), 0.13)
        let heading = NSHostingView(rootView: KitHeading("Display"))
        heading.frame = NSRect(x: 0, y: 0, width: 200, height: 20)
        heading.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(heading.fittingSize.width, 0)
    }

    /// Spec 10 §4 — "Strong hairline | ... a dashed + row": Add Command, drawn one way (Area 22).
    func test_thePlusRow() {
        let row = FlatButton.drawn(.addRow, .rest)
        XCTAssertNil(row.fill, "no fill until hovered")
        XCTAssertTrue(row.dashed)
        XCTAssertEqual(row.edge.map(alpha), 0.13, "the strong hairline")
        XCTAssertEqual(hex(row.words), "#9AA0AB")
        XCTAssertEqual(FlatButton.drawn(.addRow, .hover).fill.map(hex), "#1E2127")
        XCTAssertFalse(FlatButton.drawn(.plain, .rest).dashed)
    }

    func test_tagsPillsPanelsAndSegmentedControls() {
        XCTAssertEqual(hex(TagView.look(.quiet).fill), "#282C34")
        XCTAssertEqual(hex(TagView.look(.quiet).words), "#9AA0AB")
        XCTAssertEqual([alpha(TagView.look(.red).fill), alpha(TagView.look(.amber).fill)], [0.14, 0.18])
        XCTAssertEqual([hex(TagView.look(.red).words), hex(TagView.look(.amber).words)], ["#FF8D87", "#F3C06B"])
        XCTAssertTrue(TagView.look(.dashedRed).dashed)
        let tag = TagView("local")
        XCTAssertEqual(tag.fitting.height, 16)
        XCTAssertEqual(tag.radius, 4)

        XCTAssertEqual(PillButton.drawn(.quiet).fill.map(hex), "#1E2127")
        XCTAssertEqual(hex(PillButton.drawn(.quiet).words), "#9AA0AB")
        XCTAssertEqual(hex(PillButton.drawn(.set).words), "#ECEEF2")
        XCTAssertEqual(hex(PillButton.drawn(.live).words), "#FF8D87")
        XCTAssertEqual(PillButton.height, 20)

        let panel = PanelView(title: "Program")
        XCTAssertEqual(PanelView.headerHeight, 36)
        XCTAssertEqual(panel.radius, 6)
        XCTAssertEqual(panel.title.font?.pointSize, 13, "the title at body size")
        XCTAssertEqual(panel.title.font.map { NSFontManager.shared.weight(of: $0) }, NSFontManager.shared.weight(of: AppFonts.font(.body, .semibold)), "semibold")

        let regular = SegmentedView(["Loop", "Hold", "Clear"])
        regular.selected = 0
        XCTAssertEqual(regular.fitting.height, 28)
        XCTAssertEqual(SegmentedView(["Loop"], small: true).fitting.height, 24)
        XCTAssertEqual(regular.fill.map(hex), "#08090B", "a well")
        let widths = regular.segments.map(\.fitting.width)
        regular.selected = 2
        XCTAssertEqual(regular.segments.map(\.fitting.width), widths, "choosing a segment moves none of them")
    }
}
