/**
 * XynxPix — app shell: photo pipeline, render loop, UI wiring, export.
 *
 * Retouching model: global grade values live in `photo.params` together with
 * the selected person's face values; `photo.faceParams` holds one face-value set
 * per detected person, so each person can be retouched independently.
 * Manual spot healing lives in `photo.spots` and is baked into `photo.healCanvas`.
 */
import { XynxPixRenderer, buildUniforms, buildFaceUniforms } from './gl/renderer.js';
import { buildWarpSplats, buildWarpMesh } from './core/warp.js';
import {
  normalizeParams, defaultParams, PARAM_META, SLIDER_GROUPS,
  changedCount, FACE_KEYS, WARP_KEYS, pickFaceParams, mergeFaceParams,
} from './core/adjustments.js';
import { createDocumentHistory } from './core/history.js';
import {
  createPhoto, copySettings, pasteSettings, applyToAll, nextPhotoId,
} from './core/project.js';
import { resolvePreset, getPreset } from './core/presets.js';
import { FaceDetector, sortFacesByArea } from './face/detector.js';
import { PoseEstimator } from './face/pose.js';
import { PersonSegmenter } from './face/segmenter.js';
import { hasUsablePose } from './core/body.js';
import { buildBodyAndHeadSplats } from './core/body.js';
import { renderMaskCanvas, renderSceneMask, blankMaskCanvas } from './face/masks.js';
import { Controls } from './ui/controls.js';
import { snapshotDocument, normalizeDocument } from './core/doc_state.js';
import {
  faceSlots, normalizeFaceParamsList, createFaceParamsList, switchActiveFace,
  hitTestFace, faceBounds, faceChangedCount, totalFaceChanges,
} from './core/face_state.js';
import {
  buildHealedCanvas, normalizeSpot, DEFAULT_SPOT_RADIUS, MIN_SPOT_RADIUS, MAX_SPOT_RADIUS,
} from './core/heal.js';
import { buildAutoPyramidCanvasAsync } from './core/pyramid_async.js';
import { extractExifSegment, prepareExifForExport, insertExifSegment } from './core/exif.js';
import { AILabWorkspace } from './ui/ailab_ui.js';
import { autoEyeLevelAngle, applyCropToCanvas, defaultCrop } from './core/crop_transform.js';
import { matchColorLook } from './core/ailab_compositor.js';

const $ = (id) => document.getElementById(id);

const FACE_KEY_SET = new Set(FACE_KEYS);
const WARP_KEY_SET = new Set(WARP_KEYS);

const state = {
  photos: [],
  activeId: null,
  clipboard: null,
  compareOn: false,
  split: 0.5,
  showOriginal: false,
  spotMode: false,
  spotSize: DEFAULT_SPOT_RADIUS,
  detector: new FaceDetector(),
  poseEstimator: new PoseEstimator(),
  segmenter: new PersonSegmenter(),
  detectorState: 'idle',
  poseState: 'idle',
  segmentState: 'idle',
  detectorError: null,
  busy: 0,
  pyramidHold: false,
  exportFormat: 'jpeg',
  exportQuality: 95,
};

let renderer = null;
let aiLab = null;
let controls = [];
let rafHandle = 0;
let seq = 0;
const view = { cssW: 0, cssH: 0, bufW: 0, bufH: 0 };

/* ------------------------------------------------------------------ utils */
function toast(message, ms = 2200) {
  const el = $('toast');
  el.textContent = message;
  el.classList.add('show');
  clearTimeout(toast._t);
  toast._t = setTimeout(() => el.classList.remove('show'), ms);
}

function activePhoto() {
  return state.photos.find((p) => p.id === state.activeId) || null;
}

function makeThumb(bitmap, size = 160) {
  const c = document.createElement('canvas');
  const scale = Math.min(size / bitmap.width, size / bitmap.height, 1);
  c.width = Math.max(1, Math.round(bitmap.width * scale));
  c.height = Math.max(1, Math.round(bitmap.height * scale));
  const ctx = c.getContext('2d');
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(bitmap, 0, 0, c.width, c.height);
  return c.toDataURL('image/jpeg', 0.82);
}

function warpSignature(photo) {
  if (!photo) return '';
  const faces = (photo.faceParams || [])
    .map((f) => WARP_KEYS.filter((k) => FACE_KEYS.includes(k)).map((k) => Math.round(f[k] || 0)).join(','))
    .join(';');
  const globals = WARP_KEYS.filter((k) => !FACE_KEYS.includes(k))
    .map((k) => Math.round(photo.params?.[k] || 0)).join(',');
  return `${faces}|${photo.faces.length}|${photo.warpEpoch || 0}|${globals}|${photo.hasPose ? 1 : 0}`;
}

/** Down-scaled histogram statistics used by the one-click auto preset. */
function analyzeImage(bitmap) {
  const size = 96;
  const c = document.createElement('canvas');
  c.width = size;
  c.height = size;
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.drawImage(bitmap, 0, 0, size, size);
  const data = ctx.getImageData(0, 0, size, size).data;
  const lums = new Float32Array(size * size);
  let sat = 0;
  let clipHigh = 0;
  let clipLow = 0;
  for (let i = 0, p = 0; i < data.length; i += 4, p++) {
    const r = data[i] / 255;
    const g = data[i + 1] / 255;
    const b = data[i + 2] / 255;
    const l = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    lums[p] = l;
    const mx = Math.max(r, g, b);
    const mn = Math.min(r, g, b);
    sat += mx > 0 ? (mx - mn) / mx : 0;
    if (l > 0.95) clipHigh++;
    if (l < 0.06) clipLow++;
  }
  const sorted = Array.from(lums).sort((a, b) => a - b);
  const n = sorted.length;
  return {
    meanLuma: lums.reduce((a, b) => a + b, 0) / n,
    p05: sorted[Math.floor(n * 0.05)],
    p95: sorted[Math.floor(n * 0.95)],
    clipHigh: clipHigh / n,
    clipLow: clipLow / n,
    saturation: sat / n,
  };
}

/* --------------------------------------------------------------- images */
/**
 * Longest side we keep in memory and on the GPU. Desktops keep up to 6000px so
 * export can match the original; phones and low-memory devices stay at 4096 so
 * the full-size render targets fit. Never above the GPU's texture limit.
 */
function maxUploadTextureSide() {
  let cap = 6000;
  try {
    const coarse = typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches;
    const lowMem = Number(navigator.deviceMemory) > 0 && Number(navigator.deviceMemory) <= 4;
    if (coarse || lowMem) cap = 4096;
  } catch { /* ignore */ }
  try {
    const gl = renderer?.gl;
    if (gl) {
      const limit = gl.getParameter(gl.MAX_TEXTURE_SIZE);
      if (Number.isFinite(limit) && limit >= 512) return Math.min(cap, limit);
    }
  } catch { /* ignore */ }
  return Math.min(cap, 4096);
}

function normalizeToCanvas(source, srcW, srcH) {
  const maxSide = maxUploadTextureSide();
  const scale = Math.min(1, maxSide / Math.max(srcW, srcH));
  const w = Math.max(1, Math.round(srcW * scale));
  const h = Math.max(1, Math.round(srcH * scale));
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  const ctx = c.getContext('2d');
  ctx.imageSmoothingEnabled = true;
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(source, 0, 0, w, h);
  c.__origW = srcW;
  c.__origH = srcH;
  return c;
}

async function loadImageBitmap(file) {
  if (typeof createImageBitmap === 'function') {
    try {
      const bmp = await createImageBitmap(file);
      try {
        return normalizeToCanvas(bmp, bmp.width, bmp.height);
      } finally {
        bmp.close?.();
      }
    } catch (err) {
      // fall through to <img> decoding (e.g. SVG / older browsers)
    }
  }
  const url = URL.createObjectURL(file);
  try {
    const img = new Image();
    img.src = url;
    await img.decode();
    return normalizeToCanvas(img, img.naturalWidth, img.naturalHeight);
  } finally {
    setTimeout(() => URL.revokeObjectURL(url), 5000);
  }
}

async function addFiles(files) {
  const list = Array.from(files || []).filter((f) => f && f.type && f.type.startsWith('image/'));
  if (!list.length) {
    toast('이미지 파일만 열 수 있습니다');
    return [];
  }
  const added = [];
  for (const file of list) {
    try {
      const bitmap = await loadImageBitmap(file);
      const id = `p${++seq}`;
      const photo = createPhoto({
        id,
        name: file.name || `photo-${seq}`,
        width: bitmap.width,
        height: bitmap.height,
        params: defaultParams(),
        faces: [],
        hasFace: false,
      });
      photo.bitmap = bitmap;
      photo.sourceCanvas = bitmap;
      photo.file = file;
      photo.origWidth = bitmap.__origW || bitmap.width;
      photo.origHeight = bitmap.__origH || bitmap.height;
      photo.sourceEpoch = 0;
      photo.healCanvas = null;
      photo.thumb = makeThumb(bitmap);
      photo.stats = analyzeImage(bitmap);
      photo.maskCanvas = blankMaskCanvas();
      photo.warpEpoch = 0;
      photo.history = createDocumentHistory(snapshotDocument(photo));
      photo.detecting = true;
      state.photos.push(photo);
      added.push(photo);
    } catch (err) {
      console.error('image load failed', file && file.name, err);
      toast(`열 수 없는 파일: ${file.name || '알 수 없음'}`);
    }
  }
  if (added.length) {
    renderFilmstrip();
    setActive(added[0].id);
    for (const p of added) queueDetection(p);
  }
  return added;
}

async function loadSample() {
  try {
    const res = await fetch('./samples/portrait.jpg');
    if (!res.ok) throw new Error('sample missing');
    const blob = await res.blob();
    const file = new File([blob], 'xynxpix-sample.jpg', { type: blob.type || 'image/jpeg' });
    await addFiles([file]);
  } catch (err) {
    toast('샘플을 불러오지 못했습니다. 사진을 직접 열어 주세요.');
  }
}

/* ------------------------------------------------------- source / masks */
function uploadMask(photo) {
  if (!renderer || !photo) return;
  const mask = photo.maskCanvas || blankMaskCanvas();
  renderer.setMaskTexture(
    mask, mask.__under || mask, mask.__wrinkle || mask, mask.__index || mask,
    mask.__makeup || mask, mask.__detail || mask, mask.__scene || mask,
    mask.__stereo || null,
  );
}

/** Which AI signals this photo actually has (drives slider enablement). */
function capabilities(photo) {
  return {
    face: !!photo?.hasFace,
    pose: !!photo?.hasPose,
    matte: !!photo?.hasMatte,
  };
}

function uploadSource(photo) {
  if (!renderer || !photo) return;
  const work = photo.pyramidCanvas || photo.healCanvas || photo.bitmap;
  renderer.setSource(work, photo.bitmap);
  renderer.sourceId = photo.id;
}

/**
 * Swap the photo's pixels for a new canvas (AI Lab bake, eye-level rotation).
 * Every cache derived from the old pixels is dropped, the old face masks are
 * cleared, and detection runs again on the new image. Spot positions belonged
 * to the old geometry, so they are cleared too, and history restarts because
 * older snapshots describe the old faces.
 */
function replacePhotoSource(photo, canvas) {
  if (!photo || !canvas) return;
  photo.bitmap = canvas;
  photo.sourceCanvas = canvas;
  photo.width = canvas.width;
  photo.height = canvas.height;
  photo.origWidth = canvas.width;
  photo.origHeight = canvas.height;
  photo.sourceEpoch = (photo.sourceEpoch || 0) + 1;
  photo.thumb = makeThumb(canvas);
  photo.stats = analyzeImage(canvas);
  photo.spots = [];
  photo.healCanvas = null;
  photo.pyramidCanvas = null;
  photo._lastPyramidKey = null;
  photo.faces = [];
  photo.faceCount = 0;
  photo.hasFace = false;
  photo.pose = [];
  photo.hasPose = false;
  photo.seg = null;
  photo.hasMatte = false;
  photo.sceneCanvas = null;
  photo.maskCanvas = blankMaskCanvas();
  photo._meshKey = '';
  photo._mesh = null;
  photo.warpEpoch = (photo.warpEpoch || 0) + 1;
  if (state.activeId === photo.id && renderer) {
    uploadSource(photo);
    uploadMask(photo);
  }
  queueDetection(photo, { resetHistory: true });
  renderFilmstrip();
  updateSpotUi();
  updateMeta();
  scheduleRender();
}

/** Rebuild the spot-healed copy of the photo (null when there are no spots). */
function rebuildHealed(photo) {
  photo.healCanvas = photo.spots?.length ? buildHealedCanvas(photo.bitmap, photo.spots) : null;
  photo._lastPyramidKey = null;
  photo.pyramidCanvas = null;
  if (state.activeId === photo.id) uploadSource(photo);
}

/**
 * Pass 0 cache: automatic pyramid PatchMatch blemish removal. It is heavy (seconds
 * on a 12 MP photo), so it runs in a Worker, only after the slider is released,
 * and a reply is applied only if nothing changed while it ran. Until then the
 * previous result (or the plain photo) stays on screen.
 */
function ensurePyramidSource(photo) {
  if (!photo || !photo.bitmap || state.pyramidHold) return;
  const maxPyr = Math.max(
    Number(photo.params?.pyramidBlemish) || 0,
    ...(photo.faceParams || []).map((f) => Number(f?.pyramidBlemish) || 0),
  );
  const want = maxPyr > 5 && photo.hasFace && !!photo.maskCanvas && !photo.detecting;
  const key = want
    ? `${Math.round(maxPyr)}:${photo.spots?.length || 0}:${photo.sourceEpoch || 0}:${photo.warpEpoch || 0}`
    : 'off';
  if (photo._lastPyramidKey === key) return;
  photo._lastPyramidKey = key;
  if (!want) {
    photo.pyramidBusy = false;
    if (photo.pyramidCanvas) {
      photo.pyramidCanvas = null;
      if (state.activeId === photo.id) uploadSource(photo);
    }
    return;
  }
  photo.pyramidBusy = true;
  updateBadge();
  photo._pyramidPromise = buildAutoPyramidCanvasAsync(photo.healCanvas || photo.bitmap, photo.maskCanvas, maxPyr)
    .then((canvas) => {
      if (photo._lastPyramidKey !== key) return;
      photo.pyramidCanvas = canvas;
      if (state.activeId === photo.id && renderer) {
        uploadSource(photo);
        scheduleRender();
      }
    })
    .catch((err) => {
      console.warn('pyramid blemish pass failed', err);
    })
    .finally(() => {
      if (photo._lastPyramidKey !== key) return;
      photo.pyramidBusy = false;
      if (state.activeId === photo.id) updateBadge();
    });
}

/* ------------------------------------------------------------ detection */
function cropCanvas(source, x0, y0, x1, y1) {
  const sw = Math.max(1, Math.round((x1 - x0) * source.width));
  const sh = Math.max(1, Math.round((y1 - y0) * source.height));
  const c = document.createElement('canvas');
  c.width = sw;
  c.height = sh;
  const ctx = c.getContext('2d');
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(source, x0 * source.width, y0 * source.height, sw, sh, 0, 0, sw, sh);
  return c;
}

/**
 * A small face inside a full-body frame is often missed at full size, so when
 * the pose found a head we look again at a crop around it and map the landmarks
 * back into image coordinates.
 */
async function retryFaceOnHeadCrop(photo) {
  const nose = photo.pose?.[0];
  if (!nose || !Number.isFinite(nose.x) || !Number.isFinite(nose.y)) return [];
  const halfW = 0.26;
  const x0 = Math.max(0, Math.min(1, nose.x - halfW));
  const x1 = Math.max(0, Math.min(1, nose.x + halfW));
  const y0 = Math.max(0, Math.min(1, nose.y - halfW * 0.95));
  const y1 = Math.max(0, Math.min(1, nose.y + halfW * 1.15));
  if (x1 - x0 < 0.05 || y1 - y0 < 0.05) return [];
  const canvas = cropCanvas(photo.bitmap, x0, y0, x1, y1);
  const { faces } = await state.detector.detect(canvas);
  const mapped = faces.map((f) => f.map((p) => ({
    x: x0 + p.x * (x1 - x0), y: y0 + p.y * (y1 - y0), z: p.z || 0,
  })));
  return sortFacesByArea(mapped);
}

/**
 * Detection uses shared MediaPipe instances, so photos are processed one after
 * another instead of all at once (several overlapping detect() calls on the same
 * task can mix up results and spike memory).
 */
let detectionChain = Promise.resolve();
function queueDetection(photo, opts = {}) {
  photo.detecting = true;
  updateBadge();
  renderFilmstrip();
  const run = detectionChain.then(() => runDetection(photo, opts));
  detectionChain = run.catch((err) => console.error('detection failed', err));
  return run;
}

async function runDetection(photo, { resetHistory = false } = {}) {
  const epoch = photo.sourceEpoch || 0;

  // --- 1) face landmarks ---
  try {
    state.detectorState = 'loading';
    updateBadge();
    await state.detector.init();
    state.detectorState = 'ready';
    const { faces } = await state.detector.detect(photo.bitmap);
    const sorted = sortFacesByArea(faces);
    photo.faces = sorted;
    photo.faceCount = sorted.length;
    photo.hasFace = sorted.length > 0;
    photo.detectorDelegate = state.detector.delegate;
    photo.detectMs = state.detector.lastDetectMs;
    photo.faceParams = normalizeFaceParamsList(
      photo.faceParams, faceSlots(sorted.length), photo.params,
    );
    photo.activeFace = Math.min(photo.activeFace || 0, photo.faceParams.length - 1);
    photo.params = mergeFaceParams(photo.params, photo.faceParams[photo.activeFace]);
  } catch (err) {
    console.error('face detection failed', err);
    state.detectorState = 'failed';
    state.detectorError = err instanceof Error ? err.message : String(err);
    photo.faces = [];
    photo.faceCount = 0;
    photo.hasFace = false;
  }

  // --- 2) full-body pose (body shape tools) ---
  photo.pose = [];
  photo.hasPose = false;
  try {
    state.poseState = state.poseEstimator.ready ? 'ready' : 'loading';
    await state.poseEstimator.init();
    state.poseState = 'ready';
    const { landmarks, visible } = await state.poseEstimator.detect(photo.bitmap);
    photo.pose = landmarks;
    photo.poseVisible = visible;
    photo.hasPose = hasUsablePose(landmarks);
    photo.poseMs = state.poseEstimator.lastDetectMs;
  } catch (err) {
    console.warn('pose detection failed', err);
    state.poseState = 'failed';
    photo.pose = [];
    photo.hasPose = false;
  }

  // --- 2b) a small face in a full-body frame: retry around the pose's head ---
  if (!photo.faces.length && photo.hasPose) {
    try {
      const retried = await retryFaceOnHeadCrop(photo);
      if (retried.length) {
        photo.faces = retried;
        photo.faceCount = retried.length;
        photo.hasFace = true;
        photo.faceDetectCrop = true;
        photo.faceParams = normalizeFaceParamsList(
          photo.faceParams, faceSlots(retried.length), photo.params,
        );
        photo.activeFace = Math.min(photo.activeFace || 0, photo.faceParams.length - 1);
        photo.params = mergeFaceParams(photo.params, photo.faceParams[photo.activeFace]);
        state.detectorState = 'ready';
      }
    } catch (err) {
      console.warn('head-crop face retry failed', err);
    }
  }

  // --- 3) person / background segmentation (soft matte + clothes) ---
  photo.seg = null;
  photo.hasMatte = false;
  photo.sceneCanvas = null;
  try {
    state.segmentState = state.segmenter.ready ? 'ready' : 'loading';
    await state.segmenter.init();
    state.segmentState = 'ready';
    const seg = await state.segmenter.segment(photo.bitmap);
    photo.seg = seg;
    photo.hasMatte = !!seg;
    photo.segMs = state.segmenter.lastDetectMs;
    photo.sceneCanvas = seg ? renderSceneMask(seg) : null;
  } catch (err) {
    console.warn('segmentation failed', err);
    state.segmentState = 'failed';
    photo.seg = null;
    photo.hasMatte = false;
  }

  // the photo's pixels were replaced while we ran: a newer run is queued
  if ((photo.sourceEpoch || 0) !== epoch) return;

  // --- 4) masks ---
  photo.maskCanvas = photo.faces.length
    ? renderMaskCanvas(photo.faces, undefined, photo.bitmap)
    : blankMaskCanvas();
  if (photo.sceneCanvas) photo.maskCanvas.__scene = photo.sceneCanvas;
  photo.warpEpoch++;
  photo.detecting = false;
  photo.params = normalizeParams(photo.params);
  // keep edits the user made while detection was running undoable
  if (resetHistory || !photo.history.canUndo) photo.history.reset(snapshotDocument(photo));
  else photo.history.push(snapshotDocument(photo));
  if (state.activeId === photo.id) updateHistoryButtons();

  if (state.activeId === photo.id) {
    uploadMask(photo);
    invalidateWarp();
    updateBadge();
    updateMeta();
    syncControls();
    renderFaceChips();
    scheduleRender();
  }
  renderFilmstrip();
}

/* --------------------------------------------------------------- render */
function meshFor(photo, cols) {
  const sig = warpSignature(photo);
  const key = `${sig}|${cols}`;
  if (photo._meshKey === key && photo._mesh) return photo._mesh;
  const splats = [
    ...buildWarpSplats(photo.faces, photo.faceParams || []),
    ...buildBodyAndHeadSplats(photo.faces, photo.params, photo.pose),
  ];
  const mesh = buildWarpMesh(splats, { cols, rows: cols, margin: 0.02 });
  photo._meshKey = key;
  photo._mesh = mesh;
  photo._splatCount = splats.length;
  return mesh;
}

function invalidateWarp() {
  const photo = activePhoto();
  if (photo) photo._meshKey = '';
}

function fitCanvas() {
  const canvas = $('canvas');
  const photo = activePhoto();
  if (!photo) {
    canvas.classList.add('hidden');
    return false;
  }
  const holder = $('canvasHolder');
  const cs = getComputedStyle(holder);
  const padX = parseFloat(cs.paddingLeft) + parseFloat(cs.paddingRight);
  const padY = parseFloat(cs.paddingTop) + parseFloat(cs.paddingBottom);
  const availW = Math.max(40, holder.clientWidth - padX);
  const availH = Math.max(40, holder.clientHeight - padY);
  const scale = Math.min(availW / photo.width, availH / photo.height, 1);
  view.cssW = Math.max(32, Math.round(photo.width * scale));
  view.cssH = Math.max(18, Math.round(photo.height * scale));
  canvas.style.aspectRatio = `${photo.width} / ${photo.height}`;
  canvas.style.width = `${view.cssW}px`;
  canvas.style.height = `${view.cssH}px`;
  canvas.classList.remove('hidden');
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const bufScale = Math.min(photo.width / view.cssW, dpr, photo.width / 64);
  view.bufW = Math.max(64, Math.round(view.cssW * bufScale));
  view.bufH = Math.max(36, Math.round(view.cssH * bufScale));
  return true;
}

function scheduleRender() {
  if (rafHandle) return;
  rafHandle = requestAnimationFrame(() => {
    rafHandle = 0;
    renderNow();
  });
}

function renderNow() {
  const photo = activePhoto();
  if (!photo || !renderer?.ok) return;
  if (!fitCanvas()) return;
  if (!renderer.hasSource || renderer.sourceId !== photo.id) {
    uploadSource(photo);
    uploadMask(photo);
  }
  ensurePyramidSource(photo);
  const mesh = meshFor(photo, 72);
  renderer.setWarpMesh(mesh);
  renderer.setFaceUniforms(buildFaceUniforms(photo.faceParams || []));
  const uniforms = buildUniforms(photo.params);
  renderer.render({
    width: view.bufW,
    height: view.bufH,
    uniforms,
    split: state.compareOn ? state.split : 0,
    showOriginal: state.showOriginal,
    seed: 11,
  });
  updateCompareDom();
  positionFaceTags();
}

/* ------------------------------------------------------------------- UI */
function setActive(id) {
  const photo = state.photos.find((p) => p.id === id);
  if (!photo) return;
  state.activeId = id;
  if (renderer) {
    uploadSource(photo);
    uploadMask(photo);
  }
  invalidateWarp();
  renderFilmstrip();
  updateBadge();
  updateEmpty();
  updateMeta();
  syncControls();
  renderFaceChips();
  updateSpotUi();
  scheduleRender();
}

function renderFilmstrip() {
  const strip = $('filmstrip');
  strip.innerHTML = '';
  state.photos.forEach((photo, i) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'film-item' + (photo.id === state.activeId ? ' active' : '');
    b.dataset.photoId = photo.id;
    b.title = photo.name;
    b.setAttribute('aria-label', photo.name);
    const img = document.createElement('img');
    img.src = photo.thumb;
    img.alt = '';
    b.appendChild(img);
    const idx = document.createElement('span');
    idx.className = 'idx';
    idx.textContent = String(i + 1);
    b.appendChild(idx);
    if (!photo.detecting && photo.faceCount > 0) {
      const dot = document.createElement('span');
      dot.className = 'dot';
      b.appendChild(dot);
      if (photo.faceCount > 1) {
        const count = document.createElement('span');
        count.className = 'faces-count';
        count.textContent = `${photo.faceCount}`;
        b.appendChild(count);
      }
    }
    if (photo.detecting) {
      const spin = document.createElement('span');
      spin.className = 'spin';
      spin.textContent = 'AI…';
      b.appendChild(spin);
    } else if (!photo.faceCount) {
      const dot = document.createElement('span');
      dot.className = 'dot noface';
      b.appendChild(dot);
    }
    b.addEventListener('click', () => setActive(photo.id));
    strip.appendChild(b);
  });
  if (state.photos.length) {
    const add = document.createElement('button');
    add.type = 'button';
    add.className = 'film-add';
    add.textContent = '＋';
    add.title = '사진 추가';
    add.setAttribute('aria-label', '사진 추가');
    add.addEventListener('click', () => $('fileInput').click());
    strip.appendChild(add);
  }
}

function updateBadge() {
  const badge = $('faceBadge');
  const photo = activePhoto();
  if (!photo) {
    badge.hidden = true;
    badge.dataset.state = 'loading';
    badge.textContent = 'AI 얼굴 인식 준비 중';
    return;
  }
  badge.hidden = false;
  if (photo.detecting) {
    badge.dataset.state = 'loading';
    badge.textContent = state.detectorState === 'loading' && !state.detector.ready
      ? 'AI 모델 불러오는 중…'
      : '얼굴·포즈·배경 분석 중…';
    return;
  }
  const extra = [];
  if (photo.hasPose) extra.push('포즈 인식');
  if (photo.hasMatte) extra.push('배경 분리');
  if (photo.pyramidBusy) extra.push('잡티 계산 중…');
  const tail = extra.length ? ` · ${extra.join(' · ')}` : '';
  if (photo.faceCount > 0) {
    badge.dataset.state = 'face';
    badge.textContent = (photo.faceCount > 1
      ? `얼굴 ${photo.faceCount}명 인식 · 인물별 보정`
      : '얼굴 1명 인식 · 피부·눈·치아 마스크 적용') + tail;
  } else if (photo.hasPose) {
    badge.dataset.state = 'face';
    badge.textContent = `얼굴 미검출 · 전신 포즈 인식${photo.hasMatte ? ' · 배경 분리' : ''}`;
  } else {
    badge.dataset.state = 'noface';
    badge.textContent = state.detectorState === 'failed'
      ? 'AI 모델을 불러오지 못함 · 색감·톤만 적용'
      : '얼굴 미검출 · 색감·톤만 보정 적용';
  }
}

function updateEmpty() {
  const empty = $('emptyState');
  const has = state.photos.length > 0;
  empty.hidden = has;
  $('btnExport').disabled = !has;
  $('btnCompare').disabled = !has;
  $('btnOriginal').disabled = !has;
  $('btnUndo').disabled = !has;
  $('btnRedo').disabled = !has;
  for (const id of ['btnCopy', 'btnApplyAll', 'btnReset', 'btnSheetCopy', 'btnSheetAll', 'btnSheetReset']) {
    const el = $(id);
    if (el) el.disabled = !has;
  }
  updateClipboardButtons();
}

function updateMeta() {
  const photo = activePhoto();
  const meta = $('topMeta');
  const info = $('viewerInfo');
  if (!photo) {
    meta.textContent = '';
    info.textContent = '사진을 불러오면 정보가 표시됩니다';
    return;
  }
  const changed = changedCount(photo.params);
  const faces = totalFaceChanges(photo);
  const people = photo.faceCount || 0;
  const edited = (photo.faceParams || []).filter((f) => faceChangedCount(f) > 0).length;
  const parts = [];
  if (people > 1) parts.push(`인물 ${people}명 · 인물 ${photo.activeFace + 1} 선택`);
  if (faces) parts.push(`인물 보정 ${edited || 1}명`);
  if (photo.spots?.length) parts.push(`스팟 ${photo.spots.length}개`);
  if (changed || faces) parts.push(`${changed}개 보정 적용`);
  meta.textContent = `${photo.name} · ${state.photos.length}장 · ${parts.length ? parts.join(' · ') : '원본'}`;
  const infoParts = [
    `${photo.width} × ${photo.height}px`,
    people ? `얼굴 ${people}명` : '얼굴 없음',
  ];
  if (photo.hasPose) infoParts.push('포즈 인식');
  if (photo.hasMatte) infoParts.push('배경 분리');
  if (people > 1) infoParts.push(`인물 ${photo.activeFace + 1} 선택`);
  if (photo.spots?.length) infoParts.push(`스팟 ${photo.spots.length}개`);
  infoParts.push(changed || faces ? '보정 적용' : '보정 없음');
  info.textContent = infoParts.join(' · ');
  $('viewerHint').textContent = state.spotMode
    ? '지울 잡티를 캔버스에서 탭하세요 · ESC로 종료'
    : state.compareOn
      ? '핸들을 드래그해 원본과 비교 · 길게 누르면 전체 원본'
      : '캔버스를 길게 누르면 원본 · B 키로 비포/애프터';
}

function syncControls() {
  const photo = activePhoto();
  const caps = capabilities(photo);
  for (const c of controls) {
    c.setPhoto(photo, { warpEnabled: !!photo?.hasFace, caps });
    if (photo) c.syncValues(photo.params);
  }
  updateSpotUi();
  updateHistoryButtons();
}

function updateHistoryButtons() {
  const photo = activePhoto();
  $('btnUndo').disabled = !photo?.history?.canUndo;
  $('btnRedo').disabled = !photo?.history?.canRedo;
}

function updateCompareDom() {
  const wrap = $('compare');
  wrap.hidden = !state.compareOn;
  if (!state.compareOn) return;
  const canvas = $('canvas');
  const holder = $('canvasHolder');
  const cr = canvas.getBoundingClientRect();
  const hr = holder.getBoundingClientRect();
  if (cr.width > 0 && cr.height > 0) {
    wrap.style.left = `${cr.left - hr.left}px`;
    wrap.style.top = `${cr.top - hr.top}px`;
    wrap.style.width = `${cr.width}px`;
    wrap.style.height = `${cr.height}px`;
  }
  const pct = `${(state.split * 100).toFixed(2)}%`;
  $('compareLine').style.left = pct;
  $('compareHandle').style.left = pct;
}

/* ------------------------------------------------------- people (chips) */
function renderFaceChips() {
  const wrap = $('faceChips');
  const photo = activePhoto();
  wrap.innerHTML = '';
  if (!photo || photo.faceCount < 2) {
    wrap.hidden = true;
    positionFaceTags();
    return;
  }
  wrap.hidden = false;
  photo.faces.forEach((lm, i) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'face-chip' + (i === photo.activeFace ? ' active' : '');
    b.dataset.faceIndex = String(i);
    b.setAttribute('aria-pressed', String(i === photo.activeFace));
    b.innerHTML = `<span class="chip-num">${i + 1}</span><span class="chip-label">인물 ${i + 1}</span>`;
    if (faceChangedCount(photo.faceParams?.[i]) > 0) b.classList.add('edited');
    b.addEventListener('click', () => selectFace(i));
    wrap.appendChild(b);
  });
  positionFaceTags();
}

function positionFaceTags() {
  const layer = $('faceTags');
  const photo = activePhoto();
  const canvas = $('canvas');
  layer.innerHTML = '';
  if (!photo || photo.faceCount < 2 || canvas.classList.contains('hidden')) {
    layer.hidden = true;
    return;
  }
  const cr = canvas.getBoundingClientRect();
  const hr = $('canvasHolder').getBoundingClientRect();
  if (!cr.width || !cr.height) {
    layer.hidden = true;
    return;
  }
  layer.hidden = false;
  const left = cr.left - hr.left;
  const top = cr.top - hr.top;
  photo.faces.forEach((lm, i) => {
    const b = faceBounds(lm, 1.0);
    if (!b) return;
    const tag = document.createElement('button');
    tag.type = 'button';
    tag.className = 'face-tag' + (i === photo.activeFace ? ' active' : '');
    tag.dataset.faceIndex = String(i);
    tag.textContent = String(i + 1);
    tag.title = `인물 ${i + 1} 선택`;
    tag.style.left = `${left + b.cx * cr.width}px`;
    tag.style.top = `${Math.max(top + 2, top + b.y0 * cr.height)}px`;
    tag.addEventListener('click', (e) => {
      e.stopPropagation();
      selectFace(i);
    });
    layer.appendChild(tag);
  });
}

function selectFace(index) {
  const photo = activePhoto();
  if (!photo || photo.faceCount < 2) return;
  if (index === photo.activeFace) return;
  Object.assign(photo, switchActiveFace(photo, index));
  photo._meshKey = '';
  syncControls();
  renderFaceChips();
  updateMeta();
  scheduleRender();
}

function selectFaceAt(clientX, clientY) {
  const photo = activePhoto();
  if (!photo || photo.faceCount < 2) return false;
  const rect = $('canvas').getBoundingClientRect();
  if (!rect.width || !rect.height) return false;
  const x = (clientX - rect.left) / rect.width;
  const y = (clientY - rect.top) / rect.height;
  const idx = hitTestFace(photo.faces, x, y);
  if (idx < 0) return false;
  selectFace(idx);
  return true;
}

/* ------------------------------------------------------- spot healing UI */
function setSpotMode(on) {
  const photo = activePhoto();
  if (on && !photo) return;
  state.spotMode = !!on;
  $('canvasHolder').classList.toggle('spot-mode', state.spotMode);
  updateSpotUi();
  updateMeta();
  if (state.spotMode) toast('지울 잡티·점을 캔버스에서 탭하세요');
}

function setSpotSize(value) {
  const v = Number(value);
  if (!Number.isFinite(v)) return;
  state.spotSize = Math.min(MAX_SPOT_RADIUS, Math.max(MIN_SPOT_RADIUS, v / 1000));
  updateSpotUi();
}

function updateSpotUi() {
  const photo = activePhoto();
  for (const c of controls) {
    c.setSpotState({
      active: state.spotMode,
      size: state.spotSize,
      count: photo?.spots?.length || 0,
      enabled: !!photo,
    });
  }
  $('canvasHolder').classList.toggle('spot-mode', state.spotMode);
}

function addSpotAt(clientX, clientY) {
  const photo = activePhoto();
  if (!photo) return false;
  const rect = $('canvas').getBoundingClientRect();
  if (!rect.width || !rect.height) return false;
  const spot = normalizeSpot({
    x: (clientX - rect.left) / rect.width,
    y: (clientY - rect.top) / rect.height,
    r: state.spotSize,
  });
  if (!spot) return false;
  photo.spots.push(spot);
  rebuildHealed(photo);
  commitDoc(photo);
  updateSpotUi();
  updateMeta();
  scheduleRender();
  return true;
}

function clearSpots() {
  const photo = activePhoto();
  if (!photo || !photo.spots?.length) return;
  photo.spots = [];
  rebuildHealed(photo);
  commitDoc(photo);
  updateSpotUi();
  updateMeta();
  scheduleRender();
  toast('스팟 보정을 모두 지웠습니다');
}

/* ------------------------------------------------------------- history */
function commitDoc(photo) {
  if (!photo?.history) return;
  photo.history.push(snapshotDocument(photo));
  updateHistoryButtons();
}

function restoreDoc(photo, doc) {
  const next = normalizeDocument(doc);
  const slots = faceSlots(photo.faces?.length || 0);
  if (next.faceParams.length !== slots) {
    next.faceParams = normalizeFaceParamsList(next.faceParams, slots, next.params);
    next.activeFace = Math.min(next.activeFace, next.faceParams.length - 1);
  }
  const spotsChanged = JSON.stringify(photo.spots || []) !== JSON.stringify(next.spots);
  photo.params = next.params;
  photo.faceParams = next.faceParams;
  photo.activeFace = next.activeFace;
  photo.params = mergeFaceParams(photo.params, photo.faceParams[photo.activeFace]);
  photo.spots = next.spots;
  photo.activePreset = null;
  if (spotsChanged) rebuildHealed(photo);
  invalidateWarp();
  syncControls();
  renderFaceChips();
  updateMeta();
  updateBadge();
  updateHistoryButtons();
  scheduleRender();
}

/* ------------------------------------------------------------- actions */
function applyParams(patch, { commit = true, presetId = null } = {}) {
  const photo = activePhoto();
  if (!photo) return;
  const gradePatch = {};
  const facePatch = {};
  for (const [key, value] of Object.entries(patch)) {
    if (FACE_KEY_SET.has(key)) facePatch[key] = value;
    else gradePatch[key] = value;
  }
  photo.params = normalizeParams({ ...photo.params, ...gradePatch, ...facePatch });
  if (Object.keys(facePatch).length) {
    photo.faceParams[photo.activeFace] = pickFaceParams(photo.params);
  }
  photo.activePreset = presetId;
  if (Object.keys(facePatch).length) invalidateWarp();
  if (commit) commitDoc(photo);
  for (const c of controls) c.syncValues(photo.params);
  renderFaceChips();
  updateMeta();
  updateBadge();
  scheduleRender();
}

function onSliderInput(key, value) {
  const photo = activePhoto();
  if (!photo) return;
  if (key === 'pyramidBlemish') state.pyramidHold = true;
  photo.params = normalizeParams({ ...photo.params, [key]: value });
  if (FACE_KEY_SET.has(key)) photo.faceParams[photo.activeFace] = pickFaceParams(photo.params);
  photo.activePreset = null;
  if (WARP_KEYS.includes(key)) invalidateWarp();
  updateMeta();
  scheduleRender();
}

function onSliderCommit(key, value) {
  const photo = activePhoto();
  if (!photo) return;
  if (key === 'pyramidBlemish') {
    state.pyramidHold = false;
    scheduleRender();
  }
  photo.params = normalizeParams({ ...photo.params, [key]: value });
  if (FACE_KEY_SET.has(key)) photo.faceParams[photo.activeFace] = pickFaceParams(photo.params);
  if (WARP_KEYS.includes(key)) invalidateWarp();
  commitDoc(photo);
  updateMeta();
  renderFaceChips();
  for (const c of controls) c.updateCounts(photo.params);
}

function onSliderReset(key) {
  const meta = PARAM_META[key];
  onSliderInput(key, meta.def);
  onSliderCommit(key, meta.def);
  for (const c of controls) c.syncValues(activePhoto().params);
}

/** Colour / direction choice (lip colour, blush tone, studio light direction). */
function onChoice(key, value) {
  const photo = activePhoto();
  if (!photo) return;
  applyParams({ [key]: value });
  const meta = PARAM_META[key];
  const label = meta?.choices?.find((c) => c.value === Math.round(value))?.label;
  if (label) toast(`${meta.label}: ${label}`);
}

function undo() {
  const photo = activePhoto();
  const prev = photo?.history?.undo();
  if (!prev) return;
  restoreDoc(photo, prev);
}

function redo() {
  const photo = activePhoto();
  const next = photo?.history?.redo();
  if (!next) return;
  restoreDoc(photo, next);
}

function resetPhoto() {
  const photo = activePhoto();
  if (!photo) return;
  photo.params = defaultParams();
  photo.faceParams = createFaceParamsList(photo.faceParams?.length || faceSlots(photo.faceCount), photo.params);
  photo.activeFace = 0;
  photo.spots = [];
  photo.activePreset = null;
  rebuildHealed(photo);
  commitDoc(photo);
  invalidateWarp();
  for (const c of controls) c.syncValues(photo.params);
  renderFaceChips();
  updateSpotUi();
  updateMeta();
  updateHistoryButtons();
  scheduleRender();
  toast('이 사진의 보정을 초기화했습니다');
}

function resetGroup(groupId) {
  const group = SLIDER_GROUPS.find((g) => g.id === groupId);
  const photo = activePhoto();
  if (!group || !photo) return;
  const patch = {};
  for (const s of group.sliders) patch[s.key] = s.def;
  applyParams(patch);
}

function copyCurrent() {
  const photo = activePhoto();
  if (!photo) return;
  state.clipboard = copySettings(photo);
  const n = changedCount(photo.params);
  const people = (photo.faceParams || []).length;
  toast(n
    ? `보정값 ${n}개를 복사했습니다 · 다른 사진에서 붙여넣기${people > 1 ? ` (인물 ${people}명 값 포함)` : ''}`
    : '기본 보정값을 복사했습니다');
  updateClipboardButtons();
}

function pasteCurrent() {
  const photo = activePhoto();
  if (!photo || !state.clipboard) return;
  const idx = state.photos.findIndex((p) => p.id === photo.id);
  const next = pasteSettings(photo, state.clipboard);
  state.photos[idx] = next;
  next.activePreset = null;
  next.params = mergeFaceParams(next.params, next.faceParams[next.activeFace] || {});
  rebuildHealed(next);
  commitDoc(next);
  invalidateWarp();
  syncControls();
  renderFaceChips();
  updateMeta();
  updateHistoryButtons();
  scheduleRender();
  toast(`${state.clipboard.fromName}의 보정값을 붙여넣었습니다`);
}

function applyAll() {
  const photo = activePhoto();
  if (!photo) return;
  if (state.photos.length < 2) {
    toast('사진이 한 장뿐입니다 · 다른 사진을 추가해 보세요');
    return;
  }
  const { photos, changed } = applyToAll(state.photos, photo.params, {
    exceptId: photo.id,
    face: pickFaceParams(photo.params),
  });
  for (const p of photos) {
    if (p !== photo && p.faceParams) p.history?.push(snapshotDocument(p));
  }
  state.photos = photos;
  renderFilmstrip();
  toast(changed ? `${changed}장에 같은 보정을 일괄 적용했습니다` : '이미 모든 사진에 같은 보정이 적용되어 있습니다');
}

function updateClipboardButtons() {
  const enabled = !!state.clipboard && state.photos.length > 0;
  for (const b of ['btnPaste', 'btnSheetPaste']) {
    const el = $(b);
    if (el) el.disabled = !enabled;
  }
}

function applyPreset(id) {
  const photo = activePhoto();
  if (!photo) return;
  const preset = getPreset(id);
  if (!preset) return;
  const params = resolvePreset(preset, { stats: photo.stats || {}, hasFace: photo.hasFace });
  const face = pickFaceParams(params);
  photo.params = params;
  photo.faceParams = (photo.faceParams || []).map(() => ({ ...face }));
  photo.activePreset = id;
  commitDoc(photo);
  invalidateWarp();
  for (const c of controls) {
    c.syncValues(params);
    c.markPreset(id);
    c.updateCounts(params);
  }
  renderFaceChips();
  updateMeta();
  updateHistoryButtons();
  scheduleRender();
  toast(`‘${preset.name}’ 프리셋을 적용했습니다${photo.faceCount > 1 ? ` · 인물 ${photo.faceCount}명` : ''}`);
}

/* ------------------------------------------------------------- compare */
function setCompare(on) {
  state.compareOn = on;
  $('btnCompare').setAttribute('aria-pressed', String(on));
  updateCompareDom();
  updateMeta();
  scheduleRender();
}

function setSplit(fraction) {
  state.split = Math.min(0.98, Math.max(0.02, fraction));
  updateCompareDom();
  scheduleRender();
}

/* -------------------------------------------------------------- export */
const EXPORT_MAX_SIDE = 6000;

function exportSizeFor(photo, maxSide = EXPORT_MAX_SIDE) {
  const scale = Math.min(1, maxSide / Math.max(photo.width, photo.height));
  return { w: Math.round(photo.width * scale), h: Math.round(photo.height * scale) };
}

function openExport() {
  const photo = activePhoto();
  if (!photo) return;
  const { w, h } = exportSizeFor(photo);
  const ow = photo.origWidth || photo.width;
  const oh = photo.origHeight || photo.height;
  $('exportSize').textContent = (w === ow && h === oh)
    ? `${w} × ${h}px (원본 크기)`
    : `${w} × ${h}px (원본 ${ow} × ${oh}px에서 줄임)`;
  $('exportModal').hidden = false;
  $('btnExportRun').disabled = false;
}

function closeExport() {
  $('exportModal').hidden = true;
}

async function runExport() {
  const photo = activePhoto();
  if (!photo || !renderer) return;
  const btn = $('btnExportRun');
  btn.disabled = true;
  btn.textContent = '렌더링…';
  try {
    // the blemish pass may still be running in the background: wait for it
    state.pyramidHold = false;
    ensurePyramidSource(photo);
    if (photo._pyramidPromise) {
      btn.textContent = '잡티 계산 마무리 중…';
      await photo._pyramidPromise.catch(() => {});
      btn.textContent = '렌더링…';
    }
    uploadSource(photo);
    const mesh = meshFor(photo, 96);
    renderer.setWarpMesh(mesh);
    renderer.setFaceUniforms(buildFaceUniforms(photo.faceParams || []));
    const uniforms = buildUniforms(photo.params);
    // big exports can exceed what the GPU can allocate; step down instead of failing
    let imageData = null;
    let outW = 0;
    let outH = 0;
    for (const side of [EXPORT_MAX_SIDE, 4096, 2048]) {
      const size = exportSizeFor(photo, side);
      if (outW && size.w >= outW) continue;
      outW = size.w;
      outH = size.h;
      imageData = renderer.readPixels(outW, outH, {
        uniforms, split: 0, showOriginal: false, seed: 11,
      });
      if (imageData && imageData.width === outW && imageData.height === outH) break;
      imageData = null;
    }
    if (!imageData) throw new Error('render failed');
    const reduced = outW < exportSizeFor(photo).w;
    const canvas = document.createElement('canvas');
    canvas.width = outW;
    canvas.height = outH;
    canvas.getContext('2d').putImageData(imageData, 0, 0);
    const mime = state.exportFormat === 'png' ? 'image/png' : 'image/jpeg';
    const quality = state.exportQuality / 100;
    let blob = await new Promise((resolve) => canvas.toBlob(resolve, mime, quality));
    if (!blob) throw new Error('encode failed');
    if (mime === 'image/jpeg') blob = await withOriginalExif(blob, photo, outW, outH);
    const base = (photo.name || 'xynxpix').replace(/\.[^.]+$/, '') || 'xynxpix';
    const ext = state.exportFormat === 'png' ? 'png' : 'jpg';
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `xynxpix_${base}.${ext}`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
    state.lastExport = { name: a.download, size: blob.size, type: mime, width: outW, height: outH };
    toast(`내보냈습니다 · ${outW}×${outH} ${ext.toUpperCase()} ${(blob.size / 1024).toFixed(0)}KB`
      + (reduced ? ' · GPU 메모리 한도로 크기를 줄였습니다' : ''), reduced ? 4000 : 2200);
    closeExport();
  } catch (err) {
    console.error('export failed', err);
    toast('내보내기에 실패했습니다');
  } finally {
    btn.disabled = false;
    btn.textContent = '내보내기';
    invalidateWarp();
    renderer.sourceId = photo.id;
    scheduleRender();
  }
}

/** Copy the original JPEG's EXIF into the export (camera, date, GPS…); see core/exif.js. */
async function withOriginalExif(blob, photo, width, height) {
  try {
    const file = photo.file;
    if (!file || !/jpe?g$/i.test(file.type || file.name || '')) return blob;
    const original = new Uint8Array(await file.arrayBuffer());
    const seg = extractExifSegment(original);
    const prepared = seg && prepareExifForExport(seg, { width, height });
    if (!prepared) return blob;
    const encoded = new Uint8Array(await blob.arrayBuffer());
    return new Blob([insertExifSegment(encoded, prepared)], { type: blob.type });
  } catch (err) {
    console.warn('EXIF copy skipped', err);
    return blob;
  }
}

/* --------------------------------------------------------------- events */
function bindEvents() {
  $('btnAdd').addEventListener('click', () => $('fileInput').click());
  $('btnEmptyOpen').addEventListener('click', () => $('fileInput').click());
  $('btnEmptySample').addEventListener('click', loadSample);
  $('fileInput').addEventListener('change', async (e) => {
    await addFiles(e.target.files);
    e.target.value = '';
  });

  $('btnUndo').addEventListener('click', undo);
  $('btnRedo').addEventListener('click', redo);
  $('btnCopy').addEventListener('click', copyCurrent);
  $('btnPaste').addEventListener('click', pasteCurrent);
  $('btnApplyAll').addEventListener('click', applyAll);
  $('btnReset').addEventListener('click', resetPhoto);
  $('btnSheetCopy').addEventListener('click', copyCurrent);
  $('btnSheetPaste').addEventListener('click', pasteCurrent);
  $('btnSheetAll').addEventListener('click', applyAll);
  $('btnSheetReset').addEventListener('click', resetPhoto);
  $('btnCompare').addEventListener('click', () => setCompare(!state.compareOn));
  $('btnExport').addEventListener('click', openExport);
  $('btnCloseExport').addEventListener('click', closeExport);
  $('btnExportCancel').addEventListener('click', closeExport);
  $('btnExportRun').addEventListener('click', runExport);
  $('exportModal').addEventListener('click', (e) => {
    if (e.target === $('exportModal')) closeExport();
  });
  $('exportFormat').addEventListener('click', (e) => {
    const btn = e.target.closest('[data-format]');
    if (!btn) return;
    state.exportFormat = btn.dataset.format;
    [...$('exportFormat').children].forEach((b) => b.classList.toggle('active', b === btn));
    $('qualityRow').style.display = state.exportFormat === 'png' ? 'none' : '';
  });
  $('exportQuality').addEventListener('input', (e) => {
    state.exportQuality = Number(e.target.value);
    $('qualityValue').textContent = String(state.exportQuality);
  });

  // original (long press / hold)
  const btnOriginal = $('btnOriginal');
  btnOriginal.addEventListener('pointerdown', (e) => {
    e.preventDefault();
    state.showOriginal = true;
    btnOriginal.setAttribute('aria-pressed', 'true');
    scheduleRender();
  });
  const endOriginal = () => {
    if (!state.showOriginal) return;
    state.showOriginal = false;
    btnOriginal.setAttribute('aria-pressed', 'false');
    scheduleRender();
  };
  ['pointerup', 'pointerleave', 'pointercancel'].forEach((ev) => btnOriginal.addEventListener(ev, endOriginal));

  // canvas: tap = pick person, long press = original, spot mode = heal, compare drag
  const holder = $('canvasHolder');
  let longPressTimer = null;
  let dragPointer = null;
  let dragging = false;
  let press = null;

  const startCompareDrag = (clientX) => {
    const rect = $('canvas').getBoundingClientRect();
    if (!rect.width) return;
    setSplit((clientX - rect.left) / rect.width);
  };

  holder.addEventListener('pointerdown', (e) => {
    const photo = activePhoto();
    if (!photo) return;
    const canvas = $('canvas');
    if (e.target !== canvas && !e.target.closest('#compareHandle')) return;
    if (state.spotMode && e.target === canvas) {
      e.preventDefault();
      addSpotAt(e.clientX, e.clientY);
      return;
    }
    const onHandle = e.target.closest('#compareHandle');
    if (state.compareOn && (onHandle || e.target === canvas)) {
      dragging = true;
      dragPointer = e.pointerId;
      holder.setPointerCapture?.(e.pointerId);
      startCompareDrag(e.clientX);
      return;
    }
    if (e.target === canvas) {
      press = { x: e.clientX, y: e.clientY, t: performance.now() };
      longPressTimer = setTimeout(() => {
        longPressTimer = null;
        press = null;
        state.showOriginal = true;
        scheduleRender();
      }, 320);
    }
  });
  holder.addEventListener('pointermove', (e) => {
    if (!dragging) return;
    if (longPressTimer) { clearTimeout(longPressTimer); longPressTimer = null; }
    startCompareDrag(e.clientX);
  });
  const endPointer = (e) => {
    if (longPressTimer) { clearTimeout(longPressTimer); longPressTimer = null; }
    if (dragging) {
      dragging = false;
      dragPointer = null;
    }
    if (state.showOriginal) {
      state.showOriginal = false;
      scheduleRender();
    }
    if (press && e) {
      const dt = performance.now() - press.t;
      const dist = Math.hypot(e.clientX - press.x, e.clientY - press.y);
      press = null;
      if (dt < 320 && dist < 8 && !state.spotMode) {
        selectFaceAt(e.clientX, e.clientY);
      }
    }
    press = null;
  };
  holder.addEventListener('pointerup', endPointer);
  holder.addEventListener('pointercancel', () => endPointer(null));
  holder.addEventListener('pointerleave', (e) => { if (!dragging) endPointer(e); });
  holder.addEventListener('contextmenu', (e) => e.preventDefault());

  // AI Lab, AI Auto, AI Auto Eye-Level, AI Color Match
  $('btnAILab')?.addEventListener('click', () => {
    aiLab?.open(activePhoto());
  });
  $('btnAIAuto')?.addEventListener('click', () => {
    applyPreset('auto');
  });
  $('btnAutoLevel')?.addEventListener('click', () => {
    const photo = activePhoto();
    if (!photo || !photo.faces?.length) { toast('얼굴이 검출된 사진에서 눈 수평을 맞출 수 있습니다.'); return; }
    if (photo.detecting) { toast('얼굴 분석이 끝난 뒤에 다시 눌러 주세요.'); return; }
    const src = photo.sourceCanvas || photo.bitmap;
    const deg = autoEyeLevelAngle(photo.faces, src.width, src.height);
    if (Math.abs(deg) < 0.2) { toast('이미 눈 수평이 맞습니다.'); return; }
    const crop = { ...defaultCrop(), rotationDegrees: deg };
    const leveled = applyCropToCanvas(src, crop);
    replacePhotoSource(photo, leveled);
    toast(`AI 눈 수평 자동 회전 적용 (${deg > 0 ? '+' : ''}${deg}°)`);
  });
  $('btnColorMatch')?.addEventListener('click', () => {
    if (!activePhoto()) { toast('먼저 사진을 열어 주세요.'); return; }
    $('colorRefInput')?.click();
  });
  $('colorRefInput')?.addEventListener('change', async (e) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    const photo = activePhoto();
    if (!file || !photo) return;
    const refCanvas = await loadImageBitmap(file);
    const sample96 = (cnv) => {
      const c = document.createElement('canvas');
      c.width = 96; c.height = 96;
      c.getContext('2d').drawImage(cnv, 0, 0, 96, 96);
      return c.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, 96, 96).data;
    };
    const matched = matchColorLook(sample96(photo.sourceCanvas || photo.bitmap), sample96(refCanvas), 0.85);
    photo.params = normalizeParams({ ...photo.params, ...matched });
    commitDoc(photo);
    syncControls();
    scheduleRender();
    toast(`AI 컬러 매칭 적용 · ${file.name}`);
  });

  // drag & drop
  const overlay = $('dropOverlay');
  let dragDepth = 0;
  ['dragenter', 'dragover'].forEach((ev) => holder.addEventListener(ev, (e) => {
    e.preventDefault();
    if (ev === 'dragenter') dragDepth++;
    overlay.hidden = false;
  }));
  ['dragleave', 'dragend'].forEach((ev) => holder.addEventListener(ev, () => {
    dragDepth = Math.max(0, dragDepth - 1);
    if (!dragDepth) overlay.hidden = true;
  }));
  holder.addEventListener('drop', async (e) => {
    e.preventDefault();
    dragDepth = 0;
    overlay.hidden = true;
    if (e.dataTransfer?.files?.length) await addFiles(e.dataTransfer.files);
  });

  // keyboard
  window.addEventListener('keydown', (e) => {
    const mod = e.metaKey || e.ctrlKey;
    if (mod && e.key.toLowerCase() === 'z') {
      e.preventDefault();
      if (e.shiftKey) redo(); else undo();
    } else if (mod && e.key.toLowerCase() === 'y') {
      e.preventDefault();
      redo();
    } else if (e.key === 'Escape') {
      if (state.spotMode) setSpotMode(false);
      else if ($('exportModal') && !$('exportModal').hidden) closeExport();
    } else if (e.key === 'b' || e.key === 'B') {
      if (document.activeElement?.tagName === 'INPUT') return;
      setCompare(!state.compareOn);
    } else if (e.key === 'e' || e.key === 'E') {
      if (document.activeElement?.tagName === 'INPUT') return;
      openExport();
    } else if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
      if (document.activeElement?.tagName === 'INPUT') return;
      const photo = activePhoto();
      if (!photo) return;
      const id = nextPhotoId(state.photos, photo.id, e.key === 'ArrowRight' ? 1 : -1);
      if (id) setActive(id);
    }
  });

  window.addEventListener('resize', () => scheduleRender());
  if (window.ResizeObserver) {
    new ResizeObserver(() => scheduleRender()).observe($('canvasHolder'));
  }
}

/* ------------------------------------------------------------------ boot */
function boot() {
  renderer = new XynxPixRenderer($('canvas'));
  if (!renderer.ok) {
    toast('이 브라우저는 WebGL2를 지원하지 않습니다. 최신 Chrome/Edge/Safari를 사용해 주세요.', 6000);
    return;
  }

  renderer.onContextLost = () => {
    toast('그래픽 메모리가 초기화되었습니다. 잠시 후 다시 그립니다.', 3000);
  };
  renderer.onContextRestored = () => {
    const photo = activePhoto();
    if (photo) {
      uploadSource(photo);
      uploadMask(photo);
      invalidateWarp();
    }
    scheduleRender();
  };

  const deskActions = {
    onSliderInput,
    onSliderCommit,
    onSliderReset,
    onChoice,
    onPreset: applyPreset,
    onResetGroup: resetGroup,
    onSpotToggle: () => setSpotMode(!state.spotMode),
    onSpotClear: clearSpots,
    onSpotSize: setSpotSize,
    onSelectFace: selectFace,
  };
  controls = [
    new Controls({ tabsEl: $('panelTabs'), bodyEl: $('panelBody'), actions: deskActions }),
    new Controls({ tabsEl: $('sheetTabs'), bodyEl: $('sheetBody'), actions: deskActions, compact: true }),
  ];

  aiLab = new AILabWorkspace({
    onToast: toast,
    onApply: (bakedCanvas, label) => {
      const photo = activePhoto();
      if (!photo || !bakedCanvas) return;
      replacePhotoSource(photo, bakedCanvas);
      toast(`AI Lab 배경 혼합 적용 완료 · ${label}`);
    },
  });

  bindEvents();
  updateEmpty();
  updateClipboardButtons();
  syncControls();
  renderFaceChips();
  updateBadge();
  updateMeta();

  // warm up the local AI models in the background (no user photo needed)
  state.detectorState = 'loading';
  state.detector.init().then(() => {
    state.detectorState = 'ready';
    updateBadge();
  }).catch((err) => {
    state.detectorState = 'failed';
    state.detectorError = String(err && err.message || err);
    console.warn('AI model unavailable', state.detectorError);
    updateBadge();
  });
  // Pose and segmentation are heavier: they warm up with the first photo so the
  // app becomes usable immediately (queueDetection awaits them before masking).


  if ('serviceWorker' in navigator) {
    window.addEventListener('load', () => {
      navigator.serviceWorker.register('./sw.js', { scope: './' }).catch((err) => {
        console.warn('service worker registration failed', err);
      });
    });
  }

  document.body.dataset.ready = '1';
  window.__xynxpix = {
    state, renderer, view, applyPreset, setCompare, setSplit, addFiles, runExport,
    selectFace, setSpotMode, addSpotAt, clearSpots, setSpotSize, capabilities,
  };
}

boot();
