// Built-in unit & GPU integration self-test suite (`xynxpix-pro selftest`).
// Verifies LayerBlend 5 modes, RetouchFoggy, SkinDB, Grease, PyramidInpainter,
// FaceParsing refinement, MaskRasterizer channels, and Metal 6-pass runtime compilation.

import Foundation
import CoreGraphics

enum SelfTest {
    private static var passed = 0
    private static var failed = 0

    private static func check(_ cond: Bool, _ msg: String) {
        if cond {
            passed += 1
        } else {
            failed += 1
            fputs("[FAIL] \(msg)\n", stderr)
        }
    }

    private static func approx(_ a: Double, _ b: Double, _ eps: Double = 1e-4) -> Bool {
        abs(a - b) <= eps
    }

    static func run() -> Int32 {
        passed = 0; failed = 0
        func step(_ name: String, _ fn: () -> Void) {
            let t0 = CFAbsoluteTimeGetCurrent()
            fn()
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            print(String(format: "  %-28s %.1f ms", (name as NSString).utf8String!, dt))
        }
        step("LayerBlend 5 modes") { testLayerBlend() }
        step("RetouchFoggy") { testRetouchFoggy() }
        step("SkinDB + Grease") { testSkinDBAndGrease() }
        step("PyramidInpainter") { testPyramidInpainter() }
        step("Masks + FaceParsing") { testMasksAndFaceParsing() }
        #if canImport(Metal)
        step("Metal 6-pass GPU") { testMetalMultiPass() }
        #endif
        print("selftest: passed=\(passed) failed=\(failed)")
        return failed == 0 ? 0 : 1
    }

    private static func testLayerBlend() {
        let base = RGB(0.5, 0.4, 0.8)
        let top  = RGB(0.6, 0.2, 0.5)
        // alpha=0 must be exact identity
        let id = Retouch.layerBlend(.multiply, src: base, top: top, alpha: 0)
        check(approx(id.x, base.x) && approx(id.y, base.y) && approx(id.z, base.z), "LayerBlend alpha=0 identity")

        let n = Retouch.layerBlend(.normal, src: base, top: top, alpha: 1)
        check(approx(n.x, 0.6) && approx(n.y, 0.2) && approx(n.z, 0.5), "LayerBlend Normal")

        let m = Retouch.layerBlend(.multiply, src: base, top: top, alpha: 1)
        check(approx(m.x, 0.3) && approx(m.y, 0.08) && approx(m.z, 0.4), "LayerBlend Multiply")

        let s = Retouch.layerBlend(.screen, src: base, top: top, alpha: 1)
        check(approx(s.x, 0.8) && approx(s.y, 0.52) && approx(s.z, 0.9), "LayerBlend Screen")

        let d = Retouch.layerBlend(.darken, src: base, top: top, alpha: 1)
        check(approx(d.x, 0.5) && approx(d.y, 0.2) && approx(d.z, 0.5), "LayerBlend Darken")

        let l = Retouch.layerBlend(.lighten, src: base, top: top, alpha: 1)
        check(approx(l.x, 0.6) && approx(l.y, 0.4) && approx(l.z, 0.8), "LayerBlend Lighten")
    }

    private static func testRetouchFoggy() {
        let src  = RGB(0.74, 0.56, 0.46)
        let blur = RGB(0.70, 0.54, 0.44)
        let zero = Retouch.retouchFoggy(src, blur: blur, skinMask: 1, degree: 0)
        check(approx(zero.x, src.x) && approx(zero.y, src.y), "RetouchFoggy degree=0 identity")

        let smooth = Retouch.retouchFoggy(src, blur: blur, skinMask: 1, degree: 0.8, sharpAlpha: 0)
        check(smooth.x < src.x && smooth.x >= blur.x, "RetouchFoggy moves toward blur")

        let sharp = Retouch.retouchFoggy(src, blur: blur, skinMask: 1, degree: 0.8, sharpAlpha: 0.8)
        check(sharp.y > smooth.y, "RetouchFoggy G-channel high-pass lifts micro-texture")
    }

    private static func testSkinDBAndGrease() {
        let src    = RGB(0.55, 0.42, 0.35)
        let narrow = RGB(0.52, 0.40, 0.33)
        let wide   = RGB(0.66, 0.52, 0.44)
        let db = Retouch.skinDB(src, narrowBlur: narrow, wideBlur: wide, skinMask: 1, degree: 0.8)
        check(db.x > src.x && db.y > src.y, "SkinDB lifts dark low-freq blotch toward wide tone")

        let shiny = RGB(0.95, 0.93, 0.91)
        let tone  = RGB(0.72, 0.55, 0.46)
        let matte = Retouch.greaseSuppress(shiny, localTone: tone, skinMask: 1, degree: 0.9)
        check(matte.x < shiny.x - 0.08, "GreaseSuppress pulls specular highlight toward skin tone")
    }

    private static func testPyramidInpainter() {
        // Synthetic 96x96 uniform skin image with a dark 10px blemish in the center
        let w = 96, h = 96
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let dx = x - 48, dy = y - 48
                if dx * dx + dy * dy <= 25 {
                    rgba[i] = 60; rgba[i + 1] = 30; rgba[i + 2] = 28 // dark red blemish
                } else {
                    rgba[i] = 200; rgba[i + 1] = 155; rgba[i + 2] = 130 // healthy skin
                }
            }
        }
        let healed = PyramidInpainter.inpaintSpots(
            rgba: rgba, width: w, height: h,
            spots: [HealSpot(x: 0.5, y: 0.5, radius: 0.08)], strength: 1.0)
        let ci = (48 * w + 48) * 4
        check(healed[ci] > 175 && healed[ci + 1] > 130 && healed[ci + 2] > 110,
              "PyramidInpainter restores dark center spot toward skin tone (got \(healed[ci]),\(healed[ci+1]),\(healed[ci+2]))")
        // Corner pixel far from ROI must remain untouched
        check(healed[0] == 200 && healed[1] == 155 && healed[2] == 130,
              "PyramidInpainter preserves pixels outside ROI")
    }

    private static func testMasksAndFaceParsing() {
        #if canImport(Metal)
        let img = makeTestImage(w: 128, h: 128)
        let faces = (try? SyntheticDetector().detectFaces(img)) ?? []
        check(faces.count == 1, "SyntheticDetector yields 1 face")
        let lm = Detection.facesForWarp(faces)
        let seg = SegData(
            width: 32, height: 32,
            person: [Float](repeating: 0.9, count: 1024),
            hair: [Float](repeating: 0.3, count: 1024),
            clothes: [Float](repeating: 0.2, count: 1024),
            bodySkin: [Float](repeating: 0.7, count: 1024))
        // Synthetic FaceParsing forcing top-left of ROI to hair (17) and center to skin (1)
        var classes = [UInt8](repeating: 1, count: 32 * 32)
        classes[0] = 17
        let fp = FaceParsingMask(faceIndex: 0, x0: 0.2, y0: 0.2, x1: 0.8, y1: 0.8, size: 32, classes: classes)
        let bmp = MaskRasterizer.build(faces: lm, size: 128, seg: seg, parsings: [fp])
        check(bmp.stereo.count == 128 * 128 * 4, "MaskRasterizer builds stereo guide bitmap")
        check((bmp.scene?[3] ?? 0) > 150, "MaskRasterizer packs bodySkin into scene.a")
        // Verify non-zero iris (under.b), hairSeam (under.a), sclera (mask.a), stereo hi/sh
        var hasIris = false, hasSeam = false, hasSclera = false, hasStereoHi = false, hasStereoSh = false
        for i in stride(from: 0, to: bmp.mask.count, by: 4) {
            if bmp.mask[i + 3] > 20 { hasSclera = true }
            if bmp.under[i + 2] > 20 { hasIris = true }
            if bmp.under[i + 3] > 20 { hasSeam = true }
            if bmp.stereo[i] > 20 { hasStereoHi = true }
            if bmp.stereo[i + 1] > 20 { hasStereoSh = true }
        }
        check(hasIris && hasSclera && hasSeam && hasStereoHi && hasStereoSh,
              "MaskRasterizer populates iris/sclera/hairSeam/stereo channels")
        #endif
    }

    #if canImport(Metal)
    private static func makeTestImage(w: Int, h: Int) -> CGImage {
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                rgba[i]     = UInt8(min(255, 160 + (x * 40) / w))
                rgba[i + 1] = UInt8(min(255, 120 + (y * 35) / h))
                rgba[i + 2] = UInt8(min(255, 100 + ((x + y) * 20) / (w + h)))
            }
        }
        return try! Pipeline.rgbaToCG(rgba, width: w, height: h)
    }

    private static func testMetalMultiPass() {
        do {
            let pipeline = try Pipeline()
            let img = makeTestImage(w: 160, h: 160)
            let origRGBA = try Pipeline.cgToRGBA(img)
            // 1. Passthrough (all zero params) must preserve pixel average faithfully
            let passImg = try pipeline.process(img, detector: NullDetector(), params: PipelineParams())
            let passRGBA = try Pipeline.cgToRGBA(passImg)
            var maxDiff = 0
            for i in stride(from: 0, to: origRGBA.count, by: 4) {
                maxDiff = max(maxDiff, abs(Int(origRGBA[i]) - Int(passRGBA[i])))
            }
            check(maxDiff <= 2, "Metal 6-pass zero-param passthrough faithful (maxDiff=\(maxDiff))")

            // 2. Full studio feature suite with FaceROICache + PyramidInpainter
            let cache = try pipeline.prepareCache(img, detector: SyntheticDetector(), detectorName: "Synthetic")
            var p = PipelineParams()
            p.facesRetouch = [[
                "skinSmooth": 50, "foggySmooth": 45, "skinDB": 40, "greaseRemove": 50,
                "faceStereo": 50, "eyeWhiten": 50, "irisEnhance": 50, "teethRefine": 40,
                "hairGloss": 40, "hairSeam": 40, "neckRefine": 40, "lipMakeup": 45,
                "makeupBlendMode": 2,
            ]]
            p.globals = ["glow": 35, "lensBlur": 40, "bodySkinSmooth": 30, "studioLight": 30]
            p.healSpots = [HealSpot(x: 0.5, y: 0.5, radius: 0.04)]
            p.pyramidBlemish = 40
            let styledImg = try pipeline.process(img, cache: cache, params: p)
            let styledRGBA = try Pipeline.cgToRGBA(styledImg)
            var changed = 0
            for i in stride(from: 0, to: origRGBA.count, by: 4) {
                if abs(Int(origRGBA[i]) - Int(styledRGBA[i])) > 2 { changed += 1 }
            }
            check(changed > 100, "Metal 6-pass full studio suite applies measurable changes (changed=\(changed))")
        } catch {
            check(false, "Metal multi-pass threw error: \(error)")
        }
    }
    #endif
}
