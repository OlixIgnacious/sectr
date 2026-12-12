# Sectr UI polish plan

Source: report of a read-only planner subagent (2026-12-11), written against `docs/UI-REVIEW-FIRST-TIME-USER.md` and the code at HEAD (2642857). Status: approved with the owner's decisions below (2026-12-11). Phases 1 to 5 built (2026-12-11/12). Open items: arrow-key selection and a VoiceOver item list for treemap and sunburst, stable folder colors, chart zoom and selection-ring draw animations, Light audit of the menu-bar window and the explain card. Paths are relative to `SectrApp/`. `MWV` means `Views/MainWindow/MainWorkspaceView.swift`.

## A. Verification of the 15 review claims

| # | Claim | Verdict | Evidence |
|---|---|---|---|
| 1 | One click drills with no warning, the breadcrumb lags, Back is hard | CONFIRMED, one detail wrong | Treemap `TreemapCanvasView.swift:96` drills a folder on a single tap. Orbs and sunburst also open on a single click (hint text in `OrbExplorerView.swift:227`, `Sunburst3DView.swift:144`). Esc steps up in both Metal views (`OrbExplorerView.swift:830`, `Sunburst3DView.swift:585`). The treemap has no Esc handler. The breadcrumb shows the last 3 levels and puts earlier ones in a "…" Menu (`MWV:468-490`), so "the … does nothing" is WRONG. There is no Cmd-Up. |
| 2 | No selection, no inspector, no context menu, no "What is this?" | PARTLY | Right-click menus exist everywhere. The treemap menu (`TreemapCanvasView.swift:105`) has Zoom In, Add to Review List and Reveal in Finder, but no What Is This? and no Copy Path. Orb and sunburst menus include What Is This? (`OrbExplorerView.swift:838`, `Sunburst3DView.swift:594`). List rows have hover buttons plus a menu (`SidebarListView.swift:151,177`). Discoverability is the real problem, and the treemap lacks What Is This?. `selectedRef` exists but nothing renders it as an inspector. |
| 3 | By Age and By Status are meaningless, no legend | CONFIRMED | `ChartLayout.swift:536-557`. Age is hue 0.50-0.56 only, so everything is blue. Status falls back to `Color(white:)` grey for any normal item. No legend anywhere. Colors are in Settings only (`SettingsView.swift:67`). |
| 4 | Controls hidden, search appears broken, icons unlabeled | PARTLY | Search results show in the 340 pt item panel (`MWV:197-205`), hidden by default (`@AppStorage("sectr.itemList.visible") = false`, line 15). Typing shows nothing until the list is toggled: CONFIRMED. The style picker has accessibility labels and help tags (`MWV:417-426`) but is icon-only. The two toolbar buttons have different symbols (`tray.full`, `list.bullet`) and a count in the label, but toolbar items show icons only. |
| 5 | Review List is an overlay popover, empty state invisible | PARTLY / likely stale | It is a docked glass panel in the bottom dock (`MWV:285-292,386-392`). It has an empty-state text (`ReviewListDrawerView.swift:37`), and Move to Trash is `.borderedProminent` red. Remaining: staging auto-expands the panel (`AppModel.swift:683`), the panel sits over content, the empty text points at right-click only. Treemap re-layout when it opens is plausible (bottom safeAreaInset). |
| 6 | Overlays collide | PARTLY | The dock is a `safeAreaInset`, so ScrollViews are inset. The 340 pt item panel is a floating overlay with `.padding(.bottom, 64)` (`MWV:241`), a magic number that can collide with a tall dock. The treemap hover chip is fixed at the bottom-left (lines 64-78), not cursor-anchored, and covers parent headers. Sunburst tooltip distance: UNVERIFIABLE without a live run. |
| 7 | Text too small, low contrast | CONFIRMED | `sectrCaption` is 11 pt. The treemap draws 10 pt headers and 11 pt tile text (`TreemapCanvasView.swift:183,200`). Sidebar badge and status pill use caption. Many `.secondary` / `.tertiary` styles sit on the sky. |
| 8 | Dev "reclaimable" overstates | WRONG now (already done) | The hero now leads with the safe amount. The sidebar badge still uses `totalReclaimableBloatBytes` (`MWV:~155`): check its meaning (task 1.6). |
| 9 | Disk used vs scanned, Growth headline vs chart | CONFIRMED | `scanDetails` (`MWV:849`) has no reconciliation row. It lists purgeable and snapshots but never "used on disk minus scanned". The disk popover shows Used only. |
| 10 | Growth rows redundant | WRONG now (already done) | Parents are collapsed. Names without paths: UNVERIFIABLE. |
| 11 | No light appearance, sky stuck at night | PARTLY WRONG | Nothing forces dark: no `preferredColorScheme`, `.darkAqua` only in the screenshot runner (`SectrApp.swift:146+`). `SkyLook` has a full light set (`SkyView.swift:62-69`) and `isDark` reads `effectiveAppearance`, so the app follows macOS. At `-SectrSkyHour 13` in dark appearance you get `darkDay` (deep navy, no stars) plus snow in December: not night, but it reads as night. Missing: an in-app Light/Dark/Auto setting and an audit of the light theme. |
| 12 | Treemap noise, dotted tiles, unstable colors | PARTLY | Header-only containers with a 0.28 fill and 1 pt stroke are noisy (`TreemapCanvasView.swift:175-192`). Folder colors depend on `angleFraction`, so they change with zoom: CONFIRMED in `ChartPalette.color`. "Dotted/hatched" not found in code: UNVERIFIABLE (probably virtual/"Other" fills). |
| 13 | Settings window quirks | UNVERIFIED | Appearance has Chart and Background sections in a grouped Form. Check window height at runtime. |
| 14 | No onboarding | PARTLY | `AccessExplainerSheet` (`MWV:921`) is a Full Disk Access explainer shown once. No feature tour. Help menu is the system default (no `CommandGroup(replacing: .help)` in `SectrApp.swift`). |
| 15 | Keyboard and VoiceOver weak | PARTLY | Menu shortcuts exist: Cmd-1..n sections, Cmd-Opt-1..3 chart style, Cmd-R, Cmd-Shift-Delete (`SectrApp.swift:34-73`). Orbs and sunburst have a single container label ("name, size"), the treemap has none. No chart exposes its items to VoiceOver. Esc exists in orbs and sunburst only. |

## B. Plan

Global rules for every task:
- Liquid Glass only through `GlassCompat` (`sectrGlass`, `sectrGlassID`, `sectrGlassButton`, `SectrGlassContainer`).
- New files under `SectrApp/` are registered in both targets with the add-source-file skill. SectrCore files need nothing.
- Metal views: 60 fps only while moving, 30 or less when settled, paused when occluded, one still frame with Reduce Motion.
- A model never states a size and never loosens a verdict; keep the no-model fallback.
- Nothing is deleted without the Review List and its confirmation.
- Verify with the run-sectr skill using `--demo --no-launch-scan` only; grep for `TEMP-` before finishing.

### Phase 1: quick wins, no new architecture (S each, about 2-3 days)
- **1.1 Search results appear on their own.** In `MWV`, make `showsItemPanel` true when `searchQuery` is non-empty OR the stored toggle is on. Clear the search or Esc restores the previous state. Add a result-count caption.
- **1.2 Esc and Cmd-Up everywhere.** Add `.onExitCommand { model.stepUp() }` and an "Enclosing Folder" menu item with Cmd-Up in `SectrApp.swift` (disabled at root). Make the treemap container focusable. Cmd-[ and Cmd-] cycle chart style.
- **1.3 Treemap menu parity.** Add What Is This? and Copy Path at `TreemapCanvasView.swift:105`; wire an `onExplain` closure from `MWV:587`.
- **1.4 Review List polish.** Do not auto-expand on stage; pulse the capsule (Reduce Motion: instant color change) and show a toast "Added to Review List". Empty state: "Nothing staged. Add items from the chart or Dev & AI Bloat. Nothing is moved until you confirm." Keep the red prominent Move to Trash, disabled when empty.
- **1.5 Text floor.** See section D. Raise treemap draw sizes to 11/12 pt; give the hover chip a solid plate.
- **1.6 Label audit.** Verify the sidebar badge text matches "safe to clear" semantics. Add `accessibilityLabel` to the treemap canvas ("Treemap of X, N items") and the toolbar buttons.
- Verify: captures of Storage in all three styles plus Review List empty and staged states.

### Phase 2: color modes, legend, stable colors (M)
Details in section D. New SectrCore file `Sources/SectrCore/Charts/ChartColoring.swift` with pure functions (`AgeBucket`, `StatusCategory`) so they can be unit tested (the current `ChartPalette` is app-side and untestable). `ChartLayout.swift` and the Metal renderers call the core functions. New `Views/MainWindow/ChartLegendView.swift` (register in both targets).
- Tests: `ChartColoringTests` for bucket boundaries (7 d, 30 d, 180 d, 1 y, 3 y), status precedence, stable folder colors (same path, same color at any zoom).

### Phase 3: Storage interaction model and inspector (L; details in section C)
- New `Views/MainWindow/InspectorPanelView.swift` and a small selection extension in `State/AppModel+Selection.swift`.
- Modify the three chart views to separate select from drill; `MWV` hosts the inspector.
- Tests: SectrCore tests for any new pure summary function (path, size, last used, verdict); keep the core change minimal.

### Phase 4: numbers and trust copy (S/M)
- Reconcile row in Scan details and the disk popover (`MWV:849`, `MWV:690`): "Used on disk 385.8 GB, scanned 318.5 GB, 67.3 GB not scanned", with "may include" wording (purgeable space, local snapshots, system volumes, folders skipped without Full Disk Access; show only what applies). Compute `notScanned = max(0, cap.usedBytes - tree.totalBytes)` in a SectrCore helper `ScanReconciliation`, with tests. Never claim a cause as fact.
- Growth: put the range on the headline ("+11.2 GB since 3 Nov") and on the chart axis ("Total size, 28 days"). One line under the chart: "The chart shows total size (up 40 GB); the headline counts only the folders you are viewing." Check `SnapshotDiffView.swift` for which scope each uses before writing it, and make both share one scope if possible.

### Phase 5: appearance, onboarding, Help, motion (M/L)
Details in section D.

## C. Storage page: interaction model (recommendation)

**One model for orbs, sunburst and treemap: hover previews, single click selects, double click or Return drills, Esc or Cmd-Up goes up.**

- **Hover:** highlight the item and show the existing hover card, anchored near the cursor. Preview only.
- **Single click:** select. Selection ring (2 pt, white at 0.95 alpha, plus a glyph for those who need more than color); `model.selectedRef` is set; the inspector updates. Zoom does not change.
- **Double click, Return, or the inspector's "Open" button:** drill into the folder. Click on empty chart space or Esc once clears the selection; Esc with nothing selected steps up.
- **Back:** breadcrumb Back chevron, Esc, Cmd-Up, and in orbs the center orb (kept). The breadcrumb keeps its last three levels and the "…" menu. Add the full path as a tooltip on the breadcrumb pill and a Copy Path item. Animate the zoom (the treemap already has a reveal spring at `TreemapCanvasView.swift:134`; Reduce Motion gives a 0.15 s cross-fade).
- **Arrow keys:** move the selection to the next sibling by size order (same order as the list). Left goes to the parent, Right to the first child. This is also the keyboard and VoiceOver path.
- **Inspector:** a docked right column that replaces the floating 340 pt item panel. Top part: name, full path (middle-truncated, selectable), size and percent of parent, last used and modified, kind badge (cloud-only, compressed, protected), the grounded "What is this?" (an `ExplainPanel` body embedded inline), and buttons: Reveal in Finder, Add to Review List (prominent), Open (folders). Below it, the existing item list for the current folder as a compact scroll list. List click and chart click select the same `selectedRef`. With nothing selected, the top shows the current folder's summary plus the hint "Click an item to inspect it. Double-click to open." A toolbar toggle (the existing list button) hides the inspector; its state persists.
- **Why a docked column:** the floating panels collide with the dock and the chart hover (problem 6). Use `HSplitView` or an `HStack` with a fixed 320-360 pt width, glass material through `sectrGlass`. The chart gets the remaining width and re-lays out once, not on every open.

**Rejected alternative:** keep single click as drill and show the inspector on hover only. It is the cheapest (no change to the three hit-test paths), but hover is unavailable to trackpad taps, keyboard and VoiceOver, it makes "select, then act" impossible, and it keeps the accidental deep drill from problem 1.

**Risks:** double-click discoverability (mitigated by the inspector hint, the first-run tip, and hover hint text "Click to select · Double-click to open"); orb center-click behavior (kept); single-click latency (select immediately, let the second click drill; no double-click timeout wait).

Phase 3 tasks: (1) selection handling in each chart's `mouseUp` or tap, using `clickCount` for double click; (2) selection ring in `OrbFieldRenderer`, the sunburst renderer and the treemap canvas; (3) build `InspectorPanelView` and embed `ExplainPanel` content; (4) move the item list into the inspector; (5) update hints, Settings chart explanations (`SettingsView.swift:80-84`) and the empty hint. Effort L. Depends on 1.2 and 1.3. Verify with captures: nothing selected, a folder selected, a file selected with What is this? loaded (`-SectrDemoExplain /Users/alex/...`), at 940 and 1320 wide.

## D. Design details

**Color modes (Phase 2).**
- **Age:** a sequential ramp, bright to dim, one hue family plus a luminance step (works for color blindness): 0-7 days amber `#FFB020`, 7-30 days `#F0D060`, 30-180 days `#7FC8B0`, 180 days-1 year `#4A90A8`, 1-3 years `#3B5F8A`, 3+ years `#2C3E66` (still well above the sky). Six named buckets, not a continuous scale, so a legend can name them. Unknown dates (modTime 0) are hatched grey, not "365 days".
- **Status** (icon plus pattern, never color alone): Cloud-only (cyan, cloud glyph), Compressed (green-teal, diagonal hatch), Protected or skipped (orange, lock glyph), Hard-link duplicate (grey dots), Normal (neutral blue-grey `#5B6B82`, not pure grey). Glyphs on tiles and wedges above a size threshold, always in the legend. Keep the existing precedence (`ChartLayout.swift:545`) and test it.
- **Legend:** compact glass chip bottom-left of the chart (`sectrGlass`), 5-6 swatches and labels at 11 pt; for Age a gradient bar "Today … 3+ years". A colors menu button next to the style picker so the mode can be changed from the chart (not only Settings). Hidden in By Folder.
- **Stable folder colors:** key the hue by a hash of the top-level folder's name or path, not `angleFraction`; same hue at every zoom, depth changes only brightness (fixes problem 12).
- **Treemap tone-down:** cap saturation at 0.62 so it sits with the glass UI; 0.5 pt stroke on nested frames.

**Light appearance.** Recommend **"Auto with dark-sky default"** for 1.x, not a full light theme. The sky, orbs and Metal glow are tuned for dark; the light `SkyLook` set exists but charts, hover cards and `.secondary` text over it have never been audited. Scope: Settings > Appearance picker "Auto, Dark, Light" that sets `NSApp.appearance` (nil, `.darkAqua`, `.aqua`), Auto following macOS as today. Ship Light only after an audit (all 5 sections, 3 charts, popovers) passes captures in both modes at `-SectrSkyHour 8/13/19/23`; otherwise label it "Light (beta)" or keep Auto only. Effort: picker S, audit and fixes M-L.

**Onboarding.** One-time card (the no-scan screen, and once after the first scan) with exactly 3 bullets:
1. "The chart shows what takes the most space. Click to select, double-click to open."
2. "Right-click or use the inspector to ask What is this? Sectr tells you if it is safe."
3. "Nothing is deleted until you review it in the Review List and confirm."
Reuse the `hasSeenAccessExplainer` pattern with `@AppStorage("hasSeenIntro")`. **Help** (`CommandGroup(replacing: .help)`): Sectr Help, Keyboard Shortcuts (small sheet), What do the colors mean, Replay Introduction.

**Review List.** Already docked at the bottom. Make it a taller panel with a stable height (one `.safeAreaInset`, animate only the panel content so the chart does not shift), a sticky footer with the prominent red Move to Trash, and the empty state from 1.4. No auto-open on stage.

**Overlay collisions.** Replace the magic `.padding(.bottom, 64)` (`MWV:241`) with the dock height via a preference key. Anchor tooltips to the cursor: the treemap chip follows the cursor with a 14 pt offset and flips near edges; sunburst and orb cards are clamped to the chart bounds. The treemap hover chip shows the hovered tile's path ("Library > Containers > Docker") so the parent is visible. `.popover` already dismisses on outside click.

**Minimum text and contrast.** Raise `sectrCaption` from 11 pt to 12 pt, medium weight. Allowed change to the CLAUDE.md token, done once in `GlassCompat.swift`, with CLAUDE.md updated. Blast radius: every caption (list rows, status pill, badges, toasts, treemap legend); lines wrap earlier at the 940 pt minimum. Do it as its own commit and check captures of all sections at 940x652 for clipping. Replace `.tertiary` on text with `.secondary`; give orb labels a subtle plate. Targets: at least 4.5:1 for text on glass, 3:1 for chart-label glyphs.

**Animations (each with a Reduce Motion fallback):**
1. Chart zoom in/out (scale 0.96 to 1 plus fade, 0.28 s smooth); fallback 0.12 s fade.
2. Selection ring draw (stroke 0 to full in 0.18 s); fallback instant.
3. Staging: a small chip flies to the Review capsule, which pulses once; fallback toast only.
4. Inspector content cross-fade on selection (0.15 s).
5. Legend and mode change: colors cross-fade over 0.25 s (interpolated in the layout, not per frame in Swift); fallback instant.
6. Number count-up for the freed or safe amount after a Trash (0.6 s); fallback final value.
Metal rule: 60 fps only for their duration, then settle to 30.

**Accessibility (Phase 3 add-on, M).** Each chart becomes a container with children: the current folder's top N items (name, size, percent, kind) as `NSAccessibilityElement`s in the Metal views, or a hidden `List` mirror in SwiftUI with the same selection binding. Return drills, arrows move, Esc goes up. Label every icon button. Rebuild children only when the layout signature changes. Test with VoiceOver and Full Keyboard Access.

## E. Roadmap

| Phase | Tasks | Effort | Verification |
|---|---|---|---|
| 1 Quick wins | 1.1-1.6, caption 12 pt (own commit) | S x6, about 2-3 days | Both schemes build; captures of Storage, search, Review List empty/staged at 940 and 1320 |
| 2 Colors | Core `ChartColoring`, legend chip, stable hues, colors menu | M | `swift test` (new tests); captures of 3 modes x 3 styles with legends |
| 3 Storage model | Select/drill split, selection ring, inspector, keyboard, a11y children | L | Captures: none/folder/file selected; VoiceOver pass; keyboard-only walk |
| 4 Numbers | `ScanReconciliation`, details rows, Growth range label | S/M | Core tests; captures of scan details and Growth |
| 5 Appearance, onboarding, Help, motion | Appearance picker, intro card, Help items, 6 animations | M/L | Captures at `-SectrSkyHour 8/13/19/23` in Light and Dark; Reduce Motion on/off |

**Top 5 risks**
1. Splitting select from drill touches three hit-test paths (two Metal) at once; regressions in click handling are likely. Do one chart at a time behind a shared protocol.
2. Raising the caption to 12 pt may break layouts at the 940 pt minimum.
3. A light theme over a sky UI may not reach good contrast on the charts; "Auto, dark default" limits this.
4. The reconciliation line can read as a claim; keep "may include" wording and never state an unmeasured cause.
5. Accessibility children in Metal views can cost performance if rebuilt per frame; rebuild only when the layout signature changes (existing convention).

## Owner decisions (2026-12-11)
1. Single-click select / double-click drill: owner asked "double?"; unresolved, confirm before Phase 3. Phase 1 does not depend on it.
2. Appearance: ship **Light, Dark and Auto** (Auto is the default, follows macOS), with the day/night sky in each. This means the full light-theme audit is in scope (Phase 5), not "beta".
3. Caption token 11 pt to 12 pt: yes, as its own separable change; update CLAUDE.md.
4. Inspector: **toggled** by the existing list button, not auto-visible by width.
5. First-run card: fresh installs only; Help can replay it.

## Definition of done (every phase)
Both schemes (Sectr Release, Sectr App Store Debug) build; `swift test` passes; screenshots from `--demo --no-launch-scan` reviewed for every changed view; no `TEMP-` in the tree (grep); both targets contain any new source file; CLAUDE.md updated if a token or convention changed; no capture of the owner's real scan saved to the repo.

## Critical files
- `SectrApp/Views/MainWindow/MainWorkspaceView.swift`
- `SectrApp/Views/MainWindow/ChartLayout.swift`
- `SectrApp/Views/MainWindow/TreemapCanvasView.swift`
- `SectrApp/Views/Orb/OrbExplorerView.swift`
- `SectrApp/State/AppModel.swift`
