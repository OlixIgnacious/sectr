#!/bin/zsh
# Build (optional), install and launch a test copy of Sectr, then screenshot its main window.
#
#   run.sh [--build] [--scan] [--shot NAME] [-- extra app arguments]
#
#   --build      build the Release "Sectr" scheme first (ad-hoc signed)
#   --scan       allow the launch rescan (off by default: the test copy has no Full Disk Access,
#                and its limited scan would be saved into the owner's scan history)
#   --shot NAME  after launch, capture the main window to build/screens/NAME.png (+ NAME-small.png)
#   -- ...       passed to the app, e.g. -- -SectrSkyHour 12
#
# Prints PID, window id and window origin. Helpers land in build/tools/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
SKILL="$(cd "$(dirname "$0")" && pwd)"
TOOLS="$ROOT/build/tools"
APP="$ROOT/build/Sectr (test).app"
DERIVED="$ROOT/build/DerivedData-dev"
mkdir -p "$TOOLS" "$ROOT/build/screens"

BUILD=0; SCAN=0; SHOT=""; EXTRA=()
while (( $# )); do
  case "$1" in
    --build) BUILD=1 ;;
    --scan) SCAN=1 ;;
    --shot) SHOT="$2"; shift ;;
    --) shift; EXTRA=("$@"); break ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

# Helpers, compiled once (and again when their source changes).
for tool in window pointer; do
  if [[ ! -x "$TOOLS/sectr-$tool" || "$SKILL/$tool.swift" -nt "$TOOLS/sectr-$tool" ]]; then
    swiftc -O "$SKILL/$tool.swift" -o "$TOOLS/sectr-$tool"
  fi
done

if (( BUILD )); then
  xcodebuild -project "$ROOT/Sectr.xcodeproj" -scheme Sectr -configuration Release -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build 2>&1 \
    | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | sort -u
fi

# Quit earlier test copies. Match with grep, not pgrep: the brackets in the path are regex characters.
for pid in $(ps -axo pid=,command= | grep "build/Sectr (" | grep "/Contents/MacOS/" | grep -v grep | awk '{print $1}'); do
  kill "$pid" 2>/dev/null || true
done
sleep 1

rm -rf "$APP"
ditto "$DERIVED/Build/Products/Release/Sectr.app" "$APP"
ARGS=()
(( SCAN )) || ARGS+=(--no-launch-scan)
ARGS+=("${EXTRA[@]}")
open "$APP" --args "${ARGS[@]}"
sleep 4

PID=$(ps -axo pid=,command= | grep "build/Sectr (test).app/Contents/MacOS" | grep -v grep | awk '{print $1}' | head -1)
read -r WIN W H X Y <<< "$("$TOOLS/sectr-window" "$PID" | head -1)"
echo "PID=$PID WINDOW=$WIN SIZE=${W}x${H} ORIGIN=$X,$Y"

if [[ -n "$SHOT" ]]; then
  screencapture -x -o -l"$WIN" "$ROOT/build/screens/$SHOT.png"
  sips -Z 1000 "$ROOT/build/screens/$SHOT.png" --out "$ROOT/build/screens/$SHOT-small.png" >/dev/null
  echo "Saved build/screens/$SHOT.png"
fi
