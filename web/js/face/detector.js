/**
 * Face detection via MediaPipe FaceLandmarker, bundled locally (no CDN).
 * WASM + model are served from web/vendor/, so the app also works offline.
 */
import { FaceLandmarker, FilesetResolver } from '../../vendor/mediapipe/vision_bundle.mjs';

const WASM_DIR = new URL('../../vendor/mediapipe/wasm', import.meta.url).href;
const MODEL_URL = new URL('../../vendor/models/face_landmarker.task', import.meta.url).href;

export class FaceDetector {
  constructor({ maxFaces = 32, maxSide = 1280 } = {}) {
    this.maxFaces = maxFaces;
    this.maxSide = maxSide;
    this.landmarker = null;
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
        const make = (delegate) => FaceLandmarker.createFromOptions(fileset, {
          baseOptions: { modelAssetPath: MODEL_URL, delegate },
          runningMode: 'IMAGE',
          numFaces: this.maxFaces,
          outputFaceBlendshapes: false,
          outputFacialTransformationMatrixes: false,
        });
        try {
          this.landmarker = await make('GPU');
          this.delegate = 'GPU';
        } catch {
          this.landmarker = await make('CPU');
          this.delegate = 'CPU';
        }
        this.status = 'ready';
        this.loadMs = Math.round(performance.now() - t0);
      } catch (err) {
        this.status = 'failed';
        this.error = err instanceof Error ? err.message : String(err);
        this._loading = null; // allow a later retry (e.g. transient model fetch)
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
   * @returns {Promise<{faces: Array<Array<{x:number,y:number,z:number}>>, ms:number}>}
   */
  async detect(source) {
    // Prefer native C++ ONNX Runtime (DirectML / CUDA / CPU) when running inside hybrid desktop
    if (typeof window !== 'undefined' && typeof window.xynxPixNative?.detectFaces === 'function') {
      try {
        const t0 = performance.now();
        const input = this._prepare(source);
        const ctx = input.getContext('2d', { willReadFrequently: true });
        const imgData = ctx.getImageData(0, 0, input.width, input.height);
        const res = await window.xynxPixNative.detectFaces({
          rgba: new Uint8Array(imgData.data.buffer),
          width: input.width,
          height: input.height,
          maxFaces: this.maxFaces,
        });
        if (res && res.ok && Array.isArray(res.faces)) {
          this.lastDetectMs = Math.round(performance.now() - t0);
          return { faces: res.faces, ms: this.lastDetectMs, delegate: res.provider || 'ONNX-Native' };
        }
      } catch {
        // Fall back to MediaPipe WASM/WebGL transparently
      }
    }
    if (this.status === 'idle') await this.init();
    if (this.status !== 'ready' || !this.landmarker) return { faces: [], ms: 0, error: this.error };
    const t0 = performance.now();
    const input = this._prepare(source);
    const result = this.landmarker.detect(input);
    this.lastDetectMs = Math.round(performance.now() - t0);
    const faces = (result?.faceLandmarks || [])
      .filter((f) => Array.isArray(f) && f.length >= 400)
      .map((f) => f.map((p) => ({ x: p.x, y: p.y, z: p.z || 0 })));
    return { faces, ms: this.lastDetectMs, delegate: this.delegate };
  }

  dispose() {
    try { this.landmarker?.close?.(); } catch { /* ignore */ }
    this.landmarker = null;
    this.status = 'idle';
  }
}

/** Sort faces by bounding-box area (largest first). */
export function sortFacesByArea(faces) {
  const area = (f) => {
    let x0 = 1, y0 = 1, x1 = 0, y1 = 0;
    for (const p of f) {
      if (p.x < x0) x0 = p.x;
      if (p.y < y0) y0 = p.y;
      if (p.x > x1) x1 = p.x;
      if (p.y > y1) y1 = p.y;
    }
    return Math.max(0, x1 - x0) * Math.max(0, y1 - y0);
  };
  return [...faces].sort((a, b) => area(b) - area(a));
}
