// Metal renderer mirroring the web WebGL2 pipeline (web/js/gl/renderer.js):
//   1. grid-mesh warp (landmark driven) → warp texture (full res)
//   1b. warp each provided mask through the same mesh (alignment)
//   2. quarter-res 3x3 median + separable gaussian (×2 for the wide blur)
//   3. composite → output texture
//
// Shaders are compiled from MetalShaders.source() at init via
// makeLibrary(source:), so MSL errors surface there. The Metal framework is
// always importable on Apple platforms, so this file gets a real Swift compile
// check even in the CLI package; it only runs where a GPU device exists.
//
// License boundary: formula/parameter reimplementation only.

#if canImport(Metal)
import Metal
import Foundation

/// Global (photo-wide) grade/background/studio parameters, already normalized.
struct MetalGlobals {
    var exposure: Float = 0, contrast: Float = 0, highlights: Float = 0, shadows: Float = 0
    var temp: Float = 0, tint: Float = 0, sat: Float = 0, clarity: Float = 0
    var vignette: Float = 0, grain: Float = 0
    var bgBlur: Float = 0, bgDim: Float = 0, bgClean: Float = 0
    var studioLight: Float = 0, studioDir: Float = 0, clothesSmooth: Float = 0
}

/// Optional auto-mask textures (R/G/B channels as documented in shaders.js).
/// A nil mask binds the source, matching the web `|| source` fallback.
struct MaskTextures {
    var mask: MTLTexture?      // R skin, G eyes, B teeth
    var under: MTLTexture?     // R under-eye, G under-chin
    var wrinkle: MTLTexture?   // R nasolabial, G eye, B neck
    var faceIdx: MTLTexture?   // R per-person index code
    var makeup: MTLTexture?    // R lips, G blush, B eyelid
    var detail: MTLTexture?    // R stray hair, G glasses, B lash
    var scene: MTLTexture?     // R person matte, G hair, B clothes
}

enum MetalRendererError: Error { case noDevice, pipeline(String) }

final class MetalRenderer {
    static let maxFaces = 6
    static let noiseSize = 1024

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let meshPSO: MTLRenderPipelineState
    private let blurPSO: MTLRenderPipelineState
    private let medianPSO: MTLRenderPipelineState
    private let compositePSO: MTLRenderPipelineState
    private let quadBuffer: MTLBuffer
    private let noiseTexture: MTLTexture

    private let pixelFormat: MTLPixelFormat = .rgba8Unorm
    private let medianInterval: Float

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
        meshPSO = try pso("vs_mesh", "fs_mesh")
        blurPSO = try pso("vs_fullscreen", "fs_blur")
        medianPSO = try pso("vs_fullscreen", "fs_median")
        compositePSO = try pso("vs_fullscreen", "fs_composite")

        // fullscreen triangle-strip quad (-1..1)
        let quad: [Float] = [-1, -1, 1, -1, -1, 1, 1, 1]
        guard let qb = device.makeBuffer(bytes: quad, length: quad.count * 4, options: []) else {
            throw MetalRendererError.noDevice
        }
        quadBuffer = qb
        noiseTexture = try MetalRenderer.makeNoiseTexture(device)
    }

    // MARK: - Texture helpers

    /// A renderable + sampleable texture. Intermediates default to `.private`;
    /// pass `.shared` for a texture the CPU must read back (getBytes).
    func makeTarget(width: Int, height: Int, storage: MTLStorageMode = .private) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = storage
        guard let t = device.makeTexture(descriptor: d) else { throw MetalRendererError.noDevice }
        return t
    }

    /// Upload RGBA8 pixels (row-major, top-left origin) to a sampleable texture.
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

    // MARK: - Render

    /// Render one frame. `source` is the untouched image; `mesh` is the warp
    /// grid; `masks` are optional auto masks; `faces` is 144 floats (A..F × 6),
    /// `pal` is 40 floats (lip ×6 + blush ×4 as rgba). Returns the output texture.
    func render(source: MTLTexture, mesh: WarpMesh, masks: MaskTextures = MaskTextures(),
                globals: MetalGlobals = MetalGlobals(), faces: [Float], pal: [Float],
                split: Float = 0, showOriginal: Bool = false, seed: Float = 0) throws -> MTLTexture {
        let w = source.width, h = source.height
        let bw = max(2, Int((Double(w) / 4).rounded()))
        let bh = max(2, Int((Double(h) / 4).rounded()))

        let warp = try makeTarget(width: w, height: h)
        let median = try makeTarget(width: bw, height: bh)
        let tmp = try makeTarget(width: bw, height: bh)
        let blur = try makeTarget(width: bw, height: bh)
        let wideTmp = try makeTarget(width: bw, height: bh)
        let blurWide = try makeTarget(width: bw, height: bh)
        let output = try makeTarget(width: w, height: h, storage: .shared)

        guard let cmd = queue.makeCommandBuffer() else { throw MetalRendererError.noDevice }

        // mesh buffers
        let posBuf = device.makeBuffer(bytes: mesh.positions, length: mesh.positions.count * 4, options: [])
        let uvBuf = device.makeBuffer(bytes: mesh.uvs, length: mesh.uvs.count * 4, options: [])
        let idxBuf = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * 2, options: [])

        // ---- pass 1: mesh warp of the source ----
        drawMesh(cmd, into: warp, texture: source, posBuf: posBuf, uvBuf: uvBuf,
                 idxBuf: idxBuf, indexCount: mesh.indices.count)

        // ---- pass 1b: warp provided masks through the same mesh ----
        func warpedMask(_ tex: MTLTexture?) -> MTLTexture? {
            guard let tex else { return nil }
            guard let t = try? makeTarget(width: w, height: h) else { return nil }
            drawMesh(cmd, into: t, texture: tex, posBuf: posBuf, uvBuf: uvBuf,
                     idxBuf: idxBuf, indexCount: mesh.indices.count)
            return t
        }
        let wMask = warpedMask(masks.mask)
        let wUnder = warpedMask(masks.under)
        let wWrinkle = warpedMask(masks.wrinkle)
        let wFaceIdx = warpedMask(masks.faceIdx)
        let wMakeup = warpedMask(masks.makeup)
        let wDetail = warpedMask(masks.detail)
        let wScene = warpedMask(masks.scene)

        // ---- pass 2a: quarter-res 3x3 median ----
        drawFullscreen(cmd, pso: medianPSO, into: median) { enc in
            enc.setFragmentTexture(warp, index: 0)
            var step = SIMD2<Float>(medianInterval / Float(median.width), medianInterval / Float(median.height))
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        // ---- pass 2b: separable gaussian (narrow) ----
        drawFullscreen(cmd, pso: blurPSO, into: tmp) { enc in
            enc.setFragmentTexture(warp, index: 0)
            var step = SIMD2<Float>(1 / Float(tmp.width), 0)
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        drawFullscreen(cmd, pso: blurPSO, into: blur) { enc in
            enc.setFragmentTexture(tmp, index: 0)
            var step = SIMD2<Float>(0, 1 / Float(blur.height))
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        // wide blur (of the narrow low frequency)
        drawFullscreen(cmd, pso: blurPSO, into: wideTmp) { enc in
            enc.setFragmentTexture(blur, index: 0)
            var step = SIMD2<Float>(1 / Float(wideTmp.width), 0)
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
        drawFullscreen(cmd, pso: blurPSO, into: blurWide) { enc in
            enc.setFragmentTexture(wideTmp, index: 0)
            var step = SIMD2<Float>(0, 1 / Float(blurWide.height))
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }

        // ---- pass 3: composite ----
        var comp = compU(width: w, height: h, split: split, showOriginal: showOriginal, seed: seed, g: globals)
        var faceBuf = faces.count == 144 ? faces : Array(repeating: 0, count: 144)
        var palBuf = pal.count == 40 ? pal : Array(repeating: 0, count: 40)
        drawFullscreen(cmd, pso: compositePSO, into: output) { enc in
            enc.setFragmentTexture(warp, index: 0)
            enc.setFragmentTexture(blur, index: 1)
            enc.setFragmentTexture(wMask ?? source, index: 2)
            enc.setFragmentTexture(source, index: 3)
            enc.setFragmentTexture(wUnder ?? source, index: 4)
            enc.setFragmentTexture(wWrinkle ?? source, index: 5)
            enc.setFragmentTexture(wFaceIdx ?? source, index: 6)
            enc.setFragmentTexture(blurWide, index: 7)
            enc.setFragmentTexture(wMakeup ?? source, index: 8)
            enc.setFragmentTexture(wDetail ?? source, index: 9)
            enc.setFragmentTexture(wScene ?? source, index: 10)
            enc.setFragmentTexture(noiseTexture, index: 11)
            enc.setFragmentTexture(median, index: 12)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBytes(&faceBuf, length: faceBuf.count * 4, index: 1)
            enc.setFragmentBytes(&palBuf, length: palBuf.count * 4, index: 2)
        }

        cmd.commit()
        cmd.waitUntilCompleted()
        return output
    }

    /// Read an RGBA8 texture back to CPU (row-major, top-left origin).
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

    // MARK: - Uniform packing (matches the CompU struct field order in MSL)

    private func compU(width: Int, height: Int, split: Float, showOriginal: Bool, seed: Float,
                       g: MetalGlobals) -> [Float] {
        [
            1 / Float(width), 1 / Float(height), Float(width), Float(height),
            split, showOriginal ? 1 : 0, seed,
            g.exposure, g.contrast, g.highlights, g.shadows, g.temp, g.tint, g.sat,
            g.clarity, g.vignette, g.grain,
            g.bgBlur, g.bgDim, g.bgClean, g.studioLight, g.studioDir, g.clothesSmooth,
        ]
    }

    // MARK: - Noise (RealGrain), deterministic mulberry32, matches renderer.js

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

// MARK: - Parameter packing (mirrors buildFaceUniforms / buildUniforms)

enum MetalUniforms {
    /// Pack one parameter set per person into 144 floats (A..F × 6, each vec4).
    /// Keys match the web buildFaceUniforms (0..100 sliders, index fields raw).
    static func buildFaceUniforms(_ list: [[String: Double]]) -> [Float] {
        var out = [Float](repeating: 0, count: 144)
        func n(_ v: Double?) -> Float { Float(max(0, min(1, (v ?? 0) / 100))) }
        func idx(_ v: Double?, _ maxv: Int) -> Float { Float(max(0, min(maxv, Int((v ?? 0).rounded())))) }
        let aOff = 0, bOff = 24, cOff = 48, dOff = 72, eOff = 96, fOff = 120
        for i in 0..<maxFacesCount {
            let p = i < list.count ? list[i] : [:]
            out[aOff + i*4 + 0] = n(p["skinSmooth"]); out[aOff + i*4 + 1] = n(p["skinTexture"])
            out[aOff + i*4 + 2] = n(p["skinTone"]);   out[aOff + i*4 + 3] = n(p["redness"])
            out[bOff + i*4 + 0] = n(p["darkCircles"]); out[bOff + i*4 + 1] = n(p["eyeBrighten"])
            out[bOff + i*4 + 2] = n(p["eyeClarity"]);  out[bOff + i*4 + 3] = n(p["teethWhite"])
            out[cOff + i*4 + 0] = n(p["blemishRemove"]); out[cOff + i*4 + 1] = n(p["nasolabial"])
            out[cOff + i*4 + 2] = n(p["eyeWrinkles"]);   out[cOff + i*4 + 3] = n(p["neckWrinkles"])
            out[dOff + i*4 + 0] = n(p["doubleChin"])
            out[eOff + i*4 + 0] = idx(p["lipColor"], 5); out[eOff + i*4 + 1] = n(p["lipMakeup"])
            out[eOff + i*4 + 2] = n(p["blush"]);         out[eOff + i*4 + 3] = idx(p["blushTone"], 3)
            out[fOff + i*4 + 0] = n(p["eyeMakeup"]); out[fOff + i*4 + 1] = n(p["lashLine"])
            out[fOff + i*4 + 2] = n(p["strayHair"]); out[fOff + i*4 + 3] = n(p["glassesGlare"])
        }
        return out
    }

    private static let maxFacesCount = 6

    /// Map 0..100-style global params to the normalized MetalGlobals.
    static func buildGlobals(_ p: [String: Double]) -> MetalGlobals {
        func n(_ v: Double?) -> Float { Float((v ?? 0) / 100) }
        var g = MetalGlobals()
        g.exposure = Float((p["exposure"] ?? 0) / 50)
        g.contrast = n(p["contrast"]); g.highlights = n(p["highlights"]); g.shadows = n(p["shadows"])
        g.temp = n(p["temperature"]); g.tint = n(p["tint"]); g.sat = n(p["saturation"])
        g.clarity = n(p["clarity"]); g.vignette = max(0, n(p["vignette"])); g.grain = max(0, n(p["grain"]))
        g.bgBlur = max(0, n(p["bgBlur"])); g.bgDim = max(0, n(p["bgDim"])); g.bgClean = max(0, n(p["bgClean"]))
        g.studioLight = max(0, n(p["studioLight"]))
        g.studioDir = Float(max(0, min(2, Int((p["studioDir"] ?? 0).rounded()))))
        g.clothesSmooth = max(0, n(p["clothesSmooth"]))
        return g
    }
}
#endif
