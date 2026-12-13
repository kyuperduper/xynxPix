/**
 * XynxPix WebGL2 multi-pass renderer (1:1 mirror of MetalRenderer.swift):
 *   1. grid mesh warp (workSource + 8 mask textures, RGBA preserved)
 *   2. quarter-res 3x3 median + narrow & wide separable gaussian
 *   3. Pass 3 (spotless): directional Spotless + Grease + SkinDB
 *   4. Pass 4 (retouch): RetouchHLFreq + RetouchFoggy + redness + wrinkles + NeckLineV3
 *   5. Pass 5 (blend): LayerBlend 5 modes makeup, FaceStereo, EyeWhiten, IrisEditing,
 *                      teeth refine, hair gloss/seam, body/hand skin, clothes
 *   6. Pass 6 (final): 16-tap disc-kernel LensBlur bokeh, studio light, Glow, grade, RealGrain, split
 */
import {
  FULLSCREEN_VERT, MESH_VERT, MESH_FRAG, BLUR_FRAG, MEDIAN_FRAG,
  PASS_SPOTLESS_FRAG, PASS_RETOUCH_FRAG, PASS_BLEND_FRAG, PASS_FINAL_FRAG,
} from './shaders.js';
import { EVOTO_CONSTS } from '../core/retouch.js';
import { LIP_COLORS, BLUSH_TONES, paletteFloat32 } from '../core/palette.js';

function compile(gl, type, source) {
  const sh = gl.createShader(type);
  gl.shaderSource(sh, source);
  gl.compileShader(sh);
  if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
    const log = gl.getShaderInfoLog(sh);
    gl.deleteShader(sh);
    throw new Error(`shader compile failed: ${log}`);
  }
  return sh;
}

function link(gl, vsSrc, fsSrc) {
  const vs = compile(gl, gl.VERTEX_SHADER, vsSrc);
  const fs = compile(gl, gl.FRAGMENT_SHADER, fsSrc);
  const p = gl.createProgram();
  gl.attachShader(p, vs);
  gl.attachShader(p, fs);
  gl.linkProgram(p);
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) {
    throw new Error(`program link failed: ${gl.getProgramInfoLog(p)}`);
  }
  gl.deleteShader(vs);
  gl.deleteShader(fs);
  return p;
}

function program(gl, vs, fs, attributes, uniforms) {
  const p = link(gl, vs, fs);
  const loc = { attributes: {}, uniforms: {} };
  for (const a of attributes) loc.attributes[a] = gl.getAttribLocation(p, a);
  for (const u of uniforms) loc.uniforms[u] = gl.getUniformLocation(p, u);
  return { program: p, ...loc };
}

function makeTexture(gl, filter = gl.LINEAR) {
  const t = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, t);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.bindTexture(gl.TEXTURE_2D, null);
  return t;
}

function makeZeroTexture(gl) {
  const t = makeTexture(gl);
  gl.bindTexture(gl.TEXTURE_2D, t);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 0]));
  gl.bindTexture(gl.TEXTURE_2D, null);
  return t;
}

/**
 * Render target. With half = true (needs EXT_color_buffer_float) the target is
 * RGBA16F, so the intermediate passes keep more than 8 bits per channel and
 * smooth gradients do not band; when the driver rejects it we fall back to RGBA8.
 */
function makeTarget(gl, w, h, filter = gl.LINEAR, half = false) {
  if (half) {
    const t = makeTargetFormat(gl, w, h, filter, gl.RGBA16F, gl.HALF_FLOAT);
    if (t.ok) return t;
    gl.deleteTexture(t.tex);
    gl.deleteFramebuffer(t.fbo);
  }
  return makeTargetFormat(gl, w, h, filter, gl.RGBA8, gl.UNSIGNED_BYTE);
}

function makeTargetFormat(gl, w, h, filter, internalFormat, type) {
  const tex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.texImage2D(gl.TEXTURE_2D, 0, internalFormat, w, h, 0, gl.RGBA, type, null);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.bindTexture(gl.TEXTURE_2D, null);
  const fbo = gl.createFramebuffer();
  gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
  const ok = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE;
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  return { tex, fbo, w, h, ok };
}

export const NOISE_SIZE = 1024;

export function buildNoisePixels(size = NOISE_SIZE, seed = 0x9e3779b9) {
  const px = new Uint8Array(size * size * 4);
  let a = seed >>> 0;
  for (let i = 0; i < px.length; i += 4) {
    for (let c = 0; c < 3; c++) {
      a = (a + 0x6d2b79f5) >>> 0;
      let t = a;
      t = Math.imul(t ^ (t >>> 15), t | 1);
      t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
      px[i + c] = ((t ^ (t >>> 14)) >>> 0) & 255;
    }
    px[i + 3] = 255;
  }
  return px;
}

function makeNoiseTexture(gl) {
  const t = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, t);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, NOISE_SIZE, NOISE_SIZE, 0, gl.RGBA, gl.UNSIGNED_BYTE, buildNoisePixels());
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT);
  gl.bindTexture(gl.TEXTURE_2D, null);
  return t;
}

const SPOTLESS_UNIFORMS = [
  'uWarp', 'uBlur', 'uBlurWide', 'uMask', 'uFaceIdx', 'uDetail',
  'uTexel', 'uSize', 'uFaceC', 'uFaceD',
];
const RETOUCH_UNIFORMS = [
  'uPrev', 'uBlur', 'uBlurWide', 'uMedian', 'uMask', 'uUnder', 'uWrinkle', 'uFaceIdx',
  'uTexel', 'uFaceA', 'uFaceB', 'uFaceC', 'uFaceD', 'uFaceH', 'uFaceI',
];
const BLEND_UNIFORMS = [
  'uPrev', 'uBlur', 'uBlurWide', 'uMask', 'uUnder', 'uWrinkle', 'uFaceIdx',
  'uMakeup', 'uDetail', 'uScene', 'uStereo',
  'uTexel', 'uClothesSmooth', 'uBodySkinSmooth', 'uHairGlossGlobal',
  'uFaceB', 'uFaceE', 'uFaceF', 'uFaceG', 'uFaceH', 'uFaceI', 'uLipPalette', 'uBlushPalette',
];
const FINAL_UNIFORMS = [
  'uPrev', 'uBlur', 'uBlurWide', 'uMask', 'uSrc', 'uScene', 'uNoise',
  'uTexel', 'uSize', 'uSplit', 'uShowOrig', 'uSeed',
  'uExposure', 'uContrast', 'uHighlights', 'uShadows',
  'uWhites', 'uBlacks', 'uDehaze', 'uVibrance', 'uTextureAmt',
  'uTemp', 'uTint', 'uSat',
  'uClarity', 'uVignette', 'uGrain',
  'uBgBlur', 'uBgDim', 'uBgClean', 'uStudioLight', 'uStudioDir',
  'uGlow', 'uLensBlur', 'uStudioBlendMode',
  'uHslBand', 'uBgReplaceMode', 'uBgEdgeFeather', 'uBgColor1', 'uBgColor2',
];

export const MAX_FACES = 32;

function emptyFaceUniforms() {
  return {
    a: new Float32Array(MAX_FACES * 4),
    b: new Float32Array(MAX_FACES * 4),
    c: new Float32Array(MAX_FACES * 4),
    d: new Float32Array(MAX_FACES * 4),
    e: new Float32Array(MAX_FACES * 4),
    f: new Float32Array(MAX_FACES * 4),
    g: new Float32Array(MAX_FACES * 4),
    h: new Float32Array(MAX_FACES * 4),
    i: new Float32Array(MAX_FACES * 4),
  };
}

/**
 * Pack one parameter set per person into eight vec4 arrays (A..H × 6):
 *   A = smooth, texture, tone, redness
 *   B = dark circles, eye brightness, eye clarity, teeth white
 *   C = blemish, nasolabial, eye wrinkles, neck wrinkles
 *   D = double chin, foggySmooth, skinDB, greaseRemove
 *   E = lip colour index, lip makeup, blush, blush tone index
 *   F = eye shadow, lash line, stray hair, glasses glare
 *   G = faceStereo, eyeWhiten, irisEnhance, teethRefine
 *   H = hairGloss, hairSeam, neckRefine, makeupBlendMode
 */
export function buildFaceUniforms(faceParamsList = []) {
  const out = emptyFaceUniforms();
  const n = (v) => Math.max(0, Math.min(1, (Number(v) || 0) / 100));
  const idx = (v, max) => Math.max(0, Math.min(max, Math.round(Number(v) || 0)));
  for (let i = 0; i < MAX_FACES; i++) {
    const p = faceParamsList[i] || {};
    out.a[i * 4 + 0] = n(p.skinSmooth);
    out.a[i * 4 + 1] = n(p.skinTexture);
    out.a[i * 4 + 2] = n(p.skinTone);
    out.a[i * 4 + 3] = n(p.redness);
    out.b[i * 4 + 0] = n(p.darkCircles);
    out.b[i * 4 + 1] = n(p.eyeBrighten);
    out.b[i * 4 + 2] = n(p.eyeClarity);
    out.b[i * 4 + 3] = n(p.teethWhite);
    out.c[i * 4 + 0] = n(p.blemishRemove);
    out.c[i * 4 + 1] = n(p.nasolabial);
    out.c[i * 4 + 2] = n(p.eyeWrinkles);
    out.c[i * 4 + 3] = n(p.neckWrinkles);
    out.d[i * 4 + 0] = n(p.doubleChin);
    out.d[i * 4 + 1] = n(p.foggySmooth);
    out.d[i * 4 + 2] = n(p.skinDB);
    out.d[i * 4 + 3] = n(p.greaseRemove);
    out.e[i * 4 + 0] = idx(p.lipColor, LIP_COLORS.length - 1);
    out.e[i * 4 + 1] = n(p.lipMakeup);
    out.e[i * 4 + 2] = n(p.blush);
    out.e[i * 4 + 3] = idx(p.blushTone, BLUSH_TONES.length - 1);
    out.f[i * 4 + 0] = n(p.eyeMakeup);
    out.f[i * 4 + 1] = n(p.lashLine);
    out.f[i * 4 + 2] = n(p.strayHair);
    out.f[i * 4 + 3] = n(p.glassesGlare);
    out.g[i * 4 + 0] = n(p.faceStereo);
    out.g[i * 4 + 1] = n(p.eyeWhiten);
    out.g[i * 4 + 2] = n(p.irisEnhance);
    out.g[i * 4 + 3] = n(p.teethRefine);
    out.h[i * 4 + 0] = n(p.hairGloss);
    out.h[i * 4 + 1] = n(p.hairSeam);
    out.h[i * 4 + 2] = n(p.neckRefine);
    out.h[i * 4 + 3] = idx(p.makeupBlendMode, 5);
    out.i[i * 4 + 0] = Math.max(-1, Math.min(1, (Number(p.skinTemp) || 0) / 50));
    out.i[i * 4 + 1] = n(p.skinGlow);
    out.i[i * 4 + 2] = n(p.redEyeRemove);
    out.i[i * 4 + 3] = 0;
  }
  return out;
}

export class XynxPixRenderer {
  constructor(canvas) {
    this.canvas = canvas;
    const gl = canvas.getContext('webgl2', {
      alpha: false,
      antialias: false,
      premultipliedAlpha: false,
      preserveDrawingBuffer: true,
      powerPreference: 'high-performance',
    });
    this.gl = gl;
    this.ok = !!gl;
    this.lost = false;
    this.onContextLost = null;
    this.onContextRestored = null;
    if (!gl) return;
    // The GPU can drop our context (driver reset, memory pressure, tab in the
    // background on mobile). preventDefault() lets the browser restore it, and
    // _init() then rebuilds every texture, buffer and program.
    canvas.addEventListener('webglcontextlost', (e) => {
      e.preventDefault();
      this.lost = true;
      this.ok = false;
      this.hasSource = false;
      this.onContextLost?.();
    });
    canvas.addEventListener('webglcontextrestored', () => {
      this._init();
      this.lost = false;
      this.ok = true;
      this.onContextRestored?.();
    });
    this._init();
  }

  _init() {
    const gl = this.gl;
    // RGBA16F render targets need this extension (widely available on desktop)
    this.halfFloat = !!gl.getExtension('EXT_color_buffer_float');
    this.width = 0;
    this.height = 0;
    this.sourceTex = makeTexture(gl);
    this.workTex = makeTexture(gl);
    this.hasWorkSource = false;
    this.zeroTex = makeZeroTexture(gl);
    this.maskTex = makeTexture(gl);
    this.underTex = makeTexture(gl);
    this.wrinkleTex = makeTexture(gl);
    this.makeupTex = makeTexture(gl);
    this.detailTex = makeTexture(gl);
    this.sceneTex = makeTexture(gl);
    this.faceIdxTex = makeTexture(gl, gl.NEAREST);
    this.stereoTex = makeTexture(gl);
    this.noiseTex = makeNoiseTexture(gl);

    this.faceUniforms = emptyFaceUniforms();
    this.lipPalette = paletteFloat32(LIP_COLORS);
    this.blushPalette = paletteFloat32(BLUSH_TONES);

    this.warpTarget = null;
    this.pingTarget = null;
    this.pongTarget = null;
    this.blurTarget = null;
    this.blurWideTarget = null;
    this.tmpTarget = null;
    this.wideTmpTarget = null;
    this.medianTarget = null;

    this.mesh = program(gl, MESH_VERT, MESH_FRAG, ['aPos', 'aUv'], ['uTex']);
    this.blur = program(gl, FULLSCREEN_VERT, BLUR_FRAG, ['aPos'], ['uTex', 'uStep']);
    this.median = program(gl, FULLSCREEN_VERT, MEDIAN_FRAG, ['aPos'], ['uTex', 'uStep']);
    this.passSpotless = program(gl, FULLSCREEN_VERT, PASS_SPOTLESS_FRAG, ['aPos'], SPOTLESS_UNIFORMS);
    this.passRetouch = program(gl, FULLSCREEN_VERT, PASS_RETOUCH_FRAG, ['aPos'], RETOUCH_UNIFORMS);
    this.passBlend = program(gl, FULLSCREEN_VERT, PASS_BLEND_FRAG, ['aPos'], BLEND_UNIFORMS);
    this.passFinal = program(gl, FULLSCREEN_VERT, PASS_FINAL_FRAG, ['aPos'], FINAL_UNIFORMS);

    this.quad = new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]);
    this.quadBuf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quadBuf);
    gl.bufferData(gl.ARRAY_BUFFER, this.quad, gl.STATIC_DRAW);

    this.meshBuf = gl.createBuffer();
    this.uvBuf = gl.createBuffer();
    this.idxBuf = gl.createBuffer();
    this.meshIndexCount = 0;
    this.hasSource = false;
    this.warpedMasks = null;
    this._maskSize = 512;
    this._maskWarpDirty = true;
    this._hasStereoMask = false;
    this._meshRef = null;
  }

  get ready() {
    return !!this.gl && this.ok && this.hasSource;
  }

  setSource(bitmap, origBitmap = null) {
    const gl = this.gl;
    if (!gl || !bitmap || this.lost) return;
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0);
    if (origBitmap && origBitmap !== bitmap) {
      gl.bindTexture(gl.TEXTURE_2D, this.sourceTex);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, origBitmap);
      gl.bindTexture(gl.TEXTURE_2D, this.workTex);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, bitmap);
      this.hasWorkSource = true;
    } else {
      gl.bindTexture(gl.TEXTURE_2D, this.sourceTex);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, bitmap);
      this.hasWorkSource = false;
    }
    this.hasSource = true;
  }

  setMaskTexture(source, under, wrinkle, faceIdx, makeup, detail, scene, stereo) {
    const gl = this.gl;
    if (!gl || !source || this.lost) return;
    const upload = (tex, canvas) => {
      if (!canvas) return;
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, canvas);
    };
    this._maskSize = source.width || 512;
    this._maskWarpDirty = true;
    upload(this.maskTex, source);
    upload(this.underTex, under || source);
    upload(this.wrinkleTex, wrinkle || source);
    upload(this.faceIdxTex, faceIdx || source);
    upload(this.makeupTex, makeup || source);
    upload(this.detailTex, detail || source);
    upload(this.sceneTex, scene || source);
    if (stereo) {
      upload(this.stereoTex, stereo);
      this._hasStereoMask = true;
    } else {
      this._hasStereoMask = false;
    }
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0);
  }

  setFaceUniforms(faceUniforms) {
    if (faceUniforms) this.faceUniforms = faceUniforms;
  }

  setWarpMesh(mesh) {
    const gl = this.gl;
    if (!gl || !mesh || this.lost) return;
    // the app caches meshes per photo, so an unchanged mesh is the same object:
    // skip the buffer upload and, more importantly, re-warping all 8 masks.
    if (mesh === this._meshRef && this.meshIndexCount > 0) return;
    this._meshRef = mesh;
    const { positions, uvs, indices } = mesh;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.meshBuf);
    gl.bufferData(gl.ARRAY_BUFFER, positions, gl.DYNAMIC_DRAW);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.uvBuf);
    gl.bufferData(gl.ARRAY_BUFFER, uvs, gl.DYNAMIC_DRAW);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.idxBuf);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, indices, gl.STATIC_DRAW);
    this.meshIndexCount = indices.length;
    this._maskWarpDirty = true;
  }

  _ensureWarpedMasks() {
    const gl = this.gl;
    if (this.warpedMasks && this.warpedMasks.length === 8 && this.warpedMasks[0].w === this._maskSize) return;
    if (this.warpedMasks) {
      for (const t of this.warpedMasks) {
        gl.deleteTexture(t.tex);
        gl.deleteFramebuffer(t.fbo);
      }
    }
    this.warpedMasks = [];
    for (let i = 0; i < 8; i++) {
      // Mask index 3 is faceIdxTex — must stay NEAREST so 32-face discrete codes never blur
      this.warpedMasks.push(makeTarget(gl, this._maskSize, this._maskSize, i === 3 ? gl.NEAREST : gl.LINEAR));
    }
  }

  _drawMeshInto(tex, target) {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
    gl.viewport(0, 0, target.w, target.h);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.useProgram(this.mesh.program);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.uniform1i(this.mesh.uniforms.uTex, 0);
    const m = this.mesh.attributes;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.meshBuf);
    gl.enableVertexAttribArray(m.aPos);
    gl.vertexAttribPointer(m.aPos, 2, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.uvBuf);
    gl.enableVertexAttribArray(m.aUv);
    gl.vertexAttribPointer(m.aUv, 2, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.idxBuf);
    gl.drawElements(gl.TRIANGLES, this.meshIndexCount, gl.UNSIGNED_SHORT, 0);
  }

  _ensureSize(w, h) {
    const gl = this.gl;
    if (this.width === w && this.height === h && this.warpTarget) return this._targetsOk;
    this.width = w;
    this.height = h;
    this.canvas.width = w;
    this.canvas.height = h;
    const drop = (t) => { if (t) { gl.deleteTexture(t.tex); gl.deleteFramebuffer(t.fbo); } };
    for (const t of [
      this.warpTarget, this.pingTarget, this.pongTarget,
      this.blurTarget, this.blurWideTarget, this.tmpTarget, this.wideTmpTarget, this.medianTarget,
    ]) drop(t);
    // Half-float keeps gradients smooth between passes. Full-size targets use it
    // only up to 16 MP (8 bytes per pixel adds up fast on a 24 MP export);
    // quarter-size blur targets always do when the GPU allows it.
    const halfFull = this.halfFloat && w * h <= 4096 * 4096;
    const halfQuarter = this.halfFloat;
    this.warpTarget = makeTarget(gl, w, h);
    this.pingTarget = makeTarget(gl, w, h, gl.LINEAR, halfFull);
    this.pongTarget = makeTarget(gl, w, h, gl.LINEAR, halfFull);
    const bw = Math.max(2, Math.round(w / 4));
    const bh = Math.max(2, Math.round(h / 4));
    this.tmpTarget = makeTarget(gl, bw, bh, gl.LINEAR, halfQuarter);
    this.blurTarget = makeTarget(gl, bw, bh, gl.LINEAR, halfQuarter);
    this.wideTmpTarget = makeTarget(gl, bw, bh, gl.LINEAR, halfQuarter);
    this.blurWideTarget = makeTarget(gl, bw, bh, gl.LINEAR, halfQuarter);
    this.medianTarget = makeTarget(gl, bw, bh, gl.LINEAR, halfQuarter);
    this._targetsOk = [
      this.warpTarget, this.pingTarget, this.pongTarget, this.tmpTarget,
      this.blurTarget, this.wideTmpTarget, this.blurWideTarget, this.medianTarget,
    ].every((t) => t && t.ok) && !gl.isContextLost();
    if (!this._targetsOk) {
      // leave width at 0 so the next call tries again (e.g. at a smaller size)
      this.width = 0;
      this.height = 0;
    }
    return this._targetsOk;
  }

  _drawQuad(prog) {
    const gl = this.gl;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quadBuf);
    gl.enableVertexAttribArray(prog.attributes.aPos);
    gl.vertexAttribPointer(prog.attributes.aPos, 2, gl.FLOAT, false, 0, 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }

  _bindTex(unit, tex, loc) {
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, tex || this.zeroTex);
    if (loc !== null && loc !== undefined) gl.uniform1i(loc, unit);
  }

  render({ width, height, uniforms, split = 0, showOriginal = false, seed = 0 }) {
    const gl = this.gl;
    if (!gl || !this.hasSource || this.lost) return false;
    if (!this._ensureSize(Math.max(2, Math.round(width)), Math.max(2, Math.round(height)))) return false;

    gl.disable(gl.BLEND);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.SCISSOR_TEST);

    // --- Pass 1: mesh warp of active source ---
    this._drawMeshInto(this.hasWorkSource ? this.workTex : this.sourceTex, this.warpTarget);

    // --- Pass 1b: warp all 8 mask textures with the same mesh ---
    if (this._maskWarpDirty && this.meshIndexCount > 0) {
      this._ensureWarpedMasks();
      const srcs = [
        this.maskTex, this.underTex, this.wrinkleTex, this.faceIdxTex,
        this.makeupTex, this.detailTex, this.sceneTex,
        this._hasStereoMask ? this.stereoTex : this.zeroTex,
      ];
      for (let i = 0; i < 8; i++) this._drawMeshInto(srcs[i], this.warpedMasks[i]);
      this._maskWarpDirty = !this.warpedMasks.every((t) => t.ok);
    }
    const wm = this.warpedMasks && !this._maskWarpDirty ? this.warpedMasks : null;
    const tMask    = wm ? wm[0].tex : this.maskTex;
    const tUnder   = wm ? wm[1].tex : this.underTex;
    const tWrinkle = wm ? wm[2].tex : this.wrinkleTex;
    const tFaceIdx = wm ? wm[3].tex : this.faceIdxTex;
    const tMakeup  = wm ? wm[4].tex : this.makeupTex;
    const tDetail  = wm ? wm[5].tex : this.detailTex;
    const tScene   = wm ? wm[6].tex : this.sceneTex;
    const tStereo  = wm ? wm[7].tex : (this._hasStereoMask ? this.stereoTex : this.zeroTex);

    // --- Pass 2: quarter-res 3x3 median + narrow & wide separable gaussian ---
    gl.useProgram(this.median.program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.medianTarget.fbo);
    gl.viewport(0, 0, this.medianTarget.w, this.medianTarget.h);
    this._bindTex(0, this.warpTarget.tex, this.median.uniforms.uTex);
    gl.uniform2f(
      this.median.uniforms.uStep,
      EVOTO_CONSTS.medianInterval / this.medianTarget.w,
      EVOTO_CONSTS.medianInterval / this.medianTarget.h,
    );
    this._drawQuad(this.median);

    gl.useProgram(this.blur.program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.tmpTarget.fbo);
    gl.viewport(0, 0, this.tmpTarget.w, this.tmpTarget.h);
    this._bindTex(0, this.warpTarget.tex, this.blur.uniforms.uTex);
    gl.uniform2f(this.blur.uniforms.uStep, 1 / this.tmpTarget.w, 0);
    this._drawQuad(this.blur);

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.blurTarget.fbo);
    gl.viewport(0, 0, this.blurTarget.w, this.blurTarget.h);
    this._bindTex(0, this.tmpTarget.tex, this.blur.uniforms.uTex);
    gl.uniform2f(this.blur.uniforms.uStep, 0, 1 / this.blurTarget.h);
    this._drawQuad(this.blur);

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.wideTmpTarget.fbo);
    gl.viewport(0, 0, this.wideTmpTarget.w, this.wideTmpTarget.h);
    this._bindTex(0, this.blurTarget.tex, this.blur.uniforms.uTex);
    gl.uniform2f(this.blur.uniforms.uStep, 1 / this.wideTmpTarget.w, 0);
    this._drawQuad(this.blur);

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.blurWideTarget.fbo);
    gl.viewport(0, 0, this.blurWideTarget.w, this.blurWideTarget.h);
    this._bindTex(0, this.wideTmpTarget.tex, this.blur.uniforms.uTex);
    gl.uniform2f(this.blur.uniforms.uStep, 0, 1 / this.blurWideTarget.h);
    this._drawQuad(this.blur);

    const texelX = 1 / this.width;
    const texelY = 1 / this.height;

    // --- Pass 3: Spotless + Grease + SkinDB (warp → ping) ---
    {
      const p = this.passSpotless;
      const u = p.uniforms;
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.pingTarget.fbo);
      gl.viewport(0, 0, this.width, this.height);
      gl.useProgram(p.program);
      this._bindTex(0, this.warpTarget.tex, u.uWarp);
      this._bindTex(1, this.blurTarget.tex, u.uBlur);
      this._bindTex(2, this.blurWideTarget.tex, u.uBlurWide);
      this._bindTex(3, tMask, u.uMask);
      this._bindTex(4, tFaceIdx, u.uFaceIdx);
      this._bindTex(5, tDetail, u.uDetail);
      gl.uniform2f(u.uTexel, texelX, texelY);
      gl.uniform2f(u.uSize, this.width, this.height);
      if (u.uFaceC) gl.uniform4fv(u.uFaceC, this.faceUniforms.c);
      if (u.uFaceD) gl.uniform4fv(u.uFaceD, this.faceUniforms.d);
      this._drawQuad(p);
    }

    // --- Pass 4: Frequency Retouch + RetouchFoggy + Wrinkles (ping → pong) ---
    {
      const p = this.passRetouch;
      const u = p.uniforms;
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.pongTarget.fbo);
      gl.viewport(0, 0, this.width, this.height);
      gl.useProgram(p.program);
      this._bindTex(0, this.pingTarget.tex, u.uPrev);
      this._bindTex(1, this.blurTarget.tex, u.uBlur);
      this._bindTex(2, this.blurWideTarget.tex, u.uBlurWide);
      this._bindTex(3, this.medianTarget.tex, u.uMedian);
      this._bindTex(4, tMask, u.uMask);
      this._bindTex(5, tUnder, u.uUnder);
      this._bindTex(6, tWrinkle, u.uWrinkle);
      this._bindTex(7, tFaceIdx, u.uFaceIdx);
      gl.uniform2f(u.uTexel, texelX, texelY);
      if (u.uFaceA) gl.uniform4fv(u.uFaceA, this.faceUniforms.a);
      if (u.uFaceB) gl.uniform4fv(u.uFaceB, this.faceUniforms.b);
      if (u.uFaceC) gl.uniform4fv(u.uFaceC, this.faceUniforms.c);
      if (u.uFaceD) gl.uniform4fv(u.uFaceD, this.faceUniforms.d);
      if (u.uFaceH) gl.uniform4fv(u.uFaceH, this.faceUniforms.h);
      if (u.uFaceI) gl.uniform4fv(u.uFaceI, this.faceUniforms.i);
      this._drawQuad(p);
    }

    // --- Pass 5: LayerBlend Makeup, Stereo, Eyes/Teeth, Hair, Body (pong → ping) ---
    {
      const p = this.passBlend;
      const u = p.uniforms;
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.pingTarget.fbo);
      gl.viewport(0, 0, this.width, this.height);
      gl.useProgram(p.program);
      this._bindTex(0, this.pongTarget.tex, u.uPrev);
      this._bindTex(1, this.blurTarget.tex, u.uBlur);
      this._bindTex(2, this.blurWideTarget.tex, u.uBlurWide);
      this._bindTex(3, tMask, u.uMask);
      this._bindTex(4, tUnder, u.uUnder);
      this._bindTex(5, tWrinkle, u.uWrinkle);
      this._bindTex(6, tFaceIdx, u.uFaceIdx);
      this._bindTex(7, tMakeup, u.uMakeup);
      this._bindTex(8, tDetail, u.uDetail);
      this._bindTex(9, tScene, u.uScene);
      this._bindTex(10, tStereo, u.uStereo);
      gl.uniform2f(u.uTexel, texelX, texelY);
      if (u.uClothesSmooth) gl.uniform1f(u.uClothesSmooth, uniforms.clothesSmooth || 0);
      if (u.uBodySkinSmooth) gl.uniform1f(u.uBodySkinSmooth, uniforms.bodySkinSmooth || 0);
      if (u.uHairGlossGlobal) gl.uniform1f(u.uHairGlossGlobal, uniforms.hairGlossGlobal || 0);
      if (u.uFaceB) gl.uniform4fv(u.uFaceB, this.faceUniforms.b);
      if (u.uFaceE) gl.uniform4fv(u.uFaceE, this.faceUniforms.e);
      if (u.uFaceF) gl.uniform4fv(u.uFaceF, this.faceUniforms.f);
      if (u.uFaceG) gl.uniform4fv(u.uFaceG, this.faceUniforms.g);
      if (u.uFaceH) gl.uniform4fv(u.uFaceH, this.faceUniforms.h);
      if (u.uFaceI) gl.uniform4fv(u.uFaceI, this.faceUniforms.i);
      if (u.uLipPalette) gl.uniform3fv(u.uLipPalette, this.lipPalette);
      if (u.uBlushPalette) gl.uniform3fv(u.uBlushPalette, this.blushPalette);
      this._drawQuad(p);
    }

    // --- Pass 6: LensBlur Bokeh, Studio Light, Glow, Grade, RealGrain (ping → screen) ---
    {
      const p = this.passFinal;
      const u = p.uniforms;
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      gl.viewport(0, 0, this.width, this.height);
      gl.useProgram(p.program);
      this._bindTex(0, this.pingTarget.tex, u.uPrev);
      this._bindTex(1, this.blurTarget.tex, u.uBlur);
      this._bindTex(2, this.blurWideTarget.tex, u.uBlurWide);
      this._bindTex(3, tMask, u.uMask);
      this._bindTex(4, this.sourceTex, u.uSrc);
      this._bindTex(5, tScene, u.uScene);
      this._bindTex(6, this.noiseTex, u.uNoise);
      gl.uniform2f(u.uTexel, texelX, texelY);
      gl.uniform2f(u.uSize, this.width, this.height);
      gl.uniform1f(u.uSplit, split);
      gl.uniform1f(u.uShowOrig, showOriginal ? 1 : 0);
      gl.uniform1f(u.uSeed, seed);
      for (const [key, value] of Object.entries(uniforms)) {
        if (typeof value !== 'number') continue;
        const loc = u[`u${key[0].toUpperCase()}${key.slice(1)}`];
        if (loc) gl.uniform1f(loc, value);
      }
      if (u.uHslBand && uniforms.hslBand) gl.uniform3fv(u.uHslBand, uniforms.hslBand);
      if (u.uBgColor1 && uniforms.bgColor1) gl.uniform3fv(u.uBgColor1, uniforms.bgColor1);
      if (u.uBgColor2 && uniforms.bgColor2) gl.uniform3fv(u.uBgColor2, uniforms.bgColor2);
      this._drawQuad(p);
    }

    gl.flush();
    return true;
  }

  readPixels(width, height, opts) {
    const gl = this.gl;
    if (!gl || this.lost) return null;
    // null when the GPU could not allocate targets this large or lost the context
    if (!this.render({ ...opts, width, height })) return null;
    let buf;
    try {
      buf = new Uint8Array(this.width * this.height * 4);
    } catch {
      return null;
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.readPixels(0, 0, this.width, this.height, gl.RGBA, gl.UNSIGNED_BYTE, buf);
    if (gl.getError() === gl.OUT_OF_MEMORY || gl.isContextLost()) return null;
    const flipped = new Uint8ClampedArray(buf.length);
    const row = this.width * 4;
    for (let y = 0; y < this.height; y++) {
      const src = (this.height - 1 - y) * row;
      flipped.set(buf.subarray(src, src + row), y * row);
    }
    return new ImageData(flipped, this.width, this.height);
  }

  dispose() {
    const gl = this.gl;
    if (!gl || this.lost) return;
    for (const t of [
      this.warpTarget, this.pingTarget, this.pongTarget,
      this.blurTarget, this.blurWideTarget, this.tmpTarget, this.wideTmpTarget, this.medianTarget,
    ]) {
      if (t) { gl.deleteTexture(t.tex); gl.deleteFramebuffer(t.fbo); }
    }
    if (this.warpedMasks) {
      for (const t of this.warpedMasks) { gl.deleteTexture(t.tex); gl.deleteFramebuffer(t.fbo); }
    }
    for (const t of [
      this.sourceTex, this.workTex, this.zeroTex, this.maskTex, this.underTex,
      this.wrinkleTex, this.makeupTex, this.detailTex, this.sceneTex,
      this.faceIdxTex, this.stereoTex, this.noiseTex,
    ]) gl.deleteTexture(t);
    gl.deleteBuffer(this.quadBuf);
    gl.deleteBuffer(this.meshBuf);
    gl.deleteBuffer(this.uvBuf);
    gl.deleteBuffer(this.idxBuf);
    for (const p of [
      this.mesh, this.blur, this.median,
      this.passSpotless, this.passRetouch, this.passBlend, this.passFinal,
    ]) gl.deleteProgram(p.program);
  }
}

/** Map 0..100 style parameters to normalized global uniforms. */
export function buildUniforms(params = {}) {
  const n = (v) => (Number(v) || 0) / 100;
  return {
    exposure: (params.exposure || 0) / 50,
    contrast: n(params.contrast),
    highlights: n(params.highlights),
    shadows: n(params.shadows),
    whites: n(params.whites),
    blacks: n(params.blacks),
    dehaze: n(params.dehaze),
    vibrance: n(params.vibrance),
    textureAmt: n(params.texture),
    temp: n(params.temperature),
    tint: n(params.tint),
    sat: n(params.saturation),
    clarity: n(params.clarity),
    vignette: Math.max(0, n(params.vignette)),
    grain: Math.max(0, n(params.grain)),
    bgBlur: Math.max(0, n(params.bgBlur)),
    bgDim: Math.max(0, n(params.bgDim)),
    bgClean: Math.max(0, n(params.bgClean)),
    studioLight: Math.max(0, n(params.studioLight)),
    studioDir: Math.max(0, Math.min(2, Math.round(Number(params.studioDir) || 0))),
    clothesSmooth: Math.max(0, n(params.clothesSmooth)),
    glow: Math.max(0, n(params.glow)),
    lensBlur: Math.max(0, n(params.lensBlur)),
    bodySkinSmooth: Math.max(0, n(params.bodySkinSmooth)),
    hairGlossGlobal: Math.max(0, n(params.hairGlossGlobal)),
    studioBlendMode: Math.max(0, Math.min(2, Math.round(Number(params.studioBlendMode) || 0))),
    bgReplaceMode: Math.max(0, Math.min(2, Math.round(Number(params.bgReplaceMode) || 0))),
    bgEdgeFeather: Math.max(0, Math.min(1, (Number(params.bgEdgeFeather ?? 50)) / 100)),
    bgColor1: new Float32Array([
      Number(params.bgColorR ?? 0.96), Number(params.bgColorG ?? 0.96), Number(params.bgColorB ?? 0.97),
    ]),
    bgColor2: new Float32Array([
      Number(params.bgColor2R ?? 0.84), Number(params.bgColor2G ?? 0.86), Number(params.bgColor2B ?? 0.90),
    ]),
    hslBand: (() => {
      const arr = new Float32Array(24);
      for (let b = 0; b < 8; b++) {
        arr[b * 3 + 0] = n(params[`hsl_${b}_h`]);
        arr[b * 3 + 1] = n(params[`hsl_${b}_s`]);
        arr[b * 3 + 2] = n(params[`hsl_${b}_l`]);
      }
      return arr;
    })(),
  };
}
