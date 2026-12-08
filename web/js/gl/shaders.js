/**
 * GLSL ES 3.0 shader sources for the XynxPix WebGL2 pipeline.
 *
 * Pass 1  mesh.vert/frag   — GPU grid mesh warp of the source image (landmark driven)
 * Pass 2  median.frag      — 3x3 median at 1/4 resolution (HL-freq retouch base)
 *         blur.frag        — separable gaussian at 1/4 resolution (skin low-frequency)
 * Pass 3  composite.frag   — masks, makeup, hair/glare, clothes, skin frequency
 *                            separation, eyes/teeth, grade, background + studio
 *                            light, vignette/grain, before/after split
 */

import { EVOTO_CONSTS as K } from '../core/retouch.js';

/** Format a JS number as a GLSL float literal. */
const f = (v) => {
  const t = String(Number(v));
  return /[.e]/.test(t) ? t : `${t}.0`;
};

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
  fragColor = vec4(texture(uTex, vUv).rgb, 1.0);
}`;

export const BLUR_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uTex;
uniform vec2 uStep;   // texel step * direction
out vec4 fragColor;
void main(){
  // 9-tap gaussian (sigma ~ 2.2 texels at quarter resolution)
  vec3 c = texture(uTex, vUv).rgb * 0.2270;
  c += (texture(uTex, vUv + uStep * 1.0).rgb + texture(uTex, vUv - uStep * 1.0).rgb) * 0.1945;
  c += (texture(uTex, vUv + uStep * 2.0).rgb + texture(uTex, vUv - uStep * 2.0).rgb) * 0.1216;
  c += (texture(uTex, vUv + uStep * 3.0).rgb + texture(uTex, vUv - uStep * 3.0).rgb) * 0.0540;
  c += (texture(uTex, vUv + uStep * 4.0).rgb + texture(uTex, vUv - uStep * 4.0).rgb) * 0.0162;
  fragColor = vec4(c, 1.0);
}`;

/**
 * Evoto MedianBlur3x3: 3x3 per-channel median by forgetful selection
 * (start with 6 samples, drop min and max, feed the next sample).
 * uStep = tap spacing in uv (u_hor_interval, u_ver_interval).
 */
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

export const COMPOSITE_FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uWarp;    // warped image (full res)
uniform sampler2D uBlur;    // low frequency of warped image
uniform sampler2D uMedian;  // 3x3 median of the warped image (quarter res)
uniform sampler2D uBlurWide; // much wider low frequency (broad fold shadows / bokeh)
uniform sampler2D uMask;    // R skin, G eyes, B teeth
uniform sampler2D uUnder;   // R under-eye, G under-chin shadow
uniform sampler2D uWrinkle; // R nasolabial, G eye wrinkles, B neck wrinkles
uniform sampler2D uMakeup;  // R lips, G blush, B eyelid shadow
uniform sampler2D uDetail;  // R stray-hair ring, G glasses lens, B lash line
uniform sampler2D uScene;   // R person matte, G hair, B clothes
uniform sampler2D uFaceIdx; // R per-person index code ((i+1)/16)
uniform sampler2D uSrc;     // original, untouched (for before/after)
uniform sampler2D uNoise;   // 1024x1024 RGB noise (RealGrain)

uniform vec2  uTexel;      // 1 / target size
uniform vec2  uSize;       // target size in px
uniform float uSplit;      // x of the compare divider (0 = off)
uniform float uShowOrig;   // 1 = show original everywhere
uniform float uSeed;

// grade (global, shared by every person)
uniform float uExposure, uContrast, uHighlights, uShadows;
uniform float uTemp, uTint, uSat, uClarity, uVignette, uGrain;

// background / studio light / clothes (photo wide)
uniform float uBgBlur, uBgDim, uBgClean;
uniform float uStudioLight, uStudioDir;
uniform float uClothesSmooth;

// per person (6 faces max)
//   A = smooth, texture, tone, redness
//   B = dark circles, eye brightness, eye clarity, teeth
//   C = blemish, nasolabial, eye wrinkles, neck wrinkles
//   D = double chin, spare x3
//   E = lip colour index, lip makeup, blush, blush tone index
//   F = eye shadow, lash line, stray hair, glasses glare
uniform vec4 uFaceA[6];
uniform vec4 uFaceB[6];
uniform vec4 uFaceC[6];
uniform vec4 uFaceD[6];
uniform vec4 uFaceE[6];
uniform vec4 uFaceF[6];
uniform vec3 uLipPalette[6];
uniform vec3 uBlushPalette[4];

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

float lumaOf(vec3 c){ return dot(c, LUMA); }

// Evoto-derived constants (formulas from the original shaders; values are
// XynxPix choices, see EVOTO_CONSTS in core/retouch.js).
const float SPOT_DIST_FACTOR = ${f(K.spotDistFactor)};
const float SPOT_DIST_THRESHOLD = ${f(K.spotDistThreshold)};
const float SPOT_DARK_DIFF_MIN = ${f(K.spotDarkDiffMin)};
const float SPOT_DARK_DIFF_MAX = ${f(K.spotDarkDiffMax)};
const float SPOT_WHITE_DIFF_FACTOR = ${f(K.spotWhiteDiffFactor)};
const float HL_ACNE_THRESHOLD = ${f(K.hlAcneThreshold)};
const float HL_SPOT_HF_FACTOR = ${f(K.hlSpotHighFreqFactor)};
const float HL_SPOT_LF_ALPHA = ${f(K.hlSpotLowFreqAlpha)};
const float HL_DIFF_MIN = ${f(K.hlDiffMin)};
const float HL_DIFF_MAX = ${f(K.hlDiffMax)};
const float GRAIN_THRESHOLD = ${f(K.grainThreshold)};
const vec3 GRAIN_STRENGTH = vec3(${f(K.grainStrengthY)}, ${f(K.grainStrengthC)}, ${f(K.grainStrengthC)});

/** RealGrain: Catmull-Rom sampling with 9 bilinear taps. */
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

/** Match a tint's luminance to the pixel luma so texture survives the blend. */
vec3 tinted(vec3 tint, float l){
  float tl = max(lumaOf(tint), 0.06);
  return tint * (max(l, 0.015) / tl);
}

void main(){
  vec2 uv = vUv;

  if (uShowOrig > 0.5 || uv.x < uSplit) {
    fragColor = vec4(texture(uSrc, uv).rgb, 1.0);
    return;
  }

  vec3 c  = texture(uWarp, uv).rgb;
  vec3 lo = texture(uBlur, uv).rgb;
  vec4 m  = texture(uMask, uv);
  float skin = clamp(m.r, 0.0, 1.0);

  // ---- which person owns this pixel ----
  float code = texture(uFaceIdx, uv).r;
  float hasFace = step(0.001, code);
  int fi = int(clamp(code * 16.0 + 0.5, 1.0, 6.0)) - 1;
  vec4 A = vec4(0.0), Bp = vec4(0.0), Cp = vec4(0.0), Dp = vec4(0.0);
  vec4 Ep = vec4(0.0), Fp = vec4(0.0);
  for (int i = 0; i < 6; i++) {
    if (i == fi) {
      A = uFaceA[i];
      Bp = uFaceB[i];
      Cp = uFaceC[i];
      Dp = uFaceD[i];
      Ep = uFaceE[i];
      Fp = uFaceF[i];
    }
  }
  A *= hasFace; Bp *= hasFace; Cp *= hasFace; Dp *= hasFace;
  Ep *= hasFace; Fp *= hasFace;

  // ---- spot removal (Evoto SpotlessProcessWithSkinMask) ----
  // dark spots are lifted toward the low frequency, bright spots pulled
  // down; factor = face mask * skin mask * degree
  vec3 res = c;
  float spotF = clamp(hasFace * skin * Cp.x, 0.0, 1.0);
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

  // ---- skin: high/low frequency retouch (Evoto RetouchHLFreqProcessSimple) ----
  // base = median, new base = gauss low frequency; the adjust LUT is identity.
  if (skin > 0.001) {
    vec3 src = res;
    vec3 base = texture(uMedian, uv).rgb;
    vec3 newBase = lo;
    vec3 high = src - base;
    vec3 resHigh = high;
    vec3 ref = src;
    float spotDeg = Cp.x;
    if (spotDeg > 0.0) {
      float refW = length(high) * 0.577350259;
      float darkest = min(src.r, min(src.g, src.b));
      if (refW > HL_ACNE_THRESHOLD || darkest < 0.01) {
        resHigh = mix(high, high * HL_SPOT_HF_FACTOR, spotDeg * skin);
        float ma = min(HL_SPOT_LF_ALPHA + 0.2, 1.0);
        ref = mix(base, newBase, ma * spotDeg * skin) + resHigh;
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
      ref = mix(ref, newBase, w) + resHigh * clamp(A.y, 0.0, 1.0);
    }
    vec3 diff = clamp(ref - src, HL_DIFF_MIN, HL_DIFF_MAX);
    res = mix(src, src + diff, skin);
  }
  res = mix(res, lo, A.z * 0.22 * skin);

  // ---- redness / blotch reduction inside skin ----
  float red = max(0.0, res.r - 0.5 * (res.g + res.b));
  res.r -= red * (A.w * 0.85) * skin;
  res.g += red * (A.w * 0.10) * skin;

  // ---- wrinkles: lift only the dark crease line, keep the skin texture ----
  vec3 wr = texture(uWrinkle, uv).rgb;
  float wAmt = clamp(wr.r * Cp.y + wr.g * Cp.z + wr.b * Cp.w, 0.0, 1.0);
  vec3 wide = texture(uBlurWide, uv).rgb;
  float crease = smoothstep(0.0, 0.02, dot(wide - res, LUMA));
  res = mix(res, wide, crease * wAmt * 0.85);
  res += crease * wAmt * 0.015;

  // ---- makeup: lip tint, blush, eyelid shadow and lash line ----
  vec3 mk = texture(uMakeup, uv).rgb;
  vec3 dt = texture(uDetail, uv).rgb;
  vec3 lipC = vec3(0.7);
  vec3 blushC = vec3(0.8, 0.55, 0.5);
  int li = int(clamp(Ep.x + 0.5, 0.0, 5.0));
  int bi = int(clamp(Ep.w + 0.5, 0.0, 3.0));
  for (int i = 0; i < 6; i++) if (i == li) lipC = uLipPalette[i];
  for (int i = 0; i < 4; i++) if (i == bi) blushC = uBlushPalette[i];

  float lipAmt = clamp(Ep.y, 0.0, 1.0) * clamp(mk.r, 0.0, 1.0);
  if (lipAmt > 0.001) {
    vec3 lc = tinted(lipC, lumaOf(res));
    res = mix(res, lc, lipAmt * 0.68);
    res += (lc - vec3(lumaOf(res))) * lipAmt * 0.12;
  }

  float blushAmt = clamp(Ep.z, 0.0, 1.0) * clamp(mk.g, 0.0, 1.0);
  if (blushAmt > 0.001) {
    vec3 bc = tinted(blushC, lumaOf(res));
    res = mix(res, bc, blushAmt * 0.24);
    res += (bc - vec3(lumaOf(res))) * blushAmt * 0.05;
  }

  float eyeShadow = clamp(Fp.x, 0.0, 1.0) * clamp(mk.b, 0.0, 1.0);
  if (eyeShadow > 0.001) {
    vec3 shade = res * 0.80 + vec3(0.012, 0.006, 0.010);
    res = mix(res, shade, eyeShadow * 0.55);
  }

  float lashAmt = clamp(Fp.y, 0.0, 1.0) * clamp(dt.b, 0.0, 1.0);
  if (lashAmt > 0.001) {
    res *= 1.0 - 0.30 * lashAmt;
    res.g -= 0.006 * lashAmt;
  }

  // ---- glasses glare: restore lens highlights from the surrounding tone ----
  float glare = clamp(Fp.w, 0.0, 1.0) * clamp(dt.g, 0.0, 1.0);
  if (glare > 0.001) {
    float lum = lumaOf(res);
    float sat = max(res.r, max(res.g, res.b)) - min(res.r, min(res.g, res.b));
    float white = smoothstep(0.62, 0.88, lum) * (1.0 - smoothstep(0.05, 0.18, sat));
    vec3 restore = mix(wide, vec3(lumaOf(wide)) * 1.01, 0.35);
    res = mix(res, restore, glare * white * 0.90);
    // a lens reflection is pure light: roll the remaining peak down instead of
    // leaving a flat white patch behind
    res *= 1.0 - clamp(0.34 * glare * white, 0.0, 0.34);
  }

  // ---- stray hair: soften thin high-frequency strands in the hairline ring ----
  float stray = clamp(Fp.z, 0.0, 1.0) * clamp(dt.r, 0.0, 1.0);
  if (stray > 0.001) {
    float strand = smoothstep(0.012, 0.07, length(res - lo));
    res = mix(res, lo, stray * strand * 0.55);
  }

  // ---- clothes: relax fold shadows on the fabric only ----
  vec3 sc = texture(uScene, uv).rgb;
  float personMask = clamp(sc.r, 0.0, 1.0);
  float clothes = clamp(sc.b, 0.0, 1.0) * clamp(uClothesSmooth, 0.0, 1.0);
  if (clothes > 0.001) {
    vec3 smoothC = mix(res, wide, 0.55);
    smoothC += (res - lo) * 0.32; // keep the weave / knit texture
    res = mix(res, smoothC, clothes);
  }

  // ---- under-eye shadows ----
  float lum0 = dot(res, LUMA);
  float ue = clamp(texture(uUnder, uv).r, 0.0, 1.0) * Bp.x;
  res += (1.0 - smoothstep(0.0, 0.5, lum0)) * ue * 0.22;
  res.b -= ue * 0.03;

  // ---- under-chin shadow (relaxed with the double-chin warp) ----
  vec4 und = texture(uUnder, uv);
  float chinMask = clamp(und.g, 0.0, 1.0) * Dp.x;
  float chinShadow = (1.0 - smoothstep(0.0, 0.55, lum0)) * chinMask;
  res += chinShadow * 0.20;
  res.r += chinShadow * 0.012;

  // ---- eyes: clarity + iris brightness ----
  vec2 tx = uTexel * 1.6;
  vec3 n4 = 0.25 * (
      texture(uWarp, uv + vec2(tx.x, 0.0)).rgb +
      texture(uWarp, uv - vec2(tx.x, 0.0)).rgb +
      texture(uWarp, uv + vec2(0.0, tx.y)).rgb +
      texture(uWarp, uv - vec2(0.0, tx.y)).rgb);
  vec3 eyeC = res + (res - n4) * (Bp.z * 2.2);
  eyeC += (1.0 - smoothstep(0.1, 0.75, lum0)) * Bp.y * 0.10;
  float eyeAmt = clamp(m.g * max(Bp.y, Bp.z) * 1.25, 0.0, 1.0);
  res = mix(res, eyeC, eyeAmt);

  // ---- teeth whitening (desaturate yellow, lift) ----
  float tl = dot(res, LUMA);
  vec3 tc = mix(res, vec3(tl) * 1.04 + 0.015, 0.55);
  tc += 0.045 * smoothstep(0.10, 0.60, tl);
  res = mix(res, tc, clamp(m.b * Bp.w, 0.0, 1.0));

  vec3 col = res;

  // ---- white balance ----
  col.r += uTemp * 0.16;
  col.b -= uTemp * 0.16;
  col.g += uTint * 0.10;
  col.r -= uTint * 0.05;
  col.b -= uTint * 0.05;

  // ---- exposure ----
  col *= exp2(uExposure);

  // ---- saturation ----
  float lg = dot(col, LUMA);
  col = mix(vec3(lg), col, clamp(1.0 + uSat, 0.0, 2.0));

  // ---- contrast (pivot around mid-shadow) ----
  col = (col - 0.42) * (1.0 + uContrast * 0.65) + 0.42;

  // ---- highlights / shadows recovery ----
  float lg2 = dot(col, LUMA);
  col += uHighlights * smoothstep(0.5, 1.0, lg2) * 0.28;
  col += uShadows * (1.0 - smoothstep(0.0, 0.5, lg2)) * 0.22;

  // ---- clarity (local contrast, softened over skin) ----
  col += (col - lo) * uClarity * 0.9 * (1.0 - 0.55 * skin);

  // ---- background: bokeh blur, dim and tone clean-up outside the matte ----
  float hairMask = clamp(sc.g, 0.0, 1.0);
  // protect hair at soft matte edges so a bright background does not halo it
  float personW = smoothstep(0.30, 0.62, max(personMask, hairMask * 0.92));
  if (uBgBlur + uBgDim + uBgClean > 0.001) {
    vec3 bg = mix(col, wide, clamp(uBgBlur, 0.0, 1.0) * 0.92);
    bg += smoothstep(0.55, 0.95, lumaOf(wide)) * uBgBlur * 0.30; // bokeh bloom
    bg *= 1.0 - clamp(uBgDim, 0.0, 1.0) * 0.55;
    vec3 neutral = vec3(lumaOf(bg)) * 0.95 + 0.015;
    bg = mix(bg, neutral, clamp(uBgClean, 0.0, 1.0) * 0.75);
    col = mix(bg, col, personW);
  }

  // ---- studio light: soft key + rim inside the person matte ----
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
    col = col * (1.0 + key * 0.20) + key * (0.045 + 0.05 * (1.0 - clamp(lg2, 0.0, 1.0)));

    float pR = texture(uScene, uv + vec2(uTexel.x * 3.0, 0.0)).r;
    float pU = texture(uScene, uv + vec2(0.0, uTexel.y * 3.0)).r;
    float edge = clamp(abs(personMask - pR) + abs(personMask - pU), 0.0, 1.0);
    float rimSide = uStudioDir < 1.5 ? g : (uStudioDir < 2.5 ? clamp(uv.x, 0.0, 1.0) : clamp(1.0 - uv.x, 0.0, 1.0));
    float rim = smoothstep(0.03, 0.32, edge) * clamp(uStudioLight, 0.0, 1.0) * personW;
    col += rim * 0.065 * vec3(1.0, 0.985, 0.96) * (0.35 + 0.65 * rimSide);
  }

  // ---- vignette ----
  vec2 d = (uv - vec2(0.5)) * vec2(uSize.x / max(uSize.y, 1.0), 1.0);
  float vig = smoothstep(0.35, 1.05, length(d) * 1.55);
  col *= 1.0 - uVignette * vig * 0.85;

  // ---- film grain (Evoto RealGrain: YUV noise, Catmull-Rom sampled) ----
  if (uGrain > 0.001) {
    col = clamp(col, 0.0, 1.0);
    float Y = 0.257 * col.r + 0.504 * col.g + 0.098 * col.b;
    float V = 0.439 * col.r - 0.368 * col.g - 0.071 * col.b;
    float U = -0.148 * col.r - 0.291 * col.g + 0.439 * col.b;
    // noise_index = mod(uv * width_height.rg + width_height.ba, 1024)/1024
    // width_height.rg = pixel grid scale, .ba = offset (exact values not in
    // the reference; uSize for the scale, uSeed for a fixed offset)
    vec2 nIdx = mod(uv * uSize + vec2(uSeed), 1024.0) / 1024.0;
    vec3 noise = (sampleCatmullRom(uNoise, nIdx, vec2(1024.0)).rgb - 0.5) * 2.0 * (uGrain * GRAIN_THRESHOLD);
    // noise.rgb *= strength.rgb * hsm_weight.rgb — the s_hsm_weight_tex
    // contents are not in the reference, so its neutral (all-white) value
    // is used: grain is applied uniformly, weighted only by strength.
    noise *= GRAIN_STRENGTH;
    Y = clamp(Y + noise.r, 0.0, 219.06 / 255.0);
    V = clamp(V + noise.g, -111.96 / 255.0, 111.96 / 255.0);
    U = clamp(U + noise.b, -111.92 / 255.0, 111.92 / 255.0);
    col = vec3(1.164 * Y + 1.596 * V, 1.164 * Y - 0.813 * V - 0.391 * U, 1.164 * Y + 2.018 * U);
  }

  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}`;
