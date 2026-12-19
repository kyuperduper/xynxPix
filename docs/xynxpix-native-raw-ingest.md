# Native RAW ingest: what this path actually does

On Mac, use **사진 열기**, or drop recognized files onto the normal studio surface. New RAW imports go to Apple's [Core Image RAW developer](https://developer.apple.com/documentation/coreimage/cirawfilter) using the exact bytes pinned by the project's original-file hash. Camera and file support depend on the macOS decoder installed. The app does not parse Lightroom edits, auto-download decoder components, start tethering or write any RAW file.

- The decoder runs in full-resolution mode and checks its developed rectangle against the unscaled active pixels, accounting for the decoder's EXIF orientation once. It creates a tagged Display P3 RGB 8-bit photo for the existing studio pipeline. Embedded JPEG preview is not a fallback. Up to 80 MP, 16,384 px per axis and 512 MiB per RAW file; this does not imply validated throughput for 100 RAW files.
- The developed photo is the studio's initial raster. It uses the installed developer's as-shot baseline. Adjustable sensor exposure, camera profiles, lens correction, HDR output, raw/Lightroom round trips and an end-to-end higher-bit editor are **not** provided. The complete edit stack still uses the established JPEG/PNG/HEIC delivery path. The separate native RAW 16-bit TIFF path below supports the specific tone, color, protection and crop controls listed below.
- A new RAW checkpoint binds the original SHA-256, decoder version, orientation, and output pixel dimensions. Relinking the same bytes preserves that recipe; a changed original, obsolete decoder or mismatched geometry does not quietly replace it. RAW-aware projects declare payload version 4, so older studio builds cannot silently overwrite the recipe. Existing projects remain on their prior unpinned decode behavior for their old files, keeping their source-coordinate edits aligned.

## Additional acceptance fixtures (GUI cases not executed)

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


## Native RAW 16-bit TIFF with protection, crop and basic tone/color

Review and approve the intended RAW photos, then choose **RAW 16비트 TIFF**.
The plan pins the exact source and approved edit state. The export does not
substitute neutral development, omit unsupported effects, or resize a file
without an explicit different format choice.

| Supported | Explicitly rejected |
|---|---|
| Unedited development; exposure, contrast, highlights, shadows, whites, blacks, temperature, tint, saturation | Spatial/skin-aware retouch or face-local tone, other nonzero effects, healing, baked/composite edits, alternate resize and non-RAW sources |
| Selected detector faces, manual rectangles, ellipses and brushes; feathering and overlaps; integer crop, 90° turns and flips | Stale/missing face geometry, unsupported effects and fine arbitrary straighten, which would interpolate a protected source pixel |
| One photo or a batch of at most 100 approved files, sequential processing; source up to 32 MP; 16-bit uncompressed SDR Display P3 TIFF | HDR, Lightroom catalog/RAW recipe exchange, a claim that preview JPEG/PNG/HEIC becomes higher bit depth |

The export reopens the exact source bytes with the pinned Apple RAW developer
and uses Float32 Core Image for the grade. The nine controls share the Metal
preview's pointwise equations; since Dec 19, 2026 white balance and exposure
act on linear light (per-channel gains, true stops) before the encoded-P3
contrast and endpoint stages. A negative exposure is given to the RAW
developer itself (`CIRAWFilter.exposure`), so highlights that look clipped in
the 8-bit preview can come back in the TIFF; the preview, developed once at
exposure 0, does not show that recovered detail. Neither the 8-bit studio
raster nor any embedded thumbnail enters this export path. Both depth paths
use the same source-coordinate protection geometry and blend weights. In the
TIFF, every protected core RGB sample is copied directly from the unretouched
version of the same RAW; the soft edge blends with the approved grade and
overlaps use the greatest source weight. Orthogonal rotation/flip and crop
then permute existing samples without interpolation. This concerns the
selected geometry, not detection coverage of people, photo anonymization, or
bit-identical preview values.

Planning, current approval, stored RAW recipe, post-encode source SHA-256
verification, exclusive non-overwrite publish and receipt checking are
retained. The staged TIFF's RGB16 format, exact ICC, orientation and dimensions
must pass before publishing. Original GPS, capture and camera metadata are not
copied. Recent work stores the supported edits and RAW recipe; reopening does
not restore approval. New journal format v3 can resume **only** a row that was
never published or given an existing write intent, after the same source,
approved preview, format, build/OS, edits, crop and protection are revalidated.
Previously published hashes are checked, not written again. Legacy single-TIFF
journals can verify previously published files but cannot resume unproven work.
The compatibility Core Image kernel fails closed if unavailable.

### Executed acceptance

On macOS with synthetic 768 × 512 Bayer CFA DNG and EXIF-6 512 × 768 output,
independent libtiff read unsigned RGB16 with the same 536-byte Display P3 ICC
as neutral development, and confirmed the source's GPS IFD did not reach
either output. On the neutral ramp the edited R/G/B channels had
**560/561/560 distinct values**; the 8-bit development control had **219**.
119 same-8-bit RGB triplets had multiple distinguishable values in each edited
16-bit channel. The sample also matched an independent nine-slider
calculation within 31/65535 per channel on the test row. Precision is not
proof of color calibration, perceptual superiority, per-camera coverage,
or full 32 MP performance.

Repeat on macOS in an isolated scratch folder:

```sh
qa="$(mktemp -d)"
mkdir "$qa/out"
python3 tests/fixtures/make_native_raw_ingest_fixtures.py "$qa/in"
swiftc -parse-as-library Sources/XynxPixPro/{StudioPointGrade,SourceCropGeometry,SourceProtectionGeometry,RAW16Raster,RAWPhotoDevelopment,NativeRawTIFF,SafeDelivery,ColorManagement,LocalProjectStore}.swift \
  tests/fixtures/native_raw_tiff_smoke.swift -o "$qa/smoke"
"$qa/smoke" "$qa/in" "$qa/out"
python3 tests/fixtures/inspect_native_raw_tiff.py "$qa/out/bayer-ramp-rgb16.tiff" \
  "$qa/out/reference-8bit-only.tiff" "$qa/out/bayer-ramp-edited-rgb16.tiff"
clang tests/fixtures/check_native_raw16_libtiff.c $(pkg-config --cflags --libs libtiff-4) -o "$qa/check-tiff"
"$qa/check-tiff" "$qa/in/bayer-ramp.dng" "$qa/out/bayer-ramp-rgb16.tiff" \
  "$qa/out/bayer-ramp-edited-rgb16.tiff" 768 512
"$qa/check-tiff" "$qa/in/bayer-portrait.dng" "$qa/out/bayer-portrait-rgb16.tiff" \
  "$qa/out/bayer-portrait-edited-rgb16.tiff" 512 768
```

### Protected synthetic group and real nonpeople cameras

The synthesized group contains four painted non-real figures. The depth is
read by libtiff, not a PNG preview. In the 768×512 source, **58,165** protected
core pixels matched the unretouched RAW RGB16 exactly; **285,259** pixels outside
the masks matched the global grade exactly. **49,792** feather pixels matched
the independent blending oracle (maximum rounded component error 0).
After clockwise rotation, horizontal flip and crop to 320×576, **57,788**
retained core pixels were still bit-identical to the identically cropped
unretouched reference. A synthetic group does not prove real-photo detection.

The native protected export and independently reopened TIFF also worked on
the following exact, nonpeople, per-file CC0 samples from the
[PIXLS.US RAW repository](https://raw.pixls.us/). Names are local aliases; these
are camera-originating RAWs, not customer photos or a real group portrait.
Outputs were unsigned RGB16, ICC 536 bytes, upright metadata and no copied
location.

| Provenance | Native input pixels | Cropped output pixels | Wall time, one native fixture process | Peak footprint |
|---|---:|---:|---:|---:|
| [Canon EOS 7D / CR2 no. 1183](https://raw.pixls.us/getfile.php/1183/nice/Canon%20-%20EOS%207D%20-%20RAW%20%283:2%29.CR2) | 5184×3456 | 2160×3888 | 3.93 s | 1.97 GB |
| [Sony ILCE-7M2 / ARW no. 967](https://raw.pixls.us/getfile.php/967/nice/Sony%20-%20ILCE-7M2%20-%2014bit%2014bit%20compressed%20%283:2%29.arw) | 6000×4000 | 2500×4500 | 5.15 s | 2.10 GB |
| [Nikon D7000 / NEF no. 958](https://raw.pixls.us/getfile.php/958/nice/Nikon%20-%20D7000%20-%2014bit%2014bit%20compressed%20%28Lossless%29%20%283:2%29.NEF) | 4928×3264 | 2040×3696 | 3.55 s | 1.11 GB |
| [Canon EOS R / CR3 no. 4611](https://github.com/tellodaniel/revelraw-sample-raw-files/releases/tag/v1) | 6720×4480 | 2800×5040 | 11.82 s | 2.26 GB |

The EOS R CR3 matched the published SHA-256
`cfd118af4477ef37538eb953421572a7a5c80694e59764049223107cc0c9ae83`.
That fixture has a same-size embedded JPEG; dimensions alone do not establish
RAW development. The product called full, non-draft `CIRAWFilter` with the pinned
decoder recipe and had no embedded preview branch. Independent libtiff read
59,815/55,629/62,962 distinct channel values from the approved TIFF, with a valid
ICC and no GPS/EXIF/camera/capture-time tags. This tests one 30.1 MP input, not
the maximum configured 32 MP or every CR3 encoding.

Repeat the protected fixture with the same product source list above and
`tests/fixtures/native_raw16_protected_smoke.swift` instead of the baseline
fixture. Run the binary with `bayer-synthetic-group.dng <empty-output> group`
and pass the five emitted TIFFs (reference, outside, protected, crop, and
reference-crop) to the compiled `check_protected_raw16_libtiff.c` oracle.
The controlled journal replay is separate and uses the production protected
renderer, writer and receipt code. None of these results imply compatibility
with every camera, app UI playback, Lightroom/Photoshop, or print calibration.
