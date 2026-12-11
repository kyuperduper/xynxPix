import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { MAX_FACES, buildFaceUniforms, buildUniforms } from '../../web/js/gl/renderer.js';
import { PASS_SPOTLESS_FRAG, PASS_RETOUCH_FRAG, PASS_BLEND_FRAG, PASS_FINAL_FRAG } from '../../web/js/gl/shaders.js';
import { FACE_INDEX_STEPS } from '../../web/js/face/masks.js';
import {
  CROP_ASPECTS, defaultCrop, isCropIdentity, autoEyeLevelAngle, applyCenteredAspect, autoFramePortrait,
} from '../../web/js/core/crop_transform.js';
import {
  AILAB_SCENES, AILAB_CATEGORIES, EditableCutoutMask, matchColorLook,
} from '../../web/js/core/ailab_compositor.js';

test('32-face WebGL2 engine parity: MAX_FACES=32, step=7, uFace*[32], 8-band HSL & bg replace', () => {
  assert.equal(MAX_FACES, 32);
  assert.equal(FACE_INDEX_STEPS, 7);
  assert.match(PASS_SPOTLESS_FRAG, /uFaceC\[32\]/);
  assert.match(PASS_RETOUCH_FRAG, /uFaceA\[32\]/);
  assert.match(PASS_BLEND_FRAG, /uFaceB\[32\]/);
  assert.match(PASS_FINAL_FRAG, /uHslBand\[8\]/);
  assert.match(PASS_FINAL_FRAG, /uBgReplaceMode/);

  const list = Array.from({ length: 32 }, (_, i) => ({ skinSmooth: i * 3 }));
  const fu = buildFaceUniforms(list);
  assert.equal(fu.a.length, 32 * 4);
  assert.ok(Math.abs(fu.a[31 * 4] - 0.93) < 1e-4);

  const gu = buildUniforms({ hsl_2_s: 40, hsl_5_l: -25, bgReplaceMode: 2 });
  assert.equal(gu.hslBand.length, 24);
  assert.ok(Math.abs(gu.hslBand[2 * 3 + 1] - 0.4) < 1e-5);
  assert.ok(Math.abs(gu.hslBand[5 * 3 + 2] + 0.25) < 1e-5);
  assert.equal(gu.bgReplaceMode, 2);
});

test('CropTransform computes aspect crop, eye-level angle, and portrait auto-framing', () => {
  assert.ok(CROP_ASPECTS.length >= 8);
  assert.equal(isCropIdentity(defaultCrop()), true);
  const sq = applyCenteredAspect(defaultCrop(), '1:1', 1600, 1000);
  assert.ok(Math.abs(sq.w - 1000 / 1600) < 1e-5 && sq.h === 1);
  assert.equal(isCropIdentity(sq), false);

  const fixture = JSON.parse(readFileSync(new URL('../fixtures/landmarks_portrait.json', import.meta.url), 'utf8'));
  const lm = Array.isArray(fixture) ? fixture : fixture.landmarks;
  const deg = autoEyeLevelAngle([lm], 1000, 1200);
  assert.ok(deg >= -15 && deg <= 15);
  const framed = autoFramePortrait({ ...defaultCrop(), aspect: 'passport' }, [lm], 1000, 1200, true);
  assert.ok(framed.w > 0.2 && framed.h > 0.2 && framed.x >= 0 && framed.y >= 0);
});

test('AI Lab compositor: 20 unique scenes, island cleanup, brush paint/erase & Color Look Transfer', () => {
  assert.ok(AILAB_SCENES.length >= 20);
  assert.equal(new Set(AILAB_SCENES.map((s) => s.id)).size, AILAB_SCENES.length);
  assert.ok(AILAB_CATEGORIES.includes('스튜디오') && AILAB_CATEGORIES.includes('웨딩'));

  // Segmentation with one central subject + one detached tiny corner speck
  const sw = 64, sh = 64;
  const person = new Float32Array(sw * sh);
  for (let y = 16; y < 48; y++) for (let x = 20; x < 44; x++) person[y * sw + x] = 1.0;
  person[2 * sw + 60] = 1.0; // tiny detached speck
  const mask = new EditableCutoutMask({ width: sw, height: sh, person }, '피사체만', 64);
  assert.ok(mask.sample(0.5, 0.5) > 0.8, 'main subject kept');
  assert.ok(mask.sample(60 / 64, 2 / 64) < 0.05, 'detached speck removed by island filter');

  mask.paint(0.5, 0.5, 0.2, 0.8, true);
  assert.ok(mask.sample(0.5, 0.5) < 0.3, 'brush erase lowers alpha');
  mask.paint(0.5, 0.5, 0.2, 0.8, false);
  assert.ok(mask.sample(0.5, 0.5) > 0.7, 'brush restore raises alpha');

  const cool = new Uint8Array(32 * 32 * 4);
  const warm = new Uint8Array(32 * 32 * 4);
  for (let i = 0; i < 32 * 32; i++) {
    cool[i * 4] = 75; cool[i * 4 + 1] = 95; cool[i * 4 + 2] = 145; cool[i * 4 + 3] = 255;
    warm[i * 4] = 235; warm[i * 4 + 1] = 195; warm[i * 4 + 2] = 140; warm[i * 4 + 3] = 255;
  }
  const matched = matchColorLook(cool, warm, 1.0);
  assert.ok(matched.exposure > 10 && matched.temperature > 15);
});
