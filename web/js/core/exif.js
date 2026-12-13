/**
 * Carry the original photo's EXIF (camera, lens, date, GPS…) into the exported
 * JPEG. Pure byte functions, no DOM, so they are unit tested in Node.
 *
 * What changes on the way:
 *   - Orientation is set to 1: the editor already renders upright pixels.
 *   - PixelXDimension / PixelYDimension are set to the exported size.
 *   - The embedded thumbnail (IFD1) is blanked and unlinked, because it would
 *     still show the unretouched photo in file browsers.
 * ICC profiles are not copied: the canvas encoder writes sRGB pixels.
 */

const TAG_ORIENTATION = 0x0112;
const TAG_EXIF_IFD = 0x8769;
const TAG_PIXEL_X = 0xa002;
const TAG_PIXEL_Y = 0xa003;
const TAG_THUMB_OFFSET = 0x0201;
const TAG_THUMB_LENGTH = 0x0202;

function isExifHeader(b, i) {
  return b[i] === 0x45 && b[i + 1] === 0x78 && b[i + 2] === 0x69 && b[i + 3] === 0x66
    && b[i + 4] === 0 && b[i + 5] === 0;
}

/**
 * Locate segments in a JPEG up to the start of scan.
 * @returns {Array<{marker:number,start:number,end:number}>} or null when not a JPEG
 */
export function jpegSegments(bytes) {
  if (!bytes || bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
  const out = [];
  let i = 2;
  while (i + 4 <= bytes.length) {
    if (bytes[i] !== 0xff) return out;
    const marker = bytes[i + 1];
    if (marker === 0xff) { i += 1; continue; }
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) { i += 2; continue; }
    if (marker === 0xda || marker === 0xd9) return out;
    const len = (bytes[i + 2] << 8) | bytes[i + 3];
    if (len < 2 || i + 2 + len > bytes.length) return out;
    out.push({ marker, start: i, end: i + 2 + len });
    i += 2 + len;
  }
  return out;
}

/** The APP1 "Exif" segment (marker, length and payload) as a copy, or null. */
export function extractExifSegment(bytes) {
  const segs = jpegSegments(bytes);
  if (!segs) return null;
  for (const s of segs) {
    if (s.marker === 0xe1 && s.end - s.start > 10 && isExifHeader(bytes, s.start + 4)) {
      return bytes.slice(s.start, s.end);
    }
  }
  return null;
}

/**
 * Rewrite an Exif APP1 segment for an exported image (see the file header).
 * Returns a new Uint8Array, or null when the TIFF data is malformed.
 */
export function prepareExifForExport(segment, { width, height } = {}) {
  try {
    const seg = new Uint8Array(segment);
    const tiff = 10; // FF E1 LL LL 'Exif\0\0'
    if (seg.length < tiff + 8 || seg[0] !== 0xff || seg[1] !== 0xe1 || !isExifHeader(seg, 4)) return null;
    const view = new DataView(seg.buffer, seg.byteOffset, seg.byteLength);
    const order = view.getUint16(tiff);
    let le;
    if (order === 0x4949) le = true;
    else if (order === 0x4d4d) le = false;
    else return null;
    if (view.getUint16(tiff + 2, le) !== 42) return null;
    const size = seg.length - tiff;
    const u16 = (o) => view.getUint16(tiff + o, le);
    const u32 = (o) => view.getUint32(tiff + o, le);
    const inRange = (o, n) => o >= 8 && o + n <= size;

    const readIfd = (off) => {
      if (!inRange(off, 2)) return null;
      const count = u16(off);
      if (!inRange(off + 2, count * 12 + 4)) return null;
      const entries = [];
      for (let k = 0; k < count; k++) {
        const e = off + 2 + k * 12;
        entries.push({ at: e, tag: u16(e), type: u16(e + 2), count: u32(e + 4) });
      }
      return { entries, nextAt: off + 2 + count * 12 };
    };
    const setNumber = (entry, value) => {
      if (entry.count !== 1) return;
      if (entry.type === 3 && value <= 0xffff) view.setUint16(tiff + entry.at + 8, value, le);
      else if (entry.type === 4) view.setUint32(tiff + entry.at + 8, value >>> 0, le);
    };

    const ifd0 = readIfd(u32(4));
    if (!ifd0) return null;
    for (const e of ifd0.entries) {
      if (e.tag === TAG_ORIENTATION) setNumber(e, 1);
      if (e.tag === TAG_EXIF_IFD && width && height) {
        const exifIfd = readIfd(u32(e.at + 8));
        for (const x of exifIfd?.entries || []) {
          if (x.tag === TAG_PIXEL_X) setNumber(x, Math.round(width));
          if (x.tag === TAG_PIXEL_Y) setNumber(x, Math.round(height));
        }
      }
    }
    const ifd1Off = u32(ifd0.nextAt);
    if (ifd1Off) {
      const ifd1 = readIfd(ifd1Off);
      if (ifd1) {
        const off = ifd1.entries.find((e) => e.tag === TAG_THUMB_OFFSET);
        const len = ifd1.entries.find((e) => e.tag === TAG_THUMB_LENGTH);
        if (off && len) {
          const o = u32(off.at + 8);
          const n = u32(len.at + 8);
          if (inRange(o, n)) seg.fill(0, tiff + o, tiff + o + n);
        }
      }
      view.setUint32(tiff + ifd0.nextAt, 0, le);
    }
    return seg;
  } catch {
    return null;
  }
}

/**
 * Put an Exif APP1 segment into an encoded JPEG: after SOI, or after a leading
 * JFIF APP0 when there is one. Any Exif already there is replaced. Returns the
 * input unchanged when it is not a JPEG.
 */
export function insertExifSegment(jpeg, exifSegment) {
  const bytes = new Uint8Array(jpeg);
  const segs = jpegSegments(bytes);
  if (!segs || !exifSegment || !exifSegment.length) return bytes;
  const drop = segs.filter((s) => s.marker === 0xe1 && isExifHeader(bytes, s.start + 4));
  let insertAt = 2;
  if (segs.length && segs[0].marker === 0xe0 && segs[0].start === 2) insertAt = segs[0].end;
  const parts = [];
  let cursor = 0;
  const pushRange = (a, b) => { if (b > a) parts.push(bytes.subarray(a, b)); };
  let inserted = false;
  for (const s of drop) {
    if (!inserted && s.start >= insertAt) {
      pushRange(cursor, insertAt);
      parts.push(exifSegment);
      cursor = insertAt;
      inserted = true;
    }
    pushRange(cursor, s.start);
    cursor = s.end;
  }
  if (!inserted) {
    pushRange(cursor, insertAt);
    parts.push(exifSegment);
    cursor = Math.max(cursor, insertAt);
  }
  pushRange(cursor, bytes.length);
  const total = parts.reduce((n, p) => n + p.length, 0);
  const out = new Uint8Array(total);
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}
