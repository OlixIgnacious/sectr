# Sectr: Apple Intelligence and Liquid Glass plan

_9 Dec 2026. Based on `feature/dot-orb` (`5e60c2c`). Toolchain: Xcode 27.2, macOS SDK 27.2. Deployment target: macOS 15. API names below are checked against the 27.2 SDK interfaces._

Two pieces of work that support each other:

- **Apple Intelligence.** Sectr explains your disk and suggests what to clean up, and it does this on the Mac.
- **Liquid Glass.** The controls float on glass over the orb, so the orb becomes the whole window rather than one panel among several.

---

## Part A: Apple Intelligence

### A0. Ground rules (not negotiable)

1. **The model never deletes anything.** It can only *propose*. A proposal goes through the existing chain: Add to Review List, then `DeletionGuard`, then the Move to Trash confirmation sheet, with Put Back afterwards. No tool the model can call changes anything.
2. **The model never produces the numbers shown to the user.** Sizes, dates and percentages always come from the arena or SQLite. The model writes sentences and picks items; Sectr fills in the facts.
3. **Every path the model returns is checked.** It must resolve to a `NodeRef` in the current tree and pass `DeletionGuard`. If it doesn't, it is dropped without comment.
4. **Processing is on the Mac by default.** File names and paths are private data. Private Cloud Compute (macOS 27) is opt-in, off by default, and labelled clearly.
5. **Every feature works without AI.** Each one has a fallback without a model, or the feature is hidden. The App Store build behaves the same on Macs without Apple Intelligence.

### A1. What the SDK gives us

| Capability | API | Min macOS | Notes |
|---|---|---|---|
| On-device LLM | `SystemLanguageModel.default`, `LanguageModelSession` | 26 | Check `availability`: `.deviceNotEligible`, `.appleIntelligenceNotEnabled`, `.modelNotReady` |
| Structured output | `@Generable`, `@Guide`, `respond(to:generating:)` | 26 | Typed suggestions instead of parsing text |
| Tool calling | `Tool` protocol, `LanguageModelSession(tools:instructions:)` | 26 | The model queries the scan through read-only tools |
| Streaming | `streamResponse(to:)` | 26 | Partial `Generable` snapshots, so suggestions appear one by one |
| Context budget | `contextSize`, `tokenCount(for:)` | 26.x | Small (about 4K tokens on 26). **Read it at runtime; never hard-code it** |
| Model variants | `SystemLanguageModel.Variant.core3` / `.coreAdvanced3` | 27 | Use the advanced variant when available, for cleanup plans |
| Private Cloud Compute | `PrivateCloudComputeLanguageModel` | 27 | Larger model. Can fail with `.quotaLimitReached`, `.networkFailure` or `.serviceUnavailable`. Opt-in only |
| Dynamic instructions | `LanguageModelSession(model:dynamicInstructions:history:)` | 27 | Lets the session's facts change as the tree changes |
| Siri, Shortcuts, Spotlight | `AppIntent`, `AppShortcutsProvider`, `AppEntity`, `IndexedEntity` | 13 / 15 | **Works on macOS 15 with no model**; Siri on 26+ also routes through these |
| Interactive snippets | `SnippetIntent` | 26 | A free-space card in Spotlight and Siri |
| Custom adapters | `SystemLanguageModel.Adapter` | — | Deprecated in 26.4 and removed in 27. **Not used** |

Image Playground, Genmoji and Visual Intelligence don't fit a disk analyzer, so they're skipped. Writing Tools already works in text fields without any changes.

### A2. Architecture

```
SectrCore/Intelligence/DiskFacts.swift      pure Swift, unit-tested, no FoundationModels
  DiskFacts.build(tree:zoomRoot:bloat:diff:capacity:budget:) -> DiskFacts
    - top N children (name, kind, size, share, last-modified bucket)
    - Dev & AI Bloat findings (category, tier, size, age)
    - Growth Diff top movers
    - volume capacity / free
    - paths shortened (~/…), stable short IDs ("f12") the model can cite
  DiskFacts.render(maxTokens:) -> String     trims the least important lines first

SectrApp/Intelligence/                      #if canImport(FoundationModels), @available(macOS 26, *)
  IntelligenceService.swift    @MainActor @Observable: availability, chosen model, prewarm, settings
  SectrTools.swift             read-only Tools: largestItems, bloatFindings, growthSince, folderFacts
  Generables.swift             FolderExplanation, CleanupPlan, Suggestion, ScanNarrative
  SuggestionValidator.swift    ID → NodeRef, DeletionGuard, dedupe against Review List, attach real sizes
  ExplanationCache.swift       per-path explanations in the existing SQLite DB (invalidated by mtime / size bucket)

SectrApp/Intents/                           macOS 15+, no model needed
  FreeSpaceIntent, ScanLocationIntent, ShowLargestIntent, ShowBloatIntent, OpenFolderIntent
  LocationEntity (saved bookmarks), FolderEntity (top folders of last scan)
  SectrShortcuts: AppShortcutsProvider
```

**Why the model cites IDs, not paths.** With a small context, short IDs save tokens. They also remove a whole class of made-up paths: the model picks `f12` and Sectr already knows what `f12` is.

**Generable sketch:**

```swift
@Generable struct CleanupPlan {
    @Guide(description: "One or two plain sentences about where the space went.")
    var summary: String
    @Guide(.maximumCount(6))
    var suggestions: [Suggestion]
}

@Generable struct Suggestion {
    @Guide(description: "ID of an item from the facts, e.g. f12") var itemID: String
    var verdict: Verdict            // .safeToRemove, .reviewFirst, .keep
    @Guide(description: "Why, in under 20 words. Do not state sizes.") var reason: String
}

@Generable enum Verdict { case safeToRemove, reviewFirst, keep }
```

The `verdict` can never be stronger than Sectr's own rule-based `BloatSafetyTier`. If the scanner calls something Caution, the model can't promote it to safe.

### A3. Features, in shipping order

| # | Feature | Where it shows | Model use | Fallback without AI |
|---|---|---|---|---|
| 1 | **What is this?** | Orb, sidebar and Dev Bloat context menus, then a popover | One-shot, `FolderExplanation` | Built-in descriptions for known folders (DerivedData, node_modules, caches…) |
| 2 | **Scan story** | Under the orb on the home screen, and the summary banner | One-shot over `DiskFacts`, streamed | A sentence built from a template ("87% full; Xcode caches are the biggest reclaimable item") |
| 3 | **Siri, Shortcuts and Spotlight** | System-wide | None (App Intents) | Same on every Mac |
| 4 | **Suggest a cleanup** | Button in Dev & AI Bloat and on the orb parent's menu; the plan appears as cards, each with *Add to Review List* | `CleanupPlan`, streamed, validated | The existing "Stage all safe caches" |
| 5 | **What changed?** | Growth Diff tab header | One-shot over the diff report | The table as it is now |
| 6 | **Ask Sectr** | Floating glass panel (⌘K), see Part B | Multi-turn with `SectrTools`; answers cite IDs that become chips which highlight orbs | Hidden |

**Orb tie-in.** While the model is thinking or streaming, the home orb switches to a new `DotOrbMood.thinking` (a slow fold that is brighter at the edges). Chips in an answer light the matching child orb, using `hotSector` and the field orb alpha we already have.

### A4. App Intents detail

- **`FreeSpaceIntent`**: "How much space is free in Sectr". Returns a value plus a `SnippetIntent` card on 26+: a capacity ring and the top three reclaimable items. The snippet is a static SwiftUI view; a live MTKView in a snippet isn't supported.
- **`ScanLocationIntent(location: LocationEntity)`**: in the App Store build, only saved security-scoped bookmarks can be chosen, because an intent can't show an Open panel. It opens the app.
- **`ShowLargestIntent` / `ShowBloatIntent`**: return entities so a Shortcut can chain them ("email me my 5 largest folders every Monday").
- **`AddToReviewListIntent`**: uses `requestConfirmation`. **There is deliberately no trash intent**; trashing stays in-app behind the sheet.
- **`FolderEntity: IndexedEntity`**: an opt-in setting that makes the top folders of the last scan searchable in Spotlight. The index stays on the Mac.

### A5. Risks

| Risk | Mitigation |
|---|---|
| A small context overflows on a 24 M-node tree | `DiskFacts.render(maxTokens:)` with `tokenCount`; catch `.contextSizeExceeded` and retry with half the budget; one session per feature, no long chats on 26 |
| Made-up items or sizes | IDs only, a validator, and sizes filled in from the arena; the model is told "do not state sizes" |
| Over-confident deletion advice | Verdict capped by `BloatSafetyTier`; still Review List plus the confirmation sheet; App Review sees the same safe flow |
| Apple Intelligence off or the model still downloading | Show the `availability` reason in one line, with a link to System Settings; the feature degrades to its fallback |
| Latency on first use | `prewarm` when a popover or panel opens; stream everything |
| Guardrail refusals on odd file names | Catch `.guardrailViolation` and `.refusal`, and show the fallback text instead |
| Testing a non-deterministic model | `DiskFacts`, the validator and the fallbacks are unit-tested in `swift test`; model output is checked with a script of 20 fixed prompts over saved fixture trees, reviewed by hand per release |
| Languages | `supportsLocale()`; when it returns false, use the fallback |

### A6. Phases

| Phase | Scope | Size |
|---|---|---|
| AI-0 | `DiskFacts` and tests; `IntelligenceService` (availability, prewarm, settings: *Use Apple Intelligence*, *Allow Private Cloud Compute* on 27); `#if canImport` / `#available` gating that builds for both targets | S |
| AI-1 | What is this? and the scan story, plus the explanation cache | M |
| AI-2 | App Intents, shortcuts and the snippet (also ships on macOS 15) | M |
| AI-3 | Suggest a cleanup: Generable plan, validator, suggestion cards, Review List hookup | M |
| AI-4 | What changed? and Ask Sectr with tools and chips (needs Liquid Glass LG-3) | L |

---

## Part B: Liquid Glass

### B0. Where we are

Sectr is already built with SDK 27.2, and `Info.plist` doesn't opt out of the new design. So **the system chrome is already Liquid Glass** on macOS 26+: the toolbar, segmented pickers, menus, sheets and the menu bar popover. What makes the app *look* old is our own layout:

- the opaque control strip above the chart (`MainWorkspaceView` line ~280: a `controlBackgroundColor` fill and a `Divider`);
- four full-width banners stacked above the content, which push the chart down;
- `HSplitView` (AppKit-style), so there is no floating glass sidebar and content can't run under it;
- the Review List drawer and status footer as opaque bars with dividers;
- dividers everywhere.

### B1. Design principles

- **Glass is for controls and navigation, never content.** The orb, charts and tables stay as plain content; controls float over them on glass.
- **No glass on glass.** Nearby controls share one `GlassEffectContainer`, so they blend and morph together instead of stacking.
- **Tint has meaning.** Only the primary action (Scan) and warnings get tinted glass. Destructive actions keep the system red inside the confirmation sheet.
- **Let the orb fill the window.** Its dark cyan dots behind clear glass are the signature look.

### B2. Changes

| Area | Today | Liquid Glass |
|---|---|---|
| Chart controls | Opaque strip and divider | A floating capsule at the top centre of the chart: view, colour, Up and Logical in one `GlassEffectContainer`; the chart runs full height under it |
| Breadcrumbs / Up | In the strip | A glass pill at bottom left; each level is a `glassEffectID` so drilling in morphs the pill |
| Banners (FDA, rescan, summary, action) | Stacked bars | Glass toasts floating over the top of the content; warnings use `.glassEffect(.regular.tint(.orange))`; the action message auto-dismisses |
| Review List drawer and status footer | Two opaque bars | One floating glass **tray** at bottom centre ("3 items · 4.2 GB · Review…") that morphs into the full list; a `.glassProminent` *Move to Trash…* opens the same sheet |
| Window structure | `HSplitView`: chart, then list | `NavigationSplitView`: a glass sidebar (disk orb card, Explorer, Growth, Dev & AI Bloat, Cloud) with full-bleed content; the item list becomes an `.inspector` on the right; `.backgroundExtensionEffect()` lets the orb run under the sidebar |
| Toolbar | One flat group | Groups separated by `ToolbarSpacer`: [Scan ▸ Saved] · [search] · [Review]; *Scan* uses `.glassProminent` |
| Orb hover | Labels only | One small glass info card (`NSGlassEffectView`, `effectIsInteractive` on 27) beside the hovered orb with name, size, age and *What is this?* |
| Ask Sectr (AI-4) | — | A ⌘K glass panel that grows out of the toolbar button with `glassEffectID`; answer chips highlight orbs |
| Lists (Dev Bloat, Growth) | Plain | Unchanged content; `.scrollEdgeEffectStyle(.soft, for: .top)` under the floating controls |

### B3. Compatibility (macOS 15)

One helper keeps the whole codebase free of scattered `#available` checks:

```swift
extension View {
    @ViewBuilder func sectrGlass(_ tint: Color? = nil, in shape: some Shape = Capsule()) -> some View {
        if #available(macOS 26, *) {
            glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}
```

There are matching wrappers for `GlassEffectContainer` (a passthrough on 15) and for `.glass` / `.glassProminent` button styles (`.bordered` / `.borderedProminent` on 15).

### B4. Checks

- **Accessibility:** Reduce Transparency and Increase Contrast. System glass adapts by itself; check our tinted toasts and the orb card's contrast.
- **Light and dark:** the orb palette is tuned for dark, so check light glass over the light orb.
- **A 1× display** (yours) and Retina.
- **Performance:** glass over a 60 fps `MTKView`. Measure GPU and CPU with the explorer animating. The orb already drops to 30 fps when idle, so glass must not keep it at 60.
- **VoiceOver order:** floating controls before the chart.

### B5. Phases

| Phase | Scope | Size |
|---|---|---|
| LG-0 | `GlassCompat.swift` helpers; remove opaque fills and dividers; screenshots of before and of what we get for free | S |
| LG-1 (**the "try it" slice**) | Floating chart controls, breadcrumb pill, glass toasts, Review tray. Only touches `MainWorkspaceView` and `ReviewListDrawerView` | M |
| LG-2 | `NavigationSplitView`, inspector and full-bleed content with `backgroundExtensionEffect` | M–L |
| LG-3 | Orb hover glass card; Ask Sectr panel shell; menu bar popover polish | M |

---

## Suggested order

1. **LG-0 and LG-1** on `feature/liquid-glass`, branched from `feature/dot-orb` because it builds on the Orbs chart. This is the quickest visible win, and you can try it in a local build.
2. **AI-0 and AI-1** on `feature/apple-intelligence`. Small, safe, and it proves out the model path on your Mac.
3. **AI-2** (App Intents), which ships to every macOS 15+ user.
4. **LG-2, then AI-3, then LG-3 and AI-4**: Ask Sectr comes last, when the glass panel and the tools are both ready.
