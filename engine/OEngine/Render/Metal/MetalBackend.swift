// OEngine — Spec 4 §14, the `RenderBackend` seam's v1 implementation: Metal.

import Foundation
import IOSurface
import Metal
import simd

public enum MetalBackendError: Error, Equatable {
    case noDevice
    case noCommandQueue
    case noShaderLibrary(String)
}

/// Spec 4 §4 step 3 — "Encode all channel passes into one command buffer;
/// encode all stack passes into a second; encode sink encodes into a third;
/// commit all three with GPU timestamps enabled." Spec 4 §5 — resources are
/// allocated on the control side, before use. Spec 4 §3 — on the render
/// thread the backend allocates nothing of its own, takes no lock and waits
/// for nothing: pipelines and textures are array reads, uniforms travel by
/// `setBytes`, and completion is polled from the command buffers' status.
public final class MetalBackend: RenderBackend, @unchecked Sendable {
    public let name = "metal"
    public let device: MTLDevice
    let queue: MTLCommandQueue
    /// Spec 4 §3 — the thumbnail job's own queue, so its work never queues
    /// behind or ahead of a tick's command buffers on the render queue.
    let auxQueue: MTLCommandQueue
    let library: MTLLibrary
    public let resources = ResourceTable(capacity: 4096)
    let pipelines: PipelineCache
    let log: EngineLog
    private let receipts: ReceiptRing
    private var nextToken: Int64 = 1
    private let blurScratch = BlurScratch()
    private let whiteMask: MTLTexture?
    /// Spec 4 §5 — a box samples a mip chain only on ticks it was generated.
    private let samplerWithMips: MTLSamplerState?
    private let samplerLevelZero: MTLSamplerState?
    let v210Rings = V210Rings()
    let lastGood = LastGoodFrames()
    public private(set) var missingPipelineCount = 0
    public private(set) var snapshotCount = 0
    public internal(set) var rebuildCount = 0

    /// Whether a Metal device exists on this machine.
    public static var isAvailable: Bool { MTLCreateSystemDefaultDevice() != nil }

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), log: EngineLog = EngineLog(category: "metal")) throws {
        guard let device else { throw MetalBackendError.noDevice }
        guard let queue = device.makeCommandQueue(), let auxQueue = device.makeCommandQueue() else { throw MetalBackendError.noCommandQueue }
        self.device = device
        self.queue = queue
        self.auxQueue = auxQueue
        self.log = log
        // Spec 4 §14 — the shaders compiled by the MetalCompiler plugin into the module's bundle.
        guard let url = Bundle.module.url(forResource: "default", withExtension: "metallib") else {
            throw MetalBackendError.noShaderLibrary("default.metallib is not in the resource bundle")
        }
        do {
            library = try device.makeLibrary(URL: url)
        } catch {
            throw MetalBackendError.noShaderLibrary("\(error)")
        }
        pipelines = PipelineCache(device: device, library: library)
        receipts = ReceiptRing()
        let maskDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        maskDescriptor.usage = .shaderRead
        whiteMask = device.makeTexture(descriptor: maskDescriptor)
        var white: UInt8 = 255
        whiteMask?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 1)
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        samplerDescriptor.normalizedCoordinates = true
        samplerDescriptor.mipFilter = .linear
        samplerWithMips = device.makeSamplerState(descriptor: samplerDescriptor)
        samplerDescriptor.mipFilter = .notMipmapped
        samplerLevelZero = device.makeSamplerState(descriptor: samplerDescriptor)
        try pipelines.ensureBlur()
        try pipelines.ensureDownscale()
        try pipelines.ensurePicture()
        queue.label = "o.engine.render"
        auxQueue.label = "o.engine.aux"
    }

    // MARK: - Resources (Spec 4 §5)

    public func makeTexture(_ descriptor: TextureDescriptor) -> TextureHandle {
        let made: MTLTexture?
        switch descriptor.role {
        case .preview, .thumbnail:
            // Spec 4 §10 — "small BGRA8 sRGB textures ..., backed by IOSurfaces".
            made = MetalBackend.makeSurfaceTexture(device: device, width: max(1, descriptor.size.width), height: max(1, descriptor.size.height))
        default:
            made = device.makeTexture(descriptor: MetalBackend.metalDescriptor(for: descriptor))
        }
        guard let texture = made else {
            log.error("could not allocate \(descriptor.role.rawValue) texture \(descriptor.size.width)x\(descriptor.size.height)")
            return .none
        }
        texture.label = descriptor.label
        return resources.allocate(texture, descriptor: descriptor)
    }

    /// Spec 4 §10 — a BGRA8 sRGB texture over an IOSurface the operator app
    /// can map in its own process: "zero-copy, no encoding, no network".
    static func makeSurfaceTexture(device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
        let properties: [IOSurfacePropertyKey: Any] = [
            .width: width,
            .height: height,
            .bytesPerElement: 4,
            .pixelFormat: UInt32(0x42475241),   // 'BGRA'
        ]
        guard let surface = IOSurface(properties: properties) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d, iosurface: surface, plane: 0)
    }

    /// Spec 4 §10 — the id of the IOSurface behind a preview or thumbnail
    /// texture, which the app maps over the local Mach connection.
    public func surfaceID(of handle: TextureHandle) -> UInt32? {
        guard let surface = texture(handle)?.iosurface else { return nil }
        return IOSurfaceGetID(surface)
    }

    static func metalDescriptor(for descriptor: TextureDescriptor) -> MTLTextureDescriptor {
        let d = MTLTextureDescriptor()
        d.textureType = .type2D
        d.width = max(1, descriptor.size.width)
        d.height = max(1, descriptor.size.height)
        switch descriptor.role {
        case .channel, .stack, .still, .blurScratch:
            d.pixelFormat = .rgba16Float
            d.storageMode = .private
            d.usage = [.renderTarget, .shaderRead]
        case .textLine, .poster:
            d.pixelFormat = .bgra8Unorm_srgb
            d.storageMode = .shared
            d.usage = [.shaderRead]
        case .preview, .thumbnail:
            // Made over an IOSurface in `makeTexture`; this descriptor is the plain fallback.
            d.pixelFormat = .bgra8Unorm_srgb
            d.storageMode = .shared
            d.usage = [.renderTarget, .shaderRead]
        }
        if descriptor.mipmapped {
            d.mipmapLevelCount = max(1, Int(floor(log2(Double(max(d.width, d.height))))) + 1)
        }
        return d
    }

    func texture(_ handle: TextureHandle) -> MTLTexture? {
        resources.object(handle) as? MTLTexture
    }

    // MARK: - Prepare (control side)

    /// The scratch textures made so far, for the tests of when they are made.
    var scratchTexturesMade: Int { blurScratch.made }

    /// The size of a blurring channel's scratch pair, for the tests.
    func blurScratchSize(channel: Int) -> PixelSize? {
        blurScratch.textures(channel: channel).map { PixelSize(width: $0.a.width, height: $0.a.height) }
    }

    /// Spec 4 §7 — every variant the plan needs exists before the render
    /// thread sees the plan; blur scratch textures exist for channels that
    /// blur, and a gamma-blend stack's scratch exists at the stack's size
    /// (Spec 4 §5: "Never on the render thread").
    public func prepare(_ plan: FramePlan) {
        prepare(plan, offline: false)
    }

    /// `offline` is the thumbnail job's render, on its own thread: it needs
    /// the pipelines, and its stack's scratch is its own (`renderOffline`).
    func prepare(_ plan: FramePlan, offline: Bool) {
        if !offline { blurScratch.beginPlan() }
        for pass in plan.channelPasses {
            do {
                try pipelines.ensureChannel(MetalBackend.variant(for: pass))
                if pass.grade.blur > 0 {
                    try pipelines.ensureChannel(ChannelVariant(incoming: pass.incoming.layout, outgoing: nil, transition: .cut, grade: false))
                    blurScratch.ensure(channel: pass.channel, size: pass.size, device: device)
                }
            } catch {
                log.error("pipeline for channel \(pass.channel): \(error)")
            }
        }
        for pass in plan.stackPasses {
            for box in pass.boxes {
                do { try pipelines.ensureBox(BoxVariant(grade: box.grade != nil, gammaBlend: pass.gammaBlend)) } catch { log.error("box pipeline: \(error)") }
            }
            if pass.gammaBlend {
                do { try pipelines.ensureLinearize() } catch { log.error("linearize pipeline: \(error)") }
                // The scratch is the size of the texture the pass draws into, which a rebuild can change (Spec 4 §5).
                if !offline, let target = texture(pass.target) {
                    blurScratch.ensureStack(stack: pass.stack, size: PixelSize(width: target.width, height: target.height), device: device)
                }
            }
        }
        for pass in plan.sinkPasses {
            do { try pipelines.ensureEncode(pass.encode, weave: pass.weaves, limited: pass.limited) } catch { log.error("encode pipeline \(pass.encode.rawValue): \(error)") }
        }
        if !plan.auxPasses.isEmpty {
            do { try pipelines.ensureDownscale() } catch { log.error("downscale pipeline: \(error)") }
            do { try pipelines.ensurePicture() } catch { log.error("picture pipeline: \(error)") }
        }
    }

    /// Spec 4 §7 — "compiled at launch into a small pipeline cache, so the
    /// per-tick work is a pipeline lookup": every channel variant the layouts
    /// can need (each as incoming, each pair as a dissolve or a fade, with and
    /// without a grade), the box variants, the linearize pass and the encodes.
    /// Returns how many pipelines exist afterwards.
    @discardableResult
    public func warmUp(layouts: [SourceLayout] = [.nv12, .p010, .yuv422p10, .rgba16, .linearRGBA16]) -> Int {
        var count = 0
        func ensure(_ variant: ChannelVariant) {
            do {
                try pipelines.ensureChannel(variant)
                count += 1
            } catch {
                log.error("warm-up: channel pipeline \(variant): \(error)")
            }
        }
        for grade in [false, true] {
            for incoming in layouts {
                ensure(ChannelVariant(incoming: incoming, outgoing: nil, transition: .cut, grade: grade))
                // Spec 4 §7 — a transition onto an empty channel mixes from nothing: built now, never mid-show.
                for transition in [TransitionVariant.dissolve, .fadeThroughColor] {
                    ensure(ChannelVariant(incoming: incoming, outgoing: nil, transition: transition, grade: grade))
                }
                for outgoing in layouts {
                    for transition in [TransitionVariant.dissolve, .fadeThroughColor] {
                        ensure(ChannelVariant(incoming: incoming, outgoing: outgoing, transition: transition, grade: grade))
                    }
                }
            }
            for outgoing in layouts {
                for transition in [TransitionVariant.dissolve, .fadeThroughColor] {
                    ensure(ChannelVariant(incoming: nil, outgoing: outgoing, transition: transition, grade: grade))
                }
            }
            ensure(ChannelVariant(incoming: nil, outgoing: nil, transition: .cut, grade: grade))
        }
        for grade in [false, true] {
            for gammaBlend in [false, true] {
                do { try pipelines.ensureBox(BoxVariant(grade: grade, gammaBlend: gammaBlend)) } catch { log.error("warm-up: box pipeline: \(error)") }
            }
        }
        do { try pipelines.ensureLinearize() } catch { log.error("warm-up: linearize: \(error)") }
        do { try pipelines.ensureDownscale() } catch { log.error("warm-up: downscale: \(error)") }
        for kind in [EncodeKind.display10Bit, .v210, .v210Interlaced, .capture] {
            do { try pipelines.ensureEncode(kind) } catch { log.error("warm-up: encode \(kind.rawValue): \(error)") }
        }
        do { try pipelines.ensureEncode(.capture, weave: true) } catch { log.error("warm-up: encode capture weave: \(error)") }
        return count
    }

    static func variant(for pass: ChannelPass) -> ChannelVariant {
        let transition: TransitionVariant = pass.transition.map { BuiltInTransition($0.type).variant } ?? .cut
        let incoming: SourceLayout? = pass.grade.blur > 0 ? .linearRGBA16 : (pass.incoming.source == .none ? nil : pass.incoming.layout)
        let outgoing: SourceLayout? = transition == .cut ? nil : pass.outgoing.map { $0.source == .none ? nil : $0.layout } ?? nil
        var graded = pass.grade
        graded.blur = 0
        return ChannelVariant(incoming: incoming, outgoing: outgoing, transition: transition, grade: !graded.isIdentity)
    }

    // MARK: - Encode (render thread)

    public func encode(_ tick: TickTime, plan: FramePlan, picks: PickedFrames, options: EncodeOptions) -> EncodeReceipt {
        let token = nextToken
        nextToken += 1
        var slot = ReceiptSlot(token: token)

        // Spec 4 §4 step 5 — under pressure the aux-only passes (a stack rendering for its preview alone, and the
        // channels only it samples) are skipped with the aux passes.
        if !plan.channelPasses.isEmpty, let buffer = queue.makeCommandBuffer() {
            buffer.label = "channels \(tick.tick)"
            for (index, pass) in plan.channelPasses.enumerated() where index * 2 + 1 < picks.capacity && !(options.skipAux && pass.auxOnly) {
                encodeChannel(pass, picks: picks, index: index, into: buffer, options: options)
            }
            buffer.commit()
            slot.channel = buffer
        }
        if !plan.stackPasses.isEmpty, let buffer = queue.makeCommandBuffer() {
            buffer.label = "stacks \(tick.tick)"
            for pass in plan.stackPasses where !(options.skipAux && pass.auxOnly) { encodeStack(pass, into: buffer, offline: false) }
            buffer.commit()
            slot.stack = buffer
        }
        if !plan.sinkPasses.isEmpty || (!options.skipAux && !plan.auxPasses.isEmpty), let buffer = queue.makeCommandBuffer() {
            buffer.label = "sinks \(tick.tick)"
            for pass in plan.sinkPasses { encodeSink(pass, into: buffer) }
            if !options.skipAux {
                for pass in plan.auxPasses { encodeAux(pass, into: buffer) }
            }
            buffer.commit()
            slot.sink = buffer
        }
        receipts.store(slot)
        return EncodeReceipt(tick: tick.tick, token: token)
    }

    /// Spec 4 §10 — a display sink "falls back to the newest completed frame"
    /// when the due one "is still on the GPU": for a display, a frame is done
    /// once its tick's channel and stack passes are, which draw the textures
    /// its encode reads. The tick's sink buffer (a DeckLink output's v210
    /// encode, the previews) isn't the display's to wait for: beside a card at
    /// 2160p30 that buffer took 13 to 15 ms, and waiting for it made the
    /// confidence screen repeat on every tick the card was due on (Adam's try
    /// of 2026-11-30; 8,445 repeats in ten minutes on the loop).
    public func picturesReady(of receipt: EncodeReceipt) -> Bool {
        guard let slot = receipts.slot(for: receipt.token) else { return false }
        return MetalBackend.picturesReady(in: slot)
    }

    /// The channel and stack buffers of a tick finished without error; a tick without one doesn't wait for it.
    static func picturesReady(in slot: ReceiptSlot) -> Bool {
        [slot.channel, slot.stack].allSatisfy { $0 == nil || $0?.status == .completed }
    }

    public func completion(of receipt: EncodeReceipt) -> GPUCompletion? {
        guard let slot = receipts.slot(for: receipt.token) else { return nil }
        var failed = false
        func timing(_ buffer: MTLCommandBuffer?) -> Int64? {
            guard let buffer else { return 0 }
            switch buffer.status {
            case .completed:
                return Int64(max(0, buffer.gpuEndTime - buffer.gpuStartTime) * 1_000_000_000)
            case .error:
                failed = true
                return 0
            default:
                return nil
            }
        }
        guard let channel = timing(slot.channel), let stack = timing(slot.stack), let sink = timing(slot.sink) else { return nil }
        return GPUCompletion(channelNs: channel, stackNs: stack, sinkNs: sink, failed: failed)
    }

    /// Harness: block until the tick's work is done. Never on the render thread.
    public func waitForCompletion(of receipt: EncodeReceipt) {
        guard let slot = receipts.slot(for: receipt.token) else { return }
        for command in [slot.channel, slot.stack, slot.sink].compactMap({ $0 }) {
            if !MetalBackend.waitBounded(command) { log.error("GPU work of tick \(receipt.tick) did not complete within the bound") }
        }
    }

    /// Harness and readback threads only, never the render thread: wait for a
    /// command buffer, bounded, so a GPU that never answers fails a test
    /// instead of hanging it. Polls the buffer's status.
    @discardableResult
    static func waitBounded(_ command: MTLCommandBuffer, seconds: Double = 30) -> Bool {
        let deadline = MonotonicClock.now().nanoseconds + Int64(seconds * 1_000_000_000)
        while command.status != .completed && command.status != .error {
            if MonotonicClock.now().nanoseconds > deadline { return false }
            usleep(200)
        }
        return command.status == .completed
    }

    // MARK: - The channel pass (Spec 4 §7)

    private struct BoundSource {
        var plane0: MTLTexture?
        var plane1: MTLTexture?
        var layout: SourceLayout
        var size: PixelSize
    }

    private func bind(_ binding: SourceBinding, pick: PickedFrame) -> BoundSource? {
        switch binding.source {
        case .none:
            return nil
        case .texture(let handle):
            guard let t = texture(handle) else { return nil }
            return BoundSource(plane0: t, plane1: nil, layout: binding.layout, size: PixelSize(width: t.width, height: t.height))
        case .instance:
            guard let plane0 = pick.plane0 as? MTLTexture else { return nil }
            return BoundSource(plane0: plane0, plane1: pick.plane1 as? MTLTexture, layout: pick.layout,
                               size: PixelSize(width: plane0.width, height: plane0.height))
        }
    }

    private func encodeChannel(_ pass: ChannelPass, picks: PickedFrames, index: Int, into buffer: MTLCommandBuffer, options: EncodeOptions) {
        guard let target = texture(pass.target) else { return }
        // Spec 4 §7 — an interrupted or restarted transition keeps the picture as it was: copy it first.
        if pass.snapshotOutgoing, let outgoing = pass.outgoing, case .texture(let handle) = outgoing.source, let snapshot = texture(handle),
           let blit = buffer.makeBlitCommandEncoder() {
            blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: target.width, height: target.height, depth: 1),
                      to: snapshot, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
            snapshotCount += 1
        }
        var incoming = bind(pass.incoming, pick: picks[index * 2])
        let outgoing = pass.outgoing.flatMap { bind($0, pick: picks[index * 2 + 1]) }
        var incomingLayout = pass.incoming.layout
        var incomingRange = pass.incoming.range
        // Spec 4 §7 — blur: a separable two-pass Gaussian at half resolution before stage 2.
        if pass.grade.blur > 0, !options.dropExtras, let source = incoming, let scratch = blurScratch.textures(channel: pass.channel) {
            encodeBlur(source: source, binding: pass.incoming, radius: pass.grade.blur, scratch: scratch, into: buffer)
            incoming = BoundSource(plane0: scratch.a, plane1: nil, layout: .linearRGBA16, size: source.size)
            incomingLayout = .linearRGBA16
            incomingRange = .full
        }
        let transition: TransitionVariant = pass.transition.map { BuiltInTransition($0.type).variant } ?? .cut
        var graded = pass.grade
        graded.blur = 0
        let variant = ChannelVariant(incoming: incoming == nil ? nil : incomingLayout,
                                     outgoing: transition == .cut ? nil : outgoing.map(\.layout), transition: transition, grade: !graded.isIdentity)
        guard let pipeline = pipelines.channelPipeline(variant) else {
            missingPipelineCount += 1
            return
        }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "channel \(pass.channel)"
        encoder.setRenderPipelineState(pipeline)
        var uniforms = ChannelUniforms()
        if let incoming {
            uniforms.incomingRect = MetalBackend.rect(ControlLoop.contentRect(source: incoming.size, channel: pass.size))
            uniforms.incomingRange = ColorMath.rangeExpansion(range: incomingRange, bits: ColorMath.bits(for: incomingLayout))
            uniforms.codeScales.x = ColorMath.codeScale(for: incomingLayout)
            uniforms.incomingMatrix = ColorMath.ycbcrToRGB(pass.incoming.matrix)
            uniforms.incomingPrimaries = ColorMath.primariesToRec709(pass.incoming.matrix)
            encoder.setFragmentTexture(incoming.plane0, index: 0)
            encoder.setFragmentTexture(incoming.plane1 ?? incoming.plane0, index: 1)
        }
        if let outgoing, let binding = pass.outgoing {
            uniforms.outgoingRect = MetalBackend.rect(ControlLoop.contentRect(source: outgoing.size, channel: pass.size))
            uniforms.outgoingRange = ColorMath.rangeExpansion(range: binding.range, bits: ColorMath.bits(for: outgoing.layout))
            uniforms.codeScales.y = ColorMath.codeScale(for: outgoing.layout)
            uniforms.outgoingMatrix = ColorMath.ycbcrToRGB(binding.matrix)
            uniforms.outgoingPrimaries = ColorMath.primariesToRec709(binding.matrix)
            encoder.setFragmentTexture(outgoing.plane0, index: 2)
            encoder.setFragmentTexture(outgoing.plane1 ?? outgoing.plane0, index: 3)
        }
        if let t = pass.transition {
            let parameters = BuiltInTransition(t.type).parameters(progress: t.progress, color: t.color)
            uniforms.transition.x = parameters.progress
            let c = parameters.color
            // Spec 1 §5 colors are sRGB; the fade color is "opaque and premultiplied" in linear light.
            uniforms.color = SIMD4(ColorMath.srgbDecode(c.r), ColorMath.srgbDecode(c.g), ColorMath.srgbDecode(c.b), 1)
        }
        uniforms.setGrade(graded)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ChannelUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        // Spec 4 §5 — mips only when a due stack samples below half scale, and not under pressure.
        if pass.generateMips, !options.dropExtras, target.mipmapLevelCount > 1, let blit = buffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: target)
            blit.endEncoding()
        }
    }

    static func rect(_ uv: UVRect) -> SIMD4<Float> { SIMD4(uv.u, uv.v, uv.width, uv.height) }

    /// Spec 4 §7 — stage 1 into the half-resolution scratch, then the two blur passes.
    private func encodeBlur(source: BoundSource, binding: SourceBinding, radius: Float, scratch: BlurScratch.Pair, into buffer: MTLCommandBuffer) {
        let convert = ChannelVariant(incoming: source.layout, outgoing: nil, transition: .cut, grade: false)
        guard let convertPipeline = pipelines.channelPipeline(convert),
              let horizontal = pipelines.blurPipeline(vertical: false), let vertical = pipelines.blurPipeline(vertical: true) else {
            missingPipelineCount += 1
            return
        }
        func pass(_ target: MTLTexture, _ pipeline: MTLRenderPipelineState, _ body: (MTLRenderCommandEncoder) -> Void) {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
            encoder.setRenderPipelineState(pipeline)
            body(encoder)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        pass(scratch.a, convertPipeline) { encoder in
            var uniforms = ChannelUniforms()
            uniforms.incomingRange = ColorMath.rangeExpansion(range: binding.range, bits: ColorMath.bits(for: source.layout))
            uniforms.codeScales.x = ColorMath.codeScale(for: source.layout)
            uniforms.incomingMatrix = ColorMath.ycbcrToRGB(binding.matrix)
            uniforms.incomingPrimaries = ColorMath.primariesToRec709(binding.matrix)
            encoder.setFragmentTexture(source.plane0, index: 0)
            encoder.setFragmentTexture(source.plane1 ?? source.plane0, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ChannelUniforms>.stride, index: 0)
        }
        let halfRadius = radius / 2
        var uniforms = BlurUniforms(params: SIMD4(halfRadius, 1 / Float(scratch.a.width), 1 / Float(scratch.a.height), 0))
        pass(scratch.b, horizontal) { encoder in
            encoder.setFragmentTexture(scratch.a, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<BlurUniforms>.stride, index: 0)
        }
        pass(scratch.a, vertical) { encoder in
            encoder.setFragmentTexture(scratch.b, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<BlurUniforms>.stride, index: 0)
        }
    }

    // MARK: - The stack pass (Spec 4 §9), the sink encode (Spec 4 §10), aux passes

    /// `offline` is the thumbnail job's render, on its own thread, which may
    /// make its scratch; the render thread only looks its own up.
    private func encodeStack(_ pass: StackPass, into buffer: MTLCommandBuffer, offline: Bool) {
        guard let target = texture(pass.target) else { return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        // Spec 4 §9 — "The pass begins by clearing to the stack's base: opaque black or transparent."
        descriptor.colorAttachments[0].clearColor = pass.base == .black ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1) : MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "stack \(pass.stack)"
        let size = SIMD2<Float>(Float(target.width), Float(target.height))
        for box in pass.boxes where box.isDrawn {
            let variant = BoxVariant(grade: box.grade != nil, gammaBlend: pass.gammaBlend)
            guard let pipeline = pipelines.boxPipeline(variant) else {
                missingPipelineCount += 1
                continue
            }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(whiteMask, index: 1)
            if let transition = box.transition, transition.type == .dissolve {
                drawContent(transition.outgoing, box: box, opacity: box.opacity * (1 - transition.progress), size: size, encoder: encoder)
                drawContent(box.content, box: box, opacity: box.opacity * transition.progress, size: size, encoder: encoder)
            } else {
                drawContent(box.content, box: box, opacity: box.opacity, size: size, encoder: encoder)
            }
        }
        encoder.endEncoding()
        // Spec 4 §9 — gamma blend: "the final stack pass output is linearized again for the sink". The scratch
        // was made when the plan was prepared; with none of this size the pass is left as drawn for this tick
        // rather than a texture made here (Spec 4 §5).
        let targetSize = PixelSize(width: target.width, height: target.height)
        let scratch = !pass.gammaBlend ? nil
            : offline ? blurScratch.offlineScratch(size: targetSize, device: device) : blurScratch.stackScratch(stack: pass.stack, size: targetSize)
        if pass.gammaBlend, let linearize = pipelines.linearizePipeline, let scratch {
            if let blit = buffer.makeBlitCommandEncoder() {
                blit.copy(from: target, to: scratch)
                blit.endEncoding()
            }
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = target
            d.colorAttachments[0].loadAction = .dontCare
            d.colorAttachments[0].storeAction = .store
            if let e = buffer.makeRenderCommandEncoder(descriptor: d) {
                e.setRenderPipelineState(linearize)
                e.setFragmentTexture(scratch, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.endEncoding()
            }
        }
    }

    private func drawContent(_ content: BoxContent, box: ResolvedBox, opacity: Float, size: SIMD2<Float>, encoder: MTLRenderCommandEncoder) {
        guard opacity > 0 else { return }
        switch content {
        case .pixels(let quad):
            guard let t = texture(quad.texture) else { return }
            drawQuad(texture: t, frame: quad.frame, uv: quad.uv, opacity: opacity, grade: box.grade, size: size, mips: quad.mips, encoder: encoder)
        case .lines(let lines):
            for line in lines {
                guard let t = texture(line.texture) else { continue }
                drawQuad(texture: t, frame: line.frame, uv: .full, opacity: opacity, grade: box.grade, size: size, mips: false, encoder: encoder)
            }
        }
    }

    private func drawQuad(texture: MTLTexture, frame: PixelRect, uv: UVRect, opacity: Float, grade: GradeParameters?, size: SIMD2<Float>,
                          mips: Bool, encoder: MTLRenderCommandEncoder) {
        var uniforms = StackUniforms(
            frame: SIMD4(frame.x / size.x * 2 - 1, 1 - (frame.y + frame.height) / size.y * 2, frame.width / size.x * 2, frame.height / size.y * 2),
            uv: SIMD4(uv.u, uv.v, uv.width, uv.height), opacity: SIMD4(opacity, 0, 0, 0),
            gradeA: SIMD4(1, 0, 1, 1), tint: SIMD4(0, 0, 0, 0), hue: matrix_identity_float3x3)
        if let grade { uniforms.setGrade(grade) }
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StackUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StackUniforms>.stride, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(mips && texture.mipmapLevelCount > 1 ? samplerWithMips : samplerLevelZero, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func encodeSink(_ pass: SinkPass, into buffer: MTLCommandBuffer) {
        switch pass.encode {
        case .display10Bit:
            // Spec 4 §10 — the display sink encodes into its drawable on its own thread.
            break
        case .v210, .v210Interlaced:
            // Spec 4 §10 — v210 into the DeckLink ring's shared buffer, scheduled by the sink's thread; woven when interlaced.
            encodeV210(pass, into: buffer)
        case .capture:
            guard let stack = texture(pass.stack),
                  let target = captureTargets.target(output: pass.output, size: PixelSize(width: stack.width, height: stack.height), device: device),
                  let pipeline = pipelines.encodePipeline(.capture, weave: pass.weaves) else { return }
            encodeMix(pass, stack: stack, target: target, pipeline: pipeline, into: buffer)
        }
    }

    let captureTargets = CaptureTargets()

    /// Spec 4 §10 — the shared encode pass: mix with the second texture, transfer function, pixel format.
    func encodeMix(_ pass: SinkPass, stack: MTLTexture, target: MTLTexture, pipeline: MTLRenderPipelineState, into buffer: MTLCommandBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "encode output \(pass.output)\(pass.weaves ? " woven" : "")"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(stack, index: 0)
        var uniforms = EncodeUniforms(mix: SIMD4(pass.mix, 0, 0, 0), size: SIMD4(Float(target.width), Float(target.height), 0, 0))
        func bind(_ second: SecondTexture, stack: MTLTexture, index: Int) {
            switch second {
            case .none:
                encoder.setFragmentTexture(stack, index: index)
            case .black:
                uniforms.mix.y = 1
                uniforms.mix.z = 1
                encoder.setFragmentTexture(stack, index: index)
            case .stack(let handle):
                uniforms.mix.y = 1
                encoder.setFragmentTexture(texture(handle) ?? stack, index: index)
            }
        }
        bind(pass.second, stack: stack, index: 1)
        // Spec 4 §10 — the weave's first field, when there is one; otherwise the same textures again.
        if let first = pass.firstField, let firstStack = texture(first.stack) {
            encoder.setFragmentTexture(firstStack, index: 2)
            bind(first.second, stack: firstStack, index: 3)
        } else {
            encoder.setFragmentTexture(stack, index: 2)
            encoder.setFragmentTexture(stack, index: 3)
        }
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<EncodeUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Spec 4 §10 — "Aux passes downscale the stack textures into small BGRA8
    /// sRGB textures at most 30 times a second, backed by IOSurfaces."
    private func encodeAux(_ pass: AuxPass, into buffer: MTLCommandBuffer) {
        guard let source = texture(pass.source), let target = texture(pass.target) else { return }
        if pass.kind == .picture {
            encodePicture(source: source, target: target, clear: pass.clear, into: buffer)
        } else {
            encodeDownscale(source: source, target: target, into: buffer, label: "preview stack \(pass.stack)")
        }
    }

    /// Spec 4 §10, Spec 10 §2 — the channel picture: "its channel texture fit into 256 by 144 over black, filtered in
    /// one pass so it doesn't alias", "without a mip chain". Every target pixel inside the fitted picture is the
    /// mean of the block of the channel's pixels it covers; outside it, and for a channel whose media is missing
    /// (`clear`), the picture is black.
    func encodePicture(source: MTLTexture, target: MTLTexture, clear: Bool, into buffer: MTLCommandBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "channel picture"
        defer { encoder.endEncoding() }
        guard !clear else { return }
        guard let pipeline = pipelines.picturePipeline else {
            missingPipelineCount += 1
            return
        }
        var uniforms = MetalBackend.pictureUniforms(source: PixelSize(width: source.width, height: source.height),
                                                    target: PixelSize(width: target.width, height: target.height))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PictureUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    /// Where a channel's texture lands in its picture, and how many of its pixels each picture pixel takes in: the
    /// texture keeps its shape, centered, and the taps cover the block of source pixels one picture pixel stands for.
    static func pictureUniforms(source: PixelSize, target: PixelSize) -> PictureUniforms {
        let sw = Float(max(1, source.width)), sh = Float(max(1, source.height))
        let tw = Float(max(1, target.width)), th = Float(max(1, target.height))
        let scale = min(tw / sw, th / sh)
        let width = sw * scale / tw, height = sh * scale / th
        let across = min(32, max(1, Int((1 / scale).rounded(.up)))), down = across
        return PictureUniforms(fit: SIMD4((1 - width) / 2, (1 - height) / 2, width, height),
                               taps: SIMD4(Float(across), Float(down), 1 / sw, 1 / sh))
    }

    /// Spec 10 §2 — "each stack's preview as three IOSurfaces, sent as Mach ports": the surface behind a preview or
    /// picture texture.
    public func surface(of handle: TextureHandle) -> IOSurfaceRef? {
        texture(handle)?.iosurface
    }

    /// The box-filter downscale of `source` into `target`, at whatever ratio
    /// the two sizes make (1:1 for a thumbnail landing in its texture).
    func encodeDownscale(source: MTLTexture, target: MTLTexture, into buffer: MTLCommandBuffer, label: String) {
        guard let pipeline = pipelines.downscalePipeline else {
            missingPipelineCount += 1
            return
        }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = label
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        let across = max(1, (source.width + target.width - 1) / max(1, target.width))
        let down = max(1, (source.height + target.height - 1) / max(1, target.height))
        var uniforms = DownscaleUniforms(taps: SIMD4(Float(across), Float(down), 1 / Float(max(1, source.width)), 1 / Float(max(1, source.height))))
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DownscaleUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Spec 4 §10 — the thumbnail job's render, off the render thread on the
    /// aux queue: the stack pass into a scratch stack texture, then the pass
    /// into the thumbnail's BGRA8 sRGB texture; waits, bounded. Returns false
    /// when the GPU did not finish in time.
    public func renderOffline(_ pass: StackPass, into target: TextureHandle) -> Bool {
        prepare(FramePlan(frame: 0, stackPasses: [pass], auxPasses: [AuxPass(kind: .thumbnail, stack: pass.stack, source: pass.target, target: target)]),
                offline: true)
        guard let stack = texture(pass.target), let thumbnail = texture(target), let buffer = auxQueue.makeCommandBuffer() else { return false }
        buffer.label = "thumbnail stack \(pass.stack)"
        encodeStack(pass, into: buffer, offline: true)
        encodeDownscale(source: stack, target: thumbnail, into: buffer, label: "thumbnail")
        buffer.commit()
        return MetalBackend.waitBounded(buffer)
    }

    /// Spec 11 §3 — the `render` query's grade picture, "The item's poster or
    /// still through the grade": one channel pass off the render thread, on
    /// the thumbnail job's thread and the aux queue, its source a texture (a
    /// poster or a still), never a decoded instance. Waits, bounded; false
    /// when the GPU did not finish in time. The pass names a channel number
    /// no live channel has, so a blur's scratch pair is its own.
    public func renderOfflineChannel(_ pass: ChannelPass) -> Bool {
        prepare(FramePlan(frame: 0, channelPasses: [pass]), offline: true)
        guard let buffer = auxQueue.makeCommandBuffer() else { return false }
        buffer.label = "render channel \(pass.channel)"
        encodeChannel(pass, picks: PickedFrames(capacity: 2), index: 0, into: buffer, options: EncodeOptions())
        buffer.commit()
        return MetalBackend.waitBounded(buffer)
    }

    // MARK: - Harness and control side (Spec 4 §14, §16)

    public func readback(_ handle: TextureHandle) -> CapturedFrame? {
        guard let texture = texture(handle) else { return nil }
        return readback(texture: texture)
    }

    /// Spec 4 §14 — the harness's capturing sink reads the encode pass's
    /// output for an output number.
    public func readbackCapture(output: Int) -> CapturedFrame? {
        guard let texture = captureTargets.existing(output: output) else { return nil }
        return readback(texture: texture)
    }

    func readback(texture: MTLTexture) -> CapturedFrame? {
        var frame = CapturedFrame(width: 0, height: 0)
        var staging: MTLBuffer?
        return readback(texture: texture, into: &frame, staging: &staging) ? frame : nil
    }

    /// Harness and the thumbnail job: the bytes of a BGRA8 sRGB texture (a
    /// preview, a thumbnail), top row first, after waiting for the GPU.
    public func readbackBGRA8(_ handle: TextureHandle) -> (bytes: Data, width: Int, height: Int)? {
        guard let texture = texture(handle), texture.pixelFormat == .bgra8Unorm_srgb || texture.pixelFormat == .bgra8Unorm else { return nil }
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4
        let length = bytesPerRow * height
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared), let command = auxQueue.makeCommandBuffer(),
              let blit = command.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: length)
        blit.endEncoding()
        command.commit()
        guard MetalBackend.waitBounded(command) else {
            log.error("readback of \(texture.label ?? "a texture") did not complete within the bound")
            return nil
        }
        return (Data(bytes: buffer.contents(), count: length), width, height)
    }

    /// Harness: a BGRA8 sRGB texture as premultiplied linear pixels, the way
    /// the goldens compare.
    public func readback8(_ handle: TextureHandle) -> CapturedFrame? {
        guard let read = readbackBGRA8(handle) else { return nil }
        return MetalBackend.linearFrame(bgra8: read.bytes, width: read.width, height: read.height)
    }

    /// A premultiplied BGRA8 sRGB bitmap as premultiplied linear pixels.
    static func linearFrame(bgra8 bytes: Data, width: Int, height: Int) -> CapturedFrame {
        var frame = CapturedFrame(width: width, height: height)
        bytes.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<min(width * height, p.count / 4) {
                frame.pixels[i] = LinearPixel(r: ColorMath.srgbDecode(Float(p[i * 4 + 2]) / 255), g: ColorMath.srgbDecode(Float(p[i * 4 + 1]) / 255),
                                              b: ColorMath.srgbDecode(Float(p[i * 4]) / 255), a: Float(p[i * 4 + 3]) / 255)
            }
        }
        return frame
    }

    /// Read a texture back into `frame`, reusing its pixel storage and the
    /// `staging` buffer when the sizes still fit, so a caller that reads back
    /// every second (the last-good copies, Spec 4 §12) allocates nothing after
    /// its first pass. The spike's soak swung by 30 MB a second without this.
    func readback(texture: MTLTexture, into frame: inout CapturedFrame, staging: inout MTLBuffer?) -> Bool {
        guard texture.pixelFormat == .rgba16Float else { return false }
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 8
        let length = bytesPerRow * height
        if staging == nil || staging?.length != length {
            staging = device.makeBuffer(length: length, options: .storageModeShared)
        }
        guard let buffer = staging, let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { return false }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: length)
        blit.endEncoding()
        command.commit()
        guard MetalBackend.waitBounded(command) else {
            log.error("readback of \(texture.label ?? "a texture") did not complete within the bound")
            return false
        }
        if frame.width != width || frame.height != height {
            frame = CapturedFrame(width: width, height: height)
        }
        let halves = buffer.contents().bindMemory(to: Float16.self, capacity: width * height * 4)
        frame.pixels.withUnsafeMutableBufferPointer { pixels in
            for i in 0..<(width * height) {
                pixels[i] = LinearPixel(r: Float(halves[i * 4]), g: Float(halves[i * 4 + 1]), b: Float(halves[i * 4 + 2]), a: Float(halves[i * 4 + 3]))
            }
        }
        return true
    }

    public func makeStill(_ frame: CapturedFrame, label: String) -> TextureHandle {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, frame.width), height: max(1, frame.height), mipmapped: true)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { return .none }
        texture.label = label
        MetalBackend.upload(frame, into: texture)
        generateMipmaps(texture)
        return resources.allocate(texture, descriptor: TextureDescriptor(role: .still, size: PixelSize(width: frame.width, height: frame.height), mipmapped: true, label: label))
    }

    static func upload(_ frame: CapturedFrame, into texture: MTLTexture) {
        var halves = [Float16](repeating: 0, count: frame.width * frame.height * 4)
        for i in 0..<frame.pixels.count {
            let p = frame.pixels[i]
            halves[i * 4] = Float16(p.r)
            halves[i * 4 + 1] = Float16(p.g)
            halves[i * 4 + 2] = Float16(p.b)
            halves[i * 4 + 3] = Float16(p.a)
        }
        halves.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, frame.width, frame.height), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: frame.width * 8)
        }
    }

    /// Control side: build the mip chain of a texture and wait.
    public func generateMipmaps(_ texture: MTLTexture) {
        guard texture.mipmapLevelCount > 1, let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        command.commit()
        MetalBackend.waitBounded(command)
    }

    /// A texture the decoder would hand over, from raw plane bytes.
    public func makePlanes(layout: SourceLayout, size: PixelSize, planes: [Data]) -> PickedFrame? {
        func make(_ format: MTLPixelFormat, _ width: Int, _ height: Int, _ bytes: Data, _ bytesPerPixel: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, width), height: max(1, height), mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            guard let t = device.makeTexture(descriptor: d), bytes.count >= width * height * bytesPerPixel else { return nil }
            bytes.withUnsafeBytes { raw in
                t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: width * bytesPerPixel)
            }
            return t
        }
        var frame = PickedFrame()
        frame.layout = layout
        switch layout {
        case .nv12:
            guard planes.count == 2 else { return nil }
            frame.plane0 = make(.r8Unorm, size.width, size.height, planes[0], 1)
            frame.plane1 = make(.rg8Unorm, size.width / 2, size.height / 2, planes[1], 2)
        case .p010:
            guard planes.count == 2 else { return nil }
            frame.plane0 = make(.r16Unorm, size.width, size.height, planes[0], 2)
            frame.plane1 = make(.rg16Unorm, size.width / 2, size.height / 2, planes[1], 4)
        case .yuv422p10:
            guard planes.count == 2 else { return nil }
            frame.plane0 = make(.r16Unorm, size.width, size.height, planes[0], 2)
            frame.plane1 = make(.rg16Unorm, size.width / 2, size.height, planes[1], 4)
        case .rgba16, .linearRGBA16, .finished:
            guard planes.count == 1 else { return nil }
            frame.plane0 = make(.rgba16Float, size.width, size.height, planes[0], 8)
        case .bgra8sRGB:
            guard planes.count == 1 else { return nil }
            frame.plane0 = make(.bgra8Unorm_srgb, size.width, size.height, planes[0], 4)
        }
        return frame.plane0 == nil ? nil : frame
    }

    /// Control side: upload a BGRA8 sRGB premultiplied bitmap into a texture handle's texture.
    public func upload(bgra8 bytes: Data, bytesPerRow: Int, into handle: TextureHandle) {
        guard let texture = texture(handle), bytes.count >= bytesPerRow * texture.height else { return }
        bytes.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: bytesPerRow)
        }
    }
}

/// The three command buffers of a tick, kept until their completion is read.
struct ReceiptSlot {
    var token: Int64
    var channel: MTLCommandBuffer?
    var stack: MTLCommandBuffer?
    var sink: MTLCommandBuffer?

    init(token: Int64) {
        self.token = token
    }
}

/// A fixed ring of recent receipts: written by the render thread, read by it
/// and by the harness.
final class ReceiptRing: @unchecked Sendable {
    static let depth = 8
    private let slots: UnsafeMutablePointer<ReceiptSlot>

    init() {
        slots = UnsafeMutablePointer<ReceiptSlot>.allocate(capacity: ReceiptRing.depth)
        slots.initialize(repeating: ReceiptSlot(token: 0), count: ReceiptRing.depth)
    }

    deinit {
        slots.deinitialize(count: ReceiptRing.depth)
        slots.deallocate()
    }

    func store(_ slot: ReceiptSlot) {
        slots[Int(slot.token % Int64(ReceiptRing.depth))] = slot
    }

    func slot(for token: Int64) -> ReceiptSlot? {
        let slot = slots[Int(token % Int64(ReceiptRing.depth))]
        return slot.token == token ? slot : nil
    }
}

/// Spec 4 §7 — the half-resolution scratch pair of a blurring channel, and a
/// full-size scratch for gamma-blend stacks. Allocated on the control side in
/// `prepare`, read on the render thread, which makes none (Spec 4 §5: "Never
/// on the render thread"). A channel or a stack can change size between
/// ticks (Spec 4 §5), so a pair follows its channel's size, and a stack has a
/// scratch for each size a plan was prepared at: a plan from before the
/// change, still to be encoded, finds its own. A size no plan has asked for
/// in about ten seconds of plans goes. The thumbnail job's render, on its
/// own thread at its own size, has one scratch of its own.
final class BlurScratch: @unchecked Sendable {
    struct Pair {
        var a: MTLTexture
        var b: MTLTexture
    }

    private struct StackKey: Hashable {
        var stack: Int
        var width: Int
        var height: Int
    }

    private let lock = NSLock()
    private var pairs: [Int: Pair] = [:]
    private var stacks: [StackKey: (texture: MTLTexture, asked: UInt64)] = [:]
    private var offline: MTLTexture?
    private var plans: UInt64 = 0
    private var count = 0
    /// How many plans a stack's scratch outlives the last one that asked for it.
    static let keptPlans: UInt64 = 600

    /// The textures made so far.
    var made: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    /// Control side: a live plan is being prepared.
    func beginPlan() {
        lock.lock()
        defer { lock.unlock() }
        plans += 1
        guard plans % 64 == 0 else { return }
        stacks = stacks.filter { plans - $0.value.asked < BlurScratch.keptPlans }
    }

    func ensure(channel: Int, size: PixelSize, device: MTLDevice) {
        let width = max(1, size.width / 2)
        let height = max(1, size.height / 2)
        lock.lock()
        defer { lock.unlock() }
        if let pair = pairs[channel], pair.a.width == width, pair.a.height == height { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d) else { return }
        a.label = "blur scratch a \(channel)"
        b.label = "blur scratch b \(channel)"
        pairs[channel] = Pair(a: a, b: b)
        count += 2
    }

    func textures(channel: Int) -> Pair? {
        lock.lock()
        defer { lock.unlock() }
        return pairs[channel]
    }

    private static func make(size: PixelSize, device: MTLDevice, label: String) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, size.width), height: max(1, size.height), mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .private
        let texture = device.makeTexture(descriptor: d)
        texture?.label = label
        return texture
    }

    /// Control side, in `prepare`: the scratch of a gamma-blend stack at the size its plan draws it.
    func ensureStack(stack: Int, size: PixelSize, device: MTLDevice) {
        let key = StackKey(stack: stack, width: size.width, height: size.height)
        lock.lock()
        defer { lock.unlock() }
        if stacks[key] != nil {
            stacks[key]?.asked = plans
            return
        }
        guard let texture = BlurScratch.make(size: size, device: device, label: "gamma scratch \(stack)") else { return }
        stacks[key] = (texture, plans)
        count += 1
    }

    /// Render thread: the scratch made for this stack at this size, or nil. Never makes one.
    func stackScratch(stack: Int, size: PixelSize) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        return stacks[StackKey(stack: stack, width: size.width, height: size.height)]?.texture
    }

    /// The thumbnail job's thread: its one scratch, made again when it renders at another size.
    func offlineScratch(size: PixelSize, device: MTLDevice) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        if let offline, offline.width == size.width, offline.height == size.height { return offline }
        offline = BlurScratch.make(size: size, device: device, label: "gamma scratch, offline")
        if offline != nil { count += 1 }
        return offline
    }
}

/// Spec 4 §14 — the capturing sink's encode targets, one per output.
final class CaptureTargets: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [Int: MTLTexture] = [:]

    func target(output: Int, size: PixelSize, device: MTLDevice) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        if let existing = targets[output], existing.width == size.width, existing.height == size.height { return existing }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, size.width), height: max(1, size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.label = "capture output \(output)"
        targets[output] = t
        return t
    }

    func existing(output: Int) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        return targets[output]
    }
}
