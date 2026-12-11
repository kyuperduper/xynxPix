/**
 * XynxPix presets — six Evoto-style looks plus one-click auto.
 * Pure module (unit tested).
 */
import { normalizeParams, DEFAULT_PARAMS, PARAM_KEYS } from './adjustments.js';

const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));

/** Face retouch baseline shared by the portrait presets. */
const PORTRAIT_BASE = {
  skinSmooth: 30,
  skinTexture: 62,
  skinTone: 24,
  redness: 16,
  darkCircles: 14,
  blemishRemove: 14,
  eyeBrighten: 10,
  eyeClarity: 16,
  teethWhite: 12,
  jawline: 7,
  faceWidth: 5,
  eyeSize: 4,
  noseWidth: 3,
  smile: 3,
};

export const PRESETS = [
  {
    id: 'natural',
    name: '내추럴 인물',
    category: '스튜디오',
    desc: '피부결을 살린 기본 인물 보정',
    swatch: ['#e8c9b4', '#8d6b58'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 4, contrast: 6, highlights: -8, shadows: 10, saturation: 4, clarity: 6,
    },
  },
  {
    id: 'fine_art',
    name: 'Fine Art Skin',
    category: '스튜디오',
    desc: '보송한 Foggy 피부 질감, 3D 입체 음영, 부드러운 글로우',
    swatch: ['#f5d7c4', '#6e4e42'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 6, contrast: 6, highlights: -16, shadows: 18, temperature: 6, vibrance: 8, glow: 22, vignette: 14,
      skinSmooth: 52, skinTexture: 50, foggySmooth: 55, skinDB: 45, greaseRemove: 48,
      skinTone: 42, skinGlow: 22, redness: 26, darkCircles: 28, faceStereo: 35,
      eyeWhiten: 26, irisEnhance: 24, lipMakeup: 22, lipColor: 0, blush: 16,
      jawline: 10, faceWidth: 6, eyeSize: 5, smile: 5, faceSymmetry: 18, pyramidBlemish: 30,
    },
  },
  {
    id: 'pba_white_studio',
    name: 'PBA White Studio',
    category: '스튜디오',
    desc: '깨끗한 화이트 스튜디오 톤, 유분기 억제, 투명한 피부',
    swatch: ['#f8fafc', '#9aa5b4'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 12, contrast: 8, highlights: -10, shadows: 22, whites: 18,
      temperature: -3, tint: 2, saturation: -4, clarity: 10, studioLight: 24,
      skinSmooth: 46, skinTexture: 54, foggySmooth: 38, skinDB: 34, greaseRemove: 50,
      skinTone: 44, skinGlow: 18, redness: 28, darkCircles: 30,
      eyeBrighten: 20, eyeClarity: 28, eyeWhiten: 34, irisEnhance: 26, teethWhite: 32,
      jawline: 10, faceWidth: 6, eyeSize: 5, faceSymmetry: 20, pyramidBlemish: 32,
    },
  },
  {
    id: 'studio_clean',
    name: '스튜디오 클린',
    category: '스튜디오',
    desc: '잡지 화보용 깨끗한 피부와 또렷한 눈',
    swatch: ['#f2f4f7', '#484f5c'],
    params: {
      ...PORTRAIT_BASE,
      contrast: 14, highlights: -14, shadows: 14, temperature: 2, saturation: -4, clarity: 14,
      studioLight: 20, lensBlur: 22,
      skinSmooth: 48, skinTexture: 48, foggySmooth: 38, skinDB: 36, greaseRemove: 42,
      skinTone: 46, redness: 28, darkCircles: 28, blemishRemove: 30,
      nasolabial: 14, eyeWrinkles: 12, neckWrinkles: 12, neckRefine: 18,
      eyeBrighten: 18, eyeClarity: 28, eyeWhiten: 30, irisEnhance: 28, teethWhite: 30,
      faceStereo: 24, hairGloss: 22, faceWidth: 8, jawline: 12, eyeSize: 7, pyramidBlemish: 35,
    },
  },
  {
    id: 'studio_90',
    name: 'Studio 90',
    category: '스튜디오',
    desc: '90년대 클래식 스튜디오 대비감, 깊은 섀도우와 선명한 윤곽',
    swatch: ['#c8b7a6', '#25201c'],
    params: {
      ...PORTRAIT_BASE,
      exposure: -4, contrast: 24, highlights: -8, shadows: -10, blacks: -12,
      temperature: 4, saturation: -14, clarity: 18, vignette: 24, grain: 16,
      skinSmooth: 36, skinTexture: 62, skinDB: 38, greaseRemove: 46, faceStereo: 42,
      eyeClarity: 30, irisEnhance: 26, jawline: 10, cheekbone: 12, faceSymmetry: 16, pyramidBlemish: 28,
    },
  },
  {
    id: 'studio_full',
    name: '스튜디오 풀',
    category: '스튜디오',
    desc: '피부·주름·치아·헤어·의상 전체 풀 패키지 스튜디오 보정',
    swatch: ['#f0d4c2', '#2d3548'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 5, contrast: 12, highlights: -12, shadows: 16, vibrance: 10, clarity: 12,
      studioLight: 18, clothesSmooth: 42,
      skinSmooth: 48, skinTexture: 54, foggySmooth: 40, skinDB: 40, greaseRemove: 46,
      skinTone: 42, skinGlow: 18, redness: 26, darkCircles: 34,
      nasolabial: 22, eyeWrinkles: 16, neckRefine: 24,
      eyeBrighten: 20, eyeClarity: 26, eyeWhiten: 30, irisEnhance: 28, teethWhite: 32, teethRefine: 22,
      faceStereo: 28, hairGloss: 26, strayHair: 35,
      jawline: 12, faceWidth: 7, eyeSize: 5, smile: 6, faceSymmetry: 22, hairTopVolume: 18, pyramidBlemish: 40,
    },
  },
  {
    id: 'wedding_soft',
    name: '웨딩 소프트',
    category: '웨딩',
    desc: '부드러운 하이라이트 글로우와 화사한 피부',
    swatch: ['#ffe9dd', '#c9a08a'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 8, contrast: -6, highlights: -18, shadows: 24, temperature: 9, tint: 4,
      saturation: -6, clarity: -4, vignette: 12, grain: 8, glow: 32, lensBlur: 28,
      skinSmooth: 54, skinTexture: 42, foggySmooth: 44, skinTone: 50, skinGlow: 24,
      redness: 32, darkCircles: 32, blemishRemove: 26, nasolabial: 16, eyeWrinkles: 14,
      eyeBrighten: 16, eyeClarity: 18, teethWhite: 28, smile: 10, faceSymmetry: 16,
    },
  },
  {
    id: 'maternity_backlight',
    name: 'Maternity Backlight',
    category: '웨딩',
    desc: '따뜻한 역광 감성 글로우와 부드러운 파스텔 피부',
    swatch: ['#ffe4b5', '#8c5c3e'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 10, contrast: -10, highlights: -22, shadows: 28, whites: 12,
      temperature: 18, tint: 5, vibrance: 12, glow: 42, vignette: 16,
      skinSmooth: 48, skinTexture: 48, foggySmooth: 46, skinTemp: 8, skinGlow: 30,
      darkCircles: 26, redness: 24, hairGloss: 24, smile: 6,
    },
  },
  {
    id: 'newborn_clean',
    name: 'Newborn Clean',
    category: '웨딩',
    desc: '윤곽 변형 없이 홍조·황달만 부드럽게 정돈하는 베이비 톤',
    swatch: ['#fff3eb', '#d4b4a2'],
    params: {
      exposure: 8, contrast: -8, highlights: -12, shadows: 20, temperature: 4, tint: 3, saturation: -8, glow: 18,
      skinSmooth: 22, skinTexture: 72, foggySmooth: 22, skinTone: 36, redness: 42, skinDB: 24, blemishRemove: 18,
    },
  },
  {
    id: 'outdoor_bridal',
    name: '야외 브라이덜',
    category: '웨딩',
    desc: '청량한 야외 웨딩 햇살, 디헤이즈와 생기 있는 보케',
    swatch: ['#d8f0e4', '#6e8c78'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 6, contrast: 6, highlights: -20, shadows: 22, dehaze: 10, temperature: 6,
      vibrance: 16, glow: 20, lensBlur: 26,
      skinSmooth: 44, skinTexture: 54, foggySmooth: 36, greaseRemove: 38,
      darkCircles: 28, eyeWhiten: 26, teethWhite: 28, jawline: 8, smile: 8, faceSymmetry: 16,
    },
  },
  {
    id: 'business_profile',
    name: '취업·비즈니스 프로필',
    category: '증명·프로필',
    desc: '신뢰감 있는 대칭 균형, 정장 주름 정리, 깔끔한 피부',
    swatch: ['#d4e1f4', '#263854'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 5, contrast: 10, highlights: -10, shadows: 16, temperature: -2, clarity: 12,
      clothesSmooth: 48, studioLight: 16,
      skinSmooth: 38, skinTexture: 60, foggySmooth: 26, skinDB: 30, greaseRemove: 50,
      darkCircles: 36, nasolabial: 16, neckRefine: 22,
      eyeClarity: 28, eyeWhiten: 30, irisEnhance: 22, teethWhite: 28,
      glassesGlare: 45, strayHair: 40,
      jawline: 8, doubleChin: 18, faceSymmetry: 28, eyeSymmetry: 25, smile: 6, hairTopVolume: 14, pyramidBlemish: 32,
    },
  },
  {
    id: 'id_passport_clean',
    name: '증명·여권 클린',
    category: '증명·프로필',
    desc: '과한 왜곡 없이 대칭·피부톤·유분기·안경반사만 정밀 정리',
    swatch: ['#e9eff7', '#5a769c'],
    params: {
      exposure: 7, contrast: 8, highlights: -12, shadows: 18, whites: 10, clarity: 10, clothesSmooth: 35,
      skinSmooth: 32, skinTexture: 66, skinDB: 28, greaseRemove: 52, skinTone: 32,
      redness: 24, darkCircles: 34, blemishRemove: 32, eyeClarity: 24, eyeWhiten: 26,
      glassesGlare: 60, strayHair: 45, neckRefine: 18, faceSymmetry: 24, eyeSymmetry: 22, pyramidBlemish: 28,
    },
  },
  {
    id: 'ceo_headshot',
    name: '강사·CEO 헤드샷',
    category: '증명·프로필',
    desc: '3D 입체 윤곽, 스튜디오 키라이트, 카리스마 있는 대비감',
    swatch: ['#cfd6e0', '#1e2430'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 2, contrast: 16, highlights: -12, shadows: 14, texture: 14, clarity: 16,
      studioLight: 24, studioDir: 1, vignette: 16, clothesSmooth: 45,
      skinSmooth: 34, skinTexture: 64, skinDB: 36, greaseRemove: 54,
      darkCircles: 32, faceStereo: 36, eyeClarity: 32, eyeWhiten: 28, irisEnhance: 28, teethWhite: 28,
      jawline: 10, doubleChin: 16, faceSymmetry: 22, pyramidBlemish: 30,
    },
  },
  {
    id: 'coral_glow_beauty',
    name: '코랄 글로우 뷰티',
    category: '뷰티·화보',
    desc: '복숭아 블러셔, 코랄 립, 촉촉한 물광 피부 광채',
    swatch: ['#ffb8a6', '#b84e44'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 6, contrast: 4, highlights: -12, shadows: 16, temperature: 7, vibrance: 14, glow: 22,
      skinSmooth: 52, skinTexture: 48, foggySmooth: 38, skinGlow: 34, greaseRemove: 32,
      darkCircles: 32, faceStereo: 26, lipColor: 1, lipMakeup: 42, blushTone: 1, blush: 32,
      eyeMakeup: 22, lashLine: 28, eyeWhiten: 30, irisEnhance: 32, teethWhite: 28,
      jawline: 14, faceWidth: 8, eyeSize: 8, smile: 8, faceSymmetry: 20, pyramidBlemish: 32,
    },
  },
  {
    id: 'rose_velvet_makeup',
    name: '로즈 벨벳 메이크업',
    category: '뷰티·화보',
    desc: '보송한 벨벳 매트 피부, 로즈 립, 아이섀도우와 속눈썹 강조',
    swatch: ['#e8a2b2', '#6e2c44'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 2, contrast: 12, highlights: -14, shadows: 10, temperature: -2, tint: 6, clarity: 8, vignette: 14,
      skinSmooth: 56, skinTexture: 44, foggySmooth: 62, skinDB: 44, greaseRemove: 56,
      darkCircles: 34, faceStereo: 36, lipColor: 0, lipMakeup: 48, blushTone: 0, blush: 28,
      eyeMakeup: 36, lashLine: 38, eyeWhiten: 30, irisEnhance: 34, hairGloss: 28,
      jawline: 14, cheekbone: 12, eyeSize: 8, noseWidth: 6, faceSymmetry: 20, pyramidBlemish: 36,
    },
  },
  {
    id: 'glass_skin',
    name: '글래스 스킨',
    category: '뷰티·화보',
    desc: '맑고 투명한 도자기 피부 광채와 또렷한 홍채 캐치라이트',
    swatch: ['#fbe8e0', '#9e7c84'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 9, contrast: 4, highlights: -8, shadows: 20, whites: 14, temperature: -4, tint: 4, vibrance: 10, glow: 26,
      skinSmooth: 58, skinTexture: 42, foggySmooth: 48, skinDB: 46, skinGlow: 42, skinTemp: -6,
      redness: 36, darkCircles: 36, eyeBrighten: 24, eyeClarity: 30, eyeWhiten: 36, irisEnhance: 38,
      lipMakeup: 24, lipColor: 2, jawline: 12, faceWidth: 6, eyeSize: 7, faceSymmetry: 20, pyramidBlemish: 38,
    },
  },
  {
    id: 'editorial_clean',
    name: '에디토리얼 클린',
    category: '뷰티·화보',
    desc: '모공 질감을 살린 고해상도 잡지 화보와 닷지 앤 번 음영',
    swatch: ['#e2cfc0', '#42332a'],
    params: {
      ...PORTRAIT_BASE,
      contrast: 16, highlights: -16, shadows: 12, texture: 18, clarity: 16, saturation: -6, studioLight: 18,
      skinSmooth: 36, skinTexture: 76, skinDB: 52, greaseRemove: 48, darkCircles: 30,
      faceStereo: 46, irisEnhance: 34, hairGloss: 30, jawline: 10, cheekbone: 10, faceSymmetry: 18, pyramidBlemish: 40,
    },
  },
  {
    id: 'the_modernist',
    name: 'The Modernist',
    category: '패션·룩북',
    desc: '차분한 저채도 모던 매거진 톤과 정제된 명암 대비',
    swatch: ['#b8c0c8', '#1f252e'],
    params: {
      ...PORTRAIT_BASE,
      exposure: -2, contrast: 18, highlights: -14, shadows: 8, blacks: -10, temperature: -6,
      saturation: -24, vibrance: 10, clarity: 16, grain: 14, vignette: 18,
      skinSmooth: 38, skinTexture: 60, skinDB: 36, greaseRemove: 44, faceStereo: 36,
      eyeClarity: 26, jawline: 10, faceWidth: 6, pyramidBlemish: 28,
    },
  },
  {
    id: 'lookbook_ecom',
    name: 'Lookbook | E-com',
    category: '패션·룩북',
    desc: '의상 주름 정리, 정확한 원단 색감, 깨끗한 배경 톤',
    swatch: ['#ece9e2', '#5a564f'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 6, contrast: 10, highlights: -10, shadows: 16, whites: 12, saturation: 4, clarity: 12, texture: 10,
      bgClean: 32, clothesSmooth: 62, bodySkinSmooth: 36,
      skinSmooth: 40, skinTexture: 58, greaseRemove: 44, darkCircles: 28,
      eyeClarity: 24, hairGloss: 24, strayHair: 36, jawline: 8, waistSlim: 14, pyramidBlemish: 30,
    },
  },
  {
    id: 'urban_street_cool',
    name: '어반 스트릿 쿨',
    category: '패션·룩북',
    desc: '쿨 블루 섀도우, 디헤이즈와 또렷한 스트릿 패션 콘트라스트',
    swatch: ['#7ea8c9', '#182436'],
    params: {
      ...PORTRAIT_BASE,
      contrast: 18, highlights: -12, shadows: 12, blacks: -8, dehaze: 16,
      temperature: -14, tint: -4, vibrance: 14, saturation: -8, clarity: 18, vignette: 20,
      skinSmooth: 30, skinTexture: 66, greaseRemove: 40, faceStereo: 30, eyeClarity: 26, jawline: 8,
    },
  },
  {
    id: 'film_mood',
    name: '코닥 골드 필름',
    category: '야외·필름',
    desc: '따뜻한 필름 색과 은은한 그레인',
    swatch: ['#d8b98f', '#5a4632'],
    params: {
      contrast: -8, highlights: -10, shadows: 16, blacks: 8, temperature: 14, tint: -5,
      saturation: -14, vibrance: 10, clarity: 8, vignette: 26, grain: 36,
      skinSmooth: 22, skinTexture: 68, skinTone: 18, redness: 14, darkCircles: 16,
    },
  },
  {
    id: 'fuji_pastel_snap',
    name: '후지 파스텔 스냅',
    category: '야외·필름',
    desc: '청량한 시안·그린 파스텔 톤과 맑은 자연광 피부',
    swatch: ['#bce3dc', '#4b6d6e'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 6, contrast: -4, highlights: -16, shadows: 20, temperature: -6, tint: -6,
      vibrance: 14, saturation: -6, grain: 16,
      skinSmooth: 36, skinTexture: 58, foggySmooth: 28, skinTemp: 4, darkCircles: 24, jawline: 6, smile: 5,
    },
  },
  {
    id: 'golden_hour_glow',
    name: '골든아워 백라이트',
    category: '야외·필름',
    desc: '노을빛 따뜻한 색온도, 몽환적 글로우와 감성 보케',
    swatch: ['#f7b267', '#6e3226'],
    params: {
      ...PORTRAIT_BASE,
      exposure: 4, contrast: 4, highlights: -18, shadows: 22, temperature: 22, tint: 6,
      vibrance: 16, glow: 36, lensBlur: 26, vignette: 18, grain: 12,
      skinSmooth: 38, skinTexture: 56, foggySmooth: 32, skinGlow: 24, darkCircles: 24, hairGloss: 26, smile: 6,
    },
  },
  {
    id: 'bw_portrait',
    name: '흑백 포트레이트',
    category: '패션·룩북',
    desc: '대비 강한 모노크롬 인물',
    swatch: ['#d9d9d9', '#1a1a1a'],
    params: {
      contrast: 22, highlights: -6, shadows: 8, blacks: -10, saturation: -100, clarity: 18, vignette: 24, grain: 28,
      skinSmooth: 42, skinTexture: 54, skinDB: 36, skinTone: 40, redness: 0,
      darkCircles: 28, eyeBrighten: 10, eyeClarity: 28, faceStereo: 34, jawline: 8, faceWidth: 6,
    },
  },
  {
    id: 'auto',
    name: '원클릭 자동',
    category: '전체',
    desc: '사진 밝기·색을 분석해 자동 보정',
    swatch: ['#63e6be', '#0b3b33'],
    auto: true,
    params: {},
  },
];

export const PRESET_IDS = PRESETS.map((p) => p.id);

export function getPreset(id) {
  return PRESETS.find((p) => p.id === id) || null;
}

/**
 * Auto preset: derives adjustments from image statistics.
 * @param {{meanLuma:number,p05:number,p95:number,clipHigh:number,clipLow:number,saturation:number}} stats
 * @param {boolean} hasFace
 */
export function autoParams(stats = {}, hasFace = true) {
  const mean = clamp(Number(stats.meanLuma ?? 0.5), 0, 1);
  const p05 = clamp(Number(stats.p05 ?? 0.05), 0, 1);
  const p95 = clamp(Number(stats.p95 ?? 0.95), 0, 1);
  const clipHigh = clamp(Number(stats.clipHigh ?? 0), 0, 1);
  const clipLow = clamp(Number(stats.clipLow ?? 0), 0, 1);
  const range = Math.max(0.05, p95 - p05);

  const params = {
    exposure: Math.round(clamp((0.52 - mean) * 120, -30, 34)),
    contrast: Math.round(clamp((0.62 - range) * 55, -14, 24)),
    highlights: Math.round(clamp(-clipHigh * 260, -32, 8)),
    shadows: Math.round(clamp((0.06 - clipLow) * 160 + 8, -10, 32)),
    temperature: 3,
    tint: 0,
    saturation: Math.round(clamp((0.16 - Number(stats.saturation ?? 0.16)) * 120, -12, 14)),
    clarity: 8,
    vignette: 6,
    grain: 0,
  };
  if (hasFace) {
    Object.assign(params, PORTRAIT_BASE, { skinSmooth: 34, skinTone: 30 });
  }
  return normalizeParams(params);
}

/** Resolve any preset into a full parameter set. */
export function resolvePreset(presetOrId, { stats = {}, hasFace = true } = {}) {
  const preset = typeof presetOrId === 'string' ? getPreset(presetOrId) : presetOrId;
  if (!preset) return normalizeParams({});
  if (preset.auto) return autoParams(stats, hasFace);
  const out = { ...DEFAULT_PARAMS, ...preset.params };
  if (!hasFace) {
    for (const key of Object.keys(out)) {
      if (!['exposure', 'contrast', 'highlights', 'shadows', 'temperature', 'tint',
        'saturation', 'clarity', 'vignette', 'grain'].includes(key)) {
        out[key] = DEFAULT_PARAMS[key];
      }
    }
  }
  return normalizeParams(out);
}

/** Presets that are meaningful for a photo without a detected face. */
export function presetsFor(hasFace) {
  if (hasFace) return PRESETS.slice();
  return PRESETS.filter((p) => ['film_mood', 'bw_portrait', 'auto'].includes(p.id));
}

export function presetKeys(preset) {
  return PARAM_KEYS.filter((k) => (preset.params?.[k] ?? DEFAULT_PARAMS[k]) !== DEFAULT_PARAMS[k]);
}
