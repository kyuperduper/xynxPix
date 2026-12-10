/**
 * Person / background segmentation via MediaPipe ImageSegmenter
 * (selfie_multiclass_256x256), bundled locally.
 *
 * Returns per-pixel 0..1 coverage for:
 *   person  = 1 - background
 *   hair    = class 1 (hair)
 *   clothes = class 4 (clothes)
 * The renderer uses `person` as a soft matte for the background tools (blur,
 * tone, studio light) and `clothes` for the fabric smoothing.
 *
 * Class order of selfie_multiclass_256x256:
 *   0 background · 1 hair · 2 body-skin · 3 face-skin · 4 clothes · 5 others
 */
import { ImageSegmenter, FilesetResolver } from '../../vendor/mediapipe/vision_bundle.mjs';

const WASM_DIR = new URL('../../vendor/mediapipe/wasm', import.meta.url).href;
const MODEL_URL = new URL('../../vendor/models/selfie_multiclass_256x256.tflite', import.meta.url).href;

const BG = 0;
const HAIR = 1;
const BODY_SKIN = 2;
const FACE_SKIN = 3;
const CLOTHES = 4;

export class PersonSegmenter {
  constructor({ maxSide = 768 } = {}) {
    this.maxSide = maxSide;
    this.segmenter = null;
    this.delegate = null;
    this.status = 'idle'; // idle | loading | ready | failed
    this.error = null;
    this.loadMs = 0;
    this.lastDetectMs = 0;
    this._loading = null;
  }

  get ready() {
    return this.status === 'ready';
  }

  async init() {
    if (this.status === 'ready') return this;
    if (this._loading) return this._loading;
    this._loading = (async () => {
      this.status = 'loading';
      const t0 = performance.now();
      try {
        const fileset = await FilesetResolver.forVisionTasks(WASM_DIR);
        const make = (delegate) => ImageSegmenter.createFromOptions(fileset, {
          baseOptions: { modelAssetPath: MODEL_URL, delegate },
          runningMode: 'IMAGE',
          outputCategoryMask: false,
          outputConfidenceMasks: true,
        });
        try {
          this.segmenter = await make('GPU');
          this.delegate = 'GPU';
        } catch {
          this.segmenter = await make('CPU');
          this.delegate = 'CPU';
        }
        this.status = 'ready';
        this.loadMs = Math.round(performance.now() - t0);
      } catch (err) {
        this.status = 'failed';
        this.error = err instanceof Error ? err.message : String(err);
        this._loading = null;
        throw err;
      }
      return this;
    })();
    return this._loading;
  }

  _prepare(source) {
    const w = source.width || source.naturalWidth || 0;
    const h = source.height || source.naturalHeight || 0;
    const scale = Math.min(1, this.maxSide / Math.max(w, h));
    if (scale >= 1 && typeof HTMLCanvasElement !== 'undefined' && source instanceof HTMLCanvasElement) {
      return source;
    }
    const canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(w * scale));
    canvas.height = Math.max(1, Math.round(h * scale));
    const ctx = canvas.getContext('2d');
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(source, 0, 0, canvas.width, canvas.height);
    return canvas;
  }

  /**
   * @param {ImageBitmap|HTMLImageElement|HTMLCanvasElement} source
   * @returns {Promise<{width:number,height:number,person:Float32Array,hair:Float32Array,clothes:Float32Array,coverage:number}|null>}
   */
  async segment(source) {
    if (this.status === 'idle') await this.init();
    if (this.status !== 'ready' || !this.segmenter) return null;
    const t0 = performance.now();
    const input = this._prepare(source);
    let result = null;
    try {
      result = this.segmenter.segment(input);
      const masks = result?.confidenceMasks || [];
      if (masks.length < 5) return null;
      const width = masks[0].width;
      const height = masks[0].height;
      const n = width * height;
      const bg = masks[BG].getAsFloat32Array();
      const hair = masks[HAIR].getAsFloat32Array();
      const bodySkin = masks[BODY_SKIN].getAsFloat32Array();
      const faceSkin = masks[FACE_SKIN].getAsFloat32Array();
      const clothes = masks[CLOTHES].getAsFloat32Array();
      const person = new Float32Array(n);
      const hairOut = new Float32Array(n);
      const bodySkinOut = new Float32Array(n);
      const faceSkinOut = new Float32Array(n);
      const clothesOut = new Float32Array(n);
      let covered = 0;
      for (let i = 0; i < n; i++) {
        const p = 1 - (bg[i] || 0);
        person[i] = p;
        hairOut[i] = hair[i] || 0;
        bodySkinOut[i] = bodySkin[i] || 0;
        faceSkinOut[i] = faceSkin[i] || 0;
        clothesOut[i] = clothes[i] || 0;
        if (p > 0.5) covered += 1;
      }
      this.lastDetectMs = Math.round(performance.now() - t0);
      const coverage = n ? covered / n : 0;
      if (coverage < 0.02) return null; // nothing person-like → no matte
      return {
        width, height, person, hair: hairOut, clothes: clothesOut,
        bodySkin: bodySkinOut, faceSkin: faceSkinOut, coverage,
      };
    } finally {
      try { result?.close?.(); } catch { /* ignore */ }
    }
  }

  dispose() {
    try { this.segmenter?.close?.(); } catch { /* ignore */ }
    this.segmenter = null;
    this.status = 'idle';
  }
}
