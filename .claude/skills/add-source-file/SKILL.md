---
name: add-source-file
description: Register a new Swift file under SectrApp/ in the hand-maintained Sectr.xcodeproj, in both the Sectr and Sectr App Store targets. Use right after creating any app source file (views, renderers, models); SectrCore files need nothing.
---

# Add an app source file to the Xcode project

`Sectr.xcodeproj/project.pbxproj` is edited by hand with readable IDs, and Xcode isn't used to add files. A file that exists on disk but isn't registered silently doesn't compile, and one registered in only one target breaks the other build.

1. Create the file under `SectrApp/…` (for example `SectrApp/Views/Settings/SettingsView.swift`).
2. Register it:
   ```
   python3 .claude/skills/add-source-file/scripts/add_to_xcodeproj.py SectrApp/Views/Settings/SettingsView.swift
   ```
   - It picks the next free IDs: `BB000001…` file ref, `AA000001…`/`AA000002…` build files for the two targets, and `EE000001…` for any new folder group.
   - It adds the file to its folder's group, creating the group under the parent folder if needed, and to both Sources build phases.
   - `--dry-run` shows the IDs without writing.
3. Build **both** schemes (`Sectr`, `Sectr App Store`); see CLAUDE.md for the commands.

Notes
- A file name with a `+` (for example `AppModel+Apps.swift`) must be quoted in the file reference (`path = "AppModel+Apps.swift";`): the script writes it bare and Xcode then can't read the project ("Unable to read project"). Fix that line by hand after running it.
- Files in `Sources/SectrCore` or `Tests/` are SwiftPM targets: don't add them here.
- The script refuses a file name that's already registered, and folders whose name matches more than one group. Edit by hand in those cases, following the same ID scheme, and keep IDs unique.
- To remove a file: delete every line mentioning it (`grep -n Name.swift Sectr.xcodeproj/project.pbxproj`, six lines: two build files, one file ref, one group child, two Sources entries) and `git rm` the file. **Commit that together** with the code that stops using it, so every commit builds (see verify-commits).
