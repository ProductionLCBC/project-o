// OEngine — Spec 4 §6 as corrected 2026-11-30, Seeking: a reader opened at the position beside the one playing, and
// the cut to it at its first frame.

import Foundation
import OCore

extension ControlLoop {
    /// Spec 4 §6 as corrected 2026-11-30, Seeking — the `seek` effect (Spec 3 §6): "A position past the end is held a
    /// millisecond short of the out-point, so a seek never ends the item". A missing instance or a still has no
    /// playhead (Spec 3 §4); the projection gives them no effect, and the engine looks again here.
    func seek(channel: Int, positionMs: Double, frame: Int64) {
        // Spec 8 §6 (plan) — a parked item's "file opens only when the park ends": no reader for a seek either.
        guard let rt = model.channels[channel], case .media(let m) = rt.live, !m.missing, !m.isStill, !m.parkedOpen else { return }
        let offset = m.outMs.isFinite ? min(max(0, positionMs), max(0, m.outMs - m.inMs - 1)) : max(0, positionMs)
        // A stopped instance shows its poster until the frame sought.
        beginSeek(channel: channel, targetMs: m.inMs + offset, holdsPoster: m.transport == .stopped, frame: frame)
    }

    /// Opens the reader at `targetMs` (media time) beside the one playing; a seek already waiting is replaced, its
    /// reader released. False when no reader could be opened.
    @discardableResult
    func beginSeek(channel: Int, targetMs: Double, holdsPoster: Bool, frame: Int64) -> Bool {
        guard var rt = model.channels[channel], case .media(var m) = rt.live, let entry = m.entry,
              let url = mediaURL(for: m.ref) else { return false }
        let heldMs = m.pendingSeek?.heldMs ?? sourceTime(m, at: frame)
        let poster = holdsPoster || (m.pendingSeek?.holdsPoster ?? false)
        dropPendingSeek(of: &m, frame: frame)
        guard let handle = allocateHandle() else {
            log.error("no free instance slot for a seek of \(m.ref) on channel \(channel)")
            rt.live = .media(m)
            model.channels[channel] = rt
            return false
        }
        let request = SourceRequest(url: url, entry: entry, inMs: m.inMs, outMs: m.outMs.isFinite ? m.outMs : nil,
                                    loop: m.endBehavior == .loop, handle: handle, startMs: targetMs)
        let source = sourceFactory.open(request)
        sources.install(source, at: handle)
        m.pendingSeek = PendingSeek(source: source, handle: handle, targetMs: targetMs, holdsPoster: poster, heldMs: heldMs)
        // The sound stops with the picture while the reader pre-rolls, and comes back from the position.
        if let attachment = m.audio { audio?.setPlaying(false, for: attachment) }
        rt.live = .media(m)
        model.channels[channel] = rt
        return true
    }

    /// A waiting seek's reader released, with the instance or when another seek replaces it.
    func dropPendingSeek(of m: inout MediaRuntime, frame: Int64) {
        guard let pending = m.pendingSeek else { return }
        pending.source.release()
        pendingSourceRemovals.append((pending.handle, frame))
        m.pendingSeek = nil
    }

    /// Spec 4 §6 as corrected 2026-11-30, Seeking — "then cuts to it, its media clock anchored at the position and its
    /// sound attached there, ramped in as a moved sound is". An instance that hadn't shown a frame yet takes the new
    /// reader as its own and starts as a cold write does, from the position.
    func completeSeek(_ m: inout MediaRuntime, channel: Int, frame: Int64) {
        guard let pending = m.pendingSeek, pending.source.isReady else { return }
        if let old = m.source {
            old.release()
            pendingSourceRemovals.append((m.handle, frame))
        }
        m.pendingSeek = nil
        m.source = pending.source
        m.handle = pending.handle
        m.startMs = pending.targetMs
        m.layout = pending.source.layout
        m.size = pending.source.size.pixelCount > 0 ? pending.source.size : m.size
        m.matrix = (m.size.width <= 720 && m.size.height <= 576) ? .bt601 : .bt709
        m.range = pending.source.layout.isYCbCr ? .limited : .full
        m.clearIssued = false
        if m.ready {
            m.clock = MediaClock(anchorFrame: frame, anchorMs: pending.targetMs, playing: m.transport == .playing)
        }
        if m.audio != nil || m.audioDecoder != nil || m.entry?.hasAudio == true {
            attachAudio(to: &m, channel: channel, atMs: pending.targetMs)
        }
    }

    /// Spec 4 §6 as corrected 2026-11-30, Loops — "the media time it is read at keeps rising" across a loop's passes,
    /// as the queue's frames do; `mediaTime` is the position, which wraps. Without a loop the two are the same.
    func sourceTime(_ m: MediaRuntime, at frame: Int64) -> Double {
        guard m.ready, m.transport != .stopped, !m.isStill else { return m.inMs }
        let raw = rawMediaTime(m, at: frame)
        guard m.outMs.isFinite else { return raw }
        return m.loops ? raw : min(raw, m.outMs)
    }

    /// Spec 4 §2 — the instance's clock, or its sound's when it has one: unwrapped.
    func rawMediaTime(_ m: MediaRuntime, at frame: Int64) -> Double {
        if let audio, let attachment = m.audio {
            // Spec 4 §2 — "A/V sync is anchored to the audio device clock"; Spec 4 §11 — a negative sync offset
            // "delays video ... by advancing the instance's media time reference".
            return audio.mediaTimeMs(of: attachment) + Double(min(0, m.syncOffsetMs))
        }
        return m.clock.mediaTime(at: frame, millisecondsPerTick: pacing.millisecondsPerTick)
    }
}
