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

Ollama's `options` object accepts (from the Ollama docs):

| Ollama field | Maps to | Notes |
|---|---|---|
| `temperature` | `params.temperature` | already wired |
| `top_p` | `params.topP` | already wired |
| `num_predict` | `params.maxTokens` | already wired |
| `top_k` | `params.topK` | new — only if audit confirms |
| `min_p` | `params.minP` | new |
| `repeat_penalty` | `params.repetitionPenalty` | **note: Ollama's name** |
| `repeat_last_n` | `params.repetitionContextSize` | new |
| `seed` | `params.seed` | new |
| `stop` | `params.stop` | new — array of strings in Ollama |
| `frequency_penalty` | `params.frequencyPenalty` | new — if audit confirms |
| `presence_penalty` | `params.presencePenalty` | new — if audit confirms |
| `num_ctx` | out of scope (context window is a load-time setting) | document but don't accept |
| `mirostat`, `tfs_z`, `typical_p` | out of scope (not in mlx-swift-lm AFAIK) | HTTP 400 |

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
