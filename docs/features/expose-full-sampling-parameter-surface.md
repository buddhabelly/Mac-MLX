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
dropped:

- `top_k`
- `min_p`
- `repetition_penalty` + `repetition_context_size`
- `frequency_penalty` *(OpenAI spec; distinct from repetition_penalty)*
- `presence_penalty` *(OpenAI spec)*
- `seed` *(determinism)*
- `stop` *(stop sequences)*

The exact subset depends on what mlx-swift-lm 3.31.3 actually
honours — that determination is **child #1** below.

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
