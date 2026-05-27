# FEATURE: Wire sampling parameters through the Ollama HTTP handlers

**Status:** draft (not yet a GH issue)
**Parent:** [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
**Blocked by:** [sampler-surface-widen-generation-parameters.md](./sampler-surface-widen-generation-parameters.md)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift`
  — `OllamaChatRequest.Options` (~line 147) and
  `OllamaGenerateRequest.Options` (~line 158-160). Handlers at
  `:826-830` and the equivalent generate path.
- `MacMLXCoreTests/Server/HummingbirdServerTests.swift` (Ollama
  test cases)

---

## Task

Same shape as the OpenAI handler ticket, applied to Ollama's
`/api/chat` and `/api/generate` endpoints. Ollama nests sampling
controls under `options.*` instead of putting them at the top
level, and uses different field names. The internal mapping target
is the same widened `GenerationParameters`.

## Wire fields to handle

## Post-audit update (2026-05-27) — concrete plan

Audit confirms five engine-supported sampler controls + four
context sizes; `seed` and substring `stop` need handler-side or
upstream work. Mapping from Ollama's vocabulary to our internal
`GenerationParameters`:

| Ollama field | Handler action |
|---|---|
| `temperature` | already wired |
| `top_p` | already wired |
| `num_predict` | already wired → `params.maxTokens` |
| `top_k` | decode → `params.topK` |
| `min_p` | decode → `params.minP` |
| `repeat_penalty` | decode → `params.repetitionPenalty` *(Ollama's name)* |
| `repeat_last_n` | decode → `params.repetitionContextSize` *(Ollama's name)* |
| `frequency_penalty` | decode → `params.frequencyPenalty` |
| `presence_penalty` | decode → `params.presencePenalty` |
| `seed` | engine doesn't honour it natively. Same call as OpenAI handler — pick from parent epic's "Seed handling". |
| `stop` (array of strings) | substring matcher in this handler — same as OpenAI handler's "stop implementation note". Reuse the streaming-matcher utility added by the OpenAI ticket. |
| `num_ctx` | document as load-time setting; out of scope here |
| `mirostat`, `tfs_z`, `typical_p` | HTTP 400 (engine doesn't support) |

The internal `GenerationParameters` shape is identical regardless
of which wire vocabulary the client uses — the OpenAI and Ollama
handlers map onto the same struct.

## Why HTTP 400 instead of "ignore"

Same rationale as the OpenAI handler ticket: silent drops mislead
clients. For Ollama specifically, a popular path is
`OpenAIClient(base_url="http://localhost:8000/v1")` — those clients
already get the OpenAI handler. Clients hitting `/api/chat`
directly are Ollama-aware and will benefit most from explicit 400s
when they pass a field this build doesn't support.

## Implementation outline

1. Extend `OllamaChatRequest.Options` and
   `OllamaGenerateRequest.Options` with the new optional fields.
2. In each handler, after decoding `options`, map onto
   `GenerationParameters`. Use the audit's results to decide which
   are honoured.
3. For unsupported fields, return HTTP 400 with a body Ollama
   clients can parse (Ollama's error shape is
   `{"error": "<message>"}` — match that).
4. Keep the existing defaults
   (`temperature ?? 0.7`, `top_p ?? 0.95`, `num_predict ?? 2048`).

## Tests

In `HummingbirdServerTests` (Ollama suite):

1. **Legacy shape still works.** POST `/api/chat` with only
   `options.{temperature, top_p, num_predict}` — 200 as today.
2. **`seed` round-trip (only if audit confirms).** Two identical
   POSTs with `options.seed=42` — identical assistant text.
3. **`stop` array decode.** POST with
   `options.stop=["\n\n", "###"]` — engine receives the array.
4. **Unsupported field rejection.** POST with
   `options.mirostat=2` — HTTP 400 + body names `mirostat`.
5. **Ollama-named alias.** POST with `options.repeat_penalty=1.1`
   — engine sees `repetitionPenalty=1.1` (cross-name mapping
   verified).

## Acceptance

1. `swift test` clean.
2. Existing Ollama tests (`/api/chat` + `/api/generate` + their
   streaming variants) unchanged.
3. The OpenAI handler ticket and this one **must agree on
   `GenerationParameters` field semantics** — same field name on
   our struct regardless of which wire vocabulary the client uses.

## Risks

- **Default precedence between wire defaults and engine defaults.**
  Ollama's docs document default temperature `0.8` while OpenAI's
  is `1.0` and Mac-MLX picks `0.7` when neither is set. Don't
  change the existing `?? 0.7` precedence in this ticket — it's
  user-visible behaviour and a separate decision.
- **`stop` field name collision.** Ollama's `options.stop` and a
  potential future top-level `stop` could shadow each other.
  Decide on a precedence (Ollama always nests sampling controls
  under `options`, so this is unlikely to bite, but document).

---

## Decomposition

**GH issue:** [#6](https://github.com/buddhabelly/Mac-MLX/issues/6)
**Prereqs:** #4 (widened struct), ideally #5 lands first so the
shared `StopSequenceMatcher` exists.
**Cross-ticket coordination:** with #5 (OpenAI handler). **Reuse
`StopSequenceMatcher`** from #5 — do NOT fork. Coordination point:
both handlers must produce the **same `GenerationParameters` field
name** regardless of which wire vocabulary the client speaks
(`repeat_penalty` and `repetition_penalty` both end up as
`.repetitionPenalty`).

### Atomic sub-tasks

1. **Map Ollama `options.*` keys** → `GenerationParameters` fields
   — files: `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift`
   (Ollama handler block) — test: `options.repeat_penalty=1.1` →
   `GenerationParameters.repetitionPenalty=1.1`.
2. **Translate field aliases** (`num_predict` → `maxTokens`,
   `repeat_last_n` → `repetitionContextSize`) — files: same
   — test: each alias resolves to the canonical field; canonical
   names also accepted (forward-compat).
3. **Reject unsupported** (`mirostat`, `tfs_z`, `typical_p`) with
   Ollama-shape `{"error": "..."}` body — files: same — test: each
   unsupported field → 400 with field name in body.
4. **Reuse `StopSequenceMatcher`** for `options.stop` — files: same
   — test: ollama-shape stop list applies identically to the
   OpenAI handler's stop behaviour (fixture parity test).

### PR boundaries

One PR for sub-tasks 1–4. **Do not merge before #5** if the matcher
lives in #5's PR.

### Risks (decomp lens)

Ollama field-name churn upstream — pin to a documented Ollama
version in the test fixtures; comment links to the Ollama docs
revision the mapping is based on.
