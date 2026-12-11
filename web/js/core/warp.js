/**
 * Landmark → deformation field → GPU mesh geometry.
 * Pure math (no DOM / WebGL), unit tested in node.
 *
 * Coordinates are normalized image coordinates: x, y ∈ [0, 1], y grows downwards.
 */

/* MediaPipe Face Mesh landmark indices (468 points, +10 iris points when refined) */
export const LM = Object.freeze({
  FACE_OVAL: [10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365,
    379, 378, 400, 377, 152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127,
    162, 21, 54, 103, 67, 109],
  JAW: [58, 132, 93, 234, 127, 162, 172, 136, 150, 149, 176, 148, 377, 400, 378,
    379, 365, 397, 288, 361, 323, 454, 356, 389],
  CHEEK: [234, 454, 93, 323, 132, 361, 127, 356, 58, 288],
  CHIN: 152,
  LEFT_EYE: [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246],
  RIGHT_EYE: [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466],
  LEFT_IRIS: [468, 469, 470, 471, 472],
  RIGHT_IRIS: [473, 474, 475, 476, 477],
  LEFT_BROW: [70, 63, 105, 66, 107, 55, 65, 52, 53, 46],
  RIGHT_BROW: [300, 293, 334, 296, 336, 285, 295, 282, 283, 276],
  LIPS_OUTER: [61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 308, 324, 318, 402,
    317, 14, 87, 178, 88, 95, 185, 40, 39, 37, 0, 267, 269, 270, 409, 415, 310,
    311, 312, 13, 82, 81, 80, 191, 78],
  LIPS_INNER: [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317,
    14, 87, 178, 88, 95],
  MOUTH_CORNERS: [61, 291],
  NOSE_ALAR: [129, 358, 219, 439, 48, 278, 49, 279, 131, 360],
  NOSE_TIP: [1, 4, 5, 195, 197, 6],
  NOSE_BRIDGE: [168, 6, 197, 195, 5, 4, 1, 2, 98, 327],
  FOREHEAD: [10, 151, 9, 8, 168, 6, 197, 195, 5, 4, 1, 2, 97, 326, 327, 98, 165, 164,
    167, 393, 391, 322],
  TEMPLE: [21, 54, 103, 67, 109, 162, 251, 284, 332, 297, 338, 301],
});

const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));

export function dist(a, b) {
  return Math.hypot(a.x - b.x, a.y - b.y);
}

/** Mean point of a landmark subset. */
export function avg(lm, indices) {
  const pts = indices.map((i) => lm[i]).filter(Boolean);
  if (!pts.length) return { x: 0.5, y: 0.5 };
  const s = pts.reduce((acc, p) => ({ x: acc.x + p.x, y: acc.y + p.y }), { x: 0, y: 0 });
  return { x: s.x / pts.length, y: s.y / pts.length };
}

export function bbox(lm) {
  let x0 = 1, y0 = 1, x1 = 0, y1 = 0;
  for (const p of lm) {
    if (p.x < x0) x0 = p.x;
    if (p.y < y0) y0 = p.y;
    if (p.x > x1) x1 = p.x;
    if (p.y > y1) y1 = p.y;
  }
  return { x0, y0, x1, y1, w: x1 - x0, h: y1 - y0 };
}

/** Anchor metrics used by every deformer. */
export function faceMetrics(lm) {
  const left = lm[234] || { x: 0.35, y: 0.5 };
  const right = lm[454] || { x: 0.65, y: 0.5 };
  const top = lm[10] || { x: 0.5, y: 0.2 };
  const chin = lm[LM.CHIN] || { x: 0.5, y: 0.75 };
  const cx = (left.x + right.x) / 2;
  const eyeL = avg(lm, LM.LEFT_EYE);
  const eyeR = avg(lm, LM.RIGHT_EYE);
  const brow = avg(lm, [...LM.LEFT_BROW, ...LM.RIGHT_BROW]);
  const mouth = avg(lm, LM.MOUTH_CORNERS);
  return {
    cx,
    cy: (top.y + chin.y) / 2,
    w: Math.max(0.04, dist(left, right)),
    h: Math.max(0.05, dist(top, chin)),
    eyeL,
    eyeR,
    eyeSpan: Math.max(0.02, dist(eyeL, eyeR)),
    eyeW: Math.max(0.01, dist(lm[33] || eyeL, lm[133] || eyeR)),
    browY: brow.y,
    mouthY: mouth.y,
    chinY: chin.y,
  };
}

/**
 * Build the deformation splats for the enabled parameters.
 * Each splat is a gaussian-weighted translation: { x, y, rx, ry, dx, dy }.
 */
export function buildWarpSplats(faces, params = {}) {
  const splats = [];
  // A flat parameter object retouches every face alike; an array holds one
  // parameter set per person (largest face first) for per-person editing.
  const perFace = Array.isArray(params) ? params : null;
  const push = (x, y, rx, ry, dx, dy, scale = 0) => {
    if (!Number.isFinite(x) || !Number.isFinite(y)) return;
    if (Math.abs(dx) < 1e-6 && Math.abs(dy) < 1e-6 && Math.abs(scale) < 1e-6) return;
    splats.push({ x, y, rx: Math.max(0.004, rx), ry: Math.max(0.004, ry), dx, dy, scale });
  };

  for (let faceIdx = 0; faceIdx < (faces || []).length; faceIdx++) {
    const lm = faces[faceIdx];
    if (!Array.isArray(lm) || lm.length < 400) continue;
    const pms = (perFace ? perFace[faceIdx] : params) || {};
    const p = (key) => clamp((pms[key] || 0) / 100, -1, 1);
    const m = faceMetrics(lm);

    // 1) jawline / V-line — pull the jaw contour toward the face axis, chin up
    const jaw = p('jawline');
    if (jaw > 0.005) {
      const rx = m.w * 0.13;
      const ry = m.h * 0.085;
      for (const i of LM.JAW) {
        const pt = lm[i];
        if (!pt) continue;
        const lower = pt.y > m.mouthY;
        push(pt.x, pt.y, rx, ry,
          (m.cx - pt.x) * 0.16 * jaw,
          lower ? -m.h * 0.012 * jaw : 0);
      }
      const chin = lm[LM.CHIN];
      if (chin) push(chin.x, chin.y, m.w * 0.16, m.h * 0.10, 0, -m.h * 0.028 * jaw);
    }

    // 2) face width / cheekbones — slim the widest part of the face
    const slim = p('faceWidth');
    if (slim > 0.005) {
      const rx = m.w * 0.16;
      const ry = m.h * 0.11;
      for (const i of [...LM.CHEEK, ...LM.TEMPLE]) {
        const pt = lm[i];
        if (!pt) continue;
        push(pt.x, pt.y, rx, ry, (m.cx - pt.x) * 0.15 * slim, 0);
      }
    }

    // 3) eye size — one radial scale splat per eye. (Per-landmark
    // translation splats sum over the dense eye ring and overshoot
    // into a clamped, alien-eye expansion; a single scale splat
    // expands ring+iris together by a bounded factor.)
    const eyeAmt = p('eyeSize');
    if (eyeAmt > 0.005) {
      for (const center of [m.eyeL, m.eyeR]) {
        const radius = m.w * 0.16;
        push(center.x, center.y, radius, radius * 0.85,
          0, 0, 0.55 * eyeAmt);
      }
    }

    // 4) nose width — narrow the alar wings
    const nose = p('noseWidth');
    if (nose > 0.005) {
      const radius = Math.max(0.012, m.w * 0.065);
      for (const i of LM.NOSE_ALAR) {
        const pt = lm[i];
        if (!pt) continue;
        push(pt.x, pt.y, radius, radius,
          (m.cx - pt.x) * 0.30 * nose, 0);
      }
    }

    // 5) smile — lift and widen the mouth corners
    const smile = p('smile');
    if (smile > 0.005) {
      const radius = m.w * 0.09;
      for (const i of LM.MOUTH_CORNERS) {
        const pt = lm[i];
        if (!pt) continue;
        const outward = Math.sign(pt.x - m.cx) || 1;
        push(pt.x, pt.y, radius, radius * 0.8,
          outward * m.w * 0.045 * smile,
          -m.h * 0.045 * smile);
      }
      for (const i of [50, 280]) {
        const pt = lm[i];
        if (!pt) continue;
        push(pt.x, pt.y, radius, radius, 0, -m.h * 0.014 * smile);
      }
    }

    // 6) forehead ratio — vertical scaling above the brow line
    const forehead = p('forehead');
    if (Math.abs(forehead) > 0.005) {
      const radius = m.w * 0.15;
      for (const i of LM.FOREHEAD) {
        const pt = lm[i];
        if (!pt || pt.y > m.browY - m.h * 0.02) continue;
        push(pt.x, pt.y, radius, m.h * 0.10,
          0, (pt.y - m.browY) * 0.30 * forehead);
      }
    }

    // 7) double chin — lift the soft tissue under the jaw toward the chin line
    const chinAmt = p('doubleChin');
    if (chinAmt > 0.005) {
      // main lift: centre of the under-chin / upper-neck area
      push(m.cx, m.chinY + m.h * 0.105, m.w * 0.34, m.h * 0.155,
        0, -m.h * 0.060 * chinAmt);
      // just below the chin point — a little more than the surrounding tissue
      push(m.cx, m.chinY + m.h * 0.018, m.w * 0.24, m.h * 0.075,
        0, -m.h * 0.026 * chinAmt);
      // lower jaw corners follow slightly, kept narrow so the jaw shape holds
      for (const i of [148, 176, 377, 400, 172, 397]) {
        const pt = lm[i];
        if (!pt) continue;
        push(pt.x, pt.y, m.w * 0.10, m.h * 0.075, 0, -m.h * 0.014 * chinAmt);
      }
      // slight inward squeeze of the neck sides → slimmer under-jaw profile
      for (const side of [-1, 1]) {
        push(m.cx + side * m.w * 0.30, m.chinY + m.h * 0.09, m.w * 0.16, m.h * 0.12,
          -side * m.w * 0.075 * chinAmt, -m.h * 0.008 * chinAmt);
      }
    }

    // 8) face size (radial scale limited to face oval, -50..50)
    const faceSz = clamp((pms.faceSize || 0) / 50, -1, 1);
    if (Math.abs(faceSz) > 0.005) {
      push(m.cx, m.cy + m.h * 0.04, m.w * 0.62, m.h * 0.56, 0, 0, faceSz * 0.14);
    }

    // 9) cheekbone contour (-50..50: positive slims, negative widens)
    const cheekAmt = clamp((pms.cheekbone || 0) / 50, -1, 1);
    if (Math.abs(cheekAmt) > 0.005) {
      const rx = m.w * 0.14;
      const ry = m.h * 0.10;
      for (const i of [234, 454, 123, 352, 50, 280]) {
        const pt = lm[i];
        if (!pt) continue;
        push(pt.x, pt.y, rx, ry, (m.cx - pt.x) * 0.12 * cheekAmt, 0);
      }
    }

    // 10) temple contour (-50..50: positive fills outward, negative slims inward)
    const templeAmt = clamp((pms.temple || 0) / 50, -1, 1);
    if (Math.abs(templeAmt) > 0.005) {
      const rx = m.w * 0.12;
      const ry = m.h * 0.10;
      for (const i of [21, 54, 162, 251, 284, 389]) {
        const pt = lm[i];
        if (!pt) continue;
        push(pt.x, pt.y, rx, ry, (pt.x - m.cx) * 0.11 * templeAmt, 0);
      }
    }

    // 11) chin length (-50..50), nose length (-50..50), mouth width (-50..50)
    const chinLen = clamp((pms.chinLength || 0) / 50, -1, 1);
    if (Math.abs(chinLen) > 0.005 && lm[LM.CHIN]) {
      const chin = lm[LM.CHIN];
      push(chin.x, chin.y, m.w * 0.22, m.h * 0.14, 0, m.h * 0.045 * chinLen);
    }
    const noseLen = clamp((pms.noseLength || 0) / 50, -1, 1);
    const noseTip = lm[4] || lm[1];
    if (Math.abs(noseLen) > 0.005 && noseTip) {
      push(noseTip.x, noseTip.y, m.w * 0.14, m.h * 0.11, 0, m.h * 0.035 * noseLen);
    }
    const mouthW = clamp((pms.mouthWidth || 0) / 50, -1, 1);
    if (Math.abs(mouthW) > 0.005) {
      const rad = m.w * 0.10;
      for (const i of LM.MOUTH_CORNERS) {
        const pt = lm[i];
        if (!pt) continue;
        const s = pt.x >= m.cx ? 1 : -1;
        push(pt.x, pt.y, rad, rad * 0.8, s * m.w * 0.055 * mouthW, 0);
      }
    }

    // 12) bilateral face symmetry (0..100: pulls left/right contour pairs toward mirror midpoint)
    const symAmt = p('faceSymmetry');
    if (symAmt > 0.005) {
      const pairs = [
        [234, 454], [93, 323], [132, 361], [58, 288],
        [172, 397], [136, 365], [150, 379], [61, 291],
      ];
      const rx = m.w * 0.14;
      const ry = m.h * 0.10;
      for (const [li, ri] of pairs) {
        const pl = lm[li];
        const pr = lm[ri];
        if (!pl || !pr) continue;
        const avgDx = (Math.abs(pl.x - m.cx) + Math.abs(pr.x - m.cx)) * 0.5;
        const avgY = (pl.y + pr.y) * 0.5;
        const sL = pl.x <= m.cx ? -1 : 1;
        const sR = pr.x >= m.cx ? 1 : -1;
        const targetLx = m.cx + sL * avgDx;
        const targetRx = m.cx + sR * avgDx;
        push(pl.x, pl.y, rx, ry, (targetLx - pl.x) * 0.65 * symAmt, (avgY - pl.y) * 0.55 * symAmt);
        push(pr.x, pr.y, rx, ry, (targetRx - pr.x) * 0.65 * symAmt, (avgY - pr.y) * 0.55 * symAmt);
      }
    }

    // 13) eye symmetry (0..100: gently enlarges smaller eye opening to match larger eye)
    const eyeSym = p('eyeSymmetry');
    if (eyeSym > 0.005 && lm[159] && lm[145] && lm[386] && lm[374]) {
      const lH = dist(lm[159], lm[145]);
      const rH = dist(lm[386], lm[374]);
      const maxH = Math.max(lH, rH);
      if (maxH > 1e-4) {
        const diffRatio = Math.abs(lH - rH) / maxH;
        if (diffRatio > 0.02) {
          const smallerCenter = lH < rH ? m.eyeL : m.eyeR;
          const boost = Math.min(0.32, diffRatio * 0.85) * eyeSym;
          push(smallerCenter.x, smallerCenter.y, m.w * 0.15, m.w * 0.13, 0, 0, boost);
        }
      }
    }

    // 14) hair reshape: top crown volume (0..100), side volume (-50..50), hairline (-50..50)
    const topVol = p('hairTopVolume');
    if (topVol > 0.005 && lm[10]) {
      const crownY = Math.max(0.02, lm[10].y - m.h * 0.22);
      push(m.cx, crownY, m.w * 0.65, m.h * 0.28, 0, -m.h * 0.12 * topVol);
      push(m.cx - m.w * 0.34, crownY + m.h * 0.08, m.w * 0.36, m.h * 0.22, -m.w * 0.04 * topVol, -m.h * 0.08 * topVol);
      push(m.cx + m.w * 0.34, crownY + m.h * 0.08, m.w * 0.36, m.h * 0.22,  m.w * 0.04 * topVol, -m.h * 0.08 * topVol);
    }
    const sideVol = clamp((pms.hairSideVolume || 0) / 50, -1, 1);
    if (Math.abs(sideVol) > 0.005) {
      const sy = m.browY + m.h * 0.05;
      push(m.cx - m.w * 0.64, sy, m.w * 0.34, m.h * 0.44, -m.w * 0.09 * sideVol, 0);
      push(m.cx + m.w * 0.64, sy, m.w * 0.34, m.h * 0.44,  m.w * 0.09 * sideVol, 0);
    }
    const hairlineAmt = clamp((pms.hairline || 0) / 50, -1, 1);
    if (Math.abs(hairlineAmt) > 0.005 && lm[10]) {
      push(m.cx, lm[10].y - m.h * 0.02, m.w * 0.46, m.h * 0.16, 0, m.h * 0.075 * hairlineAmt);
    }
  }
  return splats;
}

/** Sum of gaussian splats at a sample point (normalized units). */
export function sampleDisplacement(splats, x, y, maxShift = 0.05) {
  let dx = 0;
  let dy = 0;
  for (let i = 0; i < splats.length; i++) {
    const s = splats[i];
    const nx = (x - s.x) / s.rx;
    const ny = (y - s.y) / s.ry;
    const d2 = nx * nx + ny * ny;
    if (d2 > 9) continue;
    const w = Math.exp(-1.6 * d2);
    if (s.scale) {
      // radial scale around (x, y): parts away from the centre move outward
      dx += (x - s.x) * s.scale * w;
      dy += (y - s.y) * s.scale * w;
      continue;
    }
    dx += s.dx * w;
    dy += s.dy * w;
  }
  return [clamp(dx, -maxShift, maxShift), clamp(dy, -maxShift, maxShift)];
}

function smoothstep(edge0, edge1, x) {
  const t = clamp((x - edge0) / (edge1 - edge0), 0, 1);
  return t * t * (3 - 2 * t);
}

/**
 * Build a grid mesh covering the image (+ margin) with landmark displacement
 * applied. Returns clip-space positions (x right, y up) and uv coordinates.
 */
export function buildWarpMesh(splats = [], { cols = 72, rows = 72, margin = 0.02 } = {}) {
  const c = Math.max(2, Math.floor(cols));
  const r = Math.max(2, Math.floor(rows));
  const vw = c + 1;
  const vh = r + 1;
  const positions = new Float32Array(vw * vh * 2);
  const uvs = new Float32Array(vw * vh * 2);
  const span = 1 + margin * 2;
  const fadeW = 0.015;

  for (let j = 0; j < vh; j++) {
    const v = -margin + (span * j) / r;
    for (let i = 0; i < vw; i++) {
      const u = -margin + (span * i) / c;
      let dx = 0;
      let dy = 0;
      const inImage = u > 0 && u < 1 && v > 0 && v < 1;
      if (splats.length && inImage) {
        const [sx, sy] = sampleDisplacement(splats, u, v);
        const fade = smoothstep(0, fadeW, u) * smoothstep(0, fadeW, 1 - u)
          * smoothstep(0, fadeW, v) * smoothstep(0, fadeW, 1 - v);
        dx = sx * fade;
        dy = sy * fade;
      }
      // Clip-space Y is flipped against texture V: the warp target is sampled
      // again in texture space, so image row 0 must land on texel row 0.
      const idx = (j * vw + i) * 2;
      positions[idx] = (u + dx) * 2 - 1;
      positions[idx + 1] = (v + dy) * 2 - 1;
      uvs[idx] = u;
      uvs[idx + 1] = v;
    }
  }

  const indices = new Uint16Array(c * r * 6);
  let k = 0;
  for (let j = 0; j < r; j++) {
    for (let i = 0; i < c; i++) {
      const a = j * vw + i;
      const b = a + 1;
      const d = a + vw;
      const e = d + 1;
      indices[k++] = a; indices[k++] = d; indices[k++] = b;
      indices[k++] = b; indices[k++] = d; indices[k++] = e;
    }
  }
  return { positions, uvs, indices, vertexCount: vw * vh, triangleCount: c * r * 2, cols: c, rows: r };
}

/** Max |displacement| of a mesh vs. the identity grid (useful for tests/UI). */
export function meshDisplacement(mesh) {
  let max = 0;
  let sum = 0;
  for (let i = 0; i < mesh.positions.length; i += 2) {
    const x = mesh.positions[i] / 2 + 0.5;
    const y = mesh.positions[i + 1] / 2 + 0.5;
    const u = mesh.uvs[i];
    const v = mesh.uvs[i + 1];
    const d = Math.hypot(x - u, y - v);
    if (d > max) max = d;
    sum += d;
  }
  return { max, mean: sum / (mesh.positions.length / 2) };
}
