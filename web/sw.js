/* XynxPix service worker — offline app shell + locally bundled AI models */
const VERSION = 'xynxpix-v6';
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
  './vendor/models/face_landmarker.task',
  './vendor/models/pose_landmarker_lite.task',
  './vendor/models/selfie_multiclass_256x256.tflite',
];

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(SHELL_CACHE);
    await Promise.all(SHELL.map((url) => cache.add(url).catch(() => {})));
    self.skipWaiting();
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter((k) => !k.startsWith(VERSION)).map((k) => caches.delete(k)));
    await self.clients.claim();
    // warm the AI runtime in the background so the app also works offline
    const cache = await caches.open(VENDOR_CACHE);
    for (const url of VENDOR) {
      try {
        if (!(await cache.match(url))) await cache.add(url);
      } catch (err) {
        /* ignore — retried on next fetch */
      }
    }
  })());
});

async function cacheFirst(request, cacheName) {
  const cache = await caches.open(cacheName);
  const hit = await cache.match(request);
  if (hit) return hit;
  const res = await fetch(request);
  if (res && res.ok) cache.put(request, res.clone());
  return res;
}

async function staleWhileRevalidate(request, cacheName) {
  const cache = await caches.open(cacheName);
  const hit = await cache.match(request);
  const network = fetch(request).then((res) => {
    if (res && res.ok) cache.put(request, res.clone());
    return res;
  }).catch(() => null);
  return hit || (await network) || Response.error();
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

  event.respondWith(staleWhileRevalidate(req, RUNTIME_CACHE));
});
