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

- Make the app frontmost first (`set frontmost of (first process whose unix id is PID) to true`), and close the Settings window if open. A click on an inactive window only activates it, so click again.
- Synthetic right-clicks don't open `NSMenu`s (orb and sunburst context menus). To test a menu action, add a temporary `TEMP-…` launch hook that calls the same model method, and remove it afterwards.
- Move the pointer away when done (`move` to a bottom corner) so hover state doesn't linger in later shots.

## Logs and data

- App logs: `/usr/bin/log show --last 10m --predicate 'subsystem == "com.olixstudios.Sectr"'` (zsh has a `log` builtin, so use the full path). Info-level lines aren't kept long; capture with `log stream` while reproducing.
- `NSLog` from the test copy may not show up. For quick debugging, write lines to a file in the scratchpad, then remove the code.
- Scan history: `sqlite3 -readonly "$HOME/Library/Application Support/Sectr/snapshots.sqlite" "SELECT id, datetime(timestamp,'unixepoch','localtime'), fda_granted FROM scans ORDER BY timestamp DESC LIMIT 5"`.
- CPU check: compare `ps -o time= -p PID` before and after `sleep 10`.
