// OEngine — Spec 10 §12, the administrator's authorization behind a seam.

import Foundation

/// Spec 10 §12 — "Forgot Passcode… asks macOS for an administrator's name and
/// password (Authorization Services, the `system.privilege.admin` right) and
/// sends the authorization to the engine, which checks it before removing the
/// passcode." Spec 4 §14 — a system service behind a seam:
/// `SystemAdministratorCheck` is the real one, `FakeAdministratorCheck` the
/// harness's.
public protocol AdministratorCheck: Sendable {
    /// Whether this authorization, in its external form, holds the
    /// administrator's right now. It never asks anyone: the app asked.
    func holdsAdministratorRight(_ externalForm: Data) -> Bool
}
