# Sectr — Architecture & UX Review and Fix Plan

> **Historical note (Dec 2026).** This is a record of the review as it was written. The daily background scan and the automatic FSEvents refresh described below were removed later: Sectr now rescans once at launch and otherwise changes only when you rescan or act. `CLAUDE.md` has the current behavior.

_6 Dec 2026 · covers build 3 (1.0.0) and the App Store resubmission · Phase 1 merged to `develop`; Phase 2 steps 1–5 on `feature/phase-2-snapshot-swap` (`swift test`: 39 tests; both app schemes build); manual testing pending_

## 0. What happened today (context)

| # | Problem | Root cause | Status |
|---|---|---|---|
| 1 | App installed as `Sectr-MAS.app` | `build-mas.sh` built `build/Sectr-MAS.app`; productbuild installs under the on-disk name | Fixed (`build/mas/Sectr.app`), committed `ec4e8da` |
| 2 | Crash after scan (`EXC_BAD_ACCESS` in `Dictionary.subscript.getter`) | `DevBloatScanner` read `ArenaOverlay` on a detached task while the main actor mutated it; overlay was `@unchecked Sendable` with no lock | Fixed (NSRecursiveLock), committed `c2addb4` |
| 3 | Scan "stuck" for minutes | App Store build treats FDA as granted and skips the TCC skip-list, so a worker blocks in `getattrlistbulk` on the macOS consent prompt for Desktop/Documents/Downloads/other apps' data | Fixed: sequential preflight before workers + status line |
| 4 | App keeps rescanning / UI glitches / list jumps | Sectr's own snapshot (~160 MB) and SQLite DB live inside the watched tree → save → FSEvents → refresh → 4 s idle compaction on main → DevBloat → save → … | Fixed: own folders excluded from FSEvents; Phase 1 also removes idle compaction |
| 5 | Nothing stopped trashing system / macOS files | No guard; only SIP and the sandbox | Fixed: `DeletionGuard` on stage and before trash |
| 6 | No visibility into what the app does | No logging | Added `SectrLog` (`log stream --level info --predicate 'subsystem == "com.olixstudios.Sectr"'`) |

## 1. Verdict on snapshots

The persisted full binary arena is not needed. Growth Diff reads only the SQLite `dir_summaries` (depth ≤ 4 or ≥ 50 MB), not the arena. A ~30 s scan doesn't justify persisting 24 M nodes for instant launch, and the persisted FSEvents ID only matters because of the overlay. The overlay itself is the most expensive part for the least benefit: it isn't `@Observable` (views likely only redraw after compaction), and `compact()` builds a per-node remap on the main actor while holding the lock.

**Target:** in-memory immutable snapshot swapping + SQLite as the only persistence + FSEvents as a "changed since scan" signal (rescan subtrees on demand).

## 2. Plan

### Phase 1 — before resubmission (this change set)

App Review / safety
- [x] Move to Trash confirmation sheet (count, size, largest items, cloud items, "space freed only after emptying Trash"; Cancel is default)
- [x] Undo / Put Back for the last Trash action (banner button + Edit ▸ Undo Move to Trash)
- [x] No `NSWorkspace.recycle` (admin-password) fallback in the App Store build (Guideline 2.4.5(v))
- [x] Cloud items (iCloud Drive `~/Library/Mobile Documents`, `~/Library/CloudStorage`) flagged and called out in the confirmation: deleting removes them on all devices
- [x] `DeletionGuard`: block other users' home folders
- [x] Staging a folder removes its staged descendants; staging inside an already-staged folder is refused (no double counting, no failing child trash)
- [x] Dev & AI Bloat: `.cache/torch` and `.insightface` moved from Safe Cache to Caution
- [x] First-run explanation (App Store) before the first Open panel: what Sectr can see, the macOS prompts, nothing deleted without confirmation

Scan / FSEvents correctness
- [x] Scan-cancel race: a cancelled scan no longer resets state that belongs to the newer scan
- [x] Historical replay timeout now forces a full rescan instead of silently dropping events
- [x] Cancel / failed scan keeps the previous result on screen
- [x] "Rescan" uses the last scanned root, not always Macintosh HD
- [x] Idle compaction (24 M-node rebuild on the main actor + 160 MB save) removed; the background path no longer compacts on the main actor. The snapshot is saved once per full scan only (deleted entirely in Phase 2)
- [x] FSEvents latency 0.35 s → 5 s
- [x] `FSEventsWatcher` lifetime: stream context retains the watcher; no use-after-free from `deinit` on another thread
- [x] Dev & AI Bloat refresh: one cancellable task, generation-tagged results (old results can't overwrite new)
- [x] Search: previous search cancelled and the arena walk checks cancellation
- [x] Daily background scan is now summary-only: scans the last root at low priority, records a Growth Diff entry, never replaces the tree on screen, and reports completion only when done
- [x] Preflight also covers iCloud Drive and CloudStorage
- [x] Review List: per-item Reveal in Finder, cloud badge, accessibility labels
- [x] Dev & AI Bloat tier explanations (tooltip + VoiceOver)
- [x] Run the FSEvents watcher only while the main window is visible (done in Phase 2, step 4)

UX quick wins
- [x] Dev & AI Bloat list order is stable (category → path), staging by disk path
- [x] Growth Diff wording ("Net change (excluding system & snapshots)", "New large folder (≥ 50 MB)", what is tracked)
- [x] Menu bar popover shows the real version
- [x] Removed "120Hz visualization" claim; "Reclaimable" → "Potentially reclaimable"
- [x] Keyboard shortcuts: ⌘R rescan (last root), ⌘⇧⌫ Move Review List to Trash… (opens the confirmation), ⌥⌘Z Put Back
- [ ] ⌘F to focus search (needs a focus binding on the toolbar field; moved to Phase 3)
- [x] Menu bar timer tolerance

### Phase 2 — architecture (`feature/phase-2-snapshot-swap`)

1. [x] **SQLite as the launch source (S/M).** Retention (keep last 30 scans per root, `DELETE` + `VACUUM`), `record`/`diff` off the main actor. Launch shows a read-only "Summary from <date> — Rescan for details" view from `dir_summaries`; staging/Trash disabled until a fresh scan.
2. [x] **Delete the binary snapshot (S).** Remove `SnapshotPersistence.swift`, `MappedRegion`, `NodeStorage.mapped` / `NameStorage.mapped`, `loadPersistedSnapshotIfPresent`, `snapshotStorageDirectory`; delete the old `LastSnapshot` folder on first launch.
3. [x] **Replace the overlay with immutable snapshot swapping (M/L).** `TreeStore` (`@Observable`, main actor) holds one `DiskSnapshot` + `version`. Subtree change → `scanner.scan(.folder(sub))` off-main → `splice(base, at:, sub)` off-main → swap + bump version. Trash → `removedPaths` with ancestor subtraction until the next splice. Long-lived items (review list, Dev Bloat findings, search) keyed by disk path. Deletes ~570 lines (tombstones, sizeDeltas, sub-arenas, preservedLinks, compact, remap) and the lock contention.
4. [x] **FSEvents = staleness marker (M).** Map changed paths to top-level ancestors, show "Changed since scan" + "Refresh this folder"; auto-refresh small subtrees off-main. Store the event ID in the SQLite `scans` row. Run the watcher only while the main window is visible.
5. [x] **Background daily scan (S/M).** (done in Phase 1) Summary-only scan of the last root, writes SQLite rows, never replaces the on-screen tree (or remove the feature).
6. [ ] **Progressive results (M, optional).** Running byte totals per top-level child in `ProgressTracker`; live "Largest so far" list while scanning; determinate progress for full-volume scans.
7. [ ] **Memory (L, optional).** Fold sub-threshold files into one "N small files" node per directory (`FileNode` stride 48 B → 24 M nodes ≈ 1.15 GB + ~300 MB names).

How it was built:
- `FileTree` (immutable, lock-free) wraps one `DiskSnapshot`. `SnapshotSplicer` applies replace / remove / insert edits in one pass, bulk-copying untouched directories (≈ 50 ms for 5 M entries in release). `TreeRefresher` turns changed folders into edits (one-level refresh keeps existing subfolders).
- `AppModel` serializes every tree change (FSEvents, Trash, Put Back, eviction, Refresh This Folder) and re-resolves zoom, selection, Review List and search by path after each swap. `ArenaOverlay` and `SnapshotPersistence` are gone.
- Launch rebuilds the newest scan's `dir_summaries` as a read-only folder tree (`SummaryTree`), with a "Files and smaller folders" remainder per folder, a summary banner, and staging / Dev & AI Bloat off until a rescan. The old `LastSnapshot` folder is deleted on launch.
- `scans` gained `scan_root_path`, `strip_prefix`, `is_full_volume` and `fsevent_id` (migrated in place). Retention keeps 30 scans per root and vacuums when a quarter of the file is free.
- FSEvents: one-level changes and recursive changes in folders of ≤ 50,000 entries refresh automatically; larger ones, batches of more than 2,000 folders, and anything while the summary is shown are marked "Changed since scan" in the sidebar with Refresh / Rescan.

### Phase 3 — polish

- Accessibility: treemap accessibility children; labels with percentage and file/folder; segmented `Picker` for the tabs; ⌘↑ up, Return zoom in, ⌘⌫ add to Review List.
- Review List: per-item Reveal, inline DeletionGuard reasons, "already staged via <parent>".
- Errors next to an existing tree (not only on the empty state); inaccessible-folders drill-in.
- [x] Stale/summary mode labels and "Changed since scan" badges (done in Phase 2).
- `runCLICleanup` timeout + terminate; `resolveRef` via `DiskSnapshot.findChild` with byte comparison.
- SnapshotStore: rename `file_count` (it stores descendantCount incl. directories).
- Watchdog in the scanner: report "waiting on <path>" when a directory takes > 2 s.

## 3. Remaining bugs and risks (full list)

| Sev | Where | Issue | Fix | Phase |
|---|---|---|---|---|
| High | ArenaOverlay `compact()`, AppModel idle compaction | Full-tree walk on main with lock held; per-node remap; old + new arena in memory | Remove idle compaction (P1), replace overlay (P2) — **done** | 1 / 2 |
| High | AppModel `startScan` catch blocks | Cancelled scan A resets `isScanning`/`activeCancellation` of scan B | Act only if `activeCancellation === token` | 1 |
| High | AppModel saves + SnapshotPersistence | Up to three concurrent saves; three separate atomic writes can mix generations | Fewer saves (P1); delete persistence (P2) — **done** | 1 / 2 |
| High | FSEventsWatcher replay timeout | Partial batch with `requiresFullRescan=false` → events lost | Timeout sets `needsFull = true` | 1 |
| Med | FSEventsWatcher | `passUnretained(self)` + `deinit → stop()` from another thread → possible use-after-free | Retain/release in stream context, explicit stop | 1 |
| Med | AppModel background replay | Runs `applyFSEventBatch` concurrently with the live loop | Background scan is summary-only (P1); all tree changes serialized (P2) — **done** | 1 / 2 |
| Med | AppModel `refreshDevBloat` | Unbounded detached tasks; older results can overwrite newer | One cancellable task + generation | 1 |
| Med | DevBloatScanner sort + live refresh | Rows re-sort under the cursor (wrong-row staging) | Stable order; stage by path | 1 |
| Med | AppModel `applyRemap` | `searchResults` / `devBloatFindings[].ref` not remapped | Stage by disk path (P1); re-resolve by path after each swap (P2) — **done** | 1 / 2 |
| Med | AppModel `addToReviewList` | Parent + child both stageable | Ancestor/descendant handling | 1 |
| Med | DeletionGuard | Cloud contents deletable on all devices; other users' homes allowed | Cloud warning; block `/Users/<other>` | 1 |
| Med | FileActions | `NSWorkspace.recycle` fallback may prompt for admin | Disabled in App Store build | 1 |
| Med | AppModel `startScan` | `overlay = nil` before scanning; cancel empties UI | Keep previous tree until new one installs | 1 |
| Med | MainWorkspaceView / background scan | Rescan always targets Macintosh HD | `lastScanTarget` | 1 |
| Med | LocalAPFSScanner / preflight | Mobile Documents / CloudStorage may prompt mid-scan | Added to preflight | 1 |
| Med | AppModel search | Never cancelled; full-tree walks pile up | Cancel previous + cancellation checks | 1 |
| Med | ArenaOverlay `resolveRef` | Linear child scan with String building on main | `findChild` byte compare | 3 |
| Low | ArenaOverlay `children()` | Lock + dictionary lookups per comparison during Canvas layout | Overlay removed — **done** | 2 |
| Low | Launch replay | A day of events applied on main at startup | Summary at launch; replayed events only mark folders — **done** | 2 |
| Low | SnapshotStore | No retention; `file_count` mislabelled | Retention (P2, **done**) + rename (P3) | 2 / 3 |
| Low | DevBloatScanner `runCLICleanup` | No timeout | Timeout + terminate | 3 |
| Low | MenuBarMonitor | Timer without tolerance | `tolerance = 5` | 1 |
| Low | AppModel `evictLocalCopy` | Unordered refresh task; only Mobile Documents | Serialized tree update (P2, **done**); other providers open | 2 |

## 4. UI/UX improvements (full list)

| P | Area | Change | Phase |
|---|---|---|---|
| P0 | Move to Trash | Confirmation sheet, Cancel default | 1 |
| P0 | Undo | Put Back last Trash action | 1 |
| P0 | Dev Bloat list | Stable order, stage by path | 1 |
| P0 | Safety tiers | torch/insightface → Caution; caution never in bulk actions | 1 |
| P0 | First run (App Store) | Explain access + prompts before the Open panel; App Review notes | 1 |
| P0 | Privileged fallback | Off in App Store build | 1 |
| P0 | Cloud deletions | Warning in confirmation | 1 |
| P1 | Scan progress / cancel | Determinate progress, top-level running totals, cancel restores previous | 1 (cancel) / 2 |
| P1 | Stale/summary mode | "Showing summary from <date>", badges — **done** | 2 |
| P1 | Accessibility | Treemap a11y, labels, segmented tabs, shortcuts | 1 (shortcuts) / 3 |
| P1 | Growth Diff | Plain wording, not colour-only | 1 |
| P1 | Rescan target | Last scanned root | 1 |
| P1 | Review List | Reveal, grouping, inline guard reasons | 3 |
| P2 | Menu bar | Real version, clearer delta wording | 1 |
| P2 | Copy | Drop "120Hz", "Potentially reclaimable" | 1 |
| P2 | Errors | Errors next to existing tree, inaccessible drill-in | 3 |

## 5. App Review notes (paste into App Store Connect)

> Sectr is a disk-space analyzer. It only reads folders you choose in the Open panel. To test:
> 1. Launch Sectr and click **Choose Folder or Volume…**, select your Home folder and click **Grant & Scan**. macOS may ask about Desktop, Documents, Downloads or other apps' data; any answer works — "Don't Allow" just skips that folder.
> 2. Click chart segments to zoom; switch Sunburst/Treemap.
> 3. Open **Dev & AI Bloat**, click **Stage** on any item, then **Move to Trash** in the Review List and confirm. Items go to the Trash and can be put back with **Undo**; nothing is deleted permanently and nothing is uploaded.
> 4. The menu bar item shows free space and settings.

## 6. Not verified

- Compiled and tested: `swift test` passes (31 tests) and the Sectr and Sectr App Store schemes build. One compile fix was needed (explicit `return` in `FSEventsWatcher.replayHistoricalEvents`). Manual testing of the trash flow and rescan-cancel is still pending.
- Phase 2 in the running app: launch summary, Refresh This Folder, "Changed since scan" badges, watcher pause/resume on window close/reopen, Trash and Put Back updating the tree. Covered by unit tests for the core (splicer invariants, refresh vs fresh scan, SQLite summary, retention, migration), not by UI tests.
- Splice cost on a real whole-disk tree (≈ 24 M entries): extrapolated ≈ 0.25 s from the 5 M synthetic benchmark.
- 160 MB `LastSnapshot` vs 24 M × 48 B ≈ 1.15 GB: memory figures are upper bounds.
- Sandbox: iCloud/CloudStorage prompts mid-scan; moving items back out of `~/.Trash` (Undo); FSEvents history replay under a security-scoped bookmark.
