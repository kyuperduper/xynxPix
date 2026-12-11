// Studio Presets (6 built-in Evoto-style looks + One-Click Auto image analysis
// + persistent user custom presets in ~/Library/Application Support/XynxPixPro/presets.json).
// Mirrors web/js/core/presets.js so native and web presets produce consistent looks.

import Foundation
import CoreGraphics
import ImageIO

enum SubjectProfile: String, CaseIterable, Identifiable {
    case female = "여성"
    case male   = "남성"
    case child  = "어린이"
    case senior = "시니어"
    var id: String { rawValue }
}

struct HistogramData: Equatable {
    var r: [Float]
    var g: [Float]
    var b: [Float]
    var luma: [Float]
    static let empty = HistogramData(
        r: Array(repeating: 0, count: 64),
        g: Array(repeating: 0, count: 64),
        b: Array(repeating: 0, count: 64),
        luma: Array(repeating: 0, count: 64)
    )
}

struct StudioPreset: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var desc: String
    var swatchHexA: String
    var swatchHexB: String
    var isAuto: Bool = false
    var isCustom: Bool = false
    var globals: [String: Double] = [:]
    var faceRetouch: [String: Double] = [:]
    var faceWarp: [String: Double] = [:]
    var pyramidBlemish: Double = 0
}

struct ImageToneStats {
    var meanLuma: Double = 0.5
    var p05: Double = 0.05
    var p95: Double = 0.95
    var clipHigh: Double = 0
    var clipLow: Double = 0
    var saturation: Double = 0.16
}

enum Presets {
    static let portraitBaseRetouch: [String: Double] = [
        "skinSmooth": 30,
        "skinTexture": 62,
        "foggySmooth": 20,
        "skinTone": 24,
        "skinDB": 18,
        "greaseRemove": 22,
        "redness": 16,
        "darkCircles": 14,
        "blemishRemove": 18,
        "eyeBrighten": 12,
        "eyeClarity": 16,
        "eyeWhiten": 18,
        "irisEnhance": 16,
        "teethWhite": 16,
    ]
    static let portraitBaseWarp: [String: Double] = [
        "jawline": 7,
        "faceWidth": 5,
        "eyeSize": 4,
        "noseWidth": 3,
        "smile": 3,
    ]

    static let builtIn: [StudioPreset] = [
        StudioPreset(
            id: "natural",
            name: "내추럴 인물",
            desc: "피부결을 살린 자연스러운 인물 보정",
            swatchHexA: "#e8c9b4", swatchHexB: "#8d6b58",
            globals: ["exposure": 4, "contrast": 6, "highlights": -8, "shadows": 10, "saturation": 4, "clarity": 6],
            faceRetouch: portraitBaseRetouch,
            faceWarp: portraitBaseWarp
        ),
        StudioPreset(
            id: "studio_clean",
            name: "스튜디오 클린",
            desc: "화보용 깨끗한 피부, 유분기 억제, 또렷한 눈",
            swatchHexA: "#f2f4f7", swatchHexB: "#484f5c",
            globals: ["contrast": 14, "highlights": -14, "shadows": 14, "temperature": 2,
                      "saturation": -4, "clarity": 14, "studioLight": 20, "lensBlur": 25],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 48, "skinTexture": 44, "foggySmooth": 38, "skinDB": 36, "greaseRemove": 42,
                "skinTone": 46, "redness": 28, "darkCircles": 24, "blemishRemove": 30,
                "nasolabial": 12, "eyeWrinkles": 10, "neckWrinkles": 10, "neckRefine": 18,
                "eyeBrighten": 18, "eyeClarity": 28, "eyeWhiten": 30, "irisEnhance": 28,
                "teethWhite": 30, "faceStereo": 24, "hairGloss": 22,
            ]) { _, new in new },
            faceWarp: ["jawline": 12, "faceWidth": 8, "eyeSize": 7, "noseWidth": 4, "smile": 4],
            pyramidBlemish: 35
        ),
        StudioPreset(
            id: "fine_art",
            name: "Fine Art Skin",
            desc: "보송한 질감과 부드러운 입체 음영",
            swatchHexA: "#f5d7c4", swatchHexB: "#6e4e42",
            globals: ["exposure": 6, "contrast": 4, "highlights": -16, "shadows": 18,
                      "temperature": 6, "glow": 22, "vignette": 14],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 52, "skinTexture": 48, "foggySmooth": 55, "skinDB": 45, "greaseRemove": 48,
                "skinTone": 42, "redness": 26, "darkCircles": 22, "faceStereo": 35,
                "eyeWhiten": 26, "irisEnhance": 24, "lipMakeup": 22, "lipColor": 0, "blush": 16,
            ]) { _, new in new },
            faceWarp: ["jawline": 10, "faceWidth": 6, "eyeSize": 5, "smile": 5],
            pyramidBlemish: 30
        ),
        StudioPreset(
            id: "wedding_soft",
            name: "웨딩 소프트",
            desc: "화사한 하이라이트 글로우와 맑은 피부",
            swatchHexA: "#ffe9dd", swatchHexB: "#c9a08a",
            globals: ["exposure": 7, "contrast": -6, "highlights": -18, "shadows": 22,
                      "temperature": 9, "tint": 3, "saturation": -6, "clarity": -4,
                      "vignette": 12, "grain": 8, "glow": 30, "lensBlur": 30],
            faceRetouch: portraitBaseRetouch.merging([
                "skinSmooth": 54, "skinTexture": 36, "foggySmooth": 42, "skinTone": 52,
                "redness": 32, "darkCircles": 28, "blemishRemove": 22, "nasolabial": 14,
                "eyeWrinkles": 12, "eyeBrighten": 14, "eyeClarity": 14, "teethWhite": 24,
            ]) { _, new in new },
            faceWarp: ["jawline": 8, "faceWidth": 5, "eyeSize": 5, "smile": 9]
        ),
        StudioPreset(
            id: "film_mood",
            name: "필름 무드",
            desc: "따뜻한 필름 색감과 RealGrain",
            swatchHexA: "#d8b98f", swatchHexB: "#5a4632",
            globals: ["contrast": -8, "highlights": -10, "shadows": 16, "temperature": 12,
                      "tint": -5, "saturation": -16, "clarity": 8, "vignette": 26, "grain": 36],
            faceRetouch: ["skinSmooth": 22, "skinTexture": 68, "skinTone": 18, "redness": 14, "darkCircles": 10],
            faceWarp: [:]
        ),
        StudioPreset(
            id: "bw_portrait",
            name: "흑백 포트레이트",
            desc: "대비 강한 모노크롬 인물 화보",
            swatchHexA: "#d9d9d9", swatchHexB: "#1a1a1a",
            globals: ["contrast": 20, "highlights": -6, "shadows": 8, "saturation": -100,
                      "clarity": 16, "vignette": 24, "grain": 28],
            faceRetouch: ["skinSmooth": 42, "skinTexture": 52, "skinDB": 32, "skinTone": 40,
                          "darkCircles": 22, "eyeBrighten": 8, "eyeClarity": 26, "faceStereo": 28],
            faceWarp: ["jawline": 8, "faceWidth": 6]
        ),
        StudioPreset(
            id: "auto",
            name: "원클릭 자동",
            desc: "사진 밝기·대비·채도를 분석해 자동 보정",
            swatchHexA: "#63e6be", swatchHexB: "#0b3b33",
            isAuto: true
        ),
    ]

    /// Compute luminance / contrast / clipping / saturation stats on a downsampled CGImage.
    static func analyzeStats(_ image: CGImage) -> ImageToneStats {
        let w = min(128, max(1, image.width))
        let h = min(128, max(1, image.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return ImageToneStats()
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let n = w * h
        var hist = [Int](repeating: 0, count: 256)
        var sumLum = 0.0, sumSat = 0.0
        var clipHi = 0, clipLo = 0
        for i in 0..<n {
            let o = i * 4
            let r = Double(rgba[o]) / 255
            let g = Double(rgba[o + 1]) / 255
            let b = Double(rgba[o + 2]) / 255
            let l = Retouch.luma(r, g, b)
            sumLum += l
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            sumSat += mx > 1e-4 ? (mx - mn) / mx : 0
            let bin = min(255, max(0, Int((l * 255).rounded())))
            hist[bin] += 1
            if l > 0.96 { clipHi += 1 }
            if l < 0.04 { clipLo += 1 }
        }
        func percentile(_ p: Double) -> Double {
            let target = Int(Double(n) * p)
            var acc = 0
            for b in 0..<256 {
                acc += hist[b]
                if acc >= target { return Double(b) / 255 }
            }
            return 1.0
        }
        return ImageToneStats(
            meanLuma: sumLum / Double(n),
            p05: percentile(0.05),
            p95: percentile(0.95),
            clipHigh: Double(clipHi) / Double(n),
            clipLow: Double(clipLo) / Double(n),
            saturation: sumSat / Double(n)
        )
    }

    /// Resolve a preset (or one-click auto) into concrete global/retouch/warp dicts.
    static func resolve(_ preset: StudioPreset, stats: ImageToneStats, hasFace: Bool)
        -> (globals: [String: Double], retouch: [String: Double], warp: [String: Double], pyramid: Double)
    {
        if preset.isAuto {
            let range = max(0.05, stats.p95 - stats.p05)
            func cl(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)).rounded() }
            let globals: [String: Double] = [
                "exposure": cl((0.52 - stats.meanLuma) * 120, -30, 34),
                "contrast": cl((0.62 - range) * 55, -14, 24),
                "highlights": cl(-stats.clipHigh * 260, -32, 8),
                "shadows": cl((0.06 - stats.clipLow) * 160 + 8, -10, 32),
                "temperature": 3,
                "saturation": cl((0.16 - stats.saturation) * 120, -12, 14),
                "clarity": 8,
                "vignette": 6,
            ]
            if hasFace {
                var r = portraitBaseRetouch
                r["skinSmooth"] = 34; r["skinTone"] = 30
                return (globals, r, portraitBaseWarp, 25)
            }
            return (globals, [:], [:], 0)
        }
        if hasFace {
            return (preset.globals, preset.faceRetouch, preset.faceWarp, preset.pyramidBlemish)
        }
        return (preset.globals, [:], [:], 0)
    }

    // MARK: - Persistent Custom Presets

    private static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("XynxPixPro", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("presets.json")
    }

    static func loadCustomPresets() -> [StudioPreset] {
        guard let data = try? Data(contentsOf: storeURL),
              let list = try? JSONDecoder().decode([StudioPreset].self, from: data) else { return [] }
        return list
    }

    static func saveCustomPresets(_ list: [StudioPreset]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    static func exportCustomPresetsJSON(_ list: [StudioPreset]) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(list)
    }

    static func importCustomPresetsJSON(_ data: Data) -> [StudioPreset] {
        guard let decoded = try? JSONDecoder().decode([StudioPreset].self, from: data) else { return [] }
        return decoded.map { p in
            var copy = p
            copy.isCustom = true
            copy.isAuto = false
            return copy
        }
    }

    // MARK: - Subject-Specific Portrait Recipes (여성 / 남성 / 어린이 / 시니어)

    static func subjectProfileRecipe(_ profile: SubjectProfile)
        -> (retouch: [String: Double], warp: [String: Double], pyramid: Double)
    {
        switch profile {
        case .female:
            return (
                retouch: [
                    "skinSmooth": 42, "skinTexture": 50, "foggySmooth": 38, "skinDB": 32,
                    "greaseRemove": 35, "skinTone": 36, "redness": 24, "darkCircles": 26,
                    "blemishRemove": 28, "nasolabial": 16, "eyeWrinkles": 14, "neckRefine": 18,
                    "faceStereo": 26, "eyeBrighten": 18, "eyeClarity": 26, "eyeWhiten": 26,
                    "irisEnhance": 24, "teethWhite": 24, "hairGloss": 26,
                ],
                warp: ["jawline": 12, "faceWidth": 8, "eyeSize": 7, "noseWidth": 4, "smile": 5],
                pyramid: 30
            )
        case .male:
            return (
                retouch: [
                    "skinSmooth": 24, "skinTexture": 70, "foggySmooth": 16, "skinDB": 24,
                    "greaseRemove": 52, "skinTone": 22, "redness": 20, "darkCircles": 24,
                    "blemishRemove": 32, "nasolabial": 10, "eyeWrinkles": 8, "neckRefine": 12,
                    "faceStereo": 22, "eyeBrighten": 12, "eyeClarity": 24, "eyeWhiten": 22,
                    "irisEnhance": 18, "teethWhite": 20, "hairGloss": 16,
                ],
                warp: ["jawline": 8, "faceWidth": 4, "doubleChin": 14],
                pyramid: 32
            )
        case .child:
            return (
                retouch: [
                    "skinSmooth": 10, "skinTexture": 75, "foggySmooth": 8, "skinDB": 10,
                    "greaseRemove": 12, "skinTone": 14, "redness": 12, "darkCircles": 6,
                    "blemishRemove": 14, "eyeBrighten": 10, "eyeClarity": 14, "irisEnhance": 12,
                ],
                warp: [:],
                pyramid: 10
            )
        case .senior:
            return (
                retouch: [
                    "skinSmooth": 22, "skinTexture": 72, "foggySmooth": 14, "skinDB": 28,
                    "greaseRemove": 28, "skinTone": 28, "redness": 20, "darkCircles": 22,
                    "blemishRemove": 26, "nasolabial": 24, "eyeWrinkles": 20, "neckWrinkles": 18,
                    "neckRefine": 28, "eyeBrighten": 14, "eyeClarity": 20, "eyeWhiten": 24,
                    "teethWhite": 18,
                ],
                warp: ["doubleChin": 12],
                pyramid: 24
            )
        }
    }

    // MARK: - Live RGB + Luma 64-bin Histogram

    static func computeHistogram(_ image: CGImage) -> HistogramData {
        let w = min(160, max(1, image.width))
        let h = min(160, max(1, image.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return .empty
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rBins = [Int](repeating: 0, count: 64)
        var gBins = [Int](repeating: 0, count: 64)
        var bBins = [Int](repeating: 0, count: 64)
        var lBins = [Int](repeating: 0, count: 64)
        let n = w * h
        for i in 0..<n {
            let o = i * 4
            let r = Int(rgba[o])
            let g = Int(rgba[o + 1])
            let b = Int(rgba[o + 2])
            let l = min(255, (54 * r + 183 * g + 19 * b) >> 8)
            rBins[r >> 2] += 1
            gBins[g >> 2] += 1
            bBins[b >> 2] += 1
            lBins[l >> 2] += 1
        }
        // Normalize against 96th-percentile peak so clipped white/black backgrounds don't squash midtones
        var allCounts = rBins + gBins + bBins + lBins
        allCounts.sort()
        let refPeak = max(1, allCounts[min(allCounts.count - 1, Int(Double(allCounts.count) * 0.96))])
        let inv = 1.0 / Float(refPeak)
        func norm(_ arr: [Int]) -> [Float] { arr.map { min(1.0, Float($0) * inv) } }
        return HistogramData(r: norm(rBins), g: norm(gBins), b: norm(bBins), luma: norm(lBins))
    }

    // MARK: - EXIF Orientation Normalization (1..8)

    /// Load an image URL and bake any EXIF orientation metadata (1..8) into upright pixels.
    static func loadOrientedImage(url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raw = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? Int)
            ?? ((props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFOrientation] as? Int)
            ?? 1
        return orientImage(raw, orientation: orientation)
    }

    /// Bake EXIF orientation (1 = upright .. 8 = 90° CCW) into an upright CGImage.
    static func orientImage(_ img: CGImage, orientation: Int) -> CGImage {
        guard orientation >= 2 && orientation <= 8 else { return img }
        let w = img.width, h = img.height
        let swapAxes = (orientation >= 5 && orientation <= 8)
        let outW = swapAxes ? h : w
        let outH = swapAxes ? w : h
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return img }

        let fw = CGFloat(w), fh = CGFloat(h)
        // Explicit CoreGraphics (y-up) affine matrices: x' = a*x + c*y + tx, y' = b*x + d*y + ty
        let t: CGAffineTransform
        switch orientation {
        case 2: // flip horizontal: (x, y) -> (fw - x, y)
            t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: fw, ty: 0)
        case 3: // rotate 180: (x, y) -> (fw - x, fh - y)
            t = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: fw, ty: fh)
        case 4: // flip vertical: (x, y) -> (x, fh - y)
            t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: fh)
        case 5: // transpose: (x, y) -> (fh - y, fw - x)
            t = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: fh, ty: fw)
        case 6: // rotate 90 CW (iPhone portrait): (x, y) -> (y, fw - x)
            t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: fw)
        case 7: // transverse: (x, y) -> (y, x)
            t = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: // rotate 90 CCW: (x, y) -> (fh - y, x)
            t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: fh, ty: 0)
        default:
            t = .identity
        }
        ctx.concatenate(t)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: fw, height: fh))
        return ctx.makeImage() ?? img
    }
}
