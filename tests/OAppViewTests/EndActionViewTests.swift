import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §18 as corrected 2026-12-08, "Area 27, the end action" — the Transport tab's clear line and its form, the
/// strip's End Behavior ▸, Defaults… and the content popover's end action rows (Spec 11 §4), as they draw and what they
/// send.
@MainActor
final class EndActionViewTests: XCTestCase {
    typealias WindowRig = ShowWindowTests.Rig
    typealias DropsRig = DropsViewTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// The rig, held for the test's length: the window's closures hold it unowned.
    private var held: WindowRig?

    override func tearDown() async throws {
        await MainActor.run { held = nil }
    }

    private func transport() throws -> (WindowRig, TransportView) {
        let rig = try WindowRig(size: NSSize(width: 1440, height: 1100))
        held = rig
        rig.view.tabs.show(.transport)
        rig.model.selectOnly(1)
        rig.view.layoutSubtreeIfNeeded()
        return (rig, rig.view.tabs.transport)
    }

    /// Channel 1 playing two minutes of media, 70 seconds in, under `end`, with the clear's settings as the `channels`
    /// topic reports them (Spec 10 §3 as corrected 2026-12-08).
    private func channel1(_ rig: WindowRig, end: String, transition: JSONValue = .null, offsetMs: JSONValue = .null,
                          startMs: JSONValue = .number(85_000), durationMs: Int = 120_000) {
        rig.store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(1), "state": .string("playing"),
                                            "content": .object(["kind": .string("media"), "ref": .string("sha256:a"), "label": .string("long.mov"),
                                                                "missing": .bool(false), "hasPicture": .bool(true), "hasAudio": .bool(false),
                                                                "loop": .bool(false), "endBehavior": .string(end), "durationMs": .number(Double(durationMs)),
                                                                "positionMs": .number(70_000), "endTransition": transition,
                                                                "endOffsetMs": offsetMs, "endStartMs": startMs])],
                        now: rig.model.now)
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
    }

    private let dissolve5: JSONValue = .object(["ref": .number(2), "ms": .number(5_000)])

    private func choose(_ popup: NSPopUpButton, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(popup.item(withTitle: title), title, file: file, line: line)
        popup.selectItem(withTitle: title)
        _ = popup.sendAction(popup.action, to: popup.target)
    }

    // MARK: - The Transport tab (Spec 10 §7)

    /// "The clear's line ...: under the segmented control, a row with no label, a button drawn as a pop-up across the tab,
    /// naming the clear's transition and length and where it starts, "Dissolve 5.0 s · from 1:25""; "A click opens a
    /// popover titled with the channel, "Clear · 1 Background", holding the inspector's Clear with and Starts rows ...,
    /// then Cancel and Set: Set or Return sends `channel N end clear transition R DURATION offset DURATION`, leaving out a
    /// part that is empty, and Cancel or Escape sends nothing"; "With Clear in force the scrubber draws the clear's ramp
    /// from its start to the end".
    func test_theClearLineNamesTheClearAndItsFormSendsIt() throws {
        let (rig, transport) = try transport()
        channel1(rig, end: "clear", transition: dissolve5)
        XCTAssertEqual(transport.clearLine.title, "Dissolve 5.0 s · from 1:25")
        XCTAssertTrue(transport.clearLine.isEnabled)
        XCTAssertTrue(transport.clearLine.drawsChevron, "drawn as a pop-up")
        XCTAssertEqual(transport.clearLine.accessibilityLabel(), "The clear’s transition and start: Dissolve 5.0 s · from 1:25")
        XCTAssertEqual(transport.scrubber.rampStartMs, 85_000, "the ramp from the clear's start")
        XCTAssertEqual(transport.ending.selected, 2, "Clear chosen")

        // The form, from the line's press, hung from the line.
        transport.clearLine.press()
        let prompt = try XCTUnwrap(rig.view.prompt)
        XCTAssertEqual(prompt.heading.stringValue, "Clear · 1 Background")
        XCTAssertTrue(rig.view.promptAnchor === transport.clearLine)
        XCTAssertEqual(prompt.frame.width, ClearFormPanel.width)
        prompt.onClose?()
        let form = try XCTUnwrap(transport.openClearForm())
        XCTAssertEqual(form.transition.titleOfSelectedItem, "2 Dissolve")
        XCTAssertEqual(form.transition.itemTitles.filter { !$0.isEmpty }, ["Channel’s Transition", "1 Cut", "2 Dissolve", "3 Fade through black"])
        XCTAssertEqual(form.length.stringValue, "0:05.00")
        XCTAssertEqual(form.length.placeholderString, "0:00.50", "the transition's own length")
        XCTAssertEqual(form.starts.stringValue, "")
        XCTAssertEqual(form.starts.placeholderString, "0:05.00", "the clear's length")
        XCTAssertEqual(form.panel.save.title, "Set")
        XCTAssertEqual(Audit.unlabeled(in: form.panel), [])
        // Spec 10 §4's spacing: the rows 12 apart, the pop-up 8 before the length, which ends 12 from the panel's edge;
        // Starts' field under the pop-up, its words 8 after it.
        form.panel.finish()
        form.panel.layoutSubtreeIfNeeded()
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: form.panel) }
        let (pop, length, starts) = (frame(form.transition), frame(form.length), frame(form.starts))
        XCTAssertEqual(max(starts.minY - pop.maxY, pop.minY - starts.maxY), Kit.rowGap, accuracy: 0.5, "rows 12 apart")
        XCTAssertEqual(length.minX, pop.maxX + Kit.controlGap, accuracy: 0.5)
        XCTAssertEqual(length.maxX, form.panel.bounds.width - Kit.rowGap, accuracy: 0.5, "12 from the edge")
        XCTAssertEqual(starts.minX, pop.minX, accuracy: 0.5, "one column")
        let words = try XCTUnwrap(form.starts.superview?.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "before the end" })
        XCTAssertEqual(frame(words).minX, starts.maxX + Kit.controlGap, accuracy: 0.5)
        // Set sends the clear with its parts.
        form.starts.stringValue = "3"
        form.panel.commit()
        XCTAssertEqual(rig.commands.last, ["channel 1 end clear transition 2 5.0 offset 3.0"])
        XCTAssertNil(rig.view.prompt, "Set closes the form")

        // An offset longer than the media is refused in place, and nothing is sent.
        let count = rig.commands.count
        let refused = try XCTUnwrap(transport.openClearForm())
        refused.starts.stringValue = "10:00"
        refused.panel.commit()
        XCTAssertEqual(refused.panel.shownProblem, "It would start before In (0:00.00)")
        XCTAssertEqual(rig.commands.count, count)
        // Cancel sends nothing.
        refused.panel.onClose?()
        XCTAssertEqual(rig.commands.count, count)
        XCTAssertNil(rig.view.prompt)

        // The channel's transition: the length disabled, saying why, and Starts' placeholder "Its length"; an empty part
        // is left out.
        let channels = try XCTUnwrap(transport.openClearForm())
        choose(channels.transition, "Channel’s Transition")
        XCTAssertFalse(channels.length.isEnabled)
        XCTAssertEqual(channels.length.toolTip, "The channel’s transition sets its length")
        XCTAssertEqual(channels.length.stringValue, "")
        XCTAssertEqual(channels.starts.placeholderString, "Its length")
        channels.panel.commit()
        XCTAssertEqual(rig.commands.last, ["channel 1 end clear"])
        // Another transition with no length: the transition alone.
        let cut = try XCTUnwrap(transport.openClearForm())
        choose(cut.transition, "3 Fade through black")
        XCTAssertEqual(cut.length.stringValue, "", "a transition chosen anew takes its own length")
        XCTAssertEqual(cut.length.placeholderString, "0:01.00")
        cut.panel.commit()
        XCTAssertEqual(rig.commands.last, ["channel 1 end clear transition 3"])
    }

    /// "a long name is cut short and "· from 1:25" stays"; VoiceOver hears it whole.
    func test_aLongTransitionNameIsCutShortAndItsStartStays() throws {
        let (rig, transport) = try transport()
        var catalog = try ShowWindowTests.Rig.load("catalog")
        var library = try XCTUnwrap(catalog["library"]?.objectValue)
        var transitions = library["transitions"]?.arrayValue ?? []
        transitions.append(.object(["number": .number(9), "type": .string("dissolve"), "ms": .number(2_000), "builtIn": .bool(false),
                                    "color": .null, "easing": .string("easeInOut"), "uuid": .string("7a110000-0000-4000-8000-000000000009"),
                                    "label": .string("A very long dissolve through the warm amber wash of the sanctuary")]))
        library["transitions"] = .array(transitions)
        catalog["library"] = .object(library)
        rig.store.apply(catalog: catalog)
        channel1(rig, end: "clear", transition: .object(["ref": .number(9)]))
        let title = transport.clearLine.title
        XCTAssertTrue(title.hasPrefix("A very long"), title)
        XCTAssertTrue(title.hasSuffix("… 2.0 s · from 1:25"), title)
        XCTAssertTrue(transport.clearLine.titleFits)
        XCTAssertTrue(transport.clearLine.fits(title))
        XCTAssertEqual(transport.clearLine.accessibilityLabel(),
                       "The clear’s transition and start: A very long dissolve through the warm amber wash of the sanctuary 2.0 s · from 1:25")
        // A short name stands whole.
        channel1(rig, end: "clear", transition: dissolve5)
        XCTAssertEqual(transport.clearLine.title, "Dissolve 5.0 s · from 1:25")
    }

    /// "The line stands in every state: enabled while Clear is in force; under Loop and Hold disabled, still naming the
    /// clear the channel keeps ("Only a clear has a transition and a start"), so Clear brings back what it says"; "Clear
    /// sends `channel N end clear` with the clear's settings as the `channels` topic reports them (§3), so Hold and then
    /// Clear brings back the write's fade".
    func test_underHoldTheLineNamesTheClearKeptAndClearBringsItBack() throws {
        let (rig, transport) = try transport()
        channel1(rig, end: "hold", transition: dissolve5, offsetMs: .number(3_000), startMs: .number(87_000))
        XCTAssertEqual(transport.ending.selected, 1, "Hold chosen")
        XCTAssertEqual(transport.clearLine.title, "Dissolve 5.0 s · from 1:27")
        XCTAssertFalse(transport.clearLine.isEnabled)
        XCTAssertEqual(transport.clearLine.reason, "Only a clear has a transition and a start")
        XCTAssertNil(transport.scrubber.rampStartMs, "no ramp but under Clear")
        XCTAssertNil(transport.openClearForm(), "no form while the line is disabled")
        transport.ending.segments[2].press()
        XCTAssertEqual(rig.commands.last, ["channel 1 end clear transition 2 5.0 offset 3.0"])
        transport.ending.segments[0].press()
        XCTAssertEqual(rig.commands.last, ["channel 1 end loop"], "Loop and Hold take nothing more")
        // The channel's transition, by its words; an unknown start reads "–:––".
        channel1(rig, end: "clear", startMs: .null)
        XCTAssertEqual(transport.clearLine.title, "Channel’s transition · from –:––")
        XCTAssertNil(transport.scrubber.rampStartMs, "no ramp where the start isn't known")
        // With several channels, or nothing that plays, "–".
        rig.model.selectAll()
        rig.view.refreshAll()
        XCTAssertEqual(transport.clearLine.title, "–")
        XCTAssertFalse(transport.clearLine.isEnabled)
        rig.model.selectNone()
        rig.view.refreshAll()
        XCTAssertEqual(transport.clearLine.title, "–")
    }

    /// Spec 10 §7 as corrected 2026-12-08 — the strip's "End Behavior ▸ checks the one in force", and its Clear keeps the
    /// clear's settings as the Transport tab's does.
    func test_theStripsEndBehaviorChecksTheOneInForce() throws {
        let (rig, _) = try transport()
        channel1(rig, end: "hold", transition: dissolve5, offsetMs: .number(3_000))
        let cell = try XCTUnwrap(rig.view.strip.cells.first { $0.cell.number == 1 })
        let sub = try XCTUnwrap(cell.menuNow.items.first { $0.title == "End Behavior" }?.submenu)
        XCTAssertEqual(sub.items.map(\.title), ["Loop", "Hold", "Clear"])
        XCTAssertEqual(sub.items.map(\.state), [.off, .on, .off])
        try XCTUnwrap(sub.items.last as? ClosureMenuItem).choose()
        XCTAssertEqual(rig.commands.last, ["channel 1 end clear transition 2 5.0 offset 3.0"])
        try XCTUnwrap(sub.items.first as? ClosureMenuItem).choose()
        XCTAssertEqual(rig.commands.last, ["channel 1 end loop"])
    }

    // MARK: - The media inspector (Spec 11 §4)

    /// Defaults… of the fixture's mountains, which loops by default.
    private func mountains(_ rig: DropsRig) throws -> DefaultsPanel {
        try XCTUnwrap(try rig.tile("mountains.mp4").menuNow?.entry(Strings.text(.menuDefaults))).choose()
        let made = try XCTUnwrap(rig.view.defaultsPanel)
        made.panel.layoutSubtreeIfNeeded()
        made.inspector.layoutSubtreeIfNeeded()
        return made
    }

    /// "At the end: the end action (Spec 3 §4) as a pop-up across the row. In Defaults…, Loop, Hold and Clear"; "Two rows
    /// follow, always there and disabled unless Clear is in force ...: Clear with ... and Starts [field] "before the
    /// end""; Defaults…'s Save "sends `defaults.end`" in its group; the trim scrubber's ramp "With Clear in force and its
    /// start known ... With the channel's transition and no offset ... no ramp" (G-131).
    func test_defaultsOffersLoopHoldAndClearAndSendsTheClear() throws {
        let rig = try DropsRig()
        let made = try mountains(rig)
        let inspector = made.inspector
        let id = try rig.tile("mountains.mp4").tile.id
        XCTAssertEqual(inspector.endAction.itemTitles, ["Loop", "Hold", "Clear"])
        XCTAssertEqual(inspector.endAction.titleOfSelectedItem, "Loop")
        XCTAssertEqual(inspector.endAction.frame.minX, inspector.labelColumn, "across the row")
        XCTAssertEqual(inspector.endAction.frame.maxX, MediaInspectorView.width)
        // Under Loop the clear's rows stand disabled, saying why.
        XCTAssertFalse(inspector.clearTransition.isEnabled)
        XCTAssertFalse(inspector.startsField.isEnabled)
        XCTAssertEqual(inspector.clearTransition.toolTip, "Only a clear has a transition and a start")
        XCTAssertEqual(inspector.startsField.toolTip, "Only a clear has a transition and a start")
        XCTAssertNil(inspector.scrubber.rampStartMs)
        // The rows: At the end, Clear with, Starts, 12 apart, under Thumbnail.
        let rows = [inspector.thumbnailField, inspector.endAction, inspector.clearTransition, inspector.startsField].map(\.frame)
        for (above, below) in zip(rows, rows.dropFirst()) { XCTAssertEqual(below.minY, above.maxY + Kit.rowGap) }
        XCTAssertEqual(inspector.clearLength.frame.maxX, MediaInspectorView.width, "the length ending at the inspector's edge")
        XCTAssertEqual(inspector.clearLength.frame.minX, inspector.clearTransition.frame.maxX + Kit.controlGap)
        XCTAssertEqual(inspector.beforeEnd.frame.minX, inspector.startsField.frame.maxX + Kit.controlGap)
        XCTAssertEqual(inspector.frame.height, MediaInspectorView.height)
        XCTAssertEqual(MediaInspectorView.height, 550, "two rows taller than Area 26's")

        choose(inspector.endAction, "Clear")
        XCTAssertTrue(inspector.clearTransition.isEnabled)
        XCTAssertTrue(inspector.startsField.isEnabled)
        XCTAssertEqual(inspector.clearTransition.itemTitles.filter { !$0.isEmpty }, ["Channel’s Transition", "1 Cut", "2 Dissolve", "3 Fade through black"],
                       "no Item's Default in Defaults…")
        XCTAssertEqual(inspector.clearTransition.titleOfSelectedItem, "Channel’s Transition")
        XCTAssertFalse(inspector.clearLength.isEnabled)
        XCTAssertEqual(inspector.clearLength.toolTip, "The channel’s transition sets its length")
        XCTAssertEqual(inspector.startsField.placeholderString, "Its length")
        XCTAssertNil(inspector.scrubber.rampStartMs, "the channel's transition and no offset: no ramp (G-131)")
        choose(inspector.clearTransition, "3 Fade through black")
        XCTAssertTrue(inspector.clearLength.isEnabled)
        XCTAssertEqual(inspector.clearLength.placeholderString, "0:01.00")
        XCTAssertEqual(inspector.startsField.placeholderString, "0:01.00")
        XCTAssertEqual(inspector.scrubber.rampStartMs, 57_000, "Out less the transition's length")
        inspector.startsField.stringValue = "2"
        XCTAssertTrue(inspector.applyClear(inspector.startsField))
        XCTAssertEqual(inspector.scrubber.rampStartMs, 56_000, "Out less the offset")
        // A start before In is refused in place.
        inspector.startsField.stringValue = "60"
        XCTAssertFalse(inspector.applyClear(inspector.startsField))
        XCTAssertEqual(inspector.length.stringValue, "It would start before In (0:01.50)")
        inspector.startsField.stringValue = "2"
        made.panel.commit()
        let sent = try XCTUnwrap(rig.commands.filter { !$0.isEmpty }.last)
        XCTAssertEqual(sent.first, "edit media \(id) defaults.loop false", "Clear is no loop")
        XCTAssertEqual(sent.count, 2)
        let end = try XCTUnwrap(sent.last)
        XCTAssertTrue(end.hasPrefix("edit media \(id) defaults.end "), end)
        let json = String(end.dropFirst("edit media \(id) defaults.end ".count))
        XCTAssertEqual(try JSONDecoder().decode(EndAction.self, from: Data(json.utf8)),
                       EndAction(action: .clear, transition: TransitionSetting(ref: 3, ms: nil), offsetMs: 2_000))
    }

    /// The content popover: "Item's Default (Loop)", naming the item's action, a separator, then Loop, Hold and Clear";
    /// on a write the Clear with pop-up starts with "Item's Default"; Save sends the write's `end clear transition R
    /// DURATION offset DURATION`.
    func test_theContentPopoversEndActionFallsBackToTheItemsAndSavesTheWritesEnd() throws {
        let rig = try DropsRig()
        rig.view.enterEdit()
        rig.view.layoutSubtreeIfNeeded()
        let cue = "22bb0000-0000-4000-8000-000000000002"
        let id = try XCTUnwrap(rig.store.media.first { $0.entry.path.hasSuffix("mountains.mp4") }?.id)
        rig.model.editing.click(cue: 1, row: .channel(1))
        let panel = EditPopovers.content(model: rig.model, machineRoot: nil,
                                         draft: ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: id)))
        panel.layoutSubtreeIfNeeded()
        let inspector = try XCTUnwrap(panel.subviews.compactMap { $0 as? MediaInspectorView }.first)
        XCTAssertEqual(inspector.endAction.itemTitles, ["Item’s Default (Loop)", "", "Loop", "Hold", "Clear"])
        XCTAssertEqual(inspector.endAction.titleOfSelectedItem, "Item’s Default (Loop)")
        XCTAssertFalse(inspector.clearTransition.isEnabled, "the item's Loop in force")
        choose(inspector.endAction, "Clear")
        XCTAssertEqual(inspector.clearTransition.itemTitles.filter { !$0.isEmpty },
                       ["Item’s Default", "Channel’s Transition", "1 Cut", "2 Dissolve", "3 Fade through black"])
        XCTAssertEqual(inspector.clearTransition.titleOfSelectedItem, "Item’s Default")
        XCTAssertEqual(inspector.clearTransition.shownTitle, "Channel’s Transition", "the item's, drawn dim in its place")
        XCTAssertTrue(inspector.clearTransition.dimsTitle)
        choose(inspector.clearTransition, "2 Dissolve")
        XCTAssertFalse(inspector.clearTransition.dimsTitle)
        inspector.clearLength.stringValue = "5"
        inspector.startsField.stringValue = "3"
        let before = rig.commands.filter { !$0.isEmpty }.count
        panel.commit()
        let sent = rig.commands.filter { !$0.isEmpty }
        XCTAssertEqual(sent.count, before + 1)
        XCTAssertEqual(sent.last, ["edit list 42 cue \(cue) channel 1 write media \(id) end clear transition 2 5.0 offset 3.0 grade 1 once"])
    }

    /// Spec 10 §18 as corrected 2026-12-08 — "under both pseudolanguages, nothing clipped": the rows of Defaults…, of a
    /// cue's content popover and of the clear's form, with Clear chosen, every word of the app's own shown whole.
    func test_nothingOfTheEndActionsRowsIsClippedUnderEitherPseudolanguage() throws {
        let plain: (String) -> String = { $0 }
        defer { try? ViewStrings.install() }
        for transform in [plain, Pseudolanguage.accented, Pseudolanguage.longer] {
            try ViewStrings.install(transform: transform)
            func check(_ view: NSView, _ what: String) {
                view.layoutSubtreeIfNeeded()
                for button in Audit.all(FlatButton.self, in: view) where button.frame.width > 0 && !button.isHidden {
                    XCTAssertTrue(button.titleFits, "\"\(button.title)\" is clipped (\(what))")
                }
                for label in Audit.all(NSTextField.self, in: view)
                where !label.isEditable && label.tag != Kit.mayTruncate && label.maximumNumberOfLines == 1 && label.frame.width > 0 && !label.isHidden {
                    XCTAssertFalse(Audit.isCutOff(label), "\"\(label.stringValue)\" is clipped: \(label.frame.width) of \(Kit.width(of: label)) points (\(what))")
                }
                for field in Audit.all(NSTextField.self, in: view) where field.isEditable && !(field.placeholderString ?? "").isEmpty && field.frame.width > 0 {
                    let words = ((field.placeholderString ?? "") as NSString).size(withAttributes: [.font: field.font ?? AppFonts.font(.body)]).width
                    XCTAssertLessThanOrEqual(ceil(words) + 8, field.frame.width, "the placeholder \"\(field.placeholderString ?? "")\" is clipped (\(what))")
                }
            }
            let rig = try DropsRig()
            let made = try mountains(rig)
            choose(made.inspector.endAction, made.inspector.endAction.itemTitles[2])
            check(made.panel, "Defaults…")
            rig.view.closePrompt()
            let id = try XCTUnwrap(rig.store.media.first { $0.entry.path.hasSuffix("mountains.mp4") }?.id)
            let content = EditPopovers.content(model: rig.model, machineRoot: nil,
                                               draft: ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: id)))
            if let inspector = content.subviews.compactMap({ $0 as? MediaInspectorView }).first {
                choose(inspector.endAction, inspector.endAction.itemTitles[4])
            }
            check(content, "the content popover")
            let (window, transport) = try transport()
            channel1(window, end: "clear", transition: dissolve5)
            let form = try XCTUnwrap(transport.openClearForm())
            form.panel.finish()
            check(form.panel, "the clear's form")
            choose(form.transition, form.transition.itemTitles[0])
            check(form.panel, "the clear's form, the channel's transition")
            check(window.view.tabs, "the Transport tab under Clear")
            // An hour's media: "−1:01:40" whole, and the rows where they stood with several channels.
            channel1(window, end: "clear", transition: dissolve5, durationMs: 3_700_000)
            check(window.view.tabs, "the Transport tab, an hour's media")
            let scrubber = transport.scrubber.frame
            window.model.selectAll()
            window.view.refreshAll()
            window.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(transport.scrubber.frame, scrubber, "the scrubber holds still with several channels")
        }
    }

    /// G-169 — "On a write whose item's clear names a transition, Channel's Transition is disabled ... "The item's clear
    /// names a transition: a cue can choose another, not the channel's"": the format falls back to the item's.
    func test_aWriteCannotChooseTheChannelsTransitionOverTheItemsOwn() throws {
        let rig = try DropsRig()
        var root = try ShowWindowTests.Rig.load("media")
        var items = root["media"]?.arrayValue ?? []
        for index in items.indices {
            guard var item = items[index].objectValue, item["path"] == .string("backgrounds/mountains.mp4"),
                  var defaults = item["defaults"]?.objectValue else { continue }
            defaults["loop"] = .bool(false)
            defaults["end"] = .object(["action": .string("clear"), "transition": .object(["ref": .number(2)])])
            item["defaults"] = .object(defaults)
            items[index] = .object(item)
        }
        root["media"] = .array(items)
        rig.store.apply(media: root)
        rig.view.enterEdit()
        rig.view.layoutSubtreeIfNeeded()
        let id = try XCTUnwrap(rig.store.media.first { $0.entry.path.hasSuffix("mountains.mp4") }?.id)
        rig.model.editing.click(cue: 1, row: .channel(1))
        let panel = EditPopovers.content(model: rig.model, machineRoot: nil,
                                         draft: ContentDraft(kind: .media, fields: [("body", "")], media: MediaContent(ref: id)))
        let inspector = try XCTUnwrap(panel.subviews.compactMap { $0 as? MediaInspectorView }.first)
        XCTAssertEqual(inspector.endAction.titleOfSelectedItem, "Item’s Default (Clear)")
        XCTAssertTrue(inspector.clearTransition.isEnabled, "the item's Clear in force")
        XCTAssertEqual(inspector.clearTransition.shownTitle, "2 Dissolve", "the item's transition, dim")
        XCTAssertEqual(inspector.startsField.placeholderString, "0:00.50", "the item's transition's length")
        let channels = try XCTUnwrap(inspector.clearTransition.menu?.item(withTitle: "Channel’s Transition"))
        XCTAssertFalse(channels.isEnabled)
        XCTAssertEqual(channels.toolTip, "The item’s clear names a transition: a cue can choose another, not the channel’s")
        // In Defaults… the item's own clear can take the channel's.
        try XCTUnwrap(try rig.tile("mountains.mp4").menuNow?.entry("Defaults…")).choose()
        let defaults = try XCTUnwrap(rig.view.defaultsPanel).inspector
        XCTAssertEqual(defaults.endAction.titleOfSelectedItem, "Clear")
        XCTAssertEqual(defaults.clearTransition.titleOfSelectedItem, "2 Dissolve")
        XCTAssertEqual(defaults.clearTransition.menu?.item(withTitle: "Channel’s Transition")?.isEnabled, true)
    }
}
