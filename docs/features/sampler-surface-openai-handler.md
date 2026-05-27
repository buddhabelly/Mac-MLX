# FEATURE: Wire sampling parameters through the OpenAI HTTP handler

**Status:** draft (not yet a GH issue)
**Parent:** [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
**Blocked by:** [sampler-surface-widen-generation-parameters.md](./sampler-surface-widen-generation-parameters.md)
(can't pass fields the internal struct doesn't have)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift`
  — `ChatCompletionsRequest` struct + the `/v1/chat/completions`
  handler around line 696
- `MacMLXCoreTests/Server/HummingbirdServerTests.swift`

---

## Task

The OpenAI `/v1/chat/completions` request shape supports many
parameters Mac-MLX currently doesn't decode. Decode the ones the
audit confirmed and propagate them into the engine-side
`GenerationParameters`. Reject (HTTP 400) the ones the audit ruled
out — silently dropping them is what the current behaviour does and
what this ticket exists to fix.

## Wire fields to handle

## Post-audit update (2026-05-27) — concrete plan

Audit at
[sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md):

| Wire field | Handler action |
|---|---|
| `temperature`, `top_p`, `max_tokens`, `stream` | already wired, unchanged |
| `top_k` | decode → `params.topK` |
| `min_p` *(some OpenAI-compatible servers expose this)* | decode → `params.minP` |
| `frequency_penalty` | decode → `params.frequencyPenalty` (engine supports) |
| `presence_penalty` | decode → `params.presencePenalty` (engine supports) |
| `seed` | **engine doesn't honour it natively** — pick per epic's "Seed handling" decision. Recommended: 200 + ignore for v0.6, document in response metadata if there's a clean way; or 400 with a clear message. Do **not** silently drop. |
| `stop` (string or array) | **engine has no stop-sequence support** — implement in this handler as a streaming substring matcher: buffer outgoing text, match against each provided substring, early-terminate the `AsyncStream` consumer when matched. Decode as `String` *or* `[String]` (OpenAI accepts both). Engine-side `extraEOSTokens` only handles **single-token** strings via tokenizer lookup — useful for `<\|im_end\|>` but not arbitrary substrings. |
| `top_logprobs` / `logprobs` | always HTTP 400 (out of scope this epic) |
| `n > 1` | always HTTP 400 (out of scope this epic) |
| `tools` / `function_call` | leave alone — covered by MCP path |

### `stop` implementation note

Engine emits `AsyncThrowingStream<GenerateChunk, Error>`. The
handler wraps that consumer in a new stream that:

1. Maintains a sliding text buffer (length = max stop-string length).
2. After each chunk, scans the buffer for any stop substring.
3. On match: truncates the chunk *up to* the match start, yields
   the truncated piece, calls `continuation.finish()`, then closes
   the upstream task (`onTermination` at `Evaluate.swift:1763-1767`
   cancels the engine task — ~few-ms continued work is acceptable
   per the audit).

Counts as Mac-MLX-side feature; doesn't need anything from the
widening ticket beyond the existing `GenerateRequest` plumbing.

## Why HTTP 400 instead of "ignore"

Today the handler accepts unknown fields, drops them, and returns a
200. Clients can't tell their `seed=42` had no effect. The minimum
change to make the API honest:

```swift
// In ChatCompletionsRequest decoder — after the supported fields:
if values.contains(.frequencyPenalty) && !engineSupportsFrequencyPenalty {
    throw HTTPError(.badRequest, message:
        "frequency_penalty is not supported by this build. " +
        "See docs/features/expose-full-sampling-parameter-surface.md")
}
```

(Choose a real error shape that matches the rest of the file's
conventions; the snippet is illustrative.)

## Implementation outline

1. Add the new optional fields to `ChatCompletionsRequest`. Decode
   `stop` as either a `String` or `[String]` (OpenAI accepts both).
2. In the handler, after decoding, check unsupported-field
   presence and 400 with a clear message. Don't accumulate multiple
   400s into one error — first unsupported field, return.
3. For supported fields, map onto `GenerationParameters` and
   construct the `GenerateRequest` as today.
4. Keep the existing default behaviour for clients sending only the
   four legacy fields (temperature/top_p/max_tokens/stream) —
   regression risk is the main thing to guard against.

## Tests

In `HummingbirdServerTests`:

1. **Legacy-shape request still works.** POST with only
   temperature/top_p/max_tokens — assert 200 + token stream as
   today.
2. **`seed` round-trip (only if audit confirms support).** Two
   identical POSTs with `seed=42` — assert identical assistant
   text in the response.
3. **Unsupported field rejection.** POST with
   `{"frequency_penalty": 0.5}` (assuming audit says unsupported)
   — assert HTTP 400 + body mentions `frequency_penalty`.
4. **`stop` as both string and array.** Assert both decode.

## Acceptance

1. `swift test` clean; new tests pass.
2. Existing `chatCompletionsNonStreaming` /
   `chatCompletionsStreaming` tests in
   `HummingbirdServerTests` are unchanged.
3. **No silent-drop behaviour for any wire-known field.** Either it
   takes effect or the request 400s.

## Risks

- **Ollama clients hitting `/v1/chat/completions`.** Some Ollama
  setups proxy through OpenAI-shape clients. Make sure the
  Ollama-specific `options.*` wrapper isn't decoded here — that's
  the Ollama handler's job in the sibling ticket.
- **Streaming SSE error shape.** If the rejection happens after
  the streaming response started, we need to send an SSE `error`
  event, not a regular HTTP 400. Validate at parse time (before
  starting the stream) to avoid this.
