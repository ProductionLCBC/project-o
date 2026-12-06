// OAppUI — Spec 10 §4, the type scale; Spec 11 §8, "Fonts in the app": the engine's bundled fonts, registered for the
// app's own process.

import AppKit
import CoreText

/// Spec 10 §4, "Type" — "The system font (SF Pro), in four sizes and three weights (regular, medium, semibold), with
/// tabular digits wherever a number changes in place ... Nothing that must be read is under 11 points." And Spec 11
/// §8 — "The app registers the bundled fonts for its own process too ... so the font picker and the style form draw
/// each face in itself."
///
/// The kit's fonts: no view makes a font of its own (Spec 10 §18, Area 22's rule test).
@MainActor
enum AppFonts {
    /// Spec 10 §4 — "Small | 11", "Secondary | 12", "Body | 13", "Title | 16" (Adam chose body 13, 2026-12-05).
    enum Size: CGFloat, CaseIterable, Sendable {
        case small = 11
        case secondary = 12
        case body = 13
        case title = 16

        var points: CGFloat { rawValue }
    }

    /// Spec 10 §4 — "three weights (regular, medium, semibold)".
    enum Weight: Sendable {
        case regular, medium, semibold

        var system: NSFont.Weight {
            switch self {
            case .regular: return .regular
            case .medium: return .medium
            case .semibold: return .semibold
            }
        }
    }

    /// How a font's digits sit: proportional, or tabular "wherever a number changes in place" (Spec 10 §4), or the
    /// monospaced face command text is shown in (canonical text, Spec 2 §4; Area 22's reading, §4 naming only SF Pro).
    enum Digits: Sendable {
        case proportional, tabular, mono
    }

    /// A font of the scale. Every label, field and control of the app takes its font from here.
    static func font(_ size: Size = .body, _ weight: Weight = .regular, digits: Digits = .proportional) -> NSFont {
        switch digits {
        case .proportional: return .systemFont(ofSize: size.points, weight: weight.system)
        case .tabular: return .monospacedDigitSystemFont(ofSize: size.points, weight: weight.system)
        case .mono: return .monospacedSystemFont(ofSize: size.points, weight: weight.system)
        }
    }

    /// The scale's points, for a test that reads a font back (Spec 10 §18, Area 22's audits).
    static var points: Set<CGFloat> { Set(Size.allCases.map(\.points)) }

    /// Spec 11 §8 — a face a document names (a text style's font, the font picker's faces, the stage's sample), drawn in
    /// itself at `points`; nil when the Mac has no such face. Spec 10 §4: "the ... fonts a document gives ... go through
    /// the kit too".
    static func content(name: String, points: CGFloat) -> NSFont? {
        NSFont(name: name, size: points)
    }

    /// A face a document names at another size: a sample sized to fit its box.
    static func content(_ font: NSFont, points: CGFloat) -> NSFont {
        font.withSize(points)
    }

    /// A face a document names at the weight a text style gives (Spec 1 §2), on the face's variable 'wght' axis where it
    /// has one; the face as it is where it hasn't.
    static func content(_ font: NSFont, wght: Double) -> NSFont {
        let axis = 0x7767_6874
        guard let axes = CTFontCopyVariationAxes(font as CTFont) as? [[String: Any]],
              axes.contains(where: { ($0[kCTFontVariationAxisIdentifierKey as String] as? Int) == axis }) else { return font }
        let descriptor = font.fontDescriptor.addingAttributes([.init(rawValue: kCTFontVariationAttribute as String): [axis: wght]])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
    /// Where the engine's resource bundle keeps its fonts inside the app: in Resources, and beside the engine in Helpers.
    static func folders(in app: URL) -> [URL] {
        ["Contents/Resources/ProjectO_OEngine.bundle/Fonts", "Contents/Helpers/ProjectO_OEngine.bundle/Fonts"].map {
            app.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// The font files of the first folder that has any.
    static func files(in app: URL) -> [URL] {
        let manager = FileManager.default
        for folder in folders(in: app) {
            let names = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
            let fonts = names.filter { ["ttf", "otf", "ttc"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
            if !fonts.isEmpty { return fonts.map { folder.appendingPathComponent($0) } }
        }
        return []
    }

    /// Registers them for this process; a face already there (installed on the Mac too) counts as registered.
    /// Returns the files that are now usable.
    @discardableResult
    static func register(in app: URL = Bundle.main.bundleURL) -> [URL] {
        files(in: app).filter { url in
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return true }
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? 0
            return code == CTFontManagerError.alreadyRegistered.rawValue
        }
    }
}
