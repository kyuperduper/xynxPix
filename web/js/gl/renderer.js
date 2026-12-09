/**
 * XynxPix WebGL2 renderer.
 *
 * Pipeline per frame:
 *   1. grid mesh warp  → warp texture (RGBA8, target size)
 *   2. quarter-res 3x3 median → median texture (HL-freq base)
 *      quarter-res separable gaussian → blur texture
 *   3. composite (masks + skin + eyes + grade + grain + compare split) → canvas / FBO
 *
 * All geometry math lives in ../core/warp.js so it can be unit tested in node.
 */
import {
  FULLSCREEN_VERT, MESH_VERT, MESH_FRAG, BLUR_FRAG, MEDIAN_FRAG, COMPOSITE_FRAG,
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

function makeTarget(gl, w, h) {
  const tex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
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

/**
 * Deterministic 1024x1024 RGB uniform noise for RealGrain (the original
 * samples a 1024² noise texture; its contents are not recovered).
 */
export function buildNoisePixels(size = NOISE_SIZE, seed = 0x9e3779b9) {
  const px = new Uint8Array(size * size * 4);
  let a = seed >>> 0;
  for (let i = 0; i < px.length; i += 4) {
    for (let c = 0; c < 3; c++) {
      // mulberry32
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

const UNIFORM_NAMES = [
  'uWarp', 'uBlur', 'uBlurWide', 'uMedian', 'uMask', 'uUnder', 'uWrinkle', 'uFaceIdx', 'uSrc',
  'uMakeup', 'uDetail', 'uScene', 'uNoise',
  'uTexel', 'uSize', 'uSplit', 'uShowOrig', 'uSeed',
  'uExposure', 'uContrast', 'uHighlights', 'uShadows', 'uTemp', 'uTint', 'uSat',
  'uClarity', 'uVignette', 'uGrain',
  'uBgBlur', 'uBgDim', 'uBgClean', 'uStudioLight', 'uStudioDir', 'uClothesSmooth',
  'uFaceA', 'uFaceB', 'uFaceC', 'uFaceD', 'uFaceE', 'uFaceF',
  'uLipPalette', 'uBlushPalette',
];

export const MAX_FACES = 6;

function emptyFaceUniforms() {
  return {
    a: new Float32Array(MAX_FACES * 4),
    b: new Float32Array(MAX_FACES * 4),
    c: new Float32Array(MAX_FACES * 4),
    d: new Float32Array(MAX_FACES * 4),
    e: new Float32Array(MAX_FACES * 4),
    f: new Float32Array(MAX_FACES * 4),
  };
}

/**
 * Pack one parameter set per person into the six vec4 arrays the shader uses.
 * A = smooth, texture, tone, redness
 * B = dark circles, eye brightness, eye clarity, teeth
 * C = blemish, nasolabial, eye wrinkles, neck wrinkles
 * D = double chin, spare x3
 * E = lip colour index, lip makeup, blush, blush tone index
 * F = eye shadow, lash line, stray hair, glasses glare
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
    out.e[i * 4 + 0] = idx(p.lipColor, LIP_COLORS.length - 1);
    out.e[i * 4 + 1] = n(p.lipMakeup);
    out.e[i * 4 + 2] = n(p.blush);
    out.e[i * 4 + 3] = idx(p.blushTone, BLUSH_TONES.length - 1);
    out.f[i * 4 + 0] = n(p.eyeMakeup);
    out.f[i * 4 + 1] = n(p.lashLine);
    out.f[i * 4 + 2] = n(p.strayHair);
    out.f[i * 4 + 3] = n(p.glassesGlare);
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
    if (!gl) return;
    this.width = 0;
    this.height = 0;
    this.sourceTex = makeTexture(gl);
    this.maskTex = makeTexture(gl);
    this.underTex = makeTexture(gl);
    this.wrinkleTex = makeTexture(gl);
    this.makeupTex = makeTexture(gl);
    this.detailTex = makeTexture(gl);
    this.sceneTex = makeTexture(gl);
    this.faceIdxTex = makeTexture(gl);
    this.noiseTex = makeNoiseTexture(gl);
    this.faceUniforms = emptyFaceUniforms();
    this.lipPalette = paletteFloat32(LIP_COLORS);
    this.blushPalette = paletteFloat32(BLUSH_TONES);
    this.warpTarget = null;
    this.blurTarget = null;
    this.blurWideTarget = null;
    this.tmpTarget = null;
    this.wideTmpTarget = null;
    this.medianTarget = null;

    this.mesh = program(gl, MESH_VERT, MESH_FRAG, ['aPos', 'aUv'], ['uTex']);
    this.blur = program(gl, FULLSCREEN_VERT, BLUR_FRAG, ['aPos'], ['uTex', 'uStep']);
    this.median = program(gl, FULLSCREEN_VERT, MEDIAN_FRAG, ['aPos'], ['uTex', 'uStep']);
    this.comp = program(gl, FULLSCREEN_VERT, COMPOSITE_FRAG, ['aPos'], UNIFORM_NAMES);

    // fullscreen triangle strip quad (-1..1)
    this.quad = new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]);
    this.quadBuf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quadBuf);
    gl.bufferData(gl.ARRAY_BUFFER, this.quad, gl.STATIC_DRAW);

    this.meshBuf = gl.createBuffer();
    this.uvBuf = gl.createBuffer();
    this.idxBuf = gl.createBuffer();
    this.meshIndexCount = 0;
    this.maskCanvas = null;
    this.hasSource = false;
    // Warped copies of the mask textures (rendered through the same
    // mesh as the image so corrections follow the warp instead of
    // being sampled in unwarped coordinates).
    this.warpedMasks = null;
    this._maskSize = 512;
    this._maskWarpDirty = true;
  }

  get ready() {
    return !!this.gl && this.ok && this.hasSource;
  }

  setSource(bitmap) {
    const gl = this.gl;
    if (!gl) return;
    // No row flip on upload: the mesh pass writes image row 0 at the bottom of
    // the warp target and the composite pass reads that back as the top of the
    // screen, which keeps the canvas upright and the masks aligned with it.
    gl.bindTexture(gl.TEXTURE_2D, this.sourceTex);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, bitmap);
    this.hasSource = true;
  }

  /**
   * Upload the auto masks.
   * @param {HTMLCanvasElement} source  R skin, G eyes, B teeth
   * @param {HTMLCanvasElement} under   R under-eye, G under-chin shadow
   * @param {HTMLCanvasElement} [wrinkle] R nasolabial, G eye wrinkles, B neck wrinkles
   * @param {HTMLCanvasElement} [faceIdx] per-person index code
   * @param {HTMLCanvasElement} [makeup] R lips, G blush, B eyelid
   * @param {HTMLCanvasElement} [detail] R stray hair, G glasses, B lash line
   * @param {HTMLCanvasElement} [scene]  R person matte, G hair, B clothes
   */
  setMaskTexture(source, under, wrinkle, faceIdx, makeup, detail, scene) {
    const gl = this.gl;
    if (!gl || !source) return;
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
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0);
  }

  /** Per-person parameter arrays (see buildFaceUniforms). */
  setFaceUniforms(faceUniforms) {
    if (faceUniforms) this.faceUniforms = faceUniforms;
  }

  /** Upload the warp mesh (positions in clip space, uvs, indices). */
  setWarpMesh({ positions, uvs, indices }) {
    const gl = this.gl;
    if (!gl) return;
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
    if (this.warpedMasks && this.warpedMasks[0].w === this._maskSize) return;
    if (this.warpedMasks) {
      for (const t of this.warpedMasks) {
        gl.deleteTexture(t.tex);
        gl.deleteFramebuffer(t.fbo);
      }
    }
    this.warpedMasks = [];
    for (let i = 0; i < 7; i++) {
      this.warpedMasks.push(makeTarget(gl, this._maskSize, this._maskSize));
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
    if (this.width === w && this.height === h && this.warpTarget) return;
    this.width = w;
    this.height = h;
    this.canvas.width = w;
    this.canvas.height = h;
    const drop = (t) => { if (t) { gl.deleteTexture(t.tex); gl.deleteFramebuffer(t.fbo); } };
    drop(this.warpTarget);
    drop(this.blurTarget);
    drop(this.blurWideTarget);
    drop(this.tmpTarget);
    drop(this.wideTmpTarget);
    drop(this.medianTarget);
    this.warpTarget = makeTarget(gl, w, h);
    const bw = Math.max(2, Math.round(w / 4));
    const bh = Math.max(2, Math.round(h / 4));
    this.tmpTarget = makeTarget(gl, bw, bh);
    this.blurTarget = makeTarget(gl, bw, bh);
    this.wideTmpTarget = makeTarget(gl, bw, bh);
    this.blurWideTarget = makeTarget(gl, bw, bh);
    this.medianTarget = makeTarget(gl, bw, bh);
  }

  _drawQuad() {
    const gl = this.gl;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quadBuf);
    gl.enableVertexAttribArray(this.comp.attributes.aPos);
    gl.vertexAttribPointer(this.comp.attributes.aPos, 2, gl.FLOAT, false, 0, 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }

  /**
   * Render one frame.
   * @param {object} o
   * @param {number} o.width target width in px
   * @param {number} o.height target height in px
   * @param {object} o.uniforms normalized uniforms from buildUniforms()
   * @param {number} o.split 0..1 divider x (0 = compare off)
   * @param {boolean} o.showOriginal
   * @param {number} o.seed grain seed
   */
  render({ width, height, uniforms, split = 0, showOriginal = false, seed = 0 }) {
    const gl = this.gl;
    if (!gl || !this.hasSource) return false;
    this._ensureSize(Math.max(2, Math.round(width)), Math.max(2, Math.round(height)));

    gl.disable(gl.BLEND);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.SCISSOR_TEST);

    // --- pass 1: mesh warp ---
    this._drawMeshInto(this.sourceTex, this.warpTarget);

    // --- pass 1b: warp the mask textures with the same mesh so the
    // composite samples corrections at the warped positions ---
    if (this._maskWarpDirty && this.meshIndexCount > 0) {
      this._ensureWarpedMasks();
      const srcs = [
        this.maskTex, this.underTex, this.wrinkleTex, this.faceIdxTex,
        this.makeupTex, this.detailTex, this.sceneTex,
      ];
      for (let i = 0; i < 7; i++) this._drawMeshInto(srcs[i], this.warpedMasks[i]);
      this._maskWarpDirty = false;
    }
    const wm = this.warpedMasks && !this._maskWarpDirty ? this.warpedMasks : null;

    // --- pass 2a: quarter-res 3x3 median (Evoto MedianBlur3x3), the
    // base layer of the high/low frequency retouch ---
    gl.useProgram(this.median.program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.medianTarget.fbo);
    gl.viewport(0, 0, this.medianTarget.w, this.medianTarget.h);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.warpTarget.tex);
    gl.uniform1i(this.median.uniforms.uTex, 0);
    gl.uniform2f(
      this.median.uniforms.uStep,
      EVOTO_CONSTS.medianInterval / this.medianTarget.w,
      EVOTO_CONSTS.medianInterval / this.medianTarget.h,
    );
    this._drawQuad();

    // --- pass 2b: quarter-res separable blur ---
    gl.useProgram(this.blur.program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.tmpTarget.fbo);
    gl.viewport(0, 0, this.tmpTarget.w, this.tmpTarget.h);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.warpTarget.tex);
    gl.uniform1i(this.blur.uniforms.uTex, 0);
    gl.uniform2f(this.blur.uniforms.uStep, 1 / this.tmpTarget.w, 0);
    this._drawQuad();

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.blurTarget.fbo);
    gl.viewport(0, 0, this.blurTarget.w, this.blurTarget.h);
    gl.bindTexture(gl.TEXTURE_2D, this.tmpTarget.tex);
    gl.uniform2f(this.blur.uniforms.uStep, 0, 1 / this.blurTarget.h);
    this._drawQuad();

    // a second, much wider blur of the low frequency: catches broad fold and
    // neck-crease shadows, used by the wrinkle treatment (texture stays intact)
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.wideTmpTarget.fbo);
    gl.viewport(0, 0, this.wideTmpTarget.w, this.wideTmpTarget.h);
    gl.bindTexture(gl.TEXTURE_2D, this.blurTarget.tex);
    gl.uniform2f(this.blur.uniforms.uStep, 1 / this.wideTmpTarget.w, 0);
    this._drawQuad();

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.blurWideTarget.fbo);
    gl.viewport(0, 0, this.blurWideTarget.w, this.blurWideTarget.h);
    gl.bindTexture(gl.TEXTURE_2D, this.wideTmpTarget.tex);
    gl.uniform2f(this.blur.uniforms.uStep, 0, 1 / this.blurWideTarget.h);
    this._drawQuad();

    // --- pass 3: composite to canvas ---
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.width, this.height);
    gl.useProgram(this.comp.program);
    const u = this.comp.uniforms;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.warpTarget.tex);
    gl.uniform1i(u.uWarp, 0);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, this.blurTarget.tex);
    gl.uniform1i(u.uBlur, 1);
    gl.activeTexture(gl.TEXTURE2);
    gl.bindTexture(gl.TEXTURE_2D, wm ? wm[0].tex : this.maskTex);
    gl.uniform1i(u.uMask, 2);
    gl.activeTexture(gl.TEXTURE3);
    gl.bindTexture(gl.TEXTURE_2D, this.sourceTex);
    gl.uniform1i(u.uSrc, 3);
    gl.activeTexture(gl.TEXTURE4);
    gl.bindTexture(gl.TEXTURE_2D, wm ? wm[1].tex : this.underTex);
    gl.uniform1i(u.uUnder, 4);
    gl.activeTexture(gl.TEXTURE5);
    gl.bindTexture(gl.TEXTURE_2D, wm ? wm[2].tex : this.wrinkleTex);
    gl.uniform1i(u.uWrinkle, 5);
    gl.activeTexture(gl.TEXTURE6);
    gl.bindTexture(gl.TEXTURE_2D, wm ? wm[3].tex : this.faceIdxTex);
    gl.uniform1i(u.uFaceIdx, 6);
    gl.activeTexture(gl.TEXTURE7);
    gl.bindTexture(gl.TEXTURE_2D, this.blurWideTarget.tex);
    gl.uniform1i(u.uBlurWide, 7);
    gl.activeTexture(gl.TEXTURE8);
    gl.bindTexture(gl.TEXTURE_2D, wm ? wm[4].tex : this.makeupTex);
    gl.uniform1i(u.uMakeup, 8);
    gl.activeTexture(gl.TEXTURE9);
    gl.bindTexture(gl.TEXTURE_2D, wm ? wm[5].tex : this.detailTex);
    gl.uniform1i(u.uDetail, 9);
    gl.activeTexture(gl.TEXTURE10);
    gl.bindTexture(gl.TEXTURE_2D, wm ? wm[6].tex : this.sceneTex);
    gl.uniform1i(u.uScene, 10);
    gl.activeTexture(gl.TEXTURE11);
    gl.bindTexture(gl.TEXTURE_2D, this.noiseTex);
    gl.uniform1i(u.uNoise, 11);
    gl.activeTexture(gl.TEXTURE12);
    gl.bindTexture(gl.TEXTURE_2D, this.medianTarget.tex);
    gl.uniform1i(u.uMedian, 12);
    if (u.uFaceA) gl.uniform4fv(u.uFaceA, this.faceUniforms.a);
    if (u.uFaceB) gl.uniform4fv(u.uFaceB, this.faceUniforms.b);
    if (u.uFaceC) gl.uniform4fv(u.uFaceC, this.faceUniforms.c);
    if (u.uFaceD) gl.uniform4fv(u.uFaceD, this.faceUniforms.d);
    if (u.uFaceE) gl.uniform4fv(u.uFaceE, this.faceUniforms.e);
    if (u.uFaceF) gl.uniform4fv(u.uFaceF, this.faceUniforms.f);
    if (u.uLipPalette) gl.uniform3fv(u.uLipPalette, this.lipPalette);
    if (u.uBlushPalette) gl.uniform3fv(u.uBlushPalette, this.blushPalette);

    gl.uniform2f(u.uTexel, 1 / this.width, 1 / this.height);
    gl.uniform2f(u.uSize, this.width, this.height);
    gl.uniform1f(u.uSplit, split);
    gl.uniform1f(u.uShowOrig, showOriginal ? 1 : 0);
    gl.uniform1f(u.uSeed, seed);
    for (const [key, value] of Object.entries(uniforms)) {
      const loc = u[`u${key[0].toUpperCase()}${key.slice(1)}`];
      if (loc) gl.uniform1f(loc, value);
    }

    gl.disable(gl.BLEND);
    this._drawQuad();
    gl.flush();
    return true;
  }

  /** Render at target size and return RGBA pixels (top-down rows). */
  readPixels(width, height, opts) {
    const gl = this.gl;
    if (!gl) return null;
    this.render({ ...opts, width, height });
    const buf = new Uint8Array(this.width * this.height * 4);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.readPixels(0, 0, this.width, this.height, gl.RGBA, gl.UNSIGNED_BYTE, buf);
    // WebGL origin is bottom-left → flip vertically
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
    if (!gl) return;
    for (const t of [this.warpTarget, this.blurTarget, this.blurWideTarget, this.tmpTarget, this.wideTmpTarget, this.medianTarget]) {
      if (t) { gl.deleteTexture(t.tex); gl.deleteFramebuffer(t.fbo); }
    }
    if (this.warpedMasks) {
      for (const t of this.warpedMasks) { gl.deleteTexture(t.tex); gl.deleteFramebuffer(t.fbo); }
    }
    gl.deleteTexture(this.sourceTex);
    gl.deleteTexture(this.maskTex);
    gl.deleteTexture(this.underTex);
    gl.deleteTexture(this.wrinkleTex);
    gl.deleteTexture(this.makeupTex);
    gl.deleteTexture(this.detailTex);
    gl.deleteTexture(this.sceneTex);
    gl.deleteTexture(this.faceIdxTex);
    gl.deleteTexture(this.noiseTex);
    gl.deleteBuffer(this.quadBuf);
    gl.deleteBuffer(this.meshBuf);
    gl.deleteBuffer(this.uvBuf);
    gl.deleteBuffer(this.idxBuf);
    gl.deleteProgram(this.mesh.program);
    gl.deleteProgram(this.blur.program);
    gl.deleteProgram(this.median.program);
    gl.deleteProgram(this.comp.program);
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
  };
}
