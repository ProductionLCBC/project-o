import Foundation
import XCTest

/// Spec 10 §4 as rewritten 2026-12-05 (Area 22) — "Every view takes its colors, fonts, sizes and corners from the app's
/// kit, and a test fails on one made anywhere else (§18)"; Spec 10 §18, Area 22 — "a test reads the app's sources and
/// fails, naming the file and line, on a color or a font made outside the kit (a color from its components or a system
/// color, an alpha or a blend; a font by size, by name or by text style; in SwiftUI too), comments and strings aside,
/// with the kit's files an exact list, and the scanner's own rules tested on sample lines."
final class LookRuleTests: XCTestCase {
    /// The kit: the only files under `app/Sources/OAppUI` that may make a color or a font. An exact list, as
    /// `KeychainTests` keeps its own: a new file of the kit is added here on purpose.
    static let kit: Set<String> = [
        "Kit/Palette.swift",
        "Kit/AppFonts.swift",
        "Kit/Kit.swift",
        "Kit/Pieces.swift",
        "Kit/Scrubber.swift",
    ]

    /// The views not yet moved onto the kit while Area 22 moves them, region by region (stage 3 show mode, stage 4 edit
    /// mode and the Settings window). It only shrinks: each file named here must still make a color or a font, so a file
    /// moved onto the kit leaves the list, and the list is empty when the area ends.
    static let notYetMoved: Set<String> = [
        "AppController.swift", "BannerView.swift", "DividerView.swift", "DropViews.swift", "EditViews.swift", "FirstRunSheet.swift",
        "GridView.swift", "KeysOverlayView.swift", "LeftColumnView.swift", "LockViews.swift", "OutputConfirmationPanel.swift",
        "RightColumnView.swift", "SettingsWindow.swift", "SheetViews.swift", "StripView.swift", "TopBarView.swift",
        "Edit/BrowserView.swift", "Edit/ChannelPageView.swift", "Edit/CommandBrowserView.swift", "Edit/CueGridView.swift",
        "Edit/EditPopovers.swift", "Edit/FormColumn.swift", "Edit/InspectorView.swift", "Edit/MonitorsView.swift",
        "Edit/ObjectStageView.swift", "Edit/ObjectsPageView.swift", "Edit/PageListView.swift", "Edit/PresetCanvasView.swift",
        "Edit/PresetPageView.swift", "Edit/StackPageView.swift", "Edit/StyleForm.swift", "Edit/Text/ChunkTextView.swift",
        "Edit/Text/SheetView.swift", "Edit/Text/TextPageView.swift", "Edit/WorkspaceView.swift",
    ]

    func test_noViewMakesAColorOrAFontOutsideTheKit() throws {
        let found = try LookScan.violations(under: "app/Sources/OAppUI").filter { !Self.kit.contains($0.file) && !Self.notYetMoved.contains($0.file) }
        XCTAssertTrue(found.isEmpty, "Spec 10 §4 — colors and fonts come from the kit (app/Sources/OAppUI/Kit):\n" + found.map(\.description).joined(separator: "\n"))
    }

    func test_theListOfViewsNotYetMovedOnlyShrinks() throws {
        let violating = Set(try LookScan.violations(under: "app/Sources/OAppUI").map(\.file))
        let moved = Self.notYetMoved.subtracting(violating).sorted()
        XCTAssertEqual(moved, [], "these make no color or font of their own any more: take them off `notYetMoved`")
    }

    func test_theKitsFilesAreThere() throws {
        let missing = Self.kit.filter { !FileManager.default.fileExists(atPath: LookScan.root.appendingPathComponent("app/Sources/OAppUI/" + $0).path) }
        XCTAssertEqual(missing.sorted(), [], "the kit's files")
        let gone = Self.notYetMoved.filter { !FileManager.default.fileExists(atPath: LookScan.root.appendingPathComponent("app/Sources/OAppUI/" + $0).path) }
        XCTAssertEqual(gone.sorted(), [], "a file on `notYetMoved` that isn't there")
    }

    // MARK: - The scanner's own rules, on sample lines

    func test_theScannerFlagsEachWayOfMakingAColorOrAFont() {
        let flagged = [
            "label.textColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)",
            "NSColor.white.setFill()",
            "text = .white",
            "window.backgroundColor = .black",
            "dot.color = .systemRed",
            "fill = Palette.live.withAlphaComponent(0.2)",
            "let lighter = base.blended(withFraction: 0.1, of: .gray)",
            "layer?.backgroundColor = CGColor(gray: 0, alpha: 1)",
            "label.font = .systemFont(ofSize: 12)",
            "field.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)",
            "let face = NSFont(name: \"Helvetica\", size: 12)",
            "let bigger = font.withSize(14)",
            "button.fontSize = 12",
            "let title = Kit.label(size: 11.5, weight: .semibold)",
            "configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)",
            "Text(words).font(.system(size: 11))",
            "Text(title).font(.headline)",
            "Text(reason).foregroundColor(Color(nsColor: Palette.dimText))",
            "Text(hint).foregroundStyle(.secondary)",
            ".background(Color.clear)",
        ]
        for line in flagged {
            XCTAssertFalse(LookScan.rulesBroken(by: line).isEmpty, "should be flagged: \(line)")
        }
    }

    func test_theScannerLeavesTheKitsUseCommentsStringsAndLookalikesAlone() {
        let clean = [
            "channel.end = .clear",
            "return .systemClearAll",
            "case .blackoutAll: return \"\"",
            "label.textColor = Palette.text",
            "label.font = AppFonts.font(.body, .semibold)",
            "let title = Kit.label(\"\", .secondary, color: Palette.dimText)",
            "frame.size = NSSize(width: 4, height: 4)",
            "layer?.borderColor = Palette.hairline.cgColor",
            "// NSColor(white: 1, alpha: 1) in a comment",
            "let words = \"NSColor.white and .font(.headline)\"",
            "let raw = #\"systemFont(ofSize: 12)\"#",
            "label.textColor = Palette.content(red: 0.2, green: 0.5, blue: 0.9)",
            "/* .withAlphaComponent(0.5) */ let x = 1",
            "let keyPath = \\NSTextField.textColor",
        ]
        for line in clean {
            XCTAssertEqual(LookScan.rulesBroken(by: line), [], "should not be flagged: \(line)")
        }
    }

    func test_theScannerBlanksMultiLineStringsAndNestedComments() {
        let source = "let a = 1\n/* outer /* NSColor.white */ still NSColor(white: 1, alpha: 1) */\nlet s = \"\"\"\nText(x).font(.headline)\n\"\"\"\nlabel.font = .systemFont(ofSize: 9)\n"
        let found = LookScan.violations(in: source, file: "Sample.swift")
        XCTAssertEqual(Set(found.map(\.line)), [6], "only the last line makes a font: \(found)")
    }
}

/// The rule test's scanner: every line of the app's views that makes a color or a font, comments and string literals
/// blanked first so line numbers hold.
enum LookScan {
    struct Violation: CustomStringConvertible {
        var file: String
        var line: Int
        var rule: String
        var text: String
        var description: String { "\(file):\(line): \(rule): \(text)" }
    }

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // OAppTests
        .deletingLastPathComponent()   // tests
        .deletingLastPathComponent()   // root

    /// Spec 10 §18's list: a color from its components or a system color, an alpha or a blend; a font by size, by name
    /// or by text style; in SwiftUI too.
    static let rules: [(name: String, pattern: NSRegularExpression)] = [
        ("an NSColor made", #"\bNSColor\s*\("#),
        ("an NSColor of the system", #"\bNSColor\s*\.\s*(?!self\b)[a-zA-Z]"#),
        ("a system color", #"(?<![\w.\\])\.(white|black|labelColor|secondaryLabelColor|tertiaryLabelColor|quaternaryLabelColor|controlAccentColor|windowBackgroundColor|controlBackgroundColor|underPageBackgroundColor|separatorColor|gridColor|selectedContentBackgroundColor|controlTextColor|systemRed|systemGreen|systemBlue|systemOrange|systemYellow|systemBrown|systemPink|systemPurple|systemGray|systemTeal|systemIndigo|systemMint|systemCyan|systemFill)\b(?!\s*\()"#),
        ("an alpha or a blend", #"\.(withAlphaComponent|blended)\s*\("#),
        ("a CGColor made", #"\bCGColor\s*(\(|\.\s*(?!self\b)[a-zA-Z])"#),
        ("a SwiftUI color", #"\bColor\s*(\(|\.\s*[a-z])"#),
        ("a SwiftUI style color", #"\.(foregroundStyle|foregroundColor|tint|background|fill|stroke)\s*\(\s*\.(primary|secondary|tertiary|quaternary|white|black|red|green|blue|orange|yellow|gray|accentColor|clear)\b"#),
        ("a font by size", #"\b(systemFont|boldSystemFont|monospacedDigitSystemFont|monospacedSystemFont|labelFont|messageFont|menuFont|menuBarFont|titleBarFont|toolTipsFont|controlContentFont|userFont|userFixedPitchFont)\s*\("#),
        ("an NSFont made", #"\bNSFont\s*(\(|\.\s*(?!Weight\b|TraitMask\b|SymbolicTraits\b|Descriptor\b|AttributeName\b|self\b)[a-zA-Z])"#),
        ("a font resized", #"\.withSize\s*\("#),
        ("a size in points", #"\b(fontSize|pointSize|ofSize|symbolSize|size)\s*[:=]\s*-?[0-9]"#),
        ("a SwiftUI font", #"(?<!\w)\.font\s*\(\s*\.(system|largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b|\bFont\s*(\(|\.\s*(system|custom)\b)"#),
    ].map { name, pattern in
        // The patterns are literals of this file, not input; a bad one fails every test here at once.
        // swiftlint:disable:next force_try
        (name, try! NSRegularExpression(pattern: pattern))
    }

    /// The rules a line of code breaks, once its comments and strings are blanked.
    static func rulesBroken(by line: String) -> [String] {
        let code = strip(line)
        let range = NSRange(code.startIndex..., in: code)
        return rules.filter { $0.pattern.firstMatch(in: code, range: range) != nil }.map(\.name)
    }

    static func violations(in source: String, file: String) -> [Violation] {
        var found: [Violation] = []
        let code = strip(source)
        for (index, line) in code.components(separatedBy: "\n").enumerated() {
            let range = NSRange(line.startIndex..., in: line)
            for rule in rules where rule.pattern.firstMatch(in: line, range: range) != nil {
                found.append(Violation(file: file, line: index + 1, rule: rule.name, text: line.trimmingCharacters(in: .whitespaces)))
            }
        }
        return found
    }

    /// Every violation under a folder of the repository, each file named by its path under that folder.
    static func violations(under folder: String) throws -> [Violation] {
        let directory = root.appendingPathComponent(folder)
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var found: [Violation] = []
        let base = directory.standardizedFileURL.path + "/"
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = String(url.standardizedFileURL.path.dropFirst(base.count))
            found += violations(in: try String(contentsOf: url, encoding: .utf8), file: relative)
        }
        return found.sorted { ($0.file, $0.line) < ($1.file, $1.line) }
    }

    /// The source with every comment and string literal turned to spaces, newlines kept.
    static func strip(_ source: String) -> String {
        let characters = Array(source)
        var out: [Character] = []
        out.reserveCapacity(characters.count)
        var index = 0
        func blank(_ range: Range<Int>) {
            for position in range { out.append(characters[position] == "\n" ? "\n" : " ") }
        }
        func starts(_ text: String, at position: Int) -> Bool {
            let pattern = Array(text)
            guard position + pattern.count <= characters.count else { return false }
            return Array(characters[position..<(position + pattern.count)]) == pattern
        }
        while index < characters.count {
            if starts("//", at: index) {
                var end = index
                while end < characters.count, characters[end] != "\n" { end += 1 }
                blank(index..<end)
                index = end
            } else if starts("/*", at: index) {
                var depth = 1
                var end = index + 2
                while end < characters.count, depth > 0 {
                    if starts("/*", at: end) { depth += 1; end += 2 } else if starts("*/", at: end) { depth -= 1; end += 2 } else { end += 1 }
                }
                blank(index..<min(end, characters.count))
                index = min(end, characters.count)
            } else if characters[index] == "\"" || characters[index] == "#" {
                var hashes = 0
                while index + hashes < characters.count, characters[index + hashes] == "#" { hashes += 1 }
                guard index + hashes < characters.count, characters[index + hashes] == "\"" else {
                    out.append(characters[index])
                    index += 1
                    continue
                }
                let multiline = starts("\"\"\"", at: index + hashes)
                let quote = multiline ? "\"\"\"" : "\""
                let close = quote + String(repeating: "#", count: hashes)
                var end = index + hashes + quote.count
                while end < characters.count {
                    if characters[end] == "\\", hashes == 0 { end += 2; continue }
                    if starts(close, at: end) { end += close.count; break }
                    if !multiline, characters[end] == "\n" { break }
                    end += 1
                }
                blank(index..<min(end, characters.count))
                index = min(end, characters.count)
            } else {
                out.append(characters[index])
                index += 1
            }
        }
        return String(out)
    }
}
