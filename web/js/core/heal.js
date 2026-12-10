/**
 * Manual spot healing (수동 스팟 힐링).
 *
 * A spot is a small disc the user taps on the photo. Its pixels are replaced by
 * a texture donor patch taken from the surrounding skin (the ring with the
 * closest tone wins), feathered at the edge and colour-matched so the donor's
 * grain continues the surrounding skin instead of a flat blur.
 *
 * Pure functions operate on RGBA byte arrays (unit tested in node); the canvas
 * helper is used by the app and by export.
 */

import { pyramidInpaintSpots } from './pyramid_inpaint.js';

export const DEFAULT_SPOT_RADIUS = 0.014; // fraction of the image's long side
export const MIN_SPOT_RADIUS = 0.004;
export const MAX_SPOT_RADIUS = 0.08;

const clamp01 = (v) => Math.min(1, Math.max(0, v));

function smoothstep(edge0, edge1, x) {
  const t = clamp01((x - edge0) / (edge1 - edge0));
  return t * t * (3 - 2 * t);
}

export function clampSpotRadius(r) {
  const v = Number(r);
  if (!Number.isFinite(v) || v <= 0) return DEFAULT_SPOT_RADIUS;
  return Math.min(MAX_SPOT_RADIUS, Math.max(MIN_SPOT_RADIUS, v));
}

/** Normalize a spot record {x,y,r} (normalized image coordinates). */
export function normalizeSpot(spot) {
  if (!spot) return null;
  const x = Number(spot.x);
  const y = Number(spot.y);
  if (!Number.isFinite(x) || !Number.isFinite(y)) return null;
  if (x < -0.05 || x > 1.05 || y < -0.05 || y > 1.05) return null;
  return {
    x: Math.min(1, Math.max(0, x)),
    y: Math.min(1, Math.max(0, y)),
    r: clampSpotRadius(spot.r),
  };
}

export function normalizeSpots(list) {
  if (!Array.isArray(list)) return [];
  return list.map(normalizeSpot).filter(Boolean);
}

export function spotPixelRadius(spot, width, height) {
  return Math.max(1.5, clampSpotRadius(spot?.r) * Math.max(width, height));
}

function sampleAnnulus(data, width, height, cx, cy, rInner, rOuter, step = 2) {
  let n = 0;
  let sr = 0;
  let sg = 0;
  let sb = 0;
  let sl = 0;
  let sq = 0;
  const x0 = Math.max(0, Math.floor(cx - rOuter));
  const x1 = Math.min(width - 1, Math.ceil(cx + rOuter));
  const y0 = Math.max(0, Math.floor(cy - rOuter));
  const y1 = Math.min(height - 1, Math.ceil(cy + rOuter));
  for (let y = y0; y <= y1; y += step) {
    for (let x = x0; x <= x1; x += step) {
      const d = Math.hypot(x - cx, y - cy);
      if (d < rInner || d > rOuter) continue;
      const i = (y * width + x) * 4;
      const l = 0.2126 * data[i] + 0.7152 * data[i + 1] + 0.0722 * data[i + 2];
      sr += data[i];
      sg += data[i + 1];
      sb += data[i + 2];
      sl += l;
      sq += l * l;
      n += 1;
    }
  }
  if (!n) return null;
  const mean = [sr / n, sg / n, sb / n];
  const meanL = sl / n;
  return { n, mean, luma: meanL, sd: Math.sqrt(Math.max(0, sq / n - meanL * meanL)) };
}

/** Candidate donor directions (unit vectors) around the spot. */
const DONOR_DIRECTIONS = [
  [1, 0], [-1, 0], [0, 1], [0, -1],
  [0.7071, 0.7071], [-0.7071, 0.7071], [0.7071, -0.7071], [-0.7071, -0.7071],
];

/**
 * Pick the surrounding patch that best matches the ring around a spot.
 * @returns {{dx:number,dy:number,mean:number[]}|null}
 */
export function pickDonorPatch(data, width, height, cx, cy, r) {
  const target = sampleAnnulus(data, width, height, cx, cy, r * 1.15, r * 1.9);
  if (!target) return null;
  const distance = r * 2.4;
  let best = null;
  let bestScore = Infinity;
  for (const [ux, uy] of DONOR_DIRECTIONS) {
    const dx = Math.round(ux * distance);
    const dy = Math.round(uy * distance);
    const sx = cx + dx;
    const sy = cy + dy;
    if (sx - r * 1.9 < 0 || sy - r * 1.9 < 0 || sx + r * 1.9 >= width || sy + r * 1.9 >= height) continue;
    const donor = sampleAnnulus(data, width, height, sx, sy, r * 1.15, r * 1.9);
    if (!donor) continue;
    const colorDist = Math.hypot(
      (donor.mean[0] - target.mean[0]) * 1.0,
      (donor.mean[1] - target.mean[1]) * 1.0,
      (donor.mean[2] - target.mean[2]) * 1.0,
    ) / 255;
    const textureDist = Math.abs(donor.sd - target.sd) / 60;
    const score = colorDist + textureDist * 0.45;
    if (score < bestScore) {
      bestScore = score;
      best = { dx, dy, mean: donor.mean, score };
    }
  }
  if (best) return best;
  // near the border: fall back to the surrounding tone (no texture donor)
  return { dx: 0, dy: 0, mean: target.mean, score: Infinity, flat: true };
}

/**
 * Heal one spot inside an RGBA buffer.
 * @param {Uint8ClampedArray} data RGBA bytes
 * @param {number} width buffer width
 * @param {number} height buffer height
 * @param {{x:number,y:number,r:number}} spot pixel coordinates + pixel radius
 * @param {{amount?:number}} opts amount 0..1 blend strength
 * @returns {{pixels:number,score:number|undefined}}
 */
export function healSpotInData(data, width, height, spot, { amount = 1 } = {}) {
  const cx = spot.x;
  const cy = spot.y;
  const r = Math.max(1.5, spot.r);
  const donor = pickDonorPatch(data, width, height, cx, cy, r);
  if (!donor) return { pixels: 0 };
  const target = sampleAnnulus(data, width, height, cx, cy, r * 1.15, r * 1.9) || { mean: donor.mean };
  const offset = [0, 1, 2].map((k) => target.mean[k] - donor.mean[k]);
  const blend = clamp01(amount);

  const x0 = Math.max(0, Math.floor(cx - r));
  const x1 = Math.min(width - 1, Math.ceil(cx + r));
  const y0 = Math.max(0, Math.floor(cy - r));
  const y1 = Math.min(height - 1, Math.ceil(cy + r));
  let pixels = 0;

  // copy the donor region first so overlapping writes cannot feed back
  const patch = new Uint8ClampedArray((x1 - x0 + 1) * (y1 - y0 + 1) * 4);
  for (let y = y0; y <= y1; y++) {
    for (let x = x0; x <= x1; x++) {
      const pi = ((y - y0) * (x1 - x0 + 1) + (x - x0)) * 4;
      if (donor.flat) {
        patch[pi] = target.mean[0];
        patch[pi + 1] = target.mean[1];
        patch[pi + 2] = target.mean[2];
        patch[pi + 3] = 255;
        continue;
      }
      const sx = Math.min(width - 1, Math.max(0, x + donor.dx));
      const sy = Math.min(height - 1, Math.max(0, y + donor.dy));
      const si = (sy * width + sx) * 4;
      patch[pi] = data[si];
      patch[pi + 1] = data[si + 1];
      patch[pi + 2] = data[si + 2];
      patch[pi + 3] = data[si + 3];
    }
  }

  for (let y = y0; y <= y1; y++) {
    for (let x = x0; x <= x1; x++) {
      const d = Math.hypot(x - cx, y - cy);
      if (d > r) continue;
      const w = (1 - smoothstep(r * 0.55, r, d)) * blend;
      if (w <= 0) continue;
      const i = (y * width + x) * 4;
      const pi = ((y - y0) * (x1 - x0 + 1) + (x - x0)) * 4;
      for (let k = 0; k < 3; k++) {
        const donorValue = patch[pi + k] + offset[k];
        data[i + k] = data[i + k] * (1 - w) + donorValue * w;
      }
      pixels += 1;
    }
  }
  return { pixels, score: donor.score };
}

/** Apply a list of spots (normalized coords) to an RGBA buffer. */
export function applySpotsToData(data, width, height, spots) {
  const list = normalizeSpots(spots);
  let total = 0;
  for (const spot of list) {
    const res = healSpotInData(data, width, height, {
      x: spot.x * width,
      y: spot.y * height,
      r: spotPixelRadius(spot, width, height),
    });
    total += res.pixels;
  }
  return { spots: list.length, pixels: total };
}

/**
 * Build the healed copy of a photo (DOM): draws the bitmap and applies every
 * spot in small crops so a 12MP photo does not need a full-buffer round trip.
 * @returns {HTMLCanvasElement|null} null when there are no spots
 */
export function buildHealedCanvas(bitmap, spots) {
  const list = normalizeSpots(spots);
  if (!list.length || typeof document === 'undefined') return null;
  const width = bitmap.width;
  const height = bitmap.height;
  const c = document.createElement('canvas');
  c.width = width;
  c.height = height;
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.drawImage(bitmap, 0, 0);

  for (const spot of list) {
    const r = spotPixelRadius(spot, width, height);
    const pad = Math.ceil(r * 4.8) + 2;
    const cx = spot.x * width;
    const cy = spot.y * height;
    const x0 = Math.max(0, Math.floor(cx - pad));
    const y0 = Math.max(0, Math.floor(cy - pad));
    const x1 = Math.min(width, Math.ceil(cx + pad));
    const y1 = Math.min(height, Math.ceil(cy + pad));
    const cw = x1 - x0;
    const ch = y1 - y0;
    if (cw < 4 || ch < 4) continue;
    const img = ctx.getImageData(x0, y0, cw, ch);
    if (r >= 10 && cw >= 24 && ch >= 24) {
      // Larger spots use Coarse-to-Fine Pyramid PatchMatch for seamless texture
      const localSpot = {
        x: (cx - x0) / cw,
        y: (cy - y0) / ch,
        r: r / Math.max(cw, ch),
      };
      const healed = pyramidInpaintSpots(img.data, cw, ch, [localSpot], 1.0);
      img.data.set(healed);
    } else {
      healSpotInData(img.data, cw, ch, { x: cx - x0, y: cy - y0, r });
    }
    ctx.putImageData(img, x0, y0);
  }
  return c;
}
