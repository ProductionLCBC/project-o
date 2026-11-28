import Foundation
import XCTest
import OCore
@testable import OApp

/// Spec 11 §13, "Area 10, the text editor" — "⌘Z sending waiting text then
/// undoing the editor's own change, doing nothing and naming the last change
/// when another page, station or source made it, and replacing the caret's
/// chunk". Spec 11 §5, "Undo" (choice A-5): "⌘Z and ⇧⌘Z are Edit ▸ Undo and
/// Redo, the library's (Spec 5 §8), while the last change is this editor's
/// own: its open second of typing, or the history's top step when it is a
/// group this editor sent ... Otherwise ⌘Z in the editor does nothing and
/// names the last change ("The last change was to stack 1") ...; Edit ▸ Undo,
/// naming it, still undoes it." The model over a store fed the engine's
/// recorded answers; the keys reaching it are the views' (TextPageViewTests).
@MainActor
final class TextUndoTests: XCTestCase {
    typealias Rig = ShowModelTests.Rig

    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private let c = Recorded.cues42
    private let shadow = "There is no shadow\nof turning with Thee"

    private func editing() throws -> (Rig, TextEditor) {
        let rig = try Rig()
        XCTAssertTrue(rig.model.editing.open(page: .text))
        return (rig, rig.model.editing.text)
    }

    /// The `history` topic's top steps, as the engine sends them.
    private func history(_ rig: Rig, undo: (group: String, text: String)?, redo: (group: String, text: String)? = nil) {
        func step(_ top: (group: String, text: String)?) -> JSONValue {
            guard let top else { return .null }
            return .object(["group": .string(top.group), "commands": .number(1), "source": .object(["kind": .string("ui")]), "text": .string(top.text)])
        }
        rig.store.apply(event: "history", ["topic": .string("history"), "undo": step(undo), "redo": step(redo)], now: rig.clock.now)
    }

    /// The engine applied the request at `index`, under `group`.
    private func ok(_ rig: Rig, _ index: Int, group: String) {
        rig.answers[index](.result(CommandOutcome(kind: .ok, group: group)))
    }

    /// A `set` as the history's `text` holds it: the group's first command in its canonical form.
    private func set(_ address: EditAddress, _ path: String, _ value: String) throws -> String {
        try XCTUnwrap(CommandText.print(.edit(EditCommand(address, .set(path: path, value: .string(value))))))
    }

    private func write(_ body: String) throws -> String {
        try TextTypingTests.cueChannel(42, c[1], .write(TextTypingTests.text(body), .none))
    }

    // MARK: - The editor's own change

    func test_commandZSendsTheWaitingTextThenUndoesTheEditorsOpenRun() throws {
        let (rig, text) = try editing()
        text.enter(c[1])
        text.typed(shadow + "!", composing: false)
        XCTAssertEqual(rig.commands.last, [try write(shadow + "!")], "the first send goes at once")
        ok(rig, rig.answers.count - 1, group: "g-mine")
        history(rig, undo: ("g-mine", try write(shadow + "!")))
        // A quarter second hasn't passed: the next keystroke waits.
        rig.clock.advance(by: 0.1)
        text.typed(shadow + "!!", composing: false)
        XCTAssertEqual(text.unsent, shadow + "!!")
        let sent = rig.sent.count
        XCTAssertTrue(text.undoKey(undo: true))
        XCTAssertEqual(Array(rig.commands.suffix(rig.sent.count - sent)), [[try write(shadow + "!!")], ["undo"]],
                       "⌘Z sends the chunk's unsent text, then `undo`, which closes the run and takes it back")
        XCTAssertNil(text.unsent)
    }

    func test_commandZUndoesTheEditorsOwnSplit() throws {
        let (rig, text) = try editing()
        text.enter(c[1])
        text.split(at: ("There is no shadow\n" as NSString).length)
        ok(rig, rig.answers.count - 1, group: "g-split")
        history(rig, undo: ("g-split", try write("There is no shadow")))
        let sent = rig.sent.count
        XCTAssertTrue(text.isOwnLastChange(undo: true))
        XCTAssertTrue(text.undoKey(undo: true))
        XCTAssertEqual(Array(rig.commands.suffix(rig.sent.count - sent)), [["undo"]], "nothing waits, so only the undo goes")
    }

    func test_commandShiftZRedoesWhileTheRedoIsTheEditorsOwn() throws {
        let (rig, text) = try editing()
        text.enter(c[1])
        text.typed(shadow + "!", composing: false)
        ok(rig, rig.answers.count - 1, group: "g-mine")
        history(rig, undo: nil, redo: ("g-mine", try write(shadow + "!")))
        let sent = rig.sent.count
        XCTAssertTrue(text.undoKey(undo: false))
        XCTAssertEqual(Array(rig.commands.suffix(rig.sent.count - sent)), [["redo"]])
    }

    // MARK: - Another page's, station's or source's change

    func test_commandZOnAnotherChangeDoesNothingAndNamesIt() throws {
        let (rig, text) = try editing()
        text.enter(c[1])
        history(rig, undo: ("g-stack", try set(.numbered(.stack, 1), "label", "Main")))
        let sent = rig.sent.count
        XCTAssertFalse(text.isOwnLastChange(undo: true))
        XCTAssertFalse(text.undoKey(undo: true))
        XCTAssertEqual(rig.sent.count, sent, "it never undoes what another page, station or source did")
        XCTAssertEqual(text.notice, "The last change was to stack 1")
        // Another station's change to the list.
        history(rig, undo: ("g-lan", try set(.list(42), "title", "Great Is Thy Faithfulness!")))
        XCTAssertFalse(text.undoKey(undo: true))
        XCTAssertEqual(text.notice, "The last change was to the list Great Is Thy Faithfulness")
        // And the redo side.
        history(rig, undo: nil, redo: ("g-osc", try set(.numbered(.channel, 2), "label", "Words")))
        XCTAssertFalse(text.undoKey(undo: false))
        XCTAssertEqual(text.notice, "The change to redo was to channel 2")
        XCTAssertEqual(rig.sent.count, sent)
    }

    func test_theMenusUndoStillUndoesAnotherChange() throws {
        let (rig, text) = try editing()
        text.enter(c[1])
        history(rig, undo: ("g-stack", try set(.numbered(.stack, 1), "label", "Main")))
        let sent = rig.sent.count
        text.undoFromMenu(undo: true)
        XCTAssertEqual(Array(rig.commands.suffix(rig.sent.count - sent)), [["undo"]], "Edit ▸ Undo, naming it, still undoes it")
    }

    func test_theMenusUndoSendsTheWaitingTextFirst() throws {
        let (rig, text) = try editing()
        text.enter(c[1])
        text.typed(shadow + "!", composing: false)
        ok(rig, rig.answers.count - 1, group: "g-mine")
        history(rig, undo: ("g-mine", try write(shadow + "!")))
        rig.clock.advance(by: 0.1)
        text.typed(shadow + "!!", composing: false)
        let sent = rig.sent.count
        text.undoFromMenu(undo: true)
        XCTAssertEqual(Array(rig.commands.suffix(rig.sent.count - sent)), [[try write(shadow + "!!")], ["undo"]])
    }

    func test_withNothingToUndoCommandZDoesNothing() throws {
        let (rig, text) = try editing()
        text.enter(c[1])
        let sent = rig.sent.count
        XCTAssertFalse(text.undoKey(undo: true))
        XCTAssertEqual(rig.sent.count, sent)
        XCTAssertNil(text.notice)
    }

    func test_anUndoReplacesTheCaretsChunk() throws {
        let (rig, text) = try editing()
        var replaced: [String] = []
        text.onReplaced = { replaced.append($0) }
        text.enter(c[1])
        text.typed(shadow + "!", composing: false)
        ok(rig, rig.answers.count - 1, group: "g-mine")
        // The engine applied the typing: the store's list has it.
        try TextTypingTests.vary(rig, "list-42") { list in
            list.cues[1].commands = list.cues[1].commands.map { entry in
                guard case .channelWrite(var write) = entry.command, write.channel == .number(2) else { return entry }
                write.content = .text(fields: ["body": self.shadow + "!"])
                return GuardedCommand(.channelWrite(write))
            }
        }
        history(rig, undo: ("g-mine", try write(shadow + "!")))
        XCTAssertTrue(text.undoKey(undo: true))
        // The engine's undo: a `library` event with cause `undo`, then the list as it was.
        rig.store.apply(event: "library", ["topic": .string("library"), "rev": .number(9), "cause": .string("undo"), "group": .string("g-undo"),
                                           "source": .object(["kind": .string("ui")]),
                                           "changed": .array([.object(["object": .string("cue"), "list": .number(42), "listUuid": .string(Recorded.list42),
                                                                       "cue": .string(c[1]), "paths": .array([.string("commands")])])])],
                        now: rig.clock.now)
        try TextTypingTests.vary(rig, "list-42") { _ in }
        XCTAssertEqual(text.caretText, shadow, "an undo replaces every chunk it names, the caret's included")
        XCTAssertEqual(replaced.last, shadow)
        XCTAssertEqual(text.caret, c[1])
    }
}
