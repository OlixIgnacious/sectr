---
name: apple-intelligence-feature
description: Build or change a Sectr feature that uses Apple Intelligence (FoundationModels): What Is This?, the scan summary, cleanup suggestions, Ask Sectr. Covers grounding, the safety caps, availability gating, weak linking and probing the real model before wiring it in.
---

# Apple Intelligence features in Sectr

Plan and phases: `docs/APPLE-INTELLIGENCE-AND-LIQUID-GLASS.md`. Existing code: `SectrApp/Intelligence/` (`ItemExplainer`, `ItemMetadata`, `ExplainPanel`), `Sources/SectrCore/Intelligence/` (`KnownLocations`, `ScanStory`). Settings toggle: `AppModel.Settings.Key.appleIntelligence`.

## Rules (from what went wrong)

1. **Ground everything.** Unprompted, the on-device model makes things up. Asked about a UTM virtual machine container, it answered "system logs for Windows applications, safe to delete". Give it facts: Sectr's own notes (`KnownLocations`, with "Sectr knows:" lines), Dev & AI Bloat rules, metadata from disk (Kind, app bundle details, Spotlight last-opened and download source), and what the size is made of from the scan (`ContentsProfile`). Tell it to base its answer on those lines before guessing from names.
2. **The model never decides safety.** Verdicts go through `ItemExplanation.cap`: the model can make a verdict stricter, never looser. Without a Sectr rule, the most it can say is "check first". Protected places (`DeletionGuard`) are always Keep. If the cap changes the verdict, replace the model's reason too.
3. **The model never supplies numbers.** Sizes, dates and percentages shown come from the scan. If the text may contain figures, every one must be copied from the facts: check with `ScanStoryFacts.figuresAreGrounded` (or the same regex) and fall back to the template if not.
4. **Nothing deletes.** Answers can offer "Add to Review List", which goes through `DeletionGuard` and the Move to Trash confirmation like everything else.
5. **Always a fallback.** macOS 15, ineligible Macs, Apple Intelligence off in System Settings or in Sectr's Settings: answer from the rules and metadata, and say how to get a fuller answer only when there is a way.
6. **Watch for false facts in the inputs too.** A saved summary has no files, only per-folder remainder entries, so a "file type mix" from it said "100 % files without an extension". Skip facts the data can't support (summaries, inside app bundles).

## Code shape

- `#if canImport(FoundationModels)` around imports and types; `@available(macOS 26, *)` on `@Generable` types and model calls; check `SystemLanguageModel.default.availability` (`.available`, `.appleIntelligenceNotEnabled`, `.modelNotReady`, `.deviceNotEligible`).
- FoundationModels is weak-linked (`-weak_framework FoundationModels` in `OTHER_LDFLAGS`, both targets). After a build, `otool -l … | grep -A2 FoundationModels` must show `LC_LOAD_WEAK_DYLIB`.
- Use one `LanguageModelSession` per question, with short instructions. Stream with `streamResponse(to:generating:)` and keep the latest non-nil field of each snapshot. Catch errors (guardrail, refusal, context size) and fall back.
- Spotlight and disk reads can stall: run them detached and stop waiting after a limit. A task group waits for uncancellable children, so race with a resume-once continuation (see `ItemExplainer.firstOf`).
- Cache answers for the session by path and size bucket; don't cache "model not ready" fallbacks.
- On macOS 27 there's no public way to choose the on-device variant (`SystemLanguageModel.Variant` is read-only). `PrivateCloudComputeLanguageModel` exists but sends data off the Mac: opt-in only, never by default.

## Probe before wiring

Try the prompt against the real model with realistic facts, including an *ungrounded* case:

```
cp .claude/skills/apple-intelligence-feature/scripts/probe.swift "$SCRATCH/main.swift"   # edit facts and types
swiftc -O "$SCRATCH/main.swift" -o "$SCRATCH/probe" && "$SCRATCH/probe"
```

It prints availability, variant and context size, timing (about 1–4 s per answer on this Mac), and flags invented figures. Run a few repetitions at temperature 0.4 and judge the wording too: grounded but flat output ("Biggest item: Users 149.65 GB") isn't good enough to ship.

## Testing in the app

Context menus can't be opened with synthetic right-clicks. To test a menu action like What Is This?, add a temporary `TEMP-…` launch hook (an environment variable that calls `model.explain(ref)` for a path), and launch with `--no-launch-scan` (run-sectr skill). Capture the panel, then remove the hook and grep for `TEMP-`.
