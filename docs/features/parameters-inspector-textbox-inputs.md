# FEATURE: Parameters Inspector — direct numeric entry for sampling sliders

**Status:** draft (not yet a GH issue)
**Touches:** `macMLX/macMLX/Views/Chat/ParametersInspector.swift`
**Cross-refs:** issue #15 (parameters MVP), spec `.claude/features/parameters.md`
**Precedent:** Max Tokens row already implements the pattern we want
(`ParametersInspector.swift:45-81`).

---

## Problem

The Sampling section of the Parameters Inspector exposes Temperature
and Top-P as **sliders only**, with a read-only formatted-number label
next to the track. The slider step is `0.05`, so:

- Range `0…2` × step `0.05` → 41 discrete temperature stops.
- Hitting an exact target like `0.7` requires sub-pixel mouse control.
- Hitting an off-step target like `0.73` is **impossible**.

Power users with specific decoding configurations (research repros,
benchmark comparisons, model authors' recommended defaults) can't
type the value they want. The Max Tokens row already solved this for
integer parameters: it pairs a `TextField` (direct typing, clamped on
commit) with a `Stepper` (±128 nudge affordance) — no slider. Apply
the same approach to the continuous-value rows.

## Proposed solution

Refactor `parameterRow(_:help:value:binding:range:step:format:)` (the
slider helper at `ParametersInspector.swift:169`) to produce a row with
three coordinated controls:

```
┌──────────────────────────────────────────────────────────────────┐
│ Temperature   [────●────────────]  [ 0.70 ]              │
└──────────────────────────────────────────────────────────────────┘
                  slider             editable TextField
                  (fine drag)        (exact typing, clamped on commit)
```

- **`Slider`** — kept for quick coarse adjustments and visual range
  feedback. Same `range` + `step` as today.
- **`TextField`** — formatted numeric input (`%.2f` or whichever
  `format` the row uses). Two-way bound to the same `Binding<Double>`.
  Commits on `.onSubmit` and on focus loss; clamps to `range` and
  rounds-to-nearest-step on commit so the slider thumb still has a
  valid stop. Width ~60–70pt monospaced, right-aligned.

Keep the existing `format`-string label for any caller that needs a
non-editable display, but in practice the TextField *is* the label —
no separate read-only `Text` row.

## Scope

In scope:

- [ ] `parameterRow` helper rewritten to include TextField.
- [ ] Temperature row (range `0…2`, step `0.05`).
- [ ] Top-P row (range `0.05…1`, step `0.05`).
- [ ] Unit test: TextField commit with out-of-range value clamps and
  persists; in-range value rounds to nearest step.
- [ ] Snapshot or screenshot verification (the user can take it; SwiftUI
  snapshot tests aren't wired up in this repo today).

Out of scope (file separately if you want them):

- Adding Top-K to `GenerationParameters` + Inspector (not in the
  current model at all — a behaviour change, not a UI fix).
- Repetition penalty exposure.
- Per-model defaults override UI.
- Sliders elsewhere in the app — there are none today
  (confirmed by `grep -rn 'Slider(' macMLX/macMLX/Views/`).

## Acceptance

1. Typing `0.73` into the Temperature box and pressing return: value
   sticks at `0.73` (or rounds to the nearest valid step — implementer's
   choice, document in code), slider thumb moves accordingly, persists
   to `~/.mac-mlx/model-params/<model-id>.json` on commit.
2. Typing `5.0` into the Temperature box (out of range): clamped to
   `2.0`, slider thumb at maximum.
3. Sliding the slider as today still works and updates the TextField
   live (every drag tick, not just on release).
4. `swift build -Xswiftc -strict-concurrency=complete` clean.
5. `swift test --filter Parameters` clean (no regressions in
   `ModelParametersStoreTests`).

## Notes for the implementer

- The Max Tokens precedent uses an `Int` binding; this one needs a
  `Double` binding. SwiftUI's `TextField(value:format:)` initializer
  with `FloatingPointFormatStyle` handles that natively — no manual
  string parsing.
- Rounding to the nearest step on commit avoids the case where the
  slider can't visually represent the typed value. Skipping that
  rounding (letting Temperature sit at `0.73` while the slider snaps
  to `0.75`) is also defensible — pick one and comment why.
- Don't bind directly to `params.parameters.temperature` from the
  TextField — go through the same `set:` closure that calls
  `params.persist()` so changes flush to disk on every commit.
