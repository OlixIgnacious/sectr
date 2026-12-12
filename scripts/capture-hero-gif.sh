#!/bin/zsh
# Records the README hero GIF (assets/screenshots/hero.gif) from the demo Mac (`--demo`): invented data, so no
# real file or user names appear. It records only Sectr's window (screencapture -l), never the rest of the screen.
#
#   scripts/capture-hero-gif.sh [--no-build]
#
# The tour: the orbs drifting, the hover card on Users, double-clicking Users to open it (a single click only
# selects), clicking the centre orb to come back,
# then switching to the 3D sunburst and hovering a wedge. It moves the real pointer for about 20 seconds,
# so leave the mouse alone while it runs.
#
# Needs: Accessibility and Screen Recording permission for the app running this script, dark mode, ffmpeg,
# and a display with room for a 1280 × 800 window. Orb positions are fixed offsets into that window:
# the demo Mac is deterministic, so they stay put unless the orb layout changes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN="$ROOT/.claude/skills/run-sectr/scripts/run.sh"
TOOLS="$ROOT/build/tools"
OUT="$ROOT/assets/screenshots/hero.gif"
MOV="$ROOT/build/hero-tour.mov"   # kept, so the GIF can be re-encoded without recording again
mkdir -p "$ROOT/build"
PLIST="$HOME/Library/Preferences/com.olixstudios.Sectr.plist"
# Read with PlistBuddy: `defaults` is redirected to another container in some shells and silently reads nothing.
saved_style=$(/usr/libexec/PlistBuddy -c "Print :sectr.chart.style" "$PLIST" 2>/dev/null || echo "Orbs")

BUILD_FLAG="--build"
[[ "${1:-}" == "--no-build" ]] && BUILD_FLAG=""

"$RUN" $BUILD_FLAG -- --demo -SectrSkyHour 22 -sectr.appearance.mode Dark -sectr.appearance.snow NO -sectr.itemList.visible NO >/dev/null
PID=$(ps -axo pid=,command= | grep "build/Sectr (test).app/Contents/MacOS" | grep -v grep | awk '{print $1}' | head -1)
ax() {   # ax LINE…: run AppleScript lines against Sectr's process
  local args=(-e "tell application \"System Events\" to tell (first process whose unix id is $PID)") line
  for line in "$@"; do args+=(-e "$line"); done
  osascript "${args[@]}" -e "end tell"
}
menu() { ax "click menu item \"$1\" of menu 1 of menu bar item \"View\" of menu bar 1" >/dev/null; sleep 1.5; }

# Put the 1280 × 800 window wholly on one screen (the one it opened on, if it fits there), centred:
# anything past a screen edge is missing from the recording.
read -r WX WY <<< "$(ax "get position of window 1" | tr -d ',')"
read -r WX WY <<< "$(osascript -l JavaScript -e "
ObjC.import('AppKit');
const s = \$.NSScreen.screens, mainH = s.objectAtIndex(0).frame.size.height, fits = [];
for (let i = 0; i < s.count; i++) {
  const f = s.objectAtIndex(i).visibleFrame, x = f.origin.x, y = mainH - f.origin.y - f.size.height;
  if (f.size.width >= 1280 && f.size.height >= 800) fits.push({x, y, w: f.size.width, h: f.size.height});
}
const here = fits.find(f => $WX >= f.x && $WX < f.x + f.w && $WY >= f.y && $WY < f.y + f.h) || fits[0];
if (!here) throw new Error('No screen has room for a 1280 x 800 window');
[Math.round(here.x + (here.w - 1280) / 2), Math.round(here.y + (here.h - 800) / 2)].join(' ')")"
ax "set frontmost to true" "set size of window 1 to {1280, 800}" "set position of window 1 to {$WX, $WY}" >/dev/null
menu "Storage"; menu "Orbs"
read -r WX WY <<< "$(ax "get position of window 1" | tr -d ',')"
at() { "$TOOLS/sectr-pointer" "$1" $((WX + $2)) $((WY + $3)); }   # at ACTION X Y, in window points

at glide 1100 700           # park the pointer inside the window, away from the orbs
sleep 2
WIN=$("$TOOLS/sectr-window" "$PID" | head -1 | awk '{print $1}')
rm -f "$MOV"               # screencapture refuses to overwrite an earlier recording
screencapture -x -v -V 19 -C -l"$WIN" "$MOV" &
REC=$!
sleep 1.8                   # the orbs drifting
at glide 882 218; sleep 2.2 # hover card on Users
at doubleclick 882 218; sleep 2.6 # open Users: a single click selects, a double click opens
at glide 760 438; sleep 1.6 # the centre orb: "Click to go back up"
at click 760 438; sleep 2.2 # back to Macintosh HD
at glideclick 1116 74; sleep 1.8   # chart style: 3D sunburst
at glide 905 330; sleep 3   # hover a wedge
wait $REC

# Crop the window shadow (screencapture -l adds it), then make the GIF: 800 wide, 12 fps, one shared palette
# of 96 colours, no dithering. About 5 MB; dithering patterns the 3D wedges and nearly doubles the size.
# To re-encode without recording again, run just this ffmpeg line.
ffmpeg -v error -y -i "$MOV" -ss 0.3 -t 18.2 \
  -vf "crop=1280:800:(iw-1280)/2:38,fps=12,scale=800:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=96:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
  "$OUT"
echo "Saved assets/screenshots/hero.gif ($(du -h "$OUT" | awk '{print $1}'))"

# Quit first, then put the chart style back: a menu click can fail silently, and View ▸ chart style saves.
kill "$PID" 2>/dev/null || true
sleep 1
/usr/libexec/PlistBuddy -c "Set :sectr.chart.style $saved_style" "$PLIST" 2>/dev/null || true
killall cfprefsd 2>/dev/null || true
