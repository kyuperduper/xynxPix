# Native interrupted delivery: recover only what can be proved

From **출고 → 이전 출고 확인·이어가기…**, choose the same physical output folder again. This checks the newest started batch. Older receipts stay in the account's private local project area; the app does not merge or automatically resume them. Checking performs no new output. A result is shown as **해시 확인** only when the published file bytes match the SHA‑256 and size recorded before their exclusive publication. The header's count is “files verified in the selected folder now,” not “someone received them.”

1. Review and approve photos as usual. Confirm the folder, fixed filenames and output settings. The app saves the current checkpoint and batch record before the first write, then records the complete staged bytes before each exclusive rename.
2. If interrupted, reopen the original project and explicitly check that batch. Files that match their receipt are never sent through the renderer again. Names occupied without proof and files with the wrong hash are left untouched.
3. For a not-yet-published JPEG, PNG or HEIC original edit, review the indicated photo again. Only a fresh approval with the same source bytes and identical approved rendering revision is eligible. Review the subset and explicitly press its save button. Prior settings and the fixed output name are reused; no automatic renaming.
4. A missing output when there was already a pre-publication receipt is **ambiguous**: the app might have been interrupted just before publication, or the output may since have been moved/deleted. Do not recreate that path automatically. If appropriate, make a separate new approved export. RAW-developed images and baked/custom-background edits are eligible for proof of already saved bytes, not for first-version continuation of an unpublished row.

The recipe binds the exact approval preview, detector name and landmark geometry, the typed render settings, app build and OS. A different resize process, reanalysis, changed original, different build/OS or altered edit may require a new reviewed export. A journal entry never constitutes approval. Recognized private receipt files have unique batch IDs; per-account writers do not modify the same receipt concurrently. Forced termination can leave a hidden stage directory, which recovery deliberately neither reads nor deletes.

## Synthetic acceptance cases

| Interruption or change | Required result |
|---|---|
| Stop after 1 of 3 fresh approved photos; quit/reopen and reselect the same destination | The existing output is verified by SHA-256 and size; the remaining rows stay unwritten. No output begins on launch, folder selection, or approval. Reapprove the exact remaining previews, prepare the subset and explicitly start. The initial output bytes and filenames do not change. |
| Kill after encoding but before persisting the write intent | If its fixed path is empty, return to not-yet-published state. A new manually reviewed resume can write it only with a matching revision. |
| Kill after intent persisted and before exclusive rename | Missing output is ambiguous; never counts as saved or silently retries. No staging cleanup or disclosure of partially written image. |
| Kill after exclusive rename and before any green check is shown | Check the exact planned file against the pre-rename receipt. Same bytes: mark verified without re-export. Different bytes: mark not verified and do not write. |
| Place a different same-sized file or symlink under a planned name; rename or remove a completed result | Existing name alone is not evidence. Do not overwrite, delete, follow a symlink, or assume a missing completed file was never published. |
| Edit, reanalyse with a different layout, switch approval, change recovered input bytes, select a different directory, or use an incompatible working raster | No eligibility for the historical fixed-name plan. No new output from that row. |
| Run out of internal storage or deny the private receipt write before publishing | If the write intent cannot be durably recorded, there is no final publish. A failure pauses later rows; it does not report a successful delivery. |
| Race another instance or replace a filename while confirming | Receipt lock rejects a parallel writer. Exclusive rename rejects an occupied path without changing existing bytes. |

The synthetic writer/evidence self-test is authored, not executed for this change. It covers pre-publication intent order, reopening a known name, actual SHA proof, collision safety and same-size content replacement. Restart, guarded approval and filesystem interruption still require the UI scenarios above under controlled synthetic data.
