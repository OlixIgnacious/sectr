<div align="center">

# Sectr

**Native macOS Disk Analyzer, Growth Tracker, and Menu Bar Utility**

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B%20(Sequoia)-000000?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-Native-4A5568?style=flat-square)](#)

<img src="assets/screenshots/storage-sunburst.png" alt="Sectr — Spectrum Sunburst Storage Analyzer" width="900" />

</div>

**Sectr** is a native Swift 6 and SwiftUI disk analyzer engineered specifically for Apple Silicon and APFS. It pairs a low-level Darwin `getattrlistbulk()` parallel scanner and a 48-byte arena-allocated filesystem graph with sub-millisecond `mmap` cold launches, live FSEvents patching, 120Hz `Canvas` visualizations, SQLite snapshot growth diffing, and safety-tiered developer/AI cache cleanup.

---

## Key Capabilities

- **48-Byte Arena Filesystem Graph:** Stores millions of entries in a flat `ContiguousArray<FileNode>` alongside a single contiguous UTF-8 filename buffer—eliminating ARC reference-counting overhead and multi-second deallocation stalls.
- **Instant Launch via `mmap`:** Persists compacted snapshots to raw binary (`nodes.bin`, `names.bin`, `manifest.json`) and maps them read-only in **< 1 ms** (`1.9 MB` initial RSS).
- **APFS-Accurate Local Scanning:** Scans `/System/Volumes/Data` cleanly with `ATTR_DIR_MOUNTSTATUS` boundary checks, deterministic hard-link attribution, `FSOPT_ATTR_CMN_EXTENDED` pure-clone deduplication (`ATTR_CMNEXT_CLONEID` / `ATTR_CMNEXT_PRIVATESIZE`), `SF_DATALESS` detection, and `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` to guarantee zero unintended iCloud downloads.
- **120Hz Layered `Canvas` UI:** Features an animated **Spectrum Sunburst** (`< 0.5°` `"Other"` aggregation, `O(1)` ring lookup, `O(log N)` polar hit-testing) and a **3-Level Nested Squarified Treemap** (`< 2 px` culling), isolating an `Equatable` base layer from a lightweight hover overlay plus VoiceOver support.
- **Live `ArenaOverlay` & FSEvents Replay:** Applies deletions, Trash renames, ancestor size deltas, and 1-level directory refreshes on top of the immutable `mmap` snapshot, replaying missed `sinceWhen` history and compacting on idle.
- **SQLite Growth Diffing (`SnapshotStore`):** Tracks scan history in WAL SQLite with bidirectional pruning thresholds so directories moving across the display threshold never generate false additions or deletions.
- **Safety-Tiered Dev & AI Bloat Scanner (`DevBloatScanner`):** Detects package caches, build artifacts, simulators, and local LLM/diffusion weights (`Ollama`, `HuggingFace`, `DiffusionBee`, `LM Studio`), classifying targets into **Safe Cache**, **Project Artifact**, and **Caution** tiers.
- **Persistent Menu Bar Utility:** Lightweight `MenuBarExtra` popover backed by sub-millisecond `fstatfs` polling, `SMAppService.mainApp` Launch at Login, and AC-power-aware `NSBackgroundActivityScheduler` daily scans.

---

## App Views

<table>
  <tr>
    <td align="center" width="50%">
      <strong>3-Level Nested Squarified Treemap</strong><br /><br />
      <img src="assets/screenshots/storage-treemap.png" alt="Treemap View" />
    </td>
    <td align="center" width="50%">
      <strong>Safety-Tiered Dev &amp; AI Bloat Cleaner</strong><br /><br />
      <img src="assets/screenshots/dev-bloat.png" alt="Dev & AI Bloat View" />
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>Snapshot Growth Diff</strong><br /><br />
      <img src="assets/screenshots/growth-diff.png" alt="Growth Diff View" />
    </td>
    <td align="center" width="50%">
      <strong>Menu Bar Storage Utility</strong><br /><br />
      <img src="assets/screenshots/menubar-popover.png" alt="Menu Bar Popover" width="245" />
    </td>
  </tr>
</table>

---

## Architecture & Engine Design

```mermaid
flowchart TB
    subgraph Sources["Local Telemetry & Scanning"]
        Local["LocalAPFSScanner (getattrlistbulk + Dedicated Threads)"]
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
        Bloat["DevBloatScanner (Outermost-Only + Safety-Tiered Rules)"]
        Search["ArenaSearch (Per-Name ASCII Fast Path + Unicode Fallback)"]
    end

    subgraph UI["SectrApp (SwiftUI + MenuBarExtra)"]
        Model["AppModel & MenuBarMonitor"]
        Canvas["Equatable Base Canvas (Sunburst / Treemap) + Isolated Hover Overlay"]
        Views["SidebarList, CollectorDrawer, SnapshotDiff, DevBloat"]
    end

    Local --> Builder
    Telemetry --> Local
    Builder --> Snapshot
    Snapshot <--> Mmap
    Snapshot --> Overlay
    FSE --> Overlay
    Overlay --> Search
    Overlay --> Bloat
    Snapshot --> SQLite
    Overlay --> Model
    SQLite --> Model
    Bloat --> Model
    Search --> Model
    Model --> Canvas
    Model --> Views
```

<details>
<summary><strong>48-Byte <code>FileNode</code> Memory Layout &amp; Build Pipeline</strong></summary>

`FileNode` fields are ordered largest-first (`MemoryLayout<FileNode>.stride == 48`) so contiguous arrays pack with zero alignment waste:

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

```mermaid
flowchart LR
    A["Worker Threads collect full dir via getattrlistbulk"] --> B["Single Mutex append per directory"]
    B --> C["Deterministic Hard-Link & Clone Attribution"]
    C --> D["Reverse-Linear Bottom-Up Rollup"]
    D --> E["BFS Compaction + Size Sort (Name Tie-Break)"]
    E --> F["Immutable DiskSnapshot + Remap Table"]
```

</details>

---

## Observed Benchmarks

Measured on Apple Silicon (`arm64-apple-macosx27.2.0`) running a Release build of `sectr-bench` on `/Applications` (`555,251` nodes: `69,000` directories, `486,251` files, `33.92 GB` allocated / `40.63 GB` logical):

| Metric | Observed Result |
| :--- | :--- |
| **Worker Sweep (`4 / 8 / 16 / 32` threads)** | `5.032 s` (`4w`) · **`4.448 s` (`8w`, optimal)** · `5.027 s` (`16w`) · `5.302 s` (`32w`) |
| **Peak / Current RSS (`8` workers)** | **`102.7 MB`** |
| **Binary Snapshot Save** | **`21.4 ms`** |
| **Cold `mmap` Snapshot Load** | **`0.983 ms`** (`1.9 MB` initial RSS) |
| **Per-Name Search (`555,251` nodes)** | **`10.78 ms`** (`"Xcode"`) · **`16.98 ms`** (`"Swift"`) |
| **Full Macintosh HD Scan (`8` workers)** | **`3,166,828` nodes (`469.41 GB` allocated) in `33.719 s`** (`383.9 MB` RSS, `10.21 GB` clones deduped) |
| **Unit & Fixture Suite (`swift test`)** | **20 tests across 7 suites passed in `0.246 s`** |

---

## Cleanup Safety & Permissions

### Dev & Local AI Cleanup Rules (`DevBloatScanner`)

Matches outermost directories only (expanding `DerivedData`, `iOS DeviceSupport`, HuggingFace `models--*`, and Android `.avd` per item), verifies sibling project manifests (`package.json`, `Cargo.toml`, `pyproject.toml`), skips `.Trash` and `SF_DATALESS` entries, and enforces safety tiers:

| Target | Verification / Scope | Safety Tier | Action Type |
| :--- | :--- | :--- | :--- |
| Xcode `DerivedData/*`, `iOS DeviceSupport/*` | Per-project / per-device subfolders | **Safe Cache** | **Stage in Collector** (batch-stageable) |
| `.npm`, `.pnpm-store`, `.gradle/caches`, `.android/cache`, `pip`/`uv`, `ms-playwright`, CocoaPods, Cargo cache | Known package cache paths | **Safe Cache** | **Stage in Collector** (batch-stageable) |
| `node_modules`, `.venv`, `target` | Sibling `package.json` / Python manifest / `Cargo.toml` | **Project Artifact** | **Stage in Collector** (displays idle age) |
| Xcode `Archives` | `.../Developer/Xcode/Archives` | **Caution** | **Excluded by default** (preserves dSYMs) |
| `CoreSimulator`, Homebrew | `.../CoreSimulator`, `.../Caches/Homebrew` | **Caution / Safe** | **CLI** (`xcrun simctl delete unavailable`, `brew cleanup --prune=all`) |
| Docker Desktop | `.../com.docker.docker/Data` | **Caution** | **CLI** (`docker system prune -f`) |
| Ollama, HuggingFace, DiffusionBee, LM Studio, Torch/InsightFace | Per-model & cache rules | **Caution / Safe** | **`ollama rm <model>`**, **Stage**, or **Reveal** |

### Privacy, TCC & Zero-Materialization Guarantees

- **Non-Intrusive TCC Compliance:** Uses an initial Full Disk Access probe (`Permissions.hasFullDiskAccess()`). When FDA is not granted, Sectr skips TCC-protected user containers (`Desktop`, `Documents`, `Downloads`, `Containers`, `Mail`, `Messages`, `Photos Library`, `/Volumes/*`, etc.) instead of triggering system permission dialogs.
- **Zero Cloud Downloads:** Every scanning and hashing thread enforces `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` so iCloud Drive and File Provider items remain evicted and never trigger background downloads.

---

## Project Structure

```text
sectr/
├── Package.swift                        # SectrCore library, sectr-bench CLI, SectrCoreTests
├── Sources/
│   ├── SectrCore/
│   │   ├── Arena/                       # FileNode (48 B), FileTreeArena, mmap Persistence, Overlay, Search
│   │   ├── Scanner/                     # LocalAPFSScanner, VolumeTelemetry, FSEventsWatcher
│   │   ├── Intelligence/                # SnapshotStore (SQLite), DevBloatScanner, CrossAuditEngine*
│   │   ├── Cloud/                       # Experimental Google Drive & S3 SigV4 modules*
│   │   └── System/                      # Permissions (FDA probe), FileActions, PowerTelemetry
│   └── SectrCLI/                        # sectr-bench & --probe-clones diagnostics
├── SectrApp/                            # macOS 15+ SwiftUI App + MenuBarExtra target
│   ├── SectrApp.swift                   # Main Window, MenuBarExtra & --capture-views runner
│   ├── State/                           # AppModel, MenuBarMonitor
│   └── Views/                           # SunburstCanvas, TreemapCanvas, Sidebar, Collector, Diff, Bloat
├── Sectr.xcodeproj/                     # Xcode project linking local SectrCore package
├── Tests/SectrCoreTests/                # Swift Testing suite (7 suites, 20 tests)
├── assets/screenshots/                  # Documentation screenshots
├── Casks/sectr.rb                       # Homebrew Tap cask definition
└── scripts/notarize.sh                  # Developer ID archive, codesign, notarytool & .dmg script
```

<sup>* `Cloud/` and `CrossAuditEngine` remain in `SectrCore` (covered by unit tests) and are hidden in the v1.0 UI (`FeatureFlags.cloudAuditEnabled = false`).</sup>

---

## Building, Testing & Distribution

**Requirements:** macOS 15+ (Sequoia or later) and Xcode 16+ / Swift 6.

### Run Unit & Integration Tests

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

### Build, Sign & Notarize Release `.dmg`

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="sectr-notary" \
./scripts/notarize.sh
```

Automated tagged releases (`v*`) are configured in [release-macos.yml](.github/workflows/release-macos.yml), and the Homebrew cask template is available in [Casks/sectr.rb](Casks/sectr.rb).
