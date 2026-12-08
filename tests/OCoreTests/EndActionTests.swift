import Foundation
import XCTest
@testable import OCore

/// Area 27 — the end action and a clear's own transition, as the format and the commands carry them.
///
/// Spec 1 §6 as corrected 2026-12-08 — a media write's `end`, "`{"action": "hold" | "clear", "transition": {"ref", "ms"},
/// "offsetMs"}`, `transition` and `offsetMs` only with `clear` and each, `ms` too, left out when it falls back"; §7 — an
/// item's `defaults.end`. Spec 2 §2 — `[loop | end hold | end clear [transition REF [DURATION]] [offset DURATION]]` and
/// the lookahead that tells the end's transition from a rider; §3 — `channel N clear [transition R [DURATION]]` and
/// `channel N end loop | hold | clear [transition R [DURATION]] [offset DURATION]`; §4 — an offset prints seconds with a
/// decimal point (G-128); §6 — their OSC; §8 — `loop` and `end` never both, pixels-only transitions. Spec 3 §2 — the media
/// instance's `endTransition` and `endOffsetMs`, each optional, so an older state reads.
final class EndActionTests: XCTestCase {
    typealias F = FixtureLibrary

    static let dawn = F.dawn
    static let loaded = F.load()

    func write(_ channel: Target, _ content: ContentExpression, _ riders: Riders = .none) -> Command {
        .channelWrite(ChannelWrite(channel: channel, content: content, riders: riders))
    }

    func media(loop: Bool = false, end: EndAction? = nil) -> ContentExpression {
        .media(MediaContent(ref: Self.dawn, loop: loop, end: end))
    }

    func parsed(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> Command? {
        switch CommandText.parse(text) {
        case .success(let entry): return entry.command
        case .failure(let rejection):
            XCTFail("\(text) → \(rejection.reason.rawValue): \(rejection.message)", file: file, line: line)
            return nil
        }
    }

    func reason(_ text: String) -> RejectionReason? {
        if case .failure(let rejection) = CommandText.parse(text) { return rejection.reason }
        return nil
    }

    /// Parses `text` to `command`, prints `canonical` (or `text`), and reads the canonical text back to the same object.
    func check(_ text: String, _ command: Command, canonical: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(parsed(text, file: file, line: line), command, text, file: file, line: line)
        let printed = CommandText.print(command)
        XCTAssertEqual(printed, canonical ?? text, text, file: file, line: line)
        if let printed { XCTAssertEqual(parsed(printed, file: file, line: line), command, printed, file: file, line: line) }
    }

    // MARK: - Spec 2 §3, the live forms

    func test_aClearMayNameItsOwnTransition() {
        check("channel 2 clear", .channelClear(channel: .number(2)))
        check("channel 2 clear transition 2 5.0", .channelClear(channel: .number(2), transition: TransitionSetting(ref: 2, ms: 5000)))
        check("channel 2 clear transition 3", .channelClear(channel: .number(2), transition: TransitionSetting(ref: 3)))
        check("channel all clear transition 2 0:05", .channelClear(channel: .all, transition: TransitionSetting(ref: 2, ms: 5000)),
              canonical: "channel all clear transition 2 5.0")
        XCTAssertEqual(reason("channel 2 clear transition"), .missingArgument)
        XCTAssertEqual(reason("channel 2 clear transition two"), .badArgument)
        XCTAssertEqual(reason("channel 2 clear transition 2 5.0 once"), .unexpectedToken, "a clear's transition has no scope")
        XCTAssertEqual(reason("channel 2 clear 2"), .unexpectedToken)
    }

    func test_endSetsTheActionAndAClearsSettings() {
        check("channel 2 end loop", .channelEndBehavior(channel: .number(2), mode: .loop))
        check("channel 2 end hold", .channelEndBehavior(channel: .number(2), mode: .hold))
        check("channel 2 end clear", .channelEndBehavior(channel: .number(2), mode: .clear))
        check("channel 2 end clear transition 2 5.0 offset 5.0",
              .channelEndBehavior(channel: .number(2), mode: .clear, transition: TransitionSetting(ref: 2, ms: 5000), offsetMs: 5000))
        check("channel 2 end clear transition 3",
              .channelEndBehavior(channel: .number(2), mode: .clear, transition: TransitionSetting(ref: 3)))
        // G-128 — the offset prints as seconds with a decimal point, as a transition's duration does; every spelling parses.
        check("channel 2 end clear offset 0:03", .channelEndBehavior(channel: .number(2), mode: .clear, offsetMs: 3000),
              canonical: "channel 2 end clear offset 3.0")
        check("channel 2 end clear offset 0", .channelEndBehavior(channel: .number(2), mode: .clear, offsetMs: 0),
              canonical: "channel 2 end clear offset 0.0")
        check("channel 2 end clear offset 1.25", .channelEndBehavior(channel: .number(2), mode: .clear, offsetMs: 1250))
        // Spec 2 §3 — `transition` and `offset` only after `clear`, the transition first.
        XCTAssertEqual(reason("channel 2 end hold transition 2"), .badArgument)
        XCTAssertEqual(reason("channel 2 end loop offset 1.0"), .badArgument)
        XCTAssertEqual(reason("channel 2 end clear offset"), .missingArgument)
        XCTAssertEqual(reason("channel 2 end clear offset soon"), .badArgument)
        XCTAssertEqual(reason("channel 2 end clear offset 1.0 transition 2"), .unexpectedToken)
        XCTAssertEqual(reason("channel 2 end clear transition 2 transition 3"), .unexpectedToken)
    }

    // MARK: - Spec 2 §2, a media write's end action

    func test_aWriteNamesItsEndAction() {
        check("channel 1 write media \(Self.dawn) end hold", write(.number(1), media(end: EndAction(action: .hold))))
        check("channel 1 write media \(Self.dawn) end clear", write(.number(1), media(end: EndAction(action: .clear))))
        check("channel 1 write media \(Self.dawn) end clear transition 2 5.0 offset 3.0",
              write(.number(1), media(end: EndAction(action: .clear, transition: TransitionSetting(ref: 2, ms: 5000), offsetMs: 3000))))
        check("channel 1 write media \(Self.dawn) end clear offset 1.0",
              write(.number(1), media(end: EndAction(action: .clear, offsetMs: 1000))))
        // In the place the grammar gives it: after in and out, before gain and sync.
        check("channel 1 write media \(Self.dawn) gain -3 end hold in 0:02",
              write(.number(1), .media(MediaContent(ref: Self.dawn, inMs: 2000, gain: -3, end: EndAction(action: .hold)))),
              canonical: "channel 1 write media \(Self.dawn) in 0:02 end hold gain -3")
        XCTAssertEqual(reason("channel 1 write media \(Self.dawn) end loop"), .badArgument, "the loop is written `loop`")
        XCTAssertEqual(reason("channel 1 write media \(Self.dawn) end"), .missingArgument)
        XCTAssertEqual(reason("channel 1 write media \(Self.dawn) end hold end clear"), .duplicateOption)
        XCTAssertEqual(reason("channel 1 write media \(Self.dawn) end hold offset 1.0"), .badArgument)
    }

    /// Spec 2 §2 — "`transition REF [DURATION]` right after `end clear`, with no scope after it, is the end action's
    /// transition; with a scope it is the rider, so `end clear transition 3 1.0 once` is a Clear with the channel's
    /// transition and a `once` rider".
    func test_theEndsTransitionAndARiderAreToldApartByTheScope() {
        check("channel 1 write media \(Self.dawn) end clear transition 3 1.0 once",
              write(.number(1), media(end: EndAction(action: .clear)), Riders(transition: TransitionRider(ref: 3, ms: 1000, scope: .once))))
        check("channel 1 write media \(Self.dawn) end clear transition 3 track",
              write(.number(1), media(end: EndAction(action: .clear)), Riders(transition: TransitionRider(ref: 3, scope: .track))))
        check("channel 1 write media \(Self.dawn) end clear transition 2 5.0 offset 2.0 transition 1 once",
              write(.number(1), media(end: EndAction(action: .clear, transition: TransitionSetting(ref: 2, ms: 5000), offsetMs: 2000)),
                    Riders(transition: TransitionRider(ref: 1, scope: .once))))
        check("channel 1 write media \(Self.dawn) end clear transition 2 transition 1 once",
              write(.number(1), media(end: EndAction(action: .clear, transition: TransitionSetting(ref: 2))),
                    Riders(transition: TransitionRider(ref: 1, scope: .once))))
    }

    /// Spec 2 §8 — "a media write says `loop` or `end`, never both": the parser reads both, the validator refuses.
    func test_loopAndEndParseAndAreRefusedByValidation() {
        guard let both = parsed("channel 1 write media \(Self.dawn) loop end hold") else { return }
        XCTAssertEqual(both, write(.number(1), media(loop: true, end: EndAction(action: .hold))))
        XCTAssertEqual(CommandText.print(both), "channel 1 write media \(Self.dawn) loop end hold")
        XCTAssertEqual(validation(both)?.reason, .badValue)
    }

    // MARK: - Spec 2 §8, validation

    func validation(_ command: Command) -> Rejection? {
        CommandValidator.validate(command, context: ValidationContext(library: Self.loaded.library, machine: Self.loaded.machine))
    }

    func test_validation() {
        XCTAssertNil(validation(.channelClear(channel: .number(1), transition: TransitionSetting(ref: 2, ms: 5000))))
        XCTAssertNil(validation(.channelEndBehavior(channel: .number(1), mode: .clear, transition: TransitionSetting(ref: 3), offsetMs: 0)))
        XCTAssertNil(validation(write(.number(1), media(end: EndAction(action: .clear, transition: TransitionSetting(ref: 2), offsetMs: 500)))))
        XCTAssertEqual(validation(.channelClear(channel: .number(1), transition: TransitionSetting(ref: 9)))?.reason, .noSuchReference)
        XCTAssertEqual(validation(.channelEndBehavior(channel: .number(1), mode: .clear, transition: TransitionSetting(ref: 9)))?.reason,
                       .noSuchReference)
        XCTAssertEqual(validation(write(.number(1), media(end: EndAction(action: .clear, transition: TransitionSetting(ref: 9)))))?.reason,
                       .noSuchReference)
        XCTAssertEqual(validation(.channelClear(channel: .number(1), transition: TransitionSetting(ref: 2, ms: -1)))?.reason, .outOfRange)
        XCTAssertEqual(validation(.channelEndBehavior(channel: .number(1), mode: .clear, offsetMs: -1))?.reason, .outOfRange)
        XCTAssertEqual(validation(write(.number(1), media(end: EndAction(action: .clear, offsetMs: -1))))?.reason, .outOfRange)
        // Spec 1 §6 — `transition` and `offsetMs` only with `clear`: an object that says otherwise is refused.
        XCTAssertEqual(validation(write(.number(1), media(end: EndAction(action: .hold, offsetMs: 1000))))?.reason, .badValue)
    }

    // MARK: - Spec 2 §4, the object forms

    func test_theObjectForms() throws {
        XCTAssertEqual(try JSONCoding.encode(Command.channelClear(channel: .number(2), transition: TransitionSetting(ref: 2, ms: 5000))),
                       .object(["cmd": .string("channel.clear"), "channel": .number(2),
                                "transition": .object(["ref": .number(2), "ms": .number(5000)])]))
        XCTAssertEqual(try JSONCoding.encode(Command.channelClear(channel: .number(2))),
                       .object(["cmd": .string("channel.clear"), "channel": .number(2)]))
        XCTAssertEqual(try JSONCoding.encode(Command.channelEndBehavior(channel: .number(2), mode: .clear,
                                                                        transition: TransitionSetting(ref: 3), offsetMs: 2500)),
                       .object(["cmd": .string("channel.endBehavior"), "channel": .number(2), "mode": .string("clear"),
                                "transition": .object(["ref": .number(3)]), "offsetMs": .number(2500)]))
        XCTAssertEqual(try JSONCoding.encode(Command.channelEndBehavior(channel: .number(2), mode: .hold)),
                       .object(["cmd": .string("channel.endBehavior"), "channel": .number(2), "mode": .string("hold")]))
        XCTAssertEqual(try JSONCoding.encode(MediaContent(ref: Self.dawn, end: EndAction(action: .clear, transition: TransitionSetting(ref: 2),
                                                                                         offsetMs: 0))),
                       .object(["ref": .string(Self.dawn), "end": .object(["action": .string("clear"),
                                                                           "transition": .object(["ref": .number(2)]),
                                                                           "offsetMs": .number(0)])]))
        XCTAssertEqual(try JSONCoding.encode(MediaContent(ref: Self.dawn, end: EndAction(action: .hold))),
                       .object(["ref": .string(Self.dawn), "end": .object(["action": .string("hold")])]))
        // Spec 2 §3 — `transition` and `offsetMs` only with `clear`: a hold that names one doesn't decode, and is kept verbatim.
        let held: JSONValue = .object(["cmd": .string("channel.endBehavior"), "channel": .number(2), "mode": .string("hold"),
                                       "offsetMs": .number(1000)])
        let decoded = try JSONCoding.decode(Command.self, from: held)
        XCTAssertTrue(decoded.isInvalid)
        XCTAssertEqual(try JSONCoding.encode(decoded), held)
    }

    /// Spec 1 §8 — unknown keys survive a round trip, inside the end action and its transition too.
    func test_unknownKeysInAnEndActionSurvive() throws {
        let json: JSONValue = .object(["kind": .string("media"), "ref": .string(Self.dawn),
                                       "end": .object(["action": .string("clear"), "later": .bool(true),
                                                       "transition": .object(["ref": .number(2), "curve": .string("s")])])])
        let content = try JSONCoding.decode(ContentExpression.self, from: json)
        guard case .media(let m) = content else { return XCTFail("not media") }
        XCTAssertEqual(m.end?.action, .clear)
        XCTAssertEqual(m.end?.transition, TransitionSetting(ref: 2))
        XCTAssertEqual(try JSONCoding.encode(content), json)
    }

    // MARK: - Spec 2 §6, OSC

    func test_oscCarriesTheRestOfTheCommandAsOneString() throws {
        let rows: [(Command, String, [OSCArgument])] = [
            (.channelClear(channel: .number(2)), "/o/channel/2/clear", []),
            (.channelClear(channel: .number(2), transition: TransitionSetting(ref: 2, ms: 5000)), "/o/channel/2/clear",
             [.string("transition 2 5.0")]),
            (.channelEndBehavior(channel: .number(2), mode: .hold), "/o/channel/2/end", [.string("hold")]),
            (.channelEndBehavior(channel: .number(2), mode: .clear, transition: TransitionSetting(ref: 2, ms: 5000), offsetMs: 5000),
             "/o/channel/2/end", [.string("clear transition 2 5.0 offset 5.0")]),
            (.channelEndBehavior(channel: .number(2), mode: .clear, offsetMs: 500), "/o/channel/2/end", [.string("clear offset 0.5")]),
        ]
        for (command, address, arguments) in rows {
            let message = OSCMapping.message(for: command)
            XCTAssertEqual(message, OSCMessage(address, arguments), "\(command)")
            XCTAssertEqual(try OSCMapping.command(from: OSCMessage(address, arguments)).get(), command, address)
        }
    }

    // MARK: - Spec 3 §2, the media instance

    func test_theInstancesClearSettingsRoundTripAndAnOlderStateReads() throws {
        let instance = MediaInstance(ref: Self.dawn, startedAtFrame: 100, endBehavior: .clear,
                                     endTransition: TransitionSetting(ref: 2, ms: 5000), endOffsetMs: 3000)
        let json = try JSONCoding.encode(instance)
        XCTAssertEqual(json.objectValue?["endTransition"], .object(["ref": .number(2), "ms": .number(5000)]))
        XCTAssertEqual(json.objectValue?["endOffsetMs"], .number(3000))
        XCTAssertEqual(try JSONCoding.decode(MediaInstance.self, from: json), instance)
        // Spec 3 §2 — "each optional, so an older state reads": neither key, and both read as none.
        let older: JSONValue = .object(["ref": .string(Self.dawn), "loop": .bool(false), "startedAtFrame": .number(100),
                                        "transport": .string("playing"), "endBehavior": .string("hold"), "missing": .bool(false)])
        let read = try JSONCoding.decode(MediaInstance.self, from: older)
        XCTAssertNil(read.endTransition)
        XCTAssertNil(read.endOffsetMs)
        XCTAssertNil(try JSONCoding.encode(MediaInstance(ref: Self.dawn, startedAtFrame: 1)).objectValue?["endTransition"])
    }

    // MARK: - Spec 1 §7, an item's defaults.end

    func test_anItemsEndDefaultIsWrittenOnlyWhereItIsSet() throws {
        let none = try JSONCoding.encode(MediaDefaults())
        XCTAssertNil(none.objectValue?["end"])
        let set = MediaDefaults(end: EndAction(action: .clear, transition: TransitionSetting(ref: 3, ms: 2000), offsetMs: 1000))
        let json = try JSONCoding.encode(set)
        XCTAssertEqual(json.objectValue?["end"], .object(["action": .string("clear"), "transition": .object(["ref": .number(3), "ms": .number(2000)]),
                                                          "offsetMs": .number(1000)]))
        XCTAssertEqual(try JSONCoding.decode(MediaDefaults.self, from: json), set)
        // A null reads as none, as Spec 1 §7's "null, or an end action" allows.
        var withNull = none.objectValue ?? [:]
        withNull["end"] = .null
        XCTAssertNil(try JSONCoding.decode(MediaDefaults.self, from: .object(withNull)).end)
    }
}
