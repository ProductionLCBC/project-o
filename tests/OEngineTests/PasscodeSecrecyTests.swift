import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 10 §12 — "Unlocking and the passcode are requests on the local socket
/// (§3), never commands, so a passcode is never in a command, a log line or a
/// snapshot (Spec 5 §7)"; "Each request but `token` writes a note with the
/// requester's source and no secret". Spec 10 §18, Area 18 — "a passcode
/// never appears in a log line, a note or a snapshot". Sentinel passcodes go
/// through every request, well-formed and not, and none is found anywhere the
/// engine writes or keeps: the command log in memory and on disk, the engine
/// log, the black box, the last state, a snapshot, or an answer's refusal.
final class PasscodeSecrecyTests: XCTestCase {
    static let sentinels = ["Zebra-4821-Sentinel", "Wrong-Sentinel-77", "Next-Sentinel-90", "Garbled-Sentinel-31"]

    func test_aPasscodeIsNeverInALogLineANoteOrASnapshot() throws {
        let api = try ApiFixture()
        let keeper = try XCTUnwrap(api.engine.engine.secrets)
        let client = api.local()
        func round(_ type: String, _ fields: [String: JSONValue]) {
            client.send(type, fields)
            api.tick()
            keeper.settle()
            api.tick()
        }
        let (right, wrong, next, garbled) = (Self.sentinels[0], Self.sentinels[1], Self.sentinels[2], Self.sentinels[3])
        round("passcode", ["new": .string(right)])
        try api.send("edit machine operatorLock.enabled true", from: client)
        api.tick()
        round("unlock", ["passcode": .string(wrong)])
        round("unlock", ["passcode": .string(right)])
        round("passcode", ["new": .string(next), "old": .string(wrong)])
        round("passcode", ["new": .string(next), "old": .string(right)])
        // Not as the requests want them: in the wrong field, of the wrong type, or on a line that doesn't parse.
        round("unlock", ["passcode": .array([.string(garbled)])])
        round("passcode", ["new": .number(4821), "old": .string(garbled)])
        round("resetPasscode", ["authorization": .string(garbled)])
        round("unlock", ["pass": .string(garbled)])
        client.send(raw: "{\"type\": \"unlock\", \"passcode\": \"\(garbled)\"")
        round("frobnicate", ["passcode": .string(garbled)])
        // A command that names one: the parser's refusal isn't logged either (Spec 2 §9).
        client.send("command", ["command": .object(["cmd": .string("unlock"), "passcode": .string(garbled)])])
        // A snapshot of the roots as they are now, and the logs and the last state written.
        try api.send("system snapshot", from: client)
        api.engine.settleSaving()
        api.engine.settleLogs()
        api.engine.settleState()

        for sentinel in Self.sentinels {
            // The command log in memory, the engine log, the answers.
            XCTAssertFalse(String(describing: api.entries).contains(sentinel), "command log: \(sentinel)")
            XCTAssertFalse(api.engine.log.contains(sentinel), "engine log: \(sentinel)")
            for message in client.messages() {
                XCTAssertFalse(JSONCanonical.line(.object(message)).contains(sentinel), "an answer: \(sentinel)")
            }
        }
        // Every file the engine wrote in either root, snapshots opened.
        var looked = 0
        for root in [api.disk.machineRoot, api.disk.libraryRoot] {
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                guard !url.path.contains("/media/") else { continue }
                let data = try Data(contentsOf: url)
                var contents = [data]
                if url.pathExtension == "zip" { contents += try Zip.entries(of: data).map(\.data) }
                for content in contents {
                    for sentinel in Self.sentinels {
                        XCTAssertNil(content.range(of: Data(sentinel.utf8)), "\(url.lastPathComponent): \(sentinel)")
                    }
                }
                looked += 1
            }
        }
        XCTAssertGreaterThan(looked, 5)
        XCTAssertFalse(api.disk.snapshotIDs.isEmpty, "a snapshot was looked in")
        XCTAssertFalse(api.disk.notes("unlockFailed").isEmpty, "the notes were written, without the passcode")
    }
}
