/**
 * Adjustment parameter schema + (de)serialization.
 * Pure module — imported by the UI and by node unit tests.
 *
 * Sliders are grouped into panel tabs. Each slider declares which AI signal it
 * needs (`needs`: face / pose / matte) so the UI can disable it safely when a
 * photo has no face, no pose or no background matte.
 */
import {
  LIP_COLORS, BLUSH_TONES, STUDIO_DIRECTIONS, BLEND_MODE_LABELS, STUDIO_BLEND_LABELS,
} from './palette.js';

export const SCHEMA_VERSION = 2;
export const SERIAL_PREFIX = 'PXF1:';

const choice = (key, label, labels, needs = 'face') => ({
  key,
  label,
  min: 0,
  max: Math.max(0, labels.length - 1),
  def: 0,
  step: 1,
  kind: 'choice',
  needs,
  choices: labels.map((name, i) => ({ value: i, label: name })),
});

/** Slider metadata: drives the UI panel, clamping and defaults. */
export const SLIDER_GROUPS = [
  {
    id: 'shape',
    tab: 'face',
    title: '얼굴형',
    hint: '랜드마크 메시 워프로 형태만 조정합니다',
    sliders: [
      { key: 'faceSymmetry', label: '얼굴 대칭', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'eyeSymmetry', label: '눈 대칭', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'faceSize', label: '얼굴 크기', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'jawline', label: '턱선 (V라인)', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'faceWidth', label: '얼굴 폭·광대', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'cheekbone', label: '광대 축소/확대', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'temple', label: '관자놀이 채움', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'chinLength', label: '턱끝 길이', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'eyeSize', label: '눈 크기', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'noseWidth', label: '코 폭', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'noseLength', label: '코 길이', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'mouthWidth', label: '입 너비', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'smile', label: '입꼬리 미소', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'forehead', label: '이마 비율', min: -100, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'doubleChin', label: '이중턱 정리', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
    ],
  },
  {
    id: 'skin',
    tab: 'face',
    title: '피부',
    hint: '자동 피부 마스크 안에서만 적용됩니다',
    sliders: [
      { key: 'skinSmooth', label: '피부 매끈함', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'skinTexture', label: '질감 유지', min: 0, max: 100, def: 55, needs: 'face' },
      { key: 'foggySmooth', label: '보송 질감 (Foggy)', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'skinTone', label: '피부 톤 균일화', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'skinTemp', label: '피부 색온도', min: -50, max: 50, def: 0, needs: 'face' },
      { key: 'skinGlow', label: '피부 광채', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'skinDB', label: '음영 균일화 (DB)', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'greaseRemove', label: '유분기 억제', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'redness', label: '홍조 완화', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'darkCircles', label: '다크서클 완화', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'blemishRemove', label: '잡티·스팟 제거', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'pyramidBlemish', label: '피라미드 잡티 복원', min: 0, max: 100, def: 0, needs: 'face' },
    ],
  },
  {
    id: 'wrinkle',
    tab: 'face',
    title: '주름',
    hint: '랜드마크 영역의 깊은 주름 선만 완화하고 피부 결은 남깁니다',
    sliders: [
      { key: 'nasolabial', label: '팔자주름', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'eyeWrinkles', label: '눈가·미간 주름', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'neckWrinkles', label: '목주름', min: 0, max: 100, def: 0, needs: 'face' },
    ],
  },
  {
    id: 'detail',
    tab: 'face',
    title: '눈·입·치아',
    hint: '공막, 홍채, 치아를 자동 마스크로 분리해 정밀 보정합니다',
    sliders: [
      { key: 'eyeBrighten', label: '눈동자 밝기', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'eyeClarity', label: '눈 선명도', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'eyeWhiten', label: '공막 미백', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'irisEnhance', label: '홍채 강조', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'redEyeRemove', label: '적목 제거', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'teethWhite', label: '치아 미백', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'teethRefine', label: '치간 틈 보정', min: 0, max: 100, def: 0, needs: 'face' },
    ],
  },
  {
    id: 'makeup',
    tab: 'face',
    title: '메이크업 · 입체 윤곽',
    hint: 'LayerBlend 5모드로 입술, 볼, 눈꺼풀, 3D 입체 음영을 자연스럽게 합성합니다',
    sliders: [
      choice('makeupBlendMode', '블렌드 모드', BLEND_MODE_LABELS),
      choice('lipColor', '립 컬러', LIP_COLORS.map((c) => c.name)),
      { key: 'lipMakeup', label: '립 메이크업', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'blush', label: '블러셔', min: 0, max: 100, def: 0, needs: 'face' },
      choice('blushTone', '블러셔 톤', BLUSH_TONES.map((c) => c.name)),
      { key: 'eyeMakeup', label: '아이 섀도우', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'lashLine', label: '속눈썹 라인', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'faceStereo', label: '3D 입체 윤곽', min: 0, max: 100, def: 0, needs: 'face' },
    ],
  },
  {
    id: 'hair',
    tab: 'face',
    title: '헤어 · 안경 · 목',
    hint: '잔머리, 모발 윤기, 가르마, 안경 반사, 수평 목주름을 보정합니다',
    sliders: [
      { key: 'hairTopVolume', label: '정수리 볼륨', min: 0, max: 100, def: 0, warp: true, needs: 'face' },
      { key: 'hairSideVolume', label: '옆머리 볼륨', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'hairline', label: '헤어라인', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'strayHair', label: '잔머리 정리', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'hairGloss', label: '모발 윤기', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'hairSeam', label: '가르마 보정', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'glassesGlare', label: '안경 반사 제거', min: 0, max: 100, def: 0, needs: 'face' },
      { key: 'neckRefine', label: '목주름 정밀', min: 0, max: 100, def: 0, needs: 'face' },
    ],
  },
  {
    id: 'bg',
    tab: 'bg',
    title: '배경 분리 · 보케',
    hint: '인물 매트 바깥에 16탭 디스크 보케와 배경 톤 정리를 적용합니다',
    sliders: [
      { key: 'lensBlur', label: '렌즈 보케 (디스크)', min: 0, max: 100, def: 0, needs: 'matte' },
      { key: 'bgBlur', label: '배경 흐림 (보케)', min: 0, max: 100, def: 0, needs: 'matte' },
      { key: 'bgDim', label: '배경 어둡게', min: 0, max: 100, def: 0, needs: 'matte' },
      { key: 'bgClean', label: '배경 톤 정리', min: 0, max: 100, def: 0, needs: 'matte' },
    ],
  },
  {
    id: 'studiolight',
    tab: 'bg',
    title: '스튜디오 조명 · 글로우',
    hint: '인물 매트 안에 키·림 라이트와 하이라이트 글로우를 합성합니다',
    sliders: [
      { key: 'studioLight', label: '조명 강도', min: 0, max: 100, def: 0, needs: 'matte' },
      choice('studioDir', '조명 방향', STUDIO_DIRECTIONS, 'matte'),
      choice('studioBlendMode', '조명 블렌드', STUDIO_BLEND_LABELS, 'matte'),
      { key: 'glow', label: '하이라이트 글로우', min: 0, max: 100, def: 0, needs: 'matte' },
    ],
  },
  {
    id: 'body',
    tab: 'body',
    title: '체형',
    hint: '포즈 랜드마크 메시 워프 · 포즈가 없으면 머리 크기만 얼굴 기준으로 적용합니다',
    sliders: [
      { key: 'headSize', label: '머리 크기', min: -50, max: 50, def: 0, warp: true, needs: 'face' },
      { key: 'shoulderLine', label: '어깨·승모근 라인', min: 0, max: 100, def: 0, warp: true, needs: 'pose' },
      { key: 'waistSlim', label: '허리 슬림', min: 0, max: 100, def: 0, warp: true, needs: 'pose' },
      { key: 'limbSlim', label: '팔·다리 라인', min: 0, max: 100, def: 0, warp: true, needs: 'pose' },
    ],
  },
  {
    id: 'clothes',
    tab: 'body',
    title: '바디 피부 · 의상',
    hint: '손과 바디 피부톤을 균일화하고 의상 주름 그림자만 완화합니다',
    sliders: [
      { key: 'bodySkinSmooth', label: '손·바디 피부', min: 0, max: 100, def: 0, needs: 'matte' },
      { key: 'clothesSmooth', label: '옷 주름 펴기', min: 0, max: 100, def: 0, needs: 'matte' },
    ],
  },
  {
    id: 'light',
    tab: 'grade',
    title: '빛',
    hint: '전역 톤 커브',
    sliders: [
      { key: 'exposure', label: '노출', min: -100, max: 100, def: 0 },
      { key: 'contrast', label: '대비', min: -100, max: 100, def: 0 },
      { key: 'highlights', label: '하이라이트', min: -100, max: 100, def: 0 },
      { key: 'shadows', label: '섀도우', min: -100, max: 100, def: 0 },
      { key: 'whites', label: '흰색 계열', min: -100, max: 100, def: 0 },
      { key: 'blacks', label: '검정 계열', min: -100, max: 100, def: 0 },
    ],
  },
  {
    id: 'color',
    tab: 'grade',
    title: '색',
    hint: '화이트밸런스와 채도',
    sliders: [
      { key: 'temperature', label: '색온도', min: -100, max: 100, def: 0 },
      { key: 'tint', label: '틴트', min: -100, max: 100, def: 0 },
      { key: 'vibrance', label: '생동감', min: -100, max: 100, def: 0 },
      { key: 'saturation', label: '채도', min: -100, max: 100, def: 0 },
    ],
  },
  {
    id: 'effects',
    tab: 'grade',
    title: '디테일 · 효과',
    hint: '선명도, 디헤이즈, 비네팅, 필름 그레인',
    sliders: [
      { key: 'texture', label: '텍스처', min: -100, max: 100, def: 0 },
      { key: 'clarity', label: '선명도', min: -100, max: 100, def: 0 },
      { key: 'dehaze', label: '디헤이즈', min: -100, max: 100, def: 0 },
      { key: 'vignette', label: '비네팅', min: 0, max: 100, def: 0 },
      { key: 'grain', label: '필름 그레인', min: 0, max: 100, def: 0 },
    ],
  },
  {
    id: 'hsl',
    tab: 'grade',
    title: 'HSL 컬러 믹서 (8밴드)',
    hint: '8개 색상 대역의 색조, 채도, 휘도를 개별 미세 조정합니다',
    kind: 'hsl',
    sliders: [
      '레드', '오렌지', '옐로우', '그린', '아쿠아', '블루', '퍼플', '마젠타',
    ].flatMap((band, i) => [
      { key: `hsl_${i}_h`, label: `${band} 색조`, min: -100, max: 100, def: 0, hslBand: i, hslAxis: 'h' },
      { key: `hsl_${i}_s`, label: `${band} 채도`, min: -100, max: 100, def: 0, hslBand: i, hslAxis: 's' },
      { key: `hsl_${i}_l`, label: `${band} 휘도`, min: -100, max: 100, def: 0, hslBand: i, hslAxis: 'l' },
    ]),
  },
];

export const ALL_SLIDERS = SLIDER_GROUPS.flatMap((g) => g.sliders.map((s) => ({ ...s, group: g.id, tab: g.tab })));

export const PARAM_KEYS = ALL_SLIDERS.map((s) => s.key);

export const PARAM_META = Object.fromEntries(ALL_SLIDERS.map((s) => [s.key, s]));

/** Panel tabs, in display order. */
export const PANEL_TABS = [
  { id: 'face', label: '인물' },
  { id: 'bg', label: '배경' },
  { id: 'body', label: '체형' },
  { id: 'grade', label: '색감' },
  { id: 'presets', label: '프리셋' },
];

/** Photo-wide tone keys (kept as a stable list for presets/compat). */
export const GRADE_KEYS = ['exposure', 'contrast', 'highlights', 'shadows', 'temperature',
  'tint', 'saturation', 'clarity', 'vignette', 'grain'];

const PHOTO_TABS = new Set(['bg', 'body', 'grade']);

/** Every photo-wide key: tone + background/light + body/clothes. */
export const GLOBAL_KEYS = [
  ...new Set([
    ...GRADE_KEYS,
    ...ALL_SLIDERS.filter((s) => PHOTO_TABS.has(s.tab)).map((s) => s.key),
  ]),
];

export const FACE_KEYS = PARAM_KEYS.filter((k) => !GLOBAL_KEYS.includes(k));

export const WARP_KEYS = ALL_SLIDERS.filter((s) => s.warp).map((s) => s.key);

export const DEFAULT_PARAMS = Object.freeze(
  Object.fromEntries(ALL_SLIDERS.map((s) => [s.key, s.def])),
);

export function defaultParams() {
  return { ...DEFAULT_PARAMS };
}

export function isChoice(key) {
  return PARAM_META[key]?.kind === 'choice';
}

export function clampValue(key, value) {
  const meta = PARAM_META[key];
  const num = Number(value);
  if (!meta || !Number.isFinite(num)) return DEFAULT_PARAMS[key] ?? 0;
  const rounded = meta.kind === 'choice' ? Math.round(num) : num;
  return Math.min(meta.max, Math.max(meta.min, rounded));
}

/** Merge a partial patch into defaults, clamping every value. */
export function normalizeParams(patch = {}) {
  const out = defaultParams();
  for (const key of PARAM_KEYS) {
    if (patch[key] !== undefined) out[key] = clampValue(key, patch[key]);
  }
  return out;
}

/** Face-only subset of a parameter set (per-person retouching values). */
export function pickFaceParams(params = {}) {
  const out = {};
  for (const key of FACE_KEYS) out[key] = clampValue(key, params[key] ?? DEFAULT_PARAMS[key]);
  return out;
}

/** Global (photo-wide) tone subset of a parameter set. */
export function pickGradeParams(params = {}) {
  const out = {};
  for (const key of GRADE_KEYS) out[key] = clampValue(key, params[key] ?? DEFAULT_PARAMS[key]);
  return out;
}

/** Every photo-wide value (tone + background + light + body). */
export function pickGlobalParams(params = {}) {
  const out = {};
  for (const key of GLOBAL_KEYS) out[key] = clampValue(key, params[key] ?? DEFAULT_PARAMS[key]);
  return out;
}

/** Merge global grade values with one person's face values into a full set. */
export function mergeFaceParams(base = {}, face = {}) {
  const out = normalizeParams(base);
  for (const key of FACE_KEYS) {
    if (face[key] !== undefined) out[key] = clampValue(key, face[key]);
  }
  return out;
}

export function isDefault(params, key) {
  return (params?.[key] ?? DEFAULT_PARAMS[key]) === DEFAULT_PARAMS[key];
}

export function isNeutral(params) {
  return PARAM_KEYS.every((k) => (params?.[k] ?? DEFAULT_PARAMS[k]) === DEFAULT_PARAMS[k]);
}

export function paramsEqual(a, b) {
  return PARAM_KEYS.every((k) => (a?.[k] ?? DEFAULT_PARAMS[k]) === (b?.[k] ?? DEFAULT_PARAMS[k]));
}

/** Count of sliders moved away from their default (used for badges / tests). */
export function changedCount(params) {
  return PARAM_KEYS.filter((k) => (params?.[k] ?? DEFAULT_PARAMS[k]) !== DEFAULT_PARAMS[k]).length;
}

/**
 * Serialize only the non-default values, sorted by key, rounded to 0.1.
 * Used for presets, "copy settings" and localStorage.
 */
export function serializeParams(params) {
  const diff = {};
  for (const key of [...PARAM_KEYS].sort()) {
    const value = clampValue(key, params?.[key] ?? DEFAULT_PARAMS[key]);
    if (value !== DEFAULT_PARAMS[key]) diff[key] = Math.round(value * 10) / 10;
  }
  return SERIAL_PREFIX + JSON.stringify(diff);
}

export function deserializeParams(text) {
  if (typeof text !== 'string' || !text.startsWith(SERIAL_PREFIX)) return defaultParams();
  let parsed;
  try {
    parsed = JSON.parse(text.slice(SERIAL_PREFIX.length));
  } catch {
    return defaultParams();
  }
  if (!parsed || typeof parsed !== 'object') return defaultParams();
  return normalizeParams(parsed);
}

/** Human readable one-liner for a parameter set (used in the report UI / tests). */
export function describeParams(params) {
  const changed = PARAM_KEYS
    .filter((k) => (params?.[k] ?? DEFAULT_PARAMS[k]) !== DEFAULT_PARAMS[k])
    .map((k) => {
      const meta = PARAM_META[k];
      const value = params[k];
      if (meta.kind === 'choice') {
        const label = meta.choices.find((c) => c.value === value)?.label || String(value);
        return `${meta.label} ${label}`;
      }
      return `${meta.label} ${value > DEFAULT_PARAMS[k] ? '+' : ''}${value}`;
    });
  return changed.length ? changed.join(', ') : '변경 없음';
}
