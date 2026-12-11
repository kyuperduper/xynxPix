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
    var bgImage: CGImage? = nil                 // optional custom replacement background (bgReplaceMode==3)
    var crop: CropTransform = CropTransform()   // non-destructive crop / rotate / flip
    var split: Float = 0
    var showOriginal: Bool = false
    var seed: Float = 0
}

final class Pipeline {
    let renderer: MetalRenderer

    /// Build masks automatically from detected landmarks (pass false to skip).
    var buildMasks = true

    // Per-photo GPU texture & PyramidInpainter LRU cache (eliminates per-frame
    // CGContext decode, 8-texture mask re-upload, and redundant CPU inpainting
    // while dragging sliders).
    private struct InpaintKey: Equatable {
        var autoPyrBucket: Int
        var faceEnabled: Bool
        var spots: [HealSpot]
    }
    private final class GPUSession {
        let width: Int
        let height: Int
        let origRGBA: [UInt8]
        let sourceTex: MTLTexture
        var faceMaskTex: MaskTextures?
        var sceneMaskTex: MaskTextures?
        var inpaintKey: InpaintKey?
        var inpaintWorkTex: MTLTexture?
        var bgImageRef: ObjectIdentifier?
        var bgTex: MTLTexture?
        init(width: Int, height: Int, origRGBA: [UInt8], sourceTex: MTLTexture) {
            self.width = width; self.height = height
            self.origRGBA = origRGBA; self.sourceTex = sourceTex
        }
    }
    private let cacheLock = NSLock()
    private var sessions: [UUID: GPUSession] = [:]
    private var sessionOrder: [UUID] = []
    private let maxCachedSessions = 4
    private let identityMesh: WarpMesh = Warp.buildWarpMesh([])

    init(renderer: MetalRenderer) { self.renderer = renderer }
    convenience init() throws { self.init(renderer: try MetalRenderer()) }

    /// Release cached GPU textures for a removed photo.
    func evictCache(_ cacheID: UUID) {
        cacheLock.lock()
        sessions.removeValue(forKey: cacheID)
        sessionOrder.removeAll { $0 == cacheID }
        cacheLock.unlock()
    }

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
    /// Preview-size frames reuse GPU source/mask/inpaint textures cached per `cache.id`
    /// so interactive slider drags hit GPU directly with zero CPU re-decode or re-upload.
    func process(_ image: CGImage,
                 cache: FaceROICache,
                 params: PipelineParams = PipelineParams(),
                 faceEnabled: Bool = true) throws -> CGImage {
        let w = image.width, h = image.height
        let activeFaces = faceEnabled ? cache.faces : []
        let activeLM = Detection.facesForWarp(activeFaces)

        // Reuse per-photo GPU session when dimensions match (preview fast path).
        // Full-res export uses a temporary path so it doesn't evict the interactive preview cache.
        var session: GPUSession? = nil
        cacheLock.lock()
        if let existing = sessions[cache.id], existing.width == w, existing.height == h {
            session = existing
            sessionOrder.removeAll { $0 == cache.id }
            sessionOrder.append(cache.id)
        }
        cacheLock.unlock()

        let origRGBA: [UInt8]
        let sourceTex: MTLTexture
        let isPreviewSized = max(w, h) <= 2200

        if let s = session {
            origRGBA = s.origRGBA
            sourceTex = s.sourceTex
        } else {
            origRGBA = try Pipeline.cgToRGBA(image)
            sourceTex = try renderer.makeImageTexture(rgba: origRGBA, width: w, height: h)
            if isPreviewSized {
                let fresh = GPUSession(width: w, height: h, origRGBA: origRGBA, sourceTex: sourceTex)
                cacheLock.lock()
                sessions[cache.id] = fresh
                sessionOrder.removeAll { $0 == cache.id }
                sessionOrder.append(cache.id)
                while sessionOrder.count > maxCachedSessions {
                    let oldest = sessionOrder.removeFirst()
                    sessions.removeValue(forKey: oldest)
                }
                cacheLock.unlock()
                session = fresh
            }
        }

        // Mask textures: upload once per photo session and reuse across every slider drag.
        var maskTex = MaskTextures()
        let activeBmp: MaskBitmaps?
        if faceEnabled, let cached = cache.maskBitmaps {
            activeBmp = cached
            if let s = session {
                if let cachedTex = s.faceMaskTex {
                    maskTex = cachedTex
                } else {
                    let built = try MaskRasterizer.textures(cached, renderer: renderer)
                    s.faceMaskTex = built
                    maskTex = built
                }
            } else {
                maskTex = try MaskRasterizer.textures(cached, renderer: renderer)
            }
        } else if let seg = cache.segmentation {
            if let s = session, let cachedScene = s.sceneMaskTex {
                activeBmp = nil
                maskTex = cachedScene
            } else {
                let segData = SegData(width: seg.width, height: seg.height, person: seg.person,
                                      hair: seg.hair.isEmpty ? nil : seg.hair,
                                      clothes: seg.clothes.isEmpty ? nil : seg.clothes,
                                      bodySkin: seg.bodySkin.isEmpty ? nil : seg.bodySkin,
                                      faceSkin: seg.faceSkin.isEmpty ? nil : seg.faceSkin)
                let sceneOnly = MaskRasterizer.build(faces: [], seg: segData)
                activeBmp = sceneOnly
                let built = try MaskRasterizer.textures(sceneOnly, renderer: renderer)
                session?.sceneMaskTex = built
                maskTex = built
            }
        } else {
            activeBmp = nil
        }

        // ---- Pass 0: Coarse-to-Fine Pyramid PatchMatch Inpainting (cached per inputs!) ----
        let autoPyr = max(0, min(1, params.pyramidBlemish / 100))
        let autoBucket = (autoPyr > 0.05 && faceEnabled) ? Int((autoPyr * 100).rounded()) : 0
        let inpaintKey = InpaintKey(autoPyrBucket: autoBucket, faceEnabled: faceEnabled, spots: params.healSpots)

        let workTex: MTLTexture
        if autoBucket == 0 && params.healSpots.isEmpty {
            workTex = sourceTex
        } else if let s = session, s.inpaintKey == inpaintKey, let cachedWork = s.inpaintWorkTex {
            workTex = cachedWork
        } else {
            var workRGBA = origRGBA
            var didInpaint = false
            if autoBucket > 0, let bmp = activeBmp {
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
            let uploaded = didInpaint
                ? try renderer.makeImageTexture(rgba: workRGBA, width: w, height: h)
                : sourceTex
            session?.inpaintKey = inpaintKey
            session?.inpaintWorkTex = uploaded
            workTex = uploaded
        }

        let splats = Warp.buildWarpSplats(activeLM, params: .perFace(params.facesWarp))
        let isIdentityWarp = splats.isEmpty
        let mesh = isIdentityWarp ? identityMesh : Warp.buildWarpMesh(splats)

        let faceU = MetalUniforms.buildFaceUniforms(faceEnabled ? params.facesRetouch : [])
        let globals = MetalUniforms.buildGlobals(params.globals)
        let hsl = MetalUniforms.buildHSL(params.globals)
        let pal = Palette.metalPalette()

        var bgTex: MTLTexture? = nil
        if Int((params.globals["bgReplaceMode"] ?? 0).rounded()) == 3, let bgImg = params.bgImage {
            let ref = ObjectIdentifier(bgImg)
            if let s = session, s.bgImageRef == ref, let cachedBg = s.bgTex {
                bgTex = cachedBg
            } else {
                let bgRGBA = try Pipeline.cgToRGBA(bgImg)
                let uploaded = try renderer.makeImageTexture(rgba: bgRGBA, width: bgImg.width, height: bgImg.height)
                session?.bgImageRef = ref
                session?.bgTex = uploaded
                bgTex = uploaded
            }
        }

        let out = try renderer.render(
            source: sourceTex, workSource: workTex, bgTexture: bgTex,
            mesh: mesh, isIdentityWarp: isIdentityWarp,
            masks: maskTex, globals: globals, faces: faceU, pal: pal, hsl: hsl,
            split: params.split, showOriginal: params.showOriginal, seed: params.seed)
        let cg = try Pipeline.rgbaToCG(renderer.readRGBA(out), width: w, height: h)
        return params.crop.isIdentity ? cg : CropTransform.apply(cg, transform: params.crop)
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
