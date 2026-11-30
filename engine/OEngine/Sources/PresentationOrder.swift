// OEngine — Spec 4 §6, the frame queue: decoded frames in presentation order.

import Foundation

/// Spec 4 §6, "The frame queue" — "Each instance decodes ahead into a
/// lock-free queue of 3–4 frames, each tagged with its presentation time ...
/// the channel pass takes the newest frame at or before the instance's media
/// time, releases older ones". The queue's pick reads its frames in the order
/// they were pushed, so they must arrive in presentation order. Long-GOP H.264
/// and HEVC with B-frames store a frame before the frames shown ahead of it,
/// and VideoToolbox hands each frame on as it decodes it, in that stored
/// order (with or without its temporal-processing flag, checked on this Mac
/// 2026-11-30). This puts them back in order on the decode thread.
///
/// A frame is held until nothing still to be read can be shown before it.
/// Decode times rise sample by sample, and each sample is shown no earlier
/// than its decode time less the file's lead: the most any of its samples is
/// shown before its own decode time (zero in Adam's backgrounds; two frames in
/// his message video and in what Apple's encoder writes, whose composition
/// offsets go below zero). The demuxer reads the lead from the file's sample
/// table before the first sample (`DemuxedStream.leadMs`); where it can't, the
/// largest seen so far stands in. So once a sample's decode time, less the
/// lead, reaches a held frame's time, every frame still to come is shown
/// after it, and it is handed on. Without decode times a sample's own time
/// stands in for its decode time, which is right for a file that stores its
/// frames in presentation order.
///
/// Two guards keep the queue in order whatever a file does: no more than
/// `mostHeld` frames are held (the earliest goes on), and a frame earlier than
/// one already handed on is dropped and counted, never pushed out of order.
/// Not used on the render thread; it allocates.
struct PresentationOrder<Frame> {
    /// The most frames H.264 and HEVC can hold back: a decoded picture buffer of sixteen.
    static var mostHeld: Int { 16 }

    private var held: [(ms: Double, frame: Frame)] = []
    /// The most any sample so far was shown ahead of its decode time, in milliseconds.
    private(set) var leadMs: Double = 0
    /// The latest sample's decode time.
    private var decodedThroughMs = -Double.infinity
    private var lastHandedOnMs = -Double.infinity
    /// Frames dropped because a frame shown after them had already gone on.
    private(set) var dropped = 0

    var heldCount: Int { held.count }

    /// `leadMs`: the file's lead as its sample table gives it, or zero when unknown.
    init(leadMs: Double = 0) {
        self.leadMs = max(0, leadMs)
    }

    /// A sample was read: its presentation time and its decode time (nil when the file gives none).
    mutating func read(presentationMs: Double, decodeMs: Double?) {
        let decode = decodeMs ?? presentationMs
        leadMs = max(leadMs, decode - presentationMs)
        decodedThroughMs = max(decodedThroughMs, decode)
    }

    /// Spec 4 §6, Loops — the next pass's reader starts at its in point's
    /// keyframe: its decode times start again, and what the last reader read
    /// says nothing about it. Call after draining the last reader's frames.
    mutating func newReader() {
        decodedThroughMs = -Double.infinity
    }

    /// Whether every sample still to be read is shown at or after `ms`: the
    /// reader can stop there (an out point) and lose nothing before it.
    func nothingStillToComeBefore(_ ms: Double) -> Bool {
        // Within a microsecond: times are sums of frame durations in floating point.
        decodedThroughMs - leadMs >= ms - 0.001
    }

    /// Hold a decoded frame shown at `ms`. False, and the frame dropped, when a
    /// frame shown after it has already been handed on.
    @discardableResult
    mutating func hold(_ frame: Frame, at ms: Double) -> Bool {
        guard ms > lastHandedOnMs else {
            dropped += 1
            return false
        }
        let index = held.firstIndex { $0.ms > ms } ?? held.count
        held.insert((ms, frame), at: index)
        return true
    }

    /// The earliest held frame, once nothing still to be read can be shown before it.
    mutating func next() -> Frame? {
        guard let first = held.first, nothingStillToComeBefore(first.ms) || held.count > Self.mostHeld else { return nil }
        return handOnFirst()
    }

    /// The earliest held frame, whatever is still to be read: at the end of a
    /// reader, at its out point or the end of its file.
    mutating func drain() -> Frame? {
        held.isEmpty ? nil : handOnFirst()
    }

    private mutating func handOnFirst() -> Frame {
        let first = held.removeFirst()
        lastHandedOnMs = first.ms
        return first.frame
    }
}
