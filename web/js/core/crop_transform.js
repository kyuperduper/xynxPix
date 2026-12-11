/**
 * Non-destructive crop, aspect presets, 90° rotate, flip H/V, inscribed fine rotation,
 * AI eye-level auto-straighten, and headshot/portrait auto-framing.
 * 1:1 mirror of Sources/XynxPixPro/CropTransform.swift.
 */

export const CROP_ASPECTS = Object.freeze([
  { id: 'original', label: '원본', ratio: null, headshot: false },
  { id: '1:1', label: '1:1', ratio: 1.0, headshot: false },
  { id: '3:4', label: '3:4', ratio: 3 / 4, headshot: false },
  { id: '4:5', label: '4:5', ratio: 4 / 5, headshot: false },
  { id: '2:3', label: '2:3', ratio: 2 / 3, headshot: false },
  { id: '16:9', label: '16:9', ratio: 16 / 9, headshot: false },
  { id: 'id', label: '증명(3:4)', ratio: 3 / 4, headshot: true },
  { id: 'passport', label: '여권(3.5:4.5)', ratio: 3.5 / 4.5, headshot: true },
]);

export function defaultCrop() {
  return {
    aspect: 'original',
    x: 0, y: 0, w: 1, h: 1,
    rotationDegrees: 0,
    quarterTurns: 0,
    flipH: false,
    flipV: false,
  };
}

export function isCropIdentity(crop) {
  if (!crop) return true;
  return (
    Math.abs((crop.x || 0)) < 1e-4 &&
    Math.abs((crop.y || 0)) < 1e-4 &&
    Math.abs((crop.w ?? 1) - 1) < 1e-4 &&
    Math.abs((crop.h ?? 1) - 1) < 1e-4 &&
    Math.abs(crop.rotationDegrees || 0) < 0.05 &&
    ((crop.quarterTurns || 0) % 4) === 0 &&
    !crop.flipH &&
    !crop.flipV
  );
}

/**
 * Compute fine rotation angle (degrees, clamped to [-15, 15]) that levels
 * the primary face's eye line horizontally.
 */
export function autoEyeLevelAngle(faces, imageWidth, imageHeight) {
  const lm = faces?.[0];
  if (!Array.isArray(lm) || lm.length < 400) return 0;
  const pL = lm[33] || lm[133];
  const pR = lm[263] || lm[362];
  if (!pL || !pR) return 0;
  const dx = (pR.x - pL.x) * imageWidth;
  const dy = (pR.y - pL.y) * imageHeight;
  if (Math.abs(dx) < 2) return 0;
  const deg = -Math.atan2(dy, dx) * (180 / Math.PI);
  return Math.max(-15, Math.min(15, Math.round(deg * 10) / 10));
}

/** Center-crop to a target aspect ratio without exceeding normalized [0, 1]. */
export function applyCenteredAspect(crop, aspectId, imageWidth, imageHeight) {
  const meta = CROP_ASPECTS.find((a) => a.id === aspectId) || CROP_ASPECTS[0];
  const next = { ...defaultCrop(), ...crop, aspect: meta.id };
  if (!meta.ratio) {
    next.x = 0; next.y = 0; next.w = 1; next.h = 1;
    return next;
  }
  const imgRatio = imageWidth / Math.max(1, imageHeight);
  if (imgRatio > meta.ratio) {
    next.w = meta.ratio / imgRatio;
    next.h = 1;
    next.x = (1 - next.w) * 0.5;
    next.y = 0;
  } else {
    next.w = 1;
    next.h = imgRatio / meta.ratio;
    next.x = 0;
    next.y = (1 - next.h) * 0.5;
  }
  return next;
}

/** Auto-frame around the primary detected face (ID/passport or portrait framing). */
export function autoFramePortrait(crop, faces, imageWidth, imageHeight, headshot = false) {
  const lm = faces?.[0];
  if (!Array.isArray(lm) || lm.length < 400) {
    return applyCenteredAspect(crop, crop?.aspect || '3:4', imageWidth, imageHeight);
  }
  let x0 = 1, y0 = 1, x1 = 0, y1 = 0;
  for (const p of lm) {
    if (p.x < x0) x0 = p.x;
    if (p.y < y0) y0 = p.y;
    if (p.x > x1) x1 = p.x;
    if (p.y > y1) y1 = p.y;
  }
  const cx = (x0 + x1) * 0.5;
  const fh = Math.max(0.05, y1 - y0);
  const meta = CROP_ASPECTS.find((a) => a.id === (crop?.aspect || '3:4')) || CROP_ASPECTS[2];
  const targetRatio = meta.ratio || (3 / 4);
  const imgRatio = imageWidth / Math.max(1, imageHeight);

  const desiredH = Math.min(1, fh * (headshot ? 2.15 : 2.8));
  let h = desiredH;
  let w = h * (targetRatio / imgRatio);
  if (w > 1) {
    w = 1;
    h = Math.min(1, w * (imgRatio / targetRatio));
  }
  const eyeY = lm[159] ? lm[159].y : (y0 + fh * 0.38);
  const targetEyePos = headshot ? 0.42 : 0.36;
  const rx = Math.max(0, Math.min(1 - w, cx - w * 0.5));
  const ry = Math.max(0, Math.min(1 - h, eyeY - h * targetEyePos));
  return { ...defaultCrop(), ...crop, aspect: meta.id, x: rx, y: ry, w, h };
}

/** Render the crop/rotate/flip transform onto a new canvas (browser). */
export function applyCropToCanvas(sourceCanvas, crop) {
  if (!sourceCanvas || isCropIdentity(crop)) return sourceCanvas;
  const sw = sourceCanvas.width;
  const sh = sourceCanvas.height;
  const cx = Math.max(0, Math.min(sw - 1, Math.round((crop.x || 0) * sw)));
  const cy = Math.max(0, Math.min(sh - 1, Math.round((crop.y || 0) * sh)));
  const cw = Math.max(2, Math.min(sw - cx, Math.round((crop.w ?? 1) * sw)));
  const ch = Math.max(2, Math.min(sh - cy, Math.round((crop.h ?? 1) * sh)));

  const turns = (((crop.quarterTurns || 0) % 4) + 4) % 4;
  const swap = turns === 1 || turns === 3;
  const outW = swap ? ch : cw;
  const outH = swap ? cw : ch;

  const out = document.createElement('canvas');
  out.width = outW;
  out.height = outH;
  const ctx = out.getContext('2d');
  ctx.imageSmoothingEnabled = true;
  ctx.imageSmoothingQuality = 'high';

  const rad = ((crop.rotationDegrees || 0) * Math.PI) / 180;
  // Auto-inscribe scale so rotated edges never expose black triangles
  const c = Math.abs(Math.cos(rad));
  const s = Math.abs(Math.sin(rad));
  const inscribe = Math.max(
    (cw * c + ch * s) / Math.max(1, cw),
    (cw * s + ch * c) / Math.max(1, ch),
  );

  ctx.translate(outW * 0.5, outH * 0.5);
  if (crop.flipH) ctx.scale(-1, 1);
  if (crop.flipV) ctx.scale(1, -1);
  ctx.rotate((turns * Math.PI) / 2 + rad);
  ctx.scale(inscribe, inscribe);
  ctx.drawImage(sourceCanvas, cx, cy, cw, ch, -cw * 0.5, -ch * 0.5, cw, ch);
  return out;
}
