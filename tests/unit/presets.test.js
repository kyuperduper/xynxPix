import test from 'node:test';
import assert from 'node:assert/strict';
import {
  PRESETS, PRESET_IDS, getPreset, resolvePreset, autoParams, presetsFor, presetKeys,
} from '../../web/js/core/presets.js';
import { PARAM_KEYS, DEFAULT_PARAMS, FACE_KEYS, isNeutral } from '../../web/js/core/adjustments.js';

test('24+ studio presets with unique ids and swatches', () => {
  assert.ok(PRESETS.length >= 24);
  assert.equal(new Set(PRESET_IDS).size, PRESETS.length);
  for (const p of PRESETS) {
    assert.ok(p.name.length > 1);
    assert.ok(/^#[0-9a-f]{6}$/i.test(p.swatch[0]));
    assert.ok(/^#[0-9a-f]{6}$/i.test(p.swatch[1]));
    for (const key of Object.keys(p.params)) {
      assert.ok(PARAM_KEYS.includes(key), `${p.id} has unknown key ${key}`);
    }
  }
  assert.ok(PRESET_IDS.includes('auto'));
});

test('every non-auto preset resolves to a full, in-range parameter set', () => {
  for (const preset of PRESETS.filter((p) => !p.auto)) {
    const params = resolvePreset(preset, { hasFace: true });
    assert.deepEqual(Object.keys(params).sort(), PARAM_KEYS.slice().sort());
    for (const key of PARAM_KEYS) {
      assert.ok(params[key] >= -100 && params[key] <= 100, `${preset.id}.${key}`);
    }
    const changed = presetKeys(preset).length;
    assert.ok(changed >= 3, `${preset.id} should change something`);
  }
});

test('black & white preset removes saturation', () => {
  const bw = resolvePreset('bw_portrait', { hasFace: true });
  assert.equal(bw.saturation, -100);
  assert.ok(bw.grain > 0);
});

test('portrait presets carry face retouch, grade-only presets do not', () => {
  const studio = resolvePreset('studio_clean', { hasFace: true });
  assert.ok(studio.skinSmooth > 0 && studio.eyeClarity > 0 && studio.teethWhite > 0);
  const film = resolvePreset('film_mood', { hasFace: true });
  assert.equal(film.skinSmooth > 0, true);
  assert.equal(film.grain, 36);
});

test('without a face, face parameters are stripped but grade survives', () => {
  for (const preset of presetsFor(false)) {
    const params = resolvePreset(preset, { hasFace: false });
    for (const key of FACE_KEYS) {
      assert.equal(params[key], DEFAULT_PARAMS[key], `${preset.id}.${key} should be neutral`);
    }
  }
  assert.deepEqual(presetsFor(false).map((p) => p.id), ['film_mood', 'bw_portrait', 'auto']);
  assert.equal(presetsFor(true).length, PRESETS.length);
});

test('one-click auto reacts to image statistics', () => {
  const dark = autoParams({ meanLuma: 0.24, p05: 0.02, p95: 0.55, clipHigh: 0, clipLow: 0.08, saturation: 0.12 }, true);
  const bright = autoParams({ meanLuma: 0.78, p05: 0.3, p95: 1.0, clipHigh: 0.15, clipLow: 0, saturation: 0.12 }, true);
  assert.ok(dark.exposure > 15, `dark exposure ${dark.exposure}`);
  assert.ok(bright.exposure < 0, `bright exposure ${bright.exposure}`);
  assert.ok(bright.highlights < 0, 'bright image should pull highlights down');
  assert.ok(dark.shadows > 0, 'dark image should lift shadows');
  assert.ok(dark.skinSmooth > 0 && dark.jawline > 0);
  const flat = autoParams({ meanLuma: 0.5, p05: 0.48, p95: 0.52 }, true);
  assert.ok(flat.contrast > 0, 'low-contrast image should gain contrast');
  const noFace = autoParams({ meanLuma: 0.5, p05: 0.1, p95: 0.9 }, false);
  for (const key of FACE_KEYS) assert.equal(noFace[key], DEFAULT_PARAMS[key]);
});

test('auto with no statistics still returns a valid neutral-ish set', () => {
  const params = autoParams({}, false);
  assert.deepEqual(Object.keys(params).sort(), PARAM_KEYS.slice().sort());
  assert.ok(Math.abs(params.exposure) <= 30);
  assert.ok(!isNeutral(params), 'auto always applies something');
});

test('unknown preset falls back to defaults', () => {
  assert.ok(isNeutral(resolvePreset('nope')));
  assert.equal(getPreset('nope'), null);
});
