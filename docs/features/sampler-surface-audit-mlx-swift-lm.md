# Sampler Surface Audit — mlx-swift-lm 3.31.3

**Status:** done (findings landed 2026-05-27 — see "Findings" section)
**Parent:** [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
**Touches:** investigative only — references upstream `mlx-swift-lm` 3.31.3 + `mlx-swift` checkouts, no code changes.

---

## Context

The macMLX project currently exposes only four generation parameters end-to-end
(`temperature`, `top_p`, `max_tokens`, `stream`). Before expanding the surface
(see `expose-full-sampling-parameter-surface.md`), we need a primary-source
audit of what the pinned upstream dependency actually supports — field
presence on the parameter struct is not the same as the sampling loop
consuming it.

This file is the audit. Pinned upstream: **mlx-swift-lm 3.31.3** (revision
`1c05248bb0899e2a7a4962b84d319cf12f4e12aa`), checkout at
`MacMLXCore/.build/checkouts/mlx-swift-lm/`. All evidence cited below was
read directly from that checkout on 2026-05-27.

Companion repo: **mlx-swift** (checkout at
`MacMLXCore/.build/checkouts/mlx-swift/`) — owns `MLXRandom.RandomState`,
relevant for the seed audit.

## Method

For each candidate parameter, two questions:

1. **Field presence** — is it declared on `GenerateParameters` in
   `Libraries/MLXLMCommon/Evaluate.swift`?
2. **Consumed by the loop** — is there a producer (sampler/processor) and is
   that producer wired in by `GenerateParameters.sampler()` /
   `GenerateParameters.processor()` and reached by the `TokenIterator` /
   `SpeculativeTokenIterator` paths used by `generate(input:cache:parameters:context:...)`?

A field present on the struct but never read by the loop counts as **NOT
consumed** for our purposes — exposing it through the macMLX API surface
would mislead users.

## Findings (mlx-swift-lm 3.31.3, audited 2026-05-27)

### Summary table

| Parameter | On `GenerateParameters`? | Consumed by sampling loop? | Field site (file:line) | Consumer site (file:line) | Notes |
|---|---|---|---|---|---|
| `top_k` | Yes — `topK: Int` (default `0` = disabled) | Yes | `Libraries/MLXLMCommon/Evaluate.swift:82` | `Libraries/MLXLMCommon/Evaluate.swift:252` (call) → `:283-290` (`applyTopK`) | Constructed inside `TopPSampler` (`Evaluate.swift:149`). The sampler dispatch at `Evaluate.swift:148` selects `TopPSampler` whenever any of top_p, top_k, or min_p is active, so `top_k`-only (no top_p, no min_p) works correctly. Argmax path (`temperature == 0`) skips it. |
| `min_p` | Yes — `minP: Float` (default `0.0` = disabled) | Yes | `Libraries/MLXLMCommon/Evaluate.swift:85` | `Libraries/MLXLMCommon/Evaluate.swift:249` (call) → `:274-279` (`applyMinP`) | Same dispatch gate as `top_k`. Threshold is `maxLogprob + log(minP)` in log-space. |
| `repetition_penalty` + `repetition_context_size` | Yes — `repetitionPenalty: Float?` (default `nil`) and `repetitionContextSize: Int` (default `20`) | Yes | `Libraries/MLXLMCommon/Evaluate.swift:88,91` | `Libraries/MLXLMCommon/Evaluate.swift:157-164` (factory) → `:365-393` (`RepetitionContext.process`) | Multiplicative penalty: `where logits < 0 ? logits * penalty : logits / penalty` (`Evaluate.swift:382-385`). Activated only when `penalty != 0 && contextSize > 0`. Ring-buffer of recent tokens, GPU-resident (`TokenRing`, `Evaluate.swift:315`). |
| `frequency_penalty` | Yes — `frequencyPenalty: Float?` (default `nil`), plus `frequencyContextSize: Int` (default `20`) | Yes | `Libraries/MLXLMCommon/Evaluate.swift:100,103` | `Libraries/MLXLMCommon/Evaluate.swift:176-184` (factory) → `:427-454` (`FrequencyPenaltyContext.process`) | **Math is OpenAI-spec, distinct from `repetition_penalty`.** Builds a GPU histogram of token counts via `scatter_add` and subtracts `histogram * frequencyPenalty` from logits (`Evaluate.swift:444-448`). Additive, scales with count. |
| `presence_penalty` | Yes — `presencePenalty: Float?` (default `nil`), plus `presenceContextSize: Int` (default `20`) | Yes | `Libraries/MLXLMCommon/Evaluate.swift:94,97` | `Libraries/MLXLMCommon/Evaluate.swift:166-174` (factory) → `:399-421` (`PresencePenaltyContext.process`) | **OpenAI-spec.** Additive, idempotent per unique token: `logits[indices] -= presencePenalty` (`Evaluate.swift:414`). Distinct ring window from repetition penalty. |
| `seed` | **NO** — no field on `GenerateParameters` | N/A — no public API to control sampler RNG | — | — | See dedicated section below. Samplers construct their own time-seeded `MLXRandom.RandomState()` per instance (`Evaluate.swift:232,300`). No way to inject a seed through `GenerateParameters`. |
| `stop` (string stop sequences) | **NO** — no field on `GenerateParameters` | Partial / engine-side stopping is token-id-based only | — | `Libraries/MLXLMCommon/Evaluate.swift:1061-1075` (`buildStopTokenIds`), consumed at `:1105` and `:1703` | The engine only stops on **token IDs** drawn from `ModelConfiguration.eosTokenIds` ∪ `tokenizer.eosTokenId` ∪ `tokenizer.convertTokenToId(extraEOSTokens)`. `extraEOSTokens` is `Set<String>` on `ModelConfiguration`, but it routes through `convertTokenToId` (`Evaluate.swift:1070-1073`), so it only works for strings that tokenize to a single token. Arbitrary substring stops (e.g. `"\n\nUser:"`, `"</thought>"`) **cannot be enforced engine-side** — they must be handled HTTP-handler-side. |

### Sampler dispatch (`GenerateParameters.sampler()`, Evaluate.swift:141-153)

```
if temperature == 0:                         ArgMaxSampler          (no top_p/top_k/min_p applied)
elif top_p or top_k or min_p active:         TopPSampler            (applies top_p → min_p → top_k, in that order)
else:                                        CategoricalSampler     (pure temperature)
```

Filter order in `TopPSampler.sample` (`Evaluate.swift:244-253`): top_p → min_p →
top_k, matching the order in Python `mlx_lm.sample_utils.make_sampler`.

### Processor dispatch (`GenerateParameters.processor()`, Evaluate.swift:155-195)

Each of the three penalty processors is constructed independently when its
penalty is non-nil/non-zero AND its context size is > 0. They are then
composed inside `PenaltyProcessor` (`Evaluate.swift:457-491`), which applies
them in order: repetition → presence → frequency. If all three are off,
`processor()` returns `nil` and `TokenIterator` skips the processing step
entirely.

### Generation path (relevant consumers)

- `TokenIterator.init(input:model:cache:parameters:)` (`Evaluate.swift:585-604`):
  calls `parameters.sampler()` and `parameters.processor()`, stores them.
- `TokenIterator.convertToToken(logits:)` (`Evaluate.swift:659-670`): applies
  `processor?.process` then `sampler.sample`, then notifies
  `processor?.didSample`. This is the per-step path.
- `SpeculativeTokenIterator` (`Evaluate.swift:733-960`): same processor and
  sampler are used for both draft generation and main-model verification,
  with explicit per-position sequencing when a processor is present
  (`Evaluate.swift:870-886`) to preserve correctness under speculative
  decoding.

Conclusion: every penalty processor and every sampler filter listed in the
summary table is reached by `generate(input:cache:parameters:context:wiredMemoryTicket:)`
(`Evaluate.swift:1358`), which is the entry point macMLX uses.

## Seed / RNG isolation — the critical question

**Headline:** mlx-swift-lm 3.31.3 has **no per-request seed control**.
`GenerateParameters` has no `seed` field, and there is no public API on the
samplers to inject one. Reproducibility is impossible through the public
surface as it stands.

### What actually happens today

1. `TopPSampler.init(temperature:topP:topK:minP:)`
   (`MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift:222-233`)
   constructs `self.randomState = MLXRandom.RandomState()` — the **no-argument
   initializer**, which is time-seeded:
   ```swift
   // MacMLXCore/.build/checkouts/mlx-swift/Source/MLX/State.swift:34-37
   public init() {
       let now = DispatchTime.now().uptimeNanoseconds
       state = MLXRandom.key(now)
   }
   ```
2. `CategoricalSampler.init(temperature:)`
   (`Evaluate.swift:298-301`) does the same.
3. At sample time the RNG is scoped via `withRandomState(randomState) { ... }`
   (`Evaluate.swift:241,304`) — a `@TaskLocal` mechanism defined at
   `mlx-swift/Source/MLX/State.swift:80-101`. This means RNG calls inside the
   `categorical(...)` body resolve to the sampler's own `RandomState`, not
   `MLXRandom.globalState`.

### Per-request RNG isolation: YES (by accident, not by design)

Each call to `generate(input:cache:parameters:context:...)` constructs a
fresh `TokenIterator` (`Evaluate.swift:1362-1363`), which calls
`parameters.sampler()`, which builds a new sampler with a **new
`RandomState`** seeded from the current nanosecond clock. The `withRandomState`
task-local scoping means concurrent generations do not stomp on each other's
RNG state. Two concurrent `generate(...)` calls will not interfere.

So: **per-request isolation holds**. Two requests will use independent
random streams, even when running concurrently on the same `ModelContainer`.

### Per-request reproducibility: NO

You cannot ask for "the same output as last time." The time-based seed is
not user-controllable and not even reachable. A caller doing
`MLXRandom.seed(42)` before `generate(...)` accomplishes **nothing** — that
function seeds `MLXRandom.globalState`, but the samplers' task-local
`RandomState` (their own `MLXRandom.RandomState()`) shadows the global state
inside `withRandomState(...)`, so the global seed is never consulted on the
sampling path.

### What would be needed for `seed` to work

Two layers of change, both upstream:

1. Add `seed: UInt64?` to `GenerateParameters` (`Evaluate.swift:54-139`), default `nil`.
2. Thread it into the sampler constructors. The `RandomState` type already
   supports it — `MLXRandom.RandomState(seed: UInt64)` exists at
   `mlx-swift/Source/MLX/State.swift:40-42`. The change in mlx-swift-lm is
   mechanical:
   ```swift
   // TopPSampler.init signature would gain `seed: UInt64? = nil`, then:
   self.randomState = seed.map(MLXRandom.RandomState.init(seed:))
       ?? MLXRandom.RandomState()
   // same in CategoricalSampler.init
   ```
3. `GenerateParameters.sampler()` (`Evaluate.swift:141-153`) would forward
   the seed to whichever sampler it constructs.

Until that lands upstream, macMLX cannot honor a `seed` query parameter
without either (a) forking mlx-swift-lm, (b) bypassing
`GenerateParameters.sampler()` and using the explicit
`TokenIterator(input:model:cache:processor:sampler:prefillStepSize:maxTokens:)`
overload (`Evaluate.swift:616-637`) with a hand-built sampler that takes a
seed, or (c) deferring the feature with a clear note in the API docs that
`seed` is accepted-but-ignored. Option (b) is the cleanest local workaround:
construct a custom `LogitSampler` that wraps `MLXRandom.RandomState(seed:)`
and use the explicit-sampler `TokenIterator` initializer. The penalty
`LogitProcessor`s still come from `parameters.processor()` and require no
change.

### Concurrency note

`MLXRandom.RandomState` is internally lock-protected
(`mlx-swift/Source/MLX/State.swift:31`, `NSLock` inside `innerState()`,
`next()`, and `seed(_:)`). However the docstring at
`mlx-swift/Source/MLX/State.swift:22-24` explicitly warns that the
**MLXArrays** returned by it are not thread-safe to evaluate concurrently.
For our `TokenIterator`-per-request architecture, that's fine — each request
has its own sampler with its own `RandomState`, and `withRandomState`
TaskLocal scoping confines the state to one task. We only need to be
careful if we ever try to share a single `LogitSampler` instance across
parallel evaluations, which we don't and shouldn't.

## Stop sequences — engine-side vs HTTP-handler-side

The engine has **no string-stop-sequence parameter**. The only stopping
inputs are:

- `ModelConfiguration.eosTokenIds: Set<Int>` (token IDs)
- `tokenizer.eosTokenId` (single Int)
- `ModelConfiguration.extraEOSTokens: Set<String>`, resolved through
  `tokenizer.convertTokenToId(_:)` — **single-token strings only**
  (`Evaluate.swift:1070-1073`)

Consumption happens in two places, both checking `token == unknownTokenId ||
stopTokenIds.contains(token)`:

- `runSynchronousGenerationLoop` (`Evaluate.swift:1105`) — deprecated path
- `generateLoopTask` (`Evaluate.swift:1703`) — the async path that
  `generate(input:cache:parameters:context:...)` and the rest of the
  async-stream API surface use.

**Implication for macMLX:** the OpenAI `stop` parameter (array of strings,
e.g. `["\n\nUser:", "###"]`) must be implemented HTTP-handler-side. That
means buffering generated text and matching substrings as they arrive, then
terminating the `AsyncStream` early (closing the consumer). Two non-obvious
details:

1. The model context for `extraEOSTokens` can capture **single-token**
   strings if you tokenize them ahead of time — useful for special markers
   like `"<|im_end|>"` that tokenize to one ID. But arbitrary
   developer-supplied substrings will not.
2. Early termination of the AsyncStream is supported and clean: closing the
   consumer triggers the `onTermination` handler at `Evaluate.swift:1763-1767`
   which cancels the underlying `Task`. The doc comment at
   `Evaluate.swift:1316-1320` notes there is "typically a few ms" of
   continued computation after early termination; that's acceptable for
   stop-sequence enforcement.

## What this means for the macMLX expansion ticket

- **Top-K, Min-P, Repetition Penalty (+ context size), Frequency Penalty,
  Presence Penalty:** all supported end-to-end in the upstream engine. macMLX
  only needs to expose them through (a) the settings schema, (b) the chat /
  CLI parameter plumbing, and (c) the HTTP request/JSON decoding layer.
  Default values should match upstream defaults (top_k=0, min_p=0.0,
  repetition_penalty=nil, repetition_context_size=20, frequency_penalty=nil,
  frequency_context_size=20, presence_penalty=nil, presence_context_size=20).
- **`seed`:** cannot be supported through `GenerateParameters` alone. Options:
  (a) accept-but-ignore for now with a documented caveat, (b) implement a
  custom `LogitSampler` and use the explicit-sampler `TokenIterator`
  initializer to gain seed control, (c) file an upstream PR and pin a fork
  until accepted.
- **`stop`:** must be implemented HTTP-handler-side as a streaming substring
  matcher with early stream termination. Engine-side handles only
  token-ID-based EOS.

## Citations index

| Topic | File | Lines |
|---|---|---|
| `GenerateParameters` struct | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 54-139 |
| `sampler()` factory | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 141-153 |
| `processor()` factory | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 155-195 |
| `TopPSampler` (with top_p/top_k/min_p) | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 214-291 |
| `CategoricalSampler` | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 294-308 |
| `RepetitionContext` | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 365-393 |
| `PresencePenaltyContext` | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 399-421 |
| `FrequencyPenaltyContext` | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 427-454 |
| `PenaltyProcessor` composition | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 457-491 |
| `TokenIterator` (per-step consume) | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 523-706 |
| `SpeculativeTokenIterator` | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 733-960 |
| `buildStopTokenIds` (EOS resolution) | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 1061-1075 |
| `generateLoopTask` (async path, stop-token check) | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` | 1658-1770 |
| `MLXRandom.RandomState` (time-seeded init) | `MacMLXCore/.build/checkouts/mlx-swift/Source/MLX/State.swift` | 29-69 |
| `withRandomState` (TaskLocal scoping) | `MacMLXCore/.build/checkouts/mlx-swift/Source/MLX/State.swift` | 80-108 |
