/**
 * Reference math for the retouch shaders (blemish / wrinkle / shadow).
 * The GLSL in gl/shaders.js mirrors these formulas; keeping them here makes the
 * behaviour unit-testable in node without a GPU.
 */

export const LUMA_R = 0.2126;
export const LUMA_G = 0.7152;
export const LUMA_B = 0.0722;

export function clamp01(v) {
  return Math.min(1, Math.max(0, v));
}

export function smoothstep(edge0, edge1, x) {
  const t = clamp01((x - edge0) / (edge1 - edge0));
  return t * t * (3 - 2 * t);
}

export function luma(r, g, b) {
  return LUMA_R * r + LUMA_G * g + LUMA_B * b;
}

/** Red excess used to spot reddish blemishes (same as the shader). */
export function redExcess(r, g, b) {
  return Math.max(0, r - 0.5 * (g + b));
}

/**
 * How strongly a pixel is treated as a blemish.
 * @param {{hfLuma:number, redExcess:number, amount:number}} o
 *   hfLuma  high-frequency luminance (pixel − local mean); negative = darker spot
 *   redExcess red−green/blue excess of the pixel
 *   amount   slider 0..1
 * @returns {number} 0..1 correction weight
 */
export function blemishResponse({ hfLuma = 0, redExcess: red = 0, amount = 0 } = {}) {
  const darkSpot = smoothstep(0, 0.055, -hfLuma);
  const redSpot = smoothstep(0.02, 0.12, red);
  return clamp01(darkSpot + 0.7 * redSpot) * clamp01(amount);
}

/**
 * How much a pixel's dark wrinkle line is lifted toward the local tone.
 * Bright texture (positive hf) is left untouched so skin detail survives.
 */
export function wrinkleLift({ hfLuma = 0, amount = 0 } = {}) {
  const shadowLine = smoothstep(0, 0.025, -hfLuma);
  return shadowLine * clamp01(amount) * 0.85;
}

/**
 * RGB (0..1) to HSV with h,s,v in [0,1]. Hue of greys is reported as 0,
 * matching the usual shader conversions.
 */
export function rgbToHsv(r, g, b) {
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const d = max - min;
  let h = 0;
  if (d > 0) {
    if (max === r) h = ((g - b) / d) % 6;
    else if (max === g) h = (b - r) / d + 2;
    else h = (r - g) / d + 4;
    h /= 6;
    if (h < 0) h += 1;
  }
  const s = max === 0 ? 0 : d / max;
  return [h, s, max];
}

/**
 * Fixed HSV skin score (Evoto SkinMask_HSV thresholds).
 * Hue in [0.18, 0.89] or value <= 0.2 counts as non-skin; the edges
 * ramp with slopes 50 (hue) and 10 (value). Saturation is unused,
 * as in the original.
 */
export function skinScoreFixed(r, g, b) {
  const [hue, , value] = rgbToHsv(r, g, b);
  if ((hue >= 0.18 && hue <= 0.89) || value <= 0.2) return 0;
  if (hue > 0.16 && hue < 0.18) return Math.min(1, (0.18 - hue) * 50);
  if (hue > 0.89 && hue < 0.91) return 1 - (0.91 - hue) * 50;
  if (value > 0.2 && hue < 0.3) return Math.min(1, 1 - (0.3 - value) * 10);
  return 1;
}

/**
 * Adaptive skin score: Mahalanobis-like distance from the mean HSV of
 * the face region, scaled by per-component std (floored at 0.02,
 * then multiplied by 1.5), mapped through 1 - smoothstep(0.5, 6.5, d).
 */
export function skinScoreAdaptive(r, g, b, meanHsv, stdHsv) {
  const [h, s, v] = rgbToHsv(r, g, b);
  const dhRaw = Math.abs(h - meanHsv[0]);
  const dh = Math.min(dhRaw, 1 - dhRaw);
  const sh = Math.max(stdHsv[0], 0.02) * 1.5;
  const ss = Math.max(stdHsv[1], 0.02) * 1.5;
  const sv = Math.max(stdHsv[2], 0.02) * 1.5;
  const dist =
    (dh / sh) ** 2 + 0.4 * ((s - meanHsv[1]) / ss) ** 2 + 0.4 * ((v - meanHsv[2]) / sv) ** 2;
  return 1 - smoothstep(0.5, 6.5, dist);
}

/**
 * Soft fixed-threshold score used inside Evoto's SkinMask_HSV_Adaptive
 * (`fixedThresholdSkin`). Unlike skinScoreFixed it uses saturation and
 * smoothstep ramps on all three HSV components:
 *   hue   skin near red: smoothstep(0.12, 0.06, h) + smoothstep(0.88, 0.94, h)
 *   sat   smoothstep(0.03, 0.10, s) * smoothstep(0.80, 0.60, s)
 *   value smoothstep(0.05, 0.12, v) * smoothstep(1.0, 0.90, v)
 */
export function skinScoreThreshold(r, g, b) {
  const [h, s, v] = rgbToHsv(r, g, b);
  const hScore = clamp01(smoothstep(0.12, 0.06, h) + smoothstep(0.88, 0.94, h));
  const sScore = smoothstep(0.03, 0.10, s) * smoothstep(0.80, 0.60, s);
  const vScore = smoothstep(0.05, 0.12, v) * smoothstep(1.0, 0.90, v);
  return hScore * sScore * vScore;
}

/**
 * Blended skin score, following SkinMask_HSV_Adaptive:
 * mix(skinScoreThreshold, skinScoreAdaptive, adaptiveWeight).
 * Without face statistics the standalone SkinMask_HSV score
 * (skinScoreFixed) is used instead.
 */
export function skinScore(r, g, b, { meanHsv = null, stdHsv = null, adaptiveWeight = 0 } = {}) {
  if (!meanHsv || !stdHsv) return skinScoreFixed(r, g, b);
  const fixed = skinScoreThreshold(r, g, b);
  const adaptive = skinScoreAdaptive(r, g, b, meanHsv, stdHsv);
  return fixed + (adaptive - fixed) * clamp01(adaptiveWeight);
}

/** Soft lift of the shadow under the jaw for the double-chin treatment. */
export function chinShadowLift({ luma: pixelLuma = 0.5, mask = 0, amount = 0 } = {}) {
  const shadow = 1 - smoothstep(0.0, 0.55, pixelLuma);
  return clamp01(mask) * clamp01(amount) * shadow * 0.20;
}

/*
 * ---------------------------------------------------------------------------
 * Evoto shader formulas (pix-fixer extracted GLSL), mirrored for the
 * composite shader. The formulas follow the original sources:
 *   Spotless_SpotlessProcessWithSkinMask.frag
 *   FaceRetouch_RetouchHLFreq_RetouchHLFreqProcessSimple.frag
 *   RealGrain_NoiseBlend.frag
 * The original uniform VALUES were not recovered (the effect JSON is not
 * mapped to u_* uniforms), so every number in EVOTO_CONSTS is a XynxPix
 * choice. gl/shaders.js interpolates these constants into GLSL so the
 * shader and this mirror never drift apart.
 * ---------------------------------------------------------------------------
 */
export const EVOTO_CONSTS = Object.freeze({
  // Spotless (u_dist_factor, u_dist_threshold, u_dark_diff_*, u_white_diff_factor)
  spotDistFactor: 1.0,
  spotDistThreshold: 0.035,
  spotDarkDiffMin: 0.0,
  spotDarkDiffMax: 0.25,
  spotWhiteDiffFactor: 0.35,
  // RetouchHLFreq (u_spotless_*, u_diff_min/max_range)
  hlAcneThreshold: 0.03,
  hlSpotHighFreqFactor: 0.15,
  hlSpotLowFreqAlpha: 0.5,
  hlDiffMin: -0.15,
  hlDiffMax: 0.15,
  // MedianBlur3x3 tap spacing (u_hor/ver_interval) in quarter-res texels
  medianInterval: 1.0,
  // RealGrain (u_threshold per slider unit, per-axis strength.rgb)
  grainThreshold: 0.045,
  grainStrengthY: 1.0,
  grainStrengthC: 0.35,
  // RetouchFoggy (variance-weighted smooth + G-channel high-pass sharpening)
  foggyBlurPadding: -0.05,
  foggyPaddingVal: -0.15,
  foggyExpandFactor: 3.5,
  foggyVarPadding: 0.08,
  foggyWeightMixAlpha: 0.85,
  foggySharpFactor: 0.45,
  foggySharpMin: -0.08,
  foggySharpMax: 0.08,
  foggySharpAlpha: 0.35,
});

/** LayerBlend 5 modes matching gl/shaders.js and MetalShaders.swift. */
export const BLEND_MODES = Object.freeze({
  NORMAL: 0,
  MULTIPLY: 1,
  SCREEN: 2,
  DARKEN: 3,
  LIGHTEN: 4,
});

function blendChannel(mode, base, top) {
  if (mode === 1) return base * top;
  if (mode === 2) return 1 - (1 - base) * (1 - top);
  if (mode === 3) return Math.min(base, top);
  if (mode === 4) return Math.max(base, top);
  return top;
}

/** LayerBlend with mask alpha transition: mix(src, blend(top, src), clamp(alpha * mask)). */
export function layerBlend(mode, src, top, alpha, mask = 1) {
  const a = clamp01(alpha * mask);
  if (!(a > 0)) return src.slice();
  const blended = [
    blendChannel(mode, src[0], top[0]),
    blendChannel(mode, src[1], top[1]),
    blendChannel(mode, src[2], top[2]),
  ];
  return clamp3(mix3(src, blended, a), 0, 1);
}

/**
 * RetouchFoggy: variance-based skin smoothing followed by clamped G-channel
 * high-pass sharpening to preserve crisp micro-texture.
 */
export function retouchFoggy(src, blur, {
  skinMask = 1, degree = 0, sharpAlpha = null, k = EVOTO_CONSTS,
} = {}) {
  const d = clamp01(degree) * clamp01(skinMask);
  if (!(d > 0.001)) return src.slice();
  const diff = sub3(src, blur);
  const v = diff.map((x) => Math.min((x * 7.07) * (x * 7.07), 1));
  const meanVar = (v[0] + v[1] + v[2]) / 3;
  const wVar = 1 - meanVar / (meanVar + k.foggyVarPadding);
  const wColor = clamp01((Math.min(src[0], blur[0] + k.foggyBlurPadding) + k.foggyPaddingVal) * k.foggyExpandFactor);
  const w = (1 + (wVar - 1) * k.foggyWeightMixAlpha) * (0.25 + 0.75 * wColor) * d;
  let out = mix3(src, blur, w);
  const sa = clamp01((sharpAlpha ?? k.foggySharpAlpha) * d);
  if (sa > 0.001) {
    const hp = Math.min(k.foggySharpMax, Math.max(k.foggySharpMin, k.foggySharpFactor * (src[1] - blur[1])));
    const sharpened = clamp3([out[0] + hp, out[1] + hp, out[2] + hp], 0, 1);
    out = mix3(out, sharpened, sa);
  }
  return clamp3(out, 0, 1);
}

/** SkinDB (Dodge & Burn): compresses low-frequency shadow/highlight blotches. */
export function skinDB(src, narrowBlur, wideBlur, { skinMask = 1, degree = 0 } = {}) {
  const amt = clamp01(degree) * clamp01(skinMask);
  if (!(amt > 0.001)) return src.slice();
  const blotch = sub3(wideBlur, narrowBlur);
  const lumDelta = luma(blotch[0], blotch[1], blotch[2]);
  const corr = Math.min(0.12, Math.max(-0.12, lumDelta * 0.65)) * amt;
  return clamp3([src[0] + corr, src[1] + corr * 0.96, src[2] + corr * 0.92], 0, 1);
}

/** Grease suppression: pulls high-luma, low-saturation specular shine toward diffuse skin. */
export function greaseSuppress(src, localTone, { skinMask = 1, degree = 0 } = {}) {
  const amt = clamp01(degree) * clamp01(skinMask);
  if (!(amt > 0.001)) return src.slice();
  const lum = luma(src[0], src[1], src[2]);
  const maxC = Math.max(src[0], src[1], src[2]);
  const minC = Math.min(src[0], src[1], src[2]);
  const sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0;
  const spec = smoothstep(0.56, 0.88, lum) * (1 - smoothstep(0.06, 0.38, sat));
  const pull = clamp01(spec * amt * 0.85);
  const ll = luma(localTone[0], localTone[1], localTone[2]);
  const target = mix3(localTone, [ll, ll, ll], 0.15).map((v) => Math.min(v, lum));
  return clamp3(mix3(src, target, pull), 0, 1);
}

const add3 = (a, b) => [a[0] + b[0], a[1] + b[1], a[2] + b[2]];
const sub3 = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
const scale3 = (a, k) => [a[0] * k, a[1] * k, a[2] * k];
const mix3 = (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];
const len3 = (a) => Math.hypot(a[0], a[1], a[2]);
const max30 = (a) => [Math.max(a[0], 0), Math.max(a[1], 0), Math.max(a[2], 0)];
const clamp3 = (a, lo, hi) => a.map((v) => Math.min(hi, Math.max(lo, v)));

/**
 * SpotlessProcessWithSkinMask: dark spots are lifted toward the blur
 * (clamped difference), bright spots are pulled toward it by
 * `whiteDiffFactor`. factor = clamp(faceMask * skinMask * degree).
 * @param {number[]} src rgb 0..1
 * @param {number[]} blur rgb 0..1 (low frequency)
 */
export function spotlessDirectional(src, blur, { faceMask = 1, skinMask = 1, degree = 0, k = EVOTO_CONSTS } = {}) {
  const factor = clamp01(faceMask * skinMask * degree);
  if (!(factor > 0)) return src.slice();
  const dPos = len3(max30(sub3(blur, src))) * k.spotDistFactor;
  if (dPos > k.spotDistThreshold) {
    const diff = clamp3(sub3(blur, src), k.spotDarkDiffMin, k.spotDarkDiffMax);
    const lifted = add3(src, diff).map((v) => Math.min(v, 1));
    return mix3(src, lifted, factor);
  }
  const dNeg = len3(max30(sub3(src, blur))) * k.spotDistFactor;
  if (dNeg > k.spotDistThreshold) {
    const ref = add3(blur, scale3(sub3(src, blur), k.spotWhiteDiffFactor));
    return mix3(src, ref, factor);
  }
  return src.slice();
}

/**
 * RetouchHLFreqProcessSimple with an identity adjust LUT (the original
 * remaps the high frequency through a LUT whose contents are unknown).
 * base = median low frequency, newBase = gauss low frequency.
 */
export function hlFreqRetouch(src, base, newBase, {
  skinMask = 0, spotlessDegree = 0, retouchDegree = 0, highFreqFactor = 0, k = EVOTO_CONSTS,
} = {}) {
  if (!(skinMask > 0.001)) return src.slice();
  const high = sub3(src, base);
  let resHigh = high;
  let ref = src;
  if (spotlessDegree > 0) {
    const refWeight = len3(high) * 0.577350259;
    const darkest = Math.min(src[0], src[1], src[2]);
    if (refWeight > k.hlAcneThreshold || darkest < 0.01) {
      resHigh = mix3(high, scale3(high, k.hlSpotHighFreqFactor), spotlessDegree * skinMask);
      const mixAlpha = Math.min(k.hlSpotLowFreqAlpha + 0.2, 1);
      ref = add3(mix3(base, newBase, mixAlpha * spotlessDegree * skinMask), resHigh);
    }
  }
  if (retouchDegree > 0) {
    const v = scale3(resHigh, 7.07).map((x) => Math.min(x * x, 1));
    const p = clamp01((Math.min(src[0], newBase[0] - 0.1) - 0.2) * 4);
    const meanVar = (v[0] + v[1] + v[2]) / 3;
    const theta = 0.1;
    const wf = 1 + ((1 - meanVar / (meanVar + theta)) - 1) * 0.9;
    const weight = wf * p * retouchDegree;
    // Exact frequency separation: blend toward smooth low-freq + scaled high-freq pores
    // so small retouchDegree never over-sharpens pores.
    const smoothTarget = add3(newBase, scale3(resHigh, clamp01(highFreqFactor) * 0.72));
    ref = mix3(ref, smoothTarget, weight);
  }
  const diff = clamp3(sub3(ref, src), k.hlDiffMin, k.hlDiffMax);
  return mix3(src, add3(src, diff), skinMask);
}

/** RealGrain RGB → (Y, V, U), BT.601 studio-range coefficients. */
export function rgbToYvu601(r, g, b) {
  return [
    0.257 * r + 0.504 * g + 0.098 * b,
    0.439 * r - 0.368 * g - 0.071 * b,
    -0.148 * r - 0.291 * g + 0.439 * b,
  ];
}

/** RealGrain (Y, V, U) → RGB, clamped to 0..1. */
export function yvu601ToRgb(y, v, u) {
  return clamp3([
    1.164 * y + 1.596 * v,
    1.164 * y - 0.813 * v - 0.391 * u,
    1.164 * y + 2.018 * u,
  ], 0, 1);
}

/**
 * RealGrain noise blend for one pixel. `noise` is the sampled noise
 * texture value (rgb 0..1). `weight` is the per-channel s_hsm_weight_tex
 * value; its contents are not in the reference, so it defaults to the
 * neutral all-white (1,1,1): noise.rgb *= strength.rgb * hsm_weight.rgb.
 */
export function grainBlend(rgb, noise, { amount = 0, weight = [1, 1, 1], k = EVOTO_CONSTS } = {}) {
  const [y, v, u] = rgbToYvu601(rgb[0], rgb[1], rgb[2]);
  const thr = amount * k.grainThreshold;
  const strength = [k.grainStrengthY, k.grainStrengthC, k.grainStrengthC];
  const n = noise.map((x, i) => (x - 0.5) * 2 * thr * strength[i] * weight[i]);
  return yvu601ToRgb(
    Math.min(219.06 / 255, Math.max(0, y + n[0])),
    Math.min(111.96 / 255, Math.max(-111.96 / 255, v + n[1])),
    Math.min(111.92 / 255, Math.max(-111.92 / 255, u + n[2])),
  );
}

/**
 * MedianBlur3x3: per-channel median of the 3x3 neighbourhood (the
 * original uses a forgetful-selection network; the result is the same
 * median). `taps` is 9 rgb triples in any order.
 */
export function median3x3(taps) {
  const out = [0, 0, 0];
  for (let c = 0; c < 3; c++) {
    const vals = taps.map((t) => t[c]).sort((a, b) => a - b);
    out[c] = vals[4];
  }
  return out;
}
