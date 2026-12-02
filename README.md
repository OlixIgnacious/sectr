<div align="center">

<img src="assets/sectr-logo.png" alt="Sectr Logo" width="128" />

# Sectr

**See what's filling up your Mac, and safely clear it out.**

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B%20(Sequoia)-000000?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-Native-4A5568?style=flat-square)](#)
[![License: SNCL-1.0](https://img.shields.io/badge/License-SNCL--1.0-4A5568?style=flat-square)](LICENSE)

**[sectr.one](https://sectr.one)** &nbsp;·&nbsp; [Download](https://github.com/OlixIgnacious/sectr/releases/latest) &nbsp;·&nbsp; [What's New](https://sectr.one/changelog/) &nbsp;·&nbsp; [Support](https://sectr.one/support/) &nbsp;·&nbsp; [Privacy](https://sectr.one/privacy/)

<img src="assets/screenshots/storage-sunburst.png" alt="Sectr showing disk usage as a sunburst chart" width="900" />

</div>

Sectr is a fast, native Mac app that scans your disk and shows where your space went, as an interactive chart you can click into. It also lives in your menu bar, tracks how your disk grows over time, and finds leftover developer and AI files that are safe to remove.

Free for personal use. No accounts, no subscriptions, and nothing leaves your Mac. Learn more at **[sectr.one](https://sectr.one)**.

---

## What It Does

- **Fast scans.** Scans a whole Mac with millions of files in about half a minute, using little memory.
- **Clear charts.** Explore your disk as a sunburst or a treemap. Click any folder to zoom in; hover to see its size.
- **Accurate numbers.** Sizes match Finder. Files that share space on disk (copies and hard links) are counted once, not twice.
- **Instant reopen.** Your last scan is saved, so the app opens with your results already there.
- **Stays up to date.** When files are deleted or moved while Sectr is open, the chart updates without a full rescan.
- **"What ate my disk?"** Compare today's scan with an earlier one to see which folders grew.
- **Developer & AI cleanup.** Finds build leftovers, package caches, simulators, and downloaded AI models (Ollama, Hugging Face, LM Studio, DiffusionBee), and sorts them by how safe they are to remove.
- **Menu bar helper.** Shows free space at a glance, can start at login, and can run a scan each day (optionally only when plugged in).
- **Never downloads your iCloud files.** Files stored only in iCloud Drive or other cloud folders stay in the cloud while Sectr scans.

---

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <strong>Treemap view</strong><br /><br />
      <img src="assets/screenshots/storage-treemap.png" alt="Treemap view" />
    </td>
    <td align="center" width="50%">
      <strong>Developer &amp; AI cleanup</strong><br /><br />
      <img src="assets/screenshots/dev-bloat.png" alt="Developer and AI cleanup view" />
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>Growth over time</strong><br /><br />
      <img src="assets/screenshots/growth-diff.png" alt="Growth comparison view" />
    </td>
    <td align="center" width="50%">
      <strong>Menu bar</strong><br /><br />
      <img src="assets/screenshots/menubar-popover.png" alt="Menu bar popover" width="245" />
    </td>
  </tr>
</table>

---

## Install

Requires macOS 15 Sequoia or later on an Apple Silicon Mac (M1 or newer).

**With Homebrew:**

```bash
brew install --cask OlixIgnacious/tap/sectr
```

**Or download it:** get the latest `.dmg` from [sectr.one](https://sectr.one/#download) or [GitHub Releases](https://github.com/OlixIgnacious/sectr/releases), open it, and drag Sectr to your Applications folder.

Need help? Visit [sectr.one/support](https://sectr.one/support/).

### Give Sectr Full Disk Access

To measure your whole disk, Sectr needs Full Disk Access. Without it, Sectr skips the folders macOS keeps private, so your totals will look smaller than they really are.

1. Open **System Settings → Privacy & Security → Full Disk Access**. (Sectr has a button that takes you there.)
2. Turn on **Sectr**, then quit and reopen it.

---

## Cleaning Up Safely

Sectr never deletes anything on its own. Items you choose go into a review list first, and nothing is removed until you confirm.

| What it finds | Safety level | What happens |
| :--- | :--- | :--- |
| Xcode build caches, old device support files | **Safe** | Moved to the Trash |
| Package caches (npm, pnpm, pip, Gradle, CocoaPods, Cargo, Playwright…) | **Safe** | Moved to the Trash |
| Project folders like `node_modules`, `.venv`, `target` | **Project files** | Moved to the Trash. Shows how long since you last used the project. Only listed when the project itself is found next to them. |
| Xcode Archives | **Caution** | Left alone by default. They're needed to read crash reports from apps you've shipped. |
| Unused simulators, Homebrew downloads | **Caution / Safe** | Cleaned with the tool's own cleanup command |
| Docker | **Caution** | Cleaned with Docker's own command, never by deleting its files |
| AI models (Ollama, Hugging Face, LM Studio, DiffusionBee…) | **Caution / Safe** | Removed one model at a time, using the app's own command where there is one, or shown in Finder |

**Good to know:** files moved to the Trash still take up space until you empty it. And if Time Machine has recent local snapshots, macOS may keep the space reserved for a while after you delete things.

### Your privacy

- **No permission pop-ups.** If you haven't given Full Disk Access, Sectr simply skips private folders (Desktop, Documents, Downloads, Mail, Messages, Photos, external drives and so on) instead of asking for each one.
- **Everything stays on your Mac.** Scans and history are stored locally.
- **Cloud features are off in this version.** Google Drive and S3 support are still being built. Until they're turned on, Sectr doesn't connect to any cloud account and doesn't store anything in your Keychain.

---

## Speed

Measured on one Apple Silicon Mac. Your results will depend on how many files you have.

| Test | Result |
| :--- | :--- |
| Scan the entire Mac (3.2 million files, 469 GB) | **34 seconds**, using 384 MB of memory |
| Scan `/Applications` (555,000 files, 34 GB) | **4.4 seconds**, using 103 MB of memory |
| Reopen a saved scan | **under 1 millisecond** |
| Search 555,000 file names | **11–17 milliseconds** |

---

## For Developers

You'll need macOS 15 or later and Xcode 16 or later.

### Run the tests

```bash
swift test
```

The tests create real sample files (copies, hard links, compressed and unreadable files) and check that Sectr's totals match macOS's own `du` tool.

### Try the scanner from the command line

`sectr-bench` runs the scanner without the app and reports timing and memory use.

```bash
swift build -c release --product sectr-bench
.build/release/sectr-bench /Applications --search Xcode
.build/release/sectr-bench --macintosh-hd
```

| Option | What it does |
| :--- | :--- |
| `<folder>` or `--macintosh-hd` | What to scan: a folder, or your whole Mac. Defaults to the current folder. |
| `--workers <N>` | How many scans to run at once (default 8). |
| `--search <text>` | Time a file-name search after the scan. |
| `--save-snapshot <folder>` | Save the scan so it can be reopened later. |
| `--load-mmap <folder>` | Reopen a saved scan instead of scanning. |
| `--background` | Scan slowly in the background, like the app's daily scan. |
| `--no-clones` | Don't check for files that share space on disk. |
| `--probe-clones` | Run a quick check of how macOS reports shared files, then exit. |

> The command-line tool uses your Terminal's Full Disk Access, not Sectr's. Give Terminal access too if you want to scan private folders.

### Build the app

```bash
xcodebuild -project Sectr.xcodeproj -scheme Sectr -configuration Release -destination 'platform=macOS' build
```

### Make a release

Create a GitHub release for the new version (like `v1.0.1`). Pushing that version tag runs [the release workflow](.github/workflows/release-macos.yml), which tests and builds the app, signs it and has Apple check it (notarization) when the signing secrets are set up, attaches the download files to the release, and updates the Homebrew tap.

To build a signed release on your own Mac instead, run `./scripts/notarize.sh`. The comments at the top of the script explain the settings it needs.

### Project layout

```text
sectr/
├── Sources/SectrCore/     # The scanner, file tree, search, history, and cleanup rules
├── Sources/SectrCLI/      # The sectr-bench command-line tool
├── SectrApp/              # The Mac app and menu bar helper
├── Tests/SectrCoreTests/  # Tests
├── Casks/sectr.rb         # Homebrew install recipe
└── scripts/notarize.sh    # Builds and signs a release on your Mac
```

---

## License

Non-commercial use only. Free to copy, fork, and modify for personal or educational use, not for resale or commercial services. All copyright remains with Ashwini Sharma (Olix Studios). See [LICENSE](LICENSE).

<div align="center">
<br>
<img src="assets/sectr-logo.png" alt="Sectr" width="48" height="48"><br>
<sub>Sectr · Native APFS Disk Analyzer for macOS.<br>
© 2026 Ashwini Sharma (Olix Studios)</sub>
</div>
