# FEATURE: Expose sampling parameters in the Parameters Inspector

**Status:** draft (not yet a GH issue)
**Parent:** [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
**Blocked by:**
- [sampler-surface-widen-generation-parameters.md](./sampler-surface-widen-generation-parameters.md)
  — UI rows must bind to fields that exist on the struct.
- [sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md)
  — don't surface a UI control for a parameter the engine ignores.
**Required spec:**
[parameters-inspector-textbox-inputs.md](./parameters-inspector-textbox-inputs.md)
— every new continuous-value row in this ticket must follow it.
**Touches:**
- `macMLX/macMLX/Views/Chat/ParametersInspector.swift`

---

## Task

Surface the high-value sampling parameters (gated by the audit) in
the Inspector. Apply the textbox spec to every new continuous-value
row. Park lesser-used ones behind an "Advanced" disclosure group so
the default UX stays uncluttered.

## Proposed layout

## Post-audit update (2026-05-27) — locked layout

Audit at
[sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md)
removes the uncertainty. **Seed and stop-sequence rows are out of
this UI ticket entirely** — engine doesn't honour `seed`, and
`stop` is HTTP-handler-side (UI exposure can come back as a
follow-up if/when the chip-list editor pays for itself).

```
Section: Sampling
  ─ Temperature           [slider]  [textbox]    (existing — apply spec)
  ─ Top P                 [slider]  [textbox]    (existing — apply spec)
  ─ Top K                 [slider]  [textbox]    (new — engine ✓)
  ─ Max Tokens            [textfield] [stepper]  (existing, unchanged)

Section: Sampling — Advanced  (collapsed by default)
  ─ Min P                 [slider]  [textbox]    (engine ✓; range 0…0.5, step 0.01)
  ─ Repetition Penalty    [slider]  [textbox]    (engine ✓; range 0.8…1.5, step 0.01)
  ─ Repetition Window     [textfield] [stepper]  (engine ✓; integer, default 20)
  ─ Frequency Penalty     [slider]  [textbox]    (engine ✓; OpenAI-spec math)
  ─ Presence Penalty      [slider]  [textbox]    (engine ✓; OpenAI-spec math)

Section: System Prompt   (unchanged)
Section: LoRA Adapter    (unchanged)
```

- **Seed** is deferred. Engine has no public seed-injection API;
  any UI row would be a lie. Re-add when either (a) the upstream
  PR lands or (b) the custom-sampler workaround lands in the
  widen/engine ticket.
- **Stop sequences** is deferred. UI value-add is real but
  HTTP-only exposure covers power users. Revisit if user feedback
  asks for it.

## The textbox spec

This ticket is the **primary consumer** of
[parameters-inspector-textbox-inputs.md](./parameters-inspector-textbox-inputs.md).
That spec requires:

- Every continuous-value control pairs Slider + TextField (not
  Slider + read-only `Text`).
- TextField clamps to range on commit, formatted per the row's
  `format`.
- Both controls share the same `Binding<Double>` so live updates
  flow both ways.
- The TextField setter routes through `params.persist()` so disk
  state stays in sync.

Refactor `parameterRow(_:help:value:binding:range:step:format:)` at
`ParametersInspector.swift:169` once. Apply to existing Temperature
and Top P. New rows added by this ticket get the new shape for
free.

## Special cases

- **Seed** is integer-valued, has no meaningful range, and the
  empty/nil case ("use a random seed") is the default. Single
  TextField (no slider, no stepper); blank input = `nil`. On
  commit, parse to `UInt64?` or HTTP-400-style reject.
- **Stop sequences** is a `[String]`. A chip-list editor (typed
  string + Enter to add, X-button to remove) is the right UI
  shape but non-trivial to build. **Defer to a follow-up ticket
  unless trivial** — the HTTP API path handles stop sequences
  without UI exposure, which covers the power-user use case for
  now.
- **Repetition Window** is integer like Max Tokens — use the
  TextField + Stepper pattern that row already uses, not the new
  Slider + TextField shape.

## Tests

UI tests aren't wired up in this repo (no SwiftUI snapshot tests).
Verification is build-and-launch:

1. Load a model. Open the Inspector.
2. Type `0.73` into Temperature → slider thumb moves; press return
   → value persists; restart the app → value is still `0.73`.
3. Same for Top P, Top K, Min P, Repetition Penalty.
4. Type a seed; chat once; type the same seed; chat again with the
   same prompt — outputs match (requires upstream seed support per
   the audit).

The persisted JSON at `~/.mac-mlx/model-params/<model-id>.json`
should contain every new field after at least one tweak.

## Acceptance

1. `xcodebuild` clean on the GUI scheme.
2. Every new continuous-value control follows the textbox spec.
3. Reset to Defaults still works — clears the new fields too.
4. Advanced section is collapsible and collapsed by default; opens
   smoothly without re-layout jank.
5. Loading a model that has no per-model JSON yet shows defaults
   (no zero-vs-nil rendering bugs).

## Out of scope

- Per-model defaults that override the global defaults (separate
  epic).
- Live preview of "what does this parameter do" — tooltips/`.help`
  is sufficient.
- Stop sequence chip-list editor (defer per above).
