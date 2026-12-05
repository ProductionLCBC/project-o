import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// What Area 22's audit finds wrong in a view as it is drawn: Spec 10 §18, Area 22 — "The audits, over every rendered
/// state of both modes and the Settings window: every label's and control's font is one of §4's four sizes; every word
/// that must be read reaches 4.5:1 on what is under it; every control's height is one of §4's sizes."
@MainActor
enum LookAudit {
    /// The fill a view is drawn on: its own or its nearest ancestor's, flattened over what is under that.
    static func ground(of view: NSView) -> NSColor {
        var chain: [NSColor] = []
        var current: NSView? = view
        while let node = current {
            if let surface = node as? Surface, let fill = surface.fill { chain.append(fill) }
            if let field = node as? NSTextField, field.drawsBackground, let fill = field.backgroundColor { chain.append(fill) }
            if Palette.components(of: chain.last ?? .clear).alpha >= 0.99 { break }
            current = node.superview
        }
        var color = Palette.gut
        for fill in chain.reversed() {
            let flat = Contrast.flatten(fill, over: color)
            color = Palette.content(red: flat.0, green: flat.1, blue: flat.2)
        }
        return color
    }

    /// The color a label's words are drawn in.
    static func words(of label: NSTextField) -> NSColor? {
        if label.attributedStringValue.length > 0,
           let color = label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor {
            return color
        }
        return label.textColor
    }

    static func font(of label: NSTextField) -> NSFont? {
        if label.attributedStringValue.length > 0, let font = label.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            return font
        }
        return label.font
    }

    /// Every finding under `root`, each in words.
    static func findings(in root: NSView) -> [String] {
        var found: [String] = []
        for label in Audit.all(NSTextField.self, in: root) where label.frame.width > 0 && !label.stringValue.isEmpty {
            if (label as NSView) is NSTextView { continue }
            let name = "\"\(label.stringValue.prefix(30))\" (\(type(of: label.superview ?? label)))"
            if let size = font(of: label)?.pointSize, !AppFonts.points.contains(size) {
                found.append("\(name): \(size) points, not on the scale")
            }
            guard let color = words(of: label), label.isEnabled else { continue }
            // The faint color is for placeholders and what is disabled; the rest must read (Spec 10 §4, "Readable").
            if Palette.components(of: color) == Palette.components(of: Palette.faintText) { continue }
            let ratio = Contrast.ratio(color, on: ground(of: label), over: Palette.gut)
            if ratio < 4.5 { found.append("\(name): \(String(format: "%.1f", ratio)):1 on what is under it") }
        }
        for button in Audit.all(FlatButton.self, in: root) where button.frame.width > 0 {
            let name = "button \"\(button.title.prefix(30))\""
            if button.isEnabled, button.tagStyle == nil, button.symbol == nil || !button.title.isEmpty {
                let drawn = FlatButton.drawn(button.style, .rest, isOn: button.isOn, onRaised: button.isOnRaised, lit: button.lit)
                let fill = drawn.fill ?? ground(of: button.superview ?? button)
                let ratio = Contrast.ratio(drawn.words, on: fill, over: ground(of: button.superview ?? button))
                if ratio < 4.5 { found.append("\(name): \(String(format: "%.1f", ratio)):1") }
            }
            let height = button.frame.height
            if !Kit.Height.all.contains(height), height != TabsView.tileHeight {
                found.append("\(name): \(height) points high, not one of the reference's sizes")
            }
        }
        return found
    }
}

/// Spec 10 §18, Area 22 — the audits over show mode's rendered states (edit mode's and the Settings window's join them
/// as Area 22's stage 4 moves them onto the kit).
@MainActor
final class LookAuditTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func settle(_ rig: Rig) {
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
    }

    func test_showModeDrawsOnTheReferenceInEveryState() throws {
        let rig = try Rig()
        let view = rig.view
        var found: [String] = []
        func audit(_ what: String) {
            settle(rig)
            found += LookAudit.findings(in: view).map { "\(what): \($0)" }
        }
        audit("at rest, 1440 by 900")
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: 1100)
        for tab in TabsView.Tab.allCases {
            view.tabs.show(tab)
            audit("the \(tab) tab")
        }
        view.tabs.show(.transport)
        rig.model.selectOnly(1)
        audit("Transport, one channel")
        rig.model.selectAll()
        audit("Transport, several channels")
        rig.model.browse(.list(ShowWindowTests.list7))
        audit("browsing a library list")
        rig.model.change { $0.multiviewer = true; $0.showsNotes = true }
        audit("the multiviewer and notes")
        XCTAssertEqual(found, [], "\n" + found.joined(separator: "\n"))
    }
}
