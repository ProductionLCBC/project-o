import AppKit
import SwiftUI
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Spec 10 §12 in the window (Area 18): "Lock Station ⌃⌘L, which reads Unlock
/// Station… while the lock is on" (§4); "the lock tag while the lock is on,
/// which opens the unlock sheet" (§8); the sheets; Settings ▸ Roles and lock
/// and the token's row (§11). The sheets are rendered offscreen for a look,
/// since an attached sheet can't be seen there; what they do is the model's,
/// tested in `LockModelTests`.
@MainActor
final class LockViewTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    /// The `engine` topic with the lock and the passcode as given.
    private func engine(_ store: ShowStore, locked: Bool, passcode: Bool?) throws {
        var event = try XCTUnwrap(try ShowWindowTests.Rig.load("events")["engine"]?.objectValue)
        event["lock"] = .bool(locked)
        event["passcode"] = passcode.map(JSONValue.bool) ?? .null
        store.apply(event: "engine", event, now: 0)
    }

    private func render<V: View>(_ view: V, size: NSSize, name: String) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 2_000, name)
        if let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("lock-\(name).png"))
        }
    }

    // MARK: - The menu (Spec 10 §4)

    func test_lockStationLocksAndUnderTheLockReadsUnlockStation() throws {
        let delegate = AppDelegate()
        let roots = MemoryRootsStore()
        let controller = AppController(rootsStore: roots, launcher: NoLauncher(), connector: NoConnector(),
                                       executable: URL(fileURLWithPath: "/nowhere/oengine"))
        delegate.openMainWindow(show: false, controller: controller)
        let bar = try XCTUnwrap(delegate.menuBar)
        let store = controller.store
        store.connected(Hello(api: Hello.api, engine: OCore.appVersion, pid: 1, machine: "7a7a", run: "51e2", mach: "org.lcbc.projecto.engine.51e2"))
        store.apply(catalog: try ShowWindowTests.Rig.load("catalog"))
        store.apply(state: try ShowWindowTests.Rig.load("state"), now: 0)
        var sent: [EngineRequest] = []
        controller.model.transmit = { request, _ in sent.append(request) }
        try engine(store, locked: false, passcode: true)
        bar.refresh()
        let item = try XCTUnwrap(bar.entries(of: "Project O").first { $0.keyEquivalent == "l" } as? ClosureMenuItem)
        XCTAssertEqual(item.title, "Lock Station")
        XCTAssertTrue(item.isEnabled)
        XCTAssertNil(item.toolTip)
        item.choose()
        XCTAssertEqual(sent.last?.type, "command", "the lock edit")

        try engine(store, locked: true, passcode: true)
        bar.refresh()
        XCTAssertEqual(item.title, "Unlock Station…")
        item.choose()
        XCTAssertEqual(controller.model.lock.sheet, .unlock)
        XCTAssertEqual(controller.lockSheets?.isPresenting, true, "a sheet on the main window")
        controller.model.lock.close()
        XCTAssertEqual(controller.lockSheets?.isPresenting, false)

        // "refused ... with `keychain` while the passcode can't be read": disabled, saying why.
        try engine(store, locked: false, passcode: nil)
        bar.refresh()
        XCTAssertFalse(item.isEnabled)
        XCTAssertEqual(item.toolTip, "The passcode can’t be read from the Keychain.")
        // Under the lock, the edits' entries say why they are disabled.
        try engine(store, locked: true, passcode: true)
        bar.refresh()
        for title in ["New Playlist", "Import Media…", "Restore a Snapshot…"] {
            let entry = try XCTUnwrap(bar.entries(of: "File").first { $0.title == title }, title)
            XCTAssertFalse(entry.isEnabled, title)
            XCTAssertEqual(entry.toolTip, "The station is locked.", title)
        }
        let edit = try XCTUnwrap(bar.entries(of: "Mode").first { $0.title == "Edit" })
        XCTAssertEqual(edit.toolTip, "The station is locked.")
        XCTAssertTrue(try XCTUnwrap(bar.entries(of: "File").first { $0.title == "Take Snapshot" }).isEnabled, "Take Snapshot works under the lock")
    }

    // MARK: - The lock tag (Spec 10 §8)

    func test_theLockTagShowsWhileLockedAndOpensTheUnlockSheet() throws {
        let rig = try ShowWindowTests.Rig()
        let bar = rig.view.topBar
        XCTAssertTrue(bar.lockTag.isHidden)
        try engine(rig.store, locked: true, passcode: true)
        rig.view.refreshAll()
        rig.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(bar.lockTag.isHidden)
        XCTAssertEqual(bar.lockTag.title, "Locked")
        XCTAssertEqual(bar.lockTag.accessibilityLabel(), "The station is locked. Unlock Station…")
        XCTAssertGreaterThan(bar.lockTag.frame.minX, bar.position.frame.maxX, "after the live position, on the left")
        XCTAssertGreaterThanOrEqual(bar.lockTag.frame.width, bar.lockTag.fitting.width, "it reads whole")
        bar.lockTag.onPress?()
        XCTAssertEqual(rig.model.lock.sheet, .unlock)
        XCTAssertEqual(rig.model.lock.host, .window)
        if let folder = ProcessInfo.processInfo.environment["O_RENDER_DIR"] {
            let bitmap = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
            bar.cacheDisplay(in: bar.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("lock-topbar.png"))
        }
    }

    // MARK: - The sheets (Spec 10 §12)

    func test_eachSheetDraws() throws {
        let rig = try ShowWindowTests.Rig()
        let lock = rig.model.lock
        let observer = LockObserver(lock: lock, reducesMotion: { false })
        try engine(rig.store, locked: true, passcode: true)
        lock.openUnlock(from: .window)
        try render(LockSheetView(observer: observer), size: NSSize(width: 420, height: 190), name: "unlock")
        try engine(rig.store, locked: false, passcode: true)
        lock.openPasscode(from: .window)
        try render(LockSheetView(observer: observer), size: NSSize(width: 420, height: 260), name: "change")
        try engine(rig.store, locked: false, passcode: false)
        lock.close()
        lock.station(from: .window)
        XCTAssertEqual(lock.sheet, .passcode(.init(asksCurrent: false, thenLock: true)))
        try render(LockSheetView(observer: observer), size: NSSize(width: 420, height: 240), name: "set-then-lock")
    }

    // MARK: - Settings (Spec 10 §11)

    /// Roles and lock under the lock and not, and the Network page's token row: drawn, for a look; Lock Now and the
    /// library mode are disabled under the lock with the reason, the lock's own controls not.
    func test_rolesAndLockAndTheTokenRowDraw() throws {
        let rig = try ShowWindowTests.Rig()
        let observer = SettingsObserver(model: rig.model, clock: SystemAppClock())
        let size = NSSize(width: 920, height: 640)
        try engine(rig.store, locked: false, passcode: true)
        observer.page = .rolesAndLock
        try render(SettingsView(observer: observer), size: size, name: "settings-roles")
        try engine(rig.store, locked: true, passcode: true)
        XCTAssertTrue(observer.editsDisabled)
        XCTAssertEqual(rig.model.lock.cannotLockNow, .unavailable(.locked))
        XCTAssertNil(rig.model.lock.cannotSetPasscode, "the lock's own controls stay enabled")
        XCTAssertNil(rig.model.lock.cannotForget)
        try render(SettingsView(observer: observer), size: size, name: "settings-roles-locked")
        observer.page = .network
        XCTAssertNil(rig.model.lock.cannotShowToken, "Show and Copy work under the lock")
        XCTAssertEqual(rig.model.lock.cannotRenewToken, .unavailable(.locked))
        try render(SettingsView(observer: observer), size: size, name: "settings-network-locked")
    }
}
