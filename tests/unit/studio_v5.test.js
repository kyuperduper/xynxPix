import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  BLEND_MODES, layerBlend, retouchFoggy, skinDB, greaseSuppress, hlFreqRetouch,
} from '../../web/js/core/retouch.js';
import { buildWarpSplats } from '../../web/js/core/warp.js';
import {
  calCutSize, pyramidInpaintSpots, detectAutoBlemishMask,
} from '../../web/js/core/pyramid_inpaint.js';
import { buildMaskShapes } from '../../web/js/core/mask_shapes.js';
import { buildFaceUniforms, buildUniforms } from '../../web/js/gl/renderer.js';
import {
  MESH_FRAG, PASS_SPOTLESS_FRAG, PASS_RETOUCH_FRAG, PASS_BLEND_FRAG, PASS_FINAL_FRAG,
} from '../../web/js/gl/shaders.js';
import { normalizeParams, FACE_KEYS, GLOBAL_KEYS } from '../../web/js/core/adjustments.js';

const near = (a, b, eps = 1e-4) => Math.abs(a - b) <= eps;

test('LayerBlend 5 modes match exact reference math and respect alpha/mask', () => {
  const base = [0.5, 0.4, 0.8];
  const top = [0.6, 0.2, 0.5];
  assert.deepEqual(layerBlend(BLEND_MODES.MULTIPLY, base, top, 0), base);
  assert.deepEqual(layerBlend(BLEND_MODES.NORMAL, base, top, 1, 0), base);

  const n = layerBlend(BLEND_MODES.NORMAL, base, top, 1);
  assert.ok(near(n[0], 0.6) && near(n[1], 0.2) && near(n[2], 0.5));

  const m = layerBlend(BLEND_MODES.MULTIPLY, base, top, 1);
  assert.ok(near(m[0], 0.3) && near(m[1], 0.08) && near(m[2], 0.4));

  const s = layerBlend(BLEND_MODES.SCREEN, base, top, 1);
  assert.ok(near(s[0], 0.8) && near(s[1], 0.52) && near(s[2], 0.9));

  const d = layerBlend(BLEND_MODES.DARKEN, base, top, 1);
  assert.ok(near(d[0], 0.5) && near(d[1], 0.2) && near(d[2], 0.5));

  const l = layerBlend(BLEND_MODES.LIGHTEN, base, top, 1);
  assert.ok(near(l[0], 0.6) && near(l[1], 0.4) && near(l[2], 0.8));
});

test('RetouchFoggy smooths toward blur and lifts G-channel high-pass micro-texture', () => {
  const src = [0.74, 0.56, 0.46];
  const blur = [0.70, 0.54, 0.44];
  assert.deepEqual(retouchFoggy(src, blur, { skinMask: 1, degree: 0 }), src);
  const smooth = retouchFoggy(src, blur, { skinMask: 1, degree: 0.8, sharpAlpha: 0 });
  assert.ok(smooth[0] < src[0] && smooth[0] >= blur[0]);
  const sharp = retouchFoggy(src, blur, { skinMask: 1, degree: 0.8, sharpAlpha: 0.8 });
  assert.ok(sharp[1] > smooth[1]);
});

test('SkinDB lifts dark low-freq blotches and Grease suppresses specular highlights', () => {
  const db = skinDB([0.55, 0.42, 0.35], [0.52, 0.40, 0.33], [0.66, 0.52, 0.44], { skinMask: 1, degree: 0.8 });
  assert.ok(db[0] > 0.55 && db[1] > 0.42);

  const shiny = [0.95, 0.93, 0.91];
  const matte = greaseSuppress(shiny, [0.72, 0.55, 0.46], { skinMask: 1, degree: 0.9 });
  assert.ok(matte[0] < shiny[0] - 0.08);
});

test('PyramidInpainter restores dark blemish spot and leaves outside pixels untouched', () => {
  const w = 96, h = 96;
  const rgba = new Uint8ClampedArray(w * h * 4);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = (y * w + x) * 4;
      const dx = x - 48, dy = y - 48;
      if (dx * dx + dy * dy <= 25) {
        rgba[i] = 60; rgba[i + 1] = 30; rgba[i + 2] = 28; rgba[i + 3] = 255;
      } else {
        rgba[i] = 200; rgba[i + 1] = 155; rgba[i + 2] = 130; rgba[i + 3] = 255;
      }
    }
  }
  const healed = pyramidInpaintSpots(rgba, w, h, [{ x: 0.5, y: 0.5, r: 0.08 }], 1.0);
  const ci = (48 * w + 48) * 4;
  assert.ok(healed[ci] > 175 && healed[ci + 1] > 130 && healed[ci + 2] > 110);
  assert.equal(healed[0], 200);
  assert.equal(healed[1], 155);
  assert.equal(healed[2], 130);

  const mask = new Uint8Array(w * h);
  mask[48 * w + 48] = 255;
  const roi = calCutSize(mask, w, h, 20);
  assert.ok(roi && roi.w >= 41 && roi.h >= 41);

  const skinMask = new Uint8ClampedArray(w * h * 4).fill(255);
  const autoMask = detectAutoBlemishMask(rgba, w, h, skinMask, w, 0.8);
  assert.ok(autoMask[48 * w + 48] === 255, 'auto detector marks prominent dark blemish');
});

test('buildMaskShapes builds P3 studio geometry (iris, hairSeam, tZone, stereo guides)', () => {
  const fixture = JSON.parse(readFileSync(new URL('../fixtures/landmarks_portrait.json', import.meta.url), 'utf8'));
  const lm = Array.isArray(fixture) ? fixture : fixture.landmarks;
  const shapes = buildMaskShapes(lm);
  assert.equal(shapes.iris.length, 2);
  assert.ok(shapes.hairSeam.length >= 3);
  assert.equal(shapes.tZone.length, 2);
  assert.ok(shapes.stereoHighlight.length >= 2);
  assert.ok(shapes.stereoShadow.length >= 2);
});

test('WebGL2 multi-pass shaders and A..H uniforms carry all P0-5/P1-6/P3 controls', () => {
  assert.match(MESH_FRAG, /texture\(uTex,\s*vUv\)/);
  assert.match(PASS_SPOTLESS_FRAG, /applyLayerBlend/);
  assert.match(PASS_RETOUCH_FRAG, /FOGGY_SHARP_FAC/);
  assert.match(PASS_BLEND_FRAG, /uStereo/);
  assert.match(PASS_FINAL_FRAG, /uLensBlur/);
  assert.match(PASS_FINAL_FRAG, /uGlow/);

  const p = normalizeParams({
    foggySmooth: 50, skinDB: 40, greaseRemove: 60,
    faceStereo: 45, eyeWhiten: 55, irisEnhance: 65, teethRefine: 35,
    hairGloss: 50, hairSeam: 30, neckRefine: 40, makeupBlendMode: 2,
    lensBlur: 70, glow: 30, bodySkinSmooth: 45, studioBlendMode: 2,
  });
  for (const k of ['foggySmooth', 'skinDB', 'greaseRemove', 'faceStereo', 'eyeWhiten', 'irisEnhance', 'teethRefine', 'hairGloss', 'hairSeam', 'neckRefine']) {
    assert.ok(FACE_KEYS.includes(k), `${k} should be per-face`);
  }
  for (const k of ['lensBlur', 'glow', 'bodySkinSmooth', 'studioBlendMode']) {
    assert.ok(GLOBAL_KEYS.includes(k), `${k} should be photo-wide`);
  }
  const fu = buildFaceUniforms([p]);
  assert.ok(near(fu.d[1], 0.5));
  assert.ok(near(fu.d[2], 0.4));
  assert.ok(near(fu.d[3], 0.6));
  assert.ok(near(fu.g[0], 0.45));
  assert.ok(near(fu.g[1], 0.55));
  assert.ok(near(fu.g[2], 0.65));
  assert.ok(near(fu.g[3], 0.35));
  assert.ok(near(fu.h[0], 0.5));
  assert.ok(near(fu.h[1], 0.3));
  assert.ok(near(fu.h[2], 0.4));
  assert.equal(fu.h[3], 2);

  const gu = buildUniforms(p);
  assert.ok(near(gu.lensBlur, 0.7));
  assert.ok(near(gu.glow, 0.3));
  assert.ok(near(gu.bodySkinSmooth, 0.45));
  assert.equal(gu.studioBlendMode, 2);
});

test('calibrated FreqSep smooths pores at low skinSmooth and Grease handles studio specular', () => {
  // Bright pore above base: calibrated FreqSep should pull closer to newBase, never overshoot src
  const src = [0.76, 0.58, 0.48];
  const base = [0.70, 0.54, 0.44];
  const newBase = [0.70, 0.54, 0.44];
  const out = hlFreqRetouch(src, base, newBase, {
    skinMask: 1, spotlessDegree: 0, retouchDegree: 0.35, highFreqFactor: 0.55,
  });
  assert.ok(out[0] < src[0] && out[0] > newBase[0], `expected pore reduction, got ${out[0]}`);

  // Studio forehead shine (~0.78 luma, low sat) should be gently attenuated by calibrated greaseSuppress
  const studioShine = [0.80, 0.76, 0.72];
  const matte = greaseSuppress(studioShine, [0.68, 0.54, 0.45], { skinMask: 1, degree: 0.5 });
  assert.ok(matte[0] < studioShine[0] - 0.015, `expected studio grease drop, got ${matte[0]}`);
});

test('web parity uniforms (uFaceI, pro grade) and deep facial symmetry/hair warps work', () => {
  assert.match(PASS_RETOUCH_FRAG, /uFaceI/);
  assert.match(PASS_RETOUCH_FRAG, /localDip/);
  assert.match(PASS_BLEND_FRAG, /redEyeAmt/);
  assert.match(PASS_FINAL_FRAG, /uDehaze/);
  assert.match(PASS_FINAL_FRAG, /uVibrance/);

  const p = normalizeParams({
    skinTemp: 25, skinGlow: 40, redEyeRemove: 60,
    whites: 20, blacks: -15, dehaze: 30, vibrance: 40, texture: 25,
    faceSymmetry: 50, cheekbone: 30, hairTopVolume: 40,
  });
  const fu = buildFaceUniforms([p]);
  assert.ok(near(fu.i[0], 0.5));
  assert.ok(near(fu.i[1], 0.4));
  assert.ok(near(fu.i[2], 0.6));

  const gu = buildUniforms(p);
  assert.ok(near(gu.whites, 0.2));
  assert.ok(near(gu.blacks, -0.15));
  assert.ok(near(gu.dehaze, 0.3));
  assert.ok(near(gu.vibrance, 0.4));
  assert.ok(near(gu.textureAmt, 0.25));

  const fixture = JSON.parse(readFileSync(new URL('../fixtures/landmarks_portrait.json', import.meta.url), 'utf8'));
  const lm = Array.isArray(fixture) ? fixture : fixture.landmarks;
  const splats = buildWarpSplats([lm], p);
  assert.ok(splats.length >= 10, `expected deep parity splats, got ${splats.length}`);
});
