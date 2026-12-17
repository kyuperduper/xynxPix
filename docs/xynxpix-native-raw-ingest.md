# Native RAW ingest: what this path actually does

On Mac, use **사진 열기**, or drop recognized files onto the normal studio surface. New RAW imports go to Apple's [Core Image RAW developer](https://developer.apple.com/documentation/coreimage/cirawfilter) using the exact bytes pinned by the project's original-file hash. Camera and file support depend on the macOS decoder installed. The app does not parse Lightroom edits, auto-download decoder components, start tethering or write any RAW file.

- The decoder runs in full-resolution mode and checks its developed rectangle against the unscaled active pixels, accounting for the decoder's EXIF orientation once. It creates a tagged Display P3 RGB 8-bit photo for the existing studio pipeline. Embedded JPEG preview is not a fallback. Up to 80 MP, 16,384 px per axis and 512 MiB per RAW file; this does not imply validated throughput for 100 RAW files.
- The developed photo is the studio's initial raster. It uses the installed developer's as-shot baseline. Adjustable sensor exposure, camera profiles, lens correction, HDR output, raw/Lightroom round trips and an end-to-end higher-bit editor are **not** provided. Edited delivery still uses 8-bit JPEG/PNG/HEIC and the existing approvals/metadata policy. The separate native RAW 16-bit TIFF mode below does not export studio edits.
- A new RAW checkpoint binds the original SHA-256, decoder version, orientation, and output pixel dimensions. Relinking the same bytes preserves that recipe; a changed original, obsolete decoder or mismatched geometry does not quietly replace it. RAW-aware projects declare payload version 4, so older studio builds cannot silently overwrite the recipe. Existing projects remain on their prior unpinned decode behavior for their old files, keeping their source-coordinate edits aligned.

## Manual acceptance fixtures (not executed for this change)

Run `python3 tests/fixtures/make_native_raw_ingest_fixtures.py <scratch-dir>` when native verification is requested. There are no photos of people or camera downloads in this fixture generator. A synthetic CFA DNG is not a camera support claim; if the installed Apple developer rejects it, add an approved, license-clear original from the relevant camera in a separate isolated test.

| Case | Expected native behavior |
| --- | --- |
| Synthetic Bayer upright and EXIF 6 inputs | Full active pixels 768×512 and 512×768 respectively; rotated red/cyan landmarks in expected locations. No thumbnail decoded. |
| Ordinary PNG and PNG bytes named `.dng` | PNG opens unchanged via normal project path; disguised file fails with the RAW error, without any photo record. |
| Truncated DNG; OS unsupported professional RAW variant | No source/edit added, precise RAW error; any other successfully imported image remains visible. |
| Save, restart and rediscover the same bytes at a different name | New RAW project reconstructs from the same decoder version, size and orientation. Manual protected area/edits remain in source coordinates; approval requires re-review. |
| Substitute different bytes at same name; inject an obsolete recipe into an isolated test checkpoint | No reopening or saving over the existing checkpoint. Changed original is not trusted; obsolete decoder gets an explicit explanation. |
| Process and approve one rated, private fixture | Verify the original SHA-256 remains identical and known layout/colors reach a separate sRGB/P3-aware 8-bit output at unchanged dimensions if no crop/resize applied. Prove properties with an independent reader. |

Before claiming actual studio coverage, repeat with one rotated and one landscape DNG, Sony ARW, Canon CR3 and Nikon NEF supported on the target Mac, and a mixed old/new project. Measure offline import, retained memory, source bytes and color with comparable synthetic/camera calibration charts. These are manual camera/GUI acceptance cases, not a record that every case was run.


Native synthetic fixture dimensions: Bayer CFA 768 × 512, full native output expected at
768 × 512 (upright) and 512 × 768 (orientation 6). A 144 × 96 sensor fixture may
be rejected by the OS decoder with zero native geometry; that does not authorize
an embedded-preview fallback. This checks one synthetic DNG flavor, not a camera
support list.


## Native RAW 16-bit TIFF (basic development only)

**Review and approve one unedited RAW photo → export the current photo → RAW 16비트 TIFF.**
This mode reopens the verified source bytes with the pinned Apple RAW decoder, full geometry and orientation, then renders to unsigned 16-bit RGB in Display P3 without passing through the studio's 8-bit raster. It is uncompressed SDR TIFF, the full active rectangle, up to 32 MP. It does not copy the original's location, camera or capture metadata. Profiles and output orientation are written for correct color/display, and the original is never written.

- No JPEG/HEIC/PNG input, batch/group, studio adjustments, face retouch/protection, crop, compositing, resizing, alternate profile, HDR, or RAW-file editing. For photos with detected faces, turn off portrait effects and re-review to use this basic mode. For edits retain the established 8-bit export.
- Planning, current approval, source hash, exclusive non-overwrite publish and receipt validation are retained. The staged TIFF's RGB bit-depth, geometry, orientation and exact Display P3 ICC bytes must pass before recording/saving it. No fallback to lower bit depth. Published records can be checked by SHA-256; unfinished TIFF jobs require a new plan.
- Verified on Mac with synthetic Bayer DNG only (not physical-camera coverage or print calibration): upright 768 × 512 and oriented 512 × 768; independent libtiff and macOS inspection found unsigned RGB, 16 bits per channel and a 536-byte Display P3 profile. Within a fixed row of the neutral sensor ramp, each channel had **613 distinct values vs 219** in its 8-bit development control; **119 of the 8-bit bins** held multiple distinguishable 16-bit values. The ordinary PNG result stayed 8-bit. This is sample precision on one synthetic ramp, not perceptual/print superiority or coverage of all RAW files.

To repeat on macOS, use separate empty synthetic input and output folders:

```sh
qa="$(mktemp -d)"
mkdir "$qa/out"
python3 tests/fixtures/make_native_raw_ingest_fixtures.py "$qa/in"
swiftc -parse-as-library Sources/XynxPixPro/{RAWPhotoDevelopment,NativeRawTIFF,SafeDelivery,ColorManagement}.swift \
  tests/fixtures/native_raw_tiff_smoke.swift -o "$qa/smoke"
"$qa/smoke" "$qa/in" "$qa/out"
python3 tests/fixtures/inspect_native_raw_tiff.py "$qa/out/bayer-ramp-rgb16.tiff" "$qa/out/reference-8bit-only.tiff"
```

The self-contained harness uses the production developer and staged writer with a synthetic approval policy input. It is not a native click-through and does not prove actual ICC display/print calibration, card ingest or studio batch throughput. Lightroom/Photoshop interchange and a consented real-camera file suite are still required before a professional compatibility claim.
