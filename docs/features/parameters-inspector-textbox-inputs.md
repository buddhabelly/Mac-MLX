# SPEC: Parameters Inspector slider rows must include a textbox

**Status:** cross-cutting spec (not a single deliverable)
**Applies whenever:** anyone adds a continuous-value control to the
Parameters Inspector — or any other settings UI in the app.
**Cited by:** [sampler-surface-inspector-ui.md](./sampler-surface-inspector-ui.md)
and any future UI ticket exposing a numeric tuning knob.

---

## The rule

Every continuous-value control in the Parameters Inspector — and
anywhere else in the app where a user might want to set an exact
numeric value — must pair a slider with an editable textbox bound
to the same value. Read-only formatted-number labels next to a
slider are not acceptable.

## Why

Slider precision is bounded by track width × step size. The
Sampling section's current `Temperature` row has range `0…2` and
step `0.05` → **41 discrete stops**. Hitting `0.7` exactly requires
sub-pixel mouse control; hitting `0.73` is **impossible**.

Power users with specific decoding configurations (research repros,
benchmark comparisons, model authors' recommended defaults) need to
type the value they want. Off-step values must be reachable.

## The pattern

`ParametersInspector.swift:45-81` (the Max Tokens row) already
implements this for integers. The continuous-value version:

```
┌──────────────────────────────────────────────────────────┐
│ Temperature   [───●──────────────]   [ 0.70 ]            │
└──────────────────────────────────────────────────────────┘
                  slider                editable TextField
                  (coarse drag)         (exact typing,
                                         clamped on commit)
```

- **`Slider`** for visual range feedback and quick coarse drags.
  Same `range` + `step` as today.
- **`TextField`** as the live value display **and** the precision
  entry path. Two-way bound to the same `Binding<Double>`. On
  `.onSubmit` and on focus loss: clamp to `range`. Width ~60–70pt
  monospaced, right-aligned, formatted per the row's `format`
  string (`%.2f`, `%.3f`, etc.).

Whether typed off-step values **round to nearest step on commit**
(slider thumb has a valid stop) or **stay as typed** (slider
visually clamps to nearest step but the model value is honoured)
is the implementer's call — pick one, comment why.

Wire the TextField's setter through the same persist closure that
the slider uses (`params.persist()` after each set) so changes
flush to disk on every commit.

## Refactor surface

`parameterRow(_:help:value:binding:range:step:format:)` at
`ParametersInspector.swift:169` is the helper to change. Today it
produces `[label][Slider][read-only Text]`. Replace the read-only
`Text` with the `TextField`.

For SwiftUI specifics: `TextField(value:format:)` with a
`FloatingPointFormatStyle` handles `Double` binding natively — no
manual string parsing.

## Acceptance for any ticket invoking this spec

1. Every new continuous-value row uses the helper (or a similarly-
   shaped row); no naked `Slider` + `Text` pair sneaks in.
2. Typing the exact target value (e.g. `0.73`) and pressing return:
   value sticks (or rounds to nearest step — implementer's choice,
   documented in code).
3. Out-of-range typed values are clamped to `range` on commit.
4. Sliding the slider live-updates the textbox (every drag tick,
   not just on release).
5. The persisted JSON at `~/.mac-mlx/model-params/<model-id>.json`
   reflects the textbox-committed value, not just the slider value.

## Not in scope

- Snapshot tests for the visual change — SwiftUI snapshot tests
  aren't wired up in this repo today. Verification is by
  build-and-launch.
- Replacing Steppers with sliders, or vice versa, where the current
  control fits the value's nature (e.g. Max Tokens stays Stepper-
  led; no slider). This spec applies to controls that are *already*
  sliders or *being added* as sliders.
