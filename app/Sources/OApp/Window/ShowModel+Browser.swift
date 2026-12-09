// OApp — Spec 11 §4 as corrected 2026-12-08 for Area 29: what the command browser's pickers read, "each offering only
// what exists, its pickers filled from the catalog, the pool and the engine's queries".

import Foundation
import OCore

extension ShowModel {
    /// The browser's context from what the store holds now: the catalog, the pool, the cues of every library list the
    /// app holds (G-201), the live playlist's items, which `item N` counts (Spec 2 §3), and the devices (G-200).
    public var browserContext: BrowserContext {
        let catalog = store.catalog ?? Catalog()
        var context = BrowserContext(catalog: catalog, media: store.media, devices: store.devices)
        for document in store.lists.values where !document.local {
            guard let summary = catalog.list(uuid: document.uuid), summary.named, !summary.local else { continue }
            context.cues[summary.number] = CueChoice.all(document.list)
        }
        if let uuid = store.live.playlist, let playlist = catalog.playlist(uuid: uuid)?.playlist {
            context.items = playlist.items.map { EditForms.itemWords($0, context) }
        }
        return context
    }

    /// Asks the engine what a form waits on, and hands back its answer's fields (nil when it is away or refuses).
    public func ask(_ query: BrowserQuery, context: BrowserContext, then: @escaping @MainActor ([String: JSONValue]?) -> Void) {
        switch query {
        case .list(let number):
            // The list the number fires (Spec 7 §2), as the Cues page reads it: the one the app holds, or asked for.
            guard let summary = context.catalog.lists.first(where: { !$0.local && $0.named && $0.number == number }) else { return then(nil) }
            if let held = store.lists[summary.uuid] { return then(["list": (try? JSONCoding.encode(held.list)) ?? .null]) }
            ask(.query("list", ["listUuid": .string(summary.uuid)]), then: then)
        case .versions(let number):
            ask(.query("versions", ["list": .number(Double(number))]), then: then)
        case .snapshots:
            ask(.query("snapshots", [:]), then: then)
        }
    }
}
