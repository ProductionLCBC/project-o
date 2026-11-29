import SwiftUI
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §18, Area 17 — "every page is read-only under the lock but its lock
/// controls"; and each page drawn offscreen, for the second stop's look
/// (`O_RENDER_DIR` keeps the pictures).
@MainActor
final class SettingsWindowTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    private func render(_ observer: SettingsObserver, page: SettingsPage) throws -> Data {
        observer.page = page
        let host = NSHostingView(rootView: SettingsView(observer: observer).environment(\.colorScheme, .dark))
        host.frame = NSRect(x: 0, y: 0, width: 920, height: 640)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func test_eachPageDrawsIntoAPicture() throws {
        let rig = try ShowWindowTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: SystemAppClock())
        for page in SettingsPage.allCases {
            let png = try render(observer, page: page)
            XCTAssertGreaterThan(png.count, 10_000, page.rawValue)
            if let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] {
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-\(page.rawValue).png"))
            }
        }
    }

    /// Spec 10 §11 — "Under the lock every page is read-only, apart from the lock's own controls on Roles and lock".
    func test_everyPageIsReadOnlyUnderTheLock() throws {
        let rig = try ShowWindowTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: SystemAppClock())
        XCTAssertNil(observer.readOnly, "connected and unlocked")
        var engine = try XCTUnwrap(try ShowWindowTests.Rig.load("events")["engine"]?.objectValue)
        engine["lock"] = .bool(true)
        rig.store.apply(event: "engine", engine, now: 0)
        XCTAssertNotNil(observer.readOnly, "the lock says why every page is read-only")
        // The page's controls are disabled while the reason stands (SettingsView); the lock's own stay its own.
        let png = try render(observer, page: .outputs)
        XCTAssertGreaterThan(png.count, 10_000)
        if let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-outputs-locked.png"))
        }
    }

    /// Spec 10 §11 as corrected 2026-11-29 — Variables: "a row per slot with its number and its label", the labels
    /// read from the catalog's settings as the engine sends them (Spec 1 §3).
    func test_theVariablesPageShowsEachSlotWithItsLabel() throws {
        let rig = try ShowWindowTests.Rig()
        var catalog = try ShowWindowTests.Rig.load("catalog")
        var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
        var settings = try XCTUnwrap(machine["settings"]?.objectValue)
        settings["timers"] = .array([.object(["label": .string("Walk-in")]), .object(["label": .string("")]), .object(["label": .string("Offering")])])
        settings["popups"] = .array([.object(["label": .string("Lobby")]), .object(["label": .string("Captions")])])
        machine["settings"] = .object(settings)
        catalog["machine"] = .object(machine)
        rig.store.apply(catalog: catalog)
        let observer = SettingsObserver(model: rig.model, clock: SystemAppClock())
        XCTAssertEqual(observer.settings?.timerSlots.map(\.label), ["Walk-in", "", "Offering"])
        XCTAssertEqual(observer.settings?.popups, 2)
        let png = try render(observer, page: .variables)
        XCTAssertGreaterThan(png.count, 10_000)
        if let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-variables-labeled.png"))
        }
    }

    /// Spec 10 §11 — a control's edit goes when it commits, as the table's text form.
    func test_aControlSendsItsEditWhenItCommits() throws {
        let rig = try ShowWindowTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: SystemAppClock())
        observer.commit("commandBar", SettingsEdits.machine("commandBar", .bool(true)))
        XCTAssertEqual(rig.commands.last, ["edit machine commandBar true"])
        // A question first: nothing goes until it is answered.
        observer.commit("mediaRoot", SettingsEdits.machine("mediaRoot", .string("../Media")), asking: .mediaRoot)
        XCTAssertEqual(rig.commands.last, ["edit machine commandBar true"])
        XCTAssertEqual(observer.question, .mediaRoot)
        observer.pending?()
        XCTAssertEqual(rig.commands.last, ["edit machine mediaRoot \"../Media\""])
    }
}
