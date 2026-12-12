<div align="center">

<img src="assets/sectr-logo.png" alt="Sectr Logo" width="128" />

# Sectr

**See what's filling up your Mac, and safely clear it out.**

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B%20(Sequoia)-000000?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-Native-4A5568?style=flat-square)](#)
[![License: SNCL-1.0](https://img.shields.io/badge/License-SNCL--1.0-4A5568?style=flat-square)](LICENSE)

**[sectr.one](https://sectr.one)** &nbsp;·&nbsp; [Download](https://github.com/OlixIgnacious/sectr/releases/latest) &nbsp;·&nbsp; [What's New](https://sectr.one/changelog/) &nbsp;·&nbsp; [Support](https://sectr.one/support/) &nbsp;·&nbsp; [Privacy](https://sectr.one/privacy/)

<img src="assets/screenshots/hero.gif" alt="Sectr showing a Mac's disk as drifting orbs: hovering Users shows its size, double-clicking opens it and clicking the centre comes back out, then the view switches to the 3D sunburst" width="800" />

</div>

Sectr is a fast, native Mac app that scans your disk and shows where your space went, as an interactive chart you can click into. It explains what things are in plain words, tracks how your disk grows over time, finds leftover developer and AI files that are safe to remove, and lives in your menu bar.

Free for personal use. No accounts, no subscriptions, and nothing leaves your Mac. Learn more at **[sectr.one](https://sectr.one)**.

---

## What It Does

- **Fast scans.** Scans a whole Mac with millions of files in about half a minute, using little memory.
- **Charts you can explore.** See your disk as **orbs** (each folder an orb, with its biggest items floating around it), a **3D sunburst**, or a **treemap**. Click to select something and see its details; double-click to go into a folder, and click the middle (or press Esc or ⌘↑) to come back out. Arrow keys move through the items and Return opens one. Hover for sizes. Color by folder, by age, or by status, with a legend that says what the colors mean.
- **"What is this?"** Right-click anything, or select it and choose **What Is This?**, to get a plain-language explanation: what it is, which app made it, and whether it's safe to remove. On Macs with Apple Intelligence (macOS 26 or later) the explanation is written on your Mac, based on what Sectr knows and the file's own details. Elsewhere Sectr answers from its built-in knowledge. Only Sectr's own rules can call something safe to remove.
- **Accurate numbers.** Sizes match Finder. Files that share space on disk (copies and hard links) are counted once, not twice. Choose between space used on disk and file size in Settings. When your disk holds more than a scan can see (purgeable space, snapshots, folders macOS keeps private), Sectr shows the gap and what it may include instead of hiding it.
- **Fresh every time you open it.** Sectr shows your last results right away and rescans that location when it opens. While it's open, nothing changes behind your back: the chart only updates when you rescan or act on something. Moving items to the Trash, or putting them back, updates the chart without a full rescan.
- **"What ate my disk?"** Each scan is kept, so Growth Diff can show how your disk changed: the overall change, a size history chart, and the folders that grew or shrank the most.
- **App uninstaller.** Lists your apps by size and when you last opened them, shows the settings, caches and saved data each one keeps in your Library, and adds an app and its leftovers to the Review List. Apps that are part of macOS stay, and nothing moves until you confirm.
- **Developer & AI cleanup.** Finds build leftovers, package caches, simulators, and downloaded AI models (Ollama, Hugging Face, LM Studio, DiffusionBee), groups them by kind, and sorts them by how safe they are to remove.
- **Made for macOS.** Liquid Glass controls on macOS 26, Light, Dark or Auto appearance, a calm sky behind your charts that follows the time of day, and a Settings window for everything else. Respects Reduce Motion.
- **Menu bar helper.** Shows free space at a glance and can start at login.
- **Never downloads your iCloud files.** Files stored only in iCloud Drive or other cloud folders stay in the cloud while Sectr scans.

---

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <strong>Overview</strong><br /><br />
      <img src="assets/screenshots/overview.png" alt="The Overview: your disk as a ring, what is safe to clear, what needs a look, the change since the last scan and the biggest things on the disk" />
    </td>
    <td align="center" width="50%">
      <strong>App uninstaller</strong><br /><br />
      <img src="assets/screenshots/apps.png" alt="The Apps list, with each app's size, when it was last opened and the leftover files it keeps" />
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>3D sunburst</strong><br /><br />
      <img src="assets/screenshots/storage-sunburst.png" alt="Sunburst view in 3D, colored by folder" />
    </td>
    <td align="center" width="50%">
      <strong>"What is this?"</strong><br /><br />
      <img src="assets/screenshots/what-is-this.png" alt="An explanation of the Ollama models folder, with a Check before removing verdict" />
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>Developer &amp; AI cleanup</strong><br /><br />
      <img src="assets/screenshots/dev-bloat.png" alt="Developer and AI cleanup overview with a tile per category" />
    </td>
    <td align="center" width="50%">
      <strong>Growth over time</strong><br /><br />
      <img src="assets/screenshots/growth-diff.png" alt="Growth Diff with the net change, a size history chart and the folders that grew or shrank the most" />
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>Treemap</strong><br /><br />
      <img src="assets/screenshots/storage-treemap.png" alt="Treemap view" />
    </td>
    <td align="center" width="50%">
      <strong>Menu bar</strong><br /><br />
      <img src="assets/screenshots/menubar-popover.png" alt="Menu bar popover" width="245" />
    </td>
  </tr>
</table>

<sub>Screenshots show Sectr's demo Mac, with invented files and folders.</sub>

---

## Install

Requires macOS 15 Sequoia or later on an Apple Silicon Mac (M1 or newer). The Liquid Glass design and Apple Intelligence explanations need macOS 26 or later; on earlier versions Sectr uses the standard look and its built-in knowledge.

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

Sectr never deletes anything on its own. Items you choose go into a review list first, and nothing is removed until you confirm. That's true for "What is this?" too: it can suggest adding something to the review list, never more.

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
- **Everything stays on your Mac.** Scans and history are stored locally. "What is this?" explanations are written on your Mac by Apple Intelligence; your file names and folders aren't sent anywhere. You can turn it off in Settings.
- **Cloud features are off in this version.** Google Drive and S3 support are still being built. Until they're turned on, Sectr doesn't connect to any cloud account and doesn't store anything in your Keychain.

---

## Speed

Measured on one Apple Silicon Mac. Your results will depend on how many files you have.

| Test | Result |
| :--- | :--- |
| Scan the entire Mac (3.2 million files, 469 GB) | **34 seconds**, using 384 MB of memory |
| Scan `/Applications` (555,000 files, 34 GB) | **4.4 seconds**, using 103 MB of memory |
| Search 555,000 file names | **11–17 milliseconds** |

---

## For Developers

The app runs on macOS 15 or later. To build it you need Xcode 26 or later, because it uses the macOS 26 SDK for Liquid Glass and Apple Intelligence; both are used only when the Mac running Sectr supports them.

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
| `--background` | Scan slowly, at low priority, in the background. |
| `--no-clones` | Don't check for files that share space on disk. |
| `--probe-clones` | Run a quick check of how macOS reports shared files, then exit. |

> The command-line tool uses your Terminal's Full Disk Access, not Sectr's. Give Terminal access too if you want to scan private folders.

### Build the app

```bash
xcodebuild -project Sectr.xcodeproj -scheme Sectr -configuration Release -destination 'platform=macOS' build
```

There are two schemes: **Sectr** (the direct download) and **Sectr App Store** (sandboxed, scans only the folders you choose). The charts and the sky are drawn with Metal; their shaders are compiled when the app runs, so no extra Metal tools are needed.

For development, `--no-launch-scan` opens Sectr on its saved results without rescanning. This is useful for test builds, which don't have Full Disk Access. `--demo` opens an invented Mac instead of yours, with its own scan history, and scans, moves and deletes nothing.

### Retake the screenshots

```bash
scripts/capture-screenshots.sh
```

This builds Sectr, opens the demo Mac at 1280 × 800, steps through each view and saves the images to `assets/screenshots/`. The app running the script needs Accessibility and Screen Recording permission.

The animated image at the top of this page comes from `scripts/capture-hero-gif.sh`. It records a short tour of the demo Mac (records only Sectr's window, never the rest of the screen) and needs `ffmpeg`. It moves the pointer for about 20 seconds, so leave the mouse alone while it runs.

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
├── docs/                  # Design reviews and plans
├── CLAUDE.md, .claude/    # Notes and skills for AI coding assistants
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
