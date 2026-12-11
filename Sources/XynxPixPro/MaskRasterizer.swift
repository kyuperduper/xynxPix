// Rasterize the auto-mask shapes (MaskShapes) into the composite mask bitmaps,
// ported from web/js/face/masks.js. CoreGraphics fills stand in for the web's
// canvas 2D, a separable gaussian stands in for the CSS `blur()` soft edge, and
// the HSV skin refine mirrors refineSkinWithHsv. Pure CPU (CoreGraphics only);
// the Metal upload into MaskTextures is guarded.
//
// Channel layout (matches the composite shader):
//   mask    R skin (eyes/brows/lips removed, neck in), G eyes, B teeth
//   under   R under-eye, G under-chin shadow
//   wrinkle R nasolabial, G eye wrinkles, B neck wrinkles
//   makeup  R lips, G blush, B eyelid shadow
//   detail  R stray-hair ring, G glasses lens+bridge, B lash line
//   index   R per-person index code ((i+1)*7, up to 32 faces)
//   scene   R person matte, G hair, B clothes
//
// License boundary: formula/parameter reimplementation only.

import Foundation
import CoreGraphics

/// Person segmentation (0..1 coverage at the segmenter's native resolution).
struct SegData {
    var width: Int
    var height: Int
    var person: [Float]
    var hair: [Float]?
    var clothes: [Float]?
    var bodySkin: [Float]? = nil
    var faceSkin: [Float]? = nil
}

/// CPU-rasterized composite mask bitmaps (size×size RGBA, top-left origin).
struct MaskBitmaps {
    let size: Int
    var mask: [UInt8]       // R skin, G eyes, B teeth, A sclera
    var under: [UInt8]      // R under-eye, G under-chin, B iris, A hairSeam
    var wrinkle: [UInt8]    // R nasolabial, G eye, B neck, A teethGap
    var makeup: [UInt8]     // R lips, G blush, B eyelid
    var detail: [UInt8]     // R stray-hair ring, G glasses, B lash, A T-zone
    var index: [UInt8]      // R per-person index code
    var scene: [UInt8]?     // R person matte, G hair, B clothes, A bodySkin
    var stereo: [UInt8]     // R highlight guide, G shadow guide, B faceSkin
}

enum MaskRasterizer {
    static let maskSize = 512
    static let faceIndexSteps = 7

    // MARK: - Public build

    static func build(faces: [[LMPoint]], size: Int = maskSize,
                      source: (rgba: [UInt8], width: Int, height: Int)? = nil,
                      seg: SegData? = nil,
                      parsings: [FaceParsingMask] = []) -> MaskBitmaps {
        let list = Array(faces.filter { $0.count >= 400 }.prefix(DetectConfig.maxFaces))
        let sceneBmp = seg.flatMap { renderScene($0, size) }
        if list.isEmpty {
            let zero = [UInt8](repeating: 0, count: size * size * 4)
            return MaskBitmaps(size: size, mask: zero, under: zero, wrinkle: zero,
                               makeup: zero, detail: zero, index: zero, scene: sceneBmp, stereo: zero)
        }
        let shapes = list.map { MaskShapes.buildMaskShapes($0) }
        let s = Double(size)

        // --- mask: skin / eyes / teeth / sclera (eyes minus iris) ---
        var skinC = grayChannel(size, blur: s * 0.012) { ctx, sz in
            for f in shapes {
                fillPoly(ctx, f.skin, sz)
                fillPoly(ctx, f.neck, sz)
            }
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            for f in shapes { for h in f.holes { fillPoly(ctx, h, sz) } }
        }
        var eyeC = grayChannel(size, blur: s * 0.004) { ctx, sz in
            for f in shapes { for e in f.eyes { fillPoly(ctx, e, sz) } }
        }
        var teethC = grayChannel(size, blur: s * 0.003) { ctx, sz in
            for f in shapes { fillPoly(ctx, f.teeth, sz) }
        }
        let irisC = grayChannel(size, blur: s * 0.0025) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.iris, sz) }
        }
        // Sclera = eye minus slightly expanded iris
        let scleraC = grayChannel(size, blur: s * 0.003) { ctx, sz in
            for f in shapes { for e in f.eyes { fillPoly(ctx, e, sz) } }
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            for f in shapes {
                let expandedIris = f.iris.map { MaskEllipse(x: $0.x, y: $0.y, rx: $0.rx * 1.15, ry: $0.ry * 1.15) }
                fillEllipses(ctx, expandedIris, sz)
            }
        }

        // --- under: under-eye / under-chin / iris / hairSeam ---
        let underC = grayChannel(size, blur: s * 0.012) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.underEye, sz) }
        }
        let chinC = grayChannel(size, blur: s * 0.010) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.chinShadow, sz) }
        }
        let hairSeamC = grayChannel(size, blur: s * 0.006) { ctx, sz in
            for f in shapes { fillPoly(ctx, f.hairSeam, sz) }
        }
        let under = pack(size, underC, chinC, irisC, hairSeamC)

        // --- wrinkle: nasolabial / eye / neck / teethGap ---
        let nasoC = grayChannel(size, blur: s * 0.0025) { ctx, sz in
            for f in shapes { for p in f.nasolabial { fillPoly(ctx, p, sz) } }
        }
        let eyeWrinkleC = grayChannel(size, blur: 0) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.eyeWrinkles, sz) }
        }
        let neckWrinkleC = grayChannel(size, blur: s * 0.006) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.neckWrinkles, sz) }
        }
        let wrinkle = pack(size, nasoC, eyeWrinkleC, neckWrinkleC, teethC)

        // --- makeup: lips / blush / eyelid / foreheadWrinkles ---
        var lipsC = grayChannel(size, blur: s * 0.003) { ctx, sz in
            for f in shapes { fillPoly(ctx, f.lips, sz) }
        }
        let blushC = grayChannel(size, blur: s * 0.018) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.blush, sz) }
        }
        let eyelidC = grayChannel(size, blur: s * 0.005) { ctx, sz in
            for f in shapes { for p in f.eyelid { fillPoly(ctx, p, sz) } }
        }
        let foreheadWrC = grayChannel(size, blur: s * 0.008) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.foreheadWrinkles, sz) }
        }

        // --- detail: stray hair / glasses / lash / T-zone ---
        let strayC = grayChannel(size, blur: s * 0.004) { ctx, sz in
            for f in shapes { fillPoly(ctx, f.strayRing, sz) }
        }
        var glassesC = grayChannel(size, blur: s * 0.006) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.glasses, sz) }
            ctx.setFillColor(CGColor(gray: 0.45, alpha: 1))
            for f in shapes { fillPoly(ctx, f.glassesBridge, sz) }
        }
        let lashC = grayChannel(size, blur: s * 0.002) { ctx, sz in
            for f in shapes { for p in f.lash { fillPoly(ctx, p, sz) } }
        }
        let tZoneC = grayChannel(size, blur: s * 0.015) { ctx, sz in
            for f in shapes { for p in f.tZone { fillPoly(ctx, p, sz) } }
        }

        // --- Optional pixel-accurate FaceParsing (BiSeNet 19-class) refinement ---
        if !parsings.isEmpty {
            applyFaceParsingRefinement(
                parsings: parsings, size: size,
                skin: &skinC, eyes: &eyeC, teeth: &teethC, lips: &lipsC, glasses: &glassesC)
        }

        var mask = pack(size, skinC, eyeC, teethC, scleraC)
        if let source { refineSkinWithHsv(&mask, size: size, source: source) }

        let makeup = pack(size, lipsC, blushC, eyelidC, foreheadWrC)
        let detail = pack(size, strayC, glassesC, lashC, tZoneC)

        // --- stereo: FaceStereo 3D highlight / shadow / faceSkin / eyeBags ---
        let stHiC = grayChannel(size, blur: s * 0.020) { ctx, sz in
            for f in shapes { for p in f.stereoHighlight { fillPoly(ctx, p, sz) } }
        }
        let stShC = grayChannel(size, blur: s * 0.022) { ctx, sz in
            for f in shapes { for p in f.stereoShadow { fillPoly(ctx, p, sz) } }
        }
        let eyeBagsC = grayChannel(size, blur: s * 0.010) { ctx, sz in
            for f in shapes { fillEllipses(ctx, f.eyeBags, sz) }
        }
        let stereo = pack(size, stHiC, stShC, skinC, eyeBagsC)

        // --- per-person index (rings/glasses/seam first, faces/necks on top) ---
        let indexC = grayRaw(size) { ctx, sz in
            for (i, f) in shapes.enumerated() {
                let v = min(255, (i + 1) * faceIndexSteps)
                ctx.setFillColor(CGColor(gray: CGFloat(v) / 255, alpha: 1))
                fillPoly(ctx, f.strayRing, sz)
                fillPoly(ctx, f.hairSeam, sz)
                fillPoly(ctx, f.glassesBridge, sz)
                fillEllipses(ctx, f.glasses, sz)
            }
            for (i, f) in shapes.enumerated() {
                let v = min(255, (i + 1) * faceIndexSteps)
                ctx.setFillColor(CGColor(gray: CGFloat(v) / 255, alpha: 1))
                fillPoly(ctx, MaskShapes.expandPolygon(f.skin, 1.12), sz)
                fillPoly(ctx, f.neck, sz)
            }
        }
        let browC = grayChannel(size, blur: s * 0.004) { ctx, sz in
            for f in shapes { for b in f.eyebrows { fillPoly(ctx, b, sz) } }
        }
        let index = pack(size, indexC, browC, nil)

        return MaskBitmaps(size: size, mask: mask, under: under, wrinkle: wrinkle,
                           makeup: makeup, detail: detail, index: index, scene: sceneBmp, stereo: stereo)
    }

    /// Refine polygon-rasterized masks with pixel-accurate CelebAMask-HQ 19-class parsing.
    private static func applyFaceParsingRefinement(
        parsings: [FaceParsingMask], size: Int,
        skin: inout [UInt8], eyes: inout [UInt8], teeth: inout [UInt8],
        lips: inout [UInt8], glasses: inout [UInt8]
    ) {
        for p in parsings {
            let x0 = max(0, Int(floor(p.x0 * Double(size))))
            let x1 = min(size - 1, Int(ceil(p.x1 * Double(size))))
            let y0 = max(0, Int(floor(p.y0 * Double(size))))
            let y1 = min(size - 1, Int(ceil(p.y1 * Double(size))))
            guard x1 >= x0, y1 >= y0 else { continue }
            for y in y0...y1 {
                let v = (Double(y) + 0.5) / Double(size)
                for x in x0...x1 {
                    let u = (Double(x) + 0.5) / Double(size)
                    let cls = p.classAt(u: u, v: v)
                    let idx = y * size + x
                    switch cls {
                    case 1, 10, 14: // skin, nose, neck → boost/preserve skin
                        skin[idx] = max(skin[idx], 220)
                    case 2, 3, 17, 18, 16: // brows, hair, hat, cloth → hard-protect from skin retouch
                        skin[idx] = UInt8(Double(skin[idx]) * 0.12)
                    case 4, 5: // eyes
                        skin[idx] = 0
                        eyes[idx] = max(eyes[idx], 235)
                    case 6: // eyeglasses
                        skin[idx] = UInt8(Double(skin[idx]) * 0.15)
                        glasses[idx] = max(glasses[idx], 235)
                    case 11: // inner mouth / teeth
                        skin[idx] = 0
                        teeth[idx] = max(teeth[idx], 220)
                    case 12, 13: // upper / lower lip
                        skin[idx] = 0
                        lips[idx] = max(lips[idx], 235)
                    default:
                        break
                    }
                }
            }
        }
    }

    // MARK: - CoreGraphics rasterization

    private static func grayContext(_ size: Int) -> (CGContext, Int) {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(size))   // flip to top-left origin, y down
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return (ctx, size)
    }

    /// Read the context's gray plane into a tight size×size byte buffer.
    private static func readGray(_ ctx: CGContext, _ size: Int) -> [UInt8] {
        let stride = ctx.bytesPerRow
        guard let base = ctx.data else { return [UInt8](repeating: 0, count: size * size) }
        let p = base.bindMemory(to: UInt8.self, capacity: stride * size)
        var out = [UInt8](repeating: 0, count: size * size)
        for y in 0..<size {
            let row = y * stride
            for x in 0..<size { out[y * size + x] = p[row + x] }
        }
        return out
    }

    /// Rasterize a channel with an optional gaussian soft edge (blur in px).
    private static func grayChannel(_ size: Int, blur: Double, _ draw: (CGContext, Double) -> Void) -> [UInt8] {
        let (ctx, _) = grayContext(size)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        draw(ctx, Double(size))
        var bytes = readGray(ctx, size)
        if blur > 0 { gaussianBlur(&bytes, size: size, sigma: blur) }
        return bytes
    }

    /// Rasterize with no default fill colour / no blur / no antialias (crisp index channel).
    private static func grayRaw(_ size: Int, _ draw: (CGContext, Double) -> Void) -> [UInt8] {
        let (ctx, _) = grayContext(size)
        ctx.setShouldAntialias(false)
        ctx.setAllowsAntialiasing(false)
        draw(ctx, Double(size))
        return readGray(ctx, size)
    }

    private static func fillPoly(_ ctx: CGContext, _ poly: [LMPoint], _ size: Double) {
        guard poly.count >= 3 else { return }
        ctx.beginPath()
        ctx.move(to: CGPoint(x: poly[0].x * size, y: poly[0].y * size))
        for p in poly.dropFirst() { ctx.addLine(to: CGPoint(x: p.x * size, y: p.y * size)) }
        ctx.closePath()
        ctx.fillPath()
    }

    private static func fillEllipses(_ ctx: CGContext, _ ellipses: [MaskEllipse], _ size: Double) {
        for e in ellipses {
            ctx.fillEllipse(in: CGRect(x: (e.x - e.rx) * size, y: (e.y - e.ry) * size,
                                       width: e.rx * 2 * size, height: e.ry * 2 * size))
        }
    }

    // MARK: - Fast O(1)-per-pixel 3-pass sliding-window Gaussian blur

    private static func gaussianBlur(_ bytes: inout [UInt8], size: Int, sigma: Double) {
        guard sigma >= 0.4, size > 1 else { return }
        // 3 box passes of radius r approximate Gaussian(sigma) with sigma^2 ≈ 3 * ((2r+1)^2 - 1) / 12
        let r = max(1, min(size - 1, Int(((sigma * 1.15).rounded()))))
        let win = Double(2 * r + 1)
        let inv = 1.0 / win
        var a = bytes.map { Double($0) }
        var b = [Double](repeating: 0, count: size * size)

        for _ in 0..<3 {
            // Horizontal sliding sum
            for y in 0..<size {
                let row = y * size
                var sum = a[row] * Double(r + 1)
                for k in 1...r { sum += a[row + min(size - 1, k)] }
                b[row] = sum * inv
                for x in 1..<size {
                    let addIdx = min(size - 1, x + r)
                    let remIdx = max(0, x - r - 1)
                    sum += a[row + addIdx] - a[row + remIdx]
                    b[row + x] = sum * inv
                }
            }
            // Vertical sliding sum
            for x in 0..<size {
                var sum = b[x] * Double(r + 1)
                for k in 1...r { sum += b[min(size - 1, k) * size + x] }
                a[x] = sum * inv
                for y in 1..<size {
                    let addY = min(size - 1, y + r)
                    let remY = max(0, y - r - 1)
                    sum += b[addY * size + x] - b[remY * size + x]
                    a[y * size + x] = sum * inv
                }
            }
        }
        for i in bytes.indices { bytes[i] = UInt8(min(255, max(0, a[i].rounded()))) }
    }

    // MARK: - Channel packing

    private static func pack(_ size: Int, _ r: [UInt8]?, _ g: [UInt8]?, _ b: [UInt8]?,
                             _ a: [UInt8]? = nil) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size * size * 4)
        let n = size * size
        for i in 0..<n {
            let o = i * 4
            out[o] = r?[i] ?? 0
            out[o + 1] = g?[i] ?? 0
            out[o + 2] = b?[i] ?? 0
            out[o + 3] = a?[i] ?? 255
        }
        return out
    }

    // MARK: - HSV skin refine (mirrors refineSkinWithHsv)

    private static func refineSkinWithHsv(_ mask: inout [UInt8], size: Int,
                                          source: (rgba: [UInt8], width: Int, height: Int)) {
        let src = sampleSource(source, size: size)   // size×size RGBA, top-left

        // face-region HSV statistics over strongly masked pixels (R >= 128)
        var count = 0
        var sumHc = 0.0, sumHs = 0.0, sumS = 0.0, sumV = 0.0, sumS2 = 0.0, sumV2 = 0.0
        let n = size * size
        for i in 0..<n {
            if mask[i * 4] < 128 { continue }
            let o = i * 4
            let hsv = Retouch.rgbToHsv(Double(src[o]) / 255, Double(src[o + 1]) / 255, Double(src[o + 2]) / 255)
            let ang = hsv.x * Double.pi * 2
            sumHc += cos(ang); sumHs += sin(ang)
            sumS += hsv.y; sumV += hsv.z; sumS2 += hsv.y * hsv.y; sumV2 += hsv.z * hsv.z
            count += 1
        }
        var meanHsv: SIMD3<Double>? = nil
        var stdHsv: SIMD3<Double>? = nil
        var adaptiveWeight = 0.0
        if count >= 100 {
            let c = Double(count)
            let meanH = (atan2(sumHs, sumHc) / (Double.pi * 2) + 1).truncatingRemainder(dividingBy: 1)
            let meanS = sumS / c, meanV = sumV / c
            let rBar = min(1, (sumHc * sumHc + sumHs * sumHs).squareRoot() / c)
            let stdH = rBar > 0.01 ? (max(0, -2 * log(rBar)).squareRoot()) / (Double.pi * 2) : 0.05
            meanHsv = SIMD3(meanH, meanS, meanV)
            stdHsv = SIMD3(stdH,
                           max(0, sumS2 / c - meanS * meanS).squareRoot(),
                           max(0, sumV2 / c - meanV * meanV).squareRoot())
            adaptiveWeight = 0.4
        }

        for i in 0..<n {
            if mask[i * 4] == 0 { continue }
            let o = i * 4
            let score = Retouch.skinScore(Double(src[o]) / 255, Double(src[o + 1]) / 255, Double(src[o + 2]) / 255,
                                          meanHsv: meanHsv, stdHsv: stdHsv, adaptiveWeight: adaptiveWeight)
            // keep a 35% floor so shadowed skin still gets a softened correction
            mask[i * 4] = UInt8(min(255, max(0, (Double(mask[i * 4]) * (0.35 + 0.65 * score)).rounded())))
        }
    }

    /// Nearest-sample the source image to size×size (top-left origin).
    private static func sampleSource(_ source: (rgba: [UInt8], width: Int, height: Int), size: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size * size * 4)
        let w = source.width, h = source.height
        for y in 0..<size {
            let sy = min(h - 1, y * h / size)
            for x in 0..<size {
                let sx = min(w - 1, x * w / size)
                let si = (sy * w + sx) * 4, di = (y * size + x) * 4
                out[di] = source.rgba[si]; out[di + 1] = source.rgba[si + 1]
                out[di + 2] = source.rgba[si + 2]; out[di + 3] = 255
            }
        }
        return out
    }

    // MARK: - Scene (segmentation → RGBA)

    private static func renderScene(_ seg: SegData, _ size: Int) -> [UInt8]? {
        guard seg.width > 0, seg.height > 0, !seg.person.isEmpty else { return nil }
        var out = [UInt8](repeating: 0, count: size * size * 4)
        func ch(_ arr: [Float]?, _ i: Int) -> UInt8 {
            guard let arr, i < arr.count else { return 0 }
            return UInt8(min(255, max(0, (255 * min(1, max(0, Double(arr[i])))).rounded())))
        }
        for y in 0..<size {
            let sy = min(seg.height - 1, y * seg.height / size)
            for x in 0..<size {
                let sx = min(seg.width - 1, x * seg.width / size)
                let si = sy * seg.width + sx, di = (y * size + x) * 4
                out[di] = ch(seg.person, si)
                out[di + 1] = ch(seg.hair, si)
                out[di + 2] = ch(seg.clothes, si)
                out[di + 3] = ch(seg.bodySkin, si)
            }
        }
        return out
    }
}

#if canImport(Metal)
import Metal

extension MaskRasterizer {
    /// Upload the mask bitmaps into GPU textures for the multi-pass renderer.
    static func textures(_ bmp: MaskBitmaps, renderer: MetalRenderer) throws -> MaskTextures {
        func tex(_ rgba: [UInt8]) throws -> MTLTexture {
            try renderer.makeImageTexture(rgba: rgba, width: bmp.size, height: bmp.size)
        }
        var out = MaskTextures()
        out.mask = try tex(bmp.mask)
        out.under = try tex(bmp.under)
        out.wrinkle = try tex(bmp.wrinkle)
        out.makeup = try tex(bmp.makeup)
        out.detail = try tex(bmp.detail)
        out.faceIdx = try tex(bmp.index)
        out.stereo = try tex(bmp.stereo)
        if let scene = bmp.scene { out.scene = try tex(scene) }
        return out
    }
}
#endif
