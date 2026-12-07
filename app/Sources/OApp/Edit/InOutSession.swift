// OApp — Spec 11 §4 as corrected 2026-12-07 (Area 26), "Frames from the engine": the media inspector's value and the
// pictures `render` draws for it, one request out at a time.

import Foundation
import OCore

/// Spec 11 §4 as corrected 2026-12-07 (Area 26) — "Frames from the engine: `render` (§3) with `subject.kind` `grade`,
/// `grade` null and `atMs`, on the canvas `trim`, at the picture's width in pixels ... One request is out at a time:
/// while it is, the newest head position waits and goes when it comes back, so a drag queues nothing and the decoder is
/// spared during a show; an answer for an older position than the one shown is dropped. The app decodes nothing
/// (G-43)." The picture shown is the last answered, so it never blanks; a frame's times apply only where the head still
/// stands. The same in show mode's Defaults… and in edit mode.
@MainActor
public final class InOutSession {
    /// "on the canvas `trim`".
    public static let canvas = "trim"

    public private(set) var inspector: InOutInspector
    /// The last picture the engine drew for it; nil until the first comes (the pool tile stands in).
    public private(set) var picture: PreviewPicture?
    /// Called after every change: the view draws again.
    public var onChange: (() -> Void)?

    private weak var model: ShowModel?
    private var pixels: Int
    private var ref: String
    /// Whether a request is out, and whether a newer position waits for it.
    private var isOut = false
    private var waits = false
    /// The time the last request asked at; nil for a still.
    private var lastAsked: Int??
    /// Bumped when another item is picked, so the last item's answer is dropped.
    private var generation = 0

    public init(inspector: InOutInspector, model: ShowModel, pixels: Int) {
        self.inspector = inspector
        self.model = model
        self.pixels = min(1920, max(160, pixels))
        ref = inspector.media.ref
    }

    /// Asks for the first picture.
    public func start() {
        ask()
    }

    /// The picture's width in pixels, as the view is laid out: asked for again when it changes.
    public func setPixels(_ value: Int) {
        let value = min(1920, max(160, value))
        guard value != pixels else { return }
        pixels = value
        lastAsked = nil
        if inspector.kind != .audio { picture = nil }
        ask()
    }

    /// Changes the value: a head that moved asks for its frame. Hands back what the change was refused for.
    @discardableResult
    public func change(_ edit: (inout InOutInspector) -> InOutInspector.Refusal?) -> InOutInspector.Refusal? {
        let head = inspector.headMs
        let refusal = edit(&inspector)
        if inspector.headMs != head { ask() }
        onChange?()
        return refusal
    }

    /// Another item for the write: "another item picked starting without the last one's trim".
    public func pick(_ entry: MediaEntry) {
        inspector = inspector.picking(entry: entry)
        ref = entry.id
        generation += 1
        picture = nil
        lastAsked = nil
        isOut = false
        waits = false
        ask()
        onChange?()
    }

    private func ask() {
        guard let model, inspector.asksPicture else { return }
        let at = inspector.askAtMs
        // A still is asked for once.
        if inspector.kind == .still, lastAsked != nil { return }
        if isOut {
            waits = true
            return
        }
        if let lastAsked, lastAsked == at, picture != nil { return }
        var subject: [String: JSONValue] = ["kind": .string("grade"), "grade": .null, "media": .string(ref)]
        if let at { subject["atMs"] = .number(Double(at)) }
        isOut = true
        lastAsked = .some(at)
        let asked = generation
        model.ask(.query("render", ["canvas": .string(Self.canvas), "subject": .object(subject), "width": .number(Double(pixels))])) { [weak self] answer in
            self?.answered(answer, at: at, generation: asked)
        }
    }

    private func answered(_ answer: [String: JSONValue]?, at: Int?, generation asked: Int) {
        guard asked == generation else { return }
        isOut = false
        if let answer, answer["superseded"] != .bool(true), let file = answer["file"]?.stringValue {
            picture = PreviewPicture(file: file, width: answer["width"]?.intValue, height: answer["height"]?.intValue,
                                     isMissing: answer["missing"] == .bool(true))
            if let at {
                inspector.answered(atMs: at, frameMs: answer["frameMs"]?.doubleValue, nextFrameMs: answer["nextFrameMs"]?.doubleValue,
                                   poster: answer["poster"] == .bool(true))
            }
        }
        if waits {
            waits = false
            if inspector.askAtMs != at { ask() }
        }
        onChange?()
    }
}
