#!/bin/zsh
# build-commits.sh <rev-range|commit...> [--test]
#
# Builds each commit on its own, from a clean `git archive` export (no working-tree leftovers),
# so a series of commits can be checked before pushing. Builds the Sectr scheme; with --test it
# also runs `swift test` in each export.
#
#   build-commits.sh develop..HEAD
#   build-commits.sh 5e5da49..HEAD --test
#   build-commits.sh abc1234 def5678
set -uo pipefail
ROOT="$(git rev-parse --show-toplevel)"
WORK="${TMPDIR:-/tmp}/sectr-commit-builds"
TEST=0
REVS=()
for a in "$@"; do
  [[ "$a" == "--test" ]] && TEST=1 || REVS+=("$a")
done
(( ${#REVS[@]} )) || { echo "usage: build-commits.sh <range|commits…> [--test]" >&2; exit 2; }

if (( ${#REVS[@]} == 1 )) && [[ "${REVS[1]}" == *..* ]]; then
  COMMITS=(${(f)"$(git -C "$ROOT" rev-list --reverse "${REVS[1]}")"})
else
  COMMITS=("${REVS[@]}")
fi

FAILED=0
mkdir -p "$WORK"
for c in "${COMMITS[@]}"; do
  short=$(git -C "$ROOT" rev-parse --short "$c")
  dir="$WORK/$short"
  rm -rf "$dir"; mkdir -p "$dir"
  git -C "$ROOT" archive "$c" | tar -x -C "$dir"
  result=$(cd "$dir" && xcodebuild -project Sectr.xcodeproj -scheme Sectr -configuration Debug -destination 'platform=macOS' \
    -derivedDataPath "$WORK/DerivedData" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build 2>&1)
  if grep -q "BUILD SUCCEEDED" <<< "$result"; then st="builds"; else st="FAILS"; FAILED=1; fi
  if (( TEST )) && [[ "$st" == builds ]]; then
    if (cd "$dir" && swift test 2>&1 | grep -q "✘"); then st="$st, tests FAIL"; FAILED=1; else st="$st, tests pass"; fi
  fi
  echo "$short $st  $(git -C "$ROOT" log -1 --format=%s "$c")"
  [[ "$st" == FAILS* ]] && grep -E "error:" <<< "$result" | sort -u | head -5
  rm -rf "$dir"
done
exit $FAILED
