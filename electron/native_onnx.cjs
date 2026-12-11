/**
 * Native C++ ONNX Runtime 32-face detection bridge for XynxPixGo (Electron).
 *
 * Uses `onnxruntime-node` when available with hardware execution providers:
 *   - Windows (`win32`): DirectML (`dml`), CUDA (`cuda`), CPU fallback
 *   - macOS (`darwin`):  CoreML (`coreml`), CPU fallback
 *   - Linux (`linux`):   CUDA (`cuda`), CPU fallback
 *
 * If `onnxruntime-node` or open-source ONNX models (`face_detector.onnx`,
 * `face_mesh.onnx`) are not installed, returns `{ ok: false, reason }` so
 * the renderer transparently falls back to bundled MediaPipe WASM/WebGL.
 */
'use strict';

const fs = require('node:fs');
const path = require('node:path');

const MAX_FACES_CAP = 32;

function selectExecutionProviders(platform = process.platform) {
  if (platform === 'win32') return ['dml', 'cuda', 'cpu'];
  if (platform === 'darwin') return ['coreml', 'cpu'];
  return ['cuda', 'cpu'];
}

function sigmoid(x) {
  if (x >= 0) {
    const z = Math.exp(-x);
    return 1 / (1 + z);
  }
  const z = Math.exp(x);
  return z / (1 + z);
}

/**
 * Generates MediaPipe BlazeFace SSD anchors.
 * Supports 128x128 short-range (896 anchors) and 192x192 back/full-range (2304 anchors).
 */
function generateBlazeFaceAnchors(inputSize = 128) {
  const anchors = [];
  if (inputSize === 192) {
    // BlazeFace full-range (192x192, stride 4, 1 anchor per cell -> 48*48 = 2304)
    const grid = 48;
    for (let y = 0; y < grid; y++) {
      for (let x = 0; x < grid; x++) {
        anchors.push({ cx: (x + 0.5) / grid, cy: (y + 0.5) / grid });
      }
    }
    return anchors;
  }
  // BlazeFace short-range (128x128: stride 8 with 2 anchors -> 512, stride 16 with 6 anchors -> 384; total 896)
  const layers = [
    { grid: 16, count: 2 },
    { grid: 8, count: 6 },
  ];
  for (const { grid, count } of layers) {
    for (let y = 0; y < grid; y++) {
      for (let x = 0; x < grid; x++) {
        const cx = (x + 0.5) / grid;
        const cy = (y + 0.5) / grid;
        for (let k = 0; k < count; k++) anchors.push({ cx, cy });
      }
    }
  }
  return anchors;
}

function boxIoU(a, b) {
  const x0 = Math.max(a.x0, b.x0);
  const y0 = Math.max(a.y0, b.y0);
  const x1 = Math.min(a.x1, b.x1);
  const y1 = Math.min(a.y1, b.y1);
  const inter = Math.max(0, x1 - x0) * Math.max(0, y1 - y0);
  if (inter <= 0) return 0;
  const areaA = Math.max(0, a.x1 - a.x0) * Math.max(0, a.y1 - a.y0);
  const areaB = Math.max(0, b.x1 - b.x0) * Math.max(0, b.y1 - b.y0);
  const denom = areaA + areaB - inter;
  return denom > 0 ? inter / denom : 0;
}

/**
 * Greedy Non-Maximum Suppression keeping up to `maxFaces` boxes sorted by score.
 */
function nmsBoxes(boxes, iouThreshold = 0.3, maxFaces = MAX_FACES_CAP) {
  const cap = Math.max(1, Math.min(MAX_FACES_CAP, maxFaces | 0));
  const sorted = [...boxes].sort((a, b) => b.score - a.score);
  const kept = [];
  for (const box of sorted) {
    if (kept.length >= cap) break;
    let suppressed = false;
    for (const prev of kept) {
      if (boxIoU(box, prev) > iouThreshold) {
        suppressed = true;
        break;
      }
    }
    if (!suppressed) kept.push(box);
  }
  return kept;
}

/**
 * Decodes raw BlazeFace regressor/classifier tensors into normalized [0..1] boxes.
 */
function decodeBlazeFaceBoxes(rawBoxes, rawScores, {
  inputSize = 128,
  scoreThreshold = 0.55,
  maxFaces = MAX_FACES_CAP,
  boxStride = 16,
  scaleX = 1,
  scaleY = 1,
  padX = 0,
  padY = 0,
} = {}) {
  const anchors = generateBlazeFaceAnchors(inputSize);
  const count = Math.min(anchors.length, rawScores.length, Math.floor(rawBoxes.length / boxStride));
  const candidates = [];

  for (let i = 0; i < count; i++) {
    const score = sigmoid(rawScores[i]);
    if (score < scoreThreshold) continue;
    const base = i * boxStride;
    const a = anchors[i];
    const cx = a.cx + rawBoxes[base + 0] / inputSize;
    const cy = a.cy + rawBoxes[base + 1] / inputSize;
    const w = Math.abs(rawBoxes[base + 2]) / inputSize;
    const h = Math.abs(rawBoxes[base + 3]) / inputSize;
    if (w < 0.015 || h < 0.015) continue;

    // Undo letterbox padding back to original image normalized coordinates
    const x0 = Math.max(0, Math.min(1, ((cx - w * 0.5) - padX) / scaleX));
    const y0 = Math.max(0, Math.min(1, ((cy - h * 0.5) - padY) / scaleY));
    const x1 = Math.max(0, Math.min(1, ((cx + w * 0.5) - padX) / scaleX));
    const y1 = Math.max(0, Math.min(1, ((cy + h * 0.5) - padY) / scaleY));
    if (x1 - x0 < 0.01 || y1 - y0 < 0.01) continue;
    candidates.push({ x0, y0, x1, y1, score });
  }

  return nmsBoxes(candidates, 0.3, maxFaces);
}

/**
 * Resizes an RGBA buffer into a letterboxed RGB Float32Array (NCHW or NHWC)
 * normalized to either [-1, 1] or [0, 1].
 */
function preprocessLetterboxRGBA(rgba, srcW, srcH, dstSize, { layout = 'NHWC', signedRange = true } = {}) {
  const scale = Math.min(dstSize / srcW, dstSize / srcH);
  const scaledW = Math.max(1, Math.round(srcW * scale));
  const scaledH = Math.max(1, Math.round(srcH * scale));
  const offsetX = Math.floor((dstSize - scaledW) * 0.5);
  const offsetY = Math.floor((dstSize - scaledH) * 0.5);
  const plane = dstSize * dstSize;
  const out = new Float32Array(plane * 3);

  for (let y = 0; y < scaledH; y++) {
    const sy = Math.min(srcH - 1, Math.floor((y + 0.5) / scale));
    const dy = y + offsetY;
    for (let x = 0; x < scaledW; x++) {
      const sx = Math.min(srcW - 1, Math.floor((x + 0.5) / scale));
      const dx = x + offsetX;
      const si = (sy * srcW + sx) * 4;
      let r = rgba[si] / 255;
      let g = rgba[si + 1] / 255;
      let b = rgba[si + 2] / 255;
      if (signedRange) {
        r = r * 2 - 1;
        g = g * 2 - 1;
        b = b * 2 - 1;
      }
      if (layout === 'NCHW') {
        const pi = dy * dstSize + dx;
        out[pi] = r;
        out[plane + pi] = g;
        out[plane * 2 + pi] = b;
      } else {
        const di = (dy * dstSize + dx) * 3;
        out[di] = r;
        out[di + 1] = g;
        out[di + 2] = b;
      }
    }
  }

  return {
    data: out,
    dims: layout === 'NCHW' ? [1, 3, dstSize, dstSize] : [1, dstSize, dstSize, 3],
    scaleX: scaledW / dstSize,
    scaleY: scaledH / dstSize,
    padX: offsetX / dstSize,
    padY: offsetY / dstSize,
  };
}

/**
 * Crops a square ROI around a normalized face box and resizes to `dstSize x dstSize`.
 */
function cropFaceRoiRGBA(rgba, srcW, srcH, box, dstSize, { layout = 'NHWC', expand = 1.45 } = {}) {
  const bw = (box.x1 - box.x0) * srcW;
  const bh = (box.y1 - box.y0) * srcH;
  const side = Math.max(8, Math.max(bw, bh) * expand);
  const cx = (box.x0 + box.x1) * 0.5 * srcW;
  const cy = (box.y0 + box.y1) * 0.5 * srcH;
  const rx0 = cx - side * 0.5;
  const ry0 = cy - side * 0.5;
  const plane = dstSize * dstSize;
  const out = new Float32Array(plane * 3);

  for (let y = 0; y < dstSize; y++) {
    const sy = Math.max(0, Math.min(srcH - 1, Math.round(ry0 + ((y + 0.5) / dstSize) * side)));
    for (let x = 0; x < dstSize; x++) {
      const sx = Math.max(0, Math.min(srcW - 1, Math.round(rx0 + ((x + 0.5) / dstSize) * side)));
      const si = (sy * srcW + sx) * 4;
      const r = rgba[si] / 255;
      const g = rgba[si + 1] / 255;
      const b = rgba[si + 2] / 255;
      if (layout === 'NCHW') {
        const pi = y * dstSize + x;
        out[pi] = r;
        out[plane + pi] = g;
        out[plane * 2 + pi] = b;
      } else {
        const di = (y * dstSize + x) * 3;
        out[di] = r;
        out[di + 1] = g;
        out[di + 2] = b;
      }
    }
  }

  return {
    data: out,
    dims: layout === 'NCHW' ? [1, 3, dstSize, dstSize] : [1, dstSize, dstSize, 3],
    rx0,
    ry0,
    side,
  };
}

function inspectInputSpec(session, fallbackSize) {
  const name = session.inputNames[0];
  const meta = session.inputMetadata?.[name] || session.inputMetadata?.[0];
  const dims = Array.isArray(meta?.dimensions) ? meta.dimensions : [];
  if (dims.length === 4 && dims[1] === 3) {
    const size = Number(dims[2]) > 0 ? Number(dims[2]) : fallbackSize;
    return { name, layout: 'NCHW', size };
  }
  const size = dims.length === 4 && Number(dims[1]) > 0 ? Number(dims[1]) : fallbackSize;
  return { name, layout: 'NHWC', size };
}

class NativeOnnxFaceEngine {
  constructor(resolveModelsDir) {
    this.resolveModelsDir = resolveModelsDir;
    this.ort = null;
    this.detSession = null;
    this.meshSession = null;
    this.provider = null;
    this.loadedDir = null;
    this.lastError = null;
  }

  _tryLoadOrt() {
    if (this.ort) return this.ort;
    try {
      this.ort = require('onnxruntime-node');
      return this.ort;
    } catch (err) {
      this.lastError = `onnxruntime-node unavailable (${err && err.code || 'not installed'})`;
      return null;
    }
  }

  status() {
    const dir = this.resolveModelsDir ? this.resolveModelsDir() : null;
    const hasDet = Boolean(dir && fs.existsSync(path.join(dir, 'face_detector.onnx')));
    const hasMesh = Boolean(dir && fs.existsSync(path.join(dir, 'face_mesh.onnx')));
    const ortLoaded = Boolean(this._tryLoadOrt());
    return {
      ok: true,
      available: ortLoaded && hasDet && hasMesh,
      ortLoaded,
      modelsDir: dir,
      hasDetectorModel: hasDet,
      hasMeshModel: hasMesh,
      provider: this.provider,
      preferredProviders: selectExecutionProviders(),
      maxFaces: MAX_FACES_CAP,
      lastError: this.lastError,
    };
  }

  async _createSession(modelPath) {
    const ort = this._tryLoadOrt();
    if (!ort) return null;
    const providers = selectExecutionProviders();
    for (const ep of providers) {
      try {
        const session = await ort.InferenceSession.create(modelPath, {
          executionProviders: [ep],
          graphOptimizationLevel: 'all',
        });
        this.provider = ep.toUpperCase();
        return session;
      } catch {
        // Try next hardware execution provider down to CPU
      }
    }
    return null;
  }

  async ensureLoaded() {
    const dir = this.resolveModelsDir ? this.resolveModelsDir() : null;
    if (!dir) {
      this.lastError = 'open models directory not found';
      return false;
    }
    const detPath = path.join(dir, 'face_detector.onnx');
    const meshPath = path.join(dir, 'face_mesh.onnx');
    if (!fs.existsSync(detPath) || !fs.existsSync(meshPath)) {
      this.lastError = 'face_detector.onnx or face_mesh.onnx missing';
      return false;
    }
    if (this.detSession && this.meshSession && this.loadedDir === dir) {
      return true;
    }
    const ort = this._tryLoadOrt();
    if (!ort) return false;
    this.detSession = await this._createSession(detPath);
    this.meshSession = await this._createSession(meshPath);
    if (!this.detSession || !this.meshSession) {
      this.lastError = 'failed to initialize ONNX Runtime sessions';
      return false;
    }
    this.loadedDir = dir;
    this.lastError = null;
    return true;
  }

  async detectFaces({ rgba, width, height, maxFaces = MAX_FACES_CAP } = {}) {
    if (!rgba || !width || !height) {
      return { ok: false, reason: 'invalid image payload' };
    }
    const ready = await this.ensureLoaded();
    if (!ready) {
      return { ok: false, reason: this.lastError || 'native ONNX unavailable' };
    }

    const bytes = rgba instanceof Uint8Array ? rgba : new Uint8Array(rgba);
    const detSpec = inspectInputSpec(this.detSession, 128);
    const prep = preprocessLetterboxRGBA(bytes, width, height, detSpec.size, {
      layout: detSpec.layout,
      signedRange: true,
    });
    const detInput = new this.ort.Tensor('float32', prep.data, prep.dims);
    const detOut = await this.detSession.run({ [detSpec.name]: detInput });
    const detTensors = Object.values(detOut);
    if (detTensors.length < 2) {
      return { ok: false, reason: 'unexpected face_detector.onnx output layout' };
    }
    // Larger tensor is regressors (N*16), smaller is scores (N*1)
    const [a, b] = detTensors;
    const rawBoxes = a.data.length >= b.data.length ? a.data : b.data;
    const rawScores = a.data.length >= b.data.length ? b.data : a.data;
    const stride = rawScores.length > 0 ? Math.max(4, Math.round(rawBoxes.length / rawScores.length)) : 16;

    const boxes = decodeBlazeFaceBoxes(rawBoxes, rawScores, {
      inputSize: detSpec.size,
      maxFaces: Math.min(MAX_FACES_CAP, maxFaces),
      boxStride: stride,
      scaleX: prep.scaleX,
      scaleY: prep.scaleY,
      padX: prep.padX,
      padY: prep.padY,
    });

    if (boxes.length === 0) {
      return { ok: true, faces: [], provider: `ONNX-${this.provider || 'CPU'}` };
    }

    const meshSpec = inspectInputSpec(this.meshSession, 192);
    const faces = [];

    for (const box of boxes) {
      const roi = cropFaceRoiRGBA(bytes, width, height, box, meshSpec.size, {
        layout: meshSpec.layout,
        expand: 1.45,
      });
      const meshInput = new this.ort.Tensor('float32', roi.data, roi.dims);
      const meshOut = await this.meshSession.run({ [meshSpec.name]: meshInput });
      // Pick the landmark tensor (>= 468*3 floats)
      const lmTensor = Object.values(meshOut).find((t) => t.data.length >= 468 * 3);
      if (!lmTensor) continue;
      const lmCount = Math.min(478, Math.floor(lmTensor.data.length / 3));
      const pts = new Array(lmCount);
      for (let i = 0; i < lmCount; i++) {
        const lx = lmTensor.data[i * 3 + 0];
        const ly = lmTensor.data[i * 3 + 1];
        const lz = lmTensor.data[i * 3 + 2];
        // Handle both pixel-space [0..meshSize] and normalized [0..1] mesh outputs
        const nx = (Math.abs(lx) > 2 ? lx / meshSpec.size : lx);
        const ny = (Math.abs(ly) > 2 ? ly / meshSpec.size : ly);
        const nz = (Math.abs(lz) > 2 ? lz / meshSpec.size : lz);
        pts[i] = {
          x: Math.max(0, Math.min(1, (roi.rx0 + nx * roi.side) / width)),
          y: Math.max(0, Math.min(1, (roi.ry0 + ny * roi.side) / height)),
          z: nz,
        };
      }
      // Pad 468 -> 478 iris landmarks with eye centers if model is 468-point mesh
      if (pts.length === 468) {
        const leftEye = { x: (pts[33].x + pts[133].x) * 0.5, y: (pts[159].y + pts[145].y) * 0.5, z: pts[33].z };
        const rightEye = { x: (pts[362].x + pts[263].x) * 0.5, y: (pts[386].y + pts[374].y) * 0.5, z: pts[362].z };
        for (let k = 0; k < 5; k++) pts.push({ ...leftEye });
        for (let k = 0; k < 5; k++) pts.push({ ...rightEye });
      }
      faces.push(pts);
    }

    return {
      ok: true,
      faces,
      provider: `ONNX-${this.provider || 'CPU'}`,
    };
  }
}

module.exports = {
  MAX_FACES_CAP,
  NativeOnnxFaceEngine,
  selectExecutionProviders,
  generateBlazeFaceAnchors,
  decodeBlazeFaceBoxes,
  nmsBoxes,
  preprocessLetterboxRGBA,
  cropFaceRoiRGBA,
};
