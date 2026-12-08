# Spec 4: Render pipeline

Oct 25, 2026 · @Adam Granby · Status: accepted 2026-10-25; corrected 2026-11-16 from the Area 19 review (§12, audio devices at launch) , 2026-11-17 on Adam's answer to the Area 13 plan (§15, the gate lifted for Area 13) , 2026-11-18 on his answers to the Area 14 plan (§15, the gate lifted for Area 14; §5, a stack's size at a switch; §8 and §9, a box keeps its previous lines), 2026-11-28 on his answer to the Area 10 plan (§15, the gate lifted for Area 10) and the same day on his word for Area 17 (§15, the gate lifted for Area 17) and his answers to its plan (§2, the tick fixed for a run and a machine with no outputs; §10, the color range on both kinds of sink and a display's render size from its screen's mode), and 2026-11-29 on his answer at Area 17's review (§2, the master clock chosen at launch) and the same day on his word for Area 18 (§15, the gate lifted for Area 18), and 2026-11-30 on his word after his try of the transport (§6, seeking, and a loop's media time read unwrapped) and after his try of a clip with sound (§11, the audio clock read at the frame's time and a sound that can't be read; §12, its row), and 2026-11-22 on his answer to the Area 7 plan (§15, the bench's 6G card), and 2026-12-06 on Adam's answers for Area 24 (§10, a cue's changes-only thumbnail), and 2026-12-07 on his answers for Area 25 (§10, a section's identity and hue left out of a cue's library version), and for Area 26 (§6, the frames a trim starts and ends on; §10, thumbnails draw an item's thumbnail frame), and 2026-12-08 after Adam's try of Area 26 (§10, a thumbnail draws its channels' grades, and a picture written after a thumbnail redraws the lists the app asked for), and 2026-12-08 on Adam's answers for Area 27 (§6, end actions with an offset, a seek past a clear's start, and a live change of the end action; §11, the sound of an end action's clear; §16, its tests) and for Area 28 (§12, the engine opening the app again, and the crash commands) · Consumes ShowState and Effects from Spec 3; defines the engine the spike builds

## 1. Purpose and scope

This spec defines how a ShowState becomes pixels on every output and sound on every audio output, every frame, for hours. It is the engine the spike builds and the part of Project O where mistakes are expensive, so it is written to be conservative where a Sunday depends on it and deliberately open where the future needs room: new content kinds, new transition types, per-glyph text, Hap, NDI, live inputs, a Windows backend.

**In scope:** clocks and pacing; threads; the per-frame plan and its passes; GPU resources; video decode and content sources; the channel pass; text rasterization; the stack pass; output sinks (display, DeckLink, NDI, multiviewer, thumbnails); audio; failure and recovery; measurement; module shape; the spike's pass criteria.

**Out of scope:** the UI that shows any of this; the operator app's own rendering; the slide designer's layer model (its *render* hook is reserved here); timeline and chase (v2).

**The five guarantees**

1. **Every output gets a frame every refresh.** If a new frame is not ready, the previous frame is presented again and a drop is counted. Nothing is ever presented half-rendered, and nothing is ever black unless a cue asked for it.
2. **Decoded video never crosses the CPU.** Frames go from the decoder's IOSurface to a Metal texture and stay on the GPU until a sink that needs CPU bytes (DeckLink, NDI) reads them back asynchronously.
3. **The render thread never waits on anyone.** It takes no locks, allocates nothing, touches no file, and reads state through a single pointer swap. Anything that could block happens on another thread and hands over finished results.
4. **Color is handled once, in one place.** Every source becomes linear-light Rec.709 RGBA16Float, premultiplied, on the way in; every sink encodes on the way out. No pass in between knows about gamma, matrices or ranges.
5. **Everything is measured.** Every frame records its timings and every output records its drops, so the soak rig can prove the first four guarantees rather than assume them.

## 2. Clocks and frame pacing

**One master tick.** The engine runs on a single tick whose rate is the highest output rate on the machine, counting fields for interlaced outputs. With a 4K30 LED wall and 1080i60 sides the tick is 60 Hz; the wall consumes every second tick, the sides consume two ticks per frame (one per field). Every tick increments the frame counter that Spec 3 uses as `frame`, and command groups land on tick boundaries.

**One rate family per machine.** All outputs must share a family: integer (60, 30) or fractional (59.94, 29.97). A machine with a 30 fps output and a 59.94 output cannot be paced from one clock without periodic repeats, so pre-flight reports it as an error for outputs on the master clock and a warning for a display that cannot match the family, since it will drift against it. HDMI and DisplayPort sides should be set to 60p or 59.94p where the processor allows; the interlaced path exists for the ones that cannot.

**Where the tick comes from**

| Machine has | Master clock | Why |
| --- | --- | --- |
| Any DeckLink output with a genlock reference | The DeckLink hardware clock, locked to reference | The whole broadcast chain shares it; output is frame-accurate |
| A DeckLink output, no reference | The DeckLink hardware clock, free-running | Still a hardware clock; displays follow it |
| Display outputs only | The primary output's CADisplayLink | The best clock available without hardware |

**The tick is fixed for a run** (corrected 2026-11-28 on Adam's answers to the Area 17 plan). The engine works out its tick from the outputs at launch and keeps it until it stops. An edit of the outputs between ticks (Spec 5 §2) recomputes the pacing at the running tick: an output whose rate the running tick paces takes effect at once, and an edit that needs another tick (59.94 from 60 or back, 50 Hz, or a rate faster than the tick) is saved, its output keeps running as it was, and the `engine` topic reports a restart waiting (Spec 10 §3), so the edit takes effect at the next start. An edit never leaves the outputs as no tick could pace them: two families, or a rate that doesn't divide the master's, is `badValue` (Spec 5 §6). A machine with no outputs runs at 60 Hz on a timer of its own, with the previews and thumbnails as its only consumers, and starts that way rather than refusing. The master clock is chosen at launch too, by the table above: a DeckLink output added while the engine runs is paced from the clock already running until the next start, and a DeckLink sink remade for an edit takes the card's clock back at the same rate (corrected 2026-11-29 on Adam's answer at Area 17's review).

The render thread's wake-up is a timer disciplined to the master clock: each tick it reads the master's time (DeckLink hardware reference time, or the display link's target timestamp), corrects its phase, and never free-runs for more than one tick without a reference reading. If the master clock disappears (a card unplugged), the engine falls back to the next row in the table within one second and logs it. All engine time is monotonic (mach absolute time); the wall clock is read only to stamp log lines and resolve \[Time\], \[Date\] and \[Service In\], so an NTP adjustment mid-service can never move a frame.

**Decoupled presentation.** The render thread renders; sinks present. Each output owns a ring of three completed frames and presents the newest one on its own cadence (its vsync, or its scheduled DeckLink slot). When the master tick and a display's vsync are not the same clock they drift, which shows up as one repeated or skipped frame every few minutes on that display; this is accepted on display outputs, counted in the metrics, and is the reason SDI, not HDMI, is the frame-accurate path.

**Render only what is due.** A stack pass runs on a tick only if an output that consumes it is due that tick; a channel pass runs if any due stack samples that channel. A 30 fps wall therefore costs 30 channel renders a second, not 60, even on a 60 Hz tick. The preview is a consumer at the preview rate (section 10): a stack no output feeds renders on preview ticks as aux work, with the channels only it samples, and the render thread skips that work first under pressure (section 4). While the operator app holds its Mach channel, the strip's channel pictures are a consumer at the preview rate too: on each preview tick, a channel with pixel content that no stack pass has sampled since the last one runs its channel pass as aux work, at its render size, or at 1920 by 1080 when that is `largest` and no stack holds it (Spec 10 §2). An interlaced output's sink is due on its second field's tick, when both fields exist to weave (section 10).

**Budget.** At 60 Hz the tick is 16.7 ms. Targets: CPU encode under 2 ms, GPU time under 8 ms (half the tick), present at the next vsync. Glass to glass is then about three frames on a display and three to four on SDI (two scheduled ahead). The soak rig fails a build whose p99 GPU time exceeds the budget.

**Media time** is not the tick. A/V sync is anchored to the audio device clock (section 11); the video pass picks, for each playing instance, the decoded frame whose presentation time is the latest at or before the instance's media time. Instances without audio run a media clock derived from the tick so they stay deterministic.

## 3. Threads and queues

| Thread | Priority | Owns | Hands over |
| --- | --- | --- | --- |
| Control | user-interactive | The live ShowState, the command queue, the projection, timers, OSC and API I/O | A new immutable ShowState plus the frame plan for the next tick, via one atomic pointer swap |
| Render | real-time (time-constraint policy) | Encoding GPU work for one tick: channel passes, stack passes, sink conversions | Completed frames into each sink's ring; metrics into the black box ring |
| Decode, one per playing instance | user-initiated | A VideoToolbox session and its frame queue | Decoded IOSurface frames into a lock-free queue, 3–4 deep |
| Audio render callback | real-time (Core Audio's own) | Mixing and routing for one audio device | PCM to the device; the audio clock reading, published atomically |
| Text raster | utility | Core Text layout and Core Graphics raster | Finished text textures into the cache |
| Readback | utility | Async GPU to CPU copies for DeckLink and NDI | Filled shared buffers to the sink's scheduler |
| Thumbnails and multiviewer | background | Downscale passes and cue thumbnails | Textures for the UI, rate-limited to 30 Hz |
| Watchdog | utility | Liveness checks on every output and the render thread | Log entries and recovery triggers (section 12) |

**The render thread may never:** take a lock, allocate memory, touch a file or socket, call into Objective-C runtime paths that can allocate (string formatting, dictionary access), block on a decoder, wait for a texture to be uploaded, or wait on a drawable for longer than one tick. These are enforced as tests where possible (allocation counting under libmalloc's logging hook, in an optimized build, section 16) and as review rules otherwise. The Metal command buffers and encoders a tick must create are Metal's own objects and sit outside this rule.

**Every long-running thread drains an autorelease pool once per pass**: per tick on the render thread, per refresh on a sink, per decoded sample, per drain of a ring. Metal command buffers, encoders, drawables and readback buffers are autoreleased, and a thread's own pool drains only when the thread ends; without this the spike's first three-minute soak grew by gigabytes a minute.

**Hand-offs are lock-free.** State reaches the render thread as an immutable value behind an atomic pointer. Decoded frames travel in single-producer, single-consumer ring queues. Metrics are written into a preallocated ring the measurement thread drains. Where a `DispatchQueue` is convenient (text raster, thumbnails), it is used only off the render path.

**Frame plan lifetime.** The control thread builds the frame plan (section 4) for tick N+1 while the render thread encodes tick N, so the render thread only ever reads a finished plan. If no new plan is ready at a tick (the control thread stalled), the render thread reuses the previous plan with the frame counter advanced, so video keeps playing and the stall is logged rather than displayed.

## 4. The frame plan

A frame plan is a plain value describing everything the render thread must do for one tick, built on the control thread from the ShowState, the library and the machine configuration. Making it a value, rather than having the render thread interpret ShowState directly, keeps the render thread simple, makes a tick reproducible in a test (feed the plan, compare the textures), and means a new content kind or sink is a new pass type, not a change to the render loop.

```swift
struct FramePlan: Sendable {
  let frame: Int64
  let channelPasses: [ChannelPass]   // one per channel with content that a due stack samples
  let textJobs: [TextJob]            // rasterizations to request (not to wait for)
  let stackPasses: [StackPass]       // one per stack an output needs this tick
  let sinkPasses: [SinkPass]         // one per due output: encode, interlace, present or schedule
  let auxPasses: [AuxPass]           // multiviewer, preview, thumbnails; skipped first under pressure
}
```

**ChannelPass** names the channel, its target texture, the incoming source (a decoder queue, a still, a slide renderer, an input), the outgoing source if a transition is running, the transition (type, progress 0–1 for this tick, easing, color), the grade parameters for this tick (interpolated on the control thread when a grade is animating) and the channel's render size.

**StackPass** names the stack, the output size, the base, and an ordered list of resolved boxes: for each slot, the preset layout chosen by the Spec 1 resolution order, with every box already bound to a concrete source (a channel texture with a fit mode, a text texture from the cache or a placeholder while it rasterizes, a static-text texture), its frame in pixels, its opacity (slot opacity times mute), its transition state, and its per-box grade. Offset boxes arrive already resolved by the control thread's lookahead run, pointing at poster frames and cached text.

**SinkPass** names the output, the stack texture to take, the encode (display 10-bit, DeckLink v210 with or without weave, NDI BGRA) and the destination (a drawable, a shared buffer slot). Output transitions (stack switch, blackout) are expressed as a second stack texture and a mix factor.

**The tick, in order**

1. Read the newest frame plan (pointer load).
2. For each channel pass, pick the decoded frame for this tick from the instance's queue (section 6) and record whether a frame was missing.
3. Encode all channel passes into one command buffer; encode all stack passes into a second; encode sink encodes into a third; commit all three with GPU timestamps enabled.
4. For each due output, when its sink pass completes, publish the frame into the output's ring; the sink presents on its own cadence.
5. Encode aux passes only if the previous tick's GPU time left headroom; otherwise skip them and count the skip.
6. Write the tick's metrics into the ring.

The render thread performs no decision-making beyond step 2 and step 5. Everything else was decided when the plan was built.

## 5. Resources

Everything the render thread touches is allocated before it is needed, in private GPU memory, from pools sized for the current show. Allocation happens at three moments only: show load, a stack or output change (between ticks, double-buffered so the old pools serve until the new ones exist), and a decoder session start on the decode thread. Never on the render thread. A stack or output change is anything that changes a size below or adds or removes a channel or a stack: an edit, an undo, a restore or a reload from disk (Spec 5 §2), and a stack switch onto an output of another size.

| Resource | Format | Size | Count | Notes |
| --- | --- | --- | --- | --- |
| Channel texture | RGBA16Float, premultiplied linear, private | The channel's render size (largest including stack, or 1920 by 1080 when no stack holds it and the strip's pictures need it, Spec 10 §2) | 1 per channel, plus mip chain when a due stack samples below half scale | 70.8 MB at 4096×2160 |
| Stack texture | RGBA16Float, private | The size of the output showing it, the largest when several do; for a stack no output shows, that of the largest output whose default stack it is, else 1920 by 1080 (Spec 11 §3). The old stack of a running switch keeps its size until the switch ends | 3 per output (present ring) plus 1 for output transitions | A 1080p stack is 16.6 MB |
| Decoded frame | VideoToolbox's IOSurface in its native format (NV12, P010, 4:2:2 10-bit, or 16-bit RGBA for 4444) | Source size | Decoder pool of 8 per session: 4 queued, 1 on screen, headroom for the outgoing instance | Wrapped by CVMetalTextureCache; no copy |
| Still image | RGBA16Float linear with mips, private | Downsampled at load to the channel render size | 1 per still on a channel; 2 during a transition | Decoded with ImageIO off-thread |
| Text texture | BGRA8Unorm sRGB, premultiplied | The box's pixel width, one line high | LRU cache capped by bytes (default 256 MB) | The GPU converts sRGB to linear on sample |
| Poster frame | BGRA8Unorm sRGB | Half the channel render size | 1 per pool item, loaded on demand | For offset boxes and thumbnails |
| Readback buffer | MTLBuffer, shared storage | One encoded frame (v210: 23.6 MB at 4096×2160; BGRA: 35.4 MB) | 3 per CPU sink | Section 10 |
| Thumbnail and multiviewer textures | BGRA8Unorm sRGB | Small (480 px wide thumbnails; a quarter-size multiviewer; 256 by 144 channel pictures, Spec 10 §2; editor pictures up to 1920 pixels wide, Spec 11 §3) | A fixed pool | Section 10 |

**Budget for the spike configuration** (two 4K channels, a 4K main stack, a 1080p confidence stack, two decoders): about 140 MB of channel textures, 260 MB of stack textures, 420 MB of decoder pools, plus caches, comfortably under 1 GB on a Mac mini's unified memory. Pre-flight computes this figure from the machine's stacks and channel caps and warns above a configurable ceiling.

**A stack switch** (`output N stack M`) onto an output of another size rebuilds stack M at that output's size on the tick of the switch, and the old stack when the switch's transition ends and it is no longer mixed. A channel whose render size is `largest` follows its stacks and keeps playing into its new texture. The stack's text draws from its previous rasters, scaled, until the new ones are ready (section 9), and its previews are sent to the operator app again (Spec 10 §2).

**Heaps.** Channel and stack textures come from an `MTLHeap` per size class so a stack change reallocates without fragmenting; decoder pools are VideoToolbox's own; everything else is individually allocated at load. Texture usage flags are the minimum each role needs (`shaderRead` for sources, `renderTarget | shaderRead` for channel and stack textures) so Metal can lay them out optimally.

**Mipmaps** are generated for a channel texture only on ticks where a due stack samples it below half scale (a 4K channel on a 1080p confidence stack). A blit mip generation of a 4K texture costs about a millisecond; the alternative, aliasing on the confidence monitor, costs legibility.

## 6. Content sources

Every content kind is a `ContentSource`: something that, asked for tick N, returns the texture (or textures) to sample, or reports that it has nothing yet. The channel pass does not know whether it is drawing a video, a still, a camera or a designed slide. That seam is what lets later kinds arrive without touching the frame loop.

**Video files.** Demux with AVFoundation's `AVAssetReader` in passthrough mode (compressed samples out), decode with a `VTDecompressionSession` per playing instance. Using Apple's demuxer with a direct decoder session keeps the frame queue, the output pixel format and the seek behavior under the engine's control while covering every container Apple plays; an FFmpeg demuxer slots in behind the same `Demuxer` protocol later for anything exotic. Request output in the source's native depth: NV12 or P010 for 4:2:0, 4:2:2 10-bit for ProRes 422, 16-bit RGBA for ProRes 4444 and other alpha sources. Conversion to linear light happens in the channel pass, never in the decoder.

**The frame queue.** Each instance decodes ahead into a lock-free queue of 3–4 frames, each tagged with its presentation time and duration. On a tick the channel pass takes the newest frame at or before the instance's media time, releases older ones, and repeats the previous frame if none qualifies, counting the repeat. The queue depth is the whole latency budget for decode jitter: a 4K HEVC frame that occasionally takes 30 ms to decode is invisible behind three frames of queue.

**Trims and the first frame.** A write with an in-point seeks the reader to the preceding keyframe and decodes forward to the in-point before the first frame is published, which can take tens of milliseconds on long-GOP sources. Two rules hide it: the control thread prefetches the media of the next cue (from the same lookahead run that feeds the confidence stack), opening its reader and pre-rolling to the in-point so the eventual write is instant; and a write that was not prefetched starts its transition when the first decoded frame arrives. Until then a cut shows the item's poster frame from the tick it lands; any other transition holds what the channel showed, the previous content playing on with its sound, or nothing on an empty channel (Adam, 2026-11-25), so the transition mixes the previous picture with the new item's frames (Spec 3 §4; §7, stage 3), never with its poster (Adam, 2026-11-24). No frame is ever late; a change is only occasionally still, or a moment later. A write starts on the first frame that starts at or after its in-point and shows no frame that starts at or after its out-point, to the millisecond; `render`'s frame at a time (Spec 11 §3) is the one showing then, the last to start at or before it (corrected 2026-12-07 for Area 26, whose media inspector stores In and Out as frame boundaries, Spec 11 §4).

**Loops.** Seamless loops need the in-point ready before the out-point arrives. An instance that loops keeps a second reader pre-rolled at the in-point; at the out-point the queue switches readers on the exact frame and the old reader is recycled into the next pre-roll. The decoder session is shared, so a looping instance costs one decoder, not two. Each pass's frames are timed after the last pass's, so the queue's times keep rising, and the media time it is read at keeps rising with them; only the position the app and OSC are told wraps back to the in-point (corrected 2026-11-30: the queue had been read at the wrapped time and held the last frame of the first pass). **A live change of the end action** (added 2026-12-08 for Area 27: the readers fixed whether they loop when they opened, so a change froze the picture or left the sound looping). The readers, picture and sound, read whether to loop at each pass's switch, so `channel N end` (Spec 3 §4) takes effect in the pass that plays: Loop to Hold or Clear ends at the current pass's out-point, picture and sound together, a Clear starting within that pass by its rule (End of media, below); Hold to Loop goes on into the next pass, or, once held at the out-point, plays again from the in-point. A write whose end action isn't Loop opens no looping reader, so Hold never shows a frame of a next pass.

**Seeking** (added 2026-11-30, Spec 10 choice U-5). A `seek` (Spec 3 §4) opens a new reader at the position, decoding from the keyframe before it as a write with an in-point does, beside the instance that plays, as a transition's incoming plays beside its outgoing; the channel keeps what it showed, the instance held at its media time or a stopped one's poster, until the new reader's first frame, then cuts to it, its media clock anchored at the position and its sound attached there, ramped in as a moved sound is (Spec 5 §2). The first frame the reader publishes is the one showing at the position, the latest at or before it, so the frame sought shows on the first tick. A position past the end is held a millisecond short of the out-point, so a seek never ends the item itself, though one at or past a Clear's start brings the clear once the media plays there (End of media, below; Area 27); one during another's wait replaces it; a write or a clear meanwhile drops it. The `channels` topic reports the position sought from the tick the seek lands. `play` after `stop` is a seek to the in-point: the reader starts there again, its sound with it (corrected 2026-11-30: the picture had stayed where it stopped until the clock caught up).

**End of media** (rewritten 2026-12-08 for Area 27, on Adam's answers: "ability to set video transitions on end (fade to black etc)" and "we need to be able to add an offset for cases like a 5 second dissolve; needs to start 5 seconds before the media ends"). An instance's end action (Spec 3 §4) is Loop, the case above; Hold, which keeps the last frame before the out-point once the instance reaches it; or Clear, which clears the channel before the out-point, so the picture goes while the media still plays.

- **The start.** A Clear starts at the out-point in force less its offset, never before the in-point. The out-point is the write's `out`, else the item's `trimOutMs`, else the media's end; the offset is the instance's `endOffsetMs`, else the length of the clear's transition. The clear's transition is the instance's `endTransition`, else the channel's transition attribute at the start, each at its own length unless it names one. So by default the clear's transition ends on the out-point's frame and the picture finishes on the media's last frame; an offset of 0 clears at the out-point, which dissolves a held last frame as before; a longer offset finishes before the out-point, and one at or past the media's length clears on its first frame. When the clip has sound and the channel's audio transition starts the picture's transition after the trigger (a J cut, §11), the start comes that much earlier, so the picture still finishes on the last frame (G-121). A loop whose end action becomes Clear starts the clear in the pass that plays (Loops, above).
- **The frame.** In the build of the first frame whose media time, as that frame picks its picture (§2, §11: the audio clock's for a clip with sound, the tick's otherwise), is at or past the start, the control thread adds the group `channel N clear transition R DURATION`, with the clear's transition and length, and source `engine` (Spec 2 §5), which passes lock, before that build's queued groups, as a command that lands with no latency. While a seek's reader pre-rolls (Seeking, above) the media time is the one held, and no clear starts. From the clear the channel is empty: the outgoing instance plays on under the transition, picture and sound, as any outgoing instance does (§7, stage 3; §11), and the transport commands find no media on the channel and do nothing (Spec 3 §4).
- **A pause, a seek or a scrub.** Since the start is read from the media time, a pause before it puts it off for as long as the pause lasts; `play`, or a seek completing at or past the start while the media plays, starts the clear on that frame; a seek while paused, which is what a scrub let go while paused sends (Spec 10 §7), starts nothing until `play`; a pause landing on the start's own frame comes after the clear in that build and finds the channel empty. An `end clear` set live at a position already past its start begins the clear on the next frame.
- **Fade to black.** A clear shows what is under the channel (Spec 3 §3 rule 5): on the bottom channel of a stack whose base is black, a dissolve is a fade to black, and a fade through black dips to black, then shows what is below. Black over everything is the stack's blackout (§10).

Stills, missing media and text have no end, and none of this touches them.

**Stills.** Decoded once with ImageIO off the render thread, downsampled to the channel render size, converted to RGBA16Float linear with mips, and kept for as long as the instance (and any outgoing transition) needs it. A still is simply a source whose texture never changes.

**Reserved sources, same protocol:**

- *Live inputs* (v1.5): DeckLink capture, NDI receive and `AVCaptureDevice` all deliver IOSurface-backed frames into the same queue shape, with `freeze` holding the last frame.
- *Hap* (v1.5): the compressed frames are read through the passthrough reader, Snappy-decompressed on the decode thread, and uploaded as BC1 or BC3 textures from a staging ring; no VideoToolbox involved.
- *Designed slides* (v2): a `SlideRenderer` source that draws the slide's layers into the channel texture with its own pipeline each tick, animating builds, and exposes tagged text layers as fields for text boxes.
- *Audio sets* (v1.5): an audio-only source with a track list and crossfades; it contributes no texture.

**Missing media** produces a source that returns no texture; the channel renders transparent and the strip shows the badge.

**Decoder count.** The channel's decoder cap (2 or 3) bounds concurrent sessions per channel; the machine's total is bounded by pre-flight against what the hardware sustains. Sessions are created on the decode thread when a write is prefetched or lands, never on the render thread.

## 7. The channel pass

One pass per channel with pixel content, producing the channel texture: the content converted to linear light, graded, and mixed with the outgoing content if a transition is running. Text content has no channel pass; it is drawn per stack (sections 8 and 9).

**Stage 1, source to linear.** The fragment shader samples the source's planes and produces premultiplied linear RGBA. For YCbCr sources: matrix (BT.709 by default, BT.601 for SD-sized sources, BT.2020 sources converted to 709 primaries), range expansion when the source is limited range, then the transfer function. For RGBA sources (4444, stills): the transfer function, then premultiplication after linearizing, since files store straight alpha. **Decision on the transfer function:** every Rec.709 or sRGB-tagged source, video or still, is linearized with the sRGB piecewise curve. Video purists would use BT.1886 for video; using one curve keeps a PNG lower-third and the video under it in the same light, which matters more on an LED wall than the small difference between the curves. A per-machine switch to BT.1886 for video can come later without touching the pipeline.

**Stage 2, grade.** Applied in linear RGB: tint (multiply), brightness (multiply), contrast (scale around linear 0.18 mid-gray), saturation (blend toward luma), hue (rotation matrix), opacity (multiply all four components). Parameters arrive per tick, already interpolated by the control thread when a grade write carried a duration, so the shader is stateless. Blur is the exception: when the radius is non-zero, a separable two-pass Gaussian at half resolution runs before this stage and is skipped entirely otherwise, so a non-blurring show pays nothing for it.

**Stage 3, transition mix.** With no transition running, the graded incoming content is the result. With one running, the outgoing content (its own stage 1 and 2 output from the previous instance) is mixed in premultiplied linear space by type. On a channel that held no picture the outgoing is transparent, so a dissolve fades the new content in and a fade through a color comes up from that color (Adam, 2026-11-25):

| Type | Mix at eased progress `t` |
| --- | --- |
| cut | incoming only; the transition effect still exists with zero duration |
| dissolve | `lerp(outgoing, incoming, t)` |
| fadeThroughColor | `t < 0.5`: `lerp(outgoing, color, 2t)`; else `lerp(color, incoming, 2t - 1)`, color opaque and premultiplied |
| custom (later) | A `TransitionShader` conformer supplies a fragment function and a parameter block; the pass binds both |

Because the mix happens here, every stack, preview and thumbnail sees the same transition at the same moment at no extra cost.

**Fit into the channel texture.** The source is drawn into the channel's render size preserving its aspect ratio, letterboxed with transparent pixels. On the main stack this is normally a 1:1 mapping (a 4096×2160 source into a 4096×2160 channel) so the content is resampled once, at the box, and usually at 1:1 again. The cost of a second resample on smaller stacks is accepted for the simplicity of one texture per channel.

**Shader variants.** One channel shader, specialized with Metal function constants for source layout (NV12, P010, 4:2:2 10-bit, RGBA16, still) and transition type, compiled at launch into a small pipeline cache, so the per-tick work is a pipeline lookup and no branching in the shader.

**Designed slides** (v2) draw their layers into the channel texture through their own pipeline, then run stage 2 and stage 3 unchanged, so a slide-to-slide dissolve and a slide grade come free.

## 8. Text rasterization

Text has no look of its own; a box gives it one, per stack, at that stack's size. The rasterizer turns (text fields, text style, box frame in pixels) into textures the stack pass can sample, and it does so off the render thread, cached, and in a form that keeps the door open to per-glyph animation.

**Layout** is Core Text: an attributed string from the field text and the box's Text Style (font by PostScript name, size resolved from points-at-1080 or percent of output height, weight, color, spacing, all-caps), laid out into a `CTFrame` within the box's pixel width. Core Text supplies shaping, kerning, ligatures, line breaking and non-Latin scripts; nothing else in the engine needs to know how text works.

**Fit policies** run on the layout, not the pixels. `shrinkToFit` binary-searches the point size between `minSize` and the style's size until the frame fits the box in both dimensions. `maxLines` truncates after N lines with an ellipsis and reports the overflow for the pre-flight and the editor. Horizontal and vertical alignment come from the style (`alignment`, `verticalAlignment`). Text that overflows at `minSize`, or N lines taller than the box, keeps the whole lines that fit from the top, the last ending in an ellipsis, and reports the overflow (Spec 6 §4).

**Raster** is Core Graphics into a premultiplied BGRA8 bitmap, one texture per *line*, with the style's outline and shadow drawn as part of the line (shadow and outline extend the line's bounds, which the raster accounts for). Per-line textures cost nothing extra and make line-by-line reveals, crawls and per-line transitions possible without re-rasterizing. The texture is uploaded as an sRGB-typed Metal texture so the GPU linearizes on sample; 8-bit is sufficient for text edges and keeps the cache small.

**The glyph-run model is kept.** The layout result stored beside each cached texture is the list of glyph runs: for every line, every glyph's ID, font, position and advance. In v1 nothing reads it but the editor's caret and the tests. It is kept so that when per-glyph animation arrives, the renderer can switch to a glyph atlas (every glyph a quad) or signed-distance-field glyphs from Core Text's outline paths, driven by the same layout, with the slide and preset data unchanged.

**Cache.** Keyed by a hash of (field text, text style value, box pixel width, box pixel height, fit policy, output scale, tabular digits). Entries hold the line textures and the layout. The cache is an LRU bounded by bytes (section 5). Lookahead pre-rasterizes, for every due stack, the next cue's text and, for each offset box, the text one cue beyond its offset, so a fire never waits on text; a cache miss on a fire draws nothing for that box on the first tick and the texture from the second, which the soak metrics count as a `textLate` event that should read zero.

**Variables.** A box whose text contains variables is re-laid-out only when its resolved text changes, at the pace Spec 6 §5 sets: at once for context values, at most ten times a second for a popup, and at most once a wall-clock second for the clock, timers and `[Service In]`; the result replaces the cache entry. Until the new raster is ready the box keeps drawing the old value's lines (section 9), so a clock never blanks as its minute changes, and that counts nothing late. A timer box therefore costs one small raster per second. Boxes with `transitionOnVariableChange` run their box transition between the old and new textures; the rest swap.

**Thumbnails** use the same rasterizer at thumbnail scale so a cue's thumbnail shows the real line breaks, not an approximation.

**Fonts.** v1 resolves PostScript names against installed fonts and the OFL fonts bundled with the engine, which it registers for its own process at launch (Spec 6 §4), and falls back to the machine's fallback font, recording the substitution for pre-flight. Registering fonts from the media root is deferred, as decided.

## 9. The stack pass

One pass per due stack, compositing its slots bottom to top into the stack texture at the output's size. The pass is a sequence of textured quads, each a box, drawn with premultiplied over-blending in linear light. There are no intermediate textures per slot; a channel's boxes are drawn in order as one group and groups never interleave.

**Resolving a slot** happens on the control thread when the frame plan is built: the preset is the slot's, else the stack default, else the channel default, else Preset 1; the layout is the preset's entry for this stack number, else its `"*"` layout. Each box is then bound to a concrete source.

| Box binding | Source for this stack | Drawn as |
| --- | --- | --- |
| pixels | The channel texture (or nothing for text content) | A quad placing the channel texture in the box frame by fit mode: `fit` letterboxes, `fill` crops to cover, `stretch` ignores aspect, `crop` centers at 1:1 |
| field | The cached line textures for (this channel's field text with variables resolved, or the list's metadata when the write lacks the field, Spec 6 §3; this box; this stack) | One quad per line, laid out by the cached layout; a missing cache entry draws nothing this tick and counts `textLate`. When the box has been drawing this text and only its raster is missing, the box keeps drawing its previous lines until the new raster is ready and counts nothing late: after an edit that changes how the text looks (the box's frame, fit or text style, or the text style itself), after its stack changes size (section 5), when the lines are scaled with the stack, and when a variable in it takes a new value (section 8). So a look edit, a stack switch or a clock's new minute never blanks a line for a tick (Spec 5 §2). Text a cue has just written is not the text the box was drawing, and still waits for its own raster |
| static | The cached textures for the box's own text with variables resolved | As field |

**Fallback boxes** draw only if no earlier box at the same offset in the same channel's group drew anything, which the control thread decides when resolving (it knows the content kind), not the GPU.

**Per-box grade** is a second instance of the channel pass's stage 2 applied in the box's fragment shader; it exists for output correction (broadcast levels on one stack) and is identity for most boxes, in which case the shader variant without it is used.

**Box transitions.** When a box's content changes, the stack pass draws both the old and new textures mixed by the transition Spec 3 §4 chooses for the change (cut or dissolve in v1): the write's `once` rider, else the channel's tracked transition, else the box's own transition when it sets one, else the channel's default (Adam, 2026-11-25), with the same mixer as the channel pass. A box whose content appears from nothing mixes from transparent, so a dissolve fades it in, as §7 has a channel do. A pixel box's change is its channel's, drawn in the channel pass, so it runs no box transition of its own. Box transitions therefore never need a render target of their own.

**Opacity and mute.** A slot's effective opacity is its opacity times zero when muted; a muted slot still resolves (so unmuting is instant) and draws with alpha zero, which the pass skips. Output-level mute and blackout are not in the stack pass; they are a mix at the sink (section 10) so they can use the output's own transition.

**Offset boxes** arrive pre-resolved from the lookahead run: a pixel box points at the pool item's poster frame texture, a field box at text rasterized from the projected state. They cut rather than transition, by definition.

**The gamma-blend switch.** A stack with `gammaBlend` on composites in encoded space: each box shader applies the sRGB OETF to its sampled color before blending and the final stack pass output is linearized again for the sink. It is a shader variant selected per stack, costs two conversions per box, and exists only for matching an older look.

**Masks** (v1.5) are a layout-level alpha texture multiplied into every box of the layout in the same shader; the slot in the shader signature is reserved now so adding it changes no pipeline layout.

**Base.** The pass begins by clearing to the stack's base: opaque black or transparent. Transparent bases exist for key-and-fill outputs and for stacks layered by an external compositor.

**Cost.** A stack pass is a handful of full-screen quads; at 4096×2160 with two channels and four boxes it is well under 2 ms of GPU time on an M-series Mac. The channel passes dominate, which is why they run once per channel, not once per stack.

## 10. Output sinks

A sink takes a completed stack texture and gets it onto hardware. Every sink shares one **encode pass**: mix the stack texture with a second texture when an output transition is running (the previous stack for a switch, black for blackout, nothing for per-slot mute, which is handled in the stack pass), apply the output's transfer function, and write the output's pixel format in the output's color range: `full`, or `limited` (video levels, 64–940 in ten bits), for a display and a DeckLink output alike, the range a function constant of the pass (corrected 2026-11-28 on Adam's answers to the Area 17 plan). After that the sinks differ.

**Display sink.** One borderless, opaque window per screen at the screen's current mode, on every Space, above every other window but the few of the operator app's that must sit over an output (Spec 10 §2, §11), hosting a `CAMetalLayer`: pixel format `bgr10a2Unorm` (10-bit; `bgra8Unorm_srgb` as a fallback the sink reports), color space sRGB/Rec.709, extended dynamic range off, `displaySyncEnabled` on, `presentsWithTransaction` off, `maximumDrawableCount` 3. An opaque full-screen layer with nothing above it is what lets macOS scan the layer out directly without compositing it. The sink's `CADisplayLink` callback, not the render thread, presents the frame of the previous master tick: at its first refresh it latches one frame behind the newest frame published into the output's ring, then steps that tick by the master time between refreshes, rounded to the nearest tick because vsync timestamps jitter, so the race between the callback and the render thread on the shared vsync never decides what shows (read literally as "the newest completed frame", that race re-presented five times a second on the spike's dev Mac). If the due frame is still on the GPU the callback falls back to the newest completed frame before it; a refresh with nothing new to show re-presents the last drawable and counts a re-present (section 13), except on a screen faster than the output, where the hold is by design and not counted. It requests a drawable, encodes the trivial encode pass into it and presents; if no drawable is available within the callback it skips and counts a drop. Display configuration changes (a processor rebooting, a cable pulled) pause the sink, keep its last frame, and resume when the screen returns, at whatever mode it has (Spec 10 §11). A display output's render size follows its screen's current mode, at launch and whenever the mode changes: the engine rebuilds the stack textures it sized from it between ticks (section 5) and sends the stack's preview surfaces again (Spec 10 §2), so the output is never drawn at one size and scaled to another (corrected 2026-11-28 on Adam's answers to the Area 17 plan).

**DeckLink sink.** The output is enabled in the configured mode with 10-bit YUV (`v210`) frames, in the output's color range (limited by default, Spec 1 §3), Rec.709. The encode pass is a compute shader that writes v210 directly into an `MTLBuffer` with shared storage that the card reads by DMA through a custom frame buffer object, so the only CPU involvement is scheduling. Frames are scheduled two to three ahead on the card's stream time; the completion callback reports `completed`, `displayedLate`, `dropped` or `flushed` per frame and those feed the metrics. If the render thread misses a tick, the sink re-schedules the previous frame so the card never starves. Interlaced modes weave on the GPU: the encode pass takes two consecutive stack frames and writes a single frame whose first field is the first tick's even lines and second field the next tick's odd lines, top field first as 1080i SDI expects; the frame is encoded on the second field's tick, and during an output transition both fields take that tick's mix, each with its own tick's old-stack texture. Key and fill use two outputs: fill carries the premultiplied RGB (shaped key, the default; a per-output switch produces straight, unshaped fill for switchers that want it), key carries alpha as 10-bit luma. Embedded audio is enabled on the same output at 48 kHz, 24-bit in 32-bit words, scheduled against the same stream time as the video. Reference lock status is read from the card and reported; when a reference is present the card's clock is the engine's master (section 2).

**NDI sink** (v1.5). The encode pass writes BGRA with alpha (or 16-bit `PA16` when the receiver supports it) into a shared buffer ring; the readback thread hands completed buffers to the NDI SDK's asynchronous send at the stack's frame rate, with the SDK's own clock disabled so the engine's tick governs.

**Multiviewer and preview.** Aux passes downscale the stack textures into small BGRA8 sRGB textures at most 30 times a second, backed by IOSurfaces: one quarter-size preview per stack, assigned to an output or not, written into three IOSurfaces in turn (Spec 10 §2), and the multiviewer is the operator app's arrangement of them. Because the operator app is a separate process, those IOSurfaces are shared with it over a local Mach connection alongside the API, with a message naming each stack's newest frame (Spec 10 §2): zero-copy, no encoding, no network. Remote API clients instead receive JPEG snapshots, 480 pixels wide and twice a second, over WebSocket when they subscribe to `preview` (Spec 10 §3). Another aux pass, at most 30 times a second like the previews, makes a live picture of each channel with pixel content for the operator app's channel strip: its channel texture fit into 256 by 144 over black, filtered in one pass so it doesn't alias, in three IOSurfaces of its own, shared the same way (Spec 10 §2).

**Thumbnails.** The thumbnail job renders a cue's projected state (Spec 3) on the thumbnail stack at 480 px wide, on the background queue, using the normal stack pass against each media item's picture (its thumbnail frame when it has one, else its poster frame; Spec 8 §5, corrected 2026-12-07 for Area 26) and rasterized text. A pixel box at offset 0 draws that picture through its channel's grade, as its channel pass would on air (§7, stage 2), and an offset box draws it as it is, as on air (Spec 6 §3); so a grade on a cue shows in its thumbnail (corrected 2026-12-08 for Area 26, after Adam's try). Results are written as PNG into a disk cache keyed by (cue uuid, stack, library version) so thumbnails survive a relaunch; the app reads them as files, asking for a list's with the `thumbnails` query (Spec 10 §3). The cache is `thumbnails/` in the machine root (Spec 1 §5), one folder per stack and one file per cue named by its uuid and the library version, a stale version removed when the new one is written. A cue's library version is a content hash of the documents a render depends on (presets, grades, text styles, transitions and channels, and the thumbnail stack with the size it is drawn at), the list's own fields other than its version number, and the list's cues, each without its section identity and hue, which draw nothing (Spec 7 §2), from the first through this one and as many after it as the thumbnail stack's boxes look ahead (Spec 6 §3), with the resolved id, picture path (its thumbnail frame's, else its poster's) and presence of each media item those cues use (Spec 8 §9). Spec 1 has no library-wide version, and a list's version, incremented on every save, would redraw a whole list for one edit; so an edit to a cue redraws its thumbnail and those of the cues after it, and the cues before it stay cached (Adam, 2026-11-24). So a section's color, a start or a join redraws no thumbnail. A picture written or arriving after thumbnails were drawn without it, such as a thumbnail frame's PNG made after its edit (Spec 8 §5), changes the versions of the cues that use it; the job then draws those cues again in every list the app has asked for with the `thumbnails` query since the engine started, each with its `thumbnails` event (Spec 10 §3), so the app need not ask again (corrected 2026-12-08 for Area 26, after Adam's try). The engine warms the live list's cues when the live list changes; the job runs at most 30 thumbnails a second and waits while the render thread is skipping aux passes. A cue's changes-only thumbnail (Spec 10 §6; corrected 2026-12-06 for Area 24, on Adam's answers) is the same job's picture of the same projected state with only the channels whose chip at that cue is new (Spec 3 §3), every other channel hidden as `render` hides one (Spec 11 §3): new content alone, so a redundant write or an attribute written to held content draws nothing, and a cue with nothing new draws an empty picture. The job draws one only when the app asks for it (Spec 10 §3), never warming them, at its pace and in the same queue as the full ones, and keeps it in `thumbnails/<stack>-changes/`, named by its cue uuid and library version and replaced as the full ones are, so writing one kind never removes the other. The library version needs nothing more: the chips are worked out from the documents it already covers. The same job draws on request, ahead of thumbnails, the operator app's editor pictures: a cue at a chosen width, a preset layout with sample content and the overflow it reports, and a grade on a poster frame or a video's frame at a time (Spec 11 §3).

**Output transitions.** A stack switch mixes old and new stack textures over the output's switch transition; blackout mixes to black over the blackout transition; both happen in the encode pass so the stack passes stay unaware of them. Audio is unaffected by blackout, as the UX spec requires.

## 11. Audio

Audio never passes through a stack. Each channel's content may carry sound; the engine decodes it, applies the channel's gain and audio transition, and routes it to the numbered audio outputs the channel names. The audio device clock is the master for A/V sync.

**Decode.** The same `AVAssetReader` that demuxes video supplies the audio track as 48 kHz 32-bit float PCM (converted by AVFoundation if the file differs), decoded on the instance's decode thread into a lock-free ring of about 200 ms per instance. Audio-only media and audio sets use the same path without a video track.

**Mix graph per audio output device.** One Core Audio output unit (the HAL output `AudioUnit`) per distinct device, each with its own render callback on Core Audio's real-time thread. The callback pulls from every instance routed to that device, applies per-instance gain (the channel's tracked gain plus any override) with a 50 ms ramp on change, applies the running audio transition (crossfade or fade-through-silence between the outgoing and incoming instance of a channel, with its offset), sums, and writes to the device channels the Audio Output object maps. Dante Virtual Soundcard appears as an ordinary device here, as do aggregate devices; nothing is special-cased.

**Audio transitions** (Adam, 2026-11-27). The outgoing and incoming gains follow the audio transition's easing, as a picture transition's mix follows its own (§7); a fade through silence eases each half. The offset is measured from the trigger (UX spec): a positive offset starts the sound's change that long after the trigger, an L cut; a negative one starts it at the trigger and the channel's picture transition that long after it, a J cut, the outgoing picture held until then. The offset applies only when the channel's outgoing or incoming content has sound; between two items without sound it changes nothing. However its picture goes (at the end of a picture transition, at once for a cut, or snapshotted when interrupted), an outgoing item's sound plays until its part of the audio transition ends: its video decoder is released with its picture, and its sound when the fade ends. An end action's clear (§6) is a clear like any other: its picture goes with the clear's own transition and its sound with the channel's audio transition, so with a cut, the default, the sound stops as the clear starts (added 2026-12-08 for Area 27, on Adam's answer).

**The audio clock.** Each device callback publishes the sample position it has delivered and the host time it corresponds to. An instance's media time is derived from the samples of it that have reached the device, so the video pass picks frames against what the listener actually hears. An instance starts once its ring holds 20 ms of samples, or at once when its clip has already ended; until then it is silent by design, counts no underrun, and its media time holds at the in-point, so a device's host clock is never read as time played before the first sample has gone to it. Instances with no audio derive media time from the tick. The video pass reads that clock at the time of the frame it draws, not at whatever moment the plan is built: for each playing instance the device's host time is read once, then advanced one tick per frame, and read again only when it has drifted half a tick from the device's, after a seek or a pause, or when the instance's sound is attached again; so a frame's media time carries none of the build's own timing (corrected 2026-11-30: read at the build, it made a 29.97 fps clip's frames hold for one tick and three ticks by turns for seconds around each frame boundary). An instance whose sound can't be read plays on silent, on a media clock derived from the tick as one without audio does, and says so (§12; corrected 2026-11-30: it had run on a clock with nothing behind it). When a channel is routed to more than one device, the first-numbered device is the clock and the others may drift by their own clock error; pre-flight notes multi-device routing for that reason.

**Sync offset.** A pool item's `syncOffsetMs` (or the write's override) delays audio when positive by holding samples in the ring, and delays video when negative by advancing the instance's media time reference, at the cost of latency, which the strip states as the UX spec requires.

**Output delay.** An Audio Output's `delayMs` (up to 1000 ms, for downstream video latency in LED processors or a broadcast chain) is a fixed delay line at the end of that device's mix, applied after the clock reading so sync is measured at the device, not after the delay.

**SDI embedded audio** is an Audio Output whose device is a DeckLink output. Its mix is produced by the same graph on a timer thread (there is no device callback) and scheduled against the DeckLink stream time as section 10 describes, so embedded audio and the picture share one clock.

**Transport.** `pause` stops consuming the ring and holds the media time; `stop` flushes the ring and resets to the in-point; `play` resumes. Looping audio uses the same two-reader hand-off as video so loops are gapless.

**Mute** of an audio output (`audio N mute`) zeroes that device's mix with a 20 ms ramp; blackout does not touch audio; `audio all mute` is one command over every device.

## 12. Failure modes and recovery

The rule for every failure is the same: the audience sees the last good frame, the operator sees a badge, the log sees the detail, and the engine recovers without anyone touching it. Nothing in this section may ever show black, a dialog or a crash on an output.

| Failure | Detection | Response |
| --- | --- | --- |
| Decoder error on a frame | VideoToolbox callback status | Skip the frame, repeat the previous, count it; after 10 consecutive errors, hold the last frame, mark the instance `missing`, log once |
| Decoder session dies | Session invalidation callback | Recreate on the decode thread from the current media time; frames repeat meanwhile |
| A file's sound can't be read (added 2026-11-30) | The audio reader refuses it | The picture plays on, silent, on the tick's media clock (§11); the channel reports `soundFailed` and the `errors` badge lists it (Spec 10 §3); log once per write |
| Frame not ready at tick | Queue empty at step 2 | Repeat the previous channel texture; count `videoRepeat` for that channel |
| GPU over budget | Tick's GPU time above budget | Skip aux passes next tick; if three consecutive ticks overrun, drop blur passes and mip generation until clear; log |
| Render thread misses a tick | Watchdog sees no plan consumed | Sinks present or re-schedule their last frame; count `tickMissed` |
| Control thread stalls | No new plan for two ticks | Render thread reuses the last plan with the frame counter advanced (video keeps playing); watchdog logs after 500 ms |
| Metal device lost or command buffer error | Command buffer completion status | Hold last frames on every sink from CPU copies kept for this purpose (one per output, refreshed once a second); rebuild pipelines and heaps; resume; log as a severe event |
| Display disconnected | Screen configuration notification | Pause that sink, keep its ring; resume when it returns, at its current mode |
| DeckLink card unplugged or mode unsupported | SDK notification or scheduling error | Pause that sink; if it was the master clock, fall back per section 2 within one second; resume when available |
| Audio device vanishes | Core Audio device notification | Switch to the Audio Output's configured fallback device if one is set; otherwise drop that output's audio (silence, with a badge) rather than guessing; return when the device reappears |
| Text raster fails (font missing, layout exception) | Raster job error | Draw with the fallback font; record the substitution for pre-flight |
| Media file disappears mid-play | Reader error | Hold the last frame; mark missing; the next write replaces it |

**Audio devices at launch.** The engine opens its audio devices beside its first frames; until a device has opened, its outputs are silent, as for a device that is absent.

**Watchdog.** A utility thread checks every 250 ms that each active sink presented or scheduled within the last two frame intervals plus half a tick of slack (a display link that fires a millisecond late at the sampling instant is jitter, not a stall; the first three-hour soak logged eighty such lines, none a recovery) and that the render thread consumed a plan within the last tick; failures are logged with the state of every queue and ring at that moment, which is the information a Monday postmortem needs.

**Last-good-frame copies.** Each output keeps a CPU-side copy of a recent frame, refreshed about once a second by the readback thread when it has spare capacity. Three more conditions are handled the same way, detected elsewhere and never on the render thread: memory pressure (the system notification) shrinks the text and thumbnail caches and never touches decoder pools during playback; a full disk turns logging into an in-memory ring and raises a badge, with output unaffected (Spec 9 §7); thermal throttling is logged from the process thermal state so a rising GPU time has an explanation, and changes nothing. It is the only CPU copy of output pixels in the normal path and it exists purely so a GPU reset has something to show.

**Never on the render thread:** any of the recovery actions above. The render thread detects and counts; the control and watchdog threads recover.

**Process boundary.** The engine is its own process; if it dies, the operator app shows the loss and relaunches it (Spec 10 §2), and the relaunched engine puts `state/last.json` back unless Spec 9 §4's guards refuse it, starting with empty channels then. Outputs go black only in this case, and the time from crash to first frame is itself a soak metric. If the app dies, the engine opens it again and the outputs keep running (Spec 10 §2). `system crash engine` and `system hang engine` (Spec 2 §3) end and stop the engine on purpose, to test these paths; neither touches the render thread, and a hung engine's outputs run on what was live, as a stalled control thread's do (above). Added 2026-12-08 for Area 28.

## 13. Measurement

Every tick writes one record into a preallocated ring; a utility thread drains the ring into the black box (JSON lines in `machine/blackbox/`, a file an hour, with the minute records copied to the engine log, Spec 9 §2) and into a live summary the API exposes under the `metrics` topic. The soak rig reads the same files. The live summary is one value, `MetricsSnapshot`: the tick totals, the GPU and CPU p99 over the last minute, each output's presented, re-presented, dropped and late counts with its present latency as p50 and p99, the latest minute's memory figures, decoder sessions, the text and thumbnail cache hit rates, the font substitution count, the thermal and memory-pressure states and the watchdog counts, as one line of sorted-key JSON of numbers and ids; until the API carries the topic, `/o/query` at `/o/metrics` answers it (Spec 2 §6), and it stays as the OSC form of the same value after.

**Per tick:** frame number, master clock time, CPU encode time, GPU time from command-buffer timestamps (channel, stack and sink buffers separately), number of channel and stack passes, aux passes skipped, decoder queue depth per instance, `videoRepeat` per channel, `textLate` count, plan reused flag.

**Per output, per presented frame:** presented or re-presented, present latency (tick to vsync or to scheduled slot), DeckLink completion result, drop count since start.

**Per minute:** memory in use, as the process footprint (the kernel's `phys_footprint`, which counts the GPU-owned textures and heaps and leaves out purgeable cache memory) beside the resident size, and its parts: the malloc zones' live and allocated bytes with the purgeable zone on its own, the resource table's texture bytes, the decoder pools' bytes, the text cache's bytes and the readback buffers' bytes; decoder sessions alive, cache hit rates (the text cache's and the thumbnail cache's), audio underruns per device, watchdog events; and the notes of section 12, the process thermal state and the memory-pressure state of that minute, so a rising GPU time or a shrunk cache has its explanation in the record (older records read as unknown). Resident size alone counts purgeable cache memory the kernel reclaims at will and misses the GPU-owned memory; the attribution run of 2026-11-02 showed its growth to be exactly that cache plus allocator fragmentation, with everything the engine owns flat.

**Soak thresholds** (a build fails on any): zero `dropped` or `displayedLate` on SDI over the run; display re-presents at or below the expected drift rate for unlocked vsync (about one per five minutes per display); p99 GPU time under 50% of the tick; zero `textLate` after the first minute; zero audio underruns; memory flat to within 5% after the first ten minutes, judged on the footprint less its graphics-tagged part (the GPU-owned textures, heaps and drawables, which swing by tens of megabytes between minutes as the driver's pools come and go; the part is recorded beside the footprint, and the resource table's texture bytes say what the engine itself holds) as a sliding per-minute median (a five-minute window until the first three-hour record with the breakdown sets it) against the median of the first window after minute ten, and the same rule on the heap's live bytes, where a Swift-side leak shows first; a record without the footprint is judged on resident size as before; zero watchdog recoveries.

**The soak scenario** is a fixture playlist that exercises the paths that fail in practice: back-to-back 4K video dissolves (two decoders), a long loop, trims with in-points mid-GOP, lyric changes every few seconds, a timer box, a stack switch and a blackout every ten minutes, and a grade animation, running for three hours on the test bench with capture of every output. The first version of this scenario is the spike's acceptance test and it grows with each area that ships.

**Privacy.** Logs rotate daily and are capped by total size, oldest first. Metrics contain numbers and ids, never text content or file names beyond hashes, so the black box can be shared for debugging without exposing a service's content; the command log and the engine log can't be (Spec 9 §2).

## 14. Module shape and seams

`OEngine` is the second Swift package target, depending on `OCore` and on Apple frameworks (Metal, VideoToolbox, AVFoundation for demux and audio decode, CoreAudio, CoreText, CoreGraphics, the DeckLink SDK through a C module). It runs as its own process and talks to the operator app only through the Spec 2 API on its local socket, plus a Mach channel for the preview surfaces, the channel pictures and the meters (Spec 10 §2).

The seams below are protocols with exactly one v1 implementation each. They are not abstraction for its own sake; each is the line along which something already planned will arrive, and keeping it a protocol now costs a few lines.

| Seam | v1 implementation | What arrives through it later |
| --- | --- | --- |
| `RenderBackend` | Metal | A Direct3D 12 backend (Windows), behind the same pass descriptions |
| `ContentSource` | Video file, still, empty | Live inputs, Hap, designed slides, audio sets |
| `Demuxer` | AVAssetReader passthrough | FFmpeg's libavformat for exotic containers |
| `OutputSink` | Display, DeckLink | NDI, a virtual output for recording or streaming |
| `TransitionShader` | cut, dissolve, fadeThroughColor | Custom shader transitions with parameter blocks (v2) |
| `TextRenderer` | Per-line Core Graphics raster | Glyph atlas or SDF glyphs from the same Core Text layout |
| `MasterClock` | DeckLink hardware clock, CADisplayLink | LTC, MTC and Art-Net timecode as clocks (v2) |
| `Encoder` (sink encode pass) | 10-bit display, v210 with weave | BGRA and PA16 for NDI, 8-bit with dither for previews |

**What is not a seam.** The frame plan, the tick order, the color pipeline and the resource rules are fixed. A future backend reproduces them; it does not get to reinterpret them.

**Boundaries with OCore.** OEngine imports ShowState, Command and Effect and never defines its own notion of state. The control thread's frame-plan builder is the only code that reads both ShowState and the library, and it lives in OEngine. OCore never imports OEngine.

**Rules for the agent writing it.** Every seam gets a protocol in its own file with a doc comment naming this section. No singleton device or queue; the engine is constructed with its backend, its clock and its sinks injected, so tests can run it headless with a software clock and a texture-capturing sink. Shaders live in one `.metal` file per pass with function constants for variants, never string-assembled at runtime. Objective-C++ is confined to the DeckLink module.

## 15. The engine spike

The spike is the smallest build that exercises every guarantee in section 1 on real hardware, and nothing else. No UI, no library editing, no playlists: a headless `OEngine` process driven over OSC, with the fixture library from Spec 1 on disk.

**It builds:** the master tick with the DeckLink clock and the CADisplayLink fallback; the frame plan builder over OCore's projection; one video `ContentSource` with the frame queue, trims, loops and the two-decoder transition path; the still source; the channel pass with grade and the three transitions; the per-line text rasterizer with its cache; the stack pass with pixel, field and static boxes, fit modes and the +1 offset box; the display sink at 10-bit; the DeckLink sink with v210, scheduled playback and embedded audio (the interlace weave is the first addition after the spike); the audio mix graph for one device; the metrics ring, black box and watchdog; and the headless test harness with a software clock and a capturing sink.

**Configuration:** the first-run defaults from the UX spec. Channel 1 background, channel 2 foreground, channel 3 clock. Stack 1 at 4096×2160 on the LED-wall output (DeckLink if the test bench has 12G, otherwise the display). The bench's card since 2026-11-22 is a 6G DeckLink SDI 4K, so for the record of the DeckLink lines stack 1 goes to the card at 1920×1080p60 in place of the wall's display, with the card's SDI output cabled to its own input as the capture rig (Adam's answer of 2026-11-22, Area 7). Stack 2, the confidence stack, at 1920×1080 on a display: channel 2 through Preset 1's stack-2 layout (a current and a +1 body box) and channel 3's static `[Time]` box (Spec 6 §9). A fixture list of public-domain hymn lyrics over ProRes and HEVC backgrounds with trims and one loop.

**Driven by** the Spec 2 vocabulary over OSC from a script: writes with dissolves, video-to-video dissolves, text changes every few seconds, a grade animated over two seconds, a stack switch and a blackout every ten minutes, `next` through the fixture list with the confidence stack showing the next lyric, for three hours.

**Pass criteria, all of them:**

- Three hours on the test bench with capture of both outputs.
- Zero `dropped` and zero `displayedLate` on the DeckLink output; display re-presents at or below the unlocked-vsync drift rate.
- p99 GPU time under 8 ms at 60 Hz; CPU encode under 2 ms.
- Zero `textLate` after the first minute; zero audio underruns; zero watchdog recoveries.
- Memory flat within 5% after the first ten minutes (section 13: the footprint's sliding median and the heap's live bytes).
- The confidence stack's +1 box is correct on every `next`, checked by the capture against the projected state.
- A/V sync within one frame on a clapper fixture, measured on the capture.
- The DeckLink output is frame-accurate against the capture; the 1080i weave, added right after the spike, is verified field-correct on a motion fixture the same way.
- The headless harness reproduces a tick from a saved frame plan and matches the golden images.

Until every line above is green, no UI work starts. If one cannot be made green on this hardware, that is the moment to revisit the architecture, before anything is built on top of it. Lifted for Area 13 on Adam's word, 2026-11-17: the show-mode app starts on the display-side record of the soaks of 2026-11-02 and 2026-11-16. Lifted for Area 14 on his word, 2026-11-18, on the same record: edit mode starts before the bench run. Lifted for Area 10 on his word, 2026-11-28: the text editor, which changes nothing in the engine, starts before it too. Lifted for Area 17 on his word, 2026-11-28: settings start before it too. Lifted for Area 18 on his word, 2026-11-29: the operator lock, which is off the frame path, starts before it too, and Area 7's bench verification still waits for it. The DeckLink and capture lines, and the late-text and memory lines the second soak failed, are still owed before Area 7 and the pilot.

## 16. Tests, forward hooks and open questions

**Tests this spec implies**

- **Golden images.** A saved frame plan over fixture content renders in the headless harness to textures that match stored PNGs within a tolerance, for: each transition type at 0, 0.5 and 1; each fit mode; each grade parameter at two values; a text box under both fit policies; the gamma-blend switch; the 1080i weave; key and fill.
- **Color.** Known pixel values (video range black and white, 50% gray, saturated primaries) through each source layout come out at the expected linear values, and back through each sink encode to the expected code values, 10-bit and 8-bit with dither.
- **Pacing.** With a software clock, a 60 Hz tick driving a 30 fps and an interlaced output renders exactly the expected passes per tick, reuses the plan on a simulated control stall, and skips aux passes under simulated GPU pressure.
- **Frame selection.** A scripted queue with jittered presentation times yields the right frame per tick and counts repeats correctly; a loop with a pre-rolled second reader shows no gap.
- **Decoder budget.** A two-decoder channel stepping on itself produces the Spec 3 `steppedOn` and cuts the right instance.
- **Audio.** The mix graph with a software device produces sample-exact crossfades and ramps; the clock reading drives frame selection within one frame of the expected media time; the output delay line delays exactly `delayMs`.
- **Recovery.** Each row of section 12 is simulated in the harness and produces the documented response and log line.
- **End actions** (added 2026-12-08 for Area 27). In the headless harness, with sources that take ticks to be ready and show a poster meanwhile: a Clear lands on the first frame at or after the out-point less its offset, for a chosen transition and for the channel's, and with the default offset its progress reaches its end on the out-point's frame; an offset of 0 clears at the out-point; an offset longer than the transition finishes early, and one at or past the length clears on the first frame; a J cut moves the start earlier by its offset; a pause puts the start off by the pause's length; a seek past the start while playing clears on the seek's first frame, while paused on `play`, and a seek pre-rolling across the start clears nothing; a pause on the start's own frame does nothing; `end clear` set before the start and past it; a loop switched to Clear in a later pass; Loop to Hold ending the pass, picture and sound; Hold to Loop before the end and after it; a write whose end action is Hold opening no looping reader; a write during the end's clear; lock passing; the log line's source `engine`; the `channels` topic's fields (Spec 10 §3); the sound following the channel's audio transition on the software device. On the real decoder, skipped on the hosted runner: Loop to Hold holds the pass's last frame, and an early clear's outgoing instance plays its frames up to the out-point.
- **Allocation.** A warm render tick under libmalloc's logging hook (`malloc_logger`) allocates and frees nothing, measured in an optimized build; an unoptimized build allocates and frees a compiler temporary per loop iteration of unspecialized generic code, so there the same test proves only that nothing survives the tick.
- **The spike** (section 15) on hardware.

**Forward hooks already in place:** `ContentSource` for live inputs, Hap, slides and audio sets; `TransitionShader` for custom transitions; `TextRenderer` plus the stored glyph runs for per-glyph animation; the reserved mask slot in the box shader; `RenderBackend` for Windows; `MasterClock` for timecode; `Encoder` for NDI; the metrics `metrics` topic for a dashboard.

**Deliberately not planned:** HDR output, multiple GPUs, rendering channels at more than one resolution at once, and any rendering in the operator app's process.

**Resolved questions**

- **Transfer function:** the sRGB curve for every source, for consistency; a BT.1886 option for video can come later as a per-machine switch.
- **Fill and key:** premultiplied (shaped) fill is the default; the per-output switch to straight (unshaped) fill stays for other users' switchers.
- **Interlaced sides:** 1080i60 is required, since gear further down some chains is limited to it, but the weave is not part of the spike; it is the first thing built after the spike passes, verified on the same capture rig.
- **Preview sharing:** the operator app and the engine always run on the same machine, so previews travel as IOSurfaces over a local Mach connection; anything remote goes through OSC or the API.
