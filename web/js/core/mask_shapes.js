/**
 * Auto face-part masks: pure geometry in normalized image coordinates.
 * The rasterizer (face/masks.js) turns these shapes into an RGBA mask texture:
 *   R = skin, G = eyes, B = teeth, A = under-eye
 */
import { LM, avg, dist } from './warp.js';

const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));

/** Convex hull (Andrew monotone chain). */
export function convexHull(points) {
  const pts = points.filter((p) => p && Number.isFinite(p.x) && Number.isFinite(p.y))
    .map((p) => [p.x, p.y])
    .sort((a, b) => (a[0] - b[0]) || (a[1] - b[1]));
  if (pts.length < 3) return pts.map(([x, y]) => ({ x, y }));
  const cross = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
  const lower = [];
  for (const p of pts) {
    while (lower.length >= 2 && cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) lower.pop();
    lower.push(p);
  }
  const upper = [];
  for (let i = pts.length - 1; i >= 0; i--) {
    const p = pts[i];
    while (upper.length >= 2 && cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) upper.pop();
    upper.push(p);
  }
  lower.pop();
  upper.pop();
  return [...lower, ...upper].map(([x, y]) => ({ x, y }));
}

export function polygonCentroid(poly) {
  let x = 0, y = 0;
  for (const p of poly) { x += p.x; y += p.y; }
  return { x: x / Math.max(1, poly.length), y: y / Math.max(1, poly.length) };
}

/** Scale a polygon around its centroid. */
export function expandPolygon(poly, factor = 1) {
  const c = polygonCentroid(poly);
  return poly.map((p) => ({ x: c.x + (p.x - c.x) * factor, y: c.y + (p.y - c.y) * factor }));
}

/** Signed area (positive = counter-clockwise in screen coordinates). */
export function signedArea(poly) {
  let a = 0;
  for (let i = 0; i < poly.length; i++) {
    const p = poly[i];
    const q = poly[(i + 1) % poly.length];
    a += p.x * q.y - q.x * p.y;
  }
  return a / 2;
}

/**
 * Closed polygon with a hole: outer ring + inner ring wound the other way, so a
 * nonzero-winding fill (canvas `fill()`) leaves the centre empty.
 */
export function ringPolygon(outer, inner) {
  if (!Array.isArray(outer) || outer.length < 3) return [];
  if (!Array.isArray(inner) || inner.length < 3) return [...outer];
  const same = signedArea(outer) * signedArea(inner) > 0;
  return [...outer, ...(same ? [...inner].reverse() : inner)];
}

export function polygonArea(poly) {
  let a = 0;
  for (let i = 0; i < poly.length; i++) {
    const p = poly[i];
    const q = poly[(i + 1) % poly.length];
    a += p.x * q.y - q.x * p.y;
  }
  return Math.abs(a) / 2;
}

function points(lm, indices) {
  return indices.map((i) => lm[i]).filter(Boolean).map((p) => ({ x: p.x, y: p.y }));
}

export function mixPoint(a, b, t) {
  return { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t };
}

/* MediaPipe Face Mesh upper-lid contours (outer corner → inner corner). */
export const LEFT_LID = Object.freeze([33, 246, 161, 160, 159, 158, 157, 173, 133]);
export const RIGHT_LID = Object.freeze([263, 466, 388, 387, 386, 385, 384, 398, 362]);

/** Even-spaced points along a quadratic bezier (used for fold curves). */
export function quadraticPoints(a, control, b, steps = 6) {
  const out = [];
  const n = Math.max(2, Math.floor(steps));
  for (let i = 0; i <= n; i++) {
    const t = i / n;
    const u = 1 - t;
    out.push({
      x: u * u * a.x + 2 * u * t * control.x + t * t * b.x,
      y: u * u * a.y + 2 * u * t * control.y + t * t * b.y,
    });
  }
  return out;
}

/**
 * Turn a polyline into a closed band polygon with a per-point half width.
 * `widths` may hold one number (constant) or one per point.
 */
export function polylineBand(points, widths) {
  if (!points.length) return [];
  const widthAt = (i) => (Array.isArray(widths) ? widths[i] ?? widths[widths.length - 1] : widths) || 0.001;
  const left = [];
  const right = [];
  for (let i = 0; i < points.length; i++) {
    const prev = points[Math.max(0, i - 1)];
    const next = points[Math.min(points.length - 1, i + 1)];
    let tx = next.x - prev.x;
    let ty = next.y - prev.y;
    const len = Math.hypot(tx, ty) || 1;
    tx /= len;
    ty /= len;
    const nx = -ty;
    const ny = tx;
    const w = widthAt(i);
    left.push({ x: points[i].x + nx * w, y: points[i].y + ny * w });
    right.push({ x: points[i].x - nx * w, y: points[i].y - ny * w });
  }
  return [...left, ...right.reverse()];
}

/** Ellipse region descriptor used by the wrinkle / shadow masks. */
export function ellipseRegion(x, y, rx, ry) {
  return { x, y, rx: Math.max(0.002, rx), ry: Math.max(0.002, ry) };
}

/**
 * Neck skin polygon: the lower face contour, extruded down toward the neck.
 * Gives the neck its own retouch area (skin tone + neck wrinkles).
 */
export function neckPolygon(lm, metrics) {
  const oval = points(lm, LM.FACE_OVAL).filter((p) => p.y > metrics.mouthY - metrics.h * 0.04);
  if (oval.length < 2) return [];
  const contour = [...oval].sort((a, b) => a.x - b.x);
  const bottomY = Math.min(0.995, metrics.chinY + metrics.h * 0.34);
  const bottom = contour
    .map((p) => ({ x: metrics.cx + (p.x - metrics.cx) * 1.22, y: bottomY }))
    .reverse();
  return [...contour, ...bottom];
}

/** Wrinkle / shadow / fold regions for one face (normalized coordinates). */
export function buildWrinkleShapes(lm, metrics) {
  const m = metrics;
  const faceW = Math.max(0.02, m.w);
  const faceH = Math.max(0.02, m.h);
  const eyeW = Math.max(0.01, m.eyeW);

  // nasolabial folds: alar wing → mouth corner, bowed outward
  const nasolabial = [];
  for (const [alarIdx, mouthIdx] of [[129, 61], [358, 291]]) {
    const alar = lm[alarIdx];
    const mouth = lm[mouthIdx];
    if (!alar || !mouth) continue;
    const outward = Math.sign(alar.x - m.cx) || (alarIdx === 129 ? -1 : 1);
    const mid = mixPoint(alar, mouth, 0.5);
    const control = {
      x: mid.x + outward * faceW * 0.075,
      y: mid.y + faceH * 0.012,
    };
    const path = quadraticPoints(alar, control, mouth, 6);
    const widths = path.map((_, i) => {
      const t = i / (path.length - 1);
      return faceW * 0.021 * (0.5 + 0.75 * Math.sin(Math.PI * t));
    });
    nasolabial.push(polylineBand(path, widths));
  }

  // crow's feet around the outer corners + under-eye fine lines + glabella
  const eyeWrinkles = [];
  const eyeLC = lm[33];
  const eyeRC = lm[263];
  if (eyeLC) {
    eyeWrinkles.push(ellipseRegion(eyeLC.x - eyeW * 1.05, eyeLC.y + eyeW * 0.10, eyeW * 0.85, eyeW * 0.80));
  }
  if (eyeRC) {
    eyeWrinkles.push(ellipseRegion(eyeRC.x + eyeW * 1.05, eyeRC.y + eyeW * 0.10, eyeW * 0.85, eyeW * 0.80));
  }
  for (const e of [
    { idx: 144, side: -1 }, { idx: 373, side: 1 },
  ]) {
    const p = lm[e.idx];
    if (p) eyeWrinkles.push(ellipseRegion(p.x, p.y + faceH * 0.022, eyeW * 0.46, faceH * 0.016));
  }
  const glabella = lm[168] || lm[6];
  if (glabella) {
    eyeWrinkles.push(ellipseRegion(glabella.x, glabella.y + faceH * 0.012, faceW * 0.055, faceH * 0.055));
  }

  // horizontal neck creases below the chin
  const neckWrinkles = [];
  for (let k = 0; k < 3; k++) {
    neckWrinkles.push(ellipseRegion(
      m.cx, m.chinY + faceH * (0.095 + k * 0.070),
      faceW * (0.34 + k * 0.07), faceH * 0.032,
    ));
  }

  // shadow under the jaw (relaxed together with the double-chin warp)
  const chinShadow = [ellipseRegion(m.cx, m.chinY + faceH * 0.035, faceW * 0.30, faceH * 0.050)];

  return { nasolabial, eyeWrinkles, neckWrinkles, chinShadow };
}

/** Accept either a single polygon or a list of polygons. */
function normalizePolygons(value) {
  if (!Array.isArray(value) || !value.length) return [];
  return typeof value[0]?.x === 'number' ? [value] : value;
}

/**
 * Makeup shapes for one face: lip tint area, blush cheeks, eyelid shadow band
 * and the lash line. Pure geometry, rasterized by face/masks.js.
 */
export function buildMakeupShapes(lm, { eyeLC, eyeRC, eyeW, faceW, lips } = {}) {
  const w = Math.max(0.01, eyeW || dist(lm[33] || { x: 0.4, y: 0.4 }, lm[133] || { x: 0.45, y: 0.4 }));
  const left = eyeLC || avg(lm, LM.LEFT_EYE);
  const right = eyeRC || avg(lm, LM.RIGHT_EYE);
  const width = Math.max(0.02, faceW || dist(lm[234] || { x: 0.35, y: 0.5 }, lm[454] || { x: 0.65, y: 0.5 }));
  const outer = lips || points(lm, LM.LIPS_OUTER);

  const lipPoly = outer.length >= 3 ? expandPolygon(outer, 1.03) : [];
  const lipInner = points(lm, LM.LIPS_INNER);

  // blush sits on the cheekbone (a third of the face half-width out from the
  // centre line, just below the eyes) so it stays on skin for any face shape
  const cx = (lm[234]?.x !== undefined && lm[454]?.x !== undefined)
    ? (lm[234].x + lm[454].x) / 2
    : (left.x + right.x) / 2;
  const eyeY = (left.y + right.y) / 2;
  const blush = [
    ellipseRegion(cx - width * 0.27, eyeY + w * 1.15, w * 0.85, w * 0.62),
    ellipseRegion(cx + width * 0.27, eyeY + w * 1.15, w * 0.85, w * 0.62),
  ];

  const eyelid = [];
  const lash = [];
  for (const indices of [LEFT_LID, RIGHT_LID]) {
    const lid = points(lm, indices);
    if (lid.length < 3) continue;
    const band = lid.map((p) => ({ x: p.x, y: p.y - w * 0.52 }));
    const widths = band.map((_, i) => w * (0.30 + 0.15 * Math.sin((Math.PI * i) / Math.max(1, band.length - 1))));
    eyelid.push(polylineBand(band, widths));
    const line = lid.map((p) => ({ x: p.x, y: p.y - w * 0.02 }));
    lash.push(polylineBand(line, w * 0.055));
  }
  return { lips: lipPoly, lipsInner: lipInner, blush, eyelid, lash };
}

/**
 * Hair/glasses detail shapes: a ring just outside the face oval (stray hair)
 * and the two lens regions plus the bridge (glare removal).
 */
export function buildDetailShapes(lm, { oval, eyeLC, eyeRC, eyeW } = {}) {
  const face = oval && oval.length ? oval : points(lm, LM.FACE_OVAL);
  const w = Math.max(0.01, eyeW || dist(lm[33] || { x: 0.4, y: 0.4 }, lm[133] || { x: 0.45, y: 0.4 }));
  const left = eyeLC || avg(lm, LM.LEFT_EYE);
  const right = eyeRC || avg(lm, LM.RIGHT_EYE);

  const strayRing = face.length >= 3
    ? ringPolygon(expandPolygon(face, 1.36), expandPolygon(face, 1.035))
    : [];

  const glasses = [
    ellipseRegion(left.x, left.y - w * 0.08, w * 1.75, w * 1.45),
    ellipseRegion(right.x, right.y - w * 0.08, w * 1.75, w * 1.45),
  ];
  const bridge = lm[133] && lm[362]
    ? polylineBand([lm[133], mixPoint(lm[133], lm[362], 0.5), lm[362]], w * 0.20)
    : [];
  return { strayRing, glasses, glassesBridge: bridge };
}

/**
 * Build the mask shapes for one face.
 * @param {Array<{x:number,y:number}>} lm 468/478 landmarks, normalized
 */
export function buildMaskShapes(lm) {
  const oval = points(lm, LM.FACE_OVAL);
  const eyeL = points(lm, LM.LEFT_EYE);
  const eyeR = points(lm, LM.RIGHT_EYE);
  const browL = points(lm, LM.LEFT_BROW);
  const browR = points(lm, LM.RIGHT_BROW);
  const lips = points(lm, LM.LIPS_OUTER);
  const lipsInner = points(lm, LM.LIPS_INNER);
  const faceW = Math.max(0.02, dist(lm[234] || { x: 0.35, y: 0.5 }, lm[454] || { x: 0.65, y: 0.5 }));

  const eyeLC = avg(lm, LM.LEFT_EYE);
  const eyeRC = avg(lm, LM.RIGHT_EYE);
  const eyeW = Math.max(0.01, dist(lm[33] || eyeLC, lm[133] || eyeLC));

  // mouth openness gates the teeth mask
  const innerH = dist(lm[13] || { x: 0, y: 0 }, lm[14] || { x: 0, y: 0 });
  const innerW = Math.max(0.01, dist(lm[78] || { x: 0, y: 0 }, lm[308] || { x: 0, y: 0 }));
  const mouthOpen = innerH / innerW > 0.14;

  const cxMid = ((lm[234]?.x ?? 0.35) + (lm[454]?.x ?? 0.65)) / 2;
  const mouthY = avg(lm, LM.MOUTH_CORNERS).y;
  const chinY = (lm[LM.CHIN] || { y: 0.75 }).y;
  const faceH = Math.max(0.05, dist(lm[10] || { x: 0.5, y: 0.25 }, lm[LM.CHIN] || { x: 0.5, y: 0.75 }));
  const neck = neckPolygon(lm, { cx: cxMid, mouthY, chinY, h: faceH });
  const wrinkle = buildWrinkleShapes(lm, {
    cx: cxMid || 0.5,
    w: faceW,
    h: faceH,
    eyeW,
    mouthY,
    chinY,
  });

  const shapes = {
    skin: expandPolygon(oval, 1.04),
    neck,
    nasolabial: wrinkle.nasolabial,
    eyeWrinkles: wrinkle.eyeWrinkles,
    neckWrinkles: wrinkle.neckWrinkles,
    chinShadow: wrinkle.chinShadow,
    holes: [
      expandPolygon(eyeL, 1.35),
      expandPolygon(eyeR, 1.35),
      expandPolygon(convexHull(browL), 1.55),
      expandPolygon(convexHull(browR), 1.55),
      expandPolygon(lips, 1.08),
    ].filter((p) => p.length >= 3),
    eyes: [expandPolygon(eyeL, 1.12), expandPolygon(eyeR, 1.12)].filter((p) => p.length >= 3),
    teeth: mouthOpen ? expandPolygon(lipsInner, 0.92) : [],
    underEye: [
      { x: eyeLC.x, y: eyeLC.y + eyeW * 0.62, rx: eyeW * 0.46, ry: eyeW * 0.26 },
      { x: eyeRC.x, y: eyeRC.y + eyeW * 0.62, rx: eyeW * 0.46, ry: eyeW * 0.26 },
    ],
    cheeks: [
      { x: eyeLC.x - faceW * 0.16, y: eyeLC.y + eyeW * 1.1, r: eyeW * 0.55 },
      { x: eyeRC.x + faceW * 0.16, y: eyeRC.y + eyeW * 1.1, r: eyeW * 0.55 },
    ],
    landmarks: { eyeLC, eyeRC, eyeW, mouthOpen, innerH, innerW },
  };

  const makeup = buildMakeupShapes(lm, { eyeLC, eyeRC, eyeW, faceW, lips });
  const detail = buildDetailShapes(lm, { oval, eyeLC, eyeRC, eyeW });
  shapes.lips = makeup.lips;
  shapes.blush = makeup.blush;
  shapes.eyelid = makeup.eyelid;
  shapes.lash = makeup.lash;
  shapes.strayRing = detail.strayRing;
  shapes.glasses = detail.glasses;
  shapes.glassesBridge = detail.glassesBridge;

  // --- Iris ellipses (refined 468..477 when present, fallback to eye centers) ---
  const irisEllipse = (indices, fallback) => {
    const c = lm[indices[0]];
    if (c) {
      let rSum = 0, cnt = 0;
      for (let k = 1; k < indices.length; k++) {
        const p = lm[indices[k]];
        if (p) { rSum += dist(c, p); cnt += 1; }
      }
      const rad = cnt > 0 ? Math.max(eyeW * 0.16, rSum / cnt) : eyeW * 0.26;
      return ellipseRegion(c.x, c.y, rad, rad);
    }
    return ellipseRegion(fallback.x, fallback.y, eyeW * 0.25, eyeW * 0.25);
  };
  shapes.iris = [
    irisEllipse(LM.LEFT_IRIS, eyeLC),
    irisEllipse(LM.RIGHT_IRIS, eyeRC),
  ];

  // --- Crown hair parting strip (above forehead landmark 10) ---
  const topLm = lm[10];
  shapes.hairSeam = topLm
    ? polylineBand(
      [
        { x: topLm.x, y: Math.max(0.005, topLm.y - faceH * 0.03) },
        { x: topLm.x, y: Math.max(0.005, topLm.y - faceH * 0.145) },
        { x: topLm.x, y: Math.max(0.005, topLm.y - faceH * 0.26) },
      ],
      faceW * 0.045,
    )
    : [];

  // --- T-zone (forehead + nose bridge) for Grease specular weighting ---
  shapes.tZone = [];
  if (lm[10] && lm[168] && lm[4]) {
    const fh = lm[10], gl = lm[168], tip = lm[4];
    shapes.tZone.push(polylineBand([gl, mixPoint(gl, tip, 0.5), tip], faceW * 0.075));
    shapes.tZone.push(polylineBand(
      [
        { x: cxMid - faceW * 0.26, y: fh.y + faceH * 0.10 },
        { x: cxMid, y: fh.y + faceH * 0.08 },
        { x: cxMid + faceW * 0.26, y: fh.y + faceH * 0.10 },
      ],
      faceH * 0.075,
    ));
  }

  // --- FaceStereo 3D guides: center highlights + lateral contour shadows ---
  shapes.stereoHighlight = [];
  shapes.stereoShadow = [];
  if (lm[168] && lm[4] && lm[10] && lm[LM.CHIN]) {
    const gl = lm[168], tip = lm[4], fh = lm[10], ch = lm[LM.CHIN];
    shapes.stereoHighlight.push(polylineBand([gl, mixPoint(gl, tip, 0.5), tip], faceW * 0.042));
    const fhC = { x: cxMid, y: fh.y + faceH * 0.10 };
    shapes.stereoHighlight.push(polylineBand(
      [{ x: fhC.x - faceW * 0.11, y: fhC.y }, fhC, { x: fhC.x + faceW * 0.11, y: fhC.y }],
      faceH * 0.055,
    ));
    shapes.stereoHighlight.push(polylineBand(
      [{ x: ch.x - faceW * 0.06, y: ch.y - faceH * 0.05 }, { x: ch.x + faceW * 0.06, y: ch.y - faceH * 0.05 }],
      faceH * 0.035,
    ));

    const noseOff = faceW * 0.068;
    shapes.stereoShadow.push(polylineBand(
      [{ x: gl.x - noseOff, y: gl.y + faceH * 0.02 }, { x: tip.x - noseOff, y: tip.y - faceH * 0.01 }],
      faceW * 0.032,
    ));
    shapes.stereoShadow.push(polylineBand(
      [{ x: gl.x + noseOff, y: gl.y + faceH * 0.02 }, { x: tip.x + noseOff, y: tip.y - faceH * 0.01 }],
      faceW * 0.032,
    ));
    const cheekY = (eyeLC.y + mouthY) * 0.52;
    const leftEdge = lm[234] || { x: cxMid - faceW * 0.5, y: cheekY };
    const rightEdge = lm[454] || { x: cxMid + faceW * 0.5, y: cheekY };
    shapes.stereoShadow.push(polylineBand(
      [{ x: leftEdge.x + faceW * 0.04, y: cheekY - faceH * 0.03 }, { x: leftEdge.x + faceW * 0.16, y: cheekY + faceH * 0.08 }],
      faceW * 0.055,
    ));
    shapes.stereoShadow.push(polylineBand(
      [{ x: rightEdge.x - faceW * 0.04, y: cheekY - faceH * 0.03 }, { x: rightEdge.x - faceW * 0.16, y: cheekY + faceH * 0.08 }],
      faceW * 0.055,
    ));
  }
  return shapes;
}

/** Union shapes of several faces (group photos). */
export function buildMaskShapesForFaces(faces) {
  const all = {
    skin: [], holes: [], eyes: [], teeth: [], underEye: [], cheeks: [],
    neck: [], nasolabial: [], eyeWrinkles: [], neckWrinkles: [], chinShadow: [],
    lips: [], blush: [], eyelid: [], lash: [], strayRing: [], glasses: [], glassesBridge: [],
    iris: [], hairSeam: [], tZone: [], stereoHighlight: [], stereoShadow: [],
  };
  for (const lm of faces || []) {
    if (!Array.isArray(lm) || lm.length < 400) continue;
    const s = buildMaskShapes(lm);
    all.skin.push(s.skin);
    all.holes.push(...s.holes);
    all.eyes.push(...s.eyes);
    if (s.teeth.length) all.teeth.push(s.teeth);
    all.underEye.push(...s.underEye);
    all.cheeks.push(...s.cheeks);
    if (s.neck?.length) all.neck.push(s.neck);
    all.nasolabial.push(...(s.nasolabial || []));
    all.eyeWrinkles.push(...(s.eyeWrinkles || []));
    all.neckWrinkles.push(...(s.neckWrinkles || []));
    all.chinShadow.push(...(s.chinShadow || []));
    if (s.lips?.length) all.lips.push(s.lips);
    all.blush.push(...(s.blush || []));
    all.eyelid.push(...(s.eyelid || []));
    all.lash.push(...(s.lash || []));
    if (s.strayRing?.length) all.strayRing.push(s.strayRing);
    all.glasses.push(...(s.glasses || []));
    if (s.glassesBridge?.length) all.glassesBridge.push(s.glassesBridge);
    all.iris.push(...(s.iris || []));
    if (s.hairSeam?.length) all.hairSeam.push(s.hairSeam);
    all.tZone.push(...(s.tZone || []));
    all.stereoHighlight.push(...(s.stereoHighlight || []));
    all.stereoShadow.push(...(s.stereoShadow || []));
  }
  return all;
}

/**
 * Rasterize shapes into an RGBA Uint8ClampedArray of size².
 * R skin, G eyes, B teeth, A under-eye. Pure (no canvas needed) — used by tests
 * to verify that masks cover the face and exclude the eyes/lips.
 */
export function rasterizeMasks(shapes, size = 256) {
  const data = new Uint8ClampedArray(size * size * 4);
  const px = (poly) => poly.map((p) => ({ x: p.x * size, y: p.y * size }));

  const inPoly = (x, y, poly) => {
    let inside = false;
    for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      const a = poly[i];
      const b = poly[j];
      if (((a.y > y) !== (b.y > y)) && (x < ((b.x - a.x) * (y - a.y)) / (b.y - a.y) + a.x)) {
        inside = !inside;
      }
    }
    return inside;
  };

  const skins = [...normalizePolygons(shapes.skin), ...normalizePolygons(shapes.neck)].map(px);
  const holes = normalizePolygons(shapes.holes).map(px);
  const eyes = normalizePolygons(shapes.eyes).map(px);
  const teeth = normalizePolygons(shapes.teeth).map(px);

  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const cx = x + 0.5;
      const cy = y + 0.5;
      const i = (y * size + x) * 4;
      let skin = 0;
      for (const poly of skins) if (inPoly(cx, cy, poly)) { skin = 1; break; }
      if (skin) {
        for (const poly of holes) if (inPoly(cx, cy, poly)) { skin = 0; break; }
      }
      let eye = 0;
      for (const poly of eyes) if (inPoly(cx, cy, poly)) { eye = 1; break; }
      let tooth = 0;
      for (const poly of teeth) if (inPoly(cx, cy, poly)) { tooth = 1; break; }
      let under = 0;
      for (const e of shapes.underEye || []) {
        const nx = (cx / size - e.x) / e.rx;
        const ny = (cy / size - e.y) / e.ry;
        if (nx * nx + ny * ny <= 1) { under = 1; break; }
      }
      data[i] = skin ? 255 : 0;
      data[i + 1] = eye ? 255 : 0;
      data[i + 2] = tooth ? 255 : 0;
      data[i + 3] = under ? 255 : 0;
    }
  }
  return data;
}

/**
 * Rasterize the wrinkle / chin-shadow regions.
 * R = nasolabial, G = eye wrinkles, B = neck wrinkles, A = under-chin shadow.
 */
export function rasterizeRegions(shapes, size = 256) {
  const data = new Uint8ClampedArray(size * size * 4);
  const groups = [
    shapes.nasolabial || [],
    shapes.eyeWrinkles || [],
    shapes.neckWrinkles || [],
    shapes.chinShadow || [],
  ];
  const polys = groups.map((g) => normalizePolygons(g).map((poly) => poly.map((p) => ({ x: p.x * size, y: p.y * size }))));
  const ellipses = groups.map((g) => (g || []).filter((e) => e && Number.isFinite(e.rx)));

  const inPoly = (x, y, poly) => {
    let inside = false;
    for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      const a = poly[i];
      const b = poly[j];
      if (((a.y > y) !== (b.y > y)) && (x < ((b.x - a.x) * (y - a.y)) / (b.y - a.y) + a.x)) {
        inside = !inside;
      }
    }
    return inside;
  };

  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const cx = x + 0.5;
      const cy = y + 0.5;
      const i = (y * size + x) * 4;
      for (let g = 0; g < 4; g++) {
        let hit = 0;
        for (const poly of polys[g]) if (inPoly(cx, cy, poly)) { hit = 1; break; }
        if (!hit) {
          for (const e of ellipses[g]) {
            const nx = (cx / size - e.x) / e.rx;
            const ny = (cy / size - e.y) / e.ry;
            if (nx * nx + ny * ny <= 1) { hit = 1; break; }
          }
        }
        data[i + g] = hit ? 255 : 0;
      }
    }
  }
  return data;
}

/** Coverage (0..1) of each wrinkle / shadow region — used by unit tests. */
export function regionCoverage(shapes, size = 128) {
  const data = rasterizeRegions(shapes, size);
  const out = { nasolabial: 0, eyeWrinkles: 0, neckWrinkles: 0, chinShadow: 0 };
  const keys = Object.keys(out);
  for (let i = 0; i < data.length; i += 4) {
    for (let g = 0; g < 4; g++) if (data[i + g] > 127) out[keys[g]] += 1;
  }
  const total = size * size;
  for (const k of keys) out[k] /= total;
  return out;
}

export function maskCoverage(shapes, size = 128) {
  const data = rasterizeMasks(shapes, size);
  let skin = 0, eye = 0, teeth = 0, under = 0;
  for (let i = 0; i < data.length; i += 4) {
    if (data[i] > 127) skin++;
    if (data[i + 1] > 127) eye++;
    if (data[i + 2] > 127) teeth++;
    if (data[i + 3] > 127) under++;
  }
  const total = size * size;
  return {
    skin: skin / total, eye: eye / total, teeth: teeth / total, underEye: under / total,
  };
}

/** Where each vertex sits relative to a union of polygons (even-odd rule). */
function insidePolygons(x, y, polys) {
  let inside = false;
  for (const poly of polys) {
    for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      const a = poly[i];
      const b = poly[j];
      if (((a.y > y) !== (b.y > y)) && (x < ((b.x - a.x) * (y - a.y)) / (b.y - a.y) + a.x)) {
        inside = !inside;
      }
    }
  }
  return inside;
}

function insideEllipses(x, y, ellipses) {
  for (const e of ellipses) {
    if (!e || !Number.isFinite(e.rx)) continue;
    const nx = (x - e.x) / e.rx;
    const ny = (y - e.y) / e.ry;
    if (nx * nx + ny * ny <= 1) return true;
  }
  return false;
}

function scalePolys(value, size) {
  return normalizePolygons(value).map((poly) => poly.map((p) => ({ x: p.x * size, y: p.y * size })));
}

function scaleEllipses(list) {
  return (list || []).filter((e) => e && Number.isFinite(e.rx));
}

/**
 * Rasterize the makeup channels: R lips, G blush, B eyelid shadow, A lash line.
 * Pure (no canvas) so unit tests can check placement and coverage.
 */
export function rasterizeMakeup(shapes, size = 256) {
  const data = new Uint8ClampedArray(size * size * 4);
  const lips = scalePolys(shapes.lips || [], size);
  const blush = scaleEllipses(shapes.blush);
  const eyelid = scalePolys(shapes.eyelid || [], size);
  const lash = scalePolys(shapes.lash || [], size);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const cx = (x + 0.5) / size;
      const cy = (y + 0.5) / size;
      const i = (y * size + x) * 4;
      if (insidePolygons(cx * size, cy * size, lips)) data[i] = 255;
      if (insideEllipses(cx, cy, blush)) data[i + 1] = 255;
      if (insidePolygons(cx * size, cy * size, eyelid)) data[i + 2] = 255;
      if (insidePolygons(cx * size, cy * size, lash)) data[i + 3] = 255;
    }
  }
  return data;
}

/** Rasterize the detail channels: R stray-hair ring, G glasses, B lash line. */
export function rasterizeDetail(shapes, size = 256) {
  const data = new Uint8ClampedArray(size * size * 4);
  const stray = scalePolys(shapes.strayRing || [], size);
  const glasses = scaleEllipses(shapes.glasses);
  const bridge = scalePolys(shapes.glassesBridge || [], size);
  const lash = scalePolys(shapes.lash || [], size);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const cx = (x + 0.5) / size;
      const cy = (y + 0.5) / size;
      const i = (y * size + x) * 4;
      if (insidePolygons(cx * size, cy * size, stray)) data[i] = 255;
      if (insideEllipses(cx, cy, glasses) || insidePolygons(cx * size, cy * size, bridge)) data[i + 1] = 255;
      if (insidePolygons(cx * size, cy * size, lash)) data[i + 2] = 255;
    }
  }
  return data;
}

/** Coverage (0..1) of each makeup channel — used by unit tests. */
export function makeupCoverage(shapes, size = 128) {
  const data = rasterizeMakeup(shapes, size);
  const out = { lips: 0, blush: 0, eyelid: 0, lash: 0 };
  const keys = Object.keys(out);
  for (let i = 0; i < data.length; i += 4) {
    for (let g = 0; g < 4; g++) if (data[i + g] > 127) out[keys[g]] += 1;
  }
  for (const k of keys) out[k] /= size * size;
  return out;
}

/** Coverage (0..1) of each detail channel — used by unit tests. */
export function detailCoverage(shapes, size = 128) {
  const data = rasterizeDetail(shapes, size);
  const out = { strayRing: 0, glasses: 0, lash: 0 };
  const keys = Object.keys(out);
  for (let i = 0; i < data.length; i += 4) {
    out.strayRing += data[i] > 127 ? 1 : 0;
    out.glasses += data[i + 1] > 127 ? 1 : 0;
    out.lash += data[i + 2] > 127 ? 1 : 0;
  }
  for (const k of keys) out[k] /= size * size;
  return out;
}

export { clamp };
