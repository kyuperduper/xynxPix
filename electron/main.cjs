// XynxPixGo (hybrid) main process.
// Serves the web UI from the local ../web tree over a custom
// protocol and exposes a small native bridge for local model lookup.
const { app, BrowserWindow, ipcMain, dialog, protocol } = require('electron');
const fs = require('node:fs');
const path = require('node:path');
const { NativeOnnxFaceEngine } = require('./native_onnx.cjs');

// The page-origin fetch() API does not support arbitrary custom
// schemes; without supportFetchAPI, MediaPipe's WASM loader fails
// with "URL scheme \"xynxpix\" is not supported" and face detection
// never initializes. Register the scheme as privileged (standard,
// secure, fetch-capable) before app-ready.
protocol.registerSchemesAsPrivileged([
  {
    scheme: 'xynxpix',
    privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: true, stream: true },
  },
]);

const WEB_ROOT = path.join(__dirname, '..', 'web');
const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.wasm': 'application/wasm',
  '.task': 'application/octet-stream',
  '.tflite': 'application/octet-stream',
  '.onnx': 'application/octet-stream',
};

function registerProtocol() {
  protocol.handle('xynxpix', async (request) => {
    const url = new URL(request.url);
    let rel;
    try {
      rel = decodeURIComponent(url.pathname).replace(/^\/+/, '') || 'index.html';
    } catch {
      return new Response('bad request', { status: 400 });
    }
    const filePath = path.normalize(path.join(WEB_ROOT, rel));
    // a bare startsWith(WEB_ROOT) would also accept sibling folders like ../web-other
    if (!filePath.startsWith(WEB_ROOT + path.sep)) {
      return new Response('forbidden', { status: 403 });
    }
    try {
      const data = await fs.promises.readFile(filePath);
      const type = MIME[path.extname(filePath).toLowerCase()] || 'application/octet-stream';
      return new Response(data, { headers: { 'content-type': type } });
    } catch {
      return new Response('not found', { status: 404 });
    }
  });
}

let manifestCache = { dir: null, rows: null };

function modelsDir() {
  return process.env.XYNXPIX_MODELS_DIR || manifestCache.dir || null;
}

async function loadManifest(dir) {
  if (manifestCache.dir === dir && manifestCache.rows) return manifestCache.rows;
  const text = await fs.promises.readFile(path.join(dir, 'manifest.tsv'), 'utf8');
  const lines = text.split(/\r?\n/);
  const header = lines[0].split('\t');
  const nameIdx = header.indexOf('name');
  const rows = new Map();
  for (const line of lines.slice(1)) {
    if (!line) continue;
    const cols = line.split('\t');
    if (nameIdx >= 0 && cols[nameIdx]) rows.set(cols[nameIdx], cols);
  }
  manifestCache = { dir, rows };
  return rows;
}

function registerIpc() {
  ipcMain.handle('model:lookup', async (_event, hashId) => {
    const dir = modelsDir();
    if (!dir) return { ok: false, error: 'models dir not set (pick one first)' };
    try {
      const rows = await loadManifest(dir);
      const row = rows.get(String(hashId));
      if (!row) return { ok: false, error: `hashId ${hashId} not in manifest` };
      const idx = Number(row[0]);
      const rel = path.join('extracted', 'raw_binary', `${String(idx).padStart(4, '0')}_${row[1]}`);
      return { ok: true, path: path.join(dir, rel), member: `${String(idx).padStart(4, '0')}_${row[1]}` };
    } catch (err) {
      return { ok: false, error: String(err && err.message || err) };
    }
  });

  ipcMain.handle('dialog:pick-models-dir', async () => {
    const result = await dialog.showOpenDialog({ properties: ['openDirectory'] });
    if (result.canceled || !result.filePaths.length) return { ok: false };
    manifestCache = { dir: result.filePaths[0], rows: null };
    return { ok: true, dir: result.filePaths[0] };
  });

  // Open-source ONNX models directory resolution (Face Parsing / Matting / MediaPipe)
  const OPEN_MODEL_ALLOWLIST = new Set([
    'face_detector.onnx',
    'face_mesh.onnx',
    'selfie_multiclass.onnx',
    'face_parsing.onnx',
    'portrait_matting.onnx',
  ]);

  function resolveOpenModelsDir() {
    const candidates = [
      modelsDir(),
      process.resourcesPath ? path.join(process.resourcesPath, 'models') : null,
      path.join(__dirname, '..', 'Resources', 'models'),
    ].filter(Boolean);
    for (const dir of candidates) {
      if (fs.existsSync(dir)) return dir;
    }
    return null;
  }

  const nativeOnnx = new NativeOnnxFaceEngine(resolveOpenModelsDir);

  ipcMain.handle('onnx:status', async () => nativeOnnx.status());

  ipcMain.handle('onnx:detect-faces', async (_event, payload) => {
    try {
      return await nativeOnnx.detectFaces(payload);
    } catch (err) {
      return { ok: false, reason: String(err && err.message || err) };
    }
  });

  ipcMain.handle('model:list-open', async () => {
    const dir = resolveOpenModelsDir();
    if (!dir) return { ok: true, dir: null, models: [] };
    try {
      const entries = await fs.promises.readdir(dir);
      const models = entries.filter((name) => OPEN_MODEL_ALLOWLIST.has(name));
      return { ok: true, dir, models };
    } catch (err) {
      return { ok: false, error: String(err && err.message || err), models: [] };
    }
  });

  ipcMain.handle('model:read-open', async (_event, fileName) => {
    if (typeof fileName !== 'string' || !OPEN_MODEL_ALLOWLIST.has(fileName)) {
      return { ok: false, error: 'model not in open allowlist' };
    }
    const dir = resolveOpenModelsDir();
    if (!dir) return { ok: false, error: 'open models dir not found' };
    try {
      const target = path.join(dir, fileName);
      const data = await fs.promises.readFile(target);
      return { ok: true, fileName, bytes: new Uint8Array(data) };
    } catch (err) {
      return { ok: false, error: String(err && err.message || err) };
    }
  });
}

function createWindow() {
  const iconFile = process.platform === 'win32' ? 'icon.ico' : 'icon.png';
  const iconPath = path.join(__dirname, iconFile);
  const win = new BrowserWindow({
    width: 1440,
    height: 900,
    minWidth: 1080,
    minHeight: 700,
    title: 'XynxPixGo',
    backgroundColor: '#0f1014',
    icon: fs.existsSync(iconPath) ? iconPath : undefined,
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      contextIsolation: true,
      nodeIntegration: false,
    },
  });
  win.loadURL('xynxpix://app/index.html');
  return win;
}

app.whenReady().then(() => {
  registerProtocol();
  registerIpc();
  createWindow();
  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow();
  });
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});
