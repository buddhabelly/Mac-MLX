# FEATURE: Audit mlx-swift-lm's sampler parameter surface

**Status:** draft (not yet a GH issue)
**Parent:** [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
**Blocks:** all other children of the parent epic. Trims the
aspirational parameter list to the real one.

---

## Problem

The parent epic proposes exposing `top_k`, `min_p`,
`repetition_penalty`, `repetition_context_size`,
`frequency_penalty`, `presence_penalty`, `seed`, and `stop` through
Mac-MLX. We don't yet know which of these mlx-swift-lm 3.31.3
actually honours. Wiring a UI/HTTP field for a parameter the engine
ignores is worse than not exposing it — it's a silent lie.

## Task

Read the mlx-swift-lm SPM checkout at
`MacMLXCore/.build/checkouts/mlx-swift-lm` (or the Xcode SPM
checkout, same content). For each parameter in the parent list,
determine:

1. **Is it a field on `MLXLMCommon.GenerateParameters` (or
   whatever the current sampler-config struct is) in 3.31.3?**
2. **Does the sampling loop in `MLXLMCommon` (or
   `Libraries/MLXLLM/*`) actually consume it?** (Field presence
   alone doesn't mean it takes effect — check the call sites.)
3. **For `seed`: is there per-request RNG isolation, or a process-
   wide / actor-wide RNG that would defeat reproducibility under
   concurrent generations?** This question matters more than the
   others; flag it loudly.

The investigation does not modify code. Deliverable is a findings
section appended to the bottom of this ticket file (or written as a
new section in the parent epic — pick whichever the implementer
prefers; both are committable).

## Findings template

```markdown
## Findings (mlx-swift-lm 3.31.3, audited YYYY-MM-DD)

| Parameter | Supported? | Field location | Notes |
|---|---|---|---|
| top_k | ✓ / ✗ | `…GenerateParameters.swift:NN` or "n/a" | |
| min_p | | | |
| repetition_penalty | | | |
| repetition_context_size | | | |
| frequency_penalty | | | (likely ✗ — not in the MLX family) |
| presence_penalty | | | (likely ✗ — not in the MLX family) |
| seed | | | per-request isolation? share with concurrent gens? |
| stop | | | engine-side stopping criterion vs HTTP-handler-side string match? |
```

## Acceptance

1. Every row in the table is filled with a concrete answer (not "?").
2. For `seed`: an explicit note on whether reproducibility holds
   under concurrent generations, and if not, what would be needed
   to make it hold (e.g. per-request RNG seeded from the request's
   `seed`, isolated from other requests).
3. For each `✗`, the parent epic and the relevant child tickets
   below are updated to either (a) drop the field entirely, or
   (b) keep it but specify HTTP 400 behaviour on the wire.

## Out of scope

- Implementing anything. This ticket is purely investigative.
- Cataloguing mlx-swift-lm parameters Mac-MLX doesn't want to
  expose (e.g. `logitBias`, custom samplers). Stick to the parent's
  list.

## Time estimate

30–60 min for someone with the mlx-swift-lm checkout already
indexed in Xcode.
