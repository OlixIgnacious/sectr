# Phase 2 code review: `feature/phase-2-snapshot-swap`

_6 Dec 2026 · branch `feature/phase-2-snapshot-swap` against `develop` (4 commits: `d16e4e7`, `1f34b90`, `449270f`, `2a68490`) · read-only review · `swift test`: 39 tests in 8 suites pass · nothing here was tried in the running app_

**Verified** means the claim was checked against the code on the branch. **Reviewer only** means it comes from the reviewer's reading of the code and hasn't been checked separately.

## Summary

| # | Severity | Finding | Status |
|---|---|---|---|
| 1 | High | A refresh can enter mount points and folders the scan skipped, and scans new folders with no size limit | Verified · **Fixed** |
| 2 | Medium | Hard links and APFS clones are counted at full size after a refresh | Reviewer only · **Fixed** |
| 3 | Medium | Put Back can insert the same item twice | Verified · **Fixed** |
| 4 | Medium | Every Move to Trash fully rescans `~/.Trash` | Verified · **Fixed** |
| 5 | Low | Sidebar rows recompute "Changed since scan" expensively on every render | Reviewer only · **Fixed** |
| 6 | Low | The name buffer only grows, and offsets break past 4 GiB | Reviewer only · **Fixed** |
| 7 | Low | A "changed" mark on the scan root can never be cleared | Verified · **Fixed** |
| 8 | Low | An update dropped by a newer full scan still changes marks and messages | Verified · **Fixed** |
| 9 | Low | Cloud audit references go stale after each swap (feature flag off) | Reviewer only · **Fixed** |
| 10 | Low | Refresh matches entries by decoded `String`, not raw name bytes | Reviewer only · **Fixed** (with #1) |

## Fixes

On `feature/phase-2-snapshot-swap`, after this review: #1–#4 and #10 in `520b14c`, #5–#9 in the commit after it. `swift test`: 49 tests pass; both app schemes build. Not yet tried in the running app.

- **#1:**
  - The scan now records mount points (`NodeFlags.isMountPoint`).
  - `TreeRefresher.canRefreshInside` refuses mount points, unreadable (`.isInaccessible`) folders, iCloud-only (dataless) folders, symlinks and virtual nodes. One-level, subtree and FSEvents refreshes all check it.
  - Folder scans during a refresh stop after 50,000 entries (`defaultEntryBudget`). The folder is then reported as too large and marked "Changed since scan", including new folders that aren't in the tree yet.
  - An explicit Refresh This Folder has no limit.
- **#2:** refreshed files get the sizes a full scan would give (`TreeRefresher.attributed`):
  - A new hard link, or one that was already a duplicate, counts 0 and is flagged `.isHardLinkDup`.
  - A new APFS clone counts only its private blocks.
  - A file that already carried a clone's shared blocks keeps them.
  - Remaining gap: when every link to a file is new, it's undercounted until the next scan.
- **#3:**
  - The splicer drops an insert whose name is already taken under the same parent, by a child that stays or by an earlier insert.
  - Put Back refreshes each affected folder only once.
- **#4:**
  - Move to Trash and Put Back now move the subtree inside the tree (`TreeRefresher.moveEdits`, `DiskSnapshot.subtree(at:rootName:)`), with no rescan of `~/.Trash`.
  - When the source isn't in the tree, the destination's folder gets one budgeted one-level refresh.
- **#10:** one-level refresh matches entries and rebuilds names from raw bytes.
- **#5:**
  - Marked paths and all their parent folders are kept as sets, updated when the marks change.
  - `isStale` is now one path build plus two set lookups per row, and `hasStaleChanges` adds a walk up the path's parent folders.
- **#6:**
  - The splicer copies each live node's name, so names of removed or replaced entries no longer accumulate.
  - Offsets use a trapping `UInt32(_:)` instead of wrapping silently.
  - Release benchmark: about 70 ms for 5M entries (was about 50 ms).
- **#7:**
  - Coarse marks use `DiskSnapshot.topLevelPath`, which returns the top-level folder even when it's new, so a change inside a new folder no longer marks the scan root.
  - When the root itself is marked (a change directly in it, or a recursive change at the root), the notice offers Rescan at every level.
- **#8:**
  - A queued update returns a `TreeUpdatePlan`. Its marks, cleared marks and message apply only if the tree it was computed against is still on screen.
  - `ReviewItem.allocatedSize` is refreshed after each swap.
- **#9:**
  - A tree swap no longer replaces `lastLocalSnapshot`, so the audit's node indices stay valid.
  - A new local scan clears the old audit report.

Tests added: only live names after repeated splices; top-level marks for new folders; insert into an empty folder and replace at the root; file ↔ folder type changes; duplicate-name inserts; refreshes refusing mount-point, unreadable and dataless folders; a new folder over the budget; hard-link and clone sizes; Trash and Put Back moves; Put Back into recreated folders matching a fresh scan.

## Second review (of the fix commits `520b14c` and `018de3e`)

A second read-only review checked the fixes. It rated #1, #3–#6 and #8 fixed, #7, #9 and #10 fixed with small leftovers, and #2 partially fixed. It found six new issues, mostly introduced by the fixes. The ones below are fixed in the commit after `018de3e`. `swift test`: 53 tests pass; both app schemes build. Not yet tried in the running app.

| # | Severity | Issue | Fix |
|---|---|---|---|
| R1 | Medium | Swaps kept the scanned snapshot alive beside the spliced tree, roughly doubling tree memory (#9 side effect) | `lastLocalSnapshot` follows the tree again, except while a cross-location audit report needs the scanned snapshot |
| R2 | Low | Put Back dropped the item when the Trash was in the scan and the destination folder was recreated | `moveEdits` refreshes the closest existing ancestor (one level, budgeted) |
| R3 | Low | "Refreshing X…" stayed on screen when the refresh was dropped by a newer scan | A dropped plan clears the message it would have set |
| R4 | Low | Refresh This Folder refused folders that were unreadable or iCloud-only at scan time | An explicit refresh (`userInitiated`) may enter them; it still refuses mount points, with a clear message |
| R5 | Low | The cross-location audit could store a report for a local snapshot replaced during the audit | The report is stored only if the local snapshot is unchanged |
| R6 | Low | A too-large new folder was rescanned up to the budget on every FSEvents batch | Folders already marked are passed as `knownTooLarge` and stay marked without rescanning |
| #7 leftover | Low | A recursive event under a new top-level folder marked the whole root | A recursive path not in the tree refreshes its closest existing folder one level, which scans the new folder in |

Still open (known limitations, not fixed):
- **#2, folders:** new folders and subtree rescans only deduplicate hard links and clones within themselves. A `pnpm install`, or a Finder Duplicate of a folder containing clones, still overcounts until the next full scan, because nodes don't store link or clone identities across the tree.
- **#2, link counts:** when the other link to a file is deleted, its remaining link keeps size 0 until the next scan, because link-count changes don't change the modification time.
- **#10, new folders:** a new subfolder whose name isn't valid UTF-8 (non-APFS volumes only) can't be opened by path and is left out until the next scan.
- **Budget:** the entry budget is checked on throttled progress (about 12 per second, after whole directories), so it's soft and can't stop one huge flat directory.
- **Untested:** the AppModel-level behaviour (dropped plans, marks, Review List sizes) has no unit tests because it lives in the app target.

## High

### 1. A refresh can enter folders the full scan deliberately skipped, and scans new folders with no size limit

- **Where:**
  - `Sources/SectrCore/Arena/TreeRefresher.swift`: `fsEventEdits` (calls `nearestExistingIndex`, lines ~132 and ~147) and `oneLevelEdits` (guard at line ~27; new-folder scans at lines ~76–79)
  - `Sources/SectrCore/Arena/FileTree.swift`: `nearestExistingIndex` (line ~133)
- **What's wrong:**
  - `fsEventEdits` maps each event path to its nearest node in the tree, then runs `oneLevelEdits` on it. The only check is `isDirectory && !isVirtual && !isSymlink`.
  - The full scan leaves some directories as childless nodes on purpose:
    - **Mount points:** `NodeFlags` has no mount-point flag, so the tree can't tell them apart from ordinary folders.
    - **TCC-skipped folders when Full Disk Access is off:** these carry `.isInaccessible`, but the refresher never checks it.
  - New subfolders found by a one-level refresh are scanned with no entry limit. The 50,000-entry limit (`descendantLimit`) only applies to recursive events.
- **Failure scenarios:**
  - **External drive:** the drive is mounted during a whole-disk scan, so `/Volumes/X` is a 0-byte node. A write on the drive resolves to `X`, and `oneLevelEdits` reads the drive's root and scans every top-level folder on it. Its size is added to Macintosh HD's totals, and the serialized update queue (Trash, Put Back, Refresh) is blocked for the whole scan.
  - **No Full Disk Access:** a change inside `~/Documents/a/b` resolves to `~/Documents`. `readSingleDirectory` can then trigger the macOS consent prompt in the background, which `skipTCCProtectedWhenNoFDA` exists to avoid.
  - **Big new folder:** unzipping or cloning a folder with 2M entries sends a plain one-level event for its parent, and the new folder is scanned in full.
- **Suggested fix:**
  - Add `NodeFlags.isMountPoint` and set it from `entry.isMountPoint` during the scan.
  - In `oneLevelEdits` and `subtreeEdit`, never refresh into mount points, `.isInaccessible` nodes or dataless directories. Also check `Permissions.shouldSkipWithoutFDA`.
  - Accept a nearest node from `nearestExistingIndex` only when the path resolved exactly, or when that node already has children.
  - Cap new-folder scans, for example with a cancellation token that has an entry budget. When the cap is hit, mark the folder "Changed since scan" instead.
- **Tests to add:** refreshing a mount-point node, an `.isInaccessible` node and a dataless node must produce no edits; a new folder over the cap must be marked, not scanned.

## Medium

### 2. Hard links and APFS clones are counted at full size after a refresh

- **Where:**
  - `TreeRefresher.swift`: the leaf inserts (lines ~74 and ~81)
  - `SnapshotSplicer.swift`: `DiskSnapshot.leaf` (lines ~264–279)
- **What's wrong:**
  - `DiskSnapshot.leaf` uses the raw `entry.allocatedSize` and never sets `.isHardLinkDup`.
  - Subtrees from `scanFolder` only deduplicate links and clones within themselves.
- **Failure scenarios:**
  - A Finder "Duplicate" of a 20 GB VM image (an APFS clone that uses no new space) shows +20 GB.
  - A `pnpm install` (hard links from the store), or a rescan of a folder whose canonical link lives outside it, inflates totals the same way.
  - A fresh scan then disagrees with the refreshed tree.
- **Suggested fix:**
  - For leaves with a `cloneID`, use `entry.privateSize`.
  - For a new file with `linkCount > 1`, use size 0 plus `.isHardLinkDup`.
  - Accept some undercount, or mark the folder "Changed since scan" instead.

### 3. Put Back can insert the same item twice

- **Where:**
  - `SectrApp/State/AppModel.swift`: `undoLastTrash`, the loop over `parents` (lines ~701–703)
  - `SnapshotSplicer.swift`: insert handling (lines ~60–63)
- **What's wrong:**
  - `parents` is deduplicated by path string, but the indices returned by `nearestExistingIndex` are not.
  - `FileActions.putBack` recreates missing parent folders (`withIntermediateDirectories: true`), so two missing parents `A/B1` and `A/B2` both resolve to `A`.
  - `oneLevelEdits(A)` then runs twice and emits `.insert(A, B1)` and `.insert(A, B2)` twice each. The splicer accepts every insert.
- **Failure scenario:** `A` gets duplicate children, and their sizes are counted twice up the tree.
- **Suggested fix:**
  - Deduplicate indices with a `Set<Int32>`, as `fsEventEdits` already does.
  - Make the splicer drop an insert whose name matches an existing child, or another insert under the same parent.
- **Test to add:** two inserts with the same name under one parent produce one child; Put Back of two items whose parents were recreated.

### 4. Every Move to Trash fully rescans `~/.Trash`

- **Where:** `AppModel.swift`, `trashRefreshEdit` (line ~811), which calls `TreeRefresher.subtreeEdit`.
- **What's wrong:**
  - The rescan has no size limit.
  - The `.remove` edits for the trashed items are in the same update, so they wait for the rescan to finish.
- **Failure scenario:** with 1M entries already in the Trash, each trash action rescans all of them. Trashed rows stay in the tree, and FSEvents updates and Put Back are blocked until the rescan finishes.
- **Suggested fix:** use `oneLevelEdits` on `~/.Trash`, which keeps existing subfolders and scans only new ones, or splice the removed subtrees into `.Trash` directly.

## Low

### 5. Sidebar rows recompute "Changed since scan" expensively on every render

- **Where:**
  - `AppModel.swift`: `isStale` (line ~906) and `hasStaleChanges` (line ~914)
  - `SidebarListView.swift`: lines ~16 and ~125
- **What's wrong:**
  - `isStale` runs for every row, and `hasStaleChanges` on every body render.
  - Each call builds `fullDiskPath`, then compares it against up to 500 marked paths with `isPath`, which normalizes both paths with `standardizingPath`.
  - That adds up to tens of thousands of normalizations per render.
- **Suggested fix:** in `markStale`, precompute normalized marked paths plus the set of all their ancestors, so each row check is a set lookup.

### 6. The name buffer only grows, and offsets break past 4 GiB

- **Where:** `SnapshotSplicer.swift`, where the name buffer is built (lines ~130–137).
- **What's wrong:**
  - Each splice copies the whole base name buffer, including the names of replaced or removed nodes, then appends the new subtrees' names. Nothing is ever compacted.
  - `UInt32(clamping:)` and `&+=` silently corrupt name offsets past 4 GiB.
- **Failure scenario:** in a long session with repeated DerivedData rebuilds, memory grows steadily until the next full scan.
- **Suggested fix:** copy each live node's name bytes during the BFS. It costs about the same and drops dead names.

### 7. A "changed" mark on the scan root can never be cleared

- **Where:**
  - `FileTree.swift`: `topLevelIndex` (line ~162) returns 0 when the first path component isn't found.
  - `TreeRefresher.swift`: `fsEventEdits` (line ~136) marks recursive events at the root as too large.
- **What's wrong:**
  - Both paths put the root in `stalePaths`.
  - `hasStaleChanges` is then true at every zoom level, and "Refresh <folder>" can't clear a mark on a parent folder.
- **Suggested fix:** clear marks on parent folders too, or offer only Rescan when the root itself is marked.

### 8. An update dropped by a newer full scan still changes marks and messages

- **Where:** `AppModel.swift`, inside the `makeEdits` closures (lines ~765, ~883 and ~944).
- **What's wrong:**
  - `markStale`, `clearStale` and `lastActionMessage` run inside `makeEdits`, before the arenaID check in `runTreeUpdate`.
  - If a full scan is installed meanwhile, marks from the old tree land on the fresh scan.
- **Related:** `swapTree` updates `ReviewItem.ref` but not `allocatedSize`, so the Trash confirmation sheet shows old sizes.
- **Suggested fix:**
  - Return these side effects from `makeEdits` and apply them only after a successful swap.
  - Refresh `ReviewItem.allocatedSize` in `swapTree`.

### 9. Cloud audit references go stale after each swap (behind a feature flag that is off today)

- **Where:** `AppModel.swift`, `swapTree` (line ~784) sets `lastLocalSnapshot` on every swap.
- **What's wrong:** `crossAuditReport` keeps index-based `localRef`s from the old snapshot. `CloudSourcesView` calls `localSnap.fullDiskPath(for: dup.localRef.index)` against the new snapshot.
- **Failure scenario:** it can reveal the wrong path, or crash on an index that is out of bounds.
- **Suggested fix:** resolve these references by path, or keep the snapshot the audit was computed against.

### 10. Refresh matches entries by decoded `String`, not raw name bytes

- **Where:** `TreeRefresher.swift`, `oneLevelEdits` (lines ~43–50 and ~74).
- **What's wrong:**
  - Decoding is lossy for names that aren't valid UTF-8 (possible on non-APFS volumes), and leaves are rebuilt with U+FFFD bytes.
  - Swift's `String ==` treats NFC and NFD forms as equal, so a rename between the two forms is missed.
- **Suggested fix:** key the existing-children map and the comparison on raw name bytes.

## Test gaps that matter

- **Splicer:**
  - insert into a directory with no children
  - replace at the root
  - duplicate inserts and shadowed-insert ordering
- **Refresh:**
  - file ↔ folder type changes
  - refreshing mount-point, TCC-skipped (`.isInaccessible`) and dataless nodes
  - hard links and clones
- **AppModel:**
  - the serialized update queue
  - dropping an update when a full scan installs meanwhile
  - merging FSEvents batches (`isFSEventUpdateQueued`)
  - watcher pause and resume

## Checked and found correct

- **Splicer:**
  - Index and offset math, including `nameOffset` shifts per source (`nameBase[k]`) on both the fast and slow paths.
  - Deltas: replace adds the difference in descendant counts, remove subtracts `1 + descendants`, insert adds `1 + descendants`. All are propagated to every ancestor and clamped at 0.
  - Shadowed-edit filtering, and the `targeted` dedupe for repeated replace or remove.
  - Root replace returns the new snapshot.
  - Inserts under a directory with no children (`hasKids` checks `inserts`, and `propagate` marks the directory touched).
  - Directories whose children were all removed.
  - BFS output keeps `parentIdx < childIdx` with each node's children contiguous.
  - Re-sorting by size, then by name bytes against the merged buffer.
- **FileTree:** `resolveIndex` and `topLevelIndex` with both Data-volume spellings.
- **AppModel:**
  - Serialized updates and the arenaID check.
  - `isFSEventUpdateQueued` can't get stuck, because `tree` is never set back to nil.
  - The watcher resumes from `processedEventID`.
  - Generation guards on the scan-list and diff loads.
  - The main window is a single `Window`, so `onAppear` and `onDisappear` are reliable.
- **SQLite:**
  - `ALTER TABLE ADD COLUMN` is idempotent.
  - Rows from 1.0 with root `/` fall back to a whole-disk scan.
  - `insertedScanID` is handled correctly.
  - The retention SQL relies on `ON DELETE CASCADE`, which works because `foreign_keys` is ON.
  - `VACUUM` runs after `COMMIT`, and its failures are swallowed.
  - The `precondition` against recording a summary is unreachable from current callers.
- **SummaryTree:**
  - Parent attachment and remainder math.
  - The root total equals the non-virtual total.
  - Path spellings for whole-disk and folder scans.
- **Safety:**
  - Staging is blocked in summary mode, both in `addToReviewList` and in every context menu.
  - Virtual nodes can't be staged or revealed.
  - Trash works by disk path only.
