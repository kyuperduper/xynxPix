# XynxPix Pro local delivery acceptance fixtures

These cases are specified for a future, explicit QA run. Use generated synthetic photos in
temporary folders, never user originals, contracts, school images, or competitor files.
Save an initial byte hash of the originals and all collision sentinels.

| Fixture | Setup | Acceptance |
|---|---|---|
| Empty and approved-only scope | Load 3 synthetic JPEGs; create a filter that yields none, then approve only one photo in a matching filter. | Empty scope writes zero files, non-approved photos never enter approved-only delivery, and starting after approval still requires an explicit delivery action. |
| Exact, case and canonical names | Use different folders for same-stem files, plus mixed NFC/NFD Hangul and upper/lower-case equivalents. Add an existing destination file, directory, hard link and symlink to an original. | Stable distinct names are planned. Existing names and source hashes remain unchanged; no links are followed by the writer and no original is touched. |
| Another file appears after planning | Generate a plan, then create a synthetic sentinel at one planned destination before writing. | That file is reported as a conflict, other entries keep their own result, and retry replans only the failed frozen scope without replacing the sentinel. |
| Temporary output and storage failure | Use a constrained or read-only test filesystem. Inject or simulate an encoder/permission/disk failure before publishing. | No incomplete final name is visible; readable per-file error; successful outputs remain; retry applies only to failed entries. In ordinary error paths temporary staging files are removed. |
| Unsupported exclusive rename or destination changes | Attempt delivery to a test volume lacking exclusive rename support, or replace a selected temporary folder after the plan is made. | Fail closed rather than copy by an overwrite-capable path. No output is claimed in a different folder. |
| Color and privacy | Make an oriented synthetic P3 and an sRGB image. Include mock location, EXIF body serial and IPTC author metadata. | Share-safe output preserves intended pixel dimensions, upright orientation, and working profile; mock location/device/author are absent. Compare JPEG and HEIC decoded pixel colors and embedded tags. Original-metadata mode is a separate explicit choice. |
| Original resolution | Deliver a large synthetic portrait once with original resolution and once at a deliberate set size. | Original mode either writes full requested dimensions or records a failure; resized mode uses the chosen bound. Never report a smaller image as a full-resolution success. |

Private temporary folders may remain if the app or machine crashes during a write;
no final filename should contain a partial encode. The share-safe preset strips
carried source metadata, not identifying names in the filename or image contents.
