import XCTest
import OCore
@testable import OApp

/// Spec 11 §4 as corrected 2026-12-08 (Area 27) — the media inspector's end action as a value: "the end action in force
/// on a write and on an item through each fallback (the write's own, the item's loop, the item's `end`, Hold); Item's
/// Default writing nothing and a choice written as chosen; a Clear's transition and offset falling back part by part,
/// and their placeholders; the transition's Item's Default taking back the transition and its length and keeping the
/// start; a part set on the item's Clear making the write's own; an offset longer than In to Out refused in place; Hold
/// on an item writing no default" (Spec 11 §10).
final class InOutInspectorEndTests: XCTestCase {
    static let transitions = [
        Transition(number: 1, type: .cut, ms: 0, label: "Cut"),
        Transition(number: 2, type: .dissolve, ms: 500, label: "Dissolve"),
        Transition(number: 3, type: .fadeThroughColor, ms: 1_000, label: "Fade through black"),
    ]

    func entry(_ kind: MediaKind = .video, lengthMs: Int? = 62_563, defaults: MediaDefaults = MediaDefaults()) -> MediaEntry {
        var entry = MediaEntry(id: "sha256:aa", path: "dawn.mov", kind: kind, size: 1, durationMs: lengthMs, width: 1920, height: 1080, codec: "avc1")
        entry.fps = kind == .video ? FrameRate(num: 30000, den: 1001) : nil
        entry.defaults = defaults
        return entry
    }

    func write(_ media: MediaContent = MediaContent(ref: "sha256:aa"), _ entry: MediaEntry? = nil) -> InOutInspector {
        InOutInspector(write: media, entry: entry ?? self.entry(), transitions: Self.transitions)
    }

    func item(_ defaults: MediaDefaults, _ kind: MediaKind = .video) -> InOutInspector {
        InOutInspector(defaults: entry(kind, defaults: defaults), transitions: Self.transitions)
    }

    static let itemClear = EndAction(action: .clear, transition: TransitionSetting(ref: 3, ms: nil), offsetMs: 2_000)

    // MARK: - The action in force

    /// "the expression's own, `loop`, `end hold` or `end clear` (Spec 2 §2), else the pool item's, `defaults.loop` and
    /// else `defaults.end` (Spec 1 §7), else `hold`" (Spec 3 §4).
    func test_theActionInForceFallsBackFromTheWriteToTheItemToHold() {
        XCTAssertNil(write().endChoice, "Item's Default")
        XCTAssertEqual(write().endInForce, .hold)
        XCTAssertEqual(write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(loop: true))).endInForce, .loop)
        XCTAssertEqual(write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(end: Self.itemClear))).endInForce, .clear)
        XCTAssertEqual(write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(loop: true, end: Self.itemClear))).itemEnd, .loop,
                       "`loop` wins over it")
        XCTAssertEqual(write(MediaContent(ref: "sha256:aa", loop: true)).endChoice, .loop)
        let refusing = write(MediaContent(ref: "sha256:aa", end: EndAction(action: .hold)), entry(defaults: MediaDefaults(loop: true)))
        XCTAssertEqual(refusing.endChoice, .hold, "a write's own Hold refuses the item's loop")
        XCTAssertEqual(refusing.endInForce, .hold)
        // An item's own: Hold being no default.
        XCTAssertEqual(item(MediaDefaults()).endChoice, .hold)
        XCTAssertEqual(item(MediaDefaults(loop: true)).endChoice, .loop)
        XCTAssertEqual(item(MediaDefaults(end: Self.itemClear)).endChoice, .clear)
        XCTAssertEqual(item(MediaDefaults(end: Self.itemClear)).clearTransition, .own(TransitionSetting(ref: 3, ms: nil)))
        XCTAssertEqual(item(MediaDefaults()).clearTransition, .channels)
    }

    /// "Item's Default writing none of the end, the clear's settings included, and the others written as chosen"
    /// (G-124); a write has `loop` or `end`, never both (Spec 1 §6).
    func test_itemsDefaultWritesNoneOfTheEndAndTheOthersAreWrittenAsChosen() {
        var inspector = write(MediaContent(ref: "sha256:aa", end: EndAction(action: .clear, offsetMs: 3_000)), entry(defaults: MediaDefaults(loop: true)))
        XCTAssertEqual(inspector.endChoice, .clear)
        inspector.choose(end: nil)
        XCTAssertFalse(inspector.media.loop)
        XCTAssertNil(inspector.media.end, "the clear's settings included")
        inspector.choose(end: .loop)
        XCTAssertTrue(inspector.media.loop)
        XCTAssertNil(inspector.media.end)
        inspector.choose(end: .hold)
        XCTAssertFalse(inspector.media.loop)
        XCTAssertEqual(inspector.media.end, EndAction(action: .hold), "written as chosen, the item's loop refused")
        inspector.choose(end: .clear)
        XCTAssertEqual(inspector.media.end, EndAction(action: .clear, offsetMs: 3_000), "the settings held while another was chosen")
        // An item's Loop chosen again on a write is the write's own loop.
        var looping = write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(loop: true)))
        looping.choose(end: .loop)
        XCTAssertTrue(looping.media.loop)
        // A write left as it came is written as it came, its unknown keys too.
        let kept = EndAction(action: .clear, transition: TransitionSetting(ref: 2, ms: 750), offsetMs: 1_000,
                             extra: ["future": .bool(true)], transitionExtra: ["curve": .string("s")])
        XCTAssertEqual(write(MediaContent(ref: "sha256:aa", end: kept)).media.end, kept)
    }

    // MARK: - Part by part

    /// "A Clear's settings fall back part by part, as the trim's points do (G-123)"; "its words are dim while they are
    /// the item's, and each empty field shows the item's value as its placeholder"; "A part chosen or typed while the
    /// write's action is the item's Clear makes the write's own Clear, its empty parts still the item's"; "Item's Default
    /// ..., taking back the transition and its length and keeping the start".
    func test_aWritesClearFallsBackPartByPartAndAPartSetMakesItsOwn() {
        var inspector = write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(end: Self.itemClear)))
        XCTAssertNil(inspector.endChoice)
        XCTAssertTrue(inspector.clearInForce, "the item's Clear")
        XCTAssertEqual(inspector.transitionInForce, TransitionSetting(ref: 3, ms: nil))
        XCTAssertTrue(inspector.transitionIsItems)
        XCTAssertEqual(inspector.offsetInForce, 2_000)
        XCTAssertEqual(inspector.startPlaceholderMs, 2_000, "the item's offset")
        XCTAssertEqual(inspector.lengthPlaceholderMs, 1_000, "the item's transition's own length")
        XCTAssertNil(inspector.media.end, "nothing of the end written yet")
        XCTAssertNil(inspector.type(clearStart: "1.0"))
        XCTAssertEqual(inspector.endChoice, .clear, "the write's own Clear now")
        XCTAssertEqual(inspector.media.end, EndAction(action: .clear, offsetMs: 1_000), "its transition still the item's")
        XCTAssertNil(inspector.choose(transition: .own(TransitionSetting(ref: 2, ms: nil))))
        XCTAssertFalse(inspector.transitionIsItems)
        XCTAssertEqual(inspector.lengthPlaceholderMs, 500)
        XCTAssertEqual(inspector.media.end, EndAction(action: .clear, transition: TransitionSetting(ref: 2, ms: nil), offsetMs: 1_000))
        XCTAssertNil(inspector.type(clearLength: "0:01.50"))
        XCTAssertEqual(inspector.media.end?.transition, TransitionSetting(ref: 2, ms: 1_500))
        XCTAssertNil(inspector.choose(transition: .itemDefault))
        XCTAssertEqual(inspector.media.end, EndAction(action: .clear, offsetMs: 1_000), "the transition and its length taken back, the start kept")
        // Typing a length over the item's transition makes it the write's own, at that length.
        var lengthened = write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(end: Self.itemClear)))
        XCTAssertNil(lengthened.type(clearLength: "2"))
        XCTAssertEqual(lengthened.media.end, EndAction(action: .clear, transition: TransitionSetting(ref: 3, ms: 2_000)))
    }

    /// The placeholders: the Starts field's "is the clear's length, so the picture ends on the last frame (Spec 4 §6), or
    /// "Its length" with the channel's transition"; the length field's "is the transition's own", disabled for the
    /// channel's ("The channel's transition sets its length").
    func test_thePlaceholdersAndTheChannelsTransition() {
        var inspector = write(MediaContent(ref: "sha256:aa", end: EndAction(action: .clear)))
        XCTAssertNil(inspector.transitionInForce, "the channel's")
        XCTAssertNil(inspector.startPlaceholderMs, "Its length")
        XCTAssertNil(inspector.lengthPlaceholderMs)
        XCTAssertFalse(inspector.takesClearLength)
        XCTAssertEqual(inspector.type(clearLength: "1.0"), .channelSetsLength)
        XCTAssertNil(inspector.choose(transition: .own(TransitionSetting(ref: 3, ms: nil))))
        XCTAssertEqual(inspector.startPlaceholderMs, 1_000)
        XCTAssertTrue(inspector.takesClearLength)
        XCTAssertNil(inspector.type(clearLength: "0:05.00"))
        XCTAssertEqual(inspector.startPlaceholderMs, 5_000, "the length typed")
        XCTAssertNil(inspector.type(clearLength: ""))
        XCTAssertEqual(inspector.clearTransition, .own(TransitionSetting(ref: 3, ms: nil)), "empty is the transition's own")
        XCTAssertEqual(inspector.type(clearLength: "soon"), .notATime)
        // The same transition picked again keeps its length; another starts at its own.
        XCTAssertNil(inspector.type(clearLength: "2"))
        XCTAssertNil(inspector.choose(transition: .own(TransitionSetting(ref: 3, ms: nil))))
        XCTAssertEqual(inspector.clearLengthMs, 2_000)
        XCTAssertNil(inspector.choose(transition: .own(TransitionSetting(ref: 2, ms: nil))))
        XCTAssertNil(inspector.clearLengthMs)
        XCTAssertNil(inspector.choose(transition: .channels), "the item names no transition")
        XCTAssertEqual(inspector.media.end, EndAction(action: .clear))
    }

    /// A write's `end` with no transition falls back to the item's (Spec 3 §4), so on a write whose item's Clear names a
    /// transition, Channel's Transition can't be written and is refused (G-169); Defaults… has no Item's Default.
    func test_theChannelsTransitionOverTheItemsOwnAndDefaultsHasNoItemsDefault() {
        var inspector = write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(end: Self.itemClear)))
        XCTAssertFalse(inspector.choosesChannelsTransition)
        XCTAssertEqual(inspector.choose(transition: .channels), .itemNamesTransition)
        XCTAssertNil(inspector.media.end, "nothing changed")
        XCTAssertTrue(write().choosesChannelsTransition)
        var defaults = item(MediaDefaults(end: Self.itemClear))
        XCTAssertTrue(defaults.choosesChannelsTransition)
        XCTAssertNil(defaults.choose(transition: .itemDefault))
        XCTAssertEqual(defaults.clearTransition, .channels)
    }

    // MARK: - The checks

    /// "Two rows follow, always there and disabled unless Clear is in force ... ("Only a clear has a transition and a
    /// start")"; "On an audio item the transition and its length are disabled, saying "A clear's sound takes the
    /// channel's audio transition" (G-122)"; a still has no end action to clear.
    func test_theClearRowsTakeNothingUnlessClearIsInForceAndAudioTakesNoTransition() {
        var holding = write()
        XCTAssertFalse(holding.clearInForce)
        XCTAssertEqual(holding.choose(transition: .own(TransitionSetting(ref: 2, ms: nil))), .onlyClear)
        XCTAssertEqual(holding.type(clearStart: "1"), .onlyClear)
        XCTAssertEqual(holding.type(clearLength: "1"), .onlyClear)
        var audio = InOutInspector(write: MediaContent(ref: "sha256:aa", end: EndAction(action: .clear)), entry: entry(.audio, lengthMs: 30_000),
                                   transitions: Self.transitions)
        XCTAssertTrue(audio.clearInForce)
        XCTAssertFalse(audio.takesClearTransition)
        XCTAssertEqual(audio.choose(transition: .own(TransitionSetting(ref: 2, ms: nil))), .audioClear)
        XCTAssertEqual(audio.type(clearLength: "1"), .audioClear)
        XCTAssertNil(audio.type(clearStart: "1.5"), "Starts kept")
        XCTAssertEqual(audio.media.end, EndAction(action: .clear, offsetMs: 1_500))
        let still = InOutInspector(write: MediaContent(ref: "sha256:aa", end: EndAction(action: .clear)), entry: entry(.image, lengthMs: nil),
                                   transitions: Self.transitions)
        XCTAssertFalse(still.clearInForce)
    }

    /// "An offset longer than Out less In is refused in place, "It would start before In (0:12.38)"": as long as the
    /// points in force is taken, the clear starting on the first frame (Spec 4 §6).
    func test_anOffsetLongerThanInToOutIsRefusedInPlace() {
        var inspector = write(MediaContent(ref: "sha256:aa", inMs: 12_379, outMs: 20_000, end: EndAction(action: .clear)))
        XCTAssertEqual(inspector.lengthBetween, 7_621)
        XCTAssertEqual(inspector.type(clearStart: "8"), .startsBeforeIn(12_379))
        XCTAssertNil(inspector.clearOffsetMs, "refused, nothing kept")
        XCTAssertNil(inspector.type(clearStart: "7.621"))
        XCTAssertEqual(inspector.clearOffsetMs, 7_621)
        XCTAssertEqual(inspector.type(clearStart: "a while"), .notATime)
        XCTAssertNil(inspector.type(clearStart: TrimClock.text(ms: 7_621)), "typed back unchanged")
        XCTAssertNil(inspector.type(clearStart: ""))
        XCTAssertNil(inspector.clearOffsetMs, "empty is none, the clear's length")
    }

    // MARK: - The ramp

    /// Spec 10 §4 as corrected 2026-12-08 — the ramp "from its start to Out", the start never before In; "With the
    /// channel's transition and no offset the start is known only on the channel, so there is no ramp" (G-131).
    func test_theRampStandsFromTheStartToOutWhereTheStartIsKnown() {
        var inspector = write(MediaContent(ref: "sha256:aa", inMs: 2_000, outMs: 10_000, end: EndAction(action: .clear)))
        XCTAssertNil(inspector.rampStartMs, "the channel's transition and no offset")
        XCTAssertNil(inspector.type(clearStart: "3"))
        XCTAssertEqual(inspector.rampStartMs, 7_000)
        XCTAssertNil(inspector.type(clearStart: ""))
        XCTAssertNil(inspector.choose(transition: .own(TransitionSetting(ref: 2, ms: nil))))
        XCTAssertEqual(inspector.rampStartMs, 9_500, "the transition's length before Out")
        XCTAssertNil(inspector.type(clearStart: "8"))
        XCTAssertEqual(inspector.rampStartMs, 2_000, "as long as In to Out: from In")
        inspector.choose(end: .hold)
        XCTAssertNil(inspector.rampStartMs, "only with Clear in force")
        // The item's Clear on a write that names nothing: its start from the item's settings, Out the media's end.
        XCTAssertEqual(write(MediaContent(ref: "sha256:aa"), entry(defaults: MediaDefaults(end: Self.itemClear))).rampStartMs, 60_563)
    }

    // MARK: - Defaults…

    /// "In Defaults…, Loop, Hold and Clear, Hold being no default": Loop is `defaults.loop`, Clear `defaults.end` with
    /// its settings, Hold neither; what wasn't changed is left as it was, unknown keys and an `end hold` a command wrote.
    func test_defaultsWritesLoopOrClearAndHoldIsNoDefault() {
        let clearing = MediaDefaults(end: Self.itemClear)
        var inspector = item(clearing)
        XCTAssertEqual(inspector.defaults(from: clearing), clearing, "nothing changed")
        inspector.choose(end: .hold)
        XCTAssertEqual(inspector.defaults(from: clearing), MediaDefaults(), "Hold: no default")
        inspector.choose(end: .loop)
        XCTAssertEqual(inspector.defaults(from: clearing), MediaDefaults(loop: true))
        inspector.choose(end: .clear)
        XCTAssertNil(inspector.type(clearStart: "4"))
        XCTAssertEqual(inspector.defaults(from: clearing).end, EndAction(action: .clear, transition: TransitionSetting(ref: 3, ms: nil), offsetMs: 4_000))
        XCTAssertFalse(inspector.defaults(from: clearing).loop)
        inspector.choose(end: nil)
        XCTAssertEqual(inspector.endChoice, .hold, "no Item's Default in Defaults…")
        // A looping item's `end`, which the loop wins over, and a command's `end hold`, are left as they were.
        let loopingWithEnd = MediaDefaults(loop: true, end: Self.itemClear)
        XCTAssertEqual(item(loopingWithEnd).defaults(from: loopingWithEnd), loopingWithEnd)
        let held = MediaDefaults(end: EndAction(action: .hold))
        XCTAssertEqual(item(held).defaults(from: held), held)
    }
}
