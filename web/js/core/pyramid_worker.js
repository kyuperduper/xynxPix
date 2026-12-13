/**
 * Pass 0 off the main thread: automatic blemish detection + pyramid PatchMatch
 * inpaint. The main thread posts the RGBA pixels and the 512² skin mask; we
 * answer with the healed pixels (transferred, not copied).
 */
import { detectAutoBlemishMask, pyramidInpaint } from './pyramid_inpaint.js';

self.onmessage = (e) => {
  const { id, rgba, width, height, skin, maskSize, sens } = e.data || {};
  try {
    const pixels = new Uint8ClampedArray(rgba);
    const holeMask = detectAutoBlemishMask(pixels, width, height, new Uint8ClampedArray(skin), maskSize, sens);
    const healed = pyramidInpaint(pixels, width, height, holeMask, sens);
    self.postMessage({ id, ok: true, rgba: healed.buffer, width, height }, [healed.buffer]);
  } catch (err) {
    self.postMessage({ id, ok: false, error: String(err && err.message || err) });
  }
};
