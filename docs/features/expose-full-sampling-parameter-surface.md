# EPIC: Expose full sampling parameter surface

**Status:** parent / epic (not implemented as a single PR — see child
tickets)
**Branch:** `docs/improve-parameters-inspector` carries the planning
docs. Implementation lands on per-child branches.

---

## Problem

Mac-MLX exposes only **four** generation parameters at every layer
(`temperature`, `top_p`, `max_tokens`, `stream`):

| Layer | File | Surface today |
|---|---|---|
| Engine boundary | `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift:48-65` | 4 fields |
| OpenAI HTTP handler | `HummingbirdServer.swift:696-700` | same 4 |
| Ollama HTTP handler | `HummingbirdServer.swift:826-830` | same 4 |
| Parameters Inspector | `ParametersInspector.swift` | same 4 + System Prompt + LoRA |

Clients sending OpenAI-spec parameters that aren't in this set
(`seed`, `frequency_penalty`, `presence_penalty`, `stop`) get them
**silently dropped** at the request decoder. Determinism via `seed`
in particular is required for evals, benchmarks, and repros — and
non-functional today with no warning to the caller.

Power users running sampling experiments can't tune `top_k`, `min_p`,
`repetition_penalty` through any interface.

## Outcome

After all children land, the following parameters are honoured
end-to-end (UI ↔ HTTP ↔ engine) OR explicitly refused with HTTP 400
when the underlying engine can't support them — but never silently
dropped.

### Post-audit (2026-05-27) — verdict per parameter

| Parameter | Engine support? | Plan |
|---|---|---|
| `top_k` | ✓ | Wire end-to-end |
| `min_p` | ✓ | Wire end-to-end |
| `repetition_penalty` + `repetition_context_size` | ✓ | Wire end-to-end (multiplicative math) |
| `frequency_penalty` + `frequency_context_size` | ✓ | Wire end-to-end (OpenAI-spec additive math, distinct from repetition_penalty) |
| `presence_penalty` + `presence_context_size` | ✓ | Wire end-to-end (OpenAI-spec, additive, idempotent per unique token) |
| `seed` | **✗** — no `GenerateParameters` field, no public injection API | See "Seed handling" below — three options, none zero-cost |
| `stop` (substring sequences) | **✗** — engine stops on token IDs only | Implement HTTP-handler-side as a streaming substring matcher with early `AsyncStream` termination. Engine-side is not an option in 3.31.3. |

Full audit + line citations: [sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md).

### Seed handling — pick one

Audit confirmed per-request RNG isolation holds (samplers use a
TaskLocal `withRandomState` scope), but the RNG is **time-seeded
per sampler instance** with no public injection point. Three real
paths:

1. **Accept-but-ignore with a documented caveat.** API surface
   matches OpenAI's; behaviour is non-deterministic; the docs and
   the request 200 response say so.
2. **Custom sampler workaround.** Build a `LogitSampler` that wraps
   `MLXRandom.RandomState(seed: …)`, route through the explicit-
   sampler `TokenIterator` overload at `Evaluate.swift:616-637`.
   `GenerateParameters.processor()` still supplies the penalty
   chain unchanged. **Local-only; no upstream PR needed.**
3. **File an upstream PR** to add `seed: UInt64?` to
   `GenerateParameters` + thread to `TopPSampler.init` /
   `CategoricalSampler.init`. Pin a fork until accepted.

Recommended: **(2) for v0.6**, **(3) as a parallel upstream PR**
that lets us un-fork later.

## Child tickets

Order matters: each child after the audit can land independently,
but the audit blocks everything else.

1. **[sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md)** —
   Phase 0. Confirm which sampler parameters mlx-swift-lm 3.31.3
   actually accepts. Trims the aspirational list above to a real
   list. **Blocks all other children.**
2. **[sampler-surface-widen-generation-parameters.md](./sampler-surface-widen-generation-parameters.md)** —
   Phase 1 + 3. Widen `GenerationParameters` (with backward-compat
   decode) and thread the new fields through `MLXSwiftEngine` to
   the underlying sampler.
3. **[sampler-surface-openai-handler.md](./sampler-surface-openai-handler.md)** —
   Phase 2a. Decode the new fields on `/v1/chat/completions`
   request bodies; reject (HTTP 400) any audit-confirmed-unsupported
   field rather than silently drop.
4. **[sampler-surface-ollama-handler.md](./sampler-surface-ollama-handler.md)** —
   Phase 2b. Same for `/api/chat` and `/api/generate` under
   `options.*`.
5. **[sampler-surface-inspector-ui.md](./sampler-surface-inspector-ui.md)** —
   Phase 4. Surface the high-value fields in the Parameters
   Inspector. **Must follow the spec at
   [parameters-inspector-textbox-inputs.md](./parameters-inspector-textbox-inputs.md)**
   — any new continuous-value row gets a textbox alongside the
   slider.

## Cross-cutting spec (not a deliverable)

[parameters-inspector-textbox-inputs.md](./parameters-inspector-textbox-inputs.md)
defines how slider rows in the Parameters Inspector are
constructed. It is referenced by child #5 and any future UI work
that adds a continuous-value control.

## Out of scope (separate epics if pursued)

- `n > 1` (multiple sampled responses per request) — needs deeper
  engine changes.
- `logprobs` / `top_logprobs` — needs per-token log-probability
  surfacing from the engine.
- Per-model default overrides (e.g. some models ship recommended
  decoding configs).
- Streaming reasoning content separation (issue #30 already covers
  this).

## Risks

- **Engine doesn't honour `seed` under concurrent generations.**
  mlx-swift-lm may have a shared RNG; reproducibility may require
  per-request RNG isolation. Surfaced as a risk on child #2 and an
  acceptance test on child #3.
- **`frequency_penalty` / `presence_penalty` math differs from
  `repetition_penalty`.** Don't map one onto the other silently.
  If the engine doesn't support OpenAI's formulation, the OpenAI
  handler must 400 those fields, not coerce them.
- **Wire-format ambiguity between OpenAI and Ollama.** Same concept,
  different names (`repeat_penalty` vs `repetition_penalty`,
  `num_predict` vs `max_tokens`). Map each handler's vocabulary
  onto the same internal struct; document the mapping in each
  handler's ticket.
