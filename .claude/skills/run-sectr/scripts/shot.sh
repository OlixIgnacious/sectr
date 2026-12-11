#!/bin/zsh
# shot.sh NAME: capture the running test copy's main window to build/screens/NAME.png (+ NAME-small.png).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
PID=$(ps -axo pid=,command= | grep "build/Sectr (test).app/Contents/MacOS" | grep -v grep | awk '{print $1}' | head -1)
[[ -n "$PID" ]] || { echo "The test copy isn't running: use run.sh first." >&2; exit 1; }
WIN=$("$ROOT/build/tools/sectr-window" "$PID" | head -1 | awk '{print $1}')
mkdir -p "$ROOT/build/screens"
screencapture -x -o -l"$WIN" "$ROOT/build/screens/$1.png"
sips -Z 1000 "$ROOT/build/screens/$1.png" --out "$ROOT/build/screens/$1-small.png" >/dev/null
echo "Saved build/screens/$1.png"
