// OAppUI — Spec 10 §12, the operator lock's sheets, the Settings page's unlock field, and the administrator's dialog.

import AppKit
import Security
import SwiftUI
import OApp
import OCore

/// The lock model, for SwiftUI: a revision bumped at each of its changes.
@MainActor
final class LockObserver: ObservableObject {
    let lock: LockModel
    let reducesMotion: () -> Bool
    @Published private(set) var revision = 0

    init(lock: LockModel, reducesMotion: @escaping () -> Bool) {
        self.lock = lock
        self.reducesMotion = reducesMotion
        lock.observe { [weak self] in self?.revision += 1 }
    }
}

/// Spec 10 §12 — "A wrong passcode shakes the field and says so"; Spec 10 §15 — "Reduce Motion ... turns the unlock
/// field's shake into a red outline".
struct ShakeEffect: GeometryEffect {
    var shakes: CGFloat
    var animatableData: CGFloat {
        get { shakes }
        set { shakes = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(shakes * .pi * 4), y: 0))
    }
}

/// A passcode field: secure, shaken on a wrong passcode, outlined red instead under Reduce Motion.
struct PasscodeField: View {
    let label: String
    @SwiftUI.Binding var text: String
    let shakes: Int
    let wrong: Bool
    let reducesMotion: Bool
    var submit: () -> Void = {}

    var body: some View {
        SecureField(label, text: $text)
            .textFieldStyle(.roundedBorder)
            .onSubmit(submit)
            .modifier(ShakeEffect(shakes: reducesMotion ? 0 : CGFloat(shakes)))
            .animation(reducesMotion ? nil : .linear(duration: 0.4), value: shakes)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Palette.ui(Palette.live), lineWidth: reducesMotion && wrong ? 2 : 0))
            .accessibilityLabel(label)
    }
}

/// Spec 10 §12 — the lock's sheets: "The unlock sheet opens with its passcode field focused, from the lock tag or
/// Unlock Station… (⌃⌘L): the field, Unlock, and Forgot Passcode…"; Set or Change Passcode…, which "asks for it twice,
/// and changing one asks for the current one first" (corrected 2026-11-29); and what the app says after an
/// administrator removed a forgotten passcode. A simple panel, so SwiftUI (Spec 10 §1).
struct LockSheetView: View {
    @ObservedObject var observer: LockObserver
    @State private var passcode = ""
    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""
    @FocusState private var focus: Field?

    enum Field: Hashable { case passcode, current, new }

    private var lock: LockModel { observer.lock }
    private var wrong: Bool {
        switch lock.problem {
        case .wrongPasscode?, .wrongCurrent?, .tooMany?: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch lock.sheet {
            case .unlock?: unlock
            case .passcode(let sheet)?: passcodeSheet(sheet)
            case .reset?: reset
            case nil: EmptyView()
            }
        }
        .padding(22)
        .frame(width: 420, alignment: .leading)
        // Spec 10 §4 — the approved palette: a panel's fill, as Settings draws its pages.
        .background(Palette.ui(Palette.panel))
        .environment(\.colorScheme, .dark)
        .onAppear { DispatchQueue.main.async { focus = lock.sheet == .unlock ? .passcode : (lock.passcodeIsSet == true ? .current : .new) } }
    }

    @ViewBuilder private var unlock: some View {
        Text(Strings.text(.lockUnlockTitle)).font(AppFonts.ui(.title, .semibold))
        PasscodeField(label: Strings.text(.lockPasscodeField), text: $passcode, shakes: lock.shakes, wrong: wrong,
                      reducesMotion: observer.reducesMotion(), submit: send)
            .focused($focus, equals: .passcode)
        problemLine
        HStack {
            Button(Strings.text(.settingsForgotPasscode)) { lock.forgot() }
                .disabled(lock.cannotForget != nil)
            Spacer()
            Button(Strings.text(.cancel)) { lock.close() }.keyboardShortcut(.cancelAction)
            Button(Strings.text(.lockUnlock), action: send)
                .keyboardShortcut(.defaultAction)
                .disabled(passcode.isEmpty || lock.isWaiting || lock.isSending)
        }
    }

    private func send() {
        guard !passcode.isEmpty, !lock.isWaiting else { return }
        let typed = passcode
        passcode = ""
        lock.unlock(typed)
    }

    @ViewBuilder private func passcodeSheet(_ sheet: LockModel.PasscodeSheet) -> some View {
        Text(Strings.text(sheet.asksCurrent ? .lockChangeTitle : .lockSetTitle)).font(AppFonts.ui(.title, .semibold))
        if sheet.thenLock { Text(Strings.text(.lockThenLock)).foregroundColor(Palette.ui(Palette.dimText)) }
        if sheet.asksCurrent {
            PasscodeField(label: Strings.text(.lockCurrent), text: $current, shakes: lock.shakes, wrong: wrong, reducesMotion: observer.reducesMotion())
                .focused($focus, equals: .current)
        }
        PasscodeField(label: Strings.text(.lockNew), text: $new, shakes: 0, wrong: false, reducesMotion: true)
            .focused($focus, equals: .new)
        PasscodeField(label: Strings.text(.lockConfirm), text: $confirm, shakes: 0, wrong: false, reducesMotion: true) { save(sheet) }
        problemLine
        HStack {
            Spacer()
            Button(Strings.text(.cancel)) { lock.close() }.keyboardShortcut(.cancelAction)
            Button(Strings.text(sheet.thenLock ? .lockSaveAndLock : .lockSave)) { save(sheet) }
                .keyboardShortcut(.defaultAction)
                .disabled(new.isEmpty || lock.isSending)
        }
    }

    private func save(_ sheet: LockModel.PasscodeSheet) {
        lock.setPasscode(current: sheet.asksCurrent ? current : nil, new: new, confirm: confirm)
        current = ""
    }

    @ViewBuilder private var reset: some View {
        Text(Strings.text(.lockResetTitle)).font(AppFonts.ui(.title, .semibold))
        Text(LockWording.resetDone).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button(Strings.text(.ok)) { lock.close() }.keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var problemLine: some View {
        if let words = lock.problemWords {
            Text(words).font(AppFonts.ui(.secondary)).foregroundColor(Palette.ui(Palette.live)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Spec 10 §11 — "Unlock with its passcode field at the top while the lock is on": the same as the sheet's, on the
/// Roles and lock page.
struct InlineUnlock: View {
    @ObservedObject var observer: LockObserver
    @State private var passcode = ""

    private var lock: LockModel { observer.lock }

    var body: some View {
        HStack(spacing: 6) {
            PasscodeField(label: Strings.text(.lockPasscodeField), text: $passcode, shakes: lock.shakes,
                          wrong: lock.problem == .wrongPasscode || lock.problem == .tooMany, reducesMotion: observer.reducesMotion(), submit: send)
                .frame(width: 220)
            Button(Strings.text(.lockUnlock), action: send)
                .disabled(passcode.isEmpty || lock.isWaiting || lock.isSending || lock.cannotUseStation != nil)
        }
    }

    private func send() {
        guard !passcode.isEmpty, !lock.isWaiting else { return }
        let typed = passcode
        passcode = ""
        lock.unlock(typed)
    }
}

/// Spec 10 §4 — "every confirmation ... is a sheet on the main window": the lock's sheets there, shown while the lock
/// model has one open for the window and closed when it has none.
@MainActor
final class LockSheetPresenter {
    private let lock: LockModel
    private let observer: LockObserver
    private weak var parent: NSWindow?
    private var sheet: NSWindow?

    init(lock: LockModel, parent: NSWindow, reducesMotion: @escaping () -> Bool) {
        self.lock = lock
        self.parent = parent
        observer = LockObserver(lock: lock, reducesMotion: reducesMotion)
        lock.observe { [weak self] in self?.follow() }
    }

    /// Whether a lock sheet is up on the main window: for a test, which can't see an attached sheet offscreen.
    var isPresenting: Bool { sheet != nil }

    private func follow() {
        let wanted = lock.sheet != nil && lock.host == .window
        if wanted, sheet == nil, let parent {
            let window = NSWindow(contentViewController: NSHostingController(rootView: LockSheetView(observer: observer)))
            window.styleMask = [.titled]
            window.appearance = NSAppearance(named: .darkAqua)
            sheet = window
            parent.beginSheet(window)
        } else if !wanted, let window = sheet {
            sheet = nil
            parent?.endSheet(window)
        }
    }
}

/// Spec 10 §12 — "Forgot Passcode… asks macOS for an administrator's name and password (Authorization Services, the
/// `system.privilege.admin` right)". macOS's own dialog, asked for off the main thread so the window keeps drawing and
/// ⇧⎋ keeps working; the authorization is kept until the engine has checked it, then let go.
@MainActor
final class SystemAdminAuthorizer: AdminAuthorizer {
    nonisolated static let right = "system.privilege.admin"

    /// An authorization, handed from the thread that made it to the main thread and back to be freed.
    private final class Held: @unchecked Sendable {
        let reference: AuthorizationRef
        init(_ reference: AuthorizationRef) { self.reference = reference }
    }

    func authorize(_ done: @escaping @MainActor (AdminAuthorization, @escaping @MainActor () -> Void) -> Void) {
        let prompt = Strings.text(.lockAuthorizePrompt)
        DispatchQueue.global(qos: .userInitiated).async {
            var made: AuthorizationRef?
            guard AuthorizationCreate(nil, nil, [], &made) == errAuthorizationSuccess, let reference = made else {
                DispatchQueue.main.async { MainActor.assumeIsolated { done(.failed) {} } }
                return
            }
            let status = Self.right.withCString { name -> OSStatus in
                var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
                return withUnsafeMutablePointer(to: &item) { items -> OSStatus in
                    var rights = AuthorizationRights(count: 1, items: items)
                    return "prompt".withCString { key -> OSStatus in
                        prompt.withCString { words -> OSStatus in
                            var shown = AuthorizationItem(name: key, valueLength: strlen(words), value: UnsafeMutableRawPointer(mutating: words), flags: 0)
                            return withUnsafeMutablePointer(to: &shown) { environmentItems -> OSStatus in
                                var environment = AuthorizationEnvironment(count: 1, items: environmentItems)
                                return AuthorizationCopyRights(reference, &rights, &environment, [.interactionAllowed, .extendRights, .preAuthorize], nil)
                            }
                        }
                    }
                }
            }
            let held = Held(reference)
            guard status == errAuthorizationSuccess else {
                AuthorizationFree(reference, [])
                let answer: AdminAuthorization = status == errAuthorizationCanceled ? .cancelled : .failed
                DispatchQueue.main.async { MainActor.assumeIsolated { done(answer) {} } }
                return
            }
            var form = AuthorizationExternalForm()
            guard AuthorizationMakeExternalForm(reference, &form) == errAuthorizationSuccess else {
                AuthorizationFree(reference, [])
                DispatchQueue.main.async { MainActor.assumeIsolated { done(.failed) {} } }
                return
            }
            let data = withUnsafeBytes(of: &form) { Data($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    done(.granted(data)) { AuthorizationFree(held.reference, []) }
                }
            }
        }
    }
}
