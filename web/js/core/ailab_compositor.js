/**
 * AI Lab Compositor Engine (`AI 배경 혼합`) + AI Color Look Transfer for web & hybrid.
 * 1:1 mirror of Sources/XynxPixPro/AILabCompositor.swift & Presets.matchColorLook.
 * Pure JS math (mask editing & color transfer run in Node unit tests without DOM).
 */
import { luma } from './retouch.js';

export const AILAB_CATEGORIES = Object.freeze([
  '전체', '추천', '스튜디오', '실내', '실외', '인물 사진', '웨딩', '어린이', '임산부', '계절·테마',
]);

export const AILAB_SCENES = Object.freeze([
  { id: 'sunset_beach', name: '황금빛 노을 해변', categories: ['추천', '실외', '인물 사진', '웨딩'], ambient: [0.95, 0.68, 0.44], lightDir: 0.35, warmth: 0.35 },
  { id: 'minimal_interior', name: '밝은 미니멀 인테리어', categories: ['추천', '실내', '인물 사진', '스튜디오'], ambient: [0.90, 0.88, 0.84], lightDir: -0.45, warmth: 0.06 },
  { id: 'white_studio', name: '퓨어 화이트 스튜디오', categories: ['추천', '스튜디오', '인물 사진'], ambient: [0.96, 0.96, 0.97], lightDir: 0, warmth: -0.02 },
  { id: 'gray_cyclorama', name: '그레이 시클로라마', categories: ['추천', '스튜디오', '인물 사진'], ambient: [0.56, 0.57, 0.60], lightDir: 0, warmth: -0.04 },
  { id: 'flower_meadow', name: '꽃밭 파스텔 보케', categories: ['추천', '실외', '어린이', '웨딩'], ambient: [0.84, 0.82, 0.72], lightDir: 0.2, warmth: 0.16 },
  { id: 'warm_linen', name: '웜 베이지 캔버스', categories: ['추천', '스튜디오', '인물 사진', '임산부'], ambient: [0.86, 0.78, 0.68], lightDir: -0.25, warmth: 0.18 },
  { id: 'id_skyblue', name: '증명 스카이블루', categories: ['스튜디오', '인물 사진'], ambient: [0.76, 0.86, 0.95], lightDir: 0, warmth: -0.08 },
  { id: 'dark_cinema', name: '다크 시네마 스튜디오', categories: ['스튜디오', '인물 사진'], ambient: [0.22, 0.25, 0.32], lightDir: -0.5, warmth: -0.10 },
  { id: 'pastel_pink_studio', name: '파스텔 핑크 스튜디오', categories: ['스튜디오', '어린이', '임산부'], ambient: [0.95, 0.83, 0.86], lightDir: 0, warmth: 0.10 },
  { id: 'sunlit_garden', name: '로맨틱 햇살 정원', categories: ['실외', '웨딩', '인물 사진'], ambient: [0.78, 0.84, 0.66], lightDir: 0.4, warmth: 0.15 },
  { id: 'silk_drape', name: '실크 화이트 드레이프', categories: ['웨딩', '임산부', '스튜디오'], ambient: [0.95, 0.92, 0.88], lightDir: 0.25, warmth: 0.12 },
  { id: 'golden_backlight', name: '골든 역광 스튜디오', categories: ['임산부', '웨딩', '인물 사진'], ambient: [0.94, 0.74, 0.48], lightDir: 0, warmth: 0.38 },
  { id: 'modern_arch', name: '모던 아치 홀', categories: ['실내', '웨딩', '인물 사진'], ambient: [0.88, 0.83, 0.77], lightDir: -0.4, warmth: 0.10 },
  { id: 'warm_cafe', name: '우드 카페 웜 라이트', categories: ['실내', '인물 사진'], ambient: [0.74, 0.58, 0.44], lightDir: 0.35, warmth: 0.26 },
  { id: 'city_bluehour', name: '도심 블루아워 보케', categories: ['실외', '인물 사진'], ambient: [0.32, 0.44, 0.68], lightDir: 0.3, warmth: -0.22 },
  { id: 'school_classic', name: '스쿨 클래식 블루', categories: ['스튜디오', '어린이'], ambient: [0.46, 0.56, 0.70], lightDir: 0, warmth: -0.10 },
  { id: 'christmas_bokeh', name: '크리스마스 트리 보케', categories: ['계절·테마', '어린이', '실내'], ambient: [0.72, 0.54, 0.36], lightDir: 0, warmth: 0.28 },
  { id: 'winter_snow', name: '겨울 설경 스노우', categories: ['계절·테마', '실외', '어린이'], ambient: [0.82, 0.89, 0.96], lightDir: -0.2, warmth: -0.16 },
  { id: 'autumn_foliage', name: '가을 단풍 보케', categories: ['계절·테마', '실외', '인물 사진'], ambient: [0.86, 0.54, 0.34], lightDir: 0.3, warmth: 0.30 },
  { id: 'spring_blossom', name: '봄 벚꽃 파스텔', categories: ['계절·테마', '실외', '웨딩'], ambient: [0.94, 0.84, 0.88], lightDir: 0.2, warmth: 0.12 },
]);

export function defaultSubjectTransform() {
  return {
    offsetX: 0, offsetY: 0, scale: 1.0,
    flipH: false, flipV: false,
    cropTop: 0, cropBottom: 0, cropLeft: 0, cropRight: 0,
  };
}

/** Editable cutout alpha mask supporting brush restore/erase and connected-component cleanup. */
export class EditableCutoutMask {
  constructor(seg = null, mode = '피사체만', size = 256) {
    this.width = size;
    this.height = size;
    this.alpha = new Float32Array(size * size);
    this.alpha.fill(1.0);

    if (mode !== '원본 유지' && seg && seg.width > 0 && seg.height > 0 && seg.person?.length) {
      const bias = mode === '피사체 + 전경' ? 0.14 : 0.0;
      const sw = seg.width;
      const sh = seg.height;
      for (let y = 0; y < size; y++) {
        const sy = Math.min(sh - 1, Math.floor(((y + 0.5) / size) * sh));
        for (let x = 0; x < size; x++) {
          const sx = Math.min(sw - 1, Math.floor(((x + 0.5) / size) * sw));
          const si = sy * sw + sx;
          const p = seg.person[si] || 0;
          const h = seg.hair?.[si] || 0;
          const raw = Math.max(p, h * 0.96) + bias;
          const t = Math.max(0, Math.min(1, (raw - 0.28) / 0.42));
          this.alpha[y * size + x] = t * t * (3 - 2 * t);
        }
      }
      this.removeSmallIslands(0.015);
    }
    this.originalAlpha = new Float32Array(this.alpha);
  }

  reset() {
    this.alpha.set(this.originalAlpha);
  }

  removeSmallIslands(minAreaFraction = 0.015) {
    const { width: w, height: h, alpha } = this;
    const total = w * h;
    const minPixels = Math.max(12, Math.floor(total * minAreaFraction));
    const visited = new Uint8Array(total);
    const queue = new Int32Array(total);
    const comp = [];

    for (let start = 0; start < total; start++) {
      if (visited[start] || alpha[start] <= 0.12) continue;
      comp.length = 0;
      let qHead = 0;
      let qTail = 0;
      visited[start] = 1;
      queue[qTail++] = start;
      while (qHead < qTail) {
        const cur = queue[qHead++];
        comp.push(cur);
        const x = cur % w;
        const y = (cur - x) / w;
        if (x > 0 && !visited[cur - 1] && alpha[cur - 1] > 0.12) { visited[cur - 1] = 1; queue[qTail++] = cur - 1; }
        if (x + 1 < w && !visited[cur + 1] && alpha[cur + 1] > 0.12) { visited[cur + 1] = 1; queue[qTail++] = cur + 1; }
        if (y > 0 && !visited[cur - w] && alpha[cur - w] > 0.12) { visited[cur - w] = 1; queue[qTail++] = cur - w; }
        if (y + 1 < h && !visited[cur + w] && alpha[cur + w] > 0.12) { visited[cur + w] = 1; queue[qTail++] = cur + w; }
      }
      if (comp.length < minPixels) {
        for (let i = 0; i < comp.length; i++) alpha[comp[i]] = 0;
      }
    }
  }

  paint(nx, ny, radius = 0.045, hardness = 0.55, erase = false) {
    const { width: w, height: h, alpha } = this;
    const cx = nx * w;
    const cy = ny * h;
    const rPx = Math.max(2, radius * Math.max(w, h));
    const r2 = rPx * rPx;
    const x0 = Math.max(0, Math.floor(cx - rPx));
    const x1 = Math.min(w - 1, Math.ceil(cx + rPx));
    const y0 = Math.max(0, Math.floor(cy - rPx));
    const y1 = Math.min(h - 1, Math.ceil(cy + rPx));
    const hard = Math.max(0.05, Math.min(0.95, hardness));
    const target = erase ? 0 : 1;

    for (let y = y0; y <= y1; y++) {
      const dy = y + 0.5 - cy;
      for (let x = x0; x <= x1; x++) {
        const dx = x + 0.5 - cx;
        const d2 = dx * dx + dy * dy;
        if (d2 > r2) continue;
        const norm = Math.sqrt(d2) / rPx;
        let falloff = 1;
        if (norm > hard) {
          const t = (1 - norm) / Math.max(1e-4, 1 - hard);
          falloff = t * t * (3 - 2 * t);
        }
        const idx = y * w + x;
        alpha[idx] += (target - alpha[idx]) * (falloff * 0.85);
      }
    }
  }

  quickRefine() {
    for (let i = 0; i < this.alpha.length; i++) {
      const t = Math.max(0, Math.min(1, (this.alpha[i] - 0.36) / 0.30));
      this.alpha[i] = t * t * (3 - 2 * t);
    }
    this.removeSmallIslands(0.015);
  }

  sample(u, v) {
    const { width: w, height: h, alpha } = this;
    const fx = Math.max(0, Math.min(w - 1, u * w - 0.5));
    const fy = Math.max(0, Math.min(h - 1, v * h - 0.5));
    const x0 = Math.floor(fx), y0 = Math.floor(fy);
    const x1 = Math.min(w - 1, x0 + 1), y1 = Math.min(h - 1, y0 + 1);
    const tx = fx - x0, ty = fy - y0;
    const top = alpha[y0 * w + x0] * (1 - tx) + alpha[y0 * w + x1] * tx;
    const bot = alpha[y1 * w + x0] * (1 - tx) + alpha[y1 * w + x1] * tx;
    return top * (1 - ty) + bot * ty;
  }

  subjectBounds() {
    const { width: w, height: h, alpha } = this;
    let minX = w, maxX = -1, minY = h, maxY = -1;
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        if (alpha[y * w + x] > 0.35) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < minX || maxY < minY) return { x: 0.1, y: 0.08, w: 0.8, h: 0.84 };
    return { x: minX / w, y: minY / h, w: (maxX - minX + 1) / w, h: (maxY - minY + 1) / h };
  }
}

/** Procedural Canvas 2D scene backdrop generator (browser). */
export function renderSceneBackdrop(scene, width, height) {
  const c = document.createElement('canvas');
  c.width = Math.max(8, width);
  c.height = Math.max(8, height);
  const ctx = c.getContext('2d');
  if (scene?.customImg) {
    const iw = scene.customImg.width, ih = scene.customImg.height;
    const scale = Math.max(c.width / Math.max(1, iw), c.height / Math.max(1, ih));
    const dw = iw * scale, dh = ih * scale;
    ctx.drawImage(scene.customImg, (c.width - dw) * 0.5, (c.height - dh) * 0.5, dw, dh);
    return c;
  }

  const w = c.width, h = c.height;
  const grad = (stops, x0 = 0, y0 = 0, x1 = 0, y1 = h) => {
    const g = ctx.createLinearGradient(x0, y0, x1, y1);
    for (const [p, col] of stops) g.addColorStop(p, col);
    ctx.fillStyle = g;
    ctx.fillRect(0, 0, w, h);
  };
  const glow = (cx, cy, r, col0, col1) => {
    const g = ctx.createRadialGradient(cx, cy, 0, cx, cy, r);
    g.addColorStop(0, col0);
    g.addColorStop(1, col1);
    ctx.fillStyle = g;
    ctx.fillRect(0, 0, w, h);
  };
  const bokeh = (seed, count, colors, yMin = 0.05, yMax = 0.95, alpha = 0.36, maxR = 0.13) => {
    let s = seed >>> 0;
    const rnd = () => {
      s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
      return s / 0x100000000;
    };
    for (let i = 0; i < count; i++) {
      const x = rnd() * w;
      const y = (yMin + rnd() * (yMax - yMin)) * h;
      const r = (0.025 + rnd() * maxR) * Math.min(w, h);
      const col = colors[Math.floor(rnd() * colors.length)];
      const a = (alpha * (0.45 + 0.55 * rnd())).toFixed(3);
      glow(x, y, r, `rgba(${col},${a})`, `rgba(${col},0)`);
    }
  };

  switch (scene?.id) {
    case 'sunset_beach':
      grad([[0, '#7370a3'], [0.3, '#f29475'], [0.54, '#fab86b'], [0.68, '#ad7057'], [1, '#473d4d']]);
      glow(w * 0.62, h * 0.48, Math.min(w, h) * 0.55, 'rgba(255,235,173,0.85)', 'rgba(255,178,96,0)');
      bokeh(101, 20, ['255,220,140', '255,184,122'], 0.55, 0.95, 0.28, 0.08);
      break;
    case 'minimal_interior':
      grad([[0, '#f2f0e8'], [0.72, '#dbd6cc'], [1, '#c2bab0']]);
      ctx.fillStyle = 'rgba(255,250,235,0.34)';
      for (let k = 0; k < 3; k++) {
        const x0 = w * (0.06 + k * 0.24);
        ctx.beginPath();
        ctx.moveTo(x0, 0); ctx.lineTo(x0 + w * 0.14, 0);
        ctx.lineTo(x0 + w * 0.34, h * 0.85); ctx.lineTo(x0 + w * 0.18, h * 0.85);
        ctx.closePath(); ctx.fill();
      }
      break;
    case 'white_studio':
      grad([[0, '#fcfcff'], [0.7, '#f2f4f7'], [1, '#dfe2e6']]);
      glow(w * 0.5, h * 0.35, Math.max(w, h) * 0.72, 'rgba(255,255,255,0.75)', 'rgba(220,224,232,0)');
      break;
    case 'gray_cyclorama':
      grad([[0, '#5c616b'], [1, '#3d4047']]);
      glow(w * 0.5, h * 0.4, Math.max(w, h) * 0.68, 'rgba(168,173,184,0.85)', 'rgba(46,48,56,0)');
      break;
    case 'flower_meadow':
      grad([[0, '#ebf0f5'], [0.25, '#d6dbc7'], [0.55, '#8aa86b'], [1, '#577547']]);
      bokeh(202, 42, ['250,220,107', '240,173,204', '209,184,245', '250,245,224'], 0.28, 0.95, 0.52, 0.10);
      break;
    case 'warm_linen':
      grad([[0, '#e0cfb8'], [1, '#ad947a']]);
      glow(w * 0.44, h * 0.36, Math.max(w, h) * 0.7, 'rgba(245,230,209,0.78)', 'rgba(153,128,102,0)');
      break;
    case 'id_skyblue':
      grad([[0, '#d9ebfa'], [1, '#bdd9f2']]);
      glow(w * 0.5, h * 0.38, Math.max(w, h) * 0.65, 'rgba(230,242,255,0.55)', 'rgba(184,214,242,0)');
      break;
    case 'dark_cinema':
      grad([[0, '#242938'], [1, '#0f121a']]);
      glow(w * 0.38, h * 0.34, Math.max(w, h) * 0.64, 'rgba(82,97,122,0.72)', 'rgba(13,15,23,0)');
      break;
    case 'pastel_pink_studio':
      grad([[0, '#fae0e6'], [1, '#dbb3bd']]);
      glow(w * 0.5, h * 0.35, Math.max(w, h) * 0.65, 'rgba(255,237,240,0.70)', 'rgba(224,184,194,0)');
      break;
    case 'sunlit_garden':
      grad([[0, '#d1e0bd'], [0.45, '#6b8f57'], [1, '#385c38']]);
      glow(w * 0.74, h * 0.16, Math.max(w, h) * 0.62, 'rgba(255,245,199,0.75)', 'rgba(255,245,199,0)');
      bokeh(404, 34, ['250,240,184', '158,199,122', '255,255,230'], 0.05, 0.95, 0.42, 0.13);
      break;
    case 'silk_drape':
      grad([[0, '#fcfaf2'], [0.5, '#f0e8de'], [1, '#d1c7ba']], 0, 0, w, h);
      bokeh(505, 14, ['255,252,245', '219,207,194'], 0.05, 0.95, 0.36, 0.32);
      break;
    case 'golden_backlight':
      grad([[0, '#f2bd70'], [0.5, '#ad703d'], [1, '#523324']]);
      glow(w * 0.5, h * 0.4, Math.max(w, h) * 0.68, 'rgba(255,235,173,0.92)', 'rgba(173,102,46,0)');
      bokeh(606, 22, ['255,224,148', '255,184,97'], 0.05, 0.95, 0.32, 0.12);
      break;
    case 'modern_arch':
      grad([[0, '#e0d6c9'], [1, '#b3a394']]);
      ctx.fillStyle = 'rgba(245,237,227,0.74)';
      ctx.beginPath();
      const aw = w * 0.56, ax = (w - aw) * 0.5;
      ctx.roundRect(ax, h * 0.16, aw, h * 0.88, [aw * 0.5, aw * 0.5, 0, 0]);
      ctx.fill();
      break;
    case 'warm_cafe':
      grad([[0, '#422e21'], [0.45, '#61422e'], [1, '#33241a']]);
      bokeh(707, 30, ['255,209,122', '245,168,87', '255,240,194'], 0.05, 0.95, 0.46, 0.12);
      break;
    case 'city_bluehour':
      grad([[0, '#3d6194'], [0.45, '#294270'], [1, '#141f38']]);
      bokeh(808, 38, ['255,209,112', '122,209,255', '255,143,122', '242,242,255'], 0.1, 0.92, 0.44, 0.09);
      break;
    case 'school_classic':
      grad([[0, '#6b8aad'], [1, '#3d5270']]);
      glow(w * 0.5, h * 0.4, Math.max(w, h) * 0.64, 'rgba(148,179,214,0.78)', 'rgba(51,71,97,0)');
      break;
    case 'christmas_bokeh':
      grad([[0, '#473329'], [0.45, '#2e422e'], [1, '#1f2e24']]);
      bokeh(1010, 44, ['255,219,112', '255,242,189', '235,82,71', '255,189,92'], 0.05, 0.95, 0.55, 0.10);
      break;
    case 'winter_snow':
      grad([[0, '#ebf5ff'], [0.45, '#d6e6f5'], [1, '#adc7e0']]);
      bokeh(1111, 40, ['255,255,255', '219,240,255'], 0.05, 0.95, 0.58, 0.09);
      break;
    case 'autumn_foliage':
      grad([[0, '#ebad5c'], [0.45, '#b8612e'], [1, '#5c2e1a']]);
      bokeh(1212, 38, ['250,163,61', '224,82,46', '255,214,107'], 0.05, 0.95, 0.48, 0.12);
      break;
    default:
      grad([[0, '#d6ebfa'], [0.45, '#f2dbe6'], [1, '#dbc2d1']]);
      bokeh(1313, 40, ['255,214,230', '255,242,247', '245,184,209'], 0.05, 0.95, 0.52, 0.11);
      break;
  }
  return c;
}

/** Composite subject + mask + transform over checkerboard (scene == null) or harmonized scene backdrop. */
export function compositeAILab(sourceCanvas, mask, transform, scene, {
  harmonizeStrength = 45, edgeFeather = 35, shadowStrength = 28, outputMaxDim = 960,
} = {}) {
  const sw = sourceCanvas.width, sh = sourceCanvas.height;
  const scaleDown = Math.min(1, outputMaxDim / Math.max(sw, sh));
  const outW = Math.max(16, Math.round(sw * scaleDown));
  const outH = Math.max(16, Math.round(sh * scaleDown));

  const srcC = document.createElement('canvas');
  srcC.width = outW; srcC.height = outH;
  srcC.getContext('2d').drawImage(sourceCanvas, 0, 0, outW, outH);
  const srcRGBA = srcC.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, outW, outH).data;

  let bgRGBA;
  if (scene) {
    const bgC = renderSceneBackdrop(scene, outW, outH);
    bgRGBA = bgC.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, outW, outH).data;
  } else {
    bgRGBA = new Uint8ClampedArray(outW * outH * 4);
    const cell = Math.max(8, Math.floor(outW / 44));
    for (let y = 0; y < outH; y++) {
      const cy = Math.floor(y / cell);
      for (let x = 0; x < outW; x++) {
        const v = ((Math.floor(x / cell) + cy) % 2 === 0) ? 236 : 196;
        const i = (y * outW + x) * 4;
        bgRGBA[i] = v; bgRGBA[i + 1] = v; bgRGBA[i + 2] = v; bgRGBA[i + 3] = 255;
      }
    }
  }

  const hasScene = !!scene;
  const harm = hasScene ? Math.max(0, Math.min(1, harmonizeStrength / 100)) : 0;
  const feath = Math.max(0, Math.min(1, edgeFeather / 100));
  const shad = hasScene ? Math.max(0, Math.min(1, shadowStrength / 100)) : 0;
  const [ambR, ambG, ambB] = scene?.ambient || [0.5, 0.5, 0.5];
  const ambLuma = luma(ambR, ambG, ambB);
  const lightDir = scene?.lightDir || 0;
  const warmth = scene?.warmth || 0;

  const invScale = 1 / Math.max(0.25, transform.scale || 1);
  const offX = transform.offsetX || 0;
  const offY = transform.offsetY || 0;
  const shOffX = -0.018 * (lightDir === 0 ? 0.35 : lightDir);
  const shOffY = 0.014;
  const loCut = 0.08 + 0.14 * (1 - feath);
  const hiCut = 0.72 + 0.22 * feath;
  const invCut = 1 / Math.max(0.05, hiCut - loCut);

  const outCanvas = document.createElement('canvas');
  outCanvas.width = outW; outCanvas.height = outH;
  const octx = outCanvas.getContext('2d');
  const outImg = octx.createImageData(outW, outH);
  const out = outImg.data;

  const mapUV = (u, v) => {
    let su = (u - 0.5 - offX) * invScale + 0.5;
    let sv = (v - 0.5 - offY) * invScale + 0.5;
    if (transform.flipH) su = 1 - su;
    if (transform.flipV) sv = 1 - sv;
    if (su < (transform.cropLeft || 0) || su > 1 - (transform.cropRight || 0) ||
        sv < (transform.cropTop || 0) || sv > 1 - (transform.cropBottom || 0)) return null;
    if (su < 0 || su > 1 || sv < 0 || sv > 1) return null;
    return [su, sv];
  };

  for (let y = 0; y < outH; y++) {
    const v = (y + 0.5) / outH;
    for (let x = 0; x < outW; x++) {
      const u = (x + 0.5) / outW;
      const idx = (y * outW + x) * 4;
      let br = bgRGBA[idx] / 255, bg = bgRGBA[idx + 1] / 255, bb = bgRGBA[idx + 2] / 255;

      if (shad > 0.005) {
        const sh = mapUV(u - shOffX, v - shOffY);
        if (sh) {
          const shA = mask.sample(sh[0], sh[1]);
          if (shA > 0.05) {
            const d = 1 - shA * shad * 0.34;
            br *= d; bg *= d; bb *= d;
          }
        }
      }

      const mapped = mapUV(u, v);
      if (!mapped) {
        out[idx] = Math.round(br * 255); out[idx + 1] = Math.round(bg * 255);
        out[idx + 2] = Math.round(bb * 255); out[idx + 3] = 255;
        continue;
      }

      const rawA = mask.sample(mapped[0], mapped[1]);
      const tA = Math.max(0, Math.min(1, (rawA - loCut) * invCut));
      const a = tA * tA * (3 - 2 * tA);
      if (a <= 0.002) {
        out[idx] = Math.round(br * 255); out[idx + 1] = Math.round(bg * 255);
        out[idx + 2] = Math.round(bb * 255); out[idx + 3] = 255;
        continue;
      }

      const sx = Math.max(0, Math.min(outW - 1, mapped[0] * outW - 0.5));
      const sy = Math.max(0, Math.min(outH - 1, mapped[1] * outH - 0.5));
      const sx0 = Math.floor(sx), sy0 = Math.floor(sy);
      const sx1 = Math.min(outW - 1, sx0 + 1), sy1 = Math.min(outH - 1, sy0 + 1);
      const fx = sx - sx0, fy = sy - sy0;
      const i00 = (sy0 * outW + sx0) * 4, i10 = (sy0 * outW + sx1) * 4;
      const i01 = (sy1 * outW + sx0) * 4, i11 = (sy1 * outW + sx1) * 4;
      const bi = (ch) => ((srcRGBA[i00 + ch] * (1 - fx) + srcRGBA[i10 + ch] * fx) * (1 - fy)
        + (srcRGBA[i01 + ch] * (1 - fx) + srcRGBA[i11 + ch] * fx) * fy) / 255;
      let fr = bi(0), fg = bi(1), fb = bi(2);

      if (harm > 0.002) {
        const mul = 1 + (ambLuma - 0.52) * 0.18 * harm;
        fr = fr * mul + warmth * 0.055 * harm + (ambR - 0.5) * 0.065 * harm;
        fg = fg * mul + (ambG - 0.5) * 0.045 * harm;
        fb = fb * mul - warmth * 0.055 * harm + (ambB - 0.5) * 0.065 * harm;
        const edgeBand = a * (1 - a) * 4;
        const sideBias = 0.55 + 0.45 * Math.max(0, Math.min(1, 0.5 + lightDir * (u - 0.5) * 2));
        const wrap = edgeBand * harm * 0.42 * sideBias;
        fr = fr * (1 - wrap) + br * wrap;
        fg = fg * (1 - wrap) + bg * wrap;
        fb = fb * (1 - wrap) + bb * wrap;
      }

      out[idx] = Math.round(Math.max(0, Math.min(1, br * (1 - a) + fr * a)) * 255);
      out[idx + 1] = Math.round(Math.max(0, Math.min(1, bg * (1 - a) + fg * a)) * 255);
      out[idx + 2] = Math.round(Math.max(0, Math.min(1, bb * (1 - a) + fb * a)) * 255);
      out[idx + 3] = 255;
    }
  }
  octx.putImageData(outImg, 0, 0);
  return outCanvas;
}

/** Pure JS statistical AI Color Look Transfer (RGBA Uint8Array → editable tone/HSL sliders). */
export function matchColorLook(srcRGBA, refRGBA, strength = 1.0) {
  const extract = (rgba) => {
    const n = Math.max(1, Math.floor(rgba.length / 4));
    let sumL = 0, sumL2 = 0, sumR = 0, sumG = 0, sumB = 0, sumSat = 0;
    const hist = new Int32Array(256);
    for (let i = 0; i < n; i++) {
      const o = i * 4;
      const r = rgba[o] / 255, g = rgba[o + 1] / 255, b = rgba[o + 2] / 255;
      const lv = luma(r, g, b);
      sumL += lv; sumL2 += lv * lv;
      sumR += r; sumG += g; sumB += b;
      const mx = Math.max(r, g, b), mn = Math.min(r, g, b);
      sumSat += mx > 1e-4 ? (mx - mn) / mx : 0;
      hist[Math.min(255, Math.max(0, Math.round(lv * 255)))]++;
    }
    const pct = (p) => {
      const t = Math.floor(n * p);
      let acc = 0;
      for (let i = 0; i < 256; i++) { acc += hist[i]; if (acc >= t) return i / 255; }
      return 1;
    };
    const meanL = sumL / n;
    return {
      meanL, stdL: Math.sqrt(Math.max(0, sumL2 / n - meanL * meanL)),
      meanR: sumR / n, meanG: sumG / n, meanB: sumB / n, meanSat: sumSat / n,
      p05: pct(0.05), p95: pct(0.95),
    };
  };
  const s = extract(srcRGBA), r = extract(refRGBA);
  const k = Math.max(0, Math.min(1, strength));
  const cl = (v, lo, hi) => Math.round(Math.min(hi, Math.max(lo, v * k)));
  const out = {
    exposure: cl((r.meanL - s.meanL) * 95, -45, 45),
    contrast: cl((r.stdL - s.stdL) * 180, -40, 45),
    highlights: cl((r.p95 - s.p95) * 90, -45, 35),
    shadows: cl((r.p05 - s.p05) * 140, -30, 45),
    whites: cl((r.p95 - s.p95) * 60, -30, 30),
    blacks: cl((r.p05 - s.p05) * 90, -35, 35),
    temperature: cl(((r.meanR - r.meanB) - (s.meanR - s.meanB)) * 240, -45, 45),
    tint: cl(((r.meanG - 0.5 * (r.meanR + r.meanB)) - (s.meanG - 0.5 * (s.meanR + s.meanB))) * 260, -35, 35),
    saturation: cl((r.meanSat - s.meanSat) * 220, -100, 45),
    vibrance: cl((r.meanSat - s.meanSat) * 140, -35, 40),
  };
  if (r.meanSat < 0.035 && k > 0.5) {
    out.saturation = Math.round(-100 * k);
    out.vibrance = 0;
  }
  return out;
}
