/**
 * Coarse-to-Fine Multi-Scale Pyramid PatchMatch Inpainter (pure ES module).
 *
 * Equivalent JS mirror of Sources/XynxPixPro/PyramidInpainter.swift:
 *   calCutSize → pyramidInit → pyramidFillFirstLayer →
 *   (pyramidPyrUp → pyramidFill: propagation + randomFill + calDist + pyramidInpaint7_7)
 *   → lastLayerRescale (feathered blend back to full RGBA image).
 *
 * Used for both manual spot-healing clicks and automatic large-blemish removal
 * inside the detected skin mask. Pure functions work in Node unit tests without DOM.
 */

const PATCH_RADIUS = 3; // 7x7 patch

function makeRng(seed) {
  let state = (seed >>> 0) || 0x12345678;
  return () => {
    let x = state;
    x ^= (x << 13) >>> 0;
    x ^= (x >>> 17) >>> 0;
    x ^= (x << 5) >>> 0;
    state = x >>> 0;
    return state;
  };
}

function boxBlurFloat(src, w, h, radius) {
  if (!(radius > 0) || w <= 0 || h <= 0) return src;
  const tmp = new Float32Array(w * h);
  const out = new Float32Array(w * h);
  for (let y = 0; y < h; y++) {
    const row = y * w;
    for (let x = 0; x < w; x++) {
      const x0 = Math.max(0, x - radius);
      const x1 = Math.min(w - 1, x + radius);
      let sum = 0;
      for (let k = x0; k <= x1; k++) sum += src[row + k];
      tmp[row + x] = sum / (x1 - x0 + 1);
    }
  }
  for (let y = 0; y < h; y++) {
    const y0 = Math.max(0, y - radius);
    const y1 = Math.min(h - 1, y + radius);
    const inv = 1 / (y1 - y0 + 1);
    for (let x = 0; x < w; x++) {
      let sum = 0;
      for (let k = y0; k <= y1; k++) sum += tmp[k * w + x];
      out[y * w + x] = sum * inv;
    }
  }
  return out;
}

/** Stage 1: tight padded bounding box around masked (>127) pixels. */
export function calCutSize(mask, width, height, padMin = 24) {
  let minX = width, minY = height, maxX = -1, maxY = -1;
  for (let y = 0; y < height; y++) {
    const row = y * width;
    for (let x = 0; x < width; x++) {
      if (mask[row + x] > 127) {
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < minX || maxY < minY) return null;
  const span = Math.max(maxX - minX + 1, maxY - minY + 1);
  const pad = Math.max(padMin, Math.min(96, (span >> 1) + 16));
  const x0 = Math.max(0, minX - pad);
  const y0 = Math.max(0, minY - pad);
  const x1 = Math.min(width - 1, maxX + pad);
  const y1 = Math.min(height - 1, maxY + pad);
  return { x: x0, y: y0, w: x1 - x0 + 1, h: y1 - y0 + 1 };
}

function pyramidInit(base) {
  const levels = [base];
  while (levels.length < 5) {
    const cur = levels[levels.length - 1];
    if (Math.min(cur.w, cur.h) <= 32) break;
    const nw = Math.max(16, (cur.w + 1) >> 1);
    const nh = Math.max(16, (cur.h + 1) >> 1);
    const nRGB = new Float32Array(nw * nh * 3);
    const nMask = new Uint8Array(nw * nh);
    for (let y = 0; y < nh; y++) {
      const sy0 = Math.min(cur.h - 1, y * 2);
      const sy1 = Math.min(cur.h - 1, sy0 + 1);
      for (let x = 0; x < nw; x++) {
        const sx0 = Math.min(cur.w - 1, x * 2);
        const sx1 = Math.min(cur.w - 1, sx0 + 1);
        const idxs = [sy0 * cur.w + sx0, sy0 * cur.w + sx1, sy1 * cur.w + sx0, sy1 * cur.w + sx1];
        let r = 0, g = 0, b = 0, valid = 0, allHole = true;
        for (const idx of idxs) {
          if (cur.mask[idx] === 0) {
            allHole = false;
            r += cur.rgb[idx * 3];
            g += cur.rgb[idx * 3 + 1];
            b += cur.rgb[idx * 3 + 2];
            valid += 1;
          }
        }
        const di = y * nw + x;
        if (valid > 0) {
          nRGB[di * 3] = r / valid;
          nRGB[di * 3 + 1] = g / valid;
          nRGB[di * 3 + 2] = b / valid;
          nMask[di] = 0;
        } else {
          const idx = idxs[0];
          nRGB[di * 3] = cur.rgb[idx * 3];
          nRGB[di * 3 + 1] = cur.rgb[idx * 3 + 1];
          nRGB[di * 3 + 2] = cur.rgb[idx * 3 + 2];
          nMask[di] = allHole ? 1 : 0;
        }
      }
    }
    levels.push({ w: nw, h: nh, rgb: nRGB, mask: nMask });
  }
  return levels;
}

function pyramidFillFirstLayer(lvl) {
  const { w, h } = lvl;
  let known = new Uint8Array(w * h);
  let remaining = 0;
  for (let i = 0; i < w * h; i++) {
    if (lvl.mask[i] === 0) known[i] = 1;
    else remaining += 1;
  }
  const maxPass = Math.max(w, h);
  for (let pass = 0; pass < maxPass && remaining > 0; pass++) {
    const nextKnown = known.slice();
    const nextRGB = lvl.rgb.slice();
    let filled = 0;
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x;
        if (known[i]) continue;
        let r = 0, g = 0, b = 0, cnt = 0;
        for (let dy = -1; dy <= 1; dy++) {
          const ny = y + dy;
          if (ny < 0 || ny >= h) continue;
          for (let dx = -1; dx <= 1; dx++) {
            const nx = x + dx;
            if (nx < 0 || nx >= w) continue;
            const ni = ny * w + nx;
            if (known[ni]) {
              r += lvl.rgb[ni * 3];
              g += lvl.rgb[ni * 3 + 1];
              b += lvl.rgb[ni * 3 + 2];
              cnt += 1;
            }
          }
        }
        if (cnt > 0) {
          nextRGB[i * 3] = r / cnt;
          nextRGB[i * 3 + 1] = g / cnt;
          nextRGB[i * 3 + 2] = b / cnt;
          nextKnown[i] = 1;
          filled += 1;
        }
      }
    }
    lvl.rgb = nextRGB;
    known = nextKnown;
    remaining -= filled;
    if (filled === 0) break;
  }
}

function buildDonorValidMap(lvl) {
  const { w, h, mask } = lvl;
  const r = PATCH_RADIUS;
  const valid = new Uint8Array(w * h);
  const donors = [];
  if (w <= r * 2 || h <= r * 2) return { valid, donors };
  for (let y = r; y < h - r; y++) {
    for (let x = r; x < w - r; x++) {
      let ok = true;
      for (let dy = -r; dy <= r && ok; dy++) {
        const row = (y + dy) * w;
        for (let dx = -r; dx <= r; dx++) {
          if (mask[row + x + dx] !== 0) { ok = false; break; }
        }
      }
      if (ok) {
        const idx = y * w + x;
        valid[idx] = 1;
        donors.push(idx);
      }
    }
  }
  if (donors.length === 0) {
    for (let y = r; y < h - r; y++) {
      for (let x = r; x < w - r; x++) {
        const idx = y * w + x;
        if (mask[idx] === 0) {
          valid[idx] = 1;
          donors.push(idx);
        }
      }
    }
  }
  return { valid, donors };
}

function initRandomNNF(level, rng) {
  const { w, h, mask } = level;
  const nx = new Int32Array(w * h);
  const ny = new Int32Array(w * h);
  const { donors } = buildDonorValidMap(level);
  if (!donors.length) return { nx, ny };
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x;
      if (mask[i] === 0) {
        nx[i] = x; ny[i] = y;
      } else {
        const d = donors[rng() % donors.length];
        nx[i] = d % w; ny[i] = (d / w) | 0;
      }
    }
  }
  return { nx, ny };
}

function pyramidPyrUp(prevLevel, prevX, prevY, curLevel, rng) {
  const cw = curLevel.w, ch = curLevel.h;
  const pw = prevLevel.w, ph = prevLevel.h;
  const { valid: donorValid, donors } = buildDonorValidMap(curLevel);
  const nx = new Int32Array(cw * ch);
  const ny = new Int32Array(cw * ch);
  for (let y = 0; y < ch; y++) {
    const py = Math.min(ph - 1, y >> 1);
    for (let x = 0; x < cw; x++) {
      const px = Math.min(pw - 1, x >> 1);
      const ci = y * cw + x;
      if (curLevel.mask[ci] === 0) {
        nx[ci] = x; ny[ci] = y;
        continue;
      }
      const pi = py * pw + px;
      curLevel.rgb[ci * 3] = prevLevel.rgb[pi * 3];
      curLevel.rgb[ci * 3 + 1] = prevLevel.rgb[pi * 3 + 1];
      curLevel.rgb[ci * 3 + 2] = prevLevel.rgb[pi * 3 + 2];

      const ux = Math.max(PATCH_RADIUS, Math.min(cw - 1 - PATCH_RADIUS, prevX[pi] * 2 + (x & 1)));
      const uy = Math.max(PATCH_RADIUS, Math.min(ch - 1 - PATCH_RADIUS, prevY[pi] * 2 + (y & 1)));
      if (donorValid[uy * cw + ux]) {
        nx[ci] = ux; ny[ci] = uy;
      } else if (donors.length) {
        const d = donors[rng() % donors.length];
        nx[ci] = d % cw; ny[ci] = (d / cw) | 0;
      }
    }
  }
  return { nx, ny };
}

function calDist(lvl, tx, ty, sx, sy) {
  const { w, h, rgb, mask } = lvl;
  const r = PATCH_RADIUS;
  let sum = 0, count = 0;
  for (let dy = -r; dy <= r; dy++) {
    const tty = ty + dy, ssy = sy + dy;
    if (tty < 0 || tty >= h || ssy < 0 || ssy >= h) continue;
    for (let dx = -r; dx <= r; dx++) {
      const ttx = tx + dx, ssx = sx + dx;
      if (ttx < 0 || ttx >= w || ssx < 0 || ssx >= w) continue;
      const ti = (tty * w + ttx) * 3;
      const si = (ssy * w + ssx) * 3;
      const dr = rgb[ti] - rgb[si];
      const dg = rgb[ti + 1] - rgb[si + 1];
      const db = rgb[ti + 2] - rgb[si + 2];
      const weight = mask[tty * w + ttx] === 0 ? 1.5 : 1.0;
      sum += (dr * dr + dg * dg + db * db) * weight;
      count += weight;
    }
  }
  return count > 0 ? sum / count : 1e6;
}

function pyramidInpaint7_7(level, nnfX, nnfY, dist, bx0, by0, bx1, by1) {
  const { w, h, rgb, mask } = level;
  const r = PATCH_RADIUS;
  const accR = new Float32Array(w * h);
  const accG = new Float32Array(w * h);
  const accB = new Float32Array(w * h);
  const accW = new Float32Array(w * h);

  for (let y = by0; y <= by1; y++) {
    for (let x = bx0; x <= bx1; x++) {
      const i = y * w + x;
      if (mask[i] === 0) continue;
      const sx = nnfX[i], sy = nnfY[i];
      const simW = 1 / (0.002 + dist[i] * 8);
      for (let dy = -r; dy <= r; dy++) {
        const ty = y + dy, ssy = sy + dy;
        if (ty < 0 || ty >= h || ssy < 0 || ssy >= h) continue;
        for (let dx = -r; dx <= r; dx++) {
          const tx = x + dx, ssx = sx + dx;
          if (tx < 0 || tx >= w || ssx < 0 || ssx >= w) continue;
          const ti = ty * w + tx;
          if (mask[ti] === 0) continue;
          const si = (ssy * w + ssx) * 3;
          const wTot = simW / (1 + dx * dx + dy * dy);
          accR[ti] += rgb[si] * wTot;
          accG[ti] += rgb[si + 1] * wTot;
          accB[ti] += rgb[si + 2] * wTot;
          accW[ti] += wTot;
        }
      }
    }
  }
  for (let y = by0; y <= by1; y++) {
    for (let x = bx0; x <= bx1; x++) {
      const i = y * w + x;
      if (mask[i] !== 0 && accW[i] > 1e-6) {
        const inv = 1 / accW[i];
        rgb[i * 3] = Math.min(1, Math.max(0, accR[i] * inv));
        rgb[i * 3 + 1] = Math.min(1, Math.max(0, accG[i] * inv));
        rgb[i * 3 + 2] = Math.min(1, Math.max(0, accB[i] * inv));
      }
    }
  }
}

function pyramidFill(level, nnfX, nnfY, iterations, rng) {
  const { w, h, mask } = level;
  const r = PATCH_RADIUS;
  const { valid: donorValid, donors } = buildDonorValidMap(level);
  if (!donors.length || w <= r * 2 || h <= r * 2) return;

  let xMin = w, yMin = h, xMax = -1, yMax = -1;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (mask[y * w + x] !== 0) {
        if (x < xMin) xMin = x;
        if (y < yMin) yMin = y;
        if (x > xMax) xMax = x;
        if (y > yMax) yMax = y;
      }
    }
  }
  if (xMax < xMin) return;
  const bx0 = Math.max(r, xMin - r), by0 = Math.max(r, yMin - r);
  const bx1 = Math.min(w - 1 - r, xMax + r), by1 = Math.min(h - 1 - r, yMax + r);
  if (bx1 < bx0 || by1 < by0) return;

  const dist = new Float32Array(w * h).fill(1e6);
  for (let y = by0; y <= by1; y++) {
    for (let x = bx0; x <= bx1; x++) {
      const i = y * w + x;
      if (mask[i] !== 0) dist[i] = calDist(level, x, y, nnfX[i], nnfY[i]);
    }
  }

  const maxSearch = Math.max(w, h) >> 1;
  for (let iter = 0; iter < iterations; iter++) {
    const rev = (iter & 1) === 1;
    const step = rev ? 1 : -1;
    const yStart = rev ? by1 : by0, yEnd = rev ? by0 - 1 : by1 + 1, yInc = rev ? -1 : 1;
    const xStart = rev ? bx1 : bx0, xEnd = rev ? bx0 - 1 : bx1 + 1, xInc = rev ? -1 : 1;

    for (let y = yStart; y !== yEnd; y += yInc) {
      for (let x = xStart; x !== xEnd; x += xInc) {
        const i = y * w + x;
        if (mask[i] === 0) continue;
        let bestX = nnfX[i], bestY = nnfY[i], bestD = dist[i];

        const nx1 = x + step;
        if (nx1 >= bx0 && nx1 <= bx1) {
          const ni = y * w + nx1;
          const cx = nnfX[ni] - step, cy = nnfY[ni];
          if (cx >= r && cx < w - r && cy >= r && cy < h - r && donorValid[cy * w + cx]) {
            const d = calDist(level, x, y, cx, cy);
            if (d < bestD) { bestD = d; bestX = cx; bestY = cy; }
          }
        }
        const ny1 = y + step;
        if (ny1 >= by0 && ny1 <= by1) {
          const ni = ny1 * w + x;
          const cx = nnfX[ni], cy = nnfY[ni] - step;
          if (cx >= r && cx < w - r && cy >= r && cy < h - r && donorValid[cy * w + cx]) {
            const d = calDist(level, x, y, cx, cy);
            if (d < bestD) { bestD = d; bestX = cx; bestY = cy; }
          }
        }

        for (let rad = maxSearch; rad >= 2; rad >>= 1) {
          const loX = Math.max(r, bestX - rad), hiX = Math.min(w - 1 - r, bestX + rad);
          const loY = Math.max(r, bestY - rad), hiY = Math.min(h - 1 - r, bestY + rad);
          if (hiX >= loX && hiY >= loY) {
            const cx = loX + (rng() % (hiX - loX + 1));
            const cy = loY + (rng() % (hiY - loY + 1));
            if (donorValid[cy * w + cx]) {
              const d = calDist(level, x, y, cx, cy);
              if (d < bestD) { bestD = d; bestX = cx; bestY = cy; }
            }
          }
        }
        nnfX[i] = bestX; nnfY[i] = bestY; dist[i] = bestD;
      }
    }
    pyramidInpaint7_7(level, nnfX, nnfY, dist, bx0, by0, bx1, by1);
  }
}

/** Detect prominent blemishes inside a skin mask RGBA buffer for automatic pyramid healing. */
export function detectAutoBlemishMask(rgba, width, height, skinMaskRGBA, maskSize, sensitivity) {
  const out = new Uint8Array(width * height);
  const sens = Math.max(0, Math.min(1, Number(sensitivity) || 0));
  if (sens <= 0.05 || width <= 16 || height <= 16 || !(maskSize > 0)) return out;

  const scale = Math.min(1, 256 / Math.max(width, height));
  const sw = Math.max(16, Math.round(width * scale));
  const sh = Math.max(16, Math.round(height * scale));
  const lum = new Float32Array(sw * sh);
  const redEx = new Float32Array(sw * sh);
  const skin = new Float32Array(sw * sh);

  for (let y = 0; y < sh; y++) {
    const sy = Math.min(height - 1, Math.floor((y * height) / sh));
    const my = Math.min(maskSize - 1, Math.floor((y * maskSize) / sh));
    for (let x = 0; x < sw; x++) {
      const sx = Math.min(width - 1, Math.floor((x * width) / sw));
      const mx = Math.min(maskSize - 1, Math.floor((x * maskSize) / sw));
      const si = (sy * width + sx) * 4;
      const r = rgba[si] / 255, g = rgba[si + 1] / 255, b = rgba[si + 2] / 255;
      const idx = y * sw + x;
      lum[idx] = 0.2126 * r + 0.7152 * g + 0.0722 * b;
      redEx[idx] = Math.max(0, r - 0.5 * (g + b));
      skin[idx] = skinMaskRGBA[(my * maskSize + mx) * 4] / 255;
    }
  }

  const lumAvg = boxBlurFloat(lum, sw, sh, 4);
  const redAvg = boxBlurFloat(redEx, sw, sh, 4);
  const darkThresh = 0.115 - 0.055 * sens;
  const redThresh = 0.085 - 0.040 * sens;
  const smallMask = new Uint8Array(sw * sh);
  let marked = 0;

  for (let y = 2; y < sh - 2; y++) {
    for (let x = 2; x < sw - 2; x++) {
      const i = y * sw + x;
      if (skin[i] <= 0.65) continue;
      const dDark = lumAvg[i] - lum[i];
      const dRed = redEx[i] - redAvg[i];
      if (dDark > darkThresh || (dRed > redThresh && dDark > darkThresh * 0.35)) {
        const hGrad = Math.abs(lum[i - 2] - lum[i + 2]);
        const vGrad = Math.abs(lum[i - 2 * sw] - lum[i + 2 * sw]);
        if (Math.max(hGrad, vGrad) < 0.14) {
          smallMask[i] = 1;
          marked += 1;
        }
      }
    }
  }
  if (marked === 0 || marked > (sw * sh) / 12) return out;

  const dilated = smallMask.slice();
  for (let y = 1; y < sh - 1; y++) {
    for (let x = 1; x < sw - 1; x++) {
      if (smallMask[y * sw + x]) {
        for (let dy = -1; dy <= 1; dy++) {
          for (let dx = -1; dx <= 1; dx++) dilated[(y + dy) * sw + (x + dx)] = 1;
        }
      }
    }
  }
  for (let y = 0; y < height; y++) {
    const sy = Math.min(sh - 1, Math.floor((y * sh) / height));
    for (let x = 0; x < width; x++) {
      const sx = Math.min(sw - 1, Math.floor((x * sw) / width));
      if (dilated[sy * sw + sx]) out[y * width + x] = 255;
    }
  }
  return out;
}

/** Core Coarse-to-Fine Pyramid PatchMatch Inpainting over a binary mask (>127 = fill). */
export function pyramidInpaint(rgba, width, height, mask, strength = 1.0) {
  const out = new Uint8ClampedArray(rgba);
  const str = Math.max(0, Math.min(1, Number(strength) || 0));
  if (str <= 0.001 || width <= 8 || height <= 8) return out;

  const roi = calCutSize(mask, width, height, 28);
  if (!roi) return out;

  const baseRGB = new Float32Array(roi.w * roi.h * 3);
  const baseMask = new Uint8Array(roi.w * roi.h);
  let validCount = 0;
  for (let y = 0; y < roi.h; y++) {
    const sy = roi.y + y;
    for (let x = 0; x < roi.w; x++) {
      const sx = roi.x + x;
      const si = (sy * width + sx) * 4;
      const di = (y * roi.w + x) * 3;
      baseRGB[di] = rgba[si] / 255;
      baseRGB[di + 1] = rgba[si + 1] / 255;
      baseRGB[di + 2] = rgba[si + 2] / 255;
      const isHole = mask[sy * width + sx] > 127 ? 1 : 0;
      baseMask[y * roi.w + x] = isHole;
      if (!isHole) validCount += 1;
    }
  }
  if (validCount < 64) return out;

  const pyramid = pyramidInit({ w: roi.w, h: roi.h, rgb: baseRGB, mask: baseMask });
  const topIdx = pyramid.length - 1;
  pyramidFillFirstLayer(pyramid[topIdx]);

  const rng = makeRng(0x51a79b23 ^ ((roi.w * 73 + roi.h * 19) >>> 0));
  let nnfX = null, nnfY = null;
  for (let lvl = topIdx; lvl >= 0; lvl--) {
    if (lvl === topIdx) {
      ({ nx: nnfX, ny: nnfY } = initRandomNNF(pyramid[lvl], rng));
    } else {
      ({ nx: nnfX, ny: nnfY } = pyramidPyrUp(pyramid[lvl + 1], nnfX, nnfY, pyramid[lvl], rng));
    }
    const iters = lvl === 0 ? 2 : (lvl === topIdx ? 4 : 3);
    pyramidFill(pyramid[lvl], nnfX, nnfY, iters, rng);
  }

  // Stage 5: lastLayerRescale (feathered blend back into full RGBA)
  const floatMask = new Float32Array(roi.w * roi.h);
  for (let i = 0; i < baseMask.length; i++) floatMask[i] = baseMask[i];
  const fMask = boxBlurFloat(floatMask, roi.w, roi.h, 2);
  const filledRGB = pyramid[0].rgb;

  for (let y = 0; y < roi.h; y++) {
    const sy = roi.y + y;
    for (let x = 0; x < roi.w; x++) {
      const ri = y * roi.w + x;
      const a = Math.min(1, Math.max(0, fMask[ri])) * str;
      if (a <= 0.001) continue;
      const di = (sy * width + (roi.x + x)) * 4;
      for (let c = 0; c < 3; c++) {
        const orig = out[di + c] / 255;
        const fill = filledRGB[ri * 3 + c];
        out[di + c] = Math.min(255, Math.max(0, Math.round((orig + (fill - orig) * a) * 255)));
      }
    }
  }
  return out;
}

/** Inpaint normalized circular spots [{x, y, r}] via multi-scale pyramid PatchMatch. */
export function pyramidInpaintSpots(rgba, width, height, spots, strength = 1.0) {
  if (!spots?.length || width <= 8 || height <= 8 || !(strength > 0.001)) {
    return new Uint8ClampedArray(rgba);
  }
  const mask = new Uint8Array(width * height);
  const refDim = Math.max(width, height);
  let anyMarked = false;
  for (const s of spots) {
    if (!s || !Number.isFinite(s.x) || !Number.isFinite(s.y)) continue;
    const cx = s.x * width;
    const cy = s.y * height;
    const rad = Math.max(3, (Number(s.r ?? s.radius) || 0.015) * refDim);
    const r2 = rad * rad;
    const x0 = Math.max(0, Math.floor(cx - rad));
    const x1 = Math.min(width - 1, Math.ceil(cx + rad));
    const y0 = Math.max(0, Math.floor(cy - rad));
    const y1 = Math.min(height - 1, Math.ceil(cy + rad));
    for (let y = y0; y <= y1; y++) {
      const dy = y - cy;
      for (let x = x0; x <= x1; x++) {
        const dx = x - cx;
        if (dx * dx + dy * dy <= r2) {
          mask[y * width + x] = 255;
          anyMarked = true;
        }
      }
    }
  }
  return anyMarked ? pyramidInpaint(rgba, width, height, mask, strength) : new Uint8ClampedArray(rgba);
}

/** DOM helper: apply automatic pyramid blemish removal onto a source canvas copy. */
export function buildAutoPyramidCanvas(bitmap, skinMaskCanvas, sensitivity) {
  const sens = Math.max(0, Math.min(1, (Number(sensitivity) || 0) / 100));
  if (sens <= 0.05 || !bitmap || !skinMaskCanvas || typeof document === 'undefined') return null;
  const w = bitmap.width, h = bitmap.height;
  const c = document.createElement('canvas');
  c.width = w; c.height = h;
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.drawImage(bitmap, 0, 0);
  const img = ctx.getImageData(0, 0, w, h);
  const mctx = skinMaskCanvas.getContext('2d', { willReadFrequently: true });
  const maskSize = skinMaskCanvas.width;
  const skinData = mctx.getImageData(0, 0, maskSize, maskSize).data;
  const holeMask = detectAutoBlemishMask(img.data, w, h, skinData, maskSize, sens);
  const healed = pyramidInpaint(img.data, w, h, holeMask, sens);
  img.data.set(healed);
  ctx.putImageData(img, 0, 0);
  return c;
}
