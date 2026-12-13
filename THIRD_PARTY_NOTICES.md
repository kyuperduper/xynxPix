# Third-party notices

XynxPix bundles the following third-party components locally so the app works
offline without any CDN calls.

The full text of the Apache License 2.0, which covers every MediaPipe component
below, is included at `web/licenses/Apache-2.0.txt` (served with the app as
`licenses/Apache-2.0.txt`). Apache-2.0 section 4(a) requires that copy to travel
with any redistribution of these files.

## @mediapipe/tasks-vision 0.10.22-rc.20250304

- Files: `web/vendor/mediapipe/vision_bundle.mjs`, `web/vendor/mediapipe/wasm/*`
- Copyright: The MediaPipe Authors
- License: Apache License 2.0 — https://github.com/google-ai-edge/mediapipe/blob/master/LICENSE
- Source: https://www.npmjs.com/package/@mediapipe/tasks-vision

## MediaPipe Face Landmarker model (face_landmarker.task, float16/1)

- File: `web/vendor/models/face_landmarker.task`
- Copyright: The MediaPipe Authors
- License: Apache License 2.0
- Source: https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task
- Model card: https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker

## MediaPipe Pose Landmarker model (pose_landmarker_lite.task, float16/1)

- File: `web/vendor/models/pose_landmarker_lite.task`
- Copyright: The MediaPipe Authors
- License: Apache License 2.0
- Source: https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task
- Model card: https://ai.google.dev/edge/mediapipe/solutions/vision/pose_landmarker

## MediaPipe Selfie Multiclass model (selfie_multiclass_256x256.tflite, float32/1)

- File: `web/vendor/models/selfie_multiclass_256x256.tflite`
- Copyright: The MediaPipe Authors
- License: Apache License 2.0
- Source: https://storage.googleapis.com/mediapipe-models/image_segmenter/selfie_multiclass_256x256/float32/1/selfie_multiclass_256x256.tflite
- Model card: https://ai.google.dev/edge/mediapipe/solutions/vision/image_segmenter

## Test and demo imagery

`samples/` and `tests/assets/` contain AI-generated portrait/landscape images
created for this project; they depict no real person. `tests/assets/busy_bg.jpg`
is a composite of such an image on a generated pattern, and
`tests/assets/glare_portrait.jpg` adds a synthetic lens-reflection highlight so
the glare removal can be measured.
