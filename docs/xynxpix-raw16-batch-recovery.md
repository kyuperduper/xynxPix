# RAW16 batch delivery and interrupted output

Use **출고** to approve the current rendered edits. In the all-approved or
picked-only delivery scope, choose **RAW 16비트 TIFF** and review the fixed output
names. The plan includes at most 100 individually approved RAW photos.
An unsupported file or edit in the approved scope blocks the entire plan
before publication; there is no silent omission or forced resize.

The native writer develops, stages, checks and publishes one image at a time.
The receipt is independent of the latest project and contains no approval
tokens or preview images. On reopen, choose the same directory, review and
reapprove matching edits, and explicitly start the planned unpublished
subset. A RAW v3 receipt stores the versioned proof for the precise
RAW source/decoder, grade, crop, the resolved mask geometry, comparison
preview, application build and OS. Original SHA-256 is checked again right
before publication. Publishing never replaces an occupied path; completed
files are verified by their exact bytes and not rewritten. A missing result
with an already-recorded write intent, an occupied unverified path, a changed
source or a changed/reapproval-dependent proof remains blocked. Legacy
JPEG/HEIC/PNG and existing RAW single-file receipts keep their previous
behavior; old RAW receipts can authenticate published files but cannot
resume missing files.

## Reproduce the native batch fixture

Run only in a separate scratch directory, never the user's app data or
existing photo/output folders. ONNX Runtime in `Vendor/onnxruntime/lib/`
is a local build dependency. Copy the repository's `Package.swift`,
`Sources` and `Vendor` into a scratch package. Replace only the copied
`Sources/XynxPixPro/main.swift` with
`tests/fixtures/raw_delivery_restart_fixture.swift`; build on Mac with
`swift build`. Make the existing synthetic Bayer DNG fixture
(`tests/fixtures/make_native_raw_ingest_fixtures.py`); for the benchmark set
`W, H = 1536, 1024` in a scratch copy of that generator. Copy the local
ONNX dylib and its symlinks next to the built CLI for loading; signed system
tools may strip a `DYLD_LIBRARY_PATH` environment override.

Run the resulting command three times with `start`, `resume`, then
`verify`, followed in each case by the same empty/new scratch output root
and Bayer ramp DNG file. After first-phase 37 writes the native executable
exits, the second process recomputes exact synthetic approvals and writes
63 remaining files, and a third reads/compares 100 receipts and rejects a
duplicate. No actual owner project or existing receipt is read. The fixture
uses the app's exact decoder, Metal preview, journal and publishing
functions. The CLI supplies fixture-only approvals; it is not a replay of
100 clicks, a physical camera capture, or a maximum-resolution GUI memory
benchmark.

For mixed camera pressure testing, substitute **multiple distinct, authorized
non-person camera originals** for the DNG argument. The fixture cycles complete
byte-for-byte copies of those originals into 100 independent rows; it never
alters the real RAW bytes. Report the count of distinct input byte identities
separately from the number of delivered rows. In both fixture forms, the 100 jobs
mix 50 unprotected originals, 25 with a rectangular source-protection area and
25 with ellipse protection, an orthogonal rotation/flip and crop. Reserve
external scratch space for all RAW copies plus full-depth TIFFs before stress runs.
