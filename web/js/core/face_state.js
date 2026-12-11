/**
 * Per-person (multi-face) retouch state.
 *
 * A photo keeps one parameter set per detected person in `faceParams` (largest
 * face first, the same order the detector returns). `params` always holds the
 * *effective* set: global grade values + the values of the selected person, so
 * every existing consumer (export, render, presets) keeps working unchanged.
 */
import {
  FACE_KEYS, DEFAULT_PARAMS, pickFaceParams, mergeFaceParams, clampValue,
} from './adjustments.js';

export const MAX_FACES = 32;

/** How many parameter slots a photo needs (always at least one). */
export function faceSlots(faceCount) {
  const n = Number(faceCount) || 0;
  return Math.max(1, Math.min(MAX_FACES, Math.floor(n)));
}

/** Build the per-person list, filling missing slots from `params`. */
export function createFaceParamsList(slots, params = {}) {
  const n = faceSlots(slots);
  const base = pickFaceParams(params);
  return Array.from({ length: n }, () => ({ ...base }));
}

/** Clamp / fill a stored list so it always has `slots` valid entries. */
export function normalizeFaceParamsList(list, slots, fallback = {}) {
  const n = faceSlots(slots ?? (Array.isArray(list) ? list.length : 1));
  const base = pickFaceParams(fallback);
  return Array.from({ length: n }, (_, i) => {
    const source = (Array.isArray(list) && list[i]) || base;
    const out = {};
    for (const key of FACE_KEYS) out[key] = clampValue(key, source[key] ?? DEFAULT_PARAMS[key]);
    return out;
  });
}

/** Replace one person's face values (returns a new array). */
export function setFaceSlot(faceParams, index, params) {
  const next = (faceParams || []).slice();
  while (next.length <= index) next.push(pickFaceParams({}));
  next[index] = pickFaceParams(params);
  return next;
}

/** Count of face sliders moved away from default for one person. */
export function faceChangedCount(faceParams = {}) {
  return FACE_KEYS.filter((k) => (faceParams[k] ?? DEFAULT_PARAMS[k]) !== DEFAULT_PARAMS[k]).length;
}

/** Count of changed face sliders across every person in the photo. */
export function totalFaceChanges(photo) {
  const list = photo?.faceParams || [];
  if (!list.length) return faceChangedCount(photo?.params || {});
  return list.reduce((sum, f) => sum + faceChangedCount(f), 0);
}

/** Number of people with at least one retouch value. */
export function editedFaceCount(photo) {
  return (photo?.faceParams || []).filter((f) => faceChangedCount(f) > 0).length;
}

/** Bounding box of a landmark set, expanded by `margin` around its centre. */
export function faceBounds(lm, margin = 1.14) {
  let x0 = 1;
  let y0 = 1;
  let x1 = 0;
  let y1 = 0;
  for (const p of lm || []) {
    if (!Number.isFinite(p?.x) || !Number.isFinite(p?.y)) continue;
    if (p.x < x0) x0 = p.x;
    if (p.y < y0) y0 = p.y;
    if (p.x > x1) x1 = p.x;
    if (p.y > y1) y1 = p.y;
  }
  if (x1 <= x0 || y1 <= y0) return null;
  const cx = (x0 + x1) / 2;
  const cy = (y0 + y1) / 2;
  const w = (x1 - x0) * margin;
  const h = (y1 - y0) * margin;
  return {
    x0: cx - w / 2, y0: cy - h / 2, x1: cx + w / 2, y1: cy + h / 2, cx, cy, w, h,
  };
}

/**
 * Which person was tapped at normalized (x, y)?
 * A tap inside a face box picks the tightest box; otherwise the nearest face
 * centre wins when it is close enough. Returns -1 when nothing is near.
 */
export function hitTestFace(faces, x, y, { maxDistance = 0.22 } = {}) {
  if (!Array.isArray(faces) || !faces.length) return -1;
  let inside = -1;
  let insideArea = Infinity;
  let nearest = -1;
  let nearestDist = Infinity;
  faces.forEach((lm, i) => {
    const b = faceBounds(lm);
    if (!b) return;
    if (x >= b.x0 && x <= b.x1 && y >= b.y0 && y <= b.y1 && b.w * b.h < insideArea) {
      inside = i;
      insideArea = b.w * b.h;
    }
    const d = Math.hypot(x - b.cx, y - b.cy);
    if (d < nearestDist) {
      nearest = i;
      nearestDist = d;
    }
  });
  if (inside >= 0) return inside;
  return nearestDist <= maxDistance ? nearest : -1;
}

/** Effective parameters for one person (grade + that person's face values). */
export function paramsForFace(photo, index = photo?.activeFace || 0) {
  const face = photo?.faceParams?.[index] || pickFaceParams(photo?.params || {});
  return mergeFaceParams(photo?.params || {}, face);
}

/**
 * Select another person: the current values are saved into the current slot and
 * the new person's values are merged into the effective parameter set.
 * Returns a new photo object (does not mutate the input).
 */
export function switchActiveFace(photo, index) {
  if (!photo || !photo.faceParams?.length) return photo;
  const target = Math.max(0, Math.min(photo.faceParams.length - 1, Math.floor(index) || 0));
  const faceParams = setFaceSlot(photo.faceParams, photo.activeFace || 0, photo.params);
  return {
    ...photo,
    faceParams,
    activeFace: target,
    params: mergeFaceParams(photo.params, faceParams[target]),
  };
}
