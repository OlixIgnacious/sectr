---
name: run-sectr
description: Build Sectr, launch a safe test copy, screenshot its window and drive its UI (menus, toolbar, pickers, hover, clicks). Use whenever a change to the app's UI or behavior should be seen in the real app, not just compiled.
---

# Run and look at Sectr

The test copy is ad-hoc signed, so it has **no Full Disk Access**. If it runs its launch rescan, a *limited* scan is saved into the owner's history (`~/Library/Application Support/Sectr/snapshots.sqlite`), and the regular app opens on it and Growth Diff compares against it. So `run.sh` always launches with `--no-launch-scan` unless you pass `--scan`. Never press Rescan in the test copy unless the owner asked for it.

## Launch and capture

```
.claude/skills/run-sectr/scripts/run.sh --build --shot storage          # build, launch, screenshot
.claude/skills/run-sectr/scripts/run.sh --shot noon -- -SectrSkyHour 12  # relaunch with app arguments
.claude/skills/run-sectr/scripts/shot.sh after-click                    # capture again, no relaunch
```

- Screens go to `build/screens/NAME.png` (full size) and `NAME-small.png` (1000 px). Read the small one first, then crop the full one with `sips -c H W --cropOffset Y X` for detail.
- `run.sh` prints `PID`, `WINDOW` and `ORIGIN=x,y`. The window may be on a second display; always add the origin to window-relative points.
- The owner's display is 1×: judge dot density and spacing at 1:1 crops, not downscaled images.
- Dev-only app arguments: `--no-launch-scan`, `-SectrSkyHour <0–24>`, and `--demo`, which shows the invented demo Mac and never touches this one; add `-SectrDemoExplain /Users/alex/…` to open What Is This? on launch. Use `--demo` for any screenshot that will be shared: captures of a normal launch show the owner's real files.
- README screenshots: `scripts/capture-screenshots.sh` (demo Mac, 1280 × 800, every view, the menu bar window).
- README hero GIF: `scripts/capture-hero-gif.sh`. Record with `screencapture -v -l<window id>` (only Sectr's window), never `-R`: on a multi-display Mac a region can pick up other apps' windows. Keep the whole window on one screen, or the part past the edge is missing from the recording.

## The test copy shares the owner's preferences

The test copy has the same bundle ID as the real app, so it reads and writes `~/Library/Preferences/com.olixstudios.Sectr.plist`. Things that persist and bite later: the chart style (any View ▸ Orbs/Sunburst/Treemap click), the Settings window's tab and frame, `sectr.hoverHintsSeen` (hover hints stop showing at 30), `sectr.fdaBannerDismissed` (a stray click on the banner), `sectr.intro.seen`.

- **Prefer argument overrides**, which are volatile and never saved: `-sectr.chart.style Orbs|Sunburst|Treemap`, `-sectr.chart.colorMode "By Age"|"By Status"`, `-sectr.appearance.mode Light|Dark|Auto`, `-sectr.itemList.visible YES`, `-sectr.intro.seen NO` (forces the first-run card), `-SectrSkyHour 13`.
- **Look at and restore the file with PlistBuddy**; the `defaults` command in this shell is redirected to a container path and fails. `plutil -p ~/Library/Preferences/com.olixstudios.Sectr.plist | grep "sectr\.\|Settings"`, then `/usr/libexec/PlistBuddy -c "Set :sectr.hoverHintsSeen 0" "$P"` (or `Delete :key`), then `killall cfprefsd`. Do this at the end of every session that drove the UI.
- **Kill only your own PID** (`kill $PID`). Never `pkill -f "Sectr.app"`: it can take down the owner's running app.

## Window geometry and capturing other windows

- The window is not always 1280 × 800: it reopens at its saved size. `build/tools/sectr-window PID` prints one line per window (`id width height x y`; the main window first, the Settings window second). Convert a point read off a `-small.png` (1000 px wide) to a global point with `x = originX + smallX * width / 1000`, `y = originY + smallY * width / 1000`.
- `shot.sh` captures the main window only, sheets included. For the Settings window use `screencapture -x -o -l<id>` with its id from `sectr-window`. Popovers and menus are separate windows that `-l` of the main window doesn't include; for a *private* look use `screencapture -x -R<x>,<y>,<w>,<h>` over the window (never publish a region capture).
- Sheets and the Help menu are reachable with accessibility (`click menu item "Keyboard Shortcuts" of menu 1 of menu bar item "Help" of menu bar 1`); dismiss a sheet with `key code 53` (Esc) or `key code 36` (Return for the default button).
- **The window can be missing until the app is in front.** A freshly launched test copy sometimes has no window (`sectr-window` prints nothing, System Events counts 0) until `set frontmost to true` is sent; the capture scripts now send it and wait for the window. Never click "Minimize" by index in the Window menu to test this (item 1 is Minimize).
- `screencapture -v` refuses to overwrite an existing file: remove the old recording first (`capture-hero-gif.sh` does).
- Animations: capture a mid-animation frame by sleeping ~0.4 s after the trigger, then a settled one after ~2.5 s.

## Light and layout audit

For any visual change, capture Storage (all three chart styles), Growth Diff and Dev & AI Bloat in **Dark at 22**, **Light at 13** and **Light at 22** (`-sectr.appearance.mode Light -SectrSkyHour 13`), plus the Settings window and any sheet. Look for text that is white on a pale tint, orange/teal/green text with weak contrast on white (use the adaptive `sectr*` tokens), and pale Metal dots on a light sky. Also capture at the minimum window size (`set size of window 1 to {940, 652}`) and at 1280 × 800: nothing may hide under the bottom dock.

## Drive the UI

Accessibility via System Events works for menus, toolbar buttons and segmented pickers:

```
osascript -e 'tell application "System Events" to tell (first process whose unix id is PID) to click menu item "Growth Diff" of menu 1 of menu bar item "View" of menu bar 1'
osascript -e 'tell application "System Events" to tell (first process whose unix id is PID) to click (first button of toolbar 1 of window 1 whose description is "Review List")'
osascript -e 'tell application "System Events" to tell (first process whose unix id is PID) to keystroke "," using command down'   # Settings
```

- The View menu has the sections (⌘1…) and chart styles (⌥⌘1…). It's the reliable way to switch.
- To find an element, dump `entire contents of window 1` and grep (`tr ',' '\n' | grep -i name`).
- Accessibility **can't** change a sidebar list selection, and SwiftUI buttons inside grids often aren't exposed. Click them with the pointer helper instead.

Pointer events (global points = window origin + window-relative points):

```
build/tools/sectr-pointer move  X Y    # hover: orb cards, sunburst lift, tooltips
build/tools/sectr-pointer click X Y
build/tools/sectr-pointer doubleclick X Y   # a real double click: the first click selects, the second opens a folder
build/tools/sectr-pointer glide X Y    # eased 0.7 s move from where the pointer is, for recordings
build/tools/sectr-pointer glideclick X Y
```

- A *real* double click needs `doubleclick` (it sends click counts 1 and 2); two `click`s are two single clicks, and in Sectr a single click only selects.
- Make the app frontmost first (`set frontmost of (first process whose unix id is PID) to true`), and close the Settings window if open. A click on an inactive window only activates it, so click again.
- Synthetic right-clicks don't open `NSMenu`s (orb and sunburst context menus). To test a menu action, add a temporary `TEMP-…` launch hook that calls the same model method, and remove it afterwards.
- Move the pointer away when done (`move` to a bottom corner) so hover state doesn't linger in later shots.

## Logs and data

- App logs: `/usr/bin/log show --last 10m --predicate 'subsystem == "com.olixstudios.Sectr"'` (zsh has a `log` builtin, so use the full path). Info-level lines aren't kept long; capture with `log stream` while reproducing.
- `NSLog` from the test copy may not show up. For quick debugging, write lines to a file in the scratchpad, then remove the code.
- Scan history: `sqlite3 -readonly "$HOME/Library/Application Support/Sectr/snapshots.sqlite" "SELECT id, datetime(timestamp,'unixepoch','localtime'), fda_granted FROM scans ORDER BY timestamp DESC LIMIT 5"`.
- CPU check: compare `ps -o time= -p PID` before and after `sleep 10`.
