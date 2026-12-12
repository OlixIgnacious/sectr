# Sectr: notes for Claude

Native macOS disk analyzer. SwiftUI + AppKit + Metal app (`SectrApp/`) on top of a Swift package (`Sources/SectrCore`, tests in `Tests/SectrCoreTests`). Swift 6 strict concurrency, deployment target **macOS 15**, built with the macOS 26+ SDK (Liquid Glass, FoundationModels).

## Build, test, run

- Core tests: `swift test` (one opt-in suite needs `SECTR_E2E_TRASH=1` because it moves a real file to the Trash and back).
- App: two schemes, **Sectr** (direct, not sandboxed) and **Sectr App Store** (`APP_STORE` flag, sandboxed, security-scoped bookmarks). Always build both after changing app code:
  ```
  xcodebuild -project Sectr.xcodeproj -scheme Sectr -configuration Release -destination 'platform=macOS' \
    -derivedDataPath build/DerivedData-dev CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build
  xcodebuild ... -scheme "Sectr App Store" -configuration Debug ... build
  ```
- To see a change in the real app, use the **run-sectr** skill. It builds, launches a test copy without touching the user's scan history, and takes window screenshots.
- Release packaging: `scripts/build-mas.sh`, `scripts/notarize.sh` (need the owner's certificates; don't run unasked).

## Project file

`Sectr.xcodeproj/project.pbxproj` is hand-maintained with readable IDs: `AA00000{1,2}…` build files (target 1 = Sectr, 2 = App Store), `BB000001…` file refs, `EE000001…` groups. New app sources must be registered in **both** targets. Use the **add-source-file** skill. SectrCore files need no project edits (SwiftPM).

## Architecture to know

- `AppModel` (`SectrApp/State`) is the `@Observable @MainActor` hub. Settings live in `AppModel.Settings` (UserDefaults keys `sectr.*`); the Settings window is `Views/Settings/SettingsView.swift`.
- **No auto refresh.** `AppModel.watchesFileChanges = false`: the tree changes only on scan, rescan, Refresh This Folder, Move to Trash / Put Back (in-tree moves via `TreeRefresher.moveEdits`, no rescan) or evict. Sectr rescans the last location **once at launch** (`rescanAtLaunch`, can be turned off in Settings). There is no daily background scan any more.
- Charts: `ChartViewMode` = Orbs (`Views/Orb`, Metal), Sunburst (`Sunburst3DView`, Metal 3D), Treemap. `ChartColorMode` = By Folder / By Age / By Status (grey palettes are out). The Storage page keeps it light: the breadcrumb and a compact icon switcher for chart style; colors and size measure live in Settings. Overview first, details one click away (Dev & AI Bloat tiles, Growth Diff charts), because long scrolling lists tire people who aren't developers.
- Chart interaction (all three styles): hover previews, **single click selects** (`model.selectedRef`, ring on the item, described by `InspectorPanelView` at the top of the item panel), **double click or Open drills**, Esc clears the selection and then steps up (`model.escape()`), Cmd-Up always steps up. Don't make a single click navigate.
- Appearance: `AppModel.appearanceMode` (Auto/Light/Dark, key `sectr.appearance.mode`) sets `NSApp.appearance`; Auto follows macOS. Anything text-weight that is colored (growth, shrink, attention) must come from the adaptive tokens (`sectrAttention/Growth/Shrink/Safe/Cloud`, built with `Color.sectrAdaptive(dark:light:)` in `GlassCompat.swift`), since plain orange, teal, green and cyan fail contrast on a light window. Audit light mode with `-sectr.appearance.mode Light -SectrSkyHour 13|22` (argument-domain overrides do not touch saved settings; never click View ▸ chart style in a test copy, it saves).
- Background: `Views/Sky/SkyView.swift` (day/night sky, stars, winter snow).
- Liquid Glass: always go through `Views/Glass/GlassCompat.swift` (`sectrGlass`, `sectrGlassID`, `sectrGlassButton`, `SectrGlassContainer`), which falls back to materials on macOS 15. Glass is for controls floating over content, not for content; nearby glass shares one container.
- Type and color tokens are in the same file: `Font.sectrDisplay/Hero/ValueLarge/Title/Value/Caption` (caption is 12 pt; the system's 10 pt captions are too small) and `Color.sectrAttention/Growth/Shrink/Cloud`. Growth is orange with ▲ and a + sign, shrink is teal (not green, for red-green color blindness): never color alone. Use the tokens instead of ad-hoc sizes and colors.
- Reduce Motion: SwiftUI views read `@Environment(\.accessibilityReduceMotion)` (live); AppKit/Metal views check `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`.

## Metal conventions

- Shaders are **compiled at runtime from source strings** (`device.makeLibrary(source:)`); the Metal toolchain isn't installed, so no `.metal` files.
- `bgra8Unorm_srgb` targets with linear colors; transparent `MTKView` layers over the sky.
- Pass point size to the fragment stage in its own varying (reading `[[point_size]]` there caused tile artifacts).
- Every animated view: 60 fps only while something moves, 30 (or less) when settled, paused when the window is occluded (selector-based observer), a single still frame with Reduce Motion.
- Size things in **points**, not pixels: the owner's display is 1×, so judging density from downscaled Retina screenshots misleads.
- `NSViewRepresentable` views get rebuilt layouts on every SwiftUI update: compare a cheap signature before rebuilding GPU buffers, and never call back into SwiftUI state synchronously from `updateNSView`.

## Apple Intelligence ("What Is This?")

- `SectrApp/Intelligence`. FoundationModels is **weak-linked** (`OTHER_LDFLAGS -weak_framework FoundationModels`). Gate with `#if canImport(FoundationModels)` + `#available(macOS 26, *)`, and check `SystemLanguageModel.default.availability`.
- The model **never deletes, never states sizes, never loosens a verdict.** Verdicts are capped by Sectr's own rules (`KnownLocations`, Dev & AI Bloat tiers, `DeletionGuard`); without a rule the best it can say is "check first".
- Ground prompts in facts: `KnownLocations` notes, Spotlight/bundle metadata (`DiskMetadata`), what the size is made of (`ContentsProfile`). Ungrounded, the on-device model invents things (it called a UTM virtual machine "system logs").
- Any number a model writes must be copied from the facts: see `ScanStoryFacts.figuresAreGrounded`.
- Every feature has a no-model fallback (macOS 15, or Apple Intelligence off).
- The **apple-intelligence-feature** skill has the probe workflow.

## Safety rules (App Store relevant)

- Nothing is deleted without the Review List and the Move to Trash confirmation; `DeletionGuard` is checked when staging and again before trashing.
- `--demo` replaces this Mac with an invented one (`DemoDisk` in SectrCore, user "alex"): a temporary scan history seeded with four weeks, an invented disk capacity, `/Users/alex` treated as home, and no scanning, Trash, Ollama or CLI cleanup. Use it for anything published (README, App Store): `scripts/capture-screenshots.sh` retakes `assets/screenshots/` from it, and `scripts/capture-hero-gif.sh` records the README's hero GIF (window-only recording, about 5 MB). Never publish captures of the owner's real scan.
- The test build is ad-hoc signed and has **no Full Disk Access**. Launching it normally runs the launch rescan and **saves a limited scan into the owner's history** (`~/Library/Application Support/Sectr/snapshots.sqlite`). Launch test copies with `--no-launch-scan`. Dev-only arguments: `--no-launch-scan`, `--demo`, `-SectrDemoExplain <path>` (with `--demo`), `-SectrSkyHour <0–24>`.
- Temporary test hooks (fake data, env-var triggers) must be marked `TEMP-…` and removed before committing; grep for `TEMP-` first.

## Git

- Git flow: `main`, `develop`, `feature/*`. Commit only when asked; push or finish only when asked.
- **Never** add Claude/Anthropic attribution to commits or PRs (no Co-Authored-By, no "Generated with").
- Feature branches are stacked (`phase-2` → `dot-orb` → `liquid-glass` → `ui-refresh`): open PRs against the branch below, not `develop`, so the diff stays reviewable.
- When splitting work into several commits, make each one build on its own. The **verify-commits** skill has the procedure (hunk staging, building each commit from `git archive`, fixing history with `--force-with-lease`). Beware: `git rm` stages immediately and rides along with the next `git commit`.

## Docs

`docs/REVIEW-AND-PLAN.md` (architecture review), `docs/PHASE2-REVIEW.md`, `docs/APPLE-INTELLIGENCE-AND-LIQUID-GLASS.md` (AI + Liquid Glass plan and phases). README still describes live updates and the daily scan; update it before the next release.
