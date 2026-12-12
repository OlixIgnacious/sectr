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

## Work that was already in the tree

At the start of a session note `git status`: files modified or untracked before you began (a release workflow, scripts, a half-written feature) are the owner's work in progress. Leave them out of your commits and say so; never `git add -A`. Name them in the summary.

## Staging part of a file when hunks interleave

`git apply --cached` with an edited diff is fragile when a file carries several features. Instead build the intermediate content yourself and put it in the index:

```
python3 - <<'PY'
import subprocess
p='path/to/File.swift'
head=subprocess.run(['git','show','HEAD:'+p],capture_output=True,text=True).stdout
new=head.replace('old text','new text')            # only the change that belongs in this commit
sha=subprocess.run(['git','hash-object','-w','--stdin'],input=new,capture_output=True,text=True).stdout.strip()
subprocess.run(['git','update-index','--cacheinfo',f'100644,{sha},{p}'],check=True)
PY
```

The working tree keeps the full file, so the next `git add` stages the rest. Build the staged state from `git checkout-index -a --prefix=$D/` as above. When two features live in the same big shared files (this repo's `MainWorkspaceView`, `AppModel`), make fewer, coarser commits that each build and say so in the summary, instead of risking broken intermediates.

## Getting work to `develop` and `main`

Only when the owner asks, and ask which route if it isn't clear (the flow is feature → `develop` → `main`). Use throwaway worktrees so a dirty working tree is never disturbed:

```
git fetch origin
git worktree add $SCRATCH/wt-develop develop && cd $SCRATCH/wt-develop
git merge --ff-only origin/develop && git merge --no-ff feature/X -m "Merge branch 'feature/X' into develop"
git diff feature/X HEAD            # must print nothing when the feature was based on develop
git push origin develop
# then the same in a worktree on main: merge --no-ff develop, push
git worktree remove --force $SCRATCH/wt-develop
```

Pushes to `develop` and `main` run only the Build workflow; releases fire on `v*` tags, so never create a tag unasked. Afterwards watch `gh run list` and report the result; local `develop`/`main` stay behind until the owner pulls.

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
