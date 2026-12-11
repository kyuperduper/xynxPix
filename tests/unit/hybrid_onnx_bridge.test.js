import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const nativeOnnx = require('../../electron/native_onnx.cjs');

test('hybrid ONNX bridge selects DirectML on Windows, CoreML on macOS, CUDA on Linux', () => {
  assert.deepEqual(nativeOnnx.selectExecutionProviders('win32'), ['dml', 'cuda', 'cpu']);
  assert.deepEqual(nativeOnnx.selectExecutionProviders('darwin'), ['coreml', 'cpu']);
  assert.deepEqual(nativeOnnx.selectExecutionProviders('linux'), ['cuda', 'cpu']);
  assert.equal(nativeOnnx.MAX_FACES_CAP, 32);
});

test('BlazeFace anchor decoding + NMS handles up to 32 faces cleanly', () => {
  const anchors128 = nativeOnnx.generateBlazeFaceAnchors(128);
  assert.equal(anchors128.length, 896);
  const anchors192 = nativeOnnx.generateBlazeFaceAnchors(192);
  assert.equal(anchors192.length, 2304);

  // Create 40 well-separated boxes + 1 overlapping duplicate and verify cap at 32
  const boxes = [];
  for (let i = 0; i < 40; i++) {
    const col = i % 8;
    const row = Math.floor(i / 8);
    boxes.push({
      x0: col * 0.12 + 0.01,
      y0: row * 0.18 + 0.01,
      x1: col * 0.12 + 0.08,
      y1: row * 0.18 + 0.12,
      score: 0.99 - i * 0.005,
    });
  }
  boxes.push({ ...boxes[0], score: 0.5 }); // overlapping duplicate should be suppressed
  const kept = nativeOnnx.nmsBoxes(boxes, 0.3, 32);
  assert.equal(kept.length, 32);
  assert.ok(kept[0].score > kept[31].score);
});

test('NativeOnnxFaceEngine falls back gracefully when models dir is absent', async () => {
  const engine = new nativeOnnx.NativeOnnxFaceEngine(() => null);
  const st = engine.status();
  assert.equal(st.ok, true);
  assert.equal(st.available, false);
  assert.equal(st.maxFaces, 32);

  const res = await engine.detectFaces({
    rgba: new Uint8Array(16 * 16 * 4),
    width: 16,
    height: 16,
    maxFaces: 32,
  });
  assert.equal(res.ok, false);
  assert.ok(typeof res.reason === 'string' && res.reason.length > 0);
});

test('Windows packaging assets (.ico, .png, electron-builder config, CI workflow) exist and are valid', () => {
  const root = path.resolve(process.cwd());
  const icoPath = path.join(root, 'electron', 'icon.ico');
  const pngPath = path.join(root, 'electron', 'icon.png');
  const ciPath = path.join(root, '.github', 'workflows', 'build-windows.yml');
  const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));

  const ico = fs.readFileSync(icoPath);
  assert.equal(ico.readUInt16LE(0), 0); // reserved
  assert.equal(ico.readUInt16LE(2), 1); // ICO type
  assert.equal(ico.readUInt16LE(4), 5); // 5 multi-res icons (16..256)
  assert.ok(fs.statSync(pngPath).size > 10000);
  assert.ok(fs.readFileSync(ciPath, 'utf8').includes('windows-latest'));
  assert.equal(pkg.build.win.icon, 'electron/icon.ico');
  assert.ok(pkg.scripts['dist:win'].startsWith('electron-builder --win nsis portable --x64'));
});
