import test from 'node:test';
import assert from 'node:assert/strict';
import {
  MAX_FACES, faceSlots, createFaceParamsList, normalizeFaceParamsList, setFaceSlot,
  faceChangedCount, totalFaceChanges, editedFaceCount, faceBounds, hitTestFace,
  paramsForFace, switchActiveFace,
} from '../../web/js/core/face_state.js';
import { normalizeParams, defaultParams, pickFaceParams } from '../../web/js/core/adjustments.js';
import { snapshotDocument, normalizeDocument, documentsEqual } from '../../web/js/core/doc_state.js';
import { createDocumentHistory } from '../../web/js/core/history.js';
import { createPhoto } from '../../web/js/core/project.js';
import { realFace } from '../helpers/face.js';

const twoFaces = () => {
  const left = realFace().map((p) => ({ x: p.x * 0.45 + 0.04, y: p.y }));
  const right = realFace().map((p) => ({ x: p.x * 0.45 + 0.5, y: p.y }));
  return [left, right];
};

test('face slot count is clamped to 1..32', () => {
  assert.equal(MAX_FACES, 32);
  assert.equal(faceSlots(0), 1);
  assert.equal(faceSlots(1), 1);
  assert.equal(faceSlots(20), 20);
  assert.equal(faceSlots(99), MAX_FACES);
  assert.equal(faceSlots(undefined), 1);
});

test('face parameter lists keep one independent set per person', () => {
  const list = createFaceParamsList(3, { skinSmooth: 40, exposure: 30 });
  assert.equal(list.length, 3);
  for (const f of list) {
    assert.equal(f.skinSmooth, 40);
    assert.equal(f.exposure, undefined, 'grade values stay global');
  }
  list[1].skinSmooth = 80;
  assert.equal(list[0].skinSmooth, 40, 'lists are independent objects');
});

test('normalizeFaceParamsList pads, truncates and clamps', () => {
  const list = normalizeFaceParamsList([{ skinSmooth: 500 }, { jawline: -10 }], 3, { skinSmooth: 10 });
  assert.equal(list.length, 3);
  assert.equal(list[0].skinSmooth, 100);
  assert.equal(list[1].jawline, 0);
  assert.equal(list[2].skinSmooth, 10, 'missing slot falls back to the photo values');
  const shorter = normalizeFaceParamsList(list, 1, {});
  assert.equal(shorter.length, 1);
  const single = normalizeFaceParamsList(null, 1, { skinSmooth: 22 });
  assert.equal(single[0].skinSmooth, 22);
});

test('setFaceSlot replaces one person without touching the others', () => {
  const base = createFaceParamsList(2, {});
  const next = setFaceSlot(base, 1, { skinSmooth: 66 });
  assert.equal(next[1].skinSmooth, 66);
  assert.equal(next[0].skinSmooth, 0);
  assert.equal(base[1].skinSmooth, 0, 'input not mutated');
});

test('changed counters work per person and per photo', () => {
  const faceA = pickFaceParams({ skinSmooth: 50, blemishRemove: 20 });
  const faceB = pickFaceParams({});
  assert.equal(faceChangedCount(faceA), 2);
  assert.equal(faceChangedCount(faceB), 0);
  const photo = { params: normalizeParams({ skinSmooth: 50 }), faceParams: [faceA, faceB] };
  assert.equal(totalFaceChanges(photo), 2);
  assert.equal(editedFaceCount(photo), 1);
  assert.equal(totalFaceChanges({ faceParams: [], params: normalizeParams({}) }), 0);
});

test('face bounds and hit testing pick the right person', () => {
  const faces = twoFaces();
  const left = faceBounds(faces[0]);
  const right = faceBounds(faces[1]);
  assert.ok(left && right);
  assert.ok(left.cx < right.cx);
  assert.equal(hitTestFace(faces, left.cx, left.cy), 0);
  assert.equal(hitTestFace(faces, right.cx, right.cy), 1);
  assert.equal(hitTestFace(faces, 0.5, 0.98, { maxDistance: 0.01 }), -1);
  assert.equal(hitTestFace([], 0.5, 0.5), -1);
  assert.equal(hitTestFace(faces, 0.02, 0.02, { maxDistance: 0.05 }), -1);
});

test('selecting a person saves the previous values and keeps the grade global', () => {
  const faces = twoFaces();
  let photo = createPhoto({
    id: 'g1', name: 'group.jpg', width: 1200, height: 800,
    params: normalizeParams({ exposure: 20 }), faces,
  });
  assert.equal(photo.faceParams.length, 2);
  assert.equal(photo.params.exposure, 20);
  assert.equal(photo.params.skinSmooth, 0);

  // retouch person 1
  photo.params = normalizeParams({ ...photo.params, skinSmooth: 70, blemishRemove: 40 });
  photo.faceParams[0] = pickFaceParams(photo.params);
  photo = switchActiveFace(photo, 1);

  assert.equal(photo.activeFace, 1);
  assert.equal(photo.params.exposure, 20, 'grade stays');
  assert.equal(photo.params.skinSmooth, 0, 'person 2 is still untouched');
  assert.equal(photo.faceParams[0].skinSmooth, 70, 'person 1 values were saved');

  // retouch person 2, then go back
  photo.params = normalizeParams({ ...photo.params, skinSmooth: 55, doubleChin: 30 });
  photo.faceParams[1] = pickFaceParams(photo.params);
  photo = switchActiveFace(photo, 0);

  assert.equal(photo.params.skinSmooth, 70);
  assert.equal(photo.params.blemishRemove, 40);
  assert.equal(photo.params.doubleChin, 0);
  assert.equal(photo.faceParams[1].skinSmooth, 55);
  assert.equal(photo.faceParams[1].doubleChin, 30);
  assert.equal(photo.params.exposure, 20);
});

test('paramsForFace merges grade values with one person', () => {
  const photo = {
    params: normalizeParams({ exposure: 12, skinSmooth: 30 }),
    faceParams: [pickFaceParams({ skinSmooth: 30 }), pickFaceParams({ skinSmooth: 80 })],
    activeFace: 1,
  };
  const p = paramsForFace(photo, 1);
  assert.equal(p.exposure, 12);
  assert.equal(p.skinSmooth, 80);
});

test('document snapshots keep people and spots, and compare structurally', () => {
  const photo = {
    params: normalizeParams({ exposure: 8, skinSmooth: 20 }),
    faceParams: [pickFaceParams({ skinSmooth: 20 }), pickFaceParams({ skinSmooth: 60 })],
    activeFace: 1,
    spots: [{ x: 0.3, y: 0.4, r: 0.02 }],
  };
  const doc = snapshotDocument(photo);
  const back = normalizeDocument(doc);
  assert.equal(back.activeFace, 1);
  assert.equal(back.spots.length, 1);
  assert.equal(back.faceParams[1].skinSmooth, 60);
  assert.ok(documentsEqual(doc, back));

  const changed = { ...doc, spots: [] };
  assert.ok(!documentsEqual(doc, changed));
  const personChanged = { ...doc, faceParams: [doc.faceParams[0], { ...doc.faceParams[1], skinSmooth: 5 }] };
  assert.ok(!documentsEqual(doc, personChanged));
});

test('document history undoes a spot and a per-person change together', () => {
  const photo = {
    params: normalizeParams({ skinSmooth: 10 }),
    faceParams: [pickFaceParams({ skinSmooth: 10 })],
    activeFace: 0,
    spots: [],
  };
  const history = createDocumentHistory(snapshotDocument(photo));
  photo.spots.push({ x: 0.5, y: 0.5, r: 0.02 });
  photo.params = normalizeParams({ ...photo.params, skinSmooth: 50 });
  photo.faceParams[0] = pickFaceParams(photo.params);
  history.push(snapshotDocument(photo));

  const undoDoc = history.undo();
  assert.equal(undoDoc.spots.length, 0);
  assert.equal(undoDoc.params.skinSmooth, 10);
  assert.equal(undoDoc.faceParams[0].skinSmooth, 10);
  const redoDoc = history.redo();
  assert.equal(redoDoc.spots.length, 1);
  assert.equal(redoDoc.faceParams[0].skinSmooth, 50);
});

test('document normalization handles empty / legacy documents', () => {
  const legacy = normalizeDocument({ params: { exposure: 200 } });
  assert.equal(legacy.params.exposure, 100);
  assert.equal(legacy.faceParams.length, 1);
  assert.equal(legacy.activeFace, 0);
  assert.deepEqual(legacy.spots, []);
  const empty = normalizeDocument();
  assert.deepEqual(empty.params, defaultParams());
});
