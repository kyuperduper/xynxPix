/**
 * Runs the automatic pyramid blemish pass in a module Worker so the editor stays
 * responsive (a 12 MP photo takes seconds). Falls back to the synchronous path
 * when Workers are unavailable. Only the newest request per photo is applied by
 * the caller; older replies are dropped by comparing keys.
 */
import { buildAutoPyramidCanvas } from './pyramid_inpaint.js';

let worker = null;
let workerBroken = false;
let nextId = 0;
const pending = new Map();

function getWorker() {
  if (workerBroken || typeof Worker === 'undefined') return null;
  if (worker) return worker;
  try {
    worker = new Worker(new URL('./pyramid_worker.js', import.meta.url), { type: 'module' });
    worker.onmessage = (e) => {
      const msg = e.data || {};
      const job = pending.get(msg.id);
      if (!job) return;
      pending.delete(msg.id);
      if (msg.ok) job.resolve(msg);
      else job.reject(new Error(msg.error || 'pyramid worker failed'));
    };
    worker.onerror = (e) => {
      workerBroken = true;
      for (const job of pending.values()) job.reject(e instanceof Error ? e : new Error('pyramid worker error'));
      pending.clear();
      try { worker.terminate(); } catch { /* ignore */ }
      worker = null;
    };
  } catch {
    workerBroken = true;
    worker = null;
  }
  return worker;
}

/** sensitivity: 0..100 slider value. Resolves to a canvas, or null when there is nothing to do. */
export async function buildAutoPyramidCanvasAsync(bitmap, skinMaskCanvas, sensitivity) {
  const sens = Math.max(0, Math.min(1, (Number(sensitivity) || 0) / 100));
  if (sens <= 0.05 || !bitmap || !skinMaskCanvas || typeof document === 'undefined') return null;
  const w = bitmap.width;
  const h = bitmap.height;
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.drawImage(bitmap, 0, 0);
  const img = ctx.getImageData(0, 0, w, h);
  const maskSize = skinMaskCanvas.width;
  const skin = skinMaskCanvas.getContext('2d', { willReadFrequently: true })
    .getImageData(0, 0, maskSize, maskSize).data;

  const wk = getWorker();
  if (!wk) return buildAutoPyramidCanvas(bitmap, skinMaskCanvas, sensitivity);
  const id = ++nextId;
  const rgbaCopy = img.data.slice().buffer;
  const skinCopy = skin.slice().buffer;
  let reply;
  try {
    reply = await new Promise((resolve, reject) => {
      pending.set(id, { resolve, reject });
      wk.postMessage({ id, rgba: rgbaCopy, width: w, height: h, skin: skinCopy, maskSize, sens },
        [rgbaCopy, skinCopy]);
    });
  } catch {
    // worker could not load (old Safari without module workers): do it inline
    return buildAutoPyramidCanvas(bitmap, skinMaskCanvas, sensitivity);
  }
  img.data.set(new Uint8ClampedArray(reply.rgba));
  ctx.putImageData(img, 0, 0);
  return c;
}
