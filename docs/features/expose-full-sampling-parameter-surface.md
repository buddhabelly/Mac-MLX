# FEATURE: Expose full sampling parameter surface (engine → HTTP wire → UI)

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift`
  (`GenerationParameters` struct — central bottleneck)
- `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift`
  (request shapes + `GenerationParameters` construction in OpenAI
   and Ollama handlers)
- `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift`
  (sampler config that gets handed to `mlx-swift-lm`)
- `macMLX/macMLX/Views/Chat/ParametersInspector.swift` (UI)
- Persistence in `ModelParametersStore` (so the new fields survive
  across launches per-model)
**Cross-refs:** `parameters-inspector-textbox-inputs.md` (sibling
ticket — applies to whichever new continuous-value rows we add)

---

## Problem

The whole stack today exposes only **four** generation parameters:
`temperature`, `top_p`, `max_tokens`, `stream`. This is true at every
layer:

- **`GenerationParameters` struct** has exactly these four fields and
  nothing else.
- **`HummingbirdServer`'s OpenAI `/v1/chat/completions` handler**
  parses `temperature`, `top_p`, `max_tokens`, `stream` and
  ignores any other field the client sent (no warning, no error —
  silent drop). Confirmed at `HummingbirdServer.swift:696-700`.
- **The Ollama `/api/chat` + `/api/generate` handlers** read the
  same four under `options.{temperature, top_p, num_predict}` plus a
  top-level `stream`. Same silent-drop behaviour at `:826-830`.
- **The Parameters Inspector** UI surfaces the same four + System
  Prompt + LoRA Adapter.

Real-world impact: tools written against OpenAI's spec (`frequency_penalty`,
`presence_penalty`, `seed`, `stop`) send those fields and assume they
take effect. They don't. Determinism via `seed` in particular is a
common requirement for benchmarks, evals, and repro — and silently
non-functional today.

Power users running sampling experiments (`top_k`, `min_p`,
`repetition_penalty`) can't tune them either through the GUI or the
HTTP server.

## Proposed solution

Widen `GenerationParameters` to expose the parameters that are
**actually supported by the underlying engine**, then thread each
through both HTTP handlers and (optionally) the Inspector. This is a
single contiguous change with no good intermediate stopping point —
exposing a field at one layer without another just creates new
silent-drop scenarios.

### Phase 0 — Audit (before any code change)

Verify what `mlx-swift-lm` actually accepts. Open
`Libraries/MLXLMCommon/Evaluate.swift` (or equivalent) in the SPM
checkout and enumerate the fields on `MLXLMCommon.GenerateParameters`
/ whatever struct `MLXSwiftEngine.generate(_:)` builds. The list
below is the *aspiration*; trim anything the engine doesn't actually
sample on.

### Phase 1 — Widen `GenerationParameters`

Add fields, all optional with sensible defaults so existing callers
and serialised JSON keep working (`decodeIfPresent` style, matching
`Settings` v0.6 audio fields):

| Field | Type | Default | Notes |
|---|---|---|---|
| `topK` | `Int?` | `nil` (no cap) | Common sampler control |
| `minP` | `Double?` | `nil` | Newer sampler; depends on engine support |
| `repetitionPenalty` | `Double?` | `nil` (= 1.0) | Already a sampler hook in mlx-swift-lm last I checked |
| `repetitionContextSize` | `Int?` | `nil` | Window for the above |
| `frequencyPenalty` | `Double?` | `nil` (= 0) | OpenAI spec compatibility |
| `presencePenalty` | `Double?` | `nil` (= 0) | OpenAI spec compatibility |
| `seed` | `UInt64?` | `nil` | Determinism. Critical for benchmarks. |
| `stop` | `[String]` | `[]` | Stop sequences; engine-side stopping criterion |

Backward-compat decode is mandatory — pre-v0.6 saved
`~/.mac-mlx/model-params/*.json` files must decode unchanged with
the new fields as `nil`/empty.

### Phase 2 — Wire HTTP handlers

In `HummingbirdServer.swift`:

- Extend `ChatCompletionsRequest` (the OpenAI shape) to decode the
  new fields. The OpenAI spec covers `frequency_penalty`,
  `presence_penalty`, `seed`, `stop`, `top_logprobs`, `n`, etc. — we
  decode the ones we actually map.
- Extend `OllamaChatRequest.Options` + `OllamaGenerateRequest.Options`
  similarly. Ollama's vocabulary: `top_k`, `repeat_penalty`,
  `repeat_last_n`, `seed`, `stop`, `frequency_penalty`,
  `presence_penalty`, `min_p`. Map them to the same underlying
  `GenerationParameters` fields.
- Both handlers construct `GenerationParameters` with the new fields
  populated. Document precedence rules where the same concept has
  different names (`repeat_penalty` vs `repetition_penalty` etc.).

### Phase 3 — Wire `MLXSwiftEngine`

The engine actor builds an `MLXLMCommon.GenerateParameters` (or
whatever the current API is) from our `GenerationParameters`. Add
the fields. The hard part is determinism (`seed`) — confirm
mlx-swift-lm honours a seed in its random number generator, and
that the seed-to-RNG-state path doesn't have hidden global state
that defeats reproducibility under concurrent generations.

### Phase 4 — Surface in UI (optional, can be a follow-up ticket)

Add Inspector rows for the high-value ones — at minimum `top_k`,
`repetition_penalty`, `seed`. The sibling ticket
`parameters-inspector-textbox-inputs.md` covers the slider-with-
textbox pattern these should follow. `frequency_penalty` /
`presence_penalty` / `min_p` could be parked behind an "Advanced"
disclosure group to keep the default Inspector UX uncluttered.

`stop` sequences are awkward to UI-fy (chip-list editor?) — leave for
a later ticket if not trivial.

## Scope

In scope for this ticket:

- [ ] Phase 0 audit — write findings inline at the top of this file.
- [ ] Phase 1: widen `GenerationParameters` (with back-compat decode +
      test).
- [ ] Phase 2: HTTP wire-up for both OpenAI and Ollama handlers.
- [ ] Phase 3: engine wiring.
- [ ] Integration test: hit `/v1/chat/completions` with `seed=42`
      twice, assert identical outputs (only meaningful if Phase 0
      confirms mlx-swift-lm honours seed).

Out of scope (separate tickets if wanted):

- UI exposure of the new fields (Phase 4). The chat works fine with
  defaults; HTTP API surface is the higher-leverage win.
- `n > 1` (multiple sampled responses per request) — needs deeper
  engine changes.
- `logprobs` / `top_logprobs` — these need the engine to surface
  per-token log probabilities, which is a separate plumbing item.
- Per-model defaults that override the global defaults (e.g. some
  models want low temperature by spec).

## Acceptance

1. `swift test` clean across the widened `GenerationParameters`
   round-trip tests (encode → decode parity, legacy-JSON decode
   without the new keys).
2. `curl -s POST /v1/chat/completions -d '{…, "seed": 42}'` twice
   returns byte-identical assistant text (assumes Phase 0 audit
   confirmed seed support).
3. `curl -s POST /v1/chat/completions -d '{…, "frequency_penalty": 0.5}'`
   no longer silently drops the field — either it takes effect or
   it returns a clear 400 saying "not supported in this version".
4. No regressions in `HummingbirdServerTests` or
   `ModelParametersStoreTests`.

## Risks / unknowns

- mlx-swift-lm's actual sampler surface may not cover all of the
  above. If `seed` isn't honoured, Phase 0 should document that and
  Phase 2 should return 400 on `seed` rather than silently drop it.
- `frequency_penalty` and `presence_penalty` are OpenAI's
  reformulation of `repetition_penalty` — they're *not* the same
  math. Don't map them onto repetition_penalty silently; if the
  engine doesn't support them, return 400.
- Determinism is harder than it looks under concurrent requests —
  if the engine shares an RNG across generations, `seed` from one
  request can affect another. May need per-request RNG isolation,
  which is non-trivial.
