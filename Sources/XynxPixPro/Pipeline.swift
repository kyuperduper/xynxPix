// End-to-end orchestrator:
//   CGImage + parameters → FaceROICache (detection + parsing + masks) →
//   Pass 0 PyramidInpainter (manual spots + auto large-blemish ROI) →
//   warp mesh → Metal multi-pass renderer → CGImage.
//
// License boundary: equivalent reimplementation only.

#if canImport(Metal)
import Metal
import CoreGraphics
import Foundation

/// Parameters for one render. Dictionaries use 0..100 (or -100..100 for tone)
/// slider units consumed by Warp / MetalUniforms.
struct PipelineParams {
    var facesWarp: [[String: Double]] = []      // per person, largest face first
    var facesRetouch: [[String: Double]] = []   // per person
    var globals: [String: Double] = [:]         // photo-wide grade/background/effects
    var healSpots: [HealSpot] = []              // manual spot-healing targets
    var pyramidBlemish: Double = 0              // 0..100 auto pyramid PatchMatch blemish removal
    var split: Float = 0
    var showOriginal: Bool = false
    var seed: Float = 0
}

final class Pipeline {
    let renderer: MetalRenderer

    init(renderer: MetalRenderer) { self.renderer = renderer }
    convenience init() throws { self.init(renderer: try MetalRenderer()) }

    /// Build masks automatically from detected landmarks (pass false to skip).
    var buildMasks = true

    /// Prepare a reusable FaceROICache (faces, segmentation, optional face parsing,
    /// and pre-rasterized mask bitmaps) once per photo so slider drags stay fast.
    func prepareCache(_ image: CGImage, detector: PortraitDetecting,
                      detectorName: String = "custom") throws -> FaceROICache {
        let w = image.width, h = image.height
        let rgba = try Pipeline.cgToRGBA(image)
        let faces = try detector.detectFaces(image)
        let seg = (try? detector.segment(image)) ?? nil
        let parsings = (try? detector.parseFaces(image, faces: faces)) ?? []

        let segData = seg.map {
            SegData(width: $0.width, height: $0.height, person: $0.person,
                    hair: $0.hair.isEmpty ? nil : $0.hair,
                    clothes: $0.clothes.isEmpty ? nil : $0.clothes,
                    bodySkin: $0.bodySkin.isEmpty ? nil : $0.bodySkin,
                    faceSkin: $0.faceSkin.isEmpty ? nil : $0.faceSkin)
        }
        var bmp: MaskBitmaps? = nil
        if buildMasks && (!faces.isEmpty || segData != nil) {
            bmp = MaskRasterizer.build(
                faces: Detection.facesForWarp(faces),
                source: (rgba, w, h),
                seg: segData,
                parsings: parsings)
        }
        return FaceROICache(faces: faces, segmentation: seg, parsings: parsings,
                            maskBitmaps: bmp, detectorName: detectorName)
    }

    /// Run the full pipeline using a prebuilt FaceROICache (fast path for GUI & export).
    func process(_ image: CGImage,
                 cache: FaceROICache,
                 params: PipelineParams = PipelineParams(),
                 faceEnabled: Bool = true) throws -> CGImage {
        let w = image.width, h = image.height
        let origRGBA = try Pipeline.cgToRGBA(image)
        let activeFaces = faceEnabled ? cache.faces : []
        let activeLM = Detection.facesForWarp(activeFaces)

        // Mask bitmaps: reuse cached bitmaps when faces are active; if faces are
        // toggled off, keep only the scene mask so background/body effects still work.
        var maskTex = MaskTextures()
        let activeBmp: MaskBitmaps?
        if faceEnabled, let cached = cache.maskBitmaps {
            activeBmp = cached
            maskTex = try MaskRasterizer.textures(cached, renderer: renderer)
        } else if let seg = cache.segmentation {
            let segData = SegData(width: seg.width, height: seg.height, person: seg.person,
                                  hair: seg.hair.isEmpty ? nil : seg.hair,
                                  clothes: seg.clothes.isEmpty ? nil : seg.clothes,
                                  bodySkin: seg.bodySkin.isEmpty ? nil : seg.bodySkin,
                                  faceSkin: seg.faceSkin.isEmpty ? nil : seg.faceSkin)
            let sceneOnly = MaskRasterizer.build(faces: [], seg: segData)
            activeBmp = sceneOnly
            maskTex = try MaskRasterizer.textures(sceneOnly, renderer: renderer)
        } else {
            activeBmp = nil
        }

        // ---- Pass 0: Coarse-to-Fine Pyramid PatchMatch Inpainting (CPU ROI) ----
        var workRGBA = origRGBA
        var didInpaint = false
        let autoPyr = max(0, min(1, params.pyramidBlemish / 100))
        if autoPyr > 0.05, faceEnabled, let bmp = activeBmp {
            let autoMask = PyramidInpainter.detectAutoBlemishMask(
                rgba: workRGBA, width: w, height: h,
                skinMaskRGBA: bmp.mask, maskSize: bmp.size, sensitivity: autoPyr)
            let healed = PyramidInpainter.inpaint(
                rgba: workRGBA, width: w, height: h, mask: autoMask, strength: autoPyr)
            if healed != workRGBA { workRGBA = healed; didInpaint = true }
        }
        if !params.healSpots.isEmpty {
            workRGBA = PyramidInpainter.inpaintSpots(
                rgba: workRGBA, width: w, height: h, spots: params.healSpots, strength: 1.0)
            didInpaint = true
        }

        let sourceTex = try renderer.makeImageTexture(rgba: origRGBA, width: w, height: h)
        let workTex = didInpaint
            ? try renderer.makeImageTexture(rgba: workRGBA, width: w, height: h)
            : sourceTex

        let splats = Warp.buildWarpSplats(activeLM, params: .perFace(params.facesWarp))
        let mesh = Warp.buildWarpMesh(splats)

        let faceU = MetalUniforms.buildFaceUniforms(faceEnabled ? params.facesRetouch : [])
        let globals = MetalUniforms.buildGlobals(params.globals)
        let pal = Palette.metalPalette()

        let out = try renderer.render(
            source: sourceTex, workSource: workTex, mesh: mesh, masks: maskTex,
            globals: globals, faces: faceU, pal: pal, split: params.split,
            showOriginal: params.showOriginal, seed: params.seed)
        return try Pipeline.rgbaToCG(renderer.readRGBA(out), width: w, height: h)
    }

    /// Convenience one-shot API (runs detection + masks + render).
    func process(_ image: CGImage,
                 detector: PortraitDetecting = NullDetector(),
                 params: PipelineParams = PipelineParams(),
                 masks: MaskTextures? = nil) throws -> CGImage {
        if let masks {
            // Explicit pre-supplied MaskTextures bypass cache rasterization
            let w = image.width, h = image.height
            let rgba = try Pipeline.cgToRGBA(image)
            let source = try renderer.makeImageTexture(rgba: rgba, width: w, height: h)
            let faces = Detection.facesForWarp(try detector.detectFaces(image))
            let splats = Warp.buildWarpSplats(faces, params: .perFace(params.facesWarp))
            let mesh = Warp.buildWarpMesh(splats)
            let faceU = MetalUniforms.buildFaceUniforms(params.facesRetouch)
            let globals = MetalUniforms.buildGlobals(params.globals)
            let pal = Palette.metalPalette()
            let out = try renderer.render(
                source: source, mesh: mesh, masks: masks, globals: globals,
                faces: faceU, pal: pal, split: params.split,
                showOriginal: params.showOriginal, seed: params.seed)
            return try Pipeline.rgbaToCG(renderer.readRGBA(out), width: w, height: h)
        }
        let cache = try prepareCache(image, detector: detector)
        return try process(image, cache: cache, params: params, faceEnabled: true)
    }

    // MARK: - CGImage <-> RGBA8 (top-left origin, premultiplied last)

    static func cgToRGBA(_ image: CGImage) throws -> [UInt8] {
        let w = image.width, h = image.height
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw MetalRendererError.noDevice }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { throw MetalRendererError.noDevice }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        return Array(UnsafeBufferPointer(start: p, count: w * h * 4))
    }

    static func rgbaToCG(_ rgba: [UInt8], width: Int, height: Int) throws -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw MetalRendererError.noDevice
        }
        guard let img = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ) else { throw MetalRendererError.noDevice }
        return img
    }
}
#endif
