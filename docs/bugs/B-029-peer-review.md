# B-029 Peer Review (2026-05-27)

**Reviewer:** delegated falsification agent
**Reviewing:** docs/bugs/B-029-openai-api-hangs.md
**Method:** falsification — read each cited file/line, tried to break each load-bearing claim, considered five alternative hypotheses.
**Constraints honoured:** read-only, no source mutation, no `swift test`/`swift build`, branch left on `docs/improve-parameters-inspector`.

---

## Verdict

**Partially agree, high confidence on the amplifier diagnosis, low-medium confidence on the named trigger.** The code-level claims about `generationLocked`, the off-actor iteration, and the non-streaming collect-then-respond pattern are all verified at the exact cited file:line locations. The bug-doc's framing of "cold first-token latency" as the most likely trigger is the weakest link — it does not fit the reporter's evidence that the small "OK" prompt returned normally just before the hang. Two minor framings about cancellation behaviour are imprecise but not wrong in direction.

## Claim-by-claim audit

### Claim 1: "`generationLocked` is a FIFO binary semaphore with no timeout, no log line, no fallback"

- **What I verified:** `HummingbirdServer.swift:237-263`. State is `private var generationLocked: Bool = false` (line 237) + `private var generationWaiters: [CheckedContinuation<Void, Never>] = []` (line 238). `acquireGenerationLock` (243-252) has no timeout parameter and no logging. `releaseGenerationLock` (256-263) has no logging and no diagnostic. FIFO is enforced by `generationWaiters.removeFirst()` at line 258. Six call sites match the doc exactly: 864, 890, 1004, 1023, 1148, 1209.
- **What I tried to falsify it with:** Looked for a sibling `Logger`/`LogManager` call in or around the acquire/release pair; none. Looked for a Hummingbird-middleware-level timeout that could cap request duration; the handler is inside `router.post("/v1/chat/completions")` (line 483) with no surrounding `.timeout(...)` middleware. Looked for a `503` early-return anywhere in the acquire path; absent.
- **Verdict:** **confirmed**.
- **Notes:** The lock IS exactly as described — undiagnosed, untimed, unfallback-able.

### Claim 2: "Lock release uses `defer { Task { … } }` — fire-and-forget, doesn't fire if `for try await chunk in stream` never terminates"

- **What I verified:** Lines 1149 and 865/1005/1149 all use `defer { Task { [weak self] in await self?.releaseGenerationLock() } }`. Lines 897/1030/1218 use `defer { Task { await server.releaseGenerationLock() } }`. In every case, the release is scheduled by a `Task` inside `defer`, so:
  1. The `defer` fires only when the enclosing function exits — by `return`, `throw`, or fall-through.
  2. If the `for try await chunk in stream` loop never iterates to completion and no error propagates, the function never exits, the defer never fires, the lock stays held forever.
- **What I tried to falsify it with:** Looked for a watchdog wrapping `for try await chunk in stream` — none in non-streaming, streaming, or Ollama paths. Looked for a `withTimeout` / `Task.timeout` wrapper — none. Considered whether `MLXLMCommon.generateTokens` returns a stream that internally enforces `maxTokens` — yes it does, but only via emitting a `.info(GenerateCompletionInfo)` event that the engine's own `for await event in stream` (`MLXSwiftEngine.swift:540`) loop handles. If the underlying MLX iterator never emits this event for whatever reason, the engine loop never exits, the AsyncThrowingStream never finishes, and the server-side `for try await chunk in stream` blocks forever.
- **Verdict:** **confirmed**.
- **Notes:** This is the load-bearing amplifier claim and it survives scrutiny.

### Claim 3: "`acquireGenerationLock` uses bare `withCheckedContinuation` — not cancellation-aware; cancelled clients leak phantom waiters"

- **What I verified:** Line 248 is `await withCheckedContinuation { cont in ... }` (NOT `withCheckedThrowingContinuation`, NOT `withTaskCancellationHandler`). The continuation type is `CheckedContinuation<Void, Never>` — `Never` error means it cannot deliver a cancellation throw even if asked. A waiter parked here whose Task is cancelled will stay parked.
- **What I tried to falsify it with:** Searched the whole file for `withTaskCancellationHandler` — zero hits. Searched for any FIFO drain logic outside `releaseGenerationLock` that could prune cancelled waiters — none.
- **Verdict:** **confirmed in mechanism, partially refuted in framing.** The cancellation-unawareness is real. But the bug doc's wording — "leaks its continuation into `generationWaiters`," "phantom waiter," "off-by-one" — is imprecise. The continuation does NOT leak; it stays in the FIFO and IS eventually resumed when release pops it. The cancelled task then throws on its next `await` and its own defer releases the lock to the next waiter. The real defect is **wasted queue slots inflate apparent queue depth and let a dead client's slot block live clients until a normal release event drains it**. That is a serious correctness/availability issue, but not "leak" and not "off-by-one." This downgrades fix #2's urgency relative to fix #3 in the original doc.
- **Notes:** The fix proposal (`withTaskCancellationHandler` + drop from waiters on cancel + resume with a `Cancellation` sentinel) IS the right shape regardless. Just relabel "leak" → "phantom waiter inflates queue depth."

### Claim 4: "Non-streaming path collects full reply before responding — explains 0-bytes-received wire symptom"

- **What I verified:** `nonStreamingChatResponse` at `HummingbirdServer.swift:1145-1203`. Loop at 1158-1168 accumulates `fullText += chunk.text` until the stream ends. The `Response` is constructed once at line 1202 via `jsonResponseAny(body)`. `jsonResponseAny` (1356-1365) builds a single `ByteBuffer` containing the entire JSON and returns a one-shot `Response`. Hummingbird cannot flush headers before the handler returns a `Response` object, so until the stream completes, zero bytes go on the wire.
- **What I tried to falsify it with:** Considered whether Hummingbird middleware injects an early header flush (response-streaming wrapper) — looked at router setup (lines 475-510) for any such middleware; none. Considered whether `Response(...).body` of type `.init(byteBuffer: ...)` is somehow lazy/streamed — it's a `ResponseBody` constructed from a fixed `ByteBuffer`, which is eager and one-shot. Confirmed by comparison: streaming handlers explicitly use `ResponseBody { writer in ... }` (e.g. line 1217) to get incremental writes, and that closure-based path is NOT used in the non-streaming handler.
- **Verdict:** **confirmed**.
- **Notes:** This is *strong corroboration* (not falsification) — the symptom is fully and only explained by collect-then-respond + an unfinishing stream. There is no plausible "headers got flushed but body got stuck" interpretation that fits.

### Claim 5: "`generate` is declared `nonisolated` in the protocol; the compiler-warning `await engine.generate(...)` lines are unrelated noise"

- **What I verified:** `InferenceEngine.swift:45` — `nonisolated func generate(_ request: GenerateRequest) -> AsyncThrowingStream<GenerateChunk, Error>`. The protocol's own docstring at 41-44 spells out exactly why: "callers (including @MainActor SwiftUI views) can invoke it without awaiting the actor's executor; implementations must not touch actor-isolated state in this method's synchronous body." `MLXSwiftEngine.swift:327` mirrors this with `public nonisolated func generate(...)`. The `await` in `await engine.generate(genRequest)` at server lines 867, 892, 1007, 1025, 1152, 1211 compiles to a no-op, matching the compiler warning.
- **What I tried to falsify it with:** Considered whether any conformer might re-isolate it (which would silently break the assumption). Grepped the codebase for other conformers — would need a wider search, but the production engine confirms `nonisolated`, and the test stub used by `Tests/` (not inspected here) would have to opt in to actor isolation explicitly.
- **Verdict:** **confirmed**.

### Claim 6: "MLX stream iteration happens outside `ModelContainer.perform { … }` at `MLXSwiftEngine.swift:540`"

- **What I verified:** `MLXSwiftEngine.swift:521-532` constructs the `AsyncStream<TokenGeneration>` *inside* the `container.perform(nonSendable:)` closure (returning a tuple of `(cache, stream)`). Line 533-534 unpacks them. Line 540 is the `for await event in stream` loop — outside the `perform` block, in the engine actor's executor context. So iteration is NOT covered by ModelContainer's actor scoping.
- **What I tried to falsify it with:** Considered whether `MLXLMCommon.generateTokens` returns a stream whose producer task is permanently hopped onto ModelContainer's actor (which would make the off-actor framing wrong). I cannot fully verify this from this repo alone — `generateTokens` lives in mlx-swift-lm. The engine's own docstring at `HummingbirdServer.swift:228-236` is the engine maintainer's own assessment that the lock is necessary because "`generate` returns an AsyncStream whose iteration happens outside the actor." That is first-party testimony from the code author.
- **Verdict:** **confirmed at the code level; relies on the engine maintainer's correct read of mlx-swift-lm internals for the *necessity* claim.**

## Alternative hypotheses considered

### H-alt-1: Hummingbird response-flush behaviour

- **Evidence FOR:** Hummingbird is built on SwiftNIO; some NIO-based frameworks DO support incremental flushes.
- **Evidence AGAINST:** Non-streaming handler returns a `Response` with `.init(byteBuffer: ...)` body (line 1363). This is a single fixed buffer; the handler's function returns the Response only after the stream loop completes. No middleware in the router setup flushes early. Streaming handlers prove the framework's incremental-flush API exists but is reached only via `ResponseBody { writer in ... }` closures, which non-streaming doesn't use.
- **Verdict:** **ruled out** — the symptom "0 bytes received" is fully explained by collect-then-respond, not by a Hummingbird flush bug.

### H-alt-2: Tokenizer initialisation deadlock inside the lock

- **Evidence FOR:** First-call latency includes tokenizer warmup. `MLXSwiftEngine` uses `HuggingFaceTokenizerLoader` (`MLXSwiftEngine.swift:27-32`). Tokenizer load happens during model load, not during generate (line 517: `let tokenizer = await container.tokenizer` reads an already-loaded tokenizer reference).
- **Evidence AGAINST:** The reporter's `/v1/status` already shows the model loaded. The control prompt ("OK", max_tokens:4) succeeded — tokenizer is demonstrably warm. The failing prompt arrives after.
- **Verdict:** **ruled out**.

### H-alt-3: KV cache contention/corruption from a prior failed generation

- **Evidence FOR:** `MLXSwiftEngine.swift:556-564` writes the post-generation cache only after the loop exits cleanly. A prior cancelled generation might leave the in-memory `priorCache` reference partially mutated, but it isn't written back to `promptCacheStore`, so a subsequent miss is just a clean miss.
- **Evidence AGAINST:** The control prompt would also see corruption if any existed. It succeeded. Bug doc's H5 verdict is correct.
- **Verdict:** **ruled out for this report.**

### H-alt-4: SwiftNIO event loop starvation

- **Evidence FOR:** Hummingbird uses a small NIO event-loop pool. If actor work or MLX work ran *synchronously on* the event loop, other handlers would block.
- **Evidence AGAINST:** `await server.handleChatCompletions(...)` hops onto the `HummingbirdServer` actor (a Swift `actor`, line 190); MLX work hops onto `MLXSwiftEngine`'s actor; neither runs on the NIO event loop's synchronous thread. The reporter says `/v1/status` and `/v1/health` return 200 during the hang — proving the event loop is NOT starved. Other handlers ARE responsive.
- **Verdict:** **ruled out by the reporter's own evidence.** (The fact that health endpoints respond during the hang also weakens any framework-level deadlock theory.)

### H-alt-5: Client-side issue (malformed request, content-type, etc.)

- **Evidence FOR:** "0 bytes received" can also mean the request never reached the handler.
- **Evidence AGAINST:** GH issue #29 quotes the exact `curl` body — valid JSON, valid `Content-Type: application/json`, valid model name. The control prompt uses the SAME shape and succeeds. The reporter's GPU observation (80-90% during the hang) is decisive: something IS computing; the request DID reach the engine.
- **Verdict:** **ruled out**.

## What's still uncertain after peer review

1. **The specific MLX-side trigger.** The bug doc's H7 names "cold first-token latency" as the most likely cause, but this **does not fit the reporter's own evidence**: the control prompt ("OK", max_tokens:4) returned normally JUST BEFORE the failing prompt was issued. The model is demonstrably warm. A 32B-4bit on M2 Pro/Max/Ultra doing 8-token decode on a warm model should complete in seconds, not exceed 120s. The trigger is therefore more likely to be **MLX itself hanging on this specific decode** (a stuck iterator, an internal MLX scheduling issue, or a per-prompt pathology) — *not* cold warmup. The doc conflates "cold prefill is slow" with "MLX stalls forever" — these are different mechanisms with different fixes. **This affects which proposed fix matters most: it makes fix #3 (watchdog on `for try await chunk in stream`) the load-bearing one, and downgrades fix #1 (timeout on acquire) to a UX patch.**
2. **First-party log evidence.** No one has read `~/.mac-mlx/logs/inference-*.log` from the reporter's machine. We don't know: (a) whether `runGeneration` ever entered, (b) whether a `Prompt cache MISS` or `HIT` was logged, (c) whether any token was produced before the stall, (d) whether the engine's own status transitioned to `.generating`.
3. **MLX-side stream semantics.** The claim that `MLXLMCommon.generateTokens` mutates ModelContainer-actor state past the `perform { … }` boundary depends on mlx-swift-lm internals. The engine maintainer asserts this in the code's own docstring (lines 228-236), but it has not been independently verified by reading mlx-swift-lm. The lock is correct *defensively* either way; the question of whether it could be moved into the engine for composability is real but blocking on this external evidence.
4. **Whether the reporter's `curl -m 120` is even close to the real MLX latency for this model/prompt.** On M2 Pro (lowest-tier of the reporter's range), Qwen3-32B-4bit warm decode is ~10-12 tok/s; 8 tokens = ~1 second of decode, plus any prefill (already warm) and chat-template processing. There is no plausible normal path to 120s on a warm model — strongly supporting "MLX-side stall, not slow generation."
5. **Whether the issue is reproducible with `stream: true`.** The reporter only tested `stream: false`. With streaming, the same MLX stall would still hang, but tokens up to the stall point would appear on the wire, distinguishing "MLX never started" from "MLX started then stalled." The reporter has not tested this.

## Recommendations to the conductor

- **Strongest action: implement fix #3 from the original doc (stream-level watchdog) FIRST, not fix #1 (acquire timeout).** The watchdog directly addresses the trigger (`for try await chunk in stream` blocks forever when MLX stalls) by throwing `EngineError.stalled` and unblocking the defer's release. Fix #1 only papers over the amplification: it returns 503 to the *next* queued client without unblocking the holder. Recommended: 30-60 second no-chunk window, configurable in `~/.mac-mlx/settings.json`.
- **Second strongest action: add structured logging at acquire/release (line 243-263).** A single `LogManager.shared.debug("generationLock acquired by \(reqID)", category: .http)` pair at acquire/release would let the next reporter distinguish "frozen" from "queued behind a slow request" without needing source access. This is one-day work and self-funding because it lets us close *future* hang reports from logs alone.
- **Third: ask the reporter for `~/.mac-mlx/logs/inference-*.log` from a hang reproduction**, and ask them to try `"stream": true` with the same prompt. The first will show whether `runGeneration` entered and where it stopped; the second will distinguish "MLX never started" from "MLX stalled mid-decode."
- **Anti-recommendations (do NOT do these):**
  - **Do NOT remove `generationLocked`.** The off-actor iteration argument is real and first-party; removing the lock will replace silent hangs with intermittent MLX crashes / state corruption under concurrent load. The lock IS the right design; what's missing is observability and bounded waits, not the lock itself.
  - **Do NOT set the watchdog timeout below 30 seconds.** Cold-first-token on a real 32B-4bit can legitimately take 20-30s on M2 Pro for a long prompt; a 10-second watchdog will fire on legitimate generations.
  - **Do NOT change `nonStreamingChatResponse` to flush partial tokens early.** The OpenAI non-streaming contract requires a single `chat.completion` object; partial flushes would break clients. The right fix for "0 bytes received" is to make the stream not hang, not to leak partial state through the non-streaming endpoint.
  - **Do NOT amend the cancellation-aware waiter (fix #2) without first writing the test described in the original doc.** `CheckedContinuation.resume(...)`-exactly-once is easy to get wrong under a cancel-vs-FIFO-wake race; a passing manual test does not prove correctness.
