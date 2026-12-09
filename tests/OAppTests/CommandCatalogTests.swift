import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 11 §4 and §9 as corrected 2026-12-08 for Area 29 — the command browser's tree over what exists, a macro row's
/// short tags, and the stage's transition and audio previews, over the engine's recorded catalog. `CommandFormTests` and
/// `CommandCoverageTests` hold the forms.
@MainActor
final class CommandCatalogTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    /// "grouped by what they touch and offering only what exists" (Spec 11 §4): a group with nothing that exists isn't
    /// there, and a leaf whose objects don't exist isn't either.
    func test_theTreeOffersOnlyWhatExists() throws {
        let rig = try Rig()
        let catalog = try XCTUnwrap(rig.model.store.catalog)
        let full = CommandCatalog.groups(catalog: catalog, scope: .macro(2))
        XCTAssertNotNil(CommandCatalog.leaf(.grade, in: full))
        var bare = catalog
        bare.grades = []
        bare.playlists = []
        bare.audioOutputs = []
        bare.settings?.timers = 0
        let less = CommandCatalog.groups(catalog: bare, scope: .macro(2))
        XCTAssertNil(CommandCatalog.leaf(.grade, in: less), "no grades, no Grade…")
        XCTAssertNil(CommandCatalog.leaf(.playlist, in: less), "no playlists, no Load Playlist…")
        XCTAssertFalse(less.contains { $0.title == "Audio" }, "no audio outputs, no Audio group")
        XCTAssertFalse(less.contains { $0.title == "Timers" })
        // The search: "case and accents ignored"; a group's name finds all of it.
        XCTAssertEqual(CommandCatalog.filter(full, "go cue").flatMap { $0.leaves.map(\.kind) }, [.cue, .listCue, .itemCue])
        XCTAssertEqual(CommandCatalog.filter(full, "zzz"), [])
    }

    /// The older entry points read as the scopes: a cue's tree, a macro's.
    func test_theScopesEntryPointsAgree() throws {
        let rig = try Rig()
        let catalog = try XCTUnwrap(rig.model.store.catalog)
        XCTAssertEqual(CommandCatalog.groups(catalog: catalog, scope: .cue), CommandCatalog.groups(catalog: catalog))
        XCTAssertEqual(CommandCatalog.groups(catalog: catalog, scope: .macro(1)), CommandCatalog.groups(catalog: catalog, macro: 1))
    }

    /// "Recursive (it calls a macro that calls this one ...), Missing (it names ... that doesn't exist), Unknown ...,
    /// and Edits library".
    func test_aMacrosRowSaysWhatIsWrongInAShortTag() throws {
        let rig = try Rig()
        let catalog = try XCTUnwrap(rig.model.store.catalog)
        let media = rig.model.store.media
        let a = Macro(number: 7, commands: [GuardedCommand(.macro(8))])
        let b = Macro(number: 8, commands: [GuardedCommand(.macro(7))])
        XCTAssertTrue(MacroCheck.reaches(8, 7, macros: [a, b]))
        XCTAssertTrue(MacroCheck.reaches(7, 7, macros: [a]))
        XCTAssertFalse(MacroCheck.reaches(2, 1, macros: catalog.macros))
        XCTAssertEqual(MacroCheck.warning(.macro(1), in: 1, catalog: catalog, media: media), .recursive)
        XCTAssertEqual(MacroCheck.warning(.macro(9), in: 1, catalog: catalog, media: media), .missing)
        XCTAssertEqual(MacroCheck.warning(.channelClear(channel: .number(99)), in: 1, catalog: catalog, media: media), .missing)
        XCTAssertEqual(MacroCheck.warning(.channelGrade(channel: .number(1), ref: 0, ms: nil), in: 1, catalog: catalog, media: media), nil, "grade 0 is None")
        XCTAssertEqual(MacroCheck.warning(.channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: "sha256:00")))), in: 1,
                                          catalog: catalog, media: media), .missing)
        XCTAssertEqual(MacroCheck.warning(.edit(EditCommand(.numbered(.grade, 1), .set(path: "hue", value: .number(0)))), in: 1, catalog: catalog, media: media),
                       .changesLibrary)
        XCTAssertEqual(MacroCheck.warning(.unknown(cmd: "future.thing"), in: 1, catalog: catalog, media: media), .keptVerbatim)
        XCTAssertEqual(MacroCheck.warning(.timerStart(timer: 1), in: 1, catalog: catalog, media: media), nil)
        XCTAssertEqual([CueCommandLine.Warning.recursive, .missing, .keptVerbatim, .changesLibrary].map(EditModeWording.warning),
                       ["Recursive", "Missing", "Unknown", "Edits library"])
        XCTAssertEqual(EditWording.rejection(code: "cycle"), "Recursive macro")
    }

    /// "a dissolve's mix by the eased progress, fade through a color to the color by the first half and from it by the
    /// second, a cut at the trigger".
    func test_theTransitionPreviewMixesAsTheChannelPassDoes() {
        func w(_ type: TransitionType, _ t: Double, _ easing: Easing = .linear) -> [Double] {
            let m = TransitionMix.weights(type, easing: easing, at: t)
            return [m.outgoing, m.color, m.incoming]
        }
        XCTAssertEqual(w(.cut, 0), [1, 0, 0])
        XCTAssertEqual(w(.cut, 0.01), [0, 0, 1])
        XCTAssertEqual(w(.dissolve, 0.25), [0.75, 0, 0.25])
        XCTAssertEqual(w(.dissolve, 0.5, .easeIn), [0.75, 0, 0.25], "eased")
        XCTAssertEqual(w(.fadeThroughColor, 0.25), [0.5, 0.5, 0])
        XCTAssertEqual(w(.fadeThroughColor, 0.5), [0, 1, 0])
        XCTAssertEqual(w(.fadeThroughColor, 0.75), [0, 0.5, 0.5])
        XCTAssertEqual(w(.fadeThroughColor, 1), [0, 0, 1])
    }

    /// "a J cut delays the picture transition, an L cut delays the audio transition" (UX spec); the gains as Spec 4
    /// §11 applies them, with the object's easing.
    func test_theAudioLanesFollowTheOffsetTheTypeAndTheEasing() {
        func t(_ type: AudioTransitionType, ms: Int = 1000, offset: Int = 0, easing: Easing = .linear) -> AudioTransition {
            AudioTransition(number: 1, type: type, ms: ms, offsetMs: offset, easing: easing)
        }
        XCTAssertTrue(AudioFade.starts(t(.crossfade, offset: 250)) == (250, 0), "an L cut: the sound starts later")
        XCTAssertTrue(AudioFade.starts(t(.crossfade, offset: -250)) == (0, 250), "a J cut: the picture starts later")
        XCTAssertTrue(AudioFade.gains(t(.crossfade), at: 500) == (0.5, 0.5))
        XCTAssertTrue(AudioFade.gains(t(.crossfade, offset: 500), at: 500) == (1, 0), "not yet started")
        XCTAssertTrue(AudioFade.gains(t(.crossfade, easing: .easeIn), at: 500) == (0.75, 0.25))
        XCTAssertTrue(AudioFade.gains(t(.fadeThroughSilence), at: 250) == (0.5, 0))
        XCTAssertTrue(AudioFade.gains(t(.fadeThroughSilence), at: 750) == (0, 0.5))
        XCTAssertTrue(AudioFade.gains(t(.cut, offset: 100), at: 99) == (1, 0))
        XCTAssertTrue(AudioFade.gains(t(.cut, offset: 100), at: 100) == (0, 1))
    }
}
