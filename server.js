/**
 * XynxPix — zero-dependency static server for local development and tests.
 * Serves ./web as the site root. Never indexes directories.
 */
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.join(__dirname, 'web');
const PORT = Number(process.env.PORT || 4173);
const HOST = process.env.HOST || '127.0.0.1';

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.webmanifest': 'application/manifest+json; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.wasm': 'application/wasm',
  '.task': 'application/octet-stream',
  '.tflite': 'application/octet-stream',
  '.map': 'application/json; charset=utf-8',
  '.txt': 'text/plain; charset=utf-8',
};

/**
 * Map a request path to a file inside ROOT, or null when it is malformed
 * (bad %-escape) or points outside ROOT (including sibling folders such as
 * ../web-other, which a bare startsWith(ROOT) check would let through).
 */
export function resolveSafe(urlPath, root = ROOT) {
  let clean;
  try {
    clean = decodeURIComponent(String(urlPath).split('?')[0].split('#')[0]);
  } catch {
    return null;
  }
  if (clean.includes('\0')) return null;
  const base = path.resolve(root);
  const rel = clean === '/' ? '/index.html' : clean;
  const full = path.resolve(path.join(base, rel));
  if (full !== base && !full.startsWith(base + path.sep)) return null;
  return full;
}

export function createServer() {
  return http.createServer((req, res) => {
    let full = null;
    try {
      full = resolveSafe(req.url || '/');
    } catch {
      full = null;
    }
    if (!full) {
      res.writeHead(400, { 'content-type': 'text/plain; charset=utf-8' }).end('Bad request');
      return;
    }
    fs.stat(full, (err, stat) => {
      let file = full;
      if (!err && stat.isDirectory()) file = path.join(full, 'index.html');
      fs.readFile(file, (readErr, buf) => {
        if (readErr) {
          res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' }).end('Not found');
          return;
        }
        const ext = path.extname(file).toLowerCase();
        res.writeHead(200, {
          'content-type': MIME[ext] || 'application/octet-stream',
          'cache-control': 'no-cache',
          'service-worker-allowed': '/',
        });
        res.end(buf);
      });
    });
  });
}

if (process.argv[1] && path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url))) {
  createServer().listen(PORT, HOST, () => {
    console.log(`XynxPix dev server → http://${HOST}:${PORT}/`);
  });
}
