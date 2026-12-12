# Sectr: first-time-user UI review (verbatim)

Source: output of a subagent that was told only how to launch the app (demo Mac, `--demo`) and was forbidden from reading source, README or docs. Reviewed on 2026-12-11. The text below is the agent's final report, unedited.

---

SECTR UI REVIEW (first-time-user pass, --demo build; I did not read any source or docs)

Not covered: Scan a Folder (menu seen, not run), VoiceOver (only inferred from the AX tree), real light mode, and the "What is this?" feature. I could not find "What is this?" anywhere. A right-click and a ctrl-click on treemap tiles showed no context menu in my screenshots. If the feature exists, a first-time user cannot discover it.

1. VERDICT
Sectr is atmospheric and technically impressive: Metal orbs, a 3D sunburst and a starfield sky. The Dev & AI Bloat and Growth Diff pages are close to App Store quality. The core Storage page undermines the app, though. Meaning is unclear, tooltips and popovers collide with content, and the drill-down is hard to reverse. Accessibility is thin: very small and low-contrast text, and several color modes that carry almost no information.

Scores (out of 10):
- First impression: 7. Pretty, but there is no onboarding and no stated purpose.
- Clarity: 5.
- Visual design: 7. Two tiers: Dev and Growth are polished; Storage is not.
- Interaction polish: 5.
- Accessibility: 4.
- App Store featured-worthy: 5.

2. WHAT WORKS
- Dev & AI Bloat is the best screen. It has a clear headline, a donut with a legend, an obvious call to action ("Stage safe caps 22.2 GB") and tiles with safe/careful bars. Screenshot: build/screens/dev.png
- Growth Diff has a strong headline ("+11.17 GB", orange arrow). Orange for growth and teal for shrink come with an arrow and a +/- sign, so color is not the only signal. Screenshot: growth.png
- The cleanup flow is safe. Staging goes to a Review List, then a "Move to Trash?" dialog. It shows the path and size, says "can be put back" and "space is freed only after you empty the Trash", and Cancel is the default. Screenshots: review.png, confirm.png
- The hover tooltip in Orbs is rich: "248.13 GB · 78 % of this folder", item count and "changed yesterday". Screenshot: orbhov2-small.png
- Settings is small, clear and well worded. The Sizes tab explains "Space on disk" versus "File size" in plain language. Screenshots: set-General.png, set-Sizes.png, set-Apple Intelligence.png, set-Appearance.png
- Storage keeps its drill state when you switch sections, and the "Scanned … ⓘ" popover is a nice touch (info.png).
- The treemap in By Folder mode is the most legible chart (start/treemap screenshots).
- The window clamps at a reasonable minimum (940x652) and stays usable.

3. TOP 15 PROBLEMS (ranked by impact)

1. Storage page, treemap drill-down: one click drills, and nothing prepares you for it.
   - Seen: I clicked twice and landed four levels deep (Library > Containers > com.docker.docker > Data > vms). I ended up on a single giant cyan slab with no label other than the hover chip (drill1.png, drill2.png, drill3.png).
   - Also: the breadcrumb truncates to "… > Containers > com.docker.docker > Data" and lags behind what you are looking at. At the leaf, the breadcrumb said "data" while the tile was "Docker.raw".
   - Why it matters: users get lost and cannot tell what they are looking at or how to get out.
   - Fix: single click selects and shows detail; double click drills. Show a sidebar inspector. Always show the full path. Animate zoom in and out with a clear Back control. Add Esc and Cmd-Up as shortcuts.

2. Storage page, no selection and no inspector, so no action path.
   - Seen: you can look at a 28 GB Docker.raw, but nothing says what it is or offers Reveal, Stage or Explain. Hovering gives only a small chip. I found no context menu (right-click, ctrl-click) and no "What is this?".
   - Why it matters: the app's core question is "what is this and can I delete it?", and it is not answerable from the main view.
   - Fix: a persistent right-hand inspector. Selecting a tile shows name, path, size, last used, a plain-language "what is this" and buttons for Reveal in Finder and Add to Review List. Add a real context menu on tiles and list rows. Surface Explain with a visible button.

3. Color modes By Age and By Status are nearly meaningless and have no legend.
   - Seen: By Age turns almost everything the same blue (color2-small.png, rootage-small.png). By Status turns everything grey (color3-small.png). Neither has a legend. The sunburst legend dots all turn the same blue in By Age (sb2-small.png).
   - Why it matters: color-coding that says nothing is decoration, and the grey mode looks broken.
   - Fix: use a real sequential ramp for age (for example fresh to old, with a labeled gradient legend). Use distinct, labeled categories for status (safe, careful, unknown), each with an icon or pattern. Put a compact legend in the corner of the chart. Put the Colors control near the chart, not only in Settings.

4. Chart controls are hidden or unlabeled.
   - Seen: the toolbar has two near-identical unlabeled icons, a tray (Review List) and a list (search results / folder contents). The list icon opens the search results popover, but typing a query shows nothing until you find that icon (listbtn-small.png). Typing "photos" and pressing Return did nothing visible (search3-small.png). The style switcher is three tiny icons at the top right with no text labels. The refresh button with its chevron is ambiguous.
   - Why it matters: search appears broken, and the primary controls are guessable at best.
   - Fix: open the results popover automatically while typing. Label the icons (segmented control with text: Orbs, Sunburst, Treemap). Use SF Symbols that differ clearly for the two toolbar buttons. Show a badge count on the Review tray. Add help tags and menu equivalents.

5. Review List popover, staging and the floating pill are confusing.
   - Seen: staging an item auto-opened a large popover that covered the rows I was working on (staged-small.png). Clicking the list icon dismissed it and left a floating "1 item · 6.4 GB · Move to Trash…" pill at the bottom right (review-small.png). The treemap re-lays out when the tray opens (tray-small.png). Opening the empty Review List twice produced no visible empty state (emptyrev-small.png). The "Move to Trash…" button in the popover looks pale and disabled (staged-small.png).
   - Why it matters: it feels unstable, and the main destructive action looks inactive.
   - Fix: make Review List a docked right panel or a sheet, not an overlay. Use a prominent Move to Trash button in destructive red only when enabled. Add an empty state ("Nothing staged. Add items from Dev & AI Bloat or the chart"). The treemap should not re-lay out.

6. Overlays cover content and collide with it.
   - Seen: bottom-right pill over scrolling content (g-min.png). The "Scanned 5 minutes ago" chip overlaps list rows at minimum window size (g-min.png, seeall-small.png). The popover list stays open over the chart and over the next view (result-small.png). The sunburst hover tooltip appears far from the cursor, top-left (sb2-small.png). The treemap hover label overlays and hides the parent's name (hover-tree-small.png).
   - Fix: add scroll insets and a bottom gradient. Dismiss popovers on outside click. Anchor tooltips to the cursor. Move the hover chip so it does not cover the parent label.

7. Text is too small, too low-contrast and cramped in places.
   - Seen: sidebar badge "101.6 GB", orb labels such as "6.2 GB · 2 %" over stars, Dev list path lines, "Run CLI…" / "Remove" micro-buttons (devlist-small.png), hover labels in dense treemap cells. Grey on dark blue in many places.
   - Why it matters: most users will squint, and some will be unable to read it at all.
   - Fix: raise the minimum body text size to 12–13 pt. Give captions at least 4.5:1 contrast. Make buttons at least 24 pt high. Give the label text under orbs a subtle plate or halo.

8. Dev & AI Bloat: "101.6 GB reclaimable" overstates.
   - Seen: the hero number says 101.6 GB reclaimable, but only 22.2 GB is safe. Most of the rest is "careful" (models, Docker, VMs). Local AI & Models says "31.2 GB careful" yet sits in a donut as "reclaimable" (dev.png).
   - Why it matters: it is a trust risk. People will think they can free 100 GB.
   - Fix: lead with "22.2 GB you can safely clear". Show "careful" as a separate muted segment, "+79 GB worth reviewing".

9. Data inconsistencies a user will notice.
   - Seen: the disk card says 385.78 GB used, but the chart says Macintosh HD 318.51 GB with no explanation. In Growth Diff the +11.17 GB headline sits above a chart that appears to rise about 40 GB (growth-small.png).
   - Fix: explain the gaps ("66 GB not scanned: purgeable, APFS snapshots, no Full Disk Access") and make the chart match the headline, or label the range.

10. Growth Diff list has redundant parent-child rows and cryptic names.
    - Seen: Users and alex are both +11.17 GB, Pictures and Photos Library both +1.8 GB (seeall-small.png). Names such as "iPhone14,2 17.5 (21F79)", "originals" and "data" mean nothing without a path.
    - Fix: collapse parents and children into a tree. Show friendly names with the path underneath. Offer a "Hide nested" default.

11. No light appearance, and no Dark/Light/Auto setting.
    - Seen: Settings has no appearance option, and the window is permanently dark navy with a starfield (Settings screenshots). My -SectrSkyHour 13 relaunch still showed a night sky with snow (day2-small.png), so I could not confirm the daytime sky.
    - Why it matters: a dark-only app ignores the system setting. Screenshots and demos will look the same all day.
    - Fix: respect the system appearance with a proper light theme, and test the sky at noon.

12. Treemap density and visual noise.
    - Seen: nested bordered boxes with title bars, plus mysterious dotted/hatched tiles inside System and com.apple.mail that are never explained (treemap-small.png, ctxr-small.png). "Other (428 items)" tile appears only at larger window sizes (small1.png). Treemap By Folder, then By Age at the same zoom, show different color assignments (search-small.png versus treemap-small.png).
    - Fix: explain the dotted pattern (unreadable? too small?) in a legend. Use thinner frames. Keep colors stable across zoom levels.

13. Settings window quirks.
    - Seen: window title duplicates the active tab. Appearance tab scrolls inside a small fixed 580x450 window, so the Background section is hidden (set-Appearance.png, set-App2.png). "Show free space in the menu bar" is in General and unlinked to anything visible.
    - Fix: size the window to the content, and make the toolbar tabs consistent.

14. No onboarding or empty state to start with.
    - Seen: the app opens straight onto a chart. Nothing says what orbs are, what to click, or what the app can do for you. No first-run tour, no "Grant Full Disk Access" nudge (not testable here).
    - Fix: a lightweight first-run overlay (three bullets) and a persistent "?" or Help item. The Help menu has only "Sectr Help".

15. Keyboard and VoiceOver look weak.
    - Seen: the Accessibility tree gave generic "button 1…7", "UI element", "group" for the chart area, and the chart is Metal-drawn with no semantic children. Toolbar items and toolbar buttons are unlabeled in the tree. I did not find keyboard shortcuts for switching charts or sections (the View menu lists Storage, Growth Diff, Dev & AI Bloat, Orbs, Sunburst and Treemap, but I did not see shortcut hints).
    - Fix: expose the chart as an accessibility list of items (name, size, percentage) with Enter to drill and Backspace to go up. Add Cmd-1/2/3 for sections, Cmd-[ and Cmd-] for chart style, and Cmd-Up for parent folder. Label every icon button.

4. CONFUSING OR BROKEN FLOWS (steps to reproduce)
- Accidental deep drill: Storage > Treemap > click the big "Library" tile > click again. You are several levels deep with an ellipsized breadcrumb. Getting back needs repeated clicks on the "<" arrow (it took me 5+). The breadcrumb's "…" does not open a menu.
- Search seems broken: type "photos" in the search field. Nothing shows. The results only appear after you click the unlabeled list icon next to the Review tray. Clicking a result drills to a screen of identical tiny squares (a generated grid) while the popover stays open.
- Review List flicker: Dev & AI Bloat > open "Local AI & Models" > Stage a HuggingFace row. The Review List popover opens over the rows. Click the list icon, and it closes and leaves a floating "Move to Trash…" pill. Click the pill and the confirmation appears (Cancel works; I cancelled).
- Empty Review List: click the tray icon on a fresh launch. Nothing visible happens.
- By Age / By Status: Settings > Appearance > Colors. Chart goes mostly one color, with no legend.
- Treemap hover: hover any tile and the floating label covers the parent title (hover-tree-small.png).
- Window at min size: Growth Diff content scrolls under the floating "Scanned" chip and Review pill (g-min.png).

5. VISUAL DESIGN CRITIQUE
- Typography: headline numbers (+11.17 GB, 101.6 GB) are good and set the right hierarchy. Everything below them is 10–11 pt grey on dark, which is too small. Sidebar section label "EXPLORE" and the badge are faint. Monospaced model names in Dev are fine, but the micro-buttons beside them are not.
- Spacing and density: Dev and Growth cards are well spaced. The treemap packs borders, headers and labels into every nested rectangle, which makes it noisy. The Dev list rows are tight.
- Color: orange for growth and teal for shrink read well. The blue Orb palette is lovely in By Folder mode, but the By Age and By Status palettes are flat. The treemap By Folder palette is vivid and a little garish (hot pinks and lime greens) against the soft glass UI.
- Hierarchy: Storage has no clear primary focus: chart, breadcrumb, switcher and pill all compete. Dev has an obvious focal point.
- Consistency: three chart styles use different label conventions (orb labels floating, sunburst legend box, treemap tile titles). Hover feedback differs in each (a tooltip card in Orbs, a chip in the treemap, a distant tooltip in the sunburst). Toolbar changes between sections (the list icon vanishes in Growth and Dev).
- Iconography: the two toolbar icons (tray, list) are too similar. The Orbs icon (atom) does not read as "orbs". The sidebar icons are decent.
- Motion: the starfield and orb breathing are tasteful. I did not catch the transition timing, but the treemap re-layout when the tray opens looked abrupt, and the sunburst has no obvious entry transition. The starfield drifts behind data and adds clutter behind small orb labels.

6. WHAT TOP-RATED MAC APP STORE APPS DO THAT THIS DOES NOT
- A clear, one-sentence value proposition and a guided first run (CleanMyMac, Things, Bear).
- A persistent inspector or detail pane with actions for the selected item (Finder, DaisyDisk, Pixelmator).
- A real light and dark appearance, with controls for Reduce Transparency / contrast.
- Visible, labeled controls and tooltips, plus a full set of keyboard shortcuts documented in menus.
- Consistent hover, selection and drill behavior across chart styles (DaisyDisk has a single, strongly directional interaction: hover to preview, click to drill, a big visible way back).
- Accessible custom views (VoiceOver rotor, Full Keyboard Access).
- Empty states, progress states and friendly error messages everywhere.
- Restraint: one hero per screen and fewer floating overlays.

7. ROADMAP

Quick wins (hours):
- Label the toolbar icons and style switcher, and give both toolbar buttons distinct SF Symbols and badges.
- Auto-open search results while typing, and dismiss popovers on outside click.
- Raise minimum text size to 12 pt, boost caption contrast, and enlarge micro-buttons.
- Add legends to every color mode. Replace the Age and Status palettes.
- Reword the Dev hero to lead with "22.2 GB safe to clear".
- Add scroll insets and a gradient under the floating chips and pill.
- Add an empty state to the Review List.
- Make breadcrumbs untruncated or give "…" a menu. Add Esc / Cmd-Up to go up.
- Add Cmd-1/2/3 and chart-style shortcuts.
- Size the Settings window to its content and add a Dark/Light/Auto option.

Medium (days):
- Single-click select plus right inspector with Explain, Reveal and Add to Review List, and a double-click to drill.
- Dock the Review List as a panel or sheet, and make the Move to Trash button prominent and clear.
- Collapse the Growth Diff list into a tree with friendly names.
- Reconcile numbers: disk used vs scanned, and Growth headline vs chart.
- Real light theme and a sky that visibly changes (verify day mode).
- First-run onboarding and a Help window.
- Accessible chart: an item list with VoiceOver labels and keyboard navigation.

Big bets (weeks):
- Make "What is this?" the hero: select anything, get a grounded plain-language answer with a safe/careful verdict and one-click cleanup.
- A guided "Clean up in 3 steps" flow that walks from scan to a review to Trash to a before/after result.
- Unify the three charts under one interaction model and one inspector, and animate transitions between them.
- A menu bar companion (the setting exists) with free space and a one-click safe clean.
- A full accessibility and localization pass, ready for Apple's accessibility nutrition labels.

SCREENSHOTS (all under /Users/olixstudios/Documents/workspace/Projects/sectr/build/screens/)
- start-small.png: first impression (Orbs)
- treemap-small.png, hover-tree-small.png: treemap noise, hover label over parent
- drill1-small.png, drill2-small.png, drill3-small.png, back2-small.png: deep drill and truncated breadcrumb
- sunburst-small.png, sb2-small.png: sunburst legend and distant tooltip
- orbhov2-small.png, orbdrill-small.png: Orbs hover and drill
- growth-small.png, seeall-small.png, g-min.png: Growth Diff, redundant rows, chip overlap at min size
- dev-small.png, devlist-small.png: Dev & AI Bloat, tiny buttons
- staged-small.png, review-small.png, confirm-small.png, tray-small.png, emptyrev-small.png: cleanup flow and Review List
- search3-small.png, listbtn-small.png, result-small.png: search behavior
- color2-small.png, color3-small.png, rootage-small.png: By Age and By Status
- set-General.png, set-Appearance.png, set-App2.png, set-Sizes.png, set-Apple Intelligence.png: Settings tabs
- info-small.png, card-small.png: scan details and disk card popovers
- small1.png, size1500950-small.png: window at minimum and large sizes
- day2-small.png: still a night sky at -SectrSkyHour 13

Housekeeping: I killed only the PIDs I started (40935 and 42505). Nothing was scanned and nothing was trashed (the Move to Trash dialog was cancelled). I did not edit repo files. The app's settings persisted between launches, so I reset Colors and Style to By Folder and Orbs.
