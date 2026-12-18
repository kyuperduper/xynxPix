// Metal multi-pass renderer (P1-6 pass architecture + P0-5 LayerBlend + P3 studio parity):
//   1. grid-mesh warp (source + masks, RGBA preserved)
//   2. quarter-res 3x3 median + narrow & wide separable gaussian
//   3. Pass 3 (spotless): directional Spotless + Grease + SkinDB
//   4. Pass 4 (retouch): RetouchHLFreq + RetouchFoggy + redness + wrinkles + NeckLineV3
//   5. Pass 5 (blend): LayerBlend 5 modes makeup, FaceStereo, EyeWhiten, IrisEditing,
//                      teeth refine, hair gloss/seam, body/hand skin, clothes
//   6. Pass 6 (final): disc-kernel LensBlur bokeh, studio light, Glow, grade, RealGrain, split
//
// License boundary: formula/parameter reimplementation only.

#if canImport(Metal)
import Metal
import Foundation

/// Global (photo-wide) grade/background/studio/effect parameters, normalized.
struct MetalGlobals {
    var exposure: Float = 0, contrast: Float = 0, highlights: Float = 0, shadows: Float = 0
    var temp: Float = 0, tint: Float = 0, sat: Float = 0, clarity: Float = 0
    var vignette: Float = 0, grain: Float = 0
    var bgBlur: Float = 0, bgDim: Float = 0, bgClean: Float = 0
    var studioLight: Float = 0, studioDir: Float = 0, clothesSmooth: Float = 0
    var glow: Float = 0, lensBlur: Float = 0, bodySkinSmooth: Float = 0
    var hairGlossGlobal: Float = 0, studioBlendMode: Float = 0
    var whites: Float = 0, blacks: Float = 0, dehaze: Float = 0, vibrance: Float = 0, textureAmt: Float = 0
    var clothesLint: Float = 0, clothesMoire: Float = 0
    var bgReplaceMode: Float = 0
    var bgColorR: Float = 1, bgColorG: Float = 1, bgColorB: Float = 1
    var bgColor2R: Float = 0.85, bgColor2G: Float = 0.87, bgColor2B: Float = 0.90
    var bgEdgeFeather: Float = 0.35
    var hairSmooth: Float = 0, grayHairRemove: Float = 0, handVeins: Float = 0
}

/// Optional auto-mask textures. Missing masks bind a 1x1 zero texture so
/// unused effects never leak source pixels as mask weights.
struct MaskTextures {
    var mask: MTLTexture?      // R skin, G eyes, B teeth, A sclera
    var under: MTLTexture?     // R under-eye, G under-chin, B iris, A hairSeam
    var wrinkle: MTLTexture?   // R nasolabial, G eye, B neck, A teethGap
    var faceIdx: MTLTexture?   // R per-person index code
    var makeup: MTLTexture?    // R lips, G blush, B eyelid
    var detail: MTLTexture?    // R stray hair, G glasses, B lash, A T-zone
    var scene: MTLTexture?     // R person matte, G hair, B clothes, A bodySkin
    var stereo: MTLTexture?    // R highlight guide, G shadow guide, B faceSkin
}

enum MetalRendererError: Error { case noDevice, pipeline(String) }

final class MetalRenderer {
    static let maxFaces = 32
    static let faceUniformFloats = 1280   // 10 vec4 blocks (A..J) × 32 faces = 5120 bytes
    static let hslFloats = 32             // 8 color bands × float4(H,S,L,0)
    static let noiseSize = 1024

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let meshPSO: MTLRenderPipelineState
    private let blurPSO: MTLRenderPipelineState
    private let medianPSO: MTLRenderPipelineState
    private let spotlessPSO: MTLRenderPipelineState
    private let retouchPSO: MTLRenderPipelineState
    private let blendPSO: MTLRenderPipelineState
    private let finalPSO: MTLRenderPipelineState
    private let quadBuffer: MTLBuffer
    private let faceUniformBuf: MTLBuffer
    private let noiseTexture: MTLTexture
    private let zeroTexture: MTLTexture

    private let pixelFormat: MTLPixelFormat = .rgba8Unorm
    private let medianInterval: Float
    private let renderLock = NSLock()
    /// Largest texture side every macOS 14 GPU supports (Apple family / Mac2).
    static let maxTextureDimension = 16384

    /// Reusable GPU render targets & buffers pooled per (width, height) so live
    /// slider drags incur zero MTLTexture / MTLBuffer allocation overhead.
    private struct TargetPool {
        let width: Int
        let height: Int
        let warp: MTLTexture
        let ping: MTLTexture
        let pong: MTLTexture
        let median: MTLTexture
        let tmp: MTLTexture
        let blur: MTLTexture
        let wideTmp: MTLTexture
        let blurWide: MTLTexture
        let output: MTLTexture
        let wMask: MTLTexture
        let wUnder: MTLTexture
        let wWrinkle: MTLTexture
        let wFaceIdx: MTLTexture
        let wMakeup: MTLTexture
        let wDetail: MTLTexture
        let wScene: MTLTexture
        let wStereo: MTLTexture
    }

    private var pools: [TargetPool] = []
    private var meshPosBuf: MTLBuffer?
    private var meshUvBuf: MTLBuffer?
    private var meshIdxBuf: MTLBuffer?
    private var meshVertexCap = 0
    private var meshIndexCap = 0

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice(),
         consts: Retouch.EvotoConsts = Retouch.evotoConsts) throws {
        guard let device else { throw MetalRendererError.noDevice }
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw MetalRendererError.noDevice }
        self.queue = queue
        self.medianInterval = Float(consts.medianInterval)

        let fmt = pixelFormat
        let library = try device.makeLibrary(source: MetalShaders.source(consts), options: nil)
        func fn(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else {
                throw MetalRendererError.pipeline("missing function \(name)")
            }
            return f
        }
        func pso(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = try fn(vertex)
            d.fragmentFunction = try fn(fragment)
            d.colorAttachments[0].pixelFormat = fmt
            return try device.makeRenderPipelineState(descriptor: d)
        }
        meshPSO     = try pso("vs_mesh", "fs_mesh")
        blurPSO     = try pso("vs_fullscreen", "fs_blur")
        medianPSO   = try pso("vs_fullscreen", "fs_median")
        spotlessPSO = try pso("vs_fullscreen", "fs_pass_spotless")
        retouchPSO  = try pso("vs_fullscreen", "fs_pass_retouch")
        blendPSO    = try pso("vs_fullscreen", "fs_pass_blend")
        finalPSO    = try pso("vs_fullscreen", "fs_pass_final")

        let quad: [Float] = [-1, -1, 1, -1, -1, 1, 1, 1]
        guard let qb = device.makeBuffer(bytes: quad, length: quad.count * 4, options: []),
              let fb = device.makeBuffer(length: MetalRenderer.faceUniformFloats * 4, options: .storageModeShared) else {
            throw MetalRendererError.noDevice
        }
        quadBuffer = qb
        faceUniformBuf = fb
        noiseTexture = try MetalRenderer.makeNoiseTexture(device)
        zeroTexture = try MetalRenderer.makeZeroTexture(device)
    }

    // MARK: - Texture helpers

    func makeTarget(width: Int, height: Int, storage: MTLStorageMode = .private) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = storage
        guard let t = device.makeTexture(descriptor: d) else { throw MetalRendererError.noDevice }
        return t
    }

    func makeImageTexture(rgba: [UInt8], width: Int, height: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw MetalRendererError.noDevice }
        rgba.withUnsafeBytes { buf in
            t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                      withBytes: buf.baseAddress!, bytesPerRow: width * 4)
        }
        return t
    }

    private func acquirePool(width w: Int, height h: Int) throws -> TargetPool {
        if let i = pools.firstIndex(where: { $0.width == w && $0.height == h }) {
            let p = pools.remove(at: i)
            pools.append(p)
            return p
        }
        // Keep at most two sizes (preview + export) so alternating between them
        // doesn't reallocate every frame; free the oldest before allocating.
        while pools.count >= 2 { pools.removeFirst() }
        let bw = max(2, Int((Double(w) / 4).rounded()))
        let bh = max(2, Int((Double(h) / 4).rounded()))
        let built = TargetPool(
            width: w, height: h,
            warp:     try makeTarget(width: w, height: h),
            ping:     try makeTarget(width: w, height: h),
            pong:     try makeTarget(width: w, height: h),
            median:   try makeTarget(width: bw, height: bh),
            tmp:      try makeTarget(width: bw, height: bh),
            blur:     try makeTarget(width: bw, height: bh),
            wideTmp:  try makeTarget(width: bw, height: bh),
            blurWide: try makeTarget(width: bw, height: bh),
            output:   try makeTarget(width: w, height: h, storage: .shared),
            wMask:    try makeTarget(width: w, height: h),
            wUnder:   try makeTarget(width: w, height: h),
            wWrinkle: try makeTarget(width: w, height: h),
            wFaceIdx: try makeTarget(width: w, height: h),
            wMakeup:  try makeTarget(width: w, height: h),
            wDetail:  try makeTarget(width: w, height: h),
            wScene:   try makeTarget(width: w, height: h),
            wStereo:  try makeTarget(width: w, height: h)
        )
        pools.append(built)
        return built
    }

    private func uploadMeshBuffers(_ mesh: WarpMesh) -> (MTLBuffer?, MTLBuffer?, MTLBuffer?) {
        let posBytes = mesh.positions.count * 4
        let uvBytes  = mesh.uvs.count * 4
        let idxBytes = mesh.indices.count * 2
        if meshVertexCap < mesh.positions.count || meshPosBuf == nil || meshUvBuf == nil {
            meshPosBuf = device.makeBuffer(length: max(16, posBytes), options: .storageModeShared)
            meshUvBuf  = device.makeBuffer(length: max(16, uvBytes), options: .storageModeShared)
            meshVertexCap = mesh.positions.count
        }
        if meshIndexCap < mesh.indices.count || meshIdxBuf == nil {
            meshIdxBuf = device.makeBuffer(length: max(16, idxBytes), options: .storageModeShared)
            meshIndexCap = mesh.indices.count
        }
        if let pb = meshPosBuf {
            mesh.positions.withUnsafeBytes { _ = memcpy(pb.contents(), $0.baseAddress!, posBytes) }
        }
        if let ub = meshUvBuf {
            mesh.uvs.withUnsafeBytes { _ = memcpy(ub.contents(), $0.baseAddress!, uvBytes) }
        }
        if let ib = meshIdxBuf {
            mesh.indices.withUnsafeBytes { _ = memcpy(ib.contents(), $0.baseAddress!, idxBytes) }
        }
        return (meshPosBuf, meshUvBuf, meshIdxBuf)
    }

    // MARK: - Multi-pass Render

    /// Render one frame through the 6-stage pipeline.
    /// `source` is the untouched original (used for split/before); `workSource`
    /// (optional) carries pre-inpainted pixels when PyramidInpainter ran.
    /// When `isIdentityWarp` is true (no warp splats), skips the 9 redundant mesh-warp
    /// passes and binds `workSource` and mask textures directly for ~2x faster interactive fps.
    /// The returned texture belongs to a shared pool and can be overwritten by the
    /// next render on another thread; use `renderRGBA` when rendering off the main
    /// render queue (export).
    func render(source: MTLTexture, workSource: MTLTexture? = nil,
                bgTexture: MTLTexture? = nil,
                mesh: WarpMesh, isIdentityWarp: Bool = false,
                masks: MaskTextures = MaskTextures(),
                globals: MetalGlobals = MetalGlobals(), faces: [Float], pal: [Float],
                hsl: [Float] = [],
                split: Float = 0, showOriginal: Bool = false, seed: Float = 0) throws -> MTLTexture {
        renderLock.lock()
        defer { renderLock.unlock() }
        return try renderUnlocked(
            source: source, workSource: workSource, bgTexture: bgTexture,
            mesh: mesh, isIdentityWarp: isIdentityWarp, masks: masks,
            globals: globals, faces: faces, pal: pal, hsl: hsl,
            split: split, showOriginal: showOriginal, seed: seed)
    }

    /// Render and read the result back while still holding the render lock, so a
    /// preview render and an export running on different queues never read each
    /// other's output.
    func renderRGBA(source: MTLTexture, workSource: MTLTexture? = nil,
                    bgTexture: MTLTexture? = nil,
                    mesh: WarpMesh, isIdentityWarp: Bool = false,
                    masks: MaskTextures = MaskTextures(),
                    globals: MetalGlobals = MetalGlobals(), faces: [Float], pal: [Float],
                    hsl: [Float] = [],
                    split: Float = 0, showOriginal: Bool = false, seed: Float = 0) throws -> [UInt8] {
        renderLock.lock()
        defer { renderLock.unlock() }
        let out = try renderUnlocked(
            source: source, workSource: workSource, bgTexture: bgTexture,
            mesh: mesh, isIdentityWarp: isIdentityWarp, masks: masks,
            globals: globals, faces: faces, pal: pal, hsl: hsl,
            split: split, showOriginal: showOriginal, seed: seed)
        return readRGBA(out)
    }

    /// Drop pooled render targets larger than `maxDim` (called after a full-size
    /// export so its gigabyte-scale targets don't stay resident).
    func releaseTargets(largerThan maxDim: Int) {
        renderLock.lock()
        defer { renderLock.unlock() }
        pools.removeAll { max($0.width, $0.height) > maxDim }
    }

    private func renderUnlocked(source: MTLTexture, workSource: MTLTexture?,
                                bgTexture: MTLTexture?,
                                mesh: WarpMesh, isIdentityWarp: Bool,
                                masks: MaskTextures,
                                globals: MetalGlobals, faces: [Float], pal: [Float],
                                hsl: [Float],
                                split: Float, showOriginal: Bool, seed: Float) throws -> MTLTexture {
        let w = source.width, h = source.height
        let p = try acquirePool(width: w, height: h)
        let activeSource = workSource ?? source

        guard let cmd = queue.makeCommandBuffer() else { throw MetalRendererError.noDevice }

        let warpTex: MTLTexture
        let wMask: MTLTexture
        let wUnder: MTLTexture
        let wWrinkle: MTLTexture
        let wFaceIdx: MTLTexture
        let wMakeup: MTLTexture
        let wDetail: MTLTexture
        let wScene: MTLTexture
        let wStereo: MTLTexture

        if isIdentityWarp {
            warpTex  = activeSource
            wMask    = masks.mask    ?? zeroTexture
            wUnder   = masks.under   ?? zeroTexture
            wWrinkle = masks.wrinkle ?? zeroTexture
            wFaceIdx = masks.faceIdx ?? zeroTexture
            wMakeup  = masks.makeup  ?? zeroTexture
            wDetail  = masks.detail  ?? zeroTexture
            wScene   = masks.scene   ?? zeroTexture
            wStereo  = masks.stereo  ?? zeroTexture
        } else {
            let (posBuf, uvBuf, idxBuf) = uploadMeshBuffers(mesh)

            // ---- Pass 1: mesh warp of source (or inpainted workSource) ----
            drawMesh(cmd, into: p.warp, texture: activeSource, posBuf: posBuf, uvBuf: uvBuf,
                     idxBuf: idxBuf, indexCount: mesh.indices.count)
            warpTex = p.warp

            // ---- Pass 1b: warp provided masks through the same mesh ----
            func warpedMask(_ tex: MTLTexture?, into target: MTLTexture) -> MTLTexture {
                guard let tex else { return zeroTexture }
                drawMesh(cmd, into: target, texture: tex, posBuf: posBuf, uvBuf: uvBuf,
                         idxBuf: idxBuf, indexCount: mesh.indices.count)
                return target
            }
            wMask    = warpedMask(masks.mask,    into: p.wMask)
            wUnder   = warpedMask(masks.under,   into: p.wUnder)
            wWrinkle = warpedMask(masks.wrinkle, into: p.wWrinkle)
            wFaceIdx = warpedMask(masks.faceIdx, into: p.wFaceIdx)
            wMakeup  = warpedMask(masks.makeup,  into: p.wMakeup)
            wDetail  = warpedMask(masks.detail,  into: p.wDetail)
            wScene   = warpedMask(masks.scene,   into: p.wScene)
            wStereo  = warpedMask(masks.stereo,  into: p.wStereo)
        }

        // ---- Pass 2: low-frequency pyramid (quarter-res median + narrow/wide gaussian) ----
        drawFullscreen(cmd, pso: medianPSO, into: p.median) { enc in
            enc.setFragmentTexture(warpTex, index: 0)
            var step = SIMD2<Float>(medianInterval / Float(p.median.width), medianInterval / Float(p.median.height))
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        drawFullscreen(cmd, pso: blurPSO, into: p.tmp) { enc in
            enc.setFragmentTexture(warpTex, index: 0)
            var step = SIMD2<Float>(1 / Float(p.tmp.width), 0)
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        drawFullscreen(cmd, pso: blurPSO, into: p.blur) { enc in
            enc.setFragmentTexture(p.tmp, index: 0)
            var step = SIMD2<Float>(0, 1 / Float(p.blur.height))
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        drawFullscreen(cmd, pso: blurPSO, into: p.wideTmp) { enc in
            enc.setFragmentTexture(p.blur, index: 0)
            var step = SIMD2<Float>(1 / Float(p.wideTmp.width), 0)
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        drawFullscreen(cmd, pso: blurPSO, into: p.blurWide) { enc in
            enc.setFragmentTexture(p.wideTmp, index: 0)
            var step = SIMD2<Float>(0, 1 / Float(p.blurWide.height))
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }

        // Uniform buffers shared across passes 3..6
        var comp = compU(width: w, height: h, split: split, showOriginal: showOriginal, seed: seed, g: globals)
        let faceBuf = faces.count == MetalRenderer.faceUniformFloats
            ? faces
            : Array(repeating: 0, count: MetalRenderer.faceUniformFloats)
        faceBuf.withUnsafeBytes { _ = memcpy(faceUniformBuf.contents(), $0.baseAddress!, MetalRenderer.faceUniformFloats * 4) }
        var palBuf = pal.count == 40 ? pal : Array(repeating: 0, count: 40)
        var hslBuf = hsl.count == MetalRenderer.hslFloats ? hsl : Array(repeating: 0, count: MetalRenderer.hslFloats)

        // ---- Pass 3: Spotless + Grease + SkinDB (warp → ping) ----
        drawFullscreen(cmd, pso: spotlessPSO, into: p.ping) { enc in
            enc.setFragmentTexture(warpTex, index: 0)
            enc.setFragmentTexture(p.blur, index: 1)
            enc.setFragmentTexture(p.blurWide, index: 2)
            enc.setFragmentTexture(wMask, index: 3)
            enc.setFragmentTexture(wFaceIdx, index: 4)
            enc.setFragmentTexture(wDetail, index: 5)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBuffer(faceUniformBuf, offset: 0, index: 1)
        }

        // ---- Pass 4: Frequency Retouch + RetouchFoggy + Wrinkles (ping → pong) ----
        drawFullscreen(cmd, pso: retouchPSO, into: p.pong) { enc in
            enc.setFragmentTexture(p.ping, index: 0)
            enc.setFragmentTexture(p.blur, index: 1)
            enc.setFragmentTexture(p.blurWide, index: 2)
            enc.setFragmentTexture(p.median, index: 3)
            enc.setFragmentTexture(wMask, index: 4)
            enc.setFragmentTexture(wUnder, index: 5)
            enc.setFragmentTexture(wWrinkle, index: 6)
            enc.setFragmentTexture(wFaceIdx, index: 7)
            enc.setFragmentTexture(wMakeup, index: 8)
            enc.setFragmentTexture(wStereo, index: 9)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBuffer(faceUniformBuf, offset: 0, index: 1)
        }

        // ---- Pass 5: LayerBlend Makeup, Stereo, Eyes/Teeth, Hair, Body (pong → ping) ----
        drawFullscreen(cmd, pso: blendPSO, into: p.ping) { enc in
            enc.setFragmentTexture(p.pong, index: 0)
            enc.setFragmentTexture(p.blur, index: 1)
            enc.setFragmentTexture(p.blurWide, index: 2)
            enc.setFragmentTexture(wMask, index: 3)
            enc.setFragmentTexture(wUnder, index: 4)
            enc.setFragmentTexture(wWrinkle, index: 5)
            enc.setFragmentTexture(wFaceIdx, index: 6)
            enc.setFragmentTexture(wMakeup, index: 7)
            enc.setFragmentTexture(wDetail, index: 8)
            enc.setFragmentTexture(wScene, index: 9)
            enc.setFragmentTexture(wStereo, index: 10)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBuffer(faceUniformBuf, offset: 0, index: 1)
            enc.setFragmentBytes(&palBuf, length: palBuf.count * 4, index: 2)
        }

        // ---- Pass 6: LensBlur Bokeh, BgReplace, Studio Light, Glow, Grade, HSL, RealGrain (ping → output) ----
        drawFullscreen(cmd, pso: finalPSO, into: p.output) { enc in
            enc.setFragmentTexture(p.ping, index: 0)
            enc.setFragmentTexture(p.blur, index: 1)
            enc.setFragmentTexture(p.blurWide, index: 2)
            enc.setFragmentTexture(wMask, index: 3)
            enc.setFragmentTexture(source, index: 4)
            enc.setFragmentTexture(wScene, index: 5)
            enc.setFragmentTexture(noiseTexture, index: 6)
            enc.setFragmentTexture(bgTexture ?? zeroTexture, index: 7)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBytes(&hslBuf, length: hslBuf.count * 4, index: 1)
        }

        cmd.commit()
        cmd.waitUntilCompleted()
        return p.output
    }

    func readRGBA(_ tex: MTLTexture) -> [UInt8] {
        let w = tex.width, h = tex.height
        var out = [UInt8](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBytes { buf in
            tex.getBytes(buf.baseAddress!, bytesPerRow: w * 4,
                         from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return out
    }

    // MARK: - Pass primitives

    private func drawMesh(_ cmd: MTLCommandBuffer, into target: MTLTexture, texture: MTLTexture,
                          posBuf: MTLBuffer?, uvBuf: MTLBuffer?, idxBuf: MTLBuffer?, indexCount: Int) {
        guard let posBuf, let uvBuf, let idxBuf,
              let enc = cmd.makeRenderCommandEncoder(descriptor: passDescriptor(target)) else { return }
        enc.setRenderPipelineState(meshPSO)
        enc.setVertexBuffer(posBuf, offset: 0, index: 0)
        enc.setVertexBuffer(uvBuf, offset: 0, index: 1)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount,
                                  indexType: .uint16, indexBuffer: idxBuf, indexBufferOffset: 0)
        enc.endEncoding()
    }

    private func drawFullscreen(_ cmd: MTLCommandBuffer, pso: MTLRenderPipelineState,
                                into target: MTLTexture, bind: (MTLRenderCommandEncoder) -> Void) {
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: passDescriptor(target)) else { return }
        enc.setRenderPipelineState(pso)
        enc.setVertexBuffer(quadBuffer, offset: 0, index: 0)
        bind(enc)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
    }

    private func passDescriptor(_ target: MTLTexture) -> MTLRenderPassDescriptor {
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = target
        d.colorAttachments[0].loadAction = .clear
        d.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        d.colorAttachments[0].storeAction = .store
        return d
    }

    // MARK: - Uniform packing (matches CompU struct in MetalShaders.swift)

    private func compU(width: Int, height: Int, split: Float, showOriginal: Bool, seed: Float,
                       g: MetalGlobals) -> [Float] {
        [
            1 / Float(width), 1 / Float(height), Float(width), Float(height),
            split, showOriginal ? 1 : 0, seed,
            g.exposure, g.contrast, g.highlights, g.shadows, g.temp, g.tint, g.sat,
            g.clarity, g.vignette, g.grain,
            g.bgBlur, g.bgDim, g.bgClean, g.studioLight, g.studioDir, g.clothesSmooth,
            g.glow, g.lensBlur, g.bodySkinSmooth, g.hairGlossGlobal, g.studioBlendMode,
            g.whites, g.blacks, g.dehaze, g.vibrance, g.textureAmt,
            g.clothesLint, g.clothesMoire,
            g.bgReplaceMode, g.bgColorR, g.bgColorG, g.bgColorB,
            g.bgColor2R, g.bgColor2G, g.bgColor2B, g.bgEdgeFeather,
            g.hairSmooth, g.grayHairRemove, g.handVeins,
        ]
    }

    // MARK: - Static textures

    private static func makeZeroTexture(_ device: MTLDevice) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        d.usage = [.shaderRead]
        guard let t = device.makeTexture(descriptor: d) else { throw MetalRendererError.noDevice }
        var px: [UInt8] = [0, 0, 0, 0]
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        return t
    }

    private static func makeNoiseTexture(_ device: MTLDevice) throws -> MTLTexture {
        let size = noiseSize
        var px = [UInt8](repeating: 255, count: size * size * 4)
        var a: UInt32 = 0x9e3779b9
        var i = 0
        while i < px.count {
            for c in 0..<3 {
                a = a &+ 0x6d2b79f5
                var t = a
                t = (t ^ (t >> 15)) &* (t | 1)
                t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
                px[i + c] = UInt8((t ^ (t >> 14)) & 255)
            }
            px[i + 3] = 255
            i += 4
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        d.usage = [.shaderRead]
        guard let t = device.makeTexture(descriptor: d) else { throw MetalRendererError.noDevice }
        px.withUnsafeBytes { buf in
            t.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                      withBytes: buf.baseAddress!, bytesPerRow: size * 4)
        }
        return t
    }
}

// MARK: - Parameter packing (A..H × 32 = 1024 floats)

enum MetalUniforms {
    private static let maxFacesCount = 32

    static func buildFaceUniforms(_ list: [[String: Double]]) -> [Float] {
        var out = [Float](repeating: 0, count: MetalRenderer.faceUniformFloats)
        func n(_ v: Double?) -> Float { Float(max(0, min(1, (v ?? 0) / 100))) }
        func idx(_ v: Double?, _ maxv: Int) -> Float { Float(max(0, min(maxv, Int((v ?? 0).rounded())))) }
        let stride = maxFacesCount * 4
        let aOff = 0 * stride, bOff = 1 * stride, cOff = 2 * stride, dOff = 3 * stride
        let eOff = 4 * stride, fOff = 5 * stride, gOff = 6 * stride, hOff = 7 * stride, iOff = 8 * stride, jOff = 9 * stride
        for i in 0..<maxFacesCount {
            let p = i < list.count ? list[i] : [:]
            out[aOff + i*4 + 0] = n(p["skinSmooth"]);       out[aOff + i*4 + 1] = n(p["skinTexture"])
            out[aOff + i*4 + 2] = n(p["skinTone"]);         out[aOff + i*4 + 3] = n(p["redness"])
            out[bOff + i*4 + 0] = n(p["darkCircles"]);      out[bOff + i*4 + 1] = n(p["eyeBrighten"])
            out[bOff + i*4 + 2] = n(p["eyeClarity"]);       out[bOff + i*4 + 3] = n(p["teethWhite"])
            out[cOff + i*4 + 0] = n(p["blemishRemove"]);    out[cOff + i*4 + 1] = n(p["nasolabial"])
            out[cOff + i*4 + 2] = n(p["eyeWrinkles"]);      out[cOff + i*4 + 3] = n(p["neckWrinkles"])
            out[dOff + i*4 + 0] = n(p["doubleChin"]);       out[dOff + i*4 + 1] = n(p["foggySmooth"])
            out[dOff + i*4 + 2] = n(p["skinDB"]);           out[dOff + i*4 + 3] = n(p["greaseRemove"])
            out[eOff + i*4 + 0] = idx(p["lipColor"], 5);    out[eOff + i*4 + 1] = n(p["lipMakeup"])
            out[eOff + i*4 + 2] = n(p["blush"]);            out[eOff + i*4 + 3] = idx(p["blushTone"], 3)
            out[fOff + i*4 + 0] = n(p["eyeMakeup"]);        out[fOff + i*4 + 1] = n(p["lashLine"])
            out[fOff + i*4 + 2] = n(p["strayHair"]);        out[fOff + i*4 + 3] = n(p["glassesGlare"])
            out[gOff + i*4 + 0] = n(p["faceStereo"]);       out[gOff + i*4 + 1] = n(p["eyeWhiten"])
            out[gOff + i*4 + 2] = n(p["irisEnhance"]);      out[gOff + i*4 + 3] = n(p["teethRefine"])
            out[hOff + i*4 + 0] = n(p["hairGloss"]);        out[hOff + i*4 + 1] = n(p["hairSeam"])
            out[hOff + i*4 + 2] = n(p["neckRefine"]);       out[hOff + i*4 + 3] = idx(p["makeupBlendMode"], 5)
            out[iOff + i*4 + 0] = n(p["foreheadWrinkles"]); out[iOff + i*4 + 1] = n(p["eyeBags"])
            out[iOff + i*4 + 2] = n(p["lipWrinkles"]);      out[iOff + i*4 + 3] = (p["protectBeard"] ?? 0) > 0.5 ? 1 : 0
            out[jOff + i*4 + 0] = n(p["redEyeRemove"]);     out[jOff + i*4 + 1] = n(p["eyebrowEnhance"])
            out[jOff + i*4 + 2] = Float(max(-1, min(1, (p["skinTemp"] ?? 0) / 50)))
            out[jOff + i*4 + 3] = n(p["skinGlow"])
        }
        return out
    }

    static func buildHSL(_ dict: [String: Double]) -> [Float] {
        // Keys: hsl_<band>_h / _s / _l (-100..100), bands 0..7
        var out = [Float](repeating: 0, count: MetalRenderer.hslFloats)
        func c(_ v: Double?) -> Float { Float(max(-1, min(1, (v ?? 0) / 100))) }
        for b in 0..<8 {
            out[b * 4 + 0] = c(dict["hsl_\(b)_h"])
            out[b * 4 + 1] = c(dict["hsl_\(b)_s"])
            out[b * 4 + 2] = c(dict["hsl_\(b)_l"])
            out[b * 4 + 3] = 0
        }
        return out
    }

    static func buildGlobals(_ p: [String: Double]) -> MetalGlobals {
        func n(_ v: Double?) -> Float { StudioPointGrade.normalized(v) }
        var g = MetalGlobals()
        g.exposure = StudioPointGrade.exposureStops(p["exposure"])
        g.contrast = n(p["contrast"]); g.highlights = n(p["highlights"]); g.shadows = n(p["shadows"])
        g.temp = n(p["temperature"]); g.tint = n(p["tint"]); g.sat = n(p["saturation"])
        g.clarity = n(p["clarity"]); g.vignette = max(0, n(p["vignette"])); g.grain = max(0, n(p["grain"]))
        g.bgBlur = max(0, n(p["bgBlur"])); g.bgDim = max(0, n(p["bgDim"])); g.bgClean = max(0, n(p["bgClean"]))
        g.studioLight = max(0, n(p["studioLight"]))
        g.studioDir = Float(max(0, min(2, Int((p["studioDir"] ?? 0).rounded()))))
        g.clothesSmooth = max(0, n(p["clothesSmooth"]))
        g.glow = max(0, n(p["glow"]))
        g.lensBlur = max(0, n(p["lensBlur"]))
        g.bodySkinSmooth = max(0, n(p["bodySkinSmooth"]))
        g.hairGlossGlobal = max(0, n(p["hairGlossGlobal"]))
        g.studioBlendMode = Float(max(0, min(3, Int((p["studioBlendMode"] ?? 0).rounded()))))
        g.whites = n(p["whites"]); g.blacks = n(p["blacks"])
        g.dehaze = n(p["dehaze"]); g.vibrance = n(p["vibrance"]); g.textureAmt = n(p["texture"])
        g.clothesLint = max(0, n(p["clothesLint"]))
        g.clothesMoire = max(0, n(p["clothesMoire"]))
        g.bgReplaceMode = Float(max(0, min(3, Int((p["bgReplaceMode"] ?? 0).rounded()))))
        g.bgColorR = Float(max(0, min(1, p["bgColorR"] ?? 0.96)))
        g.bgColorG = Float(max(0, min(1, p["bgColorG"] ?? 0.96)))
        g.bgColorB = Float(max(0, min(1, p["bgColorB"] ?? 0.97)))
        g.bgColor2R = Float(max(0, min(1, p["bgColor2R"] ?? 0.80)))
        g.bgColor2G = Float(max(0, min(1, p["bgColor2G"] ?? 0.83)))
        g.bgColor2B = Float(max(0, min(1, p["bgColor2B"] ?? 0.88)))
        g.bgEdgeFeather = Float(max(0, min(1, (p["bgEdgeFeather"] ?? 35) / 100)))
        g.hairSmooth = max(0, n(p["hairSmooth"]))
        g.grayHairRemove = max(0, n(p["grayHairRemove"]))
        g.handVeins = max(0, n(p["handVeins"]))
        return g
    }
}
#endif
