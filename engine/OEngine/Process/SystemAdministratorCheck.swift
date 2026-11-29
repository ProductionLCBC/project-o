// OEngine — Spec 10 §12, the administrator's authorization, checked through Authorization Services.

import Foundation
import Security

/// Spec 10 §12 — "an administrator's authorization, the base64 of its
/// external form", which the engine "checks ... before removing the
/// passcode". The app asked macOS for the `system.privilege.admin` right on
/// its authorization, with the prompt; here the same authorization, made from
/// its external form, is asked for that right again with no interaction
/// allowed, which succeeds only while the credential the app obtained holds
/// (the rule keeps it for 300 seconds). A form that isn't one, or one that
/// holds no such credential, fails, and no prompt ever shows from the engine.
/// A form that passes has its rights destroyed, so it is good for one reset
/// (Area 18 reading).
public struct SystemAdministratorCheck: AdministratorCheck {
    public static let right = "system.privilege.admin"

    public init() {}

    public func holdsAdministratorRight(_ externalForm: Data) -> Bool {
        guard externalForm.count == MemoryLayout<AuthorizationExternalForm>.size else { return false }
        var form = AuthorizationExternalForm()
        withUnsafeMutableBytes(of: &form) { $0.copyBytes(from: externalForm) }
        var made: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&form, &made) == errAuthorizationSuccess, let authorization = made else { return false }
        let holds = Self.right.withCString { name -> Bool in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer -> Bool in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(authorization, &rights, nil, [.extendRights], nil) == errAuthorizationSuccess
            }
        }
        AuthorizationFree(authorization, holds ? [.destroyRights] : [])
        return holds
    }
}
