import Foundation
import XCTest
@testable import OApp

/// Spec 10 §2 as corrected 2026-12-08 on Adam's answer after his try of Area
/// 28's build (G-182) — "The app ends a crash of its own quietly: it catches
/// the signal the crash raises and exits at once, so macOS shows no "quit
/// unexpectedly" dialog and writes no crash report". Spec 10 §18 — "a crash
/// in a process that ends crashes as the app does exits plainly, with no
/// signal for macOS to report, in a child test process".
///
/// macOS reports only a process that a signal ends, so the proof is the way
/// the child ends: by `exit`, with 128 plus the signal, and not by the signal.
/// The child is this test bundle run again with one test picked and an
/// environment variable that has that test install the quiet end and crash.
/// The test's own process never installs it, so a crash here still shows as one.
final class QuietCrashTests: XCTestCase {
    private static let childKey = "O_QUIET_CRASH_CHILD"

    /// What the child does: an abort, as `system crash app` does, or a Swift
    /// trap, as a force-unwrap of nothing does.
    private enum Crash: String {
        case abort, trap
    }

    // MARK: The parent

    func test_anAbortInAProcessThatEndsCrashesQuietlyIsAPlainExit() throws {
        let ended = try runChild(.abort)
        XCTAssertEqual(ended.reason, .exit, "a process that a signal ends is one macOS reports")
        XCTAssertEqual(ended.status, QuietCrash.exitStatus(for: SIGABRT))
    }

    func test_aSwiftTrapInAProcessThatEndsCrashesQuietlyIsAPlainExit() throws {
        let ended = try runChild(.trap)
        XCTAssertEqual(ended.reason, .exit, "a process that a signal ends is one macOS reports")
        #if arch(arm64)
        XCTAssertEqual(ended.status, QuietCrash.exitStatus(for: SIGTRAP))
        #else
        XCTAssertEqual(ended.status, QuietCrash.exitStatus(for: SIGILL))
        #endif
    }

    func test_theQuietEndCoversEverySignalACrashRaises() {
        XCTAssertEqual(Set(QuietCrash.signals), [SIGABRT, SIGTRAP, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGSYS])
        XCTAssertEqual(QuietCrash.exitStatus(for: SIGABRT), 134, "the shell's 128 plus the signal")
    }

    // MARK: The child

    /// Runs only as the child: installs the quiet end, then crashes as asked.
    func test_child() throws {
        guard let asked = ProcessInfo.processInfo.environment[Self.childKey], let crash = Crash(rawValue: asked) else {
            throw XCTSkip("runs only as the child of the tests above")
        }
        QuietCrash.install()
        switch crash {
        case .abort:
            abort()
        case .trap:
            let nothing: Int? = ProcessInfo.processInfo.environment["O_QUIET_CRASH_NEVER_SET"].flatMap { Int($0) }
            _ = nothing!
        }
    }

    // MARK: Running the child

    /// The test runner, found once, so the child is the runner itself and its end is the crash's.
    private func xctest() throws -> String {
        let find = Process()
        find.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        find.arguments = ["--find", "xctest"]
        let out = Pipe()
        find.standardOutput = out
        find.standardError = FileHandle.nullDevice
        try find.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        find.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard find.terminationStatus == 0, !path.isEmpty else { throw XCTSkip("no xctest runner on this machine") }
        return path
    }

    private func runChild(_ crash: Crash) throws -> (reason: Process.TerminationReason, status: Int32) {
        let bundle = Bundle(for: QuietCrashTests.self).bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try xctest())
        process.arguments = ["-XCTest", "OAppTests.QuietCrashTests/test_child", bundle]
        var environment = ProcessInfo.processInfo.environment
        environment[Self.childKey] = crash.rawValue
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return (process.terminationReason, process.terminationStatus)
    }
}
