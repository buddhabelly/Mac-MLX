# B-029: OpenAI-compatible API hangs on /v1/chat/completions

**Status:** investigated (no fix applied)
**GH issue:** https://github.com/magicnight/Mac-MLX/issues/29
**Investigation date:** 2026-05-27
**Investigator:** delegated background subagent

---

## Symptom (from the GH issue)

The OpenAI-compatible API server is reachable, reports a model loaded,
and answers small "control" prompts (`{"content":"OK","max_tokens":4}`)
normally. A second, slightly larger non-streaming prompt
(`{"content":"Reply with exactly OK","max_tokens":8,"stream":false}`)
hangs until the client times out: no response body, zero bytes received,
no error.

The reporter notes that **GPU utilization stays at ~80–90% during the
hang**. That observation is decisive — a pure lock-without-work
deadlock would leave the GPU idle. Something *is* computing; the wire
just never sees the result.

## Reproduction conditions (per the issue)

| Field | Value |
|---|---|
| macMLX version | 0.3.6 (confirmed by `/v1/status`) |
| macOS | 26.4.1 (25E253) |
| Hardware | Mac14,6, M2 Pro/Max/Ultra (Apple Silicon) |
| Model | `Qwen3-32B-4bit` |
| Endpoint | `POST /v1/chat/completions`, `stream: false` |
| Client | `curl -m 120` |
| Health probes | `/v1`, `/v1/health`, `/v1/models`, `/v1/status` all return 200 with the loaded model visible |
| Control request | 4-token reply with `content:"OK"` returns normally |
| Failing request | 8-token reply with `content:"Reply with exactly OK"` hangs |

## Version timeline check

The generation-serialization lock cited below was introduced in commit
`33a59c5` ("fix(server): serialise generation to protect MLX engine
state"). `git tag --contains 33a59c5` reports `v0.3.6, v0.3.7, v0.5.0,
v0.5.1` — so the reporter's binary (v0.3.6) **does** contain the lock,
and the lock-amplifier framing below is in scope for their crash.

## Hypotheses tested

| # | Hypothesis | Evidence FOR | Evidence AGAINST | Verdict |
|---|---|---|---|---|
| H1 | Generation-lock deadlock — acquire happens, release path missing on some exit branch | `acquireGenerationLock`/`releaseGenerationLock` exists at `HummingbirdServer.swift:243` and `:256`; all six handler sites (lines 864, 890, 1004, 1023, 1148, 1209) use `defer { Task { … releaseGenerationLock() } }`; release IS reached on normal exit and on `catch` paths | The lock cannot deadlock against itself within one request — it's a binary semaphore the same task acquires once. Release IS in `defer` everywhere I traced. GPU at 80–90% is incompatible with a pure deadlock. | unlikely as the *trigger*; **likely as the amplifier** |
| H2 | `await engine.generate(genRequest)` warnings = no actor hop, off-actor iteration corrupts state | `generate(_:)` is declared `nonisolated` in `InferenceEngine.swift:45`, so the `await` compiles to a no-op (compiler warning is correct). Iteration of the returned `AsyncThrowingStream` happens outside the engine actor. | The engine acknowledges this and runs the actual work inside `container.perform { … }` (an actor) — see `MLXSwiftEngine.swift:283, 522, 583`. The server-side lock is the *explicit* mitigation for the off-actor iteration. The warning is cosmetic and unrelated. | not the cause |
| H3 | Streaming SSE body never starts writing | Reporter's request is `stream: false` — it never enters `streamingChatResponse`. Goes through `nonStreamingChatResponse` (line 1145), which collects the full text before responding. | n/a — irrelevant to this report | not applicable |
| H4 | Cold-swap path holds the wrong lock and stalls generation | Cold-swap uses a *separate* serialiser, `loadInFlight: Task<Void, Error>?` (`HummingbirdServer.swift:226, 1100–1142`), not the generation lock. Reporter's `/v1/status` already shows `Qwen3-32B-4bit` loaded, so `ensureModelLoaded` returns early at line 1110 (`engine.loadedModel?.id == requestedID`) and never touches `loadInFlight`. | n/a | not the cause |
| H5 | KV cache corrupted by an earlier failed generation; new requests hit a bad state | `priorCache` is opt-in (`PromptCacheStore.get(priorKey)` returns nil on miss). A cache hit reuses a `[KVCache]` reference and the iterator mutates it in place (`MLXSwiftEngine.swift:556–564`). If a prior generation crashed mid-stream, the in-memory `workingCache` reference is *not* written back to the store (the `put` only happens after the loop exits cleanly), so a half-mutated cache wouldn't escape. | The control prompt ("OK") would also hit a partially-corrupted KV cache, and it succeeds. Cache-corruption-from-prior-fail does not explain "small works, big hangs." | unlikely |
| H6 | A previous in-flight generation is still computing; the reporter's request is parked on `generationLocked` | GPU is at 80–90% — something is computing. The reporter sends two requests in sequence in their repro; the second one's "hang" could be the first not having finished yet. The lock is FIFO and unbounded. | The reporter says the control (small) prompt "returns normally" before issuing the failing one, so the control's lock should have released. Unless the first request finished writing the HTTP response but the iterator's *post-loop* path (cache save) is still running on the actor, holding the lock. | possible (see analysis below) |
| H7 | MLX-side stream stall — `for await event in stream` never receives a terminal `.info` event for this prompt/model combination | GPU staying at 80–90% means MLX is mid-decode. If the underlying `MLXLMCommon.generateTokens` iterator gets stuck (or simply takes longer than `curl -m 120` allows for a 32B-4bit model with first-token + warm-up), the holder's `for await` loop blocks. | mlx-swift-lm 3.31.3 generation of an 8-token reply on a 32B-4bit model normally completes in well under 120 s once warmed up; cold first generation can exceed that. | plausible primary trigger |

## Most likely root cause

A stalled or slow first generation under the holder of
`generationLocked` is being amplified by the server's unbounded,
diagnostic-free generation serialiser, so every subsequent request
appears to "hang" identically. The lock is the **amplifier**; the
trigger is most likely either (a) the previous generation still
running (cold first-token latency on a 32B-4bit model exceeds the
client's `curl -m 120`) or (b) an upstream MLX stream that never
yields a terminal `.info` event for this specific prompt.

Supporting evidence:

- **GPU at 80–90% rules out a pure lock-only deadlock.** Something
  *is* computing — see H6/H7.
- **`generationLocked` is a FIFO binary semaphore with no timeout and
  no diagnostic.** `acquireGenerationLock()` at
  `HummingbirdServer.swift:243–252` parks waiters in
  `generationWaiters: [CheckedContinuation<Void, Never>]` and never
  logs the wait, never yields a position, never returns 503. From the
  outside, "queued behind a slow generation" and "server frozen" are
  indistinguishable.
- **The release path is fire-and-forget.** Every exit site uses
  `defer { Task { [weak self] in await self?.releaseGenerationLock() } }`
  (lines 865, 897, 1005, 1030, 1149, 1218). This is correct on normal
  exit and on `catch`, but it **cannot fire if the holder's
  `for try await chunk in stream` never terminates** — which is
  exactly what happens when MLX stalls. A stuck holder = an
  indefinitely parked queue.
- **`withCheckedContinuation` is not cancellation-aware**
  (`HummingbirdServer.swift:248`). A waiter whose client disconnects
  during the wait leaks its continuation into `generationWaiters`.
  When release pops it, the resumed-but-cancelled task hits its next
  `try await`, throws, and the lock cascades to the next victim — but
  any state observation that depended on knowing the queue is now
  off-by-one.
- **`nonStreamingChatResponse` collects the full reply before
  responding** (lines 1158–1168). Until the stream completes, zero
  bytes go on the wire. This is *why* the symptom is "0 bytes
  received" rather than partial output.
- **The off-actor iteration justification for the lock is real.**
  `MLXSwiftEngine.runLLMGeneration` creates the stream inside
  `container.perform { … }` (`MLXSwiftEngine.swift:521–532`) but
  iterates it at line 540 *outside* the `perform` closure. So the
  ModelContainer's own actor scoping does not cover the duration of
  iteration, and a server-level lock or moral equivalent is required.
- **Version match.** Lock commit `33a59c5` is tagged in v0.3.6 (per
  `git tag --contains`), so the reporter's 0.3.6 binary has this code.

## Proposed fix

Layered — pick at least the first two:

1. **Add bounded wait + diagnostic to `acquireGenerationLock`.**
   - Take an optional `timeout: Duration` (default e.g. 60 s).
   - On timeout, return `503 Service Unavailable` with
     `Retry-After: <queue_estimate>` and an OpenAI-style error body
     (`code: "server_busy"`).
   - Log every acquire / release at `.debug` and every timeout-eviction at `.warning`, scoped to `category: .http`. The reporter has no way to distinguish "frozen" from "queued" today; one log line fixes that.

2. **Make the waiter cancellation-aware.** Wrap the
   `withCheckedContinuation` in
   `withTaskCancellationHandler { … } onCancel: { … }`, drop the
   waiter from `generationWaiters` on cancel, and resume the
   continuation with a `Cancellation` sentinel so the caller can
   bail. Today, a cancelled client leaves a phantom waiter in the FIFO,
   leading to subtly mis-attributed dequeues.

3. **Wrap `for try await chunk in stream` in a watchdog.** If no
   chunk arrives within e.g. 30 s, throw an `EngineError.stalled`
   so the defer's release fires and the queue unblocks. Today, an MLX
   stall is fatal to the entire server, not just to one request.

4. **(Investigation) Confirm the lock is necessary at all.** Audit
   whether `MLXLMCommon.generateTokens` mutates ModelContainer-actor
   state past the `perform { … }` boundary, or whether the lock can
   be moved into the engine — making it composable with the cache,
   the multi-engine coordinator (v0.4+), and the GUI inference path
   too. Document this in `.claude/architecture.md`.

5. **(UX, optional)** Surface "another generation is in progress —
   waiting" as an in-flight Server-Sent Event keepalive on streaming
   requests, so the client doesn't see a TCP-level silence.

Regression test:

- Spin up `MLXSwiftEngine` with a stub that drops a single token then
  hangs forever. Issue two concurrent `POST /v1/chat/completions`
  requests. Assert the second one returns `503 server_busy` within
  the timeout window rather than hanging.
- Issue a `POST /v1/chat/completions`, cancel the client mid-wait,
  assert `generationWaiters.count` returns to its pre-request value.

## Risks of the fix

- **503 + Retry-After is a contract change.** OpenAI's API does
  emit 503 under high load, so clients that follow standard retry
  rules will adapt; clients that hard-code "if not 200, blow up" will
  surface the queue rather than swallow it. That is the intended
  behaviour — better a loud 503 than a silent hang — but it counts as
  a behaviour change worth flagging in the changelog.
- **Cancellation-aware waiter requires careful audit of resume
  semantics.** `CheckedContinuation` must be resumed exactly once; a
  cancel-path that races with the FIFO wake-up must use a flag to
  decide which side wins. Easy to get wrong; needs tests.
- **Watchdog adds a tunable.** A too-aggressive timeout will fail
  legitimately-slow generations (cold first token on a 32B model can
  exceed 30 s); a too-lax one re-introduces the symptom. Default
  should be conservative (60–120 s) and documented in
  `~/.mac-mlx/settings.json`.
- **Auditing whether the lock can move into the engine** is a
  multi-day investigation — defer to a separate ticket if not done as
  part of the fix.

## Followups

Other latent issues noticed while investigating:

- **`HummingbirdServer.handleStatus` does not expose lock state.**
  A future `/v1/status` field like `"in_flight_requests": N,
  "queue_depth": M` would make this class of bug self-diagnosing.
- **`PromptCacheStore.put` is called only after the stream
  terminates cleanly** (`MLXSwiftEngine.swift:561`). Generations that
  are torn down by a cancelled stream waste their prefill work — every
  cancelled request forces the next one through cold prefill, which
  is exactly the scenario most likely to *cause* the next request to
  exceed the client's timeout. A "checkpoint cache every N tokens"
  policy would soften this.
- **`incrementTokens` is called on a fire-and-forget `Task`** inside
  the response-body closure (`HummingbirdServer.swift:924, 947, 1054,
  1072, 1256`). Token counters can race with `handleStatus` reads.
  Not a hang, but a telemetry-accuracy issue.
- **The `await engine.generate(genRequest)` compiler warnings**
  (lines 867, 892, 1007, 1025, 1152, 1211) are noise — the protocol
  declares `generate` as `nonisolated`, so the `await` is redundant
  but harmless. Either drop the `await` from those six call sites or
  re-isolate `generate` to the actor (breaking change). Tidy-up
  ticket, not a bug.
- **Cold-swap does not invalidate the prompt cache.** Loading a
  different model leaves `promptCacheStore` populated with entries
  keyed under the previous `modelID`. `PromptCacheKey` includes
  `modelID` in its hash so reuse is impossible, but disk and memory
  accumulate stale entries. Minor — flagged for a separate housekeeping
  pass.
