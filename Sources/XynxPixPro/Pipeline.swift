// End-to-end orchestrator: CGImage + parameters → detection → warp mesh →
// uniforms → Metal render → CGImage. Ties Detection, Warp, MetalUniforms and
// MetalRenderer together so the native app (and a CLI render command) runs the
// same equivalent-reimplementation pipeline as the web branch.
//
// Masks are optional: without them the warp + global grade still apply (the
// renderer binds the source for missing masks, as the web does). Landmark→mask
// texture generation (web face/masks.js) is the next step.

#if canImport(Metal)
import Metal
import CoreGraphics
import Foundation

/// Parameters for one render. Dictionaries use the same keys as the web UI
/// (0..100 sliders; index fields raw) consumed by Warp / MetalUniforms.
struct PipelineParams {
    var facesWarp: [[String: Double]] = []      // per person, largest face first
    var facesRetouch: [[String: Double]] = []   // per person
    var globals: [String: Double] = [:]         // photo-wide grade/background
    var split: Float = 0
    var showOriginal: Bool = false
    var seed: Float = 0
}

final class Pipeline {
    let renderer: MetalRenderer

    init(renderer: MetalRenderer) { self.renderer = renderer }
    convenience init() throws { self.init(renderer: try MetalRenderer()) }

    /// Build masks automatically from detected landmarks (pass false to skip,
    /// e.g. when supplying masks explicitly or to save the rasterization cost).
    var buildMasks = true

    /// Run the full pipeline and return the retouched image.
    func process(_ image: CGImage,
                 detector: PortraitDetecting = NullDetector(),
                 params: PipelineParams = PipelineParams(),
                 masks: MaskTextures? = nil) throws -> CGImage {
        let w = image.width, h = image.height
        let rgba = try Pipeline.cgToRGBA(image)
        let source = try renderer.makeImageTexture(rgba: rgba, width: w, height: h)

        let faces = Detection.facesForWarp(try detector.detectFaces(image))
        let splats = Warp.buildWarpSplats(faces, params: .perFace(params.facesWarp))
        let mesh = Warp.buildWarpMesh(splats)

        // Person segmentation → scene mask for background effects (blur/dim/clean).
        let seg = (try? detector.segment(image)) ?? nil
        let segData = seg.map {
            SegData(width: $0.width, height: $0.height, person: $0.person,
                    hair: $0.hair.isEmpty ? nil : $0.hair,
                    clothes: $0.clothes.isEmpty ? nil : $0.clothes)
        }

        // auto masks from the detected landmarks + segmentation (unless supplied).
        // Build when there is a face OR a scene mask, so background effects work
        // even with no detected face.
        var maskTex = masks ?? MaskTextures()
        if masks == nil && buildMasks && (!faces.isEmpty || segData != nil) {
            let bmp = MaskRasterizer.build(faces: faces, source: (rgba, w, h), seg: segData)
            maskTex = try MaskRasterizer.textures(bmp, renderer: renderer)
        }

        let faceU = MetalUniforms.buildFaceUniforms(params.facesRetouch)
        let globals = MetalUniforms.buildGlobals(params.globals)
        let pal = Palette.metalPalette()

        let out = try renderer.render(
            source: source, mesh: mesh, masks: maskTex, globals: globals,
            faces: faceU, pal: pal, split: params.split,
            showOriginal: params.showOriginal, seed: params.seed)
        return try Pipeline.rgbaToCG(renderer.readRGBA(out), width: w, height: h)
    }

    // MARK: - CGImage <-> RGBA8 (top-left origin, premultiplied last)

    static func cgToRGBA(_ image: CGImage) throws -> [UInt8] {
        let w = image.width, h = image.height
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw MetalRendererError.noDevice }
        // A bitmap context's memory row 0 is already the image top when the image
        // is drawn unflipped, so the buffer is top-down (matches landmarks, mask
        // bitmaps and Metal's top-left texture origin). Do NOT add a y-flip here:
        // it made the buffer bottom-up and mirrored every face/scene effect.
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
