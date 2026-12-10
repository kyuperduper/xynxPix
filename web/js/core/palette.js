/**
 * Makeup colour palettes shared by the UI swatches and the GL uniforms.
 * Kept pure (no DOM) so node unit tests can check the shell.
 */

function entry(name, hex) {
  const h = hex.replace('#', '');
  const rgb = [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16) / 255);
  return { name, hex, rgb };
}

/** Lip colours — index order is the stored `lipColor` parameter. */
export const LIP_COLORS = Object.freeze([
  entry('로즈', '#c2566b'),
  entry('코랄', '#e0705a'),
  entry('레드', '#bf2a3c'),
  entry('베리', '#8e2b52'),
  entry('누드', '#c98f7e'),
  entry('플럼', '#6f2f52'),
].map(Object.freeze));

/** Blush tones — index order is the stored `blushTone` parameter. */
export const BLUSH_TONES = Object.freeze([
  entry('피치', '#e8a07f'),
  entry('로즈', '#d97f92'),
  entry('핑크', '#e79bb3'),
  entry('애프리콧', '#e6b183'),
].map(Object.freeze));

/** Studio key-light directions — index order is the stored `studioDir` value. */
export const STUDIO_DIRECTIONS = Object.freeze(['정면', '좌측', '우측']);

/** LayerBlend 5-mode labels for makeup blending (`makeupBlendMode` 0..5). */
export const BLEND_MODE_LABELS = Object.freeze(['자동', 'Normal', 'Multiply', 'Screen', 'Darken', 'Lighten']);

/** Studio light blend mode labels (`studioBlendMode` 0..2). */
export const STUDIO_BLEND_LABELS = Object.freeze(['Screen', 'Normal', 'Lighten']);

export function lipColor(index) {
  const i = Math.max(0, Math.min(LIP_COLORS.length - 1, Math.round(Number(index) || 0)));
  return LIP_COLORS[i];
}

export function blushTone(index) {
  const i = Math.max(0, Math.min(BLUSH_TONES.length - 1, Math.round(Number(index) || 0)));
  return BLUSH_TONES[i];
}

export function studioDirection(index) {
  const i = Math.max(0, Math.min(STUDIO_DIRECTIONS.length - 1, Math.round(Number(index) || 0)));
  return STUDIO_DIRECTIONS[i];
}

/** Flat vec3 array for `gl.uniform3fv` (lip palette). */
export function paletteFloat32(list) {
  const out = new Float32Array(list.length * 3);
  list.forEach((c, i) => {
    out[i * 3] = c.rgb[0];
    out[i * 3 + 1] = c.rgb[1];
    out[i * 3 + 2] = c.rgb[2];
  });
  return out;
}
