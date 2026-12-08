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
 * Blended skin score: mix of the fixed HSV score and the adaptive
 * score by `adaptiveWeight` (0 = fixed only, 1 = adaptive only).
 */
export function skinScore(r, g, b, { meanHsv = null, stdHsv = null, adaptiveWeight = 0 } = {}) {
  const fixed = skinScoreFixed(r, g, b);
  if (!(adaptiveWeight > 0) || !meanHsv || !stdHsv) return fixed;
  const adaptive = skinScoreAdaptive(r, g, b, meanHsv, stdHsv);
  return fixed + (adaptive - fixed) * clamp01(adaptiveWeight);
}

/** Soft lift of the shadow under the jaw for the double-chin treatment. */
export function chinShadowLift({ luma: pixelLuma = 0.5, mask = 0, amount = 0 } = {}) {
  const shadow = 1 - smoothstep(0.0, 0.55, pixelLuma);
  return clamp01(mask) * clamp01(amount) * shadow * 0.20;
}
