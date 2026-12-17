# XynxPix Pro: local people-protection fixtures

Design only. Use generated, non-identifiable content. No photo or upload is required to author or review the fixtures.

| Fixture | Exercise | Expected result |
| --- | --- | --- |
| Two colored face patches in a noisy synthetic raster | Supply synthetic mesh landmarks for 2 faces; apply skin smoothing and strong global exposure; protect the first face | On an uncompressed RGBA output without crop/resize, the protected inner region matches the working-space source byte-for-byte. Unprotected pixels well away from the padded region still respond to the exposure; the boundary is progressive. |
| Overlap and image edges | Supply two partly overlapping padded regions and one at an image edge | The shared region uses the larger source weight, not the accumulated weight; no out-of-bounds access; unprotected corners stay edited. |
| Face retouch off | Supply a valid protected slot, turn face retouch off, and apply exposure | The protected region still matches the working-space source. |
| Missing, empty or invalid slot | Protect an index without a face, or supply a degenerate synthetic mesh | The protected render fails instead of silently exporting unprotected pixels. A photo with no protected slots can still render. |
| Mild profile | Request facial warp, selective skin hue, preset makeup, background replacement, mole removal, and warm color shifts together with mild smoothing/exposure | Portrait shape and selective color effects do not run; the allowed mild controls are capped. Crop/rotation remain available, so compare the correct transformed region. |
| Crop and encoded delivery | Render a protected region on a synthetic Display P3 input; deliver cropped JPEG and HEIC | Check geometry/color-space and appropriate lossy tolerance, not byte equality after encoding or resizing. Confirm that output recovery comparison is not stamped over an already baked background or wrong face slot. |

This protects the reviewed detected face region, not every pixel of a whole person such as long hair or hands, and does not detect unmatched people or recognize anyone across photos.
