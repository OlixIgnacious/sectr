---
name: verify-commits
description: Commit Sectr work as several focused commits that each build, check a series of commits before pushing, fix pushed history safely, and open PRs on the stacked feature branches. Use when the owner asks to commit, push, fix history or create a PR.
---

# Commits that each build

The owner asks for commits explicitly ("commit it", "commit both"). Never commit, push, force-push or open a PR without being asked. **Never** add Claude or Anthropic attribution to commit messages or PR descriptions (no Co-Authored-By, no "Generated with").

## Splitting work into commits

1. Group by feature: whole files where possible (`git add path…`).
2. When one file carries two features, stage only some hunks without `-i`:
   ```
   git diff FILE > /tmp/f.diff
   # edit: keep the wanted hunks; shift later hunks' "+start" by the lines dropped before them
   git apply --cached --check /tmp/f.diff && git apply --cached /tmp/f.diff
   ```
3. Check what's staged (`git diff --cached --stat`) before every commit. `git rm` stages a deletion **immediately**, so it rides along with the next `git commit`, even one meant for other files. Stage deletions together with the project-file edit and code that stop using the file.
4. Build the staged state on its own before committing:
   ```
   D=$(mktemp -d) && git checkout-index -a --prefix=$D/ && (cd $D && xcodebuild -project Sectr.xcodeproj -scheme Sectr \
     -configuration Debug -destination 'platform=macOS' -derivedDataPath $D/dd CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
     DEVELOPMENT_TEAM= build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)")
   ```
5. Before pushing a series, build every commit from a clean export:
   ```
   .claude/skills/verify-commits/scripts/build-commits.sh origin/feature/X..HEAD        # add --test to run swift test too
   ```
6. Before committing, grep for leftovers: `grep -rn "TEMP-" SectrApp Sources` must find nothing.

Message style: an imperative subject (~60 characters); a body of short dash lines saying what changed and why, in plain words.

## Fixing a commit that doesn't build after it was pushed

Only when the owner asks. Rebuild the series on a temporary branch, check that the result is identical, then force-push with a lease:

```
git fetch origin
git checkout -b fixed BASE
git checkout BAD -- <only the files that belong in it> && git commit -C BAD   # keeps message and author
git cherry-pick NEXT…                                                        # and amend where the moved change belongs
git diff OLD_TIP fixed                                                       # must print nothing
.claude/skills/verify-commits/scripts/build-commits.sh BASE..fixed
git push --force-with-lease=feature/X:OLD_TIP_SHA origin fixed:feature/X
git checkout feature/X && git reset --hard fixed && git branch -D fixed
```

## Branches and PRs

- Git flow: `main`, `develop`, `feature/*`. Branch from the work it builds on; push new branches with `-u`.
- The feature branches are **stacked**: `feature/phase-2-snapshot-swap` (PR #1 → develop), then `feature/dot-orb`, `feature/liquid-glass`, `feature/ui-refresh` (PR #2 → liquid-glass). Check with `git merge-base --is-ancestor origin/<below> HEAD`.
- Open a PR against the branch directly below, not `develop`, so it shows only its own commits. Say so in the first line of the description. Use `gh pr create --base … --head … --body-file -`.
- PR description: what changes (grouped by area, in plain words), how it was tested (tests, both schemes, each commit builds, what was checked in the running app), and what wasn't tested yet.
- Commits made by the owner may appear on the branch between turns: read `git log` before committing or rewriting, and never drop them.
