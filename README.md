# Sectr

**Native macOS Disk Analyzer, Growth Tracker, and Menu Bar Utility**

[![Platform](https://img.shields.io/badge/macOS-15%2B%20(Sequoia)-000000?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Architecture](https://img.shields.io/badge/Apple%20Silicon-Native-4A5568?style=flat-square)](#)

![Sectr — Spectrum Sunburst Storage Analyzer](assets/screenshots/storage-sunburst.png)

Sectr is a native Swift 6 + SwiftUI storage analyzer and persistent menu bar utility engineered for Apple Silicon Macs. It pairs a low-level Darwin `getattrlistbulk()` scanner and a 48-byte arena-allocated filesystem graph with instant `mmap` cold launches, live FSEvents patching, 120Hz `Canvas` visualization, SQLite growth diffing, safe developer/AI cache cleanup, and zero-backend cloud auditing.

---

## Highlights

- **Arena-Allocated Filesystem Graph (`48 B` / node):** Stores millions of entries in a flat `ContiguousArray<FileNode>` paired with a single UTF-8 filename buffer—eliminating ARC pointer-tree overhead and multi-second deallocation stalls.
- **Instant Launch via `mmap`:** Persists compacted snapshots as raw binary (`nodes.bin`, `names.bin`, `manifest.json`) and maps them read-only on startup in **< 1 ms**.
- **APFS-Accurate Local Scanning:** Scans `/System/Volumes/Data` cleanly with `ATTR_DIR_MOUNTSTATUS` boundary detection, deterministic hard-link deduplication, `FSOPT_ATTR_CMN_EXTENDED` pure-clone deduplication (`ATTR_CMNEXT_CLONEID` / `ATTR_CMNEXT_PRIVATESIZE`), `SF_DATALESS` detection, and `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` to guarantee zero unintended iCloud/File Provider downloads.
- **Live `ArenaOverlay` & `sinceWhen` FSEvents Replay:** Applies deletions, Trash renames, ancestor-propagated size deltas, and 1-level directory refreshes without copying the immutable snapshot, compacting on idle with `[NodeRef: NodeRef]` remapping.
- **120Hz Layered `Canvas` UI:** Pairs a **Spectrum Sunburst** (`< 0.5°` `"Other"` aggregation, `O(1)` ring lookup, `O(log N)` polar hit-testing) and a **3-level Nested Squarified Treemap** (`< 2 px` culling) with spring bloom/cascade animations, isolating an `Equatable` cached base layer from a lightweight hover overlay plus capped VoiceOver support.
- **Menu Bar Utility:** Persistent `MenuBarExtra` popover with sub-millisecond `fstatfs` capacity polling, `SMAppService.mainApp` Launch at Login, and `NSBackgroundActivityScheduler` daily scans with IOKit AC-power awareness.
- **Storage Intelligence & Cloud Audit:** Bidirectional threshold-aware SQLite diffs (`SnapshotStore`), safety-tiered Dev/AI bloat cleanup with a category proportion bar (`DevBloatScanner`), native AWS SigV4 S3/R2/IDrive e2 + Google Drive PKCE providers, and `>= 50 MB` hash-verified cross-location auditing (`CrossAuditEngine`).

---

## App Views

| **3-Level Nested Squarified Treemap** | **Safety-Tiered Dev & AI Bloat** |
| :---: | :---: |
| ![Treemap View](assets/screenshots/storage-treemap.png) | ![Dev & AI Bloat View](assets/screenshots/dev-bloat.png) |
| **Snapshot Growth Diff** | **Cloud Sources & Cross-Location Audit** |
| ![Growth Diff View](assets/screenshots/growth-diff.png) | ![Cloud & Audit View](assets/screenshots/cloud-audit.png) |

<details>
<summary><strong>Menu Bar Popover Utility</strong> (live fstatfs monitor, recent delta, Dev/AI bloat shortcut & toggles)</summary>

<p align="center">
  <img src="assets/screenshots/menubar-popover.png" alt="Menu Bar Popover" width="320" />
</p>

</details>

---

## System Architecture

```mermaid
flowchart TB
    subgraph Sources["Storage Providers"]
        Local["LocalAPFSScanner (getattrlistbulk + Dedicated Threads)"]
        GDrive["GoogleDriveProvider (REST v3 + OAuth 2.0 PKCE)"]
        S3["S3Provider (Native AWS SigV4 + ListObjectsV2)"]
        Telemetry["VolumeTelemetry (fstatfs + diskutil apfs + tmutil)"]
    end

    subgraph Engine["SectrCore Arena Engine"]
        Builder["FileTreeArenaBuilder (Mutex Batch Append + Dedup + Rollup + BFS Compaction)"]
        Snapshot["DiskSnapshot (48-byte FileNode Array + UTF-8 Name Buffer)"]
        Mmap["SnapshotPersistence (nodes.bin + names.bin + manifest.json via mmap)"]
        Overlay["ArenaOverlay (Tombstones + Ancestor Deltas + 1-Level Subtrees)"]
        FSE["FSEventsWatcher (Live Stream + sinceWhen Replay)"]
    end

    subgraph Intelligence["Intelligence & Actions"]
        SQLite["SnapshotStore (WAL SQLite + Bidirectional Threshold Diffs)"]
        Bloat["DevBloatScanner (Outermost-Only + Action-Typed Rules)"]
        Audit["CrossAuditEngine (>= 50 MB SHA-256 / MD5 / ETag Audit)"]
        Search["ArenaSearch (Per-Name ASCII Fast Path + Unicode Fallback)"]
    end

    subgraph UI["SectrApp (SwiftUI + MenuBarExtra)"]
        Model["AppModel & MenuBarMonitor"]
        Canvas["Equatable Base Canvas (Sunburst / Treemap) + Isolated Hover Overlay"]
        Views["SidebarList, CollectorDrawer, SnapshotDiff, DevBloat, CloudSources"]
    end

    Local --> Builder
    GDrive --> Builder
    S3 --> Builder
    Telemetry --> Local
    Builder --> Snapshot
    Snapshot <--> Mmap
    Snapshot --> Overlay
    FSE --> Overlay
    Overlay --> Search
    Overlay --> Bloat
    Snapshot --> SQLite
    Snapshot --> Audit
    Overlay --> Model
    SQLite --> Model
    Bloat --> Model
    Audit --> Model
    Search --> Model
    Model --> Canvas
    Model --> Views
```

---

## Core Data Model & Scan Pipeline

### 48-Byte `FileNode` Layout

`FileNode` is ordered largest-first (`MemoryLayout<FileNode>.stride == 48`) so contiguous arrays pack tightly with zero wasted alignment padding:

| Field | Type | Size | Purpose |
| :--- | :--- | :--- | :--- |
| `allocatedSize` | `UInt64` | 8 B | Physical blocks on disk (hard-link & pure-clone adjusted) |
| `logicalSize` | `UInt64` | 8 B | Apparent byte length (`ATTR_FILE_DATALENGTH`) |
| `parentIdx` | `Int32` | 4 B | Parent node index (`-1` for root) |
| `firstChildIdx` | `Int32` | 4 B | Contiguous child range start (`-1` if leaf) |
| `childCount` | `Int32` | 4 B | Number of direct children |
| `nameOffset` | `UInt32` | 4 B | Byte offset into contiguous UTF-8 name buffer |
| `descendantCount` | `UInt32` | 4 B | Total recursive descendants |
| `modTime` | `UInt32` | 4 B | Coarse Unix timestamp for age shading |
| `reserved` | `UInt32` | 4 B | Reserved / alignment pad |
| `nameLength` | `UInt16` | 2 B | UTF-8 byte length |
| `flags` | `NodeFlags` | 2 B | `isDirectory`, `isSymlink`, `isHardLinkDup`, `isDataless`, `isDatalessDir`, `isCompressed`, `isInaccessible`, `isHidden`, `isVirtual`, `isDevBloat` |

### Build & Compaction Sequence

```mermaid
flowchart LR
    A["Worker Threads collect full dir via getattrlistbulk"] --> B["Single Mutex append per directory"]
    B --> C["Deterministic Hard-Link & Clone Attribution"]
    C --> D["Reverse-Linear Bottom-Up Rollup"]
    D --> E["BFS Compaction + Size Sort (Name Tie-Break)"]
    E --> F["Immutable DiskSnapshot + Remap Table"]
```

---

## Observed Benchmarks & Verification

Measured on Apple Silicon (`arm64-apple-macosx27.2.0`) running a Release build of `sectr-bench` on `/Applications` (`555,251` nodes: `69,000` directories, `486,251` files, `33.92 GB` allocated / `40.63 GB` logical):

| Metric | Observed Result |
| :--- | :--- |
| **Worker Sweep (`4 / 8 / 16 / 32` threads)** | `5.032 s` (`4w`) · **`4.448 s` (`8w`, optimal)** · `5.027 s` (`16w`) · `5.302 s` (`32w`) |
| **Peak / Current RSS (`8` workers)** | **`102.7 MB`** |
| **Binary Snapshot Save** | **`21.4 ms`** |
| **Cold `mmap` Snapshot Load** | **`0.983 ms`** (`1.9 MB` initial RSS) |
| **Per-Name Search (`555,251` nodes)** | **`10.78 ms`** (`"Xcode"`) · **`16.98 ms`** (`"Swift"`) |
| **Full Macintosh HD Scan (`8` workers)** | **`3,166,828` nodes (`469.41 GB` allocated) in `33.719 s`** (`383.9 MB` RSS, `10.21 GB` clones deduped) |
| **Unit & Fixture Suite (`swift test`)** | **20 tests across 7 suites passed in `0.329 s`** |

---

## Intelligence & Cleanup Safety

### Dev & Local AI Artifact Rules (`DevBloatScanner`)

Matches outermost directories only (expanding `DerivedData`, `iOS DeviceSupport`, HuggingFace `models--*`, and Android `.avd` per item), classifies each item into **Safe Cache**, **Project Artifact**, or **Caution**, verifies project siblings (`package.json`, `Cargo.toml`, `pyproject.toml`), skips `.Trash` and `SF_DATALESS` entries, and resolves CLI binaries explicitly:

| Target | Verification / Scope | Safety Tier | Action Type |
| :--- | :--- | :--- | :--- |
| `node_modules`, `.venv`, `target` | Sibling `package.json` / Python manifest / `Cargo.toml` | **Project Artifact** | **Stage in Collector** (shows idle age) |
| Xcode `DerivedData/*`, `iOS DeviceSupport/*` | Per-project / per-device subfolders | **Safe Cache** | **Stage in Collector** (batch-stageable) |
| `.npm`, `.pnpm-store`, `.gradle/caches`, `.android/cache`, `pip`/`uv`, `ms-playwright`, CocoaPods, Cargo cache | Known cache paths | **Safe Cache** | **Stage in Collector** (batch-stageable) |
| Xcode `Archives` | `.../Developer/Xcode/Archives` | **Caution** | **Excluded by default** (preserves dSYMs) |
| `CoreSimulator`, Homebrew | `.../CoreSimulator`, `.../Caches/Homebrew` | **Caution / Safe** | **CLI** (`xcrun simctl delete unavailable`, `brew cleanup --prune=all`) |
| Docker Desktop | `.../com.docker.docker/Data` | **Caution** | **CLI** (`docker system prune -f`) |
| Ollama, HuggingFace, DiffusionBee, LM Studio, Torch/InsightFace | Per-model & cache rules | **Caution / Safe** | **`ollama rm <model>`**, **Stage**, or **Reveal** |

### Permissions & TCC Behavior

- **Direct Distribution (Hardened Runtime):** Requests **Full Disk Access** via a startup probe (`Permissions.hasFullDiskAccess()`). Without FDA, Sectr automatically skips TCC-protected locations (`Desktop`, `Documents`, `Downloads`, `Containers`, `Group Containers`, `Messages`, `Safari`, `Mail`, `Calendars`, `AddressBook`, `Reminders`, `Mobile Documents`, `Photos Library`, and `/Volumes/*`) to prevent permission dialog floods.
- **Zero-Materialization Guarantee:** Every scanner and hashing worker sets `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` so scanning or auditing cloud-backed directories never triggers background downloads.

---

## Project Structure

```text
sectr/
├── Package.swift                        # SectrCore library, sectr-bench CLI, SectrCoreTests
├── Sources/
│   ├── SectrCore/
│   │   ├── Arena/
│   │   │   ├── FileNode.swift           # 48-byte FileNode, NodeRef, NodeFlags, SizeFormatter
│   │   │   ├── FileTreeArena.swift      # Builder, deterministic dedup, rollup, BFS compaction
│   │   │   ├── SnapshotPersistence.swift# Binary save + read-only mmap loader
│   │   │   ├── ArenaOverlay.swift       # Tombstones, ancestor deltas, 1-level FSEvents refresh
│   │   │   └── ArenaSearch.swift        # Per-name ASCII fast path + Unicode fallback
│   │   ├── Scanner/
│   │   │   ├── StorageProvider.swift    # Unified StorageProvider protocol & cancellation
│   │   │   ├── LocalAPFSScanner.swift   # getattrlistbulk() parallel scanner
│   │   │   ├── VolumeTelemetry.swift    # fstatfs, diskutil apfs list -plist, tmutil, purgeable
│   │   │   └── FSEventsWatcher.swift    # Live FSEvents stream & sinceWhen replay
│   │   ├── Intelligence/
│   │   │   ├── SnapshotStore.swift      # libsqlite3 WAL history & threshold/FDA diffs
│   │   │   ├── DevBloatScanner.swift    # Action-typed dev & local AI artifact scanner
│   │   │   └── CrossAuditEngine.swift   # >= 50 MB hash audit & iCloud eviction candidates
│   │   ├── Cloud/
│   │   │   ├── CloudCredentials.swift   # KeychainStore & PKCE helpers
│   │   │   ├── GoogleDriveProvider.swift# Drive REST v3 + ASWebAuthenticationSession PKCE
│   │   │   └── S3Provider.swift         # AWS SigV4 (CryptoKit), ListObjectsV2, hidden billing
│   │   └── System/
│   │       ├── Permissions.swift        # FDA probe & non-FDA TCC skip paths
│   │       ├── FileActions.swift        # NSWorkspace.recycle, evictUbiquitousItem, Finder reveal
│   │       └── PowerTelemetry.swift     # IOKit AC power check
│   └── SectrCLI/main.swift              # sectr-bench CLI & --probe-clones diagnostic
├── SectrApp/                            # macOS 15+ SwiftUI App + MenuBarExtra target
│   ├── SectrApp.swift                   # Single-instance Window + MenuBarExtra
│   ├── State/                           # AppModel, MenuBarMonitor
│   └── Views/                           # SunburstCanvas, TreemapCanvas, Sidebar, Collector, Diff, Bloat, Cloud
├── Sectr.xcodeproj/                     # Xcode project linking local SectrCore package
├── Tests/SectrCoreTests/                # Swift Testing suites (7 suites, 20 tests)
├── assets/screenshots/                  # Captured app view screenshots for documentation
├── Casks/sectr.rb                       # Personal Homebrew Tap cask template
└── scripts/notarize.sh                  # Developer ID archive, codesign, notarytool & .dmg script
```

---

## Building, Testing & Distribution

**Requirements:** macOS 15+ (Sequoia or later), Xcode 16+ / Swift 6.

### Run the Test Suite

```bash
swift test
```

### Build & Run `sectr-bench`

```bash
swift build -c release --product sectr-bench
.build/release/sectr-bench /Applications --workers 8 --search Xcode
.build/release/sectr-bench --probe-clones
```

### Build `Sectr.app`

```bash
xcodebuild -project Sectr.xcodeproj \
  -scheme Sectr \
  -configuration Release \
  -destination 'platform=macOS' \
  build
```

### Create & Notarize Release `.dmg`

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="sectr-notary" \
./scripts/notarize.sh
```

See [Casks/sectr.rb](file:///Users/olixstudios/Documents/workspace/Projects/sectr/Casks/sectr.rb) for the personal Homebrew tap cask definition (`auto_updates true`).
