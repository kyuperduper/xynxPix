/**
 * GLSL ES 3.0 multi-pass shader sources for the XynxPix WebGL2 pipeline.
 *
 * Pass graph (1:1 mirror of Sources/XynxPixPro/MetalShaders.swift):
 *   1. MESH_VERT/FRAG       — GPU grid mesh warp (source + 8 masks, RGBA preserved)
 *   2. MEDIAN_FRAG/BLUR_FRAG— quarter-res 3x3 median, narrow & wide separable gaussian
 *   3. PASS_SPOTLESS_FRAG   — directional Spotless + 8-dir isotropy + Grease + SkinDB
 *   4. PASS_RETOUCH_FRAG    — RetouchHLFreq + RetouchFoggy + redness + wrinkles + NeckLineV3
 *   5. PASS_BLEND_FRAG      — LayerBlend 5 modes: makeup, FaceStereo, EyeWhiten, IrisEditing,
 *                             teeth whitening & gap refine, hair gloss/seam, glasses, body skin, clothes
 *   6. PASS_FINAL_FRAG      — 16-tap disc-kernel LensBlur bokeh, studio light, Glow bloom,
 *                             colour grade, vignette, RealGrain, before/after split
 */

import { EVOTO_CONSTS as K } from '../core/retouch.js';

/** Format a JS number as a GLSL float literal. */
const f = (v) => {
  const t = String(Number(v));
  return /[.e]/.test(t) ? t : `${t}.0`;
};

const COMMON_HELPERS = `
const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);
float lumaOf(vec3 c){ return dot(c, LUMA); }

vec3 tinted(vec3 tint, float l){
  float tl = max(lumaOf(tint), 0.06);
  return tint * (max(l, 0.015) / tl);
}

// LayerBlend 5 modes: 0=Normal, 1=Multiply, 2=Screen, 3=Darken, 4=Lighten
vec3 applyLayerBlend(int mode, vec3 base, vec3 top, float alpha){
  float a = clamp(alpha, 0.0, 1.0);
  if (a <= 0.0001) return base;
  vec3 b = top;
  if (mode == 1)      b = base * top;
  else if (mode == 2) b = 1.0 - (1.0 - base) * (1.0 - top);
  else if (mode == 3) b = min(base, top);
  else if (mode == 4) b = max(base, top);
  return clamp(mix(base, b, a), 0.0, 1.0);
}

int faceIndexFromCode(float code, out float hasFace){
  hasFace = step(0.014, code);
  return int(clamp(floor((code * 255.0 + 3.5) / 7.0), 1.0, 32.0)) - 1;
}

vec3 rgb2hsl(vec3 c){
  float mx = max(c.r, max(c.g, c.b));
  float mn = min(c.r, min(c.g, c.b));
  float l = 0.5 * (mx + mn);
  float d = mx - mn;
  if (d < 1e-5) return vec3(0.0, 0.0, l);
  float s = l > 0.5 ? d / max(1e-5, 2.0 - mx - mn) : d / max(1e-5, mx + mn);
  float h = 0.0;
  if (mx == c.r)      h = (c.g - c.b) / d + (c.g < c.b ? 6.0 : 0.0);
  else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
  else                h = (c.r - c.g) / d + 4.0;
  return vec3(fract(h / 6.0), clamp(s, 0.0, 1.0), clamp(l, 0.0, 1.0));
}

float hue2rgb(float p, float q, float t){
  float tt = fract(t);
  if (tt < 1.0/6.0) return p + (q - p) * 6.0 * tt;
  if (tt < 0.5)     return q;
  if (tt < 2.0/3.0) return p + (q - p) * (2.0/3.0 - tt) * 6.0;
  return p;
}

vec3 hsl2rgb(vec3 hsl){
  if (hsl.y < 1e-5) return vec3(hsl.z);
  float q = hsl.z < 0.5 ? hsl.z * (1.0 + hsl.y) : hsl.z + hsl.y - hsl.z * hsl.y;
  float p = 2.0 * hsl.z - q;
  return vec3(hue2rgb(p, q, hsl.x + 1.0/3.0), hue2rgb(p, q, hsl.x), hue2rgb(p, q, hsl.x - 1.0/3.0));
}
`;

export const FULLSCREEN_VERT = `#version 300 es
in vec2 aPos;
out vec2 vUv;
void main(){
  vUv = aPos * 0.5 + 0.5;
  vUv.y = 1.0 - vUv.y;
  gl_Position = vec4(aPos, 0.0, 1.0);
}`;

export const MESH_VERT = `#version 300 es
in vec2 aPos;   // clip space (-1..1)
in vec2 aUv;    // image uv (0..1, top-left origin)
out vec2 vUv;
void main(){
  vUv = aUv;
  gl_Position = vec4(aPos, 0.0, 1.0);
}`;

export const MESH_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uTex;
out vec4 fragColor;
void main(){
  fragColor = texture(uTex, vUv);
}`;

export const BLUR_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uTex;
uniform vec2 uStep;
out vec4 fragColor;
void main(){
  vec3 c = texture(uTex, vUv).rgb * 0.2270;
  c += (texture(uTex, vUv + uStep * 1.0).rgb + texture(uTex, vUv - uStep * 1.0).rgb) * 0.1945;
  c += (texture(uTex, vUv + uStep * 2.0).rgb + texture(uTex, vUv - uStep * 2.0).rgb) * 0.1216;
  c += (texture(uTex, vUv + uStep * 3.0).rgb + texture(uTex, vUv - uStep * 3.0).rgb) * 0.0540;
  c += (texture(uTex, vUv + uStep * 4.0).rgb + texture(uTex, vUv - uStep * 4.0).rgb) * 0.0162;
  fragColor = vec4(c, 1.0);
}`;

export const MEDIAN_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uTex;
uniform vec2 uStep;
out vec4 fragColor;

void s2(inout vec3 a, inout vec3 b){ vec3 t = a; a = min(a, b); b = max(t, b); }
void mn3(inout vec3 a, inout vec3 b, inout vec3 c){ s2(a, b); s2(a, c); }
void mx3(inout vec3 a, inout vec3 b, inout vec3 c){ s2(b, c); s2(a, c); }
void mnmx3(inout vec3 a, inout vec3 b, inout vec3 c){ mx3(a, b, c); s2(a, b); }
void mnmx4(inout vec3 a, inout vec3 b, inout vec3 c, inout vec3 d){
  s2(a, b); s2(c, d); s2(a, c); s2(b, d);
}
void mnmx5(inout vec3 a, inout vec3 b, inout vec3 c, inout vec3 d, inout vec3 e){
  s2(a, b); s2(c, d); mn3(a, c, e); mx3(b, d, e);
}
void mnmx6(inout vec3 a, inout vec3 b, inout vec3 c, inout vec3 d, inout vec3 e, inout vec3 f){
  s2(a, d); s2(b, e); s2(c, f); mn3(a, b, c); mx3(d, e, f);
}

void main(){
  float hor = uStep.x;
  float ver = uStep.y;
  vec3 v0 = texture(uTex, vUv + vec2(-hor, -ver)).rgb;
  vec3 v1 = texture(uTex, vUv + vec2( 0.0, -ver)).rgb;
  vec3 v2 = texture(uTex, vUv + vec2( hor, -ver)).rgb;
  vec3 v3 = texture(uTex, vUv + vec2(-hor,  0.0)).rgb;
  vec3 v4 = texture(uTex, vUv).rgb;
  vec3 v5 = texture(uTex, vUv + vec2( hor,  0.0)).rgb;
  mnmx6(v0, v1, v2, v3, v4, v5);
  v5 = texture(uTex, vUv + vec2(-hor, ver)).rgb;
  mnmx5(v1, v2, v3, v4, v5);
  v5 = texture(uTex, vUv + vec2( 0.0, ver)).rgb;
  mnmx4(v2, v3, v4, v5);
  v5 = texture(uTex, vUv + vec2( hor, ver)).rgb;
  mnmx3(v3, v4, v5);
  fragColor = vec4(v4, 1.0);
}`;

// ======================= Pass 3: Spotless + Grease + SkinDB =======================
export const PASS_SPOTLESS_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uWarp;
uniform sampler2D uBlur;
uniform sampler2D uBlurWide;
uniform sampler2D uMask;
uniform sampler2D uFaceIdx;
uniform sampler2D uDetail;

uniform vec2 uTexel;
uniform vec2 uSize;
uniform vec4 uFaceC[32];
uniform vec4 uFaceD[32];

${COMMON_HELPERS}

const float SPOT_DIST_FACTOR = ${f(K.spotDistFactor)};
const float SPOT_DIST_THRESHOLD = ${f(K.spotDistThreshold)};
const float SPOT_DARK_DIFF_MIN = ${f(K.spotDarkDiffMin)};
const float SPOT_DARK_DIFF_MAX = ${f(K.spotDarkDiffMax)};
const float SPOT_WHITE_DIFF_FACTOR = ${f(K.spotWhiteDiffFactor)};

void main(){
  vec2 uv = vUv;
  vec3 c = texture(uWarp, uv).rgb;
  vec3 lo = texture(uBlur, uv).rgb;
  vec3 wide = texture(uBlurWide, uv).rgb;
  float skin = clamp(texture(uMask, uv).r, 0.0, 1.0);

  float code = texture(uFaceIdx, uv).r;
  float hasFace = 0.0;
  int fi = faceIndexFromCode(code, hasFace);
  vec4 Cp = uFaceC[fi] * hasFace;
  vec4 Dp = uFaceD[fi] * hasFace;

  float flatW = 1.0 - smoothstep(0.035, 0.11, length(lo - wide));
  float skinR = skin * flatW;
  vec3 res = c;

  // 3a. Directional Spotless + 8-direction isotropy guard
  float spotF = clamp(hasFace * skinR * Cp.x, 0.0, 1.0);
  float isoW = 1.0;
  if (spotF > 0.0) {
    float r = max(3.0, 0.0045 * max(uSize.x, uSize.y));
    float lc = lumaOf(c);
    float dMin = 1e3, dMax = -1e3;
    for (int k = 0; k < 8; k++) {
      float a = float(k) * 0.78539816;
      vec2 o = vec2(cos(a), sin(a)) * r * uTexel;
      float d = lumaOf(texture(uWarp, uv + o).rgb) - lc;
      dMin = min(dMin, d); dMax = max(dMax, d);
    }
    float iso = max(dMin / max(dMax, 1e-3), (-dMax) / max(-dMin, 1e-3));
    isoW = smoothstep(0.12, 0.40, iso);
    spotF *= isoW;
  }
  if (spotF > 0.0) {
    float dPos = length(max(lo - c, 0.0)) * SPOT_DIST_FACTOR;
    if (dPos > SPOT_DIST_THRESHOLD) {
      vec3 dd = clamp(lo - c, SPOT_DARK_DIFF_MIN, SPOT_DARK_DIFF_MAX);
      res = mix(c, min(c + dd, 1.0), spotF);
    } else {
      float dNeg = length(max(c - lo, 0.0)) * SPOT_DIST_FACTOR;
      if (dNeg > SPOT_DIST_THRESHOLD) {
        res = mix(c, lo + (c - lo) * SPOT_WHITE_DIFF_FACTOR, spotF);
      }
    }
  }

  // 3b. Grease (calibrated specular shine suppression, T-zone weighted via uDetail.a)
  float greaseAmt = clamp(Dp.w, 0.0, 1.0) * skin;
  if (greaseAmt > 0.001) {
    float tzone = 0.78 + 0.32 * clamp(texture(uDetail, uv).a, 0.0, 1.0);
    float lum = lumaOf(res);
    float maxC = max(res.r, max(res.g, res.b));
    float minC = min(res.r, min(res.g, res.b));
    float sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0.0;
    float spec = smoothstep(0.56, 0.88, lum) * (1.0 - smoothstep(0.06, 0.38, sat));
    float pull = clamp(spec * greaseAmt * tzone * 0.85, 0.0, 0.92);
    vec3 diffuse = mix(wide, vec3(lumaOf(wide)), 0.12);
    res = applyLayerBlend(3, res, min(diffuse, res), pull);
  }

  // 3c. SkinDB (Dodge & Burn low-frequency unevenness equalization)
  float dbAmt = clamp(Dp.z, 0.0, 1.0) * skinR;
  if (dbAmt > 0.001) {
    float ld = lumaOf(wide - lo);
    float corr = clamp(ld * 0.65, -0.12, 0.12) * dbAmt;
    res = clamp(res + vec3(corr, corr * 0.96, corr * 0.92), 0.0, 1.0);
  }

  fragColor = vec4(clamp(res, 0.0, 1.0), isoW);
}`;

// ======================= Pass 4: Frequency Retouch + RetouchFoggy + Wrinkles =======================
export const PASS_RETOUCH_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uPrev;
uniform sampler2D uBlur;
uniform sampler2D uBlurWide;
uniform sampler2D uMedian;
uniform sampler2D uMask;
uniform sampler2D uUnder;
uniform sampler2D uWrinkle;
uniform sampler2D uFaceIdx;

uniform vec2 uTexel;
uniform vec4 uFaceA[32];
uniform vec4 uFaceB[32];
uniform vec4 uFaceC[32];
uniform vec4 uFaceD[32];
uniform vec4 uFaceH[32];
uniform vec4 uFaceI[32];

${COMMON_HELPERS}

const float HL_ACNE_THRESHOLD = ${f(K.hlAcneThreshold)};
const float HL_SPOT_HF_FACTOR = ${f(K.hlSpotHighFreqFactor)};
const float HL_SPOT_LF_ALPHA = ${f(K.hlSpotLowFreqAlpha)};
const float HL_DIFF_MIN = ${f(K.hlDiffMin)};
const float HL_DIFF_MAX = ${f(K.hlDiffMax)};
const float FOGGY_BLUR_PAD = ${f(K.foggyBlurPadding)};
const float FOGGY_PAD_VAL = ${f(K.foggyPaddingVal)};
const float FOGGY_EXPAND = ${f(K.foggyExpandFactor)};
const float FOGGY_VAR_PAD = ${f(K.foggyVarPadding)};
const float FOGGY_MIX_ALPHA = ${f(K.foggyWeightMixAlpha)};
const float FOGGY_SHARP_FAC = ${f(K.foggySharpFactor)};
const float FOGGY_SHARP_MIN = ${f(K.foggySharpMin)};
const float FOGGY_SHARP_MAX = ${f(K.foggySharpMax)};
const float FOGGY_SHARP_ALPHA = ${f(K.foggySharpAlpha)};

void main(){
  vec2 uv = vUv;
  vec4 prev = texture(uPrev, uv);
  vec3 res = prev.rgb;
  float isoW = prev.a;

  vec3 lo = texture(uBlur, uv).rgb;
  vec3 wide = texture(uBlurWide, uv).rgb;
  vec3 med = texture(uMedian, uv).rgb;
  float skin = clamp(texture(uMask, uv).r, 0.0, 1.0);

  float code = texture(uFaceIdx, uv).r;
  float hasFace = 0.0;
  int fi = faceIndexFromCode(code, hasFace);
  vec4 A  = uFaceA[fi] * hasFace;
  vec4 Bp = uFaceB[fi] * hasFace;
  vec4 Cp = uFaceC[fi] * hasFace;
  vec4 Dp = uFaceD[fi] * hasFace;
  vec4 Hp = uFaceH[fi] * hasFace;
  vec4 Ip = uFaceI[fi] * hasFace;

  float flatW = 1.0 - smoothstep(0.035, 0.11, length(lo - wide));
  float skinR = skin * flatW;

  // 4a. High/low frequency skin retouch (RetouchHLFreqProcessSimple)
  if (skinR > 0.001) {
    vec3 src = res;
    vec3 base = med;
    vec3 newBase = lo;
    vec3 high = src - base;
    vec3 resHigh = high;
    vec3 ref = src;
    float spotDeg = Cp.x;
    if (spotDeg > 0.0) {
      float refW = length(high) * 0.577350259;
      float darkest = min(src.r, min(src.g, src.b));
      if (refW > HL_ACNE_THRESHOLD || darkest < 0.01) {
        resHigh = mix(high, high * HL_SPOT_HF_FACTOR, spotDeg * skinR * isoW);
        float ma = min(HL_SPOT_LF_ALPHA + 0.2, 1.0);
        ref = mix(base, newBase, ma * spotDeg * skinR * isoW) + resHigh;
      }
    }
    float retDeg = A.x;
    if (retDeg > 0.0) {
      vec3 v = resHigh * 7.07;
      v = min(v * v, vec3(1.0));
      float p = clamp((min(src.r, newBase.r - 0.1) - 0.2) * 4.0, 0.0, 1.0);
      float meanVar = (v.r + v.g + v.b) / 3.0;
      float wf = mix(1.0, 1.0 - meanVar / (meanVar + 0.1), 0.9);
      float w = wf * p * retDeg;
      // Exact frequency separation: blend toward smooth low-freq + scaled high-freq pores
      // so small skinSmooth never over-sharpens pores.
      vec3 smoothTarget = newBase + resHigh * (clamp(A.y, 0.0, 1.0) * 0.72);
      ref = mix(ref, smoothTarget, w);
    }
    vec3 diff = clamp(ref - src, HL_DIFF_MIN, HL_DIFF_MAX);
    res = mix(src, src + diff, skinR);
  }

  // 4b. RetouchFoggy (variance-weighted velvety smooth + G-channel high-pass sharpening)
  float foggyDeg = clamp(Dp.y, 0.0, 1.0) * skinR;
  if (foggyDeg > 0.001) {
    vec3 fDiff = res - lo;
    vec3 fv = min((fDiff * 7.07) * (fDiff * 7.07), vec3(1.0));
    float fMeanVar = (fv.r + fv.g + fv.b) / 3.0;
    float wVar = 1.0 - fMeanVar / (fMeanVar + FOGGY_VAR_PAD);
    float wColor = clamp((min(res.r, lo.r + FOGGY_BLUR_PAD) + FOGGY_PAD_VAL) * FOGGY_EXPAND, 0.0, 1.0);
    float fw = mix(1.0, wVar, FOGGY_MIX_ALPHA) * (0.25 + 0.75 * wColor) * foggyDeg;
    vec3 fOut = mix(res, lo, fw);
    float sa = FOGGY_SHARP_ALPHA * foggyDeg;
    if (sa > 0.001) {
      float hp = clamp(FOGGY_SHARP_FAC * (res.g - lo.g), FOGGY_SHARP_MIN, FOGGY_SHARP_MAX);
      fOut = mix(fOut, clamp(fOut + vec3(hp), 0.0, 1.0), sa);
    }
    res = fOut;
  }

  res = mix(res, lo, A.z * 0.24 * skinR);
  // Skin-only temperature & porcelain skin glow (Ip.x = skinTemp -1..1, Ip.y = skinGlow 0..1)
  if (abs(Ip.x) > 0.001 && skin > 0.001) {
    float sTemp = clamp(Ip.x, -1.0, 1.0) * skin;
    res.r += sTemp * 0.085;
    res.b -= sTemp * 0.085;
    res.g += sTemp * 0.015;
  }
  if (Ip.y > 0.001 && skin > 0.001) {
    float sg = clamp(Ip.y, 0.0, 1.0) * skin;
    float sl = lumaOf(res);
    float protect = 1.0 - smoothstep(0.75, 0.96, sl);
    vec3 glowSkin = clamp(res * 1.12 + vec3(0.04, 0.036, 0.032), 0.0, 1.0);
    res = applyLayerBlend(2, res, glowSkin, sg * 0.28 * protect);
  }

  // Redness reduction
  float red = max(0.0, res.r - 0.5 * (res.g + res.b));
  res.r -= red * (A.w * 0.85) * skin;
  res.g += red * (A.w * 0.10) * skin;

  // 4c. Wrinkles (nasolabial, eye wrinkles, and directional NeckLineV3)
  vec4 wr = texture(uWrinkle, uv);
  float wFaceAmt = clamp(wr.r * Cp.y + wr.g * Cp.z, 0.0, 1.0);
  if (wFaceAmt > 0.001) {
    float crease = smoothstep(0.0, 0.02, lumaOf(wide - res));
    res = mix(res, wide, crease * wFaceAmt * 0.85);
    res += crease * wFaceAmt * 0.015;
  }
  float neckAmt = clamp(wr.b * max(Cp.w, Hp.z), 0.0, 1.0);
  if (neckAmt > 0.001) {
    vec3 upC = texture(uPrev, uv + vec2(0.0, -uTexel.y * 4.5)).rgb;
    vec3 dnC = texture(uPrev, uv + vec2(0.0,  uTexel.y * 4.5)).rgb;
    vec3 vertRef = 0.5 * (upC + dnC);
    float hCrease = smoothstep(0.005, 0.032, lumaOf(vertRef - res));
    res = mix(res, mix(wide, vertRef, 0.65), hCrease * neckAmt * 0.88);
    res += hCrease * neckAmt * 0.012;
  }

  // 4d. Under-eye (calibrated for bright studio & dim photos) & under-chin shadows
  vec4 und = texture(uUnder, uv);
  float lum0 = lumaOf(res);
  float ue = clamp(und.r, 0.0, 1.0) * Bp.x;
  if (ue > 0.001) {
    float localDip = max(0.0, lumaOf(wide) - lum0);
    float shadowGate = 1.0 - smoothstep(0.15, 0.85, lum0);
    res = mix(res, max(res, wide), clamp(localDip * 6.0, 0.0, 0.75) * ue * 0.65);
    res += (shadowGate * 0.14 + localDip * 0.45) * ue;
    res.b -= ue * 0.022;
  }
  float chinMask = clamp(und.g, 0.0, 1.0) * Dp.x;
  if (chinMask > 0.001) {
    float chinShadow = (1.0 - smoothstep(0.0, 0.55, lum0)) * chinMask;
    res += chinShadow * 0.20;
    res.r += chinShadow * 0.012;
  }

  fragColor = vec4(clamp(res, 0.0, 1.0), 1.0);
}`;

// ======================= Pass 5: LayerBlend Makeup, Stereo, Eyes/Teeth, Hair, Body =======================
export const PASS_BLEND_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uPrev;
uniform sampler2D uBlur;
uniform sampler2D uBlurWide;
uniform sampler2D uMask;
uniform sampler2D uUnder;
uniform sampler2D uWrinkle;
uniform sampler2D uFaceIdx;
uniform sampler2D uMakeup;
uniform sampler2D uDetail;
uniform sampler2D uScene;
uniform sampler2D uStereo;

uniform vec2 uTexel;
uniform float uClothesSmooth;
uniform float uBodySkinSmooth;
uniform float uHairGlossGlobal;

uniform vec4 uFaceB[32];
uniform vec4 uFaceE[32];
uniform vec4 uFaceF[32];
uniform vec4 uFaceG[32];
uniform vec4 uFaceH[32];
uniform vec4 uFaceI[32];
uniform vec3 uLipPalette[6];
uniform vec3 uBlushPalette[4];

${COMMON_HELPERS}

void main(){
  vec2 uv = vUv;
  vec3 res = texture(uPrev, uv).rgb;
  vec3 lo = texture(uBlur, uv).rgb;
  vec3 wide = texture(uBlurWide, uv).rgb;
  vec4 m = texture(uMask, uv);
  vec4 und = texture(uUnder, uv);
  vec4 wr = texture(uWrinkle, uv);
  vec4 mk = texture(uMakeup, uv);
  vec4 dt = texture(uDetail, uv);
  vec4 sc = texture(uScene, uv);
  vec4 st = texture(uStereo, uv);

  float code = texture(uFaceIdx, uv).r;
  float hasFace = 0.0;
  int fi = faceIndexFromCode(code, hasFace);
  vec4 Bp = uFaceB[fi] * hasFace;
  vec4 Ep = uFaceE[fi] * hasFace;
  vec4 Fp = uFaceF[fi] * hasFace;
  vec4 Gp = uFaceG[fi] * hasFace;
  vec4 Hp = uFaceH[fi] * hasFace;
  vec4 Ip = uFaceI[fi] * hasFace;

  int mkMode = int(clamp(Hp.w + 0.5, 0.0, 5.0));
  int mulMode = (mkMode == 0) ? 1 : (mkMode - 1);

  // 5a. FaceStereo (3D contour: Screen highlight + Multiply shadow)
  float stereoAmt = clamp(Gp.x, 0.0, 1.0);
  if (stereoAmt > 0.001) {
    float hiM = clamp(st.r, 0.0, 1.0) * stereoAmt;
    float shM = clamp(st.g, 0.0, 1.0) * stereoAmt;
    if (hiM > 0.001) {
      float protect = 1.0 - smoothstep(0.72, 0.96, lumaOf(res));
      vec3 hiTone = clamp(res * 1.18 + vec3(0.05, 0.045, 0.04), 0.0, 1.0);
      res = applyLayerBlend(2, res, hiTone, hiM * 0.24 * protect);
    }
    if (shM > 0.001) {
      res = applyLayerBlend(1, res, vec3(0.84, 0.80, 0.78), shM * 0.36);
    }
  }

  // 5b. Makeup with LayerBlend modes
  vec3 lipC = vec3(0.7);
  vec3 blushC = vec3(0.8, 0.55, 0.5);
  int li = int(clamp(Ep.x + 0.5, 0.0, 5.0));
  int bi = int(clamp(Ep.w + 0.5, 0.0, 3.0));
  for (int i = 0; i < 6; i++) if (i == li) lipC = uLipPalette[i];
  for (int i = 0; i < 4; i++) if (i == bi) blushC = uBlushPalette[i];

  float lipAmt = clamp(Ep.y, 0.0, 1.0) * clamp(mk.r, 0.0, 1.0);
  if (lipAmt > 0.001) {
    vec3 lc = tinted(lipC, lumaOf(res));
    vec3 mulLip = applyLayerBlend(mulMode, res, clamp(lipC * 1.25, 0.0, 1.0), lipAmt * 0.48);
    res = mix(mulLip, lc, lipAmt * 0.36);
  }
  float blushAmt = clamp(Ep.z, 0.0, 1.0) * clamp(mk.g, 0.0, 1.0);
  if (blushAmt > 0.001) {
    vec3 bc = clamp(blushC * 1.18 + 0.12, 0.0, 1.0);
    res = applyLayerBlend(mulMode, res, bc, blushAmt * 0.34);
  }
  float eyeShadow = clamp(Fp.x, 0.0, 1.0) * clamp(mk.b, 0.0, 1.0);
  if (eyeShadow > 0.001) {
    res = applyLayerBlend(mulMode, res, vec3(0.76, 0.71, 0.74), eyeShadow * 0.52);
  }
  float lashAmt = clamp(Fp.y, 0.0, 1.0) * clamp(dt.b, 0.0, 1.0);
  if (lashAmt > 0.001) {
    res = applyLayerBlend(3, res, vec3(0.18, 0.16, 0.18), lashAmt * 0.36);
  }

  // 5c. EyeWhiten (sclera mask m.a)
  float eyeWhitenAmt = clamp(Gp.y, 0.0, 1.0) * clamp(m.a, 0.0, 1.0);
  if (eyeWhitenAmt > 0.001) {
    float sl = lumaOf(res);
    vec3 neutralWhite = vec3(sl) * 1.06 + vec3(0.025, 0.028, 0.032);
    res = mix(res, clamp(neutralWhite, 0.0, 1.0), eyeWhitenAmt * 0.65);
  }

  // 5d. IrisEditing + Eye clarity & brightness
  float irisMask = clamp(und.b, 0.0, 1.0);
  float eyeMask = clamp(m.g, 0.0, 1.0);
  float irisAmt = clamp(Gp.z, 0.0, 1.0);
  if ((eyeMask > 0.001 && max(Bp.y, Bp.z) > 0.001) || (irisMask > 0.001 && irisAmt > 0.001)) {
    vec2 tx = uTexel * 1.5;
    vec3 n4 = 0.25 * (
      texture(uPrev, uv + vec2(tx.x, 0.0)).rgb +
      texture(uPrev, uv - vec2(tx.x, 0.0)).rgb +
      texture(uPrev, uv + vec2(0.0, tx.y)).rgb +
      texture(uPrev, uv - vec2(0.0, tx.y)).rgb);
    float lumE = lumaOf(res);
    float sharpStr = Bp.z * 2.1 + irisAmt * 1.6 * irisMask;
    vec3 eyeC = res + (res - n4) * sharpStr;
    eyeC += (1.0 - smoothstep(0.1, 0.75, lumE)) * Bp.y * 0.10;
    if (irisAmt > 0.001 && irisMask > 0.001) {
      float il = lumaOf(eyeC);
      eyeC = mix(vec3(il), eyeC, 1.0 + irisAmt * 0.35);
      eyeC = applyLayerBlend(2, eyeC, vec3(1.0), smoothstep(0.55, 0.90, il) * irisAmt * 0.16);
      float limbal = smoothstep(0.15, 0.45, irisMask) * (1.0 - smoothstep(0.55, 0.85, irisMask));
      eyeC = applyLayerBlend(1, eyeC, vec3(0.72), limbal * irisAmt * 0.40);
    }
    float w = clamp(max(eyeMask * max(Bp.y, Bp.z) * 1.25, irisMask * irisAmt), 0.0, 1.0);
    res = mix(res, clamp(eyeC, 0.0, 1.0), w);
  }

  // 5d2. Red-eye flash removal (Ip.z, iris/pupil mask und.b)
  float redEyeAmt = clamp(Ip.z, 0.0, 1.0) * irisMask;
  if (redEyeAmt > 0.001) {
    float redEx = max(0.0, res.r - 0.55 * (res.g + res.b));
    float isRed = smoothstep(0.05, 0.22, redEx);
    float neutralPupil = min(res.g, res.b) * 0.72;
    res = mix(res, vec3(neutralPupil), isRed * redEyeAmt * 0.92);
  }

  // 5e. Teeth whitening & TeethRefine (inter-tooth gap softening)
  float teethMask = clamp(m.b, 0.0, 1.0);
  float teethRefAmt = clamp(Gp.w, 0.0, 1.0) * clamp(wr.a, 0.0, 1.0);
  if (teethRefAmt > 0.001) {
    vec3 lt = texture(uPrev, uv + vec2(-uTexel.x * 2.5, 0.0)).rgb;
    vec3 rt = texture(uPrev, uv + vec2( uTexel.x * 2.5, 0.0)).rgb;
    vec3 brightNeighbor = max(lt, rt);
    float gap = smoothstep(0.02, 0.14, lumaOf(brightNeighbor - res));
    res = applyLayerBlend(4, res, mix(res, brightNeighbor, 0.72), gap * teethRefAmt * 0.70);
  }
  if (teethMask > 0.001 && Bp.w > 0.001) {
    float tl = lumaOf(res);
    vec3 tc = mix(res, vec3(tl) * 1.04 + 0.015, 0.55);
    tc += 0.045 * smoothstep(0.10, 0.60, tl);
    res = mix(res, clamp(tc, 0.0, 1.0), clamp(teethMask * Bp.w, 0.0, 1.0));
  }

  // 5f. Glasses glare
  float glare = clamp(Fp.w, 0.0, 1.0) * clamp(dt.g, 0.0, 1.0);
  if (glare > 0.001) {
    float lum = lumaOf(res);
    float sat = max(res.r, max(res.g, res.b)) - min(res.r, min(res.g, res.b));
    float white = smoothstep(0.62, 0.88, lum) * (1.0 - smoothstep(0.05, 0.18, sat));
    vec3 restore = mix(wide, vec3(lumaOf(wide)) * 1.01, 0.35);
    res = mix(res, restore, glare * white * 0.90);
    res *= 1.0 - clamp(0.34 * glare * white, 0.0, 0.34);
  }

  // 5g. Stray hair
  float stray = clamp(Fp.z, 0.0, 1.0) * clamp(dt.r, 0.0, 1.0);
  if (stray > 0.001) {
    float strand = smoothstep(0.012, 0.07, length(res - lo));
    res = mix(res, lo, stray * strand * 0.55);
  }

  // 5h. HairGloss & HairSeam
  float hairMask = clamp(sc.g, 0.0, 1.0);
  float hairGlossAmt = clamp(max(Hp.x, uHairGlossGlobal), 0.0, 1.0) * hairMask;
  if (hairGlossAmt > 0.001) {
    float hl = lumaOf(res);
    float band = smoothstep(0.14, 0.45, hl) * (1.0 - smoothstep(0.75, 0.98, hl));
    float strandDet = clamp(lumaOf(res - lo) * 2.5 + 0.35, 0.0, 1.0);
    res = applyLayerBlend(2, res, clamp(res * 1.25 + vec3(0.06), 0.0, 1.0), hairGlossAmt * band * strandDet * 0.38);
  }
  float hairSeamAmt = clamp(Hp.y, 0.0, 1.0) * clamp(und.a, 0.0, 1.0);
  if (hairSeamAmt > 0.001) {
    float scalp = smoothstep(0.04, 0.20, lumaOf(res - wide));
    res = applyLayerBlend(3, res, min(wide, lo) * 0.85, scalp * hairSeamAmt * 0.78);
  }

  // 5i. Hand / Body skin retouching (sc.a excluding face skin)
  float bodySkin = clamp(sc.a, 0.0, 1.0) * (1.0 - clamp(m.r, 0.0, 1.0));
  float bodyAmt = clamp(uBodySkinSmooth, 0.0, 1.0) * bodySkin;
  if (bodyAmt > 0.001) {
    float bFlat = 1.0 - smoothstep(0.04, 0.12, length(lo - wide));
    vec3 bSmooth = mix(res, lo, bodyAmt * 0.52 * bFlat);
    res = mix(bSmooth, wide, bodyAmt * 0.16 * bFlat);
  }

  // 5j. Clothes wrinkle smoothing
  float clothes = clamp(sc.b, 0.0, 1.0) * clamp(uClothesSmooth, 0.0, 1.0);
  if (clothes > 0.001) {
    vec3 smoothC = mix(res, wide, 0.55) + (res - lo) * 0.32;
    res = mix(res, smoothC, clothes);
  }

  fragColor = vec4(clamp(res, 0.0, 1.0), 1.0);
}`;

// ======================= Pass 6: LensBlur Bokeh, Studio Light, Glow, Grade, RealGrain =======================
export const PASS_FINAL_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uPrev;
uniform sampler2D uBlur;
uniform sampler2D uBlurWide;
uniform sampler2D uMask;
uniform sampler2D uSrc;
uniform sampler2D uScene;
uniform sampler2D uNoise;

uniform vec2  uTexel;
uniform vec2  uSize;
uniform float uSplit;
uniform float uShowOrig;
uniform float uSeed;

uniform float uExposure, uContrast, uHighlights, uShadows;
uniform float uWhites, uBlacks, uDehaze, uVibrance, uTextureAmt;
uniform float uTemp, uTint, uSat, uClarity, uVignette, uGrain;
uniform float uBgBlur, uBgDim, uBgClean, uStudioLight, uStudioDir;
uniform float uGlow, uLensBlur, uStudioBlendMode;
uniform vec3 uHslBand[8];
uniform float uBgReplaceMode, uBgEdgeFeather;
uniform vec3 uBgColor1, uBgColor2;

${COMMON_HELPERS}

const float GRAIN_THRESHOLD = ${f(K.grainThreshold)};
const vec3 GRAIN_STRENGTH = vec3(${f(K.grainStrengthY)}, ${f(K.grainStrengthC)}, ${f(K.grainStrengthC)});

vec4 sampleCatmullRom(sampler2D tex, vec2 uv, vec2 texSize){
  vec2 samplePos = uv * texSize;
  vec2 texPos1 = floor(samplePos - 0.5) + 0.5;
  vec2 fr = samplePos - texPos1;
  vec2 w0 = fr * (-0.5 + fr * (1.0 - 0.5 * fr));
  vec2 w1 = 1.0 + fr * fr * (-2.5 + 1.5 * fr);
  vec2 w2 = fr * (0.5 + fr * (2.0 - 1.5 * fr));
  vec2 w3 = fr * fr * (-0.5 + 0.5 * fr);
  vec2 w12 = w1 + w2;
  vec2 offset12 = w2 / w12;
  vec2 p0 = (texPos1 - 1.0) / texSize;
  vec2 p3 = (texPos1 + 2.0) / texSize;
  vec2 p12 = (texPos1 + offset12) / texSize;
  vec4 r = vec4(0.0);
  r += texture(tex, vec2(p0.x,  p0.y))  * w0.x  * w0.y;
  r += texture(tex, vec2(p12.x, p0.y))  * w12.x * w0.y;
  r += texture(tex, vec2(p3.x,  p0.y))  * w3.x  * w0.y;
  r += texture(tex, vec2(p0.x,  p12.y)) * w0.x  * w12.y;
  r += texture(tex, vec2(p12.x, p12.y)) * w12.x * w12.y;
  r += texture(tex, vec2(p3.x,  p12.y)) * w3.x  * w12.y;
  r += texture(tex, vec2(p0.x,  p3.y))  * w0.x  * w3.y;
  r += texture(tex, vec2(p12.x, p3.y))  * w12.x * w3.y;
  r += texture(tex, vec2(p3.x,  p3.y))  * w3.x  * w3.y;
  return r;
}

void main(){
  vec2 uv = vUv;
  if (uShowOrig > 0.5 || uv.x < uSplit) {
    fragColor = vec4(texture(uSrc, uv).rgb, 1.0);
    return;
  }

  vec3 col = texture(uPrev, uv).rgb;
  vec3 lo = texture(uBlur, uv).rgb;
  vec3 wide = texture(uBlurWide, uv).rgb;
  float skin = clamp(texture(uMask, uv).r, 0.0, 1.0);
  vec4 sc = texture(uScene, uv);
  float personMask = clamp(sc.r, 0.0, 1.0);
  float hairMask = clamp(sc.g, 0.0, 1.0);
  float personW = smoothstep(0.30, 0.62, max(personMask, hairMask * 0.92));

  // 6a. White balance & pro colour grade
  col.r += uTemp * 0.16;
  col.b -= uTemp * 0.16;
  col.g += uTint * 0.10;
  col.r -= uTint * 0.05;
  col.b -= uTint * 0.05;
  col *= exp2(uExposure);
  if (abs(uDehaze) > 0.001) {
    float darkC = min(col.r, min(col.g, col.b));
    float haze = smoothstep(0.15, 0.95, darkC);
    col = (col - haze * uDehaze * 0.14) * (1.0 + uDehaze * 0.22);
  }
  if (abs(uVibrance) > 0.001) {
    float mxV = max(col.r, max(col.g, col.b));
    float mnV = min(col.r, min(col.g, col.b));
    float curSat = mxV > 1e-4 ? (mxV - mnV) / mxV : 0.0;
    float lv = lumaOf(col);
    float vibW = (1.0 - curSat) * (1.0 - 0.55 * skin);
    col = mix(vec3(lv), col, clamp(1.0 + uVibrance * 0.85 * vibW, 0.0, 2.0));
  }
  float lg = lumaOf(col);
  col = mix(vec3(lg), col, clamp(1.0 + uSat, 0.0, 2.0));
  col = (col - 0.42) * (1.0 + uContrast * 0.65) + 0.42;
  float lg2 = lumaOf(col);
  col += uHighlights * smoothstep(0.5, 1.0, lg2) * 0.28;
  col += uShadows * (1.0 - smoothstep(0.0, 0.5, lg2)) * 0.22;
  col += uWhites * smoothstep(0.72, 1.0, lg2) * 0.24;
  col += uBlacks * (1.0 - smoothstep(0.0, 0.28, lg2)) * 0.20;
  col += (col - lo) * uClarity * 0.9 * (1.0 - 0.55 * skin);
  if (abs(uTextureAmt) > 0.001) {
    vec3 fineHi = col - mix(lo, col, 0.5);
    col += fineHi * uTextureAmt * 1.15 * (1.0 - 0.35 * skin);
  }
  col = clamp(col, 0.0, 1.0);

  // 6a2. 8-Band HSL Color Mixer (Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta)
  float hslEnergy = 0.0;
  for (int k = 0; k < 8; k++) {
    hslEnergy += abs(uHslBand[k].x) + abs(uHslBand[k].y) + abs(uHslBand[k].z);
  }
  if (hslEnergy > 0.001) {
    vec3 hsl = rgb2hsl(col);
    float satGate = smoothstep(0.03, 0.14, hsl.y);
    if (satGate > 0.001) {
      float centers[8] = float[8](0.0, 0.0833, 0.1667, 0.3333, 0.5000, 0.6667, 0.7778, 0.8889);
      float widths[8]  = float[8](0.095, 0.085, 0.11, 0.14, 0.14, 0.12, 0.11, 0.11);
      float dH = 0.0, dS = 0.0, dL = 0.0;
      for (int k = 0; k < 8; k++) {
        float dist = abs(hsl.x - centers[k]);
        dist = min(dist, 1.0 - dist);
        float w = max(0.0, 1.0 - dist / widths[k]);
        w = w * w * (3.0 - 2.0 * w);
        dH += uHslBand[k].x * w;
        dS += uHslBand[k].y * w;
        dL += uHslBand[k].z * w;
      }
      hsl.x = fract(hsl.x + dH * 0.085 * satGate);
      hsl.y = clamp(hsl.y * (1.0 + dS * 0.90 * satGate), 0.0, 1.0);
      hsl.z = clamp(hsl.z + dL * 0.25 * satGate * (1.0 - abs(2.0 * hsl.z - 1.0)), 0.0, 1.0);
      col = hsl2rgb(hsl);
    }
  }

  // 6b. Background: Solid/Gradient Replacement OR 16-tap Vogel disc-kernel LensBlur bokeh + dim + clean
  int bgMode = int(clamp(uBgReplaceMode + 0.5, 0.0, 2.0));
  if (bgMode > 0 && personW < 0.995) {
    vec3 newBg = uBgColor1;
    if (bgMode == 2) {
      float rad = clamp(length((uv - vec2(0.5, 0.38)) * vec2(1.15, 1.0)) * 1.25, 0.0, 1.0);
      newBg = mix(uBgColor1, uBgColor2, smoothstep(0.0, 1.0, rad));
    }
    float edgeBand = personW * (1.0 - personW) * 4.0;
    vec3 fgClean = mix(col, mix(col, newBg, 0.12), edgeBand * (0.3 + 0.5 * clamp(uBgEdgeFeather, 0.0, 1.0)));
    col = mix(newBg, fgClean, personW);
  } else {
  float bokehAmt = max(clamp(uBgBlur, 0.0, 1.0), clamp(uLensBlur, 0.0, 1.0));
  if (bokehAmt + uBgDim + uBgClean > 0.001) {
    vec3 bg = col;
    if (bokehAmt > 0.001 && personW < 0.995) {
      float maxRadPx = (4.0 + 18.0 * bokehAmt) * (max(uSize.x, uSize.y) / 1200.0);
      vec2 radUV = vec2(maxRadPx * uTexel.x, maxRadPx * uTexel.y);
      vec3 acc = vec3(0.0);
      float wSum = 0.0;
      for (int k = 0; k < 16; k++) {
        float fk = float(k) + 0.5;
        float r = sqrt(fk / 16.0);
        float theta = fk * 2.39996323;
        vec2 suv = clamp(uv + vec2(cos(theta), sin(theta)) * r * radUV, 0.0, 1.0);
        float sp = texture(uScene, suv).r;
        float bgWeight = 1.0 - smoothstep(0.25, 0.60, sp);
        vec3 scCol = texture(uPrev, suv).rgb;
        float hiBoost = 1.0 + clamp(uLensBlur, 0.0, 1.0) * smoothstep(0.72, 0.96, lumaOf(scCol)) * 0.65;
        float w = bgWeight * hiBoost;
        acc += scCol * w;
        wSum += w;
      }
      vec3 discBg = (wSum > 0.05) ? (acc / wSum) : wide;
      vec3 bokehBg = mix(discBg, wide, 0.25 * clamp(uBgBlur, 0.0, 1.0));
      bg = mix(col, bokehBg, bokehAmt * 0.94);
    }
    bg *= 1.0 - clamp(uBgDim, 0.0, 1.0) * 0.55;
    vec3 neutral = vec3(lumaOf(bg)) * 0.95 + 0.015;
    bg = mix(bg, neutral, clamp(uBgClean, 0.0, 1.0) * 0.75);
    col = mix(bg, col, personW);
  }
  }

  // 6c. Studio key & rim light (highlight-protected Screen/Normal/Lighten)
  if (uStudioLight > 0.001) {
    float g;
    if (uStudioDir < 0.5) {
      g = 1.0 - clamp(length((uv - vec2(0.5, 0.42)) * vec2(1.25, 1.0)) * 1.45, 0.0, 1.0);
    } else if (uStudioDir < 1.5) {
      g = clamp(1.0 - uv.x, 0.0, 1.0);
    } else {
      g = clamp(uv.x, 0.0, 1.0);
    }
    float key = smoothstep(0.0, 1.0, g) * clamp(uStudioLight, 0.0, 1.0) * personW;
    float hl = clamp(lumaOf(col), 0.0, 1.0);
    float protect = 1.0 - smoothstep(0.55, 0.95, hl);
    int sMode = int(clamp(uStudioBlendMode + 0.5, 0.0, 2.0)); // 0=Screen, 1=Normal, 2=Lighten
    if (sMode == 0) {
      col = applyLayerBlend(2, col, clamp(col * 1.18 + vec3(0.08, 0.075, 0.07), 0.0, 1.0), key * 0.28 * protect);
    } else if (sMode == 2) {
      col = applyLayerBlend(4, col, clamp(col + vec3(0.14, 0.135, 0.125), 0.0, 1.0), key * 0.32 * protect);
    } else {
      col = col * (1.0 + key * 0.12 * protect) + key * (0.015 + 0.07 * (1.0 - hl)) * protect;
    }

    float pR = texture(uScene, uv + vec2(uTexel.x * 3.0, 0.0)).r;
    float pU = texture(uScene, uv + vec2(0.0, uTexel.y * 3.0)).r;
    float edge = clamp(abs(personMask - pR) + abs(personMask - pU), 0.0, 1.0);
    float rimSide = uStudioDir < 1.5 ? g : (uStudioDir < 2.5 ? clamp(uv.x, 0.0, 1.0) : clamp(1.0 - uv.x, 0.0, 1.0));
    float inside = smoothstep(0.55, 0.90, personMask);
    float rim = smoothstep(0.03, 0.32, edge) * clamp(uStudioLight, 0.0, 1.0) * inside;
    col = applyLayerBlend(2, col, vec3(1.0, 0.985, 0.96),
      rim * 0.14 * (0.35 + 0.65 * rimSide) * (1.0 - smoothstep(0.6, 0.95, lumaOf(col))));
  }

  // 6d. Glow (dreamy highlight bloom via Screen blend)
  if (uGlow > 0.001) {
    float wl = lumaOf(wide);
    vec3 bloom = wide * smoothstep(0.45, 0.92, wl);
    col = applyLayerBlend(2, col, clamp(bloom * 1.15, 0.0, 1.0), clamp(uGlow, 0.0, 1.0) * 0.55);
  }

  // 6e. Vignette
  vec2 d = (uv - vec2(0.5)) * vec2(uSize.x / max(uSize.y, 1.0), 1.0);
  float vig = smoothstep(0.35, 1.05, length(d) * 1.55);
  col *= 1.0 - uVignette * vig * 0.85;

  // 6f. Film grain (RealGrain: BT.601 YUV + Catmull-Rom)
  if (uGrain > 0.001) {
    col = clamp(col, 0.0, 1.0);
    float Y = 0.257 * col.r + 0.504 * col.g + 0.098 * col.b;
    float V = 0.439 * col.r - 0.368 * col.g - 0.071 * col.b;
    float U = -0.148 * col.r - 0.291 * col.g + 0.439 * col.b;
    vec2 nIdx = mod(uv * uSize + vec2(uSeed), 1024.0) / 1024.0;
    vec3 noise = (sampleCatmullRom(uNoise, nIdx, vec2(1024.0)).rgb - 0.5) * 2.0 * (uGrain * GRAIN_THRESHOLD);
    noise *= GRAIN_STRENGTH;
    Y = clamp(Y + noise.r, 0.0, 219.06 / 255.0);
    V = clamp(V + noise.g, -111.96 / 255.0, 111.96 / 255.0);
    U = clamp(U + noise.b, -111.92 / 255.0, 111.92 / 255.0);
    col = vec3(1.164 * Y + 1.596 * V, 1.164 * Y - 0.813 * V - 0.391 * U, 1.164 * Y + 2.018 * U);
  }

  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}`;

// Backwards-compatible alias for any external import
export const COMPOSITE_FRAG = PASS_FINAL_FRAG;
