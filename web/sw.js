/* XynxPix service worker — offline app shell + locally bundled AI models */
const VERSION = 'xynxpix-v7';
const SHELL_CACHE = `${VERSION}-shell`;
const RUNTIME_CACHE = `${VERSION}-runtime`;
const VENDOR_CACHE = `${VERSION}-vendor`;

const SHELL = [
  './',
  './index.html',
  './manifest.json',
  './css/app.css',
  './js/app.js',
  './js/gl/renderer.js',
  './js/gl/shaders.js',
  './js/core/adjustments.js',
  './js/core/body.js',
  './js/core/palette.js',
  './js/core/doc_state.js',
  './js/core/face_state.js',
  './js/core/heal.js',
  './js/core/pyramid_inpaint.js',
  './js/core/pyramid_async.js',
  './js/core/pyramid_worker.js',
  './js/core/exif.js',
  './js/core/crop_transform.js',
  './js/core/ailab_compositor.js',
  './js/core/history.js',
  './js/core/mask_shapes.js',
  './js/core/presets.js',
  './js/core/project.js',
  './js/core/retouch.js',
  './js/core/warp.js',
  './js/face/detector.js',
  './js/face/pose.js',
  './js/face/segmenter.js',
  './js/face/masks.js',
  './js/ui/controls.js',
  './js/ui/ailab_ui.js',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './icons/icon-maskable-512.png',
  './samples/portrait.jpg',
  './samples/landscape.jpg',
];

const VENDOR = [
  './vendor/mediapipe/vision_bundle.mjs',
  './vendor/mediapipe/wasm/vision_wasm_internal.js',
  './vendor/mediapipe/wasm/vision_wasm_internal.wasm',
  './vendor/mediapipe/wasm/vision_wasm_nosimd_internal.js',
  './vendor/mediapipe/wasm/vision_wasm_nosimd_internal.wasm',
  './vendor/models/face_landmarker.task',
  './vendor/models/pose_landmarker_lite.task',
  './vendor/models/selfie_multiclass_256x256.tflite',
];

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(SHELL_CACHE);
    // all-or-nothing: a half-cached shell would break the first offline start.
    // 'reload' bypasses the HTTP cache so a new version never caches old files.
    await cache.addAll(SHELL.map((url) => new Request(url, { cache: 'reload' })));
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter((k) => !k.startsWith(VERSION)).map((k) => caches.delete(k)));
    await self.clients.claim();
  })());
  // warm the AI runtime in the background so the app also works offline.
  // Not awaited by activate: a slow model download must not hold up the page.
  warmVendor();
});

async function warmVendor() {
  const cache = await caches.open(VENDOR_CACHE);
  for (const url of VENDOR) {
    try {
      if (!(await cache.match(url))) await cache.add(url);
    } catch {
      /* ignore — retried on next fetch */
    }
  }
}

/** Any cache of this version (shell, runtime or vendor). */
async function fromCache(request) {
  const keys = await caches.keys();
  for (const key of keys) {
    if (!key.startsWith(VERSION)) continue;
    const cache = await caches.open(key);
    const hit = await cache.match(request, { ignoreSearch: true });
    if (hit) return hit;
  }
  return null;
}

async function cacheFirst(request, cacheName) {
  const hit = await fromCache(request);
  if (hit) return hit;
  const res = await fetch(request);
  if (res && res.ok) (await caches.open(cacheName)).put(request, res.clone());
  return res;
}

/**
 * App code: network first so every module comes from the same version, then the
 * cached copy when offline. (Shell files live in the shell cache, so the lookup
 * has to cover every cache, not only the runtime one.)
 */
async function networkFirst(request, cacheName) {
  try {
    const res = await fetch(request);
    if (res && res.ok) (await caches.open(cacheName)).put(request, res.clone());
    return res;
  } catch {
    return (await fromCache(request)) || Response.error();
  }
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  if (req.mode === 'navigate') {
    event.respondWith((async () => {
      try {
        return await fetch(req);
      } catch {
        const cache = await caches.open(SHELL_CACHE);
        return (await cache.match('./index.html')) || (await cache.match('./')) || Response.error();
      }
    })());
    return;
  }

  if (url.pathname.includes('/vendor/')) {
    event.respondWith(cacheFirst(req, VENDOR_CACHE));
    return;
  }

  event.respondWith(networkFirst(req, RUNTIME_CACHE));
});
