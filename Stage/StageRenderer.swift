import Foundation
import Metal
import simd

/// Everything one picture needs. `StageScene` fills it, `StageRenderer` draws it.
struct StageFrame {
    var uniforms = StageUniforms()
    var parts: [StagePart] = []
    var flows: [StageFlow] = []
    var wires: [StageLine] = []     // energy lines that only exist right now, like the pin being traced
    var leaders: [StageLeader] = []
    var comets: [StageComet] = []
    var history = [simd_float4](repeating: .zero, count: Int(STAGE_HISTORY)), rows = 0
}

/// Draws the living drawing. No UIKit here, so the same code renders on the phone and in the look development tool on the Mac.
final class StageRenderer {
    #if targetEnvironment(simulator)
    static let scene = MTLPixelFormat.rgba16Float // the simulator cannot draw into the smaller one
    #else
    static let scene = MTLPixelFormat.rgb9e5Float // half the memory, and nothing here needs transparency
    #endif
    static let depth = MTLPixelFormat.depth32Float
    static let cometParticles = 90, bloomLevels = 5, inFlight = 3

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let twin: Twin
    private let vertices: MTLBuffer, indices: MTLBuffer, lines: MTLBuffer, energy: MTLBuffer
    private let plates: [MTLTexture]
    private let paper, solid, fading, ink, flow, leader, comet, ground, ridge, down, up, finish: MTLRenderPipelineState
    private let writes: MTLDepthStencilState, tests: MTLDepthStencilState, ignores: MTLDepthStencilState

    // Three frames can be in flight, each with its own slice of this buffer.
    private let ring: MTLBuffer
    private let slice = 192 * 1024
    private var turn = 0
    private let ready = DispatchSemaphore(value: StageRenderer.inFlight)

    private var size = (width: 0, height: 0)
    private var multisampled: MTLTexture!, depthTexture: MTLTexture!, resolved: MTLTexture!
    private var levels: [MTLTexture] = []

    init(device: MTLDevice, library: MTLLibrary, output: MTLPixelFormat, twin: Twin) throws {
        self.device = device
        self.twin = twin
        queue = device.makeCommandQueue()!
        let d = twin.draft
        func buffer<T>(_ a: [T]) -> MTLBuffer { a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! } }
        vertices = buffer(d.vertices); indices = buffer(d.indices); lines = buffer(d.lines); energy = buffer(d.flows)
        ring = device.makeBuffer(length: slice * Self.inFlight, options: .storageModeShared)!

        func pipeline(_ v: String, _ f: String, samples: Int = 4, format: MTLPixelFormat = StageRenderer.scene, blend: Bool = true, fades: Bool = false) throws -> MTLRenderPipelineState {
            let p = MTLRenderPipelineDescriptor()
            p.label = f
            p.vertexFunction = library.makeFunction(name: v)
            let constants = MTLFunctionConstantValues()
            var fades = fades
            constants.setConstantValue(&fades, type: .bool, index: 0)
            p.fragmentFunction = try library.makeFunction(name: f, constantValues: constants)
            p.rasterSampleCount = samples
            p.colorAttachments[0].pixelFormat = format
            if samples > 1 { p.depthAttachmentPixelFormat = Self.depth }
            if blend { // premultiplied: ink covers, light has no alpha and simply adds
                let c = p.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: p)
        }
        paper = try pipeline("fullVertex", "paperFragment", blend: false)
        solid = try pipeline("solidVertex", "solidFragment", blend: false)
        fading = try pipeline("solidVertex", "solidFragment", blend: false, fades: true)
        ink = try pipeline("lineVertex", "lineFragment")
        flow = try pipeline("flowVertex", "flowFragment")
        leader = try pipeline("leaderVertex", "leaderFragment")
        comet = try pipeline("cometVertex", "cometFragment")
        ground = try pipeline("groundVertex", "groundFragment", blend: false)
        ridge = try pipeline("ridgeVertex", "ridgeFragment")
        down = try pipeline("fullVertex", "bloomDown", samples: 1, blend: false)
        finish = try pipeline("fullVertex", "finishFragment", samples: 1, format: output, blend: false)
        let add = MTLRenderPipelineDescriptor()
        add.vertexFunction = library.makeFunction(name: "fullVertex")
        add.fragmentFunction = library.makeFunction(name: "bloomUp")
        add.colorAttachments[0].pixelFormat = Self.scene
        add.colorAttachments[0].isBlendingEnabled = true
        add.colorAttachments[0].sourceRGBBlendFactor = .one
        add.colorAttachments[0].destinationRGBBlendFactor = .one
        up = try device.makeRenderPipelineState(descriptor: add)

        func depthState(_ compare: MTLCompareFunction, _ write: Bool) -> MTLDepthStencilState {
            let s = MTLDepthStencilDescriptor()
            s.depthCompareFunction = compare; s.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: s)!
        }
        writes = depthState(.less, true); tests = depthState(.lessEqual, false); ignores = depthState(.always, false)

        plates = [Plate.pi(), Plate.ups()].map { image in
            let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width, height: image.height, mipmapped: true)
            t.usage = .shaderRead
            let texture = device.makeTexture(descriptor: t)!
            image.bytes.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: image.width * 4)
            }
            return texture
        }
        let setup = queue.makeCommandBuffer()!, blit = setup.makeBlitCommandEncoder()!
        plates.forEach { blit.generateMipmaps(for: $0) }
        blit.endEncoding(); setup.commit()
    }

    private func resize(_ w: Int, _ h: Int) {
        guard size != (w, h) else { return }
        size = (w, h)
        func make(_ format: MTLPixelFormat, _ w: Int, _ h: Int, samples: Int = 1, transient: Bool = false) -> MTLTexture {
            let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(w, 1), height: max(h, 1), mipmapped: false)
            t.usage = transient ? .renderTarget : [.renderTarget, .shaderRead]
            t.storageMode = .private
            if samples > 1 { t.textureType = .type2DMultisample; t.sampleCount = samples }
            #if os(iOS) && !targetEnvironment(simulator)
            if transient { t.storageMode = .memoryless }
            #endif
            return device.makeTexture(descriptor: t)!
        }
        multisampled = make(Self.scene, w, h, samples: 4, transient: true)
        depthTexture = make(Self.depth, w, h, samples: 4, transient: true)
        resolved = make(Self.scene, w, h)
        levels = (1...Self.bloomLevels).map { make(Self.scene, w >> ($0 + 1), h >> ($0 + 1)) } // starts at a quarter of the size
    }

    /// `present` runs just before the commit so the caller can schedule its drawable.
    func draw(_ frame: StageFrame, to target: MTLTexture, present: (MTLCommandBuffer) -> Void) {
        ready.wait()
        guard let commands = queue.makeCommandBuffer() else { ready.signal(); return }
        commands.addCompletedHandler { [ready] _ in ready.signal() }
        resize(target.width, target.height)
        turn = (turn + 1) % Self.inFlight
        var cursor = turn * slice
        let end = cursor + slice
        /// Copies an array into this frame's slice and returns where it landed.
        func put<T>(_ a: [T]) -> Int {
            let at = cursor, bytes = MemoryLayout<T>.stride * a.count
            precondition(at + bytes <= end, "stage ring too small")
            a.withUnsafeBytes { if let p = $0.baseAddress { ring.contents().advanced(by: at).copyMemory(from: p, byteCount: bytes) } }
            cursor = (at + bytes + 255) & ~255
            return at
        }
        var u = frame.uniforms
        let uniforms = put([u]), parts = put(frame.parts), history = put(frame.history)
        let outlines = outlines(frame), outlineAt = put(outlines)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = multisampled
        pass.colorAttachments[0].resolveTexture = resolved
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        let e = commands.makeRenderCommandEncoder(descriptor: pass)!
        e.setFrontFacing(.counterClockwise)

        e.setRenderPipelineState(paper)
        e.setDepthStencilState(ignores)
        e.setFragmentBuffer(ring, offset: uniforms, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        let settled = u.reveal > 1.9 && frame.parts.allSatisfy { $0.body.w <= 0.004 || $0.body.w > 0.999 }
        e.setRenderPipelineState(settled ? solid : fading)
        e.setDepthStencilState(writes)
        e.setCullMode(.back)
        e.setVertexBuffer(vertices, offset: 0, index: 0)
        e.setVertexBuffer(ring, offset: uniforms, index: 1)
        e.setVertexBuffer(ring, offset: parts, index: 2)
        e.setFragmentBuffer(ring, offset: parts, index: 1)
        e.setFragmentTexture(plates[0], index: 0)
        e.setFragmentTexture(plates[1], index: 1)
        e.drawIndexedPrimitives(type: .triangle, indexCount: twin.draft.indices.count, indexType: .uint32, indexBuffer: indices, indexBufferOffset: 0)
        e.setCullMode(.none)

        if u.terrain > 0.001, frame.rows > 1 {
            e.setRenderPipelineState(ground)
            e.setVertexBuffer(ring, offset: uniforms, index: 0)
            e.setVertexBuffer(ring, offset: history, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 96 * frame.rows * 6)
            e.setRenderPipelineState(ridge)
            e.setDepthStencilState(tests)
            e.setVertexBuffer(ring, offset: history, index: 0)
            e.setVertexBuffer(ring, offset: uniforms, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 72 * (frame.rows - 1))
        }

        e.setRenderPipelineState(ink)
        e.setDepthStencilState(tests)
        e.setVertexBuffer(lines, offset: 0, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: twin.draft.lines.count)
        e.setVertexBuffer(ring, offset: outlineAt, index: 0)
        if !outlines.isEmpty { e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: outlines.count) }

        let flows = put(frame.flows)
        e.setRenderPipelineState(flow)
        e.setVertexBuffer(energy, offset: 0, index: 0)
        e.setFragmentBuffer(ring, offset: flows, index: 1)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: twin.draft.flows.count)
        e.setDepthStencilState(ignores)
        if !frame.wires.isEmpty {
            e.setVertexBuffer(ring, offset: put(frame.wires), index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: frame.wires.count)
        }

        e.setDepthStencilState(ignores)
        if !frame.leaders.isEmpty {
            e.setRenderPipelineState(leader)
            e.setVertexBuffer(ring, offset: put(frame.leaders), index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: frame.leaders.count * 3)
        }
        if !frame.comets.isEmpty {
            e.setRenderPipelineState(comet)
            e.setVertexBuffer(ring, offset: put(frame.comets), index: 0)
            e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Self.cometParticles, instanceCount: frame.comets.count)
        }
        e.endEncoding()

        // Light spreads: shrink five times, then add every size back on the way up.
        func blur(_ state: MTLRenderPipelineState, from: MTLTexture, to: MTLTexture, load: MTLLoadAction, threshold: Float, spread: Float) {
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = to
            p.colorAttachments[0].loadAction = load
            p.colorAttachments[0].storeAction = .store
            let b = commands.makeRenderCommandEncoder(descriptor: p)!
            var params = SIMD4<Float>(1 / Float(from.width), 1 / Float(from.height), threshold, spread)
            b.setRenderPipelineState(state)
            b.setFragmentTexture(from, index: 0)
            b.setFragmentBytes(&params, length: 16, index: 0)
            b.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            b.endEncoding()
        }
        if u.bloom > 0.001 {
            blur(down, from: resolved, to: levels[0], load: .dontCare, threshold: 0.62, spread: 1)
            for i in 1..<levels.count { blur(down, from: levels[i - 1], to: levels[i], load: .dontCare, threshold: 0, spread: 1) }
            for i in (1..<levels.count).reversed() { blur(up, from: levels[i], to: levels[i - 1], load: .load, threshold: 0, spread: 1) }
        }

        let last = MTLRenderPassDescriptor()
        last.colorAttachments[0].texture = target
        last.colorAttachments[0].loadAction = .dontCare
        last.colorAttachments[0].storeAction = .store
        let f = commands.makeRenderCommandEncoder(descriptor: last)!
        f.setRenderPipelineState(finish)
        f.setFragmentBytes(&u, length: MemoryLayout<StageUniforms>.stride, index: 0)
        f.setFragmentTexture(resolved, index: 0)
        f.setFragmentTexture(levels[0], index: 1)
        f.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        f.endEncoding()
        present(commands)
        commands.commit()
    }

    /// A round bar has no edges. What a draughtsman inks is where it turns away from the eye, which moves with the camera.
    private func outlines(_ frame: StageFrame) -> [StageLine] {
        let eye = V3(frame.uniforms.eye.x, frame.uniforms.eye.y, frame.uniforms.eye.z)
        var out: [StageLine] = []
        out.reserveCapacity(twin.draft.tubes.count * 2)
        for t in twin.draft.tubes {
            let part = frame.parts[t.part]
            guard part.line.w > 0.003 else { continue }
            let local = (part.model.inverse * simd_float4(eye, 1))
            let toEye = V3(local.x, local.y, local.z) - t.center
            let across = toEye - t.axis * simd_dot(toEye, t.axis)
            let d = simd_length(across)
            guard d > t.radius * 1.02 else { continue }
            let e = across / d, side = simd_cross(t.axis, e)
            let c = t.radius / d, s = (1 - c * c).squareRoot()
            for sign in [Float(-1), 1] {
                let n = (c * e + sign * s * side) * t.radius
                out.append(StageLine(a: .init(t.center - t.axis * t.half + n, 0), b: .init(t.center + t.axis * t.half + n, t.half * 2),
                                     info: .init(Float(t.part), t.width, t.tone, t.early)))
            }
        }
        return out
    }
}
