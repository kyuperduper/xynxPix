/**
 * Canvas rasterizer for the auto masks.
 *
 * Produces a size×size RGBA canvas where
 *   R = skin (eyes/brows/lips removed, neck included), G = eyes, B = teeth, A = 255
 * and companion canvases:
 *   __under   R = under-eye, G = under-chin shadow
 *   __wrinkle R = nasolabial, G = eye wrinkles, B = neck wrinkles
 *   __makeup  R = lips, G = blush, B = eyelid shadow
 *   __detail  R = stray-hair ring, G = glasses lens, B = lash line
 *   __scene   R = person matte, G = hair, B = clothes (person segmentation)
 *   __index   R = per-person index code (0 = none, (i+1)*7 for person i, up to 32), G/B = 0, A = 255
 */
import {
  buildMaskShapes, buildMaskShapesForFaces, expandPolygon,
} from '../core/mask_shapes.js';
import { skinScore, rgbToHsv } from '../core/retouch.js';

export const MASK_SIZE = 512;
export const FACE_INDEX_STEPS = 7;

/**
 * Write person i's exact index code wherever its coverage (alpha) is at least
 * half. Pure, so the no-blending rule can be unit tested without a DOM.
 * @param {Uint8Array} codes size*size index codes, updated in place
 * @param {Uint8ClampedArray} coverageRGBA RGBA pixels of person i's shapes
 */
export function stampFaceIndex(codes, coverageRGBA, i) {
  if (i < 0 || i >= 32) return codes;
  const value = Math.min(255, (i + 1) * FACE_INDEX_STEPS);
  for (let p = 0, q = 3; p < codes.length; p++, q += 4) {
    if (coverageRGBA[q] >= 128) codes[p] = value;
  }
  return codes;
}

function canvas(size) {
  const c = document.createElement('canvas');
  c.width = size;
  c.height = size;
  return c;
}

function tracePolygon(ctx, polygon, size) {
  if (!polygon || polygon.length < 3) return false;
  ctx.beginPath();
  ctx.moveTo(polygon[0].x * size, polygon[0].y * size);
  for (let i = 1; i < polygon.length; i++) ctx.lineTo(polygon[i].x * size, polygon[i].y * size);
  ctx.closePath();
  return true;
}

function fillEllipses(ctx, ellipses, size) {
  for (const e of ellipses || []) {
    if (!e || !Number.isFinite(e.rx)) continue;
    ctx.beginPath();
    ctx.ellipse(e.x * size, e.y * size, e.rx * size, e.ry * size, 0, 0, Math.PI * 2);
    ctx.fill();
  }
}

/** Rasterize one binary channel with a soft edge. */
function channel(size, draw, blur) {
  const tmp = canvas(size);
  const tctx = tmp.getContext('2d', { willReadFrequently: true });
  tctx.fillStyle = '#000';
  tctx.fillRect(0, 0, size, size);
  tctx.fillStyle = '#fff';
  draw(tctx, size);
  if (!blur) return tmp;
  const out = canvas(size);
  const octx = out.getContext('2d', { willReadFrequently: true });
  octx.fillStyle = '#000';
  octx.fillRect(0, 0, size, size);
  octx.filter = `blur(${blur}px)`;
  octx.drawImage(tmp, 0, 0);
  octx.filter = 'none';
  return out;
}

function readChannel(cnv) {
  return cnv.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, cnv.width, cnv.height).data;
}

/** Pack 1..4 grayscale channels into an RGBA canvas (alpha kept at 255). */
function packChannels(size, channels) {
  const out = canvas(size);
  const octx = out.getContext('2d', { willReadFrequently: true });
  const img = octx.createImageData(size, size);
  const sources = channels.map((c) => (c ? readChannel(c) : null));
  for (let i = 0; i < img.data.length; i += 4) {
    img.data[i] = sources[0] ? sources[0][i] : 0;
    img.data[i + 1] = sources[1] ? sources[1][i] : 0;
    img.data[i + 2] = sources[2] ? sources[2][i] : 0;
    img.data[i + 3] = sources[3] ? sources[3][i] : 0;
    if (!sources[3]) img.data[i + 3] = 255;
  }
  octx.putImageData(img, 0, 0);
  return out;
}

/**
 * @param {Array<Array<{x:number,y:number}>>} faces landmark sets (normalized)
 * @returns {HTMLCanvasElement} RGBA mask canvas (or a blank one when no face)
 */
/**
 * Refine the packed skin channel (R) with the HSV skin score sampled
 * from the source image: the polygon mask stays the support, and the
 * per-pixel score (fixed thresholds blended with an adaptive score
 * whose mean/std come from the masked region) suppresses non-skin
 * colours inside it.
 */
function refineSkinWithHsv(maskCanvas, sourceCanvas, size) {
  const src = canvas(size);
  const sctx = src.getContext('2d', { willReadFrequently: true });
  sctx.drawImage(sourceCanvas, 0, 0, size, size);
  const srcData = sctx.getImageData(0, 0, size, size).data;

  const mctx = maskCanvas.getContext('2d', { willReadFrequently: true });
  const img = mctx.getImageData(0, 0, size, size);
  const data = img.data;

  // Face-region HSV statistics over strongly masked pixels.
  let count = 0;
  let sumH = [0, 0];
  let sumS = 0, sumV = 0, sumS2 = 0, sumV2 = 0;
  for (let i = 0; i < data.length; i += 4) {
    if (data[i] < 128) continue;
    const [h, s, v] = rgbToHsv(srcData[i] / 255, srcData[i + 1] / 255, srcData[i + 2] / 255);
    const ang = h * Math.PI * 2;
    sumH[0] += Math.cos(ang); sumH[1] += Math.sin(ang);
    sumS += s; sumV += v; sumS2 += s * s; sumV2 += v * v;
    count++;
  }
  let meanHsv = null, stdHsv = null, adaptiveWeight = 0;
  if (count >= 100) {
    const meanH = (Math.atan2(sumH[1], sumH[0]) / (Math.PI * 2) + 1) % 1;
    const meanS = sumS / count, meanV = sumV / count;
    // Circular hue std from the mean resultant length.
    const rBar = Math.min(1, Math.hypot(sumH[0], sumH[1]) / count);
    const stdH = rBar > 0.01
      ? Math.sqrt(Math.max(0, -2 * Math.log(rBar))) / (Math.PI * 2)
      : 0.05;
    meanHsv = [meanH, meanS, meanV];
    stdHsv = [
      stdH,
      Math.sqrt(Math.max(0, sumS2 / count - meanS * meanS)),
      Math.sqrt(Math.max(0, sumV2 / count - meanV * meanV)),
    ];
    adaptiveWeight = 0.4;
  }

  for (let i = 0; i < data.length; i += 4) {
    if (data[i] === 0) continue;
    const score = skinScore(
      srcData[i] / 255, srcData[i + 1] / 255, srcData[i + 2] / 255,
      { meanHsv, stdHsv, adaptiveWeight },
    );
    // Never let the HSV score erase the polygon mask outright:
    // keep a 35% floor so shadowed skin (value <= 0.2 in the fixed
    // score) still receives a softened correction instead of a
    // hard-edged patch boundary.
    data[i] = Math.round(data[i] * (0.35 + 0.65 * score));
  }
  mctx.putImageData(img, 0, 0);
}

export function renderMaskCanvas(faces, size = MASK_SIZE, sourceCanvas = null, parsings = []) {
  const list = (faces || []).filter((f) => Array.isArray(f) && f.length >= 400);
  const shapesList = list.map((lm) => buildMaskShapes(lm));
  const shapes = buildMaskShapesForFaces(list);
  const perFace = shapesList.map((s) => ({
    skinExpanded: expandPolygon(s.skin, 1.12),
    neck: s.neck && s.neck.length ? [s.neck] : [],
    strayRing: s.strayRing && s.strayRing.length ? [s.strayRing] : [],
    hairSeam: s.hairSeam && s.hairSeam.length ? [s.hairSeam] : [],
    glasses: s.glasses || [],
    glassesBridge: s.glassesBridge && s.glassesBridge.length ? [s.glassesBridge] : [],
  }));

  const skinC = channel(size, (ctx, s) => {
    for (const poly of shapes.skin) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
    for (const poly of shapes.neck || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
    ctx.globalCompositeOperation = 'destination-out';
    for (const poly of shapes.holes) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
    ctx.globalCompositeOperation = 'source-over';
  }, size * 0.012);

  const eyeC = channel(size, (ctx, s) => {
    for (const poly of shapes.eyes) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.004);

  const teethC = channel(size, (ctx, s) => {
    for (const poly of shapes.teeth) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.003);

  const irisC = channel(size, (ctx, s) => {
    fillEllipses(ctx, shapes.iris, s);
  }, size * 0.0025);

  const scleraC = channel(size, (ctx, s) => {
    for (const poly of shapes.eyes) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
    ctx.globalCompositeOperation = 'destination-out';
    fillEllipses(ctx, (shapes.iris || []).map((e) => ({
      x: e.x, y: e.y, rx: e.rx * 1.15, ry: e.ry * 1.15,
    })), s);
    ctx.globalCompositeOperation = 'source-over';
  }, size * 0.003);

  const underC = channel(size, (ctx, s) => {
    fillEllipses(ctx, shapes.underEye, s);
  }, size * 0.012);

  const chinShadowC = channel(size, (ctx, s) => {
    fillEllipses(ctx, shapes.chinShadow, s);
  }, size * 0.010);

  const hairSeamC = channel(size, (ctx, s) => {
    for (const poly of shapes.hairSeam || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.006);

  // mask: R skin, G eyes, B teeth, A sclera
  const out = packChannels(size, [skinC, eyeC, teethC, scleraC]);
  if (sourceCanvas) refineSkinWithHsv(out, sourceCanvas, size);
  out.__shapes = shapes;

  // under: R under-eye, G under-chin shadow, B iris, A hairSeam
  out.__under = packChannels(size, [underC, chinShadowC, irisC, hairSeamC]);

  const nasoC = channel(size, (ctx, s) => {
    for (const poly of shapes.nasolabial || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.0025);
  const eyeWrinkleC = channel(size, (ctx, s) => {
    fillEllipses(ctx, shapes.eyeWrinkles, s);
  });
  const neckWrinkleC = channel(size, (ctx, s) => {
    fillEllipses(ctx, shapes.neckWrinkles, s);
  }, size * 0.006);
  // wrinkle: R nasolabial, G eye, B neck, A teethGap
  out.__wrinkle = packChannels(size, [nasoC, eyeWrinkleC, neckWrinkleC, teethC]);

  // makeup: lips (R), blush (G), eyelid shadow (B)
  const lipsC = channel(size, (ctx, s) => {
    for (const poly of shapes.lips || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.003);
  const blushC = channel(size, (ctx, s) => {
    fillEllipses(ctx, shapes.blush, s);
  }, size * 0.018);
  const eyelidC = channel(size, (ctx, s) => {
    for (const poly of shapes.eyelid || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.005);
  out.__makeup = packChannels(size, [lipsC, blushC, eyelidC]);

  // detail: stray hair ring (R), glasses lens + bridge (G), lash line (B), T-zone (A)
  const strayC = channel(size, (ctx, s) => {
    for (const poly of shapes.strayRing || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.004);
  const glassesC = channel(size, (ctx, s) => {
    fillEllipses(ctx, shapes.glasses, s);
    ctx.fillStyle = 'rgba(255,255,255,0.45)';
    for (const poly of shapes.glassesBridge || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.006);
  const lashC = channel(size, (ctx, s) => {
    for (const poly of shapes.lash || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.002);
  const tZoneC = channel(size, (ctx, s) => {
    for (const poly of shapes.tZone || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.015);
  out.__detail = packChannels(size, [strayC, glassesC, lashC, tZoneC]);

  // stereo: R highlight guide, G shadow guide, B faceSkin
  const stHiC = channel(size, (ctx, s) => {
    for (const poly of shapes.stereoHighlight || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.020);
  const stShC = channel(size, (ctx, s) => {
    for (const poly of shapes.stereoShadow || []) {
      if (tracePolygon(ctx, poly, s)) ctx.fill();
    }
  }, size * 0.022);
  out.__stereo = packChannels(size, [stHiC, stShC, skinC]);

  // Optional CelebAMask-HQ 19-class FaceParsing refinement hook
  if (Array.isArray(parsings) && parsings.length) {
    applyFaceParsingRefinement(out, parsings, size);
  }

  // per-person index (32 faces max, step=7: codes 7, 14, ..., 224).
  // Canvas fill() always antialiases polygon edges, so drawing the codes
  // directly would leave in-between grey values where two people touch, which
  // the shader then decodes as a third person. Each person's shape is drawn on
  // its own coverage canvas instead, thresholded at 50%, and the exact code is
  // written into the pixel buffer. Later passes overwrite earlier ones, as before.
  out.__index = buildFaceIndexCanvas(perFace, size);

  return out;
}

function buildFaceIndexCanvas(perFace, size) {
  const codes = new Uint8Array(size * size);
  const cover = canvas(size);
  const cctx = cover.getContext('2d', { willReadFrequently: true });
  const stamp = (i, draw) => {
    if (i >= 32) return;
    cctx.clearRect(0, 0, size, size);
    cctx.fillStyle = '#fff';
    draw(cctx);
    const data = cctx.getImageData(0, 0, size, size).data;
    stampFaceIndex(codes, data, i);
  };
  perFace.forEach((s, i) => stamp(i, (ctx) => {
    for (const poly of [...s.strayRing, ...s.hairSeam, ...s.glassesBridge]) {
      if (tracePolygon(ctx, poly, size)) ctx.fill();
    }
    fillEllipses(ctx, s.glasses, size);
  }));
  perFace.forEach((s, i) => stamp(i, (ctx) => {
    for (const poly of [s.skinExpanded, ...s.neck]) {
      if (tracePolygon(ctx, poly, size)) ctx.fill();
    }
  }));
  const out = canvas(size);
  const octx = out.getContext('2d', { willReadFrequently: true });
  const img = octx.createImageData(size, size);
  for (let p = 0, q = 0; p < codes.length; p++, q += 4) {
    img.data[q] = codes[p];
    img.data[q + 3] = 255;
  }
  octx.putImageData(img, 0, 0);
  return out;
}

/** Optional pixel-accurate CelebAMask-HQ 19-class refinement (for hybrid ORT or web ONNX). */
function applyFaceParsingRefinement(maskCanvas, parsings, size) {
  const mctx = maskCanvas.getContext('2d', { willReadFrequently: true });
  const mImg = mctx.getImageData(0, 0, size, size);
  const d = mImg.data;
  for (const p of parsings) {
    if (!p || !p.classes || !p.size) continue;
    const x0 = Math.max(0, Math.floor(p.x0 * size));
    const x1 = Math.min(size - 1, Math.ceil(p.x1 * size));
    const y0 = Math.max(0, Math.floor(p.y0 * size));
    const y1 = Math.min(size - 1, Math.ceil(p.y1 * size));
    for (let y = y0; y <= y1; y++) {
      const v = (y + 0.5) / size;
      for (let x = x0; x <= x1; x++) {
        const u = (x + 0.5) / size;
        const lu = (u - p.x0) / Math.max(1e-6, p.x1 - p.x0);
        const lv = (v - p.y0) / Math.max(1e-6, p.y1 - p.y0);
        if (lu < 0 || lu > 1 || lv < 0 || lv > 1) continue;
        const xi = Math.min(p.size - 1, Math.max(0, Math.floor(lu * p.size)));
        const yi = Math.min(p.size - 1, Math.max(0, Math.floor(lv * p.size)));
        const cls = p.classes[yi * p.size + xi];
        const i = (y * size + x) * 4;
        if (cls === 1 || cls === 10 || cls === 14) d[i] = Math.max(d[i], 220);
        else if (cls === 2 || cls === 3 || cls === 17 || cls === 18 || cls === 16) d[i] = Math.round(d[i] * 0.12);
        else if (cls === 4 || cls === 5) { d[i] = 0; d[i + 1] = Math.max(d[i + 1], 235); }
        else if (cls === 6) d[i] = Math.round(d[i] * 0.15);
        else if (cls === 11) { d[i] = 0; d[i + 2] = Math.max(d[i + 2], 220); }
        else if (cls === 12 || cls === 13) d[i] = 0;
      }
    }
  }
  mctx.putImageData(mImg, 0, 0);
}

/** Blank mask (no face detected) — all channels zero. */
export function blankMaskCanvas(size = MASK_SIZE) {
  const c = canvas(size);
  const ctx = c.getContext('2d');
  ctx.fillStyle = '#000';
  ctx.fillRect(0, 0, size, size);
  c.__under = c;
  c.__wrinkle = c;
  c.__makeup = c;
  c.__detail = c;
  c.__scene = c;
  c.__index = c;
  c.__stereo = c;
  return c;
}

/** Pack a person segmentation into a scene mask canvas (R person, G hair, B clothes, A bodySkin). */
export function renderSceneMask(seg, size = MASK_SIZE) {
  if (!seg || !seg.width || !seg.height || !seg.person) return null;
  const small = canvas(seg.width);
  small.width = seg.width;
  small.height = seg.height;
  const sctx = small.getContext('2d', { willReadFrequently: true });
  const img = sctx.createImageData(seg.width, seg.height);
  const n = seg.width * seg.height;
  for (let i = 0; i < n; i++) {
    const o = i * 4;
    img.data[o] = Math.round(255 * Math.max(0, Math.min(1, seg.person[i] || 0)));
    img.data[o + 1] = Math.round(255 * Math.max(0, Math.min(1, seg.hair?.[i] || 0)));
    img.data[o + 2] = Math.round(255 * Math.max(0, Math.min(1, seg.clothes?.[i] || 0)));
    img.data[o + 3] = Math.round(255 * Math.max(0, Math.min(1, seg.bodySkin?.[i] || 0)));
  }
  sctx.putImageData(img, 0, 0);

  const out = canvas(size);
  const octx = out.getContext('2d', { willReadFrequently: true });
  octx.imageSmoothingEnabled = true;
  octx.imageSmoothingQuality = 'high';
  octx.clearRect(0, 0, size, size);
  octx.drawImage(small, 0, 0, size, size);
  return out;
}
