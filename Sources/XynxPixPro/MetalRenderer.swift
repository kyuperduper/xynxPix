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
    static let maxFaces = 6
    static let faceUniformFloats = 192   // 8 vec4 blocks (A..H) × 6 faces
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
    private let noiseTexture: MTLTexture
    private let zeroTexture: MTLTexture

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
        meshPSO     = try pso("vs_mesh", "fs_mesh")
        blurPSO     = try pso("vs_fullscreen", "fs_blur")
        medianPSO   = try pso("vs_fullscreen", "fs_median")
        spotlessPSO = try pso("vs_fullscreen", "fs_pass_spotless")
        retouchPSO  = try pso("vs_fullscreen", "fs_pass_retouch")
        blendPSO    = try pso("vs_fullscreen", "fs_pass_blend")
        finalPSO    = try pso("vs_fullscreen", "fs_pass_final")

        let quad: [Float] = [-1, -1, 1, -1, -1, 1, 1, 1]
        guard let qb = device.makeBuffer(bytes: quad, length: quad.count * 4, options: []) else {
            throw MetalRendererError.noDevice
        }
        quadBuffer = qb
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

    // MARK: - Multi-pass Render

    /// Render one frame through the 6-stage pipeline.
    /// `source` is the untouched original (used for split/before); `workSource`
    /// (optional) carries pre-inpainted pixels when PyramidInpainter ran.
    func render(source: MTLTexture, workSource: MTLTexture? = nil,
                mesh: WarpMesh, masks: MaskTextures = MaskTextures(),
                globals: MetalGlobals = MetalGlobals(), faces: [Float], pal: [Float],
                split: Float = 0, showOriginal: Bool = false, seed: Float = 0) throws -> MTLTexture {
        let w = source.width, h = source.height
        let bw = max(2, Int((Double(w) / 4).rounded()))
        let bh = max(2, Int((Double(h) / 4).rounded()))

        let warp = try makeTarget(width: w, height: h)
        let ping = try makeTarget(width: w, height: h)
        let pong = try makeTarget(width: w, height: h)
        let median = try makeTarget(width: bw, height: bh)
        let tmp = try makeTarget(width: bw, height: bh)
        let blur = try makeTarget(width: bw, height: bh)
        let wideTmp = try makeTarget(width: bw, height: bh)
        let blurWide = try makeTarget(width: bw, height: bh)
        let output = try makeTarget(width: w, height: h, storage: .shared)

        guard let cmd = queue.makeCommandBuffer() else { throw MetalRendererError.noDevice }

        let posBuf = device.makeBuffer(bytes: mesh.positions, length: mesh.positions.count * 4, options: [])
        let uvBuf = device.makeBuffer(bytes: mesh.uvs, length: mesh.uvs.count * 4, options: [])
        let idxBuf = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * 2, options: [])

        // ---- Pass 1: mesh warp of source (or inpainted workSource) ----
        drawMesh(cmd, into: warp, texture: workSource ?? source, posBuf: posBuf, uvBuf: uvBuf,
                 idxBuf: idxBuf, indexCount: mesh.indices.count)

        // ---- Pass 1b: warp provided masks through the same mesh ----
        func warpedMask(_ tex: MTLTexture?) -> MTLTexture {
            guard let tex, let t = try? makeTarget(width: w, height: h) else { return zeroTexture }
            drawMesh(cmd, into: t, texture: tex, posBuf: posBuf, uvBuf: uvBuf,
                     idxBuf: idxBuf, indexCount: mesh.indices.count)
            return t
        }
        let wMask    = warpedMask(masks.mask)
        let wUnder   = warpedMask(masks.under)
        let wWrinkle = warpedMask(masks.wrinkle)
        let wFaceIdx = warpedMask(masks.faceIdx)
        let wMakeup  = warpedMask(masks.makeup)
        let wDetail  = warpedMask(masks.detail)
        let wScene   = warpedMask(masks.scene)
        let wStereo  = warpedMask(masks.stereo)

        // ---- Pass 2: low-frequency pyramid (quarter-res median + narrow/wide gaussian) ----
        drawFullscreen(cmd, pso: medianPSO, into: median) { enc in
            enc.setFragmentTexture(warp, index: 0)
            var step = SIMD2<Float>(medianInterval / Float(median.width), medianInterval / Float(median.height))
            enc.setFragmentBytes(&step, length: 8, index: 0)
        }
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

        // Uniform buffers shared across passes 3..6
        var comp = compU(width: w, height: h, split: split, showOriginal: showOriginal, seed: seed, g: globals)
        var faceBuf = faces.count == MetalRenderer.faceUniformFloats
            ? faces
            : Array(repeating: 0, count: MetalRenderer.faceUniformFloats)
        var palBuf = pal.count == 40 ? pal : Array(repeating: 0, count: 40)

        // ---- Pass 3: Spotless + Grease + SkinDB (warp → ping) ----
        drawFullscreen(cmd, pso: spotlessPSO, into: ping) { enc in
            enc.setFragmentTexture(warp, index: 0)
            enc.setFragmentTexture(blur, index: 1)
            enc.setFragmentTexture(blurWide, index: 2)
            enc.setFragmentTexture(wMask, index: 3)
            enc.setFragmentTexture(wFaceIdx, index: 4)
            enc.setFragmentTexture(wDetail, index: 5)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBytes(&faceBuf, length: faceBuf.count * 4, index: 1)
        }

        // ---- Pass 4: Frequency Retouch + RetouchFoggy + Wrinkles (ping → pong) ----
        drawFullscreen(cmd, pso: retouchPSO, into: pong) { enc in
            enc.setFragmentTexture(ping, index: 0)
            enc.setFragmentTexture(blur, index: 1)
            enc.setFragmentTexture(blurWide, index: 2)
            enc.setFragmentTexture(median, index: 3)
            enc.setFragmentTexture(wMask, index: 4)
            enc.setFragmentTexture(wUnder, index: 5)
            enc.setFragmentTexture(wWrinkle, index: 6)
            enc.setFragmentTexture(wFaceIdx, index: 7)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBytes(&faceBuf, length: faceBuf.count * 4, index: 1)
        }

        // ---- Pass 5: LayerBlend Makeup, Stereo, Eyes/Teeth, Hair, Body (pong → ping) ----
        drawFullscreen(cmd, pso: blendPSO, into: ping) { enc in
            enc.setFragmentTexture(pong, index: 0)
            enc.setFragmentTexture(blur, index: 1)
            enc.setFragmentTexture(blurWide, index: 2)
            enc.setFragmentTexture(wMask, index: 3)
            enc.setFragmentTexture(wUnder, index: 4)
            enc.setFragmentTexture(wWrinkle, index: 5)
            enc.setFragmentTexture(wFaceIdx, index: 6)
            enc.setFragmentTexture(wMakeup, index: 7)
            enc.setFragmentTexture(wDetail, index: 8)
            enc.setFragmentTexture(wScene, index: 9)
            enc.setFragmentTexture(wStereo, index: 10)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
            enc.setFragmentBytes(&faceBuf, length: faceBuf.count * 4, index: 1)
            enc.setFragmentBytes(&palBuf, length: palBuf.count * 4, index: 2)
        }

        // ---- Pass 6: LensBlur Bokeh, Studio Light, Glow, Grade, RealGrain (ping → output) ----
        drawFullscreen(cmd, pso: finalPSO, into: output) { enc in
            enc.setFragmentTexture(ping, index: 0)
            enc.setFragmentTexture(blur, index: 1)
            enc.setFragmentTexture(blurWide, index: 2)
            enc.setFragmentTexture(wMask, index: 3)
            enc.setFragmentTexture(source, index: 4)
            enc.setFragmentTexture(wScene, index: 5)
            enc.setFragmentTexture(noiseTexture, index: 6)
            enc.setFragmentBytes(&comp, length: comp.count * 4, index: 0)
        }

        cmd.commit()
        cmd.waitUntilCompleted()
        return output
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

// MARK: - Parameter packing (A..H × 6 = 192 floats)

enum MetalUniforms {
    private static let maxFacesCount = 6

    static func buildFaceUniforms(_ list: [[String: Double]]) -> [Float] {
        var out = [Float](repeating: 0, count: MetalRenderer.faceUniformFloats)
        func n(_ v: Double?) -> Float { Float(max(0, min(1, (v ?? 0) / 100))) }
        func idx(_ v: Double?, _ maxv: Int) -> Float { Float(max(0, min(maxv, Int((v ?? 0).rounded())))) }
        let aOff = 0, bOff = 24, cOff = 48, dOff = 72, eOff = 96, fOff = 120, gOff = 144, hOff = 168
        for i in 0..<maxFacesCount {
            let p = i < list.count ? list[i] : [:]
            out[aOff + i*4 + 0] = n(p["skinSmooth"]);    out[aOff + i*4 + 1] = n(p["skinTexture"])
            out[aOff + i*4 + 2] = n(p["skinTone"]);      out[aOff + i*4 + 3] = n(p["redness"])
            out[bOff + i*4 + 0] = n(p["darkCircles"]);   out[bOff + i*4 + 1] = n(p["eyeBrighten"])
            out[bOff + i*4 + 2] = n(p["eyeClarity"]);    out[bOff + i*4 + 3] = n(p["teethWhite"])
            out[cOff + i*4 + 0] = n(p["blemishRemove"]); out[cOff + i*4 + 1] = n(p["nasolabial"])
            out[cOff + i*4 + 2] = n(p["eyeWrinkles"]);   out[cOff + i*4 + 3] = n(p["neckWrinkles"])
            out[dOff + i*4 + 0] = n(p["doubleChin"]);    out[dOff + i*4 + 1] = n(p["foggySmooth"])
            out[dOff + i*4 + 2] = n(p["skinDB"]);        out[dOff + i*4 + 3] = n(p["greaseRemove"])
            out[eOff + i*4 + 0] = idx(p["lipColor"], 5); out[eOff + i*4 + 1] = n(p["lipMakeup"])
            out[eOff + i*4 + 2] = n(p["blush"]);         out[eOff + i*4 + 3] = idx(p["blushTone"], 3)
            out[fOff + i*4 + 0] = n(p["eyeMakeup"]);     out[fOff + i*4 + 1] = n(p["lashLine"])
            out[fOff + i*4 + 2] = n(p["strayHair"]);     out[fOff + i*4 + 3] = n(p["glassesGlare"])
            out[gOff + i*4 + 0] = n(p["faceStereo"]);    out[gOff + i*4 + 1] = n(p["eyeWhiten"])
            out[gOff + i*4 + 2] = n(p["irisEnhance"]);   out[gOff + i*4 + 3] = n(p["teethRefine"])
            out[hOff + i*4 + 0] = n(p["hairGloss"]);     out[hOff + i*4 + 1] = n(p["hairSeam"])
            out[hOff + i*4 + 2] = n(p["neckRefine"]);    out[hOff + i*4 + 3] = idx(p["makeupBlendMode"], 5)
        }
        return out
    }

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
        g.glow = max(0, n(p["glow"]))
        g.lensBlur = max(0, n(p["lensBlur"]))
        g.bodySkinSmooth = max(0, n(p["bodySkinSmooth"]))
        g.hairGlossGlobal = max(0, n(p["hairGlossGlobal"]))
        g.studioBlendMode = Float(max(0, min(3, Int((p["studioBlendMode"] ?? 0).rounded()))))
        return g
    }
}
#endif
