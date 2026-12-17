# Native RAW ingest: what this path actually does

On Mac, use **사진 열기**, or drop recognized files onto the normal studio surface. New RAW imports go to Apple's [Core Image RAW developer](https://developer.apple.com/documentation/coreimage/cirawfilter) using the exact bytes pinned by the project's original-file hash. Camera and file support depend on the macOS decoder installed. The app does not parse Lightroom edits, auto-download decoder components, start tethering or write any RAW file.

- The decoder runs in full-resolution mode and checks its developed rectangle against the unscaled active pixels, accounting for the decoder's EXIF orientation once. It creates a tagged Display P3 RGB 8-bit photo for the existing studio pipeline. Embedded JPEG preview is not a fallback. Up to 80 MP, 16,384 px per axis and 512 MiB per RAW file; this does not imply validated throughput for 100 RAW files.
- The developed photo is the studio's initial raster. It uses the installed developer's as-shot baseline. Adjustable sensor exposure, camera profiles, lens correction, HDR output, raw/Lightroom round trips and an end-to-end higher-bit editor are **not** provided. Delivery still uses JPEG/PNG/HEIC and the existing approvals/metadata policy; no 16-bit TIFF claim.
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

Before claiming actual studio coverage, repeat with one rotated and one landscape DNG, Sony ARW, Canon CR3 and Nikon NEF supported on the target Mac, and a mixed old/new project. Measure offline import, retained memory, source bytes and color with comparable synthetic/camera calibration charts. No build, app launch, RAW fixture generation or testing was run for this implementation.


Native synthetic fixture dimensions: Bayer CFA 768 × 512, full native output expected at
768 × 512 (upright) and 512 × 768 (orientation 6). A 144 × 96 sensor fixture may
be rejected by the OS decoder with zero native geometry; that does not authorize
an embedded-preview fallback. This checks one synthetic DNG flavor, not a camera
support list.
