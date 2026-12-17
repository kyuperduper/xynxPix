// Built-in unit & GPU integration self-test suite (`xynxpix-pro selftest`).
// Verifies LayerBlend 5 modes, RetouchFoggy, SkinDB, Grease, PyramidInpainter,
// FaceParsing refinement, MaskRasterizer channels, and Metal 6-pass runtime compilation.

import Foundation
import CoreGraphics
import ImageIO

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
        step("Presets + HeadSize Warp") { testPresetsAndHeadSize() }
        step("EXIF + Histogram + Profiles") { testExifHistogramProfiles() }
        step("Crop + Rotate + AutoLevel") { testCropTransform() }
        step("Color space + Metadata") { testColorAndMetadata() }
        #if canImport(Metal)
        step("Safe delivery evidence") { testSafeDeliveryEvidence() }
        step("Photo-local face tone") { testFaceLocalTone() }
        step("Metal 6-pass GPU + Cache") { testMetalMultiPass() }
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

    private static func testPresetsAndHeadSize() {
        #if canImport(Metal)
        let img = makeTestImage(w: 128, h: 128)
        let stats = Presets.analyzeStats(img)
        check(stats.meanLuma > 0.2 && stats.meanLuma < 0.9, "Presets.analyzeStats computes bounded luma")

        // Built-in studio_clean resolves portrait params when hasFace=true and strips them when hasFace=false
        let clean = Presets.builtIn.first(where: { $0.id == "studio_clean" })!
        let withFace = Presets.resolve(clean, stats: stats, hasFace: true)
        let noFace = Presets.resolve(clean, stats: stats, hasFace: false)
        check((withFace.retouch["skinSmooth"] ?? 0) > 0 && withFace.pyramid > 0, "studio_clean populates face retouch & pyramid")
        check(noFace.retouch.isEmpty && noFace.warp.isEmpty && noFace.pyramid == 0, "hasFace=false strips face params")

        // One-Click Auto resolves valid exposure/contrast/retouch
        let auto = Presets.builtIn.first(where: { $0.isAuto })!
        let autoRes = Presets.resolve(auto, stats: stats, hasFace: true)
        check(autoRes.globals["exposure"] != nil && (autoRes.retouch["skinSmooth"] ?? 0) > 0, "One-Click Auto resolves globals + portrait")

        // headSize warp produces radial scale splats with opposing sign for -50 / +50
        let faces = (try? SyntheticDetector().detectFaces(img)) ?? []
        let lm = Detection.facesForWarp(faces)
        let shrink = Warp.buildWarpSplats(lm, params: .uniform(["headSize": -50]))
        let grow = Warp.buildWarpSplats(lm, params: .uniform(["headSize": 50]))
        check(shrink.count == 1 && shrink[0].scale < 0, "headSize=-50 emits negative radial scale splat")
        check(grow.count == 1 && grow[0].scale > 0, "headSize=+50 emits positive radial scale splat")

        // 24 categorized presets + unique IDs + AI Color Look Transfer
        let ids = Set(Presets.builtIn.map { $0.id })
        check(Presets.builtIn.count >= 24 && ids.count == Presets.builtIn.count, "24+ unique curated presets")
        let cats = Set(Presets.builtIn.map { $0.category })
        check(cats.contains(.studio) && cats.contains(.wedding) && cats.contains(.profile)
              && cats.contains(.beauty) && cats.contains(.fashion) && cats.contains(.film),
              "presets span all 6 studio categories")
        var warmRgba = [UInt8](repeating: 255, count: 32 * 32 * 4)
        var coolRgba = [UInt8](repeating: 255, count: 32 * 32 * 4)
        for i in 0..<(32 * 32) {
            let o = i * 4
            warmRgba[o] = 235; warmRgba[o+1] = 195; warmRgba[o+2] = 140
            coolRgba[o] = 75;  coolRgba[o+1] = 95;  coolRgba[o+2] = 145
        }
        let warmImg = try! Pipeline.rgbaToCG(warmRgba, width: 32, height: 32)
        let coolImg = try! Pipeline.rgbaToCG(coolRgba, width: 32, height: 32)
        let transfer = Presets.matchColorLook(source: coolImg, reference: warmImg, strength: 1.0)
        check((transfer["exposure"] ?? 0) > 10 && (transfer["temperature"] ?? 0) > 15,
              "AI Color Look Transfer lifts exposure & warmth toward warm bright reference")

        // AI Lab Compositor: 20 unique scenes + mask brush paint/erase + harmonized scene compositing
        let sceneIds = Set(AILabCompositor.builtInScenes.map { $0.id })
        check(AILabCompositor.builtInScenes.count >= 20 && sceneIds.count == AILabCompositor.builtInScenes.count,
              "AI Lab provides 20+ unique procedural scenes")
        var mask = AILabEditableMask(from: nil, mode: .keepOriginal, size: 64)
        mask.paint(nx: 0.5, ny: 0.5, radius: 0.25, hardness: 0.8, erase: true)
        let afterErase = mask.sample(u: 0.5, v: 0.5)
        mask.paint(nx: 0.5, ny: 0.5, radius: 0.25, hardness: 0.8, erase: false)
        let afterRestore = mask.sample(u: 0.5, v: 0.5)
        check(afterErase < 0.3 && afterRestore > 0.7, "AI Lab mask brush erases and restores alpha accurately")
        let beach = AILabCompositor.builtInScenes.first(where: { $0.id == "sunset_beach" })!
        let compChecker = AILabCompositor.composite(source: coolImg, mask: mask, transform: AILabSubjectTransform(), scene: nil, outputMaxDim: 64)
        let compBeach = AILabCompositor.composite(source: coolImg, mask: mask, transform: AILabSubjectTransform(), scene: beach, harmonizeStrength: 70, outputMaxDim: 64)
        check(compChecker != nil && compBeach != nil, "AI Lab composites checkerboard and harmonized scene cleanly")
        #endif
    }

    private static func testExifHistogramProfiles() {
        #if canImport(Metal)
        // Build a 4x2 test image with bright red at visual top-left (x=0, y=0) and blue elsewhere
        var rgba = [UInt8](repeating: 255, count: 4 * 2 * 4)
        for y in 0..<2 {
            for x in 0..<4 {
                let i = (y * 4 + x) * 4
                if x == 0 && y == 0 {
                    rgba[i] = 250; rgba[i+1] = 10; rgba[i+2] = 10
                } else {
                    rgba[i] = 20; rgba[i+1] = 40; rgba[i+2] = 220
                }
            }
        }
        let img = try! Pipeline.rgbaToCG(rgba, width: 4, height: 2)

        // Orientation 6 (90 CW): 4x2 -> 2x4, top-left (0,0) moves to top-right (1,0)
        let rotCW = Presets.orientImage(img, orientation: 6)
        check(rotCW.width == 2 && rotCW.height == 4, "EXIF orientation 6 swaps 4x2 -> 2x4")
        let cwPx = try! Pipeline.cgToRGBA(rotCW)
        let trIdx = (0 * 2 + 1) * 4
        check(cwPx[trIdx] > 200 && cwPx[trIdx + 2] < 50, "EXIF orientation 6 maps top-left red to top-right")

        // Orientation 8 (90 CCW): 4x2 -> 2x4, top-left (0,0) moves to bottom-left (0,3)
        let rotCCW = Presets.orientImage(img, orientation: 8)
        check(rotCCW.width == 2 && rotCCW.height == 4, "EXIF orientation 8 swaps 4x2 -> 2x4")
        let ccwPx = try! Pipeline.cgToRGBA(rotCCW)
        let blIdx = (3 * 2 + 0) * 4
        check(ccwPx[blIdx] > 200 && ccwPx[blIdx + 2] < 50, "EXIF orientation 8 maps top-left red to bottom-left")

        // Orientation 3 (180): 4x2 -> 4x2, top-left (0,0) moves to bottom-right (3,1)
        let rot180 = Presets.orientImage(img, orientation: 3)
        let px180 = try! Pipeline.cgToRGBA(rot180)
        let brIdx = (1 * 4 + 3) * 4
        check(px180[brIdx] > 200 && px180[brIdx + 2] < 50, "EXIF orientation 3 maps top-left red to bottom-right")

        // Histogram computation
        let hist = Presets.computeHistogram(makeTestImage(w: 128, h: 128))
        check(hist.r.count == 64 && hist.luma.contains(where: { $0 > 0.5 }), "Presets.computeHistogram returns populated 64-bin curves")

        // Subject profiles
        let male = Presets.subjectProfileRecipe(.male)
        let female = Presets.subjectProfileRecipe(.female)
        let child = Presets.subjectProfileRecipe(.child)
        check((male.retouch["skinTexture"] ?? 0) > (female.retouch["skinTexture"] ?? 0), "Male profile preserves stronger skinTexture than female")
        check(child.warp.isEmpty, "Child profile applies zero facial warp")
        #endif
    }

    private static func testCropTransform() {
        #if canImport(Metal)
        let img = makeTestImage(w: 200, h: 100)
        // 1. Centered 1:1 square crop yields 100x100
        var t = CropTransform()
        t.applyCenteredAspect(.square, imageWidth: 200, imageHeight: 100)
        let sq = CropTransform.apply(img, transform: t)
        check(sq.width == 100 && sq.height == 100, "CropTransform 1:1 produces 100x100 (got \(sq.width)x\(sq.height))")

        // 2. Passport 3.5:4.5 crop produces exact aspect ratio
        var tp = CropTransform()
        tp.applyCenteredAspect(.passport, imageWidth: 200, imageHeight: 100)
        let pp = CropTransform.apply(img, transform: tp)
        let ratio = Double(pp.width) / Double(max(1, pp.height))
        check(abs(ratio - 3.5 / 4.5) < 0.03, String(format: "CropTransform passport aspect ~0.778 (got %.3f)", ratio))

        // 3. 90-degree rotation swaps dimensions
        var tr = CropTransform(); tr.quarterTurns = 1
        let rot = CropTransform.apply(img, transform: tr)
        check(rot.width == 100 && rot.height == 200, "CropTransform 90-deg turn swaps 200x100 -> 100x200")

        // 4. Fine straighten rotation keeps dimensions & leaves no black corners
        var ts = CropTransform(); ts.rotationDegrees = 12.0
        let str = CropTransform.apply(img, transform: ts)
        let strPx = try! Pipeline.cgToRGBA(str)
        check(str.width == 200 && str.height == 100 && strPx[0] > 80, "Fine rotation fills corners with zero black wedges")

        // 5. Auto eye-level angle returns near 0 for level synthetic face
        let faces = (try? SyntheticDetector().detectFaces(img)) ?? []
        let deg = CropTransform.autoEyeLevelAngle(faces: faces, imageWidth: 200, imageHeight: 100)
        check(abs(deg) < 2.0, String(format: "autoEyeLevelAngle near 0 for level face (got %.2f)", deg))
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

    private static func testColorAndMetadata() {
        // Working space follows the source: P3 stays P3, everything else is sRGB.
        func solid(_ space: CGColorSpace) -> CGImage? {
            guard let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.setFillColor(CGColor(colorSpace: space, components: [0.9, 0.2, 0.1, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            return ctx.makeImage()
        }
        if let p3 = solid(ColorManagement.displayP3), let srgb = solid(ColorManagement.sRGB) {
            check(ColorManagement.label(for: ColorManagement.workingSpace(for: p3)) == "Display P3",
                  "Display P3 source keeps a P3 working space")
            check(ColorManagement.label(for: ColorManagement.workingSpace(for: srgb)) == "sRGB",
                  "sRGB source keeps an sRGB working space")
            #if canImport(Metal)
            if let rgba = try? Pipeline.cgToRGBA(p3),
               let back = try? Pipeline.rgbaToCG(rgba, width: 8, height: 8,
                                                 colorSpace: ColorManagement.workingSpace(for: p3)) {
                check(back.colorSpace.map { ColorManagement.label(for: $0) } == "Display P3",
                      "RGBA round trip keeps the P3 tag")
                let again = (try? Pipeline.cgToRGBA(back)) ?? []
                check(again.count == rgba.count && zip(again, rgba).allSatisfy { abs(Int($0) - Int($1)) <= 1 },
                      "RGBA round trip in P3 doesn't shift values")
            } else {
                check(false, "P3 RGBA round trip")
            }
            check(ColorManagement.label(for: ColorManagement.workingSpace(for: Pipeline.scaled(p3, maxDim: 4))) == "Display P3",
                  "Downscale keeps the P3 working space")
            #endif
        } else {
            check(false, "colour space test images")
        }

        // Metadata: orientation reset to 1, camera fields kept, pixel size updated.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xynxpix-selftest-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        if let img = solid(ColorManagement.sRGB),
           let dest = CGImageDestinationCreateWithURL(tmp as CFURL, "public.jpeg" as CFString, 1, nil) {
            let props: [CFString: Any] = [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SelfTestCam",
                                                 kCGImagePropertyTIFFOrientation: 6] as [CFString: Any],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "SelfTestLens"] as [CFString: Any],
            ]
            CGImageDestinationAddImage(dest, img, props as CFDictionary)
            _ = CGImageDestinationFinalize(dest)
            let out = ImageMetadata.exportProperties(from: tmp, width: 120, height: 80)
            check((out[kCGImagePropertyOrientation] as? Int) == 1, "export metadata orientation reset to 1")
            let tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            check((tiff?[kCGImagePropertyTIFFMake] as? String) == "SelfTestCam", "export metadata keeps camera make")
            check((tiff?[kCGImagePropertyTIFFOrientation] as? Int) == 1, "export metadata TIFF orientation reset")
            let exif = out[kCGImagePropertyExifDictionary] as? [CFString: Any]
            check((exif?[kCGImagePropertyExifLensModel] as? String) == "SelfTestLens", "export metadata keeps lens")
            check((exif?[kCGImagePropertyExifPixelXDimension] as? Int) == 120, "export metadata pixel width updated")
        } else {
            check(false, "metadata test file")
        }
        check(ImageMetadata.exportProperties(from: nil, width: 1, height: 1).isEmpty,
              "no source file means no copied metadata")

        #if canImport(Metal)
        // Export masks scale with the photo but never below the preview size.
        check(Pipeline.exportMaskSize(forImageMaxDim: 1200) == MaskRasterizer.maskSize, "small export keeps 512 masks")
        check(Pipeline.exportMaskSize(forImageMaxDim: 6000) == 1920, "6000px export uses 1920 masks")
        check(Pipeline.exportMaskSize(forImageMaxDim: 20000) == 2048, "export masks capped at 2048")
        #endif
    }

    #if canImport(Metal)
    private static func testSafeDeliveryEvidence() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xynx-receipt-fixture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let pixels: [UInt8] = [100, 71, 53, 255, 90, 70, 50, 255]
            let image = try Pipeline.rgbaToCG(pixels, width: 2, height: 1)
            let source = SafeDelivery.Source(id: UUID(), fileName: "fixture.jpg", originalURL: nil)
            guard let entry = try SafeDelivery.plan(sources: [source], destination: folder, suffix: "", fileExtension: "png").first else {
                check(false, "Receipt fixture has a planned path")
                return
            }
            var recorded: SafeDelivery.Fingerprint?
            _ = try SafeDelivery.write(image, to: entry, type: "public.png", quality: 1) { staged in
                recorded = staged
                let before = try SafeDelivery.evidence(for: entry, expected: staged)
                check(staged.isValid && before == .absent, "Flush + digest callback happens before publishing")
            }
            let reopened = try SafeDelivery.resumeEntry(source: source, destination: folder, identity: entry.destinationIdentity,
                                                        name: entry.fixedName, ext: "png")
            let verified = try SafeDelivery.evidence(for: reopened, expected: recorded)
            let noProof = try SafeDelivery.evidence(for: reopened, expected: nil)
            check(verified == .verified && noProof == .unverified, "Only bytes matching the receipt count as verified")
            let original = try Data(contentsOf: reopened.outputURL)
            let second = try? SafeDelivery.write(image, to: reopened, type: "public.png", quality: 1)
            let stillOriginal = try Data(contentsOf: reopened.outputURL)
            check(second == nil && original == stillOriginal, "Existing output remains byte-identical on name collision")
            var changed = original
            changed[changed.startIndex] ^= 1 // synthetic file of identical length
            try changed.write(to: reopened.outputURL, options: .atomic)
            let changedEvidence = try SafeDelivery.evidence(for: reopened, expected: recorded)
            check(changedEvidence == .unverified, "A same-sized edited result has no valid delivery evidence")
        } catch {
            check(false, "Receipt evidence fixture: \(error)")
        }
    }

    private static func testFaceLocalTone() {
        func detection(x: Double) -> DetectedFace {
            let points = (0..<DetectConfig.faceMinLandmarks).map { i in
                let t = Double(i) * 2 * .pi / Double(DetectConfig.faceMinLandmarks)
                return LMPoint(x + 0.11 * cos(t), 0.5 + 0.17 * sin(t))
            }
            return DetectedFace(landmarks: points, z: [], bboxArea: 0.22 * 0.34)
        }
        do {
            let cache = FaceROICache(faces: [detection(x: 0.25), detection(x: 0.75)], detectorName: "ToneFixture")
            let tone = FaceLocalTone(light: 20, shadow: 10)
            var edits = FaceToneEdits()
            try edits.set(tone, for: 0, in: cache)
            let encoded = try JSONEncoder().encode(edits)
            let decoded = try JSONDecoder().decode(FaceToneEdits.self, from: encoded)
            check(decoded == edits, "Face tone survives a checkpoint value roundtrip")
            var swapped = cache
            swapped.faces = Array(cache.faces.reversed())
            check((try? decoded.resolved(in: swapped)) == nil, "A reordered detector cannot reassign a saved tone")
            var overlap = cache
            overlap.faces[1] = detection(x: 0.34)
            check((try? FaceToneEdits.area(for: 0, in: overlap)) == nil, "Nearby overlapping faces are blocked")
            if let one = String(data: encoded, encoding: .utf8)?.dropFirst().dropLast() {
                let duplicates = Data("[\(one),\(one)]".utf8)
                check((try? JSONDecoder().decode(FaceToneEdits.self, from: duplicates)) == nil,
                      "A checkpoint may not contain duplicate face tone slots")
            }

            let width = 80, height = 50
            let renderer = try Pipeline()
            let texel: [UInt8] = [105, 91, 76, 255]
            let original = Array(repeating: texel, count: width * height).flatMap { $0 }
            let image = try Pipeline.rgbaToCG(original, width: width, height: height)
            let pixels = { (params: PipelineParams) in
                try Pipeline.cgToRGBA(renderer.process(image, cache: cache, params: params))
            }
            let left = ((height / 2) * width + width / 4) * 4
            let right = ((height / 2) * width + width * 3 / 4) * 4
            let background = (width / 2) * 4
            var plain = PipelineParams()
            plain.globals["exposure"] = 8
            var adjusted = plain
            adjusted.faceTone = decoded
            let baseline = try pixels(plain)
            let result = try pixels(adjusted)
            check(result[left] > baseline[left], "Tone lifts only the selected face center")
            let sameNeighbor = result[right..<(right + 4)] == baseline[right..<(right + 4)]
            let sameBackground = result[background..<(background + 4)] == baseline[background..<(background + 4)]
            check(sameNeighbor && sameBackground, "The other face and background samples match the same unlocalized render")

            if let mask = ManualProtectionRegion(unitRect: CGRect(x: 0.20, y: 0.45, width: 0.10, height: 0.10),
                                                 shape: .ellipse) {
                adjusted.manualProtectionRegions = [mask]
                let protected = try pixels(adjusted)
                let reference = try Pipeline.cgToRGBA(image)
                check(protected[left..<(left + 4)] == reference[left..<(left + 4)],
                      "An overlapping manual protection core restores exact original RGBA")
            } else {
                check(false, "Manual protection fixture")
            }
            adjusted.manualProtectionRegions = []
            adjusted.protectedFaceIndices = [0]
            let locked = try pixels(adjusted)
            var protectedBaseline = plain
            protectedBaseline.protectedFaceIndices = [0]
            let noTone = try pixels(protectedBaseline)
            check(locked == noTone, "Automatic protection suspends the selected person's local tone")
            adjusted.protectedFaceIndices = []
            adjusted.split = 0.5
            var splitBaseline = plain
            splitBaseline.split = 0.5
            let splitLocal = try pixels(adjusted)
            let splitControl = try pixels(splitBaseline)
            check(splitLocal == splitControl, "Local tone doesn't leak to the original side of the split")
        } catch {
            check(false, "Photo-local face tone fixture: \(error)")
        }
    }
    #endif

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

            // 3. HairGlossGlobal brightens hair pixels outside face bbox (faceIdx = 0, sc.g = 1)
            let hairImg = makeTestImage(w: 128, h: 128)
            let hairSeg = SegData(
                width: 32, height: 32,
                person: [Float](repeating: 1.0, count: 1024),
                hair: [Float](repeating: 1.0, count: 1024),
                clothes: [Float](repeating: 0.0, count: 1024),
                bodySkin: [Float](repeating: 0.0, count: 1024))
            let hairBmp = MaskRasterizer.build(faces: [], seg: hairSeg)
            let hairCache = FaceROICache(faces: [], segmentation: nil, parsings: [], maskBitmaps: hairBmp, detectorName: "HairTest")
            var pGloss = PipelineParams()
            pGloss.globals = ["hairGlossGlobal": 90]
            let glossOut = try pipeline.process(hairImg, cache: hairCache, params: pGloss)
            let hairOrig = try Pipeline.cgToRGBA(hairImg)
            let hairAfter = try Pipeline.cgToRGBA(glossOut)
            var brighterHair = 0
            for i in stride(from: 0, to: hairOrig.count, by: 4) {
                if Int(hairAfter[i]) > Int(hairOrig[i]) + 1 { brighterHair += 1 }
            }
            check(brighterHair > 1000, "hairGlossGlobal brightens hair matte outside face bbox (brighter=\(brighterHair))")

            // 4. Warm GPU session + TargetPool cache determinism & latency check (1024x1024)
            let hiImg = makeTestImage(w: 1024, h: 1024)
            let hiCache = try pipeline.prepareCache(hiImg, detector: SyntheticDetector(), detectorName: "Perf")
            var pWarm = PipelineParams()
            pWarm.facesRetouch = [["skinSmooth": 45, "foggySmooth": 40, "skinDB": 30, "greaseRemove": 35]]
            pWarm.globals = ["exposure": 8, "contrast": 10, "glow": 20]
            pWarm.pyramidBlemish = 35
            let tCold0 = CFAbsoluteTimeGetCurrent()
            let r1 = try pipeline.process(hiImg, cache: hiCache, params: pWarm)
            let coldMs = (CFAbsoluteTimeGetCurrent() - tCold0) * 1000
            let tWarm0 = CFAbsoluteTimeGetCurrent()
            let r2 = try pipeline.process(hiImg, cache: hiCache, params: pWarm)
            let warmMs = (CFAbsoluteTimeGetCurrent() - tWarm0) * 1000
            let rgba1 = try Pipeline.cgToRGBA(r1)
            let rgba2 = try Pipeline.cgToRGBA(r2)
            check(rgba1 == rgba2, "Warm GPU/inpaint cache produces bit-identical frame")
            check(warmMs < coldMs, String(format: "Warm GPU cache faster than cold (warm=%.1fms cold=%.1fms)", warmMs, coldMs))
            print(String(format: "    [perf 1024x1024] cold=%.1f ms -> warm=%.1f ms (%.1fx speedup)", coldMs, warmMs, coldMs / max(0.1, warmMs)))

            // 5. 32-face simultaneous uniform packing & faceIdx round-trip (step=7, 0..31)
            var allRoundTrip = true
            for idx in 0..<MetalRenderer.maxFaces {
                let encoded = Float((idx + 1) * MaskRasterizer.faceIndexSteps) / 255.0
                let hasFace = encoded >= 0.013
                let decoded = Int(min(32.0, max(1.0, (encoded * (255.0 / 7.0) + 0.5).rounded(.down)))) - 1
                if !hasFace || decoded != idx { allRoundTrip = false; break }
            }
            check(MetalRenderer.maxFaces == 32 && allRoundTrip, "All 32 faceIdx codes (0..31) round-trip without collision")

            var thirtyTwo: [[String: Double]] = []
            for i in 0..<32 {
                thirtyTwo.append(["skinSmooth": Double(i * 3), "lipMakeup": Double((i + 1) * 2)])
            }
            let packed32 = MetalUniforms.buildFaceUniforms(thirtyTwo)
            check(packed32.count == 1280, "32-face uniforms pack to 1280 floats (10 blocks A..J)")
            check(approx(Double(packed32[31 * 4 + 0]), 93.0 / 100.0, 1e-3), "Face[31] skinSmooth packed at slot 31")

            // 6. Calibration & Deep-Parity Checks:
            // 6a. Exact frequency separation: skinSmooth=25, skinTexture=55 must smooth (never over-sharpen)
            var noisy = [UInt8](repeating: 255, count: 128 * 128 * 4)
            for y in 0..<128 {
                for x in 0..<128 {
                    let i = (y * 128 + x) * 4
                    let pore = ((x + y) % 2 == 0) ? 10 : -10
                    noisy[i] = UInt8(190 + pore); noisy[i+1] = UInt8(152 + pore); noisy[i+2] = UInt8(130 + pore)
                }
            }
            let noisyImg = try Pipeline.rgbaToCG(noisy, width: 128, height: 128)
            let noisyCache = try pipeline.prepareCache(noisyImg, detector: SyntheticDetector(), detectorName: "Calib")
            var pFreq = PipelineParams()
            pFreq.facesRetouch = [["skinSmooth": 35, "skinTexture": 55]]
            let freqOut = try pipeline.process(noisyImg, cache: noisyCache, params: pFreq)
            let freqPx = try Pipeline.cgToRGBA(freqOut)
            var origVar = 0.0, afterVar = 0.0
            for y in 48..<80 {
                for x in 48..<80 {
                    let i = (y * 128 + x) * 4
                    origVar += abs(Double(noisy[i]) - 190.0)
                    afterVar += abs(Double(freqPx[i]) - 190.0)
                }
            }
            check(afterVar < origVar, String(format: "Calibrated FreqSep reduces micro-variance smoothly (orig=%.1f -> after=%.1f)", origVar, afterVar))

            // 6b. New Evoto-parity warps: faceSymmetry, hairTopVolume, cheekbone, shoulderSlim
            let symFaces = (try? SyntheticDetector().detectFaces(img)) ?? []
            var asymLM = Detection.facesForWarp(symFaces)
            if !asymLM.isEmpty && asymLM[0].count > 454 {
                asymLM[0][234].x -= 0.035 // push left cheek out asymmetrically
                let symSplats = Warp.buildWarpSplats(asymLM, params: .uniform([
                    "faceSymmetry": 80, "hairTopVolume": 60, "cheekbone": 40, "shoulderSlim": 50
                ]))
                check(symSplats.count >= 8, "Deep parity warps emit symmetry/hair/cheek/shoulder splats (got \(symSplats.count))")
            }

            // 6c. Pro Grade (HSL 8-band, whites/blacks/dehaze/vibrance) + Solid Background Replacement
            let bgSeg = SegData(
                width: 32, height: 32,
                person: (0..<1024).map { idx in
                    let x = idx % 32, y = idx / 32
                    return (x >= 10 && x <= 22 && y >= 10 && y <= 22) ? Float(1.0) : Float(0.0)
                },
                hair: nil, clothes: nil)
            let bgBmp = MaskRasterizer.build(faces: [], seg: bgSeg)
            let bgCache = FaceROICache(faces: [], segmentation: nil, parsings: [], maskBitmaps: bgBmp, detectorName: "BgTest")
            var pBg = PipelineParams()
            pBg.globals = [
                "bgReplaceMode": 1, "bgColorR": 0.15, "bgColorG": 0.45, "bgColorB": 0.92,
                "whites": 20, "blacks": -10, "dehaze": 25, "vibrance": 30, "hsl_0_s": 50,
            ]
            let bgOut = try pipeline.process(makeTestImage(w: 128, h: 128), cache: bgCache, params: pBg)
            let bgPx = try Pipeline.cgToRGBA(bgOut)
            // Corner pixel (background, person=0) must match replacement studio blue
            check(bgPx[2] > 200 && bgPx[0] < 70, "BgReplace solid replaces background corner with studio blue (got \(bgPx[0]),\(bgPx[1]),\(bgPx[2]))")
        } catch {
            check(false, "Metal multi-pass threw error: \(error)")
        }
    }
    #endif
}
