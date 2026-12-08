// OApp — Spec 11 §4 as corrected 2026-12-07 (Area 26): the media inspector as a value — its frames, its points, its
// checks and the edit it makes, for a cue's media write and for an item's defaults (Spec 10 §6).

import Foundation
import OCore

/// Spec 11 §4, "Frames" — "a video's frame k starting at k × den/num seconds of its `fps` (Spec 1 §7)". A boundary "is
/// stored as its time rounded down to the millisecond, which starts or ends a write on the frame meant (Spec 4 §6,
/// Trims)", and frame k is "asked for at its start rounded up", where `render` shows k.
public struct FrameGrid: Equatable, Sendable {
    public let rate: FrameRate

    public init(rate: FrameRate) {
        self.rate = rate
    }

    private var perMs: Double { Double(rate.num) / (1000 * Double(max(1, rate.den))) }

    /// Where frame k starts, in milliseconds with their fraction.
    public func start(_ k: Int) -> Double { Double(k) / perMs }
    /// The frame showing at a time: the last to start at or before it.
    public func showing(at ms: Double) -> Int { Int((ms * perMs + 1e-9).rounded(.down)) }
    /// The first frame that starts at or after a time: where a write with that in-point starts.
    public func firstAtOrAfter(_ ms: Double) -> Int { Int((ms * perMs - 1e-9).rounded(.up)) }
    /// The boundary nearest a time.
    public func nearest(_ ms: Double) -> Int { Int((ms * perMs).rounded()) }
    /// Frame k's start as stored: rounded down to the millisecond.
    public func stored(_ k: Int) -> Int { Int((start(k) + 1e-6).rounded(.down)) }
    /// Where frame k is asked for: its start rounded up.
    public func askAt(_ k: Int) -> Int { Int((start(k) - 1e-6).rounded(.up)) }
    /// How many frames an item of this length holds.
    public func count(lengthMs: Int) -> Int { max(1, Int((Double(lengthMs) * perMs).rounded())) }
}

/// Spec 11 §4 as corrected 2026-12-07 (G-98) — "a point as a clock to the hundredth ("0:12.38") ..., seconds or
/// minutes and seconds ("12.5", "0:12.50"), with the Mac's decimal mark".
public enum TrimClock {
    public static func text(ms: Int) -> String {
        let hundredths = Int((Double(max(0, ms)) / 10).rounded())
        let minutes = hundredths / 6000, rest = hundredths % 6000
        return String(format: "%ld:%02ld%@%02ld", minutes, rest / 100, decimalMark, rest % 100)
    }

    /// The Mac's decimal mark, as the fields show and take it.
    static var decimalMark: String { Locale.current.decimalSeparator ?? "." }

    /// A typed time in milliseconds; nil when it isn't one. "." and the Mac's mark both read as the decimal mark.
    public static func ms(_ typed: String) -> Int? {
        var text = typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: decimalMark, with: ".")
        text = text.replacingOccurrences(of: ",", with: ".")
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        func seconds(_ part: Substring) -> Double? {
            guard !part.isEmpty, part.allSatisfy({ $0.isNumber || $0 == "." }), part.filter({ $0 == "." }).count <= 1, let value = Double(part) else { return nil }
            return value
        }
        switch parts.count {
        case 1:
            return seconds(parts[0]).map { Int(($0 * 1000).rounded()) }
        case 2:
            guard parts[0].allSatisfy(\.isNumber), let minutes = Int(parts[0]), let secs = seconds(parts[1]), secs < 60 else { return nil }
            return Int(((Double(minutes) * 60 + secs) * 1000).rounded())
        default:
            return nil
        }
    }
}

/// Spec 11 §4 as corrected 2026-12-07 (Area 26) — "The media inspector ... One view, in the content popover for a
/// cue's media write and in Defaults… for an item's own defaults (Spec 10 §6), in either mode. Its points are the
/// write's overrides, or the item's defaults; the points in force are each override, else the item's default, else the
/// item's start or end."
public struct InOutInspector: Equatable, Sendable {
    public enum Purpose: Equatable, Sendable {
        /// A cue's media write: its points are overrides.
        case write
        /// An item's own defaults.
        case defaults
    }

    public enum Kind: Equatable, Sendable {
        case video, audio, still
    }

    public enum Point: Equatable, Sendable {
        case `in`, out
    }

    /// "What it checks" — why a point, a typed time or a Save is refused in place.
    public enum Refusal: Equatable, Sendable {
        /// In would be at or after Out, the Out in force given.
        case inAtOrAfterOut(Int)
        /// Out would be at or before In, the In in force given.
        case outAtOrBeforeIn(Int)
        /// Past the item's end, its length given.
        case pastEnd(Int)
        /// What was typed isn't a time.
        case notATime
        /// "A still has no in or out" (G-104).
        case still
        /// Spec 8 §5 — "only a video has one" (a thumbnail frame).
        case notVideo
    }

    /// Spec 11 §3 as corrected 2026-12-07 (G-106) — where the frame `render` drew starts and where the next one starts.
    public struct Span: Equatable, Sendable {
        public var startMs: Double
        public var nextMs: Double?
    }

    public let purpose: Purpose
    public let kind: Kind
    public let lengthMs: Int?
    public let grid: FrameGrid?
    /// The item's defaults: what a write's points fall back to.
    public let itemDefaults: MediaDefaults
    /// The write as it came, for what the inspector doesn't show (gain, sync offset, what it doesn't know).
    private let original: MediaContent
    /// The write's override, or the item's default.
    public private(set) var inMs: Int?
    public private(set) var outMs: Int?
    public var loop: Bool
    /// Where the head stands: the time `render` is asked at.
    public private(set) var headMs: Int
    /// What `render` said of the frame at `headMs`, once it has.
    public private(set) var frame: Span?
    /// "Where the poster stood in for a frame that couldn't be decoded".
    public private(set) var posterStoodIn = false
    /// Spec 11 §4 as corrected 2026-12-08 (G-108 to G-114) — "the item's thumbnail frame wherever it is set", in
    /// Defaults… and in a cue's content popover alike; nil for the poster's frame.
    public private(set) var thumbnailMs: Int?

    /// A cue's media write on `entry`'s item, with the item's own thumbnail frame (G-114).
    public init(write media: MediaContent, entry: MediaEntry) {
        purpose = .write
        original = media
        inMs = media.inMs
        outMs = media.outMs
        loop = media.loop
        thumbnailMs = entry.defaults.thumbnailMs
        (kind, lengthMs, grid, itemDefaults, headMs) = Self.item(entry)
        headMs = startHead()
    }

    /// An item's own defaults.
    public init(defaults entry: MediaEntry) {
        purpose = .defaults
        original = MediaContent(ref: entry.id)
        inMs = entry.defaults.trimInMs
        outMs = entry.defaults.trimOutMs
        loop = entry.defaults.loop
        thumbnailMs = entry.defaults.thumbnailMs
        (kind, lengthMs, grid, itemDefaults, headMs) = Self.item(entry)
        headMs = startHead()
    }

    private static func item(_ entry: MediaEntry) -> (Kind, Int?, FrameGrid?, MediaDefaults, Int) {
        let kind: Kind
        switch entry.kind {
        case .video: kind = .video
        case .audio, .audioSet: kind = .audio
        default: kind = .still
        }
        let length = kind == .still ? nil : entry.durationMs.flatMap { $0 > 0 ? $0 : nil }
        let grid = kind == .video ? entry.fps.flatMap { $0.num > 0 && $0.den > 0 ? FrameGrid(rate: $0) : nil } : nil
        return (kind, length, grid, entry.defaults, 0)
    }

    /// The head starts on the first frame shown.
    private func startHead() -> Int {
        guard let grid else { return inForce }
        return grid.askAt(min(grid.firstAtOrAfter(Double(inForce)), lastFrame))
    }

    /// Another item picked for the write: "another item picked starting without the last one's trim".
    public func picking(entry: MediaEntry) -> InOutInspector {
        InOutInspector(write: MediaContent(ref: entry.id), entry: entry)
    }

    // MARK: - What it shows

    /// Whether the item has a length: its scrubber, its head and its points' bound.
    public var hasLength: Bool { lengthMs != nil }
    /// Whether it has points at all: not a still.
    public var isTimed: Bool { kind != .still }
    /// The fallback a write's point takes, else nil.
    public func fallback(_ point: Point) -> Int? {
        guard purpose == .write else { return nil }
        return point == .in ? itemDefaults.trimInMs : itemDefaults.trimOutMs
    }
    public var inForce: Int { inMs ?? fallback(.in) ?? 0 }
    public var outForce: Int { outMs ?? fallback(.out) ?? lengthMs ?? Int.max }
    /// "The trimmed length beside them".
    public var lengthBetween: Int { max(0, outForce - inForce) }
    /// "On a write an empty field is no override, its placeholder what the write falls back to; on an item an empty
    /// field is no default, its placeholder the start or the end."
    public func placeholder(_ point: Point) -> String {
        if point == .in { return TrimClock.text(ms: fallback(.in) ?? 0) }
        return (fallback(.out) ?? lengthMs).map { TrimClock.text(ms: $0) } ?? ""
    }
    /// "Loop ... on an item that loops by default it shows checked and disabled" (G-105).
    public var loopsByDefault: Bool { purpose == .write && itemDefaults.loop }
    public var showsLoop: Bool { loop || loopsByDefault }
    /// "A pair a later edit of the item's defaults broke opens with both fields outlined in red".
    public var isBroken: Bool { saveRefusal != nil }
    /// "The points in force keep 0 ≤ In < Out ≤ the item's length".
    public var saveRefusal: Refusal? {
        guard isTimed else { return nil }
        if let lengthMs, outForce > lengthMs { return .pastEnd(lengthMs) }
        return inForce >= outForce ? .inAtOrAfterOut(outForce) : nil
    }

    /// The time shown for the head: the frame's start, as the engine said or as the nominal grid has it.
    public var shownMs: Double {
        if let frame { return frame.startMs }
        if let grid { return grid.start(grid.showing(at: Double(headMs))) }
        return Double(headMs)
    }

    /// Spec 11 §4, "Frames from the engine" — the time a video's picture is asked at; nil for audio and a still.
    public var askAtMs: Int? { kind == .video && hasLength ? headMs : nil }
    /// Whether it shows a picture from the engine: a video's frame, a still once; not audio.
    public var asksPicture: Bool { kind != .audio }

    private var lastFrame: Int { grid.map { g in g.count(lengthMs: lengthMs ?? 0) - 1 } ?? 0 }

    // MARK: - The head

    /// "A click or a drag moves the head, which stands on frames".
    public mutating func moveHead(to ms: Double) {
        let head: Int
        if let grid, hasLength {
            head = grid.askAt(min(max(0, grid.showing(at: ms)), lastFrame))
        } else {
            head = min(max(0, Int(ms.rounded())), lengthMs ?? Int.max)
        }
        setHead(head)
    }

    private mutating func setHead(_ ms: Int) {
        guard ms != headMs else { return }
        headMs = ms
        frame = nil
        posterStoodIn = false
    }

    /// "← and → (with ⌥ too) move the head a frame": from the engine's frame when it has said, else the nominal grid;
    /// "with no frame rate ... the arrows stepping a hundredth of a second" (G-93).
    public mutating func step(frames n: Int) {
        guard isTimed, hasLength, n != 0 else { return }
        if let frame {
            if n > 0 {
                guard let next = frame.nextMs else { return }
                setHead(min(Int((next - 1e-6).rounded(.up)), (lengthMs ?? 1) - 1))
            } else {
                setHead(max(0, Int((frame.startMs - 1e-6).rounded(.up)) - 1))
            }
            if abs(n) > 1 { step(frames: n > 0 ? n - 1 : n + 1) }
            return
        }
        if let grid {
            setHead(grid.askAt(min(max(0, grid.showing(at: Double(headMs)) + n), lastFrame)))
        } else {
            setHead(min(max(0, headMs + 10 * n), lengthMs ?? Int.max))
        }
    }

    /// "⇧← and ⇧→ a second".
    public mutating func step(seconds n: Int) {
        guard isTimed, hasLength else { return }
        moveHead(to: shownMs + Double(1000 * n))
    }

    /// The engine's answer for a picture asked at `atMs`: its frame's times, when the head still stands there.
    public mutating func answered(atMs: Int, frameMs: Double?, nextFrameMs: Double?, poster: Bool) {
        guard atMs == headMs else { return }
        posterStoodIn = poster
        frame = frameMs.map { Span(startMs: $0, nextMs: nextFrameMs) }
    }

    // MARK: - The points

    /// "Set In makes the frame at the head the first shown".
    public mutating func setIn() -> Refusal? {
        guard isTimed else { return .still }
        let ms: Int
        if let frame { ms = Int((frame.startMs + 1e-6).rounded(.down)) } else if let grid { ms = grid.stored(grid.showing(at: Double(headMs))) } else { ms = headMs }
        return store(.in, max(0, ms))
    }

    /// "... and Set Out the last shown, as an editor's Mark Out does".
    public mutating func setOut() -> Refusal? {
        guard isTimed else { return .still }
        let ms: Int
        if let frame {
            ms = frame.nextMs.map { Int(($0 + 1e-6).rounded(.down)) } ?? (lengthMs ?? headMs)
        } else if let grid {
            ms = grid.stored(grid.showing(at: Double(headMs)) + 1)
        } else {
            ms = headMs
        }
        return store(.out, lengthMs.map { min($0, ms) } ?? ms)
    }

    /// "⌥I and ⌥O clear them": a write falls back to the item's default, an item's default goes.
    public mutating func clear(_ point: Point) {
        if point == .in { inMs = nil } else { outMs = nil }
    }

    /// "A typed time goes to the nearest frame boundary, so a time shown and typed back means the same frame, and a
    /// value left as it was isn't written again"; empty is no override, or no default.
    public mutating func type(_ point: Point, _ typed: String) -> Refusal? {
        guard isTimed else { return .still }
        let text = typed.trimmingCharacters(in: .whitespaces)
        let own = point == .in ? inMs : outMs
        if let own, TrimClock.text(ms: own) == text { return nil }
        if text.isEmpty {
            clear(point)
            return nil
        }
        guard let ms = TrimClock.ms(text) else { return .notATime }
        if let lengthMs, ms > lengthMs { return .pastEnd(lengthMs) }
        let snapped = grid.map { grid in min(lengthMs ?? Int.max, grid.stored(grid.nearest(Double(ms)))) } ?? ms
        return store(point, snapped)
    }

    /// "a drag on a handle moves its point, the head following so the frame it makes first or last shows; a handle
    /// stops a frame short of the other."
    public mutating func drag(_ point: Point, to ms: Double) {
        guard isTimed, let lengthMs else { return }
        if let grid {
            let count = grid.count(lengthMs: lengthMs)
            if point == .in {
                let k = min(max(0, grid.nearest(ms)), grid.firstAtOrAfter(Double(outForce)) - 1)
                inMs = k == 0 && fallback(.in) == nil ? nil : grid.stored(k)
                setHead(grid.askAt(min(k, count - 1)))
            } else {
                let k = max(grid.firstAtOrAfter(Double(inForce)) + 1, min(count, grid.nearest(ms)))
                outMs = k >= count && fallback(.out) == nil ? nil : min(lengthMs, grid.stored(k))
                setHead(grid.askAt(min(k - 1, count - 1)))
            }
        } else if point == .in {
            let value = min(max(0, Int(ms.rounded())), outForce - 10)
            inMs = value == 0 && fallback(.in) == nil ? nil : value
            setHead(value)
        } else {
            let value = max(min(lengthMs, Int(ms.rounded())), inForce + 10)
            outMs = value >= lengthMs && fallback(.out) == nil ? nil : value
            setHead(value)
        }
    }

    /// Checks a point, then stores it: "In at the start, or Out at the end, writes nothing where nothing else is in
    /// force there" (G-96).
    private mutating func store(_ point: Point, _ ms: Int) -> Refusal? {
        if point == .in {
            guard ms < outForce else { return .inAtOrAfterOut(outForce) }
            inMs = ms == 0 && fallback(.in) == nil ? nil : ms
        } else {
            if let lengthMs, ms > lengthMs { return .pastEnd(lengthMs) }
            guard ms > inForce else { return .outAtOrBeforeIn(inForce) }
            let end = lengthMs.map { length in grid.map { min(length, $0.stored($0.count(lengthMs: length))) } ?? length }
            let atEnd = end.map { ms >= $0 } ?? false
            outMs = atEnd && fallback(.out) == nil ? nil : ms
        }
        return nil
    }

    // MARK: - The thumbnail frame (Spec 11 §4 as corrected 2026-12-07 and 2026-12-08, G-108 to G-114)

    /// "Thumbnail, in Defaults… and in the content popover": shown for any item in both, disabled where it can't be set;
    /// Spec 8 §5 — "only a video has one".
    public var takesThumbnail: Bool { kind == .video && hasLength }
    /// "empty for the poster's frame with that time as its placeholder (the item's own in-point, whatever a write's
    /// In)": in Defaults… the In the panel holds, on a write the item's default In.
    public var thumbnailPlaceholder: String { TrimClock.text(ms: (purpose == .defaults ? inMs : itemDefaults.trimInMs) ?? 0) }
    /// Where its mark stands on the scrubber, when it has one.
    public var scrubberThumbnailMs: Int? { takesThumbnail ? thumbnailMs : nil }
    /// Whether the row holds another frame than the item has: what the content popover's Save sends "when the
    /// inspector's Thumbnail row changed" (G-114).
    public var thumbnailChanged: Bool { takesThumbnail && thumbnailMs != itemDefaults.thumbnailMs }

    /// "Set Thumbnail, which makes the frame at the head the item's thumbnail frame ..., stored as that frame's start
    /// rounded down to the millisecond, any frame of the item".
    public mutating func setThumbnail() -> Refusal? {
        guard takesThumbnail else { return .notVideo }
        if let frame { thumbnailMs = Int((frame.startMs + 1e-6).rounded(.down)) } else if let grid {
            thumbnailMs = grid.stored(grid.showing(at: Double(headMs)))
        } else {
            thumbnailMs = headMs
        }
        return nil
    }

    /// "⌥T puts the poster's back".
    public mutating func clearThumbnail() {
        thumbnailMs = nil
    }

    /// A frame the row held before the content popover was drawn again (its kind switched, or the chooser closed on the
    /// same item): already a frame's start, so kept as it is.
    public mutating func keep(thumbnail ms: Int?) {
        guard takesThumbnail else { return }
        thumbnailMs = ms.map { min($0, lengthMs ?? $0) }
    }

    /// The field: a typed time goes to the nearest frame, a time typed back unchanged is kept, empty is the poster's.
    public mutating func type(thumbnail typed: String) -> Refusal? {
        guard takesThumbnail else { return .notVideo }
        let text = typed.trimmingCharacters(in: .whitespaces)
        if let own = thumbnailMs, TrimClock.text(ms: own) == text { return nil }
        if text.isEmpty {
            thumbnailMs = nil
            return nil
        }
        guard let ms = TrimClock.ms(text) else { return .notATime }
        if let lengthMs, ms > lengthMs { return .pastEnd(lengthMs) }
        thumbnailMs = grid.map { grid in min(lengthMs ?? Int.max, grid.stored(grid.nearest(Double(ms)))) } ?? ms
        return nil
    }

    // MARK: - The edit

    /// "Save sends one `edit.cueChannel` with the item and its `in`, `out` and `loop`": the write as it came, its points
    /// and loop as the inspector holds them. "Loop only turns looping on, since a write can't refuse an item's own loop".
    public var media: MediaContent {
        var made = original
        made.inMs = inMs
        made.outMs = outMs
        if !loopsByDefault { made.loop = loop }
        return made
    }

    /// An item's defaults with the inspector's points and loop, everything else as `old` has it.
    public func defaults(from old: MediaDefaults) -> MediaDefaults {
        var made = old
        made.trimInMs = inMs
        made.trimOutMs = outMs
        made.loop = loop
        return thumbnail(on: made)
    }

    /// Spec 11 §4 as corrected 2026-12-08 (G-114) — an item's defaults with the row's thumbnail frame, everything else
    /// as `old` has it: what the content popover's Save sends "as an edit of the item of its own".
    public func thumbnail(on old: MediaDefaults) -> MediaDefaults {
        var made = old
        if takesThumbnail { made.thumbnailMs = thumbnailMs }
        return made
    }
}
