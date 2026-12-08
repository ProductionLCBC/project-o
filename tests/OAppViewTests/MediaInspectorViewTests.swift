import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 11 §4 as corrected 2026-12-07 (Area 26) — the media inspector as it draws and takes clicks and keys, in show
/// mode's Defaults… (Spec 10 §6) and in edit mode's Browser.
@MainActor
final class MediaInspectorViewTests: XCTestCase {
    typealias Rig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// Defaults… of the fixture's mountains: 29.97 frames a second, a minute long, its defaults In 1.5 s and Out 58 s.
    private func mountains(_ rig: Rig) throws -> DefaultsPanel {
        try XCTUnwrap(try rig.tile("mountains.mp4").menuNow?.entry("Defaults…")).choose()
        return try XCTUnwrap(rig.view.defaultsPanel)
    }

    /// "The scrubber: Spec 10 §4's trim scrubber over the item's whole length"; the handles and the head from the value;
    /// "the picture: the frame at the head, 480 points wide and 16:9", asked of `render` on the canvas `trim`.
    func test_theInspectorDrawsWhatItsValueHoldsAndAsksForTheFrame() throws {
        let rig = try Rig()
        let made = try mountains(rig)
        let inspector = made.inspector
        made.panel.layoutSubtreeIfNeeded()
        inspector.layoutSubtreeIfNeeded()
        XCTAssertEqual(made.panel.frame.width, 504, "one column, 504 points wide")
        XCTAssertEqual(inspector.frame.width, 480)
        XCTAssertEqual(inspector.picture.frame.height, 270, "16:9")
        XCTAssertEqual(inspector.scrubber.lengthMs, 60_000)
        XCTAssertEqual(inspector.scrubber.inMs, 1_500)
        XCTAssertEqual(inspector.scrubber.outMs, 58_000)
        XCTAssertEqual(inspector.inField.stringValue, "0:01.50")
        XCTAssertEqual(inspector.outField.stringValue, "0:58.00")
        XCTAssertEqual(inspector.lengthTime.stringValue, "1:00.00")
        let asked = rig.sent.filter { $0.fields["what"] == .string("render") }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.fields["canvas"], .string("trim"))
        XCTAssertEqual(asked.first?.fields["subject"]?.objectValue?["atMs"], .number(1_502))
        XCTAssertEqual(Audit.unlabeled(in: made.panel), [])
        XCTAssertEqual(inspector.scrubber.accessibilityRole(), .slider)
        XCTAssertEqual((inspector.scrubber.accessibilityChildren() as? [NSAccessibilityElement])?.compactMap { $0.accessibilityLabel() }, ["In", "Out"])
    }

    /// "I and O set In and Out, ⌥I and ⌥O clear them, ← and → (with ⌥ too) move the head a frame, and ⇧← and ⇧→ a second";
    /// "Set In makes the frame at the head the first shown"; Return saves and Escape cancels.
    func test_itsKeysAndButtonsSetItsPointsAndReturnSaves() throws {
        let rig = try Rig()
        let made = try mountains(rig)
        let inspector = made.inspector, scrubber = inspector.scrubber
        let id = try rig.tile("mountains.mp4").tile.id
        for _ in 0..<3 { scrubber.keyDown(with: try key("", 124)) }
        XCTAssertEqual(inspector.session.inspector.headMs, 1_602, "three frames on: frame 48")
        scrubber.keyDown(with: try key("", 124, .shift))
        XCTAssertEqual(inspector.headTime.stringValue, "0:02.57", "a second on: frame 77, 29.97 frames on")
        scrubber.keyDown(with: try key("i", 34))
        XCTAssertEqual(inspector.inField.stringValue, "0:02.57")
        scrubber.keyDown(with: try key("o", 31, .option))
        XCTAssertEqual(inspector.outField.stringValue, "", "⌥O clears the default")
        XCTAssertEqual(inspector.outField.placeholderString, "1:00.00", "an item's own: the end")
        // A refused Set Out says why where the length stands.
        scrubber.keyDown(with: try key("", 123, .shift))
        scrubber.keyDown(with: try key("", 123, .shift))
        inspector.setOut.press()
        XCTAssertEqual(inspector.length.stringValue, "Out would be at or before In (0:02.57)")
        XCTAssertEqual(inspector.outField.stringValue, "")
        XCTAssertEqual(rig.sent.filter { $0.fields["what"] != .string("render") }.count, 0, "nothing sent yet")
        // Return on the scrubber saves.
        scrubber.keyDown(with: try key("\r", 36))
        XCTAssertEqual(rig.commands.last, ["edit media \(id) defaults.trimInMs 2569", "edit media \(id) defaults.trimOutMs null"])
        XCTAssertNil(rig.view.defaultsPanel, "the panel closes")
    }

    /// "Return applies the field's time and saves, Tab applies it and moves on"; a typed time goes to the nearest frame
    /// boundary; Escape on the scrubber cancels and sends nothing.
    func test_aTypedTimeAppliesAndEscapeCancels() throws {
        let rig = try Rig()
        var made = try mountains(rig)
        made.trimOut.stringValue = "40"
        made.panel.commit()
        let id = try rig.tile("mountains.mp4").tile.id
        XCTAssertEqual(rig.commands.last, ["edit media \(id) defaults.trimOutMs 40006"], "frame 1199's start")
        made = try mountains(rig)
        made.inspector.scrubber.keyDown(with: try key("i", 34))
        made.inspector.scrubber.keyDown(with: try key("\u{1b}", 53))
        XCTAssertNil(rig.view.defaultsPanel)
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }.count, 1, "Escape sent nothing")
    }

    /// Spec 11 §4 as corrected 2026-12-07 (G-108 to G-113) — "Thumbnail, in Defaults… and in the content popover, between
    /// Out and At the end ... Set Thumbnail ...; a small mark ... on the scrubber"; T and ⌥T; "Defaults…'s Save sends it
    /// as `defaults.thumbnailMs` in the panel's one group".
    func test_theThumbnailRowInDefaultsSetsTheItemsThumbnailFrame() throws {
        let rig = try Rig()
        let made = try mountains(rig)
        let inspector = made.inspector, scrubber = inspector.scrubber
        made.panel.layoutSubtreeIfNeeded()
        inspector.layoutSubtreeIfNeeded()
        let id = try rig.tile("mountains.mp4").tile.id
        XCTAssertTrue(inspector.thumbnailField.superview === inspector, "in Defaults…")
        XCTAssertGreaterThan(inspector.thumbnailField.frame.minY, inspector.outField.frame.maxY, "under Out")
        XCTAssertLessThan(inspector.thumbnailField.frame.maxY, inspector.endAction.frame.minY, "above At the end")
        XCTAssertEqual(inspector.thumbnailField.stringValue, "")
        XCTAssertEqual(inspector.thumbnailField.placeholderString, "0:01.50", "the poster's frame, the In's")
        XCTAssertNil(scrubber.thumbnailMs)
        for _ in 0..<5 { scrubber.keyDown(with: try key("", 124, .shift)) }
        scrubber.keyDown(with: try key("t", 17))
        let set = try XCTUnwrap(inspector.session.inspector.thumbnailMs)
        XCTAssertEqual(inspector.thumbnailField.stringValue, TrimClock.text(ms: set))
        XCTAssertEqual(scrubber.thumbnailMs, set, "the mark where it stands")
        scrubber.keyDown(with: try key("t", 17, .option))
        XCTAssertNil(inspector.session.inspector.thumbnailMs, "⌥T: the poster's again")
        inspector.setThumbnail.press()
        XCTAssertEqual(inspector.session.inspector.thumbnailMs, set)
        made.panel.commit()
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }.last, ["edit media \(id) defaults.thumbnailMs \(set)"])
        // An image: shown, disabled, saying why.
        try XCTUnwrap(try rig.tile("cross.png").menuNow?.entry("Defaults…")).choose()
        let image = try XCTUnwrap(rig.view.defaultsPanel).inspector
        XCTAssertFalse(image.setThumbnail.isEnabled)
        XCTAssertEqual(image.setThumbnail.toolTip, "Only a video has a thumbnail frame")
    }

    /// Spec 11 §4 as corrected 2026-12-08 (G-114) — the same Thumbnail row in a cue's content popover: "the content
    /// popover's Save sends it after the write's edit, as an edit of the item of its own, which changes the picture of
    /// every cue that uses the item"; "Save sends ... then, when the inspector's Thumbnail row changed, the item's
    /// `defaults.thumbnailMs`"; nothing more when it is unchanged.
    func test_theContentPopoverSetsTheItemsThumbnailFrameAfterTheWrite() throws {
        let rig = try Rig()
        rig.view.enterEdit()
        rig.view.layoutSubtreeIfNeeded()
        let cue = "22bb0000-0000-4000-8000-000000000002"
        let id = try XCTUnwrap(rig.store.media.first { $0.entry.path.hasSuffix("mountains.mp4") }?.id)
        func popover() throws -> (PromptView, MediaInspectorView) {
            rig.model.editing.click(cue: 1, row: .channel(1))
            let panel = EditPopovers.content(model: rig.model, machineRoot: nil,
                                             draft: ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: id)))
            panel.layoutSubtreeIfNeeded()
            return (panel, try XCTUnwrap(panel.subviews.compactMap { $0 as? MediaInspectorView }.first, "the media inspector"))
        }
        let (panel, inspector) = try popover()
        inspector.layoutSubtreeIfNeeded()
        XCTAssertTrue(inspector.thumbnailField.superview === inspector, "in the content popover too")
        XCTAssertGreaterThan(inspector.thumbnailField.frame.minY, inspector.outField.frame.maxY, "under Out")
        XCTAssertLessThan(inspector.thumbnailField.frame.maxY, inspector.endAction.frame.minY, "above At the end")
        XCTAssertEqual(inspector.frame.height, MediaInspectorView.height)
        XCTAssertTrue(inspector.setThumbnail.isEnabled)
        XCTAssertEqual(inspector.thumbnailField.placeholderString, "0:01.50", "the poster's frame: the item's own In")
        let scrubber = inspector.scrubber
        for _ in 0..<5 { scrubber.keyDown(with: try key("", 124, .shift)) }
        scrubber.keyDown(with: try key("t", 17))
        let set = try XCTUnwrap(inspector.session.inspector.thumbnailMs)
        XCTAssertEqual(scrubber.thumbnailMs, set)
        let before = rig.commands.filter { !$0.isEmpty }.count
        panel.commit()
        let sent = rig.commands.filter { !$0.isEmpty }
        XCTAssertEqual(sent.count, before + 2, "the write's edit, then the item's of its own: \(sent.suffix(2))")
        XCTAssertEqual(sent.dropLast().last, ["edit list 42 cue \(cue) channel 1 write media \(id) grade 1 once"], "the write as it was")
        XCTAssertEqual(sent.last, ["edit media \(id) defaults.thumbnailMs \(set)"])
        // Unchanged, Save sends the write alone.
        let (again, _) = try popover()
        again.commit()
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }.count, before + 3)
        XCTAssertEqual(rig.commands.filter { !$0.isEmpty }.last?.first?.hasPrefix("edit list 42 cue \(cue) channel 1 write media \(id)"), true)
        // A frame set and not yet saved outlasts the popover drawn again on the same item (its kind switched, the
        // chooser closed), and not another item.
        let held = ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: id))
        held.thumbnail = (id, set)
        let redrawn = EditPopovers.content(model: rig.model, machineRoot: nil, draft: held)
        XCTAssertEqual(redrawn.subviews.compactMap { $0 as? MediaInspectorView }.first?.session.inspector.thumbnailMs, set)
        held.thumbnail = ("sha256:another", set)
        let other = EditPopovers.content(model: rig.model, machineRoot: nil, draft: held)
        XCTAssertNil(other.subviews.compactMap { $0 as? MediaInspectorView }.first?.session.inspector.thumbnailMs)
    }

    /// Spec 10 §9 as corrected 2026-12-07, item 6 — the inspector's keys while the focus is in it but not in its fields.
    func test_theKeyContextSaysWhenTheFocusIsInTheInspector() throws {
        let rig = try Rig()
        let made = try mountains(rig)
        XCTAssertTrue(KeyTap.inInspector(made.inspector.scrubber))
        XCTAssertTrue(KeyTap.inInspector(made.inspector.setIn))
        XCTAssertFalse(KeyTap.inInspector(made.panel.save))
        XCTAssertFalse(KeyTap.inInspector(rig.view.grid))
    }

    /// "A still shows itself, asked for once" with its controls disabled, each saying why (G-104).
    func test_aStillsControlsAreDisabledAndSayWhy() throws {
        let rig = try Rig()
        try XCTUnwrap(try rig.tile("cross.png").menuNow?.entry("Defaults…")).choose()
        let inspector = try XCTUnwrap(rig.view.defaultsPanel).inspector
        XCTAssertFalse(inspector.setIn.isEnabled)
        XCTAssertFalse(inspector.inField.isEnabled)
        XCTAssertFalse(inspector.scrubber.isEnabled)
        XCTAssertEqual(inspector.setIn.toolTip, "A still has no in or out")
        XCTAssertFalse(inspector.endAction.isEnabled)
        XCTAssertEqual(inspector.endAction.toolTip, "A still has no in or out")
        XCTAssertFalse(inspector.clearTransition.isEnabled)
        XCTAssertFalse(inspector.startsField.isEnabled)
        XCTAssertEqual(inspector.startsField.toolTip, "A still has no in or out")
        XCTAssertEqual(inspector.headTime.stringValue, "–:––")
    }

    /// Spec 11 §2 as corrected 2026-12-07 (Area 26) — Defaults…'s refusals in edit mode "are listed at the tab's foot as
    /// an import's are", what show mode's pool header says.
    func test_aRefusalShowsAtTheBrowsersMediaFoot() throws {
        let rig = try Rig()
        rig.view.enterEdit()
        rig.model.editing.show(tab: .media)
        rig.view.refreshAll()
        XCTAssertTrue(rig.view.browser.notice.isHidden)
        rig.model.say(.notSent(.missing), at: .pool)
        rig.view.browser.refresh()
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(rig.view.browser.notice.isHidden)
        XCTAssertFalse(rig.view.browser.notice.stringValue.isEmpty)
        XCTAssertGreaterThan(rig.view.browser.notice.frame.height, 0)
    }
}
