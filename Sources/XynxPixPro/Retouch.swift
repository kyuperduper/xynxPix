// Reference math for the retouch shaders (blemish / wrinkle / shadow / skin /
// spotless / frequency-separation / grain), ported 1:1 from the web branch's
// web/js/core/retouch.js so the native (Metal) renderer and the browser
// (WebGL2) renderer apply the same formulas. These are reimplementations of
// Evoto's extracted GLSL math (pix-fixer engine/RETOUCH_PIPELINE.md); the
// original uniform VALUES were not recovered, so every number in EvotoConsts
// is a XynxPix choice shared with gl/shaders.js.
//
// License boundary: this is a formula/constant reimplementation only. No
// extracted Evoto model or shader binary is used or embedded.

import Foundation

/// An RGB (or HSV / YVU) triple with components in their natural range.
typealias RGB = SIMD3<Double>

enum Retouch {
    // MARK: - Luma (Rec.709)
    static let lumaR = 0.2126
    static let lumaG = 0.7152
    static let lumaB = 0.0722

    // MARK: - Scalar helpers
    static func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = clamp01((x - edge0) / (edge1 - edge0))
        return t * t * (3 - 2 * t)
    }

    static func luma(_ r: Double, _ g: Double, _ b: Double) -> Double {
        lumaR * r + lumaG * g + lumaB * b
    }

    /// Red excess used to spot reddish blemishes (same as the shader).
    static func redExcess(_ r: Double, _ g: Double, _ b: Double) -> Double {
        max(0, r - 0.5 * (g + b))
    }

    // MARK: - Vector helpers (componentwise, matching the JS array ops)
    @inline(__always) static func maxZero(_ a: RGB) -> RGB {
        RGB(max(a.x, 0), max(a.y, 0), max(a.z, 0))
    }
    @inline(__always) static func minScalar(_ a: RGB, _ s: Double) -> RGB {
        RGB(min(a.x, s), min(a.y, s), min(a.z, s))
    }
    @inline(__always) static func clampVec(_ a: RGB, _ lo: Double, _ hi: Double) -> RGB {
        RGB(min(hi, max(lo, a.x)), min(hi, max(lo, a.y)), min(hi, max(lo, a.z)))
    }
    @inline(__always) static func mixVec(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
        a + (b - a) * t
    }
    @inline(__always) static func length3(_ a: RGB) -> Double {
        (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
    }
    @inline(__always) static func minComponent(_ a: RGB) -> Double {
        min(a.x, min(a.y, a.z))
    }

    // MARK: - Blemish / wrinkle responses

    /// How strongly a pixel is treated as a blemish.
    /// - hfLuma: high-frequency luminance (pixel − local mean); negative = darker spot
    /// - redExcess: red − green/blue excess of the pixel
    /// - amount: slider 0..1  → returns a 0..1 correction weight
    static func blemishResponse(hfLuma: Double = 0, redExcess red: Double = 0, amount: Double = 0) -> Double {
        let darkSpot = smoothstep(0, 0.055, -hfLuma)
        let redSpot = smoothstep(0.02, 0.12, red)
        return clamp01(darkSpot + 0.7 * redSpot) * clamp01(amount)
    }

    /// How much a pixel's dark wrinkle line is lifted toward the local tone.
    /// Bright texture (positive hf) is left untouched so skin detail survives.
    static func wrinkleLift(hfLuma: Double = 0, amount: Double = 0) -> Double {
        let shadowLine = smoothstep(0, 0.025, -hfLuma)
        return shadowLine * clamp01(amount) * 0.85
    }

    // MARK: - Color space

    /// RGB (0..1) to HSV with h,s,v in [0,1]. Hue of greys is reported as 0.
    static func rgbToHsv(_ r: Double, _ g: Double, _ b: Double) -> RGB {
        let maxc = max(r, max(g, b))
        let minc = min(r, min(g, b))
        let d = maxc - minc
        var h = 0.0
        if d > 0 {
            if maxc == r {
                h = ((g - b) / d).truncatingRemainder(dividingBy: 6)
            } else if maxc == g {
                h = (b - r) / d + 2
            } else {
                h = (r - g) / d + 4
            }
            h /= 6
            if h < 0 { h += 1 }
        }
        let s = maxc == 0 ? 0 : d / maxc
        return RGB(h, s, maxc)
    }

    // MARK: - Skin scores (Evoto SkinMask_HSV / _Adaptive)

    /// Fixed HSV skin score (SkinMask_HSV thresholds). Saturation unused.
    static func skinScoreFixed(_ r: Double, _ g: Double, _ b: Double) -> Double {
        let hsv = rgbToHsv(r, g, b)
        let hue = hsv.x, value = hsv.z
        if (hue >= 0.18 && hue <= 0.89) || value <= 0.2 { return 0 }
        if hue > 0.16 && hue < 0.18 { return min(1, (0.18 - hue) * 50) }
        if hue > 0.89 && hue < 0.91 { return 1 - (0.91 - hue) * 50 }
        if value > 0.2 && hue < 0.3 { return min(1, 1 - (0.3 - value) * 10) }
        return 1
    }

    /// Adaptive skin score: Mahalanobis-like distance from the face-region mean
    /// HSV, scaled by per-component std (floored at 0.02, ×1.5), through
    /// 1 - smoothstep(0.5, 6.5, d).
    static func skinScoreAdaptive(_ r: Double, _ g: Double, _ b: Double, meanHsv: RGB, stdHsv: RGB) -> Double {
        let hsv = rgbToHsv(r, g, b)
        let dhRaw = abs(hsv.x - meanHsv.x)
        let dh = min(dhRaw, 1 - dhRaw)
        let sh = max(stdHsv.x, 0.02) * 1.5
        let ss = max(stdHsv.y, 0.02) * 1.5
        let sv = max(stdHsv.z, 0.02) * 1.5
        let dist = (dh / sh) * (dh / sh)
            + 0.4 * ((hsv.y - meanHsv.y) / ss) * ((hsv.y - meanHsv.y) / ss)
            + 0.4 * ((hsv.z - meanHsv.z) / sv) * ((hsv.z - meanHsv.z) / sv)
        return 1 - smoothstep(0.5, 6.5, dist)
    }

    /// Soft fixed-threshold score used inside SkinMask_HSV_Adaptive
    /// (`fixedThresholdSkin`): smoothstep ramps on all three HSV components.
    static func skinScoreThreshold(_ r: Double, _ g: Double, _ b: Double) -> Double {
        let hsv = rgbToHsv(r, g, b)
        let hScore = clamp01(smoothstep(0.12, 0.06, hsv.x) + smoothstep(0.88, 0.94, hsv.x))
        let sScore = smoothstep(0.03, 0.10, hsv.y) * smoothstep(0.80, 0.60, hsv.y)
        let vScore = smoothstep(0.05, 0.12, hsv.z) * smoothstep(1.0, 0.90, hsv.z)
        return hScore * sScore * vScore
    }

    /// Blended skin score (SkinMask_HSV_Adaptive):
    /// mix(skinScoreThreshold, skinScoreAdaptive, adaptiveWeight). Without face
    /// statistics the standalone SkinMask_HSV score (skinScoreFixed) is used.
    static func skinScore(_ r: Double, _ g: Double, _ b: Double,
                          meanHsv: RGB? = nil, stdHsv: RGB? = nil, adaptiveWeight: Double = 0) -> Double {
        guard let meanHsv, let stdHsv else { return skinScoreFixed(r, g, b) }
        let fixed = skinScoreThreshold(r, g, b)
        let adaptive = skinScoreAdaptive(r, g, b, meanHsv: meanHsv, stdHsv: stdHsv)
        return fixed + (adaptive - fixed) * clamp01(adaptiveWeight)
    }

    /// Soft lift of the shadow under the jaw for the double-chin treatment.
    static func chinShadowLift(luma pixelLuma: Double = 0.5, mask: Double = 0, amount: Double = 0) -> Double {
        let shadow = 1 - smoothstep(0.0, 0.55, pixelLuma)
        return clamp01(mask) * clamp01(amount) * shadow * 0.20
    }

    // MARK: - Evoto composite formulas

    /// Constants mirrored into gl/shaders.js so the GLSL and this port agree.
    /// Every value is a XynxPix choice (original uniforms unrecovered).
    struct EvotoConsts {
        // Spotless
        var spotDistFactor = 1.0
        var spotDistThreshold = 0.035
        var spotDarkDiffMin = 0.0
        var spotDarkDiffMax = 0.25
        var spotWhiteDiffFactor = 0.35
        // RetouchHLFreq
        var hlAcneThreshold = 0.03
        var hlSpotHighFreqFactor = 0.15
        var hlSpotLowFreqAlpha = 0.5
        var hlDiffMin = -0.15
        var hlDiffMax = 0.15
        // MedianBlur3x3 tap spacing (quarter-res texels)
        var medianInterval = 1.0
        // RealGrain
        var grainThreshold = 0.045
        var grainStrengthY = 1.0
        var grainStrengthC = 0.35
        // RetouchFoggy (variance-weighted smooth + G-channel high-pass sharpening)
        var foggyBlurPadding = -0.05
        var foggyPaddingVal = -0.15
        var foggyExpandFactor = 3.5
        var foggyVarPadding = 0.08
        var foggyWeightMixAlpha = 0.85
        var foggySharpFactor = 0.45
        var foggySharpMin = -0.08
        var foggySharpMax = 0.08
        var foggySharpAlpha = 0.35
    }

    static let evotoConsts = EvotoConsts()

    // MARK: - LayerBlend 5 modes (Normal, Multiply, Screen, Darken, Lighten)

    enum BlendMode: Int {
        case normal = 0
        case multiply = 1
        case screen = 2
        case darken = 3
        case lighten = 4
    }

    static func blendChannel(_ mode: BlendMode, base: Double, top: Double) -> Double {
        switch mode {
        case .normal:   return top
        case .multiply: return base * top
        case .screen:   return 1 - (1 - base) * (1 - top)
        case .darken:   return min(base, top)
        case .lighten:  return max(base, top)
        }
    }

    /// LayerBlend with mask alpha transition:
    /// result = mix(src, blend(top, src), clamp(alpha * mask, 0, 1)).
    static func layerBlend(_ mode: BlendMode, src: RGB, top: RGB,
                           alpha: Double, mask: Double = 1.0) -> RGB {
        let a = clamp01(alpha * mask)
        guard a > 0 else { return src }
        let blended = RGB(
            blendChannel(mode, base: src.x, top: top.x),
            blendChannel(mode, base: src.y, top: top.y),
            blendChannel(mode, base: src.z, top: top.z)
        )
        return clampVec(mixVec(src, blended, a), 0, 1)
    }

    /// RetouchFoggy: variance-based skin smoothing followed by clamped green-channel
    /// high-pass sharpening to preserve crisp micro-texture without plastic blur.
    static func retouchFoggy(_ src: RGB, blur: RGB, skinMask: Double, degree: Double,
                             sharpAlpha: Double? = nil, k: EvotoConsts = evotoConsts) -> RGB {
        let d = clamp01(degree) * clamp01(skinMask)
        guard d > 0.001 else { return src }
        let diff = src - blur
        let v = minScalar(RGB(diff.x * diff.x, diff.y * diff.y, diff.z * diff.z) * (7.07 * 7.07), 1)
        let meanVar = (v.x + v.y + v.z) / 3
        let wVar = 1 - meanVar / (meanVar + k.foggyVarPadding)
        let wColor = clamp01((min(src.x, blur.x + k.foggyBlurPadding) + k.foggyPaddingVal) * k.foggyExpandFactor)
        let w = (1 + (wVar - 1) * k.foggyWeightMixAlpha) * (0.25 + 0.75 * wColor) * d
        var out = mixVec(src, blur, w)
        let sa = clamp01((sharpAlpha ?? k.foggySharpAlpha) * d)
        if sa > 0.001 {
            let hp = min(k.foggySharpMax, max(k.foggySharpMin, k.foggySharpFactor * (src.y - blur.y)))
            let sharpened = clampVec(out + RGB(hp, hp, hp), 0, 1)
            out = mixVec(out, sharpened, sa)
        }
        return clampVec(out, 0, 1)
    }

    /// SkinDB (Dodge & Burn): pulls low-frequency shadow/highlight blotches toward
    /// the broader skin tone while leaving high-frequency pores untouched.
    static func skinDB(_ src: RGB, narrowBlur: RGB, wideBlur: RGB,
                       skinMask: Double, degree: Double) -> RGB {
        let amt = clamp01(degree) * clamp01(skinMask)
        guard amt > 0.001 else { return src }
        let blotch = wideBlur - narrowBlur
        let lumDelta = luma(blotch.x, blotch.y, blotch.z)
        // Compress low-frequency luminance unevenness gently (max ±0.12)
        let corr = min(0.12, max(-0.12, lumDelta * 0.65)) * amt
        return clampVec(src + RGB(corr, corr * 0.96, corr * 0.92), 0, 1)
    }

    /// Grease suppression: targets high-luma, low-saturation specular shine on skin
    /// and pulls it down toward local diffuse skin tone.
    static func greaseSuppress(_ src: RGB, localTone: RGB,
                               skinMask: Double, degree: Double) -> RGB {
        let amt = clamp01(degree) * clamp01(skinMask)
        guard amt > 0.001 else { return src }
        let lum = luma(src.x, src.y, src.z)
        let maxC = max(src.x, max(src.y, src.z))
        let minC = min(src.x, min(src.y, src.z))
        let sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0
        let spec = smoothstep(0.64, 0.92, lum) * (1 - smoothstep(0.08, 0.34, sat))
        let pull = clamp01(spec * amt * 0.85)
        let target = mixVec(localTone, RGB(luma(localTone.x, localTone.y, localTone.z),
                                           luma(localTone.x, localTone.y, localTone.z),
                                           luma(localTone.x, localTone.y, localTone.z)), 0.15)
        return clampVec(mixVec(src, minScalar(target, lum), pull), 0, 1)
    }

    /// SpotlessProcessWithSkinMask: dark spots lifted toward the blur (clamped
    /// difference), bright spots pulled toward it by whiteDiffFactor.
    static func spotlessDirectional(_ src: RGB, _ blur: RGB,
                                    faceMask: Double = 1, skinMask: Double = 1, degree: Double = 0,
                                    k: EvotoConsts = evotoConsts) -> RGB {
        let factor = clamp01(faceMask * skinMask * degree)
        guard factor > 0 else { return src }
        let dPos = length3(maxZero(blur - src)) * k.spotDistFactor
        if dPos > k.spotDistThreshold {
            let diff = clampVec(blur - src, k.spotDarkDiffMin, k.spotDarkDiffMax)
            let lifted = minScalar(src + diff, 1)
            return mixVec(src, lifted, factor)
        }
        let dNeg = length3(maxZero(src - blur)) * k.spotDistFactor
        if dNeg > k.spotDistThreshold {
            let ref = blur + (src - blur) * k.spotWhiteDiffFactor
            return mixVec(src, ref, factor)
        }
        return src
    }

    /// RetouchHLFreqProcessSimple with an identity adjust LUT.
    /// base = median low frequency, newBase = gauss low frequency.
    static func hlFreqRetouch(_ src: RGB, base: RGB, newBase: RGB,
                              skinMask: Double = 0, spotlessDegree: Double = 0,
                              retouchDegree: Double = 0, highFreqFactor: Double = 0,
                              k: EvotoConsts = evotoConsts) -> RGB {
        guard skinMask > 0.001 else { return src }
        let high = src - base
        var resHigh = high
        var ref = src
        if spotlessDegree > 0 {
            let refWeight = length3(high) * 0.577350259
            let darkest = minComponent(src)
            if refWeight > k.hlAcneThreshold || darkest < 0.01 {
                resHigh = mixVec(high, high * k.hlSpotHighFreqFactor, spotlessDegree * skinMask)
                let mixAlpha = min(k.hlSpotLowFreqAlpha + 0.2, 1)
                ref = mixVec(base, newBase, mixAlpha * spotlessDegree * skinMask) + resHigh
            }
        }
        if retouchDegree > 0 {
            let vv = minScalar(RGB(resHigh.x * resHigh.x, resHigh.y * resHigh.y, resHigh.z * resHigh.z) * (7.07 * 7.07), 1)
            let p = clamp01((min(src.x, newBase.x - 0.1) - 0.2) * 4)
            let meanVar = (vv.x + vv.y + vv.z) / 3
            let theta = 0.1
            let wf = 1 + ((1 - meanVar / (meanVar + theta)) - 1) * 0.9
            let weight = wf * p * retouchDegree
            ref = mixVec(ref, newBase, weight) + resHigh * clamp01(highFreqFactor)
        }
        let diff = clampVec(ref - src, k.hlDiffMin, k.hlDiffMax)
        return mixVec(src, src + diff, skinMask)
    }

    // MARK: - RealGrain (BT.601 studio-range)

    static func rgbToYvu601(_ r: Double, _ g: Double, _ b: Double) -> RGB {
        RGB(
            0.257 * r + 0.504 * g + 0.098 * b,
            0.439 * r - 0.368 * g - 0.071 * b,
            -0.148 * r - 0.291 * g + 0.439 * b
        )
    }

    static func yvu601ToRgb(_ y: Double, _ v: Double, _ u: Double) -> RGB {
        clampVec(RGB(
            1.164 * y + 1.596 * v,
            1.164 * y - 0.813 * v - 0.391 * u,
            1.164 * y + 2.018 * u
        ), 0, 1)
    }

    /// RealGrain noise blend for one pixel. `noise` is the sampled noise texture
    /// value (rgb 0..1). `weight` is the per-channel s_hsm_weight_tex value;
    /// contents unknown, defaults to neutral all-white (1,1,1).
    static func grainBlend(_ rgb: RGB, noise: RGB, amount: Double = 0,
                           weight: RGB = RGB(1, 1, 1), k: EvotoConsts = evotoConsts) -> RGB {
        let yvu = rgbToYvu601(rgb.x, rgb.y, rgb.z)
        let thr = amount * k.grainThreshold
        let strength = RGB(k.grainStrengthY, k.grainStrengthC, k.grainStrengthC)
        let n = RGB(
            (noise.x - 0.5) * 2 * thr * strength.x * weight.x,
            (noise.y - 0.5) * 2 * thr * strength.y * weight.y,
            (noise.z - 0.5) * 2 * thr * strength.z * weight.z
        )
        return yvu601ToRgb(
            min(219.06 / 255, max(0, yvu.x + n.x)),
            min(111.96 / 255, max(-111.96 / 255, yvu.y + n.y)),
            min(111.92 / 255, max(-111.92 / 255, yvu.z + n.z))
        )
    }

    /// MedianBlur3x3: per-channel median of the 3x3 neighbourhood.
    /// `taps` is 9 rgb triples in any order.
    static func median3x3(_ taps: [RGB]) -> RGB {
        var out = RGB(0, 0, 0)
        for c in 0..<3 {
            let vals = taps.map { $0[c] }.sorted()
            out[c] = vals[4]
        }
        return out
    }
}
