import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { stampFaceIndex, FACE_INDEX_STEPS } from '../../web/js/face/masks.js';
import {
  jpegSegments, extractExifSegment, prepareExifForExport, insertExifSegment,
} from '../../web/js/core/exif.js';
import { resolveSafe } from '../../server.js';

const ROOT_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');

/* ------------------------------------------------------------ face index */
// mirror of faceIndexFromCode() in gl/shaders.js
function decode(byte) {
  const code = byte / 255;
  if (code < 0.014) return -1;
  return Math.max(1, Math.min(32, Math.floor((code * 255 + 3.5) / 7))) - 1;
}

test('face index: antialiased coverage never produces a third person at a shared edge', () => {
  const n = 4;
  const codes = new Uint8Array(n);
  // person 0 covers px 0-1 fully, px 2 at 60%, px 3 at 10% (antialiased edge)
  const a = new Uint8ClampedArray([0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 153, 0, 0, 0, 26]);
  // person 31 covers px 1 at 45% and px 2-3 fully
  const b = new Uint8ClampedArray([0, 0, 0, 0, 0, 0, 0, 115, 0, 0, 0, 255, 0, 0, 0, 255]);
  stampFaceIndex(codes, a, 0);
  stampFaceIndex(codes, b, 31);
  const people = [...codes].map(decode);
  assert.deepEqual(people, [0, 0, 31, 31]);
  for (const c of codes) assert.ok(c === 0 || c % FACE_INDEX_STEPS === 0, `exact code ${c}`);
});

test('face index: every code 1..32 decodes back to its person', () => {
  for (let i = 0; i < 32; i++) {
    const codes = new Uint8Array(1);
    stampFaceIndex(codes, new Uint8ClampedArray([0, 0, 0, 255]), i);
    assert.equal(decode(codes[0]), i);
  }
  const codes = new Uint8Array(1);
  stampFaceIndex(codes, new Uint8ClampedArray([0, 0, 0, 255]), 32);
  assert.equal(codes[0], 0, 'person 33+ is ignored');
});

/* ----------------------------------------------------------------- EXIF */
function tiffWithTags({ le = true, orientation = 6, pixelX = 4000, pixelY = 3000, thumb = true } = {}) {
  // header(8) + IFD0 (2 entries) + ExifIFD (2 entries) + IFD1 (2 entries) + thumb bytes
  const entries0 = 2;
  const ifd0 = 8;
  const ifd0Size = 2 + entries0 * 12 + 4;
  const exif = ifd0 + ifd0Size;
  const exifSize = 2 + 2 * 12 + 4;
  const ifd1 = exif + exifSize;
  const ifd1Size = 2 + 2 * 12 + 4;
  const thumbOff = ifd1 + ifd1Size;
  const thumbLen = 16;
  const buf = new ArrayBuffer(thumbOff + thumbLen);
  const v = new DataView(buf);
  v.setUint16(0, le ? 0x4949 : 0x4d4d);
  v.setUint16(2, 42, le);
  v.setUint32(4, ifd0, le);
  const entry = (at, tag, type, count, value) => {
    v.setUint16(at, tag, le); v.setUint16(at + 2, type, le); v.setUint32(at + 4, count, le);
    if (type === 3) v.setUint16(at + 8, value, le); else v.setUint32(at + 8, value, le);
  };
  v.setUint16(ifd0, entries0, le);
  entry(ifd0 + 2, 0x0112, 3, 1, orientation);
  entry(ifd0 + 14, 0x8769, 4, 1, exif);
  v.setUint32(ifd0 + 26, thumb ? ifd1 : 0, le);
  v.setUint16(exif, 2, le);
  entry(exif + 2, 0xa002, 4, 1, pixelX);
  entry(exif + 14, 0xa003, 3, 1, pixelY);
  v.setUint32(exif + 26, 0, le);
  v.setUint16(ifd1, 2, le);
  entry(ifd1 + 2, 0x0201, 4, 1, thumbOff);
  entry(ifd1 + 14, 0x0202, 4, 1, thumbLen);
  v.setUint32(ifd1 + 26, 0, le);
  new Uint8Array(buf, thumbOff, thumbLen).fill(0xab);
  return new Uint8Array(buf);
}

function app1(tiff) {
  const len = 2 + 6 + tiff.length;
  return new Uint8Array([0xff, 0xe1, len >> 8, len & 255, 0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff]);
}

function jpeg(...segments) {
  const body = [0xff, 0xd8];
  for (const s of segments) body.push(...s);
  body.push(0xff, 0xda, 0x00, 0x02, 0x11, 0x22, 0x33, 0xff, 0xd9);
  return new Uint8Array(body);
}

const jfif = new Uint8Array([0xff, 0xe0, 0x00, 0x07, 0x4a, 0x46, 0x49, 0x46, 0x00]);

for (const le of [true, false]) {
  test(`exif: export copy resets orientation, updates size, blanks thumbnail (${le ? 'II' : 'MM'})`, () => {
    const original = jpeg(app1(tiffWithTags({ le })));
    const seg = extractExifSegment(original);
    assert.ok(seg);
    const out = prepareExifForExport(seg, { width: 1200, height: 900 });
    assert.ok(out);
    const v = new DataView(out.buffer, out.byteOffset + 10);
    const u16 = (o) => v.getUint16(o, le);
    const u32 = (o) => v.getUint32(o, le);
    const ifd0 = u32(4);
    assert.equal(u16(ifd0 + 2 + 8), 1, 'orientation 1');
    const exif = u32(ifd0 + 14 + 8);
    assert.equal(u32(exif + 2 + 8), 1200);
    assert.equal(u16(exif + 14 + 8), 900);
    assert.equal(u32(ifd0 + 26), 0, 'IFD1 unlinked');
    assert.ok(!out.includes(0xab), 'thumbnail bytes blanked');
    // the source segment is untouched
    assert.ok(seg.includes(0xab));
  });
}

test('exif: inserted after JFIF APP0 and the result is still a well-formed JPEG', () => {
  const seg = prepareExifForExport(extractExifSegment(jpeg(app1(tiffWithTags()))), { width: 10, height: 10 });
  const encoded = jpeg(jfif);
  const merged = insertExifSegment(encoded, seg);
  const segs = jpegSegments(merged);
  assert.deepEqual(segs.map((s) => s.marker), [0xe0, 0xe1]);
  assert.equal(merged.length, encoded.length + seg.length);
  assert.deepEqual([...merged.slice(-2)], [0xff, 0xd9]);
  assert.ok(extractExifSegment(merged));
});

test('exif: an existing Exif segment is replaced, not duplicated', () => {
  const old = app1(tiffWithTags({ orientation: 3 }));
  const seg = prepareExifForExport(extractExifSegment(jpeg(app1(tiffWithTags()))), {});
  const merged = insertExifSegment(jpeg(old), seg);
  const app1s = jpegSegments(merged).filter((s) => s.marker === 0xe1);
  assert.equal(app1s.length, 1);
});

test('exif: missing or broken data is skipped safely', () => {
  assert.equal(extractExifSegment(jpeg(jfif)), null);
  assert.equal(extractExifSegment(new Uint8Array([1, 2, 3])), null);
  const broken = app1(new Uint8Array([0x49, 0x49, 42, 0, 0xff, 0xff, 0xff, 0x7f]));
  assert.equal(prepareExifForExport(broken, {}), null);
  const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47]);
  assert.deepEqual(insertExifSegment(png, broken), png);
});

/* --------------------------------------------------------------- server */
// an absolute root on every OS (C:\\srv\\web on Windows, /srv/web elsewhere)
const SRV = path.resolve('/srv/web');

test('server: malformed escapes are rejected instead of crashing', () => {
  assert.equal(resolveSafe('/%E0%A4%A', SRV), null);
  assert.equal(resolveSafe('/%', SRV), null);
});

test('server: paths outside the root (including sibling folders) are rejected', () => {
  assert.equal(resolveSafe('/../web-private/secret.txt', SRV), null);
  assert.equal(resolveSafe('/%2e%2e/web-private/x', SRV), null);
  assert.equal(resolveSafe('/../../etc/passwd', SRV), null);
  assert.equal(resolveSafe('/', SRV), path.join(SRV, 'index.html'));
  assert.equal(resolveSafe('/js/app.js?v=1', SRV), path.join(SRV, 'js', 'app.js'));
  // the root may be given unnormalized (e.g. forward slashes on Windows)
  assert.equal(resolveSafe('/js/app.js', '/srv/web/'), path.join(SRV, 'js', 'app.js'));
});

/* ------------------------------------------------------- service worker */
test('service worker: every app module and vendored runtime file is precached', () => {
  const sw = fs.readFileSync(path.join(ROOT_DIR, 'web/sw.js'), 'utf8');
  const listed = new Set([...sw.matchAll(/'\.\/([^']+)'/g)].map((m) => m[1]));
  const walk = (dir) => fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) => {
    const full = path.join(dir, d.name);
    return d.isDirectory() ? walk(full) : [full];
  });
  const web = path.join(ROOT_DIR, 'web');
  const needed = [...walk(path.join(web, 'js')), ...walk(path.join(web, 'vendor'))]
    .map((f) => path.relative(web, f).split(path.sep).join('/'));
  const missing = needed.filter((f) => !listed.has(f));
  assert.deepEqual(missing, [], `not precached: ${missing.join(', ')}`);
  for (const f of listed) {
    if (f === '') continue;
    assert.ok(fs.existsSync(path.join(web, f)), `listed but missing on disk: ${f}`);
  }
});
