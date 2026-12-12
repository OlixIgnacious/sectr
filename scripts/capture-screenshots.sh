#!/bin/zsh
# Retakes the README screenshots in assets/screenshots/ from the demo Mac (`--demo`): invented data,
# so no real file or user names appear, and real window captures, so Metal charts and Liquid Glass render.
#
#   scripts/capture-screenshots.sh [--no-build]
#
# Needs: Accessibility and Screen Recording permission for the app running this script (it drives Sectr
# with System Events and captures with screencapture), and dark mode for the usual look.
# Leaves your chart style setting as it was.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN="$ROOT/.claude/skills/run-sectr/scripts/run.sh"
OUT="$ROOT/assets/screenshots"
WINDOW_TOOL="$ROOT/build/tools/sectr-window"
PREFS="$HOME/Library/Preferences/com.olixstudios.Sectr"
DEMO_ARGS=(--demo -SectrSkyHour 22 -sectr.appearance.mode Dark -sectr.appearance.snow NO -sectr.itemList.visible NO)
mkdir -p "$OUT"

saved_style=$(defaults read "$PREFS" sectr.chart.style 2>/dev/null || echo "Orbs")

launch() {   # launch [extra args…]: start the demo Mac at 1280 × 800
  "$RUN" ${BUILD_FLAG:-} -- "${DEMO_ARGS[@]}" "$@" >/dev/null
  BUILD_FLAG=""
  PID=$(ps -axo pid=,command= | grep "build/Sectr (test).app/Contents/MacOS" | grep -v grep | awk '{print $1}' | head -1)
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID)" \
            -e "set frontmost to true" -e "set size of window 1 to {1280, 800}" -e "end tell" >/dev/null
  sleep 2
}

menu() {     # menu "Item": choose it from the View menu
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to click menu item \"$1\" of menu 1 of menu bar item \"View\" of menu bar 1" >/dev/null
  sleep 2.5
}

shot() {     # shot NAME: capture the main window
  local win=$("$WINDOW_TOOL" "$PID" | head -1 | awk '{print $1}')
  screencapture -x -o -l"$win" "$OUT/$1.png"
  echo "Saved assets/screenshots/$1.png"
}

BUILD_FLAG="--build"
[[ "${1:-}" == "--no-build" ]] && BUILD_FLAG=""

launch
menu "Storage"; menu "Orbs";     shot storage-orbs
menu "Sunburst";                 shot storage-sunburst
menu "Treemap";                  shot storage-treemap
menu "Dev & AI Bloat";           shot dev-bloat
menu "Growth Diff";              shot growth-diff

# The menu bar helper: click Sectr's menu bar item with the pointer (an accessibility click doesn't open
# its window) and capture the window that appears.
item=$(osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to get {position, size} of menu bar item 1 of menu bar 2" | tr -d ',')
read -r ix iy iw ih <<< "$item"
"$ROOT/build/tools/sectr-pointer" click $((ix + iw / 2)) $((iy + ih / 2))
sleep 2
popover=$("$WINDOW_TOOL" "$PID" all | awk '$2 < 600 && $3 > 200 {print $1; exit}')
if [[ -n "$popover" ]]; then
  screencapture -x -o -l"$popover" "$OUT/menubar-popover.png" && echo "Saved assets/screenshots/menubar-popover.png"
else
  echo "Couldn't find the menu bar window; menubar-popover.png not updated." >&2
fi
osascript -e 'tell application "System Events" to key code 53' >/dev/null   # close it

# What Is This? on the demo's Ollama models, in the Orbs view.
launch -SectrDemoExplain /Users/alex/.ollama/models
menu "Orbs"
sleep 6                                  # let the explanation finish
# Click empty chart space (bottom middle of the window) so keyboard focus isn't left on the search field,
# which would draw a focus ring in the capture.
read -r _ _ _ WX WY <<< "$("$WINDOW_TOOL" "$PID" | head -1)"
"$ROOT/build/tools/sectr-pointer" click $((WX + 640)) $((WY + 740))
sleep 1
shot what-is-this

# Restore the chart style the demo run changed, and quit the demo.
menu "$saved_style" || true
kill "$PID" 2>/dev/null || true
echo "Done. Chart style restored to $saved_style."
