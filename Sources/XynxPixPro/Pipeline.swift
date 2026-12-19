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
    var protectedFaceIndices: Set<Int> = []     // photo-local detection slots, never identities
    var manualProtectionRegions: [ManualProtectionRegion] = [] // source raster, not detector slots
    var identitySafe = false                    // mild, constrained natural profile
    var faceTone = FaceToneEdits()              // one original raster, photo-local face anchors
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

    /// Mask side used for a full-size export: the preview's 512px masks are
    /// stretched over the whole photo, so lips, eyes and hairline edges go soft on
    /// large exports. Scale with the image, capped to keep CPU time reasonable.
    static func exportMaskSize(forImageMaxDim maxDim: Int) -> Int {
        let base = MaskRasterizer.maskSize
        guard maxDim > 1600 else { return base }
        let scaled = Int((Double(base) * Double(maxDim) / 1600.0).rounded())
        return min(2048, max(base, (scaled / 64) * 64))
    }

    /// Reuse a preview cache's detections (normalised landmarks, segmentation,
    /// face parsing) and re-rasterise its masks at a resolution that suits
    /// `image`. Detection is not run again, so the export matches the preview.
    func exportCache(from base: FaceROICache, for image: CGImage) -> FaceROICache {
        let size = Pipeline.exportMaskSize(forImageMaxDim: max(image.width, image.height))
        guard buildMasks, size > MaskRasterizer.maskSize, base.maskBitmaps != nil else { return base }
        let segData = base.segmentation.map {
            SegData(width: $0.width, height: $0.height, person: $0.person,
                    hair: $0.hair.isEmpty ? nil : $0.hair,
                    clothes: $0.clothes.isEmpty ? nil : $0.clothes,
                    bodySkin: $0.bodySkin.isEmpty ? nil : $0.bodySkin,
                    faceSkin: $0.faceSkin.isEmpty ? nil : $0.faceSkin)
        }
        // The skin refine samples colour from the source; a mask-sized decode is enough.
        let sample = Pipeline.scaled(image, maxDim: size)
        guard let rgba = try? Pipeline.cgToRGBA(sample) else { return base }
        var cache = base
        cache.id = UUID()   // never share the preview's GPU session
        cache.maskBitmaps = MaskRasterizer.build(
            faces: Detection.facesForWarp(base.faces), size: size,
            source: (rgba, sample.width, sample.height),
            seg: segData, parsings: base.parsings)
        return cache
    }

    /// Aspect-preserving downscale that keeps the image's working colour space.
    static func scaled(_ img: CGImage, maxDim: Int) -> CGImage {
        let w = img.width, h = img.height
        let scale = min(1.0, Double(maxDim) / Double(max(w, h)))
        if scale >= 1 { return img }
        let nw = max(1, Int((Double(w) * scale).rounded()))
        let nh = max(1, Int((Double(h) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
            space: ColorManagement.workingSpace(for: img),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? img
    }

    /// Run the full pipeline using a prebuilt FaceROICache (fast path for GUI & export).
    /// Preview-size frames reuse GPU source/mask/inpaint textures cached per `cache.id`
    /// so interactive slider drags hit GPU directly with zero CPU re-decode or re-upload.
    func process(_ image: CGImage,
                 cache: FaceROICache,
                 params requested: PipelineParams = PipelineParams(),
                 faceEnabled: Bool = true) throws -> CGImage {
        let manual = requested.manualProtectionRegions
        guard manual.count <= ManualProtectionRegion.limit,
              Set(manual.map(\.id)).count == manual.count else {
            throw MetalRendererError.pipeline("수동 보호 영역의 개수나 식별자가 잘못되었습니다. 영역을 다시 지정해 주세요.")
        }
        var protection = try requested.protectedFaceIndices.sorted().map { index in
            guard let region = PeopleProtection.region(index, in: cache) else {
                throw MetalRendererError.pipeline("보호할 인물 위치를 확인할 수 없습니다. 인물을 다시 검토해 주세요.")
            }
            return region
        }
        let manualProtection = try manual.map { item in
            guard let region = PeopleProtection.region(item) else {
                throw MetalRendererError.pipeline("수동 보호 영역을 확인할 수 없습니다. 영역을 다시 지정해 주세요.")
            }
            return region
        }
        protection += manualProtection
        let params = PeopleProtection.effectiveParams(requested)
        let w = image.width, h = image.height
        guard max(w, h) <= MetalRenderer.maxTextureDimension else {
            throw MetalRendererError.pipeline("image \(w)×\(h) exceeds the GPU texture limit")
        }
        let space = ColorManagement.workingSpace(for: image)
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
            origRGBA = try Pipeline.cgToRGBA(image, in: space)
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
        let tonePatches = try requested.faceTone.resolved(in: cache).filter {
            !requested.protectedFaceIndices.contains($0.slot)
        }
        guard isIdentityWarp || tonePatches.isEmpty else {
            throw MetalRendererError.pipeline("얼굴 형태 보정과 개별 얼굴 톤을 같은 사진에 적용할 수 없습니다.")
        }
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
                let bgRGBA = try Pipeline.cgToRGBA(bgImg, in: space)
                let uploaded = try renderer.makeImageTexture(rgba: bgRGBA, width: bgImg.width, height: bgImg.height)
                session?.bgImageRef = ref
                session?.bgTex = uploaded
                bgTex = uploaded
            }
        }

        var outRGBA = try renderer.renderRGBA(
            source: sourceTex, workSource: workTex, bgTexture: bgTex,
            mesh: mesh, isIdentityWarp: isIdentityWarp,
            masks: maskTex, globals: globals, faces: faceU, pal: pal, hsl: hsl,
            split: params.split, showOriginal: params.showOriginal, seed: params.seed)
        if !params.showOriginal {
            FaceToneEdits.apply(tonePatches, into: &outRGBA, width: w, height: h, split: params.split,
                                faceArea: cache.maskBitmaps)
        }
        PeopleProtection.restore(regions: protection, from: origRGBA, into: &outRGBA, width: w, height: h)
        let cg = try Pipeline.rgbaToCG(outRGBA, width: w, height: h, colorSpace: space)
        return params.crop.isIdentity ? cg : CropTransform.apply(cg, transform: params.crop)
    }

    /// Convenience one-shot API (runs detection + masks + render).
    func process(_ image: CGImage,
                 detector: PortraitDetecting = NullDetector(),
                 params: PipelineParams = PipelineParams(),
                 masks: MaskTextures? = nil) throws -> CGImage {
        if let masks {
            guard params.protectedFaceIndices.isEmpty, params.manualProtectionRegions.isEmpty,
                  !params.identitySafe, params.faceTone.isEmpty else {
                throw MetalRendererError.pipeline("보호 영역은 일반 사진 렌더 경로에서만 적용할 수 있습니다.")
            }
            // Explicit pre-supplied MaskTextures bypass cache rasterization
            let w = image.width, h = image.height
            let space = ColorManagement.workingSpace(for: image)
            let rgba = try Pipeline.cgToRGBA(image, in: space)
            let source = try renderer.makeImageTexture(rgba: rgba, width: w, height: h)
            let faces = Detection.facesForWarp(try detector.detectFaces(image))
            let splats = Warp.buildWarpSplats(faces, params: .perFace(params.facesWarp))
            let mesh = Warp.buildWarpMesh(splats)
            let faceU = MetalUniforms.buildFaceUniforms(params.facesRetouch)
            let globals = MetalUniforms.buildGlobals(params.globals)
            let pal = Palette.metalPalette()
            let outRGBA = try renderer.renderRGBA(
                source: source, mesh: mesh, masks: masks, globals: globals,
                faces: faceU, pal: pal, split: params.split,
                showOriginal: params.showOriginal, seed: params.seed)
            return try Pipeline.rgbaToCG(outRGBA, width: w, height: h, colorSpace: space)
        }
        let cache: FaceROICache
        do {
            cache = try prepareCache(image, detector: detector)
        } catch {
            // A manually marked rectangle is valid even without a working detector.
            // Never use this fallback for protection tied to a requested detector slot.
            guard !params.manualProtectionRegions.isEmpty, params.protectedFaceIndices.isEmpty,
                  params.faceTone.isEmpty else { throw error }
            cache = FaceROICache()
        }
        defer { evictCache(cache.id) }
        return try process(image, cache: cache, params: params, faceEnabled: true)
    }

    // MARK: - CGImage <-> RGBA8 (top-left origin, premultiplied last)

    /// Decode into 8-bit RGBA in `space` (default: the image's own working space,
    /// Display P3 for wide-gamut sources, sRGB otherwise).
    static func cgToRGBA(_ image: CGImage, in space: CGColorSpace? = nil) throws -> [UInt8] {
        let w = image.width, h = image.height
        let cs = space ?? ColorManagement.workingSpace(for: image)
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw MetalRendererError.noDevice }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { throw MetalRendererError.noDevice }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        return Array(UnsafeBufferPointer(start: p, count: w * h * 4))
    }

    /// Wrap 8-bit RGBA as a CGImage tagged with `colorSpace`.
    static func rgbaToCG(_ rgba: [UInt8], width: Int, height: Int,
                         colorSpace: CGColorSpace = ColorManagement.sRGB) throws -> CGImage {
        let cs = colorSpace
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
