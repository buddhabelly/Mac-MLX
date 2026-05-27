# FEATURE: Speculative decoding — draft model + main model

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift`
  — `LoadedSupport` enum (line 110-127) plus a new `private var
  loadedDraft: ModelContainer?`; `runLLMGeneration` (line 477+)
  routes through the speculative `MLXLMCommon.generate(...)`
  overload when a draft is loaded
- `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift`
  — `GenerationParameters` (line 48-65) optionally gains
  `numDraftTokens: Int?` (server knob, default 2)
- `Settings` persistence — per-model `draftModelID: String?` so
  the pairing survives launches
- `macMLX/macMLX/Views/Chat/ParametersInspector.swift` — new
  "Draft Model" picker + "Draft tokens per round" slider (follow
  textbox convention from `parameters-inspector-textbox-inputs.md`)
- New benchmark fixture under `MacMLXCoreTests/` (use
  upstream `BenchmarkHelpers`)

**Cross-refs:**
- Sibling: `tool-calling.md` — **same engine-migration
  prerequisite**: both need to move `runLLMGeneration` off
  `MLXLMCommon.generateTokens(...)` (`MLXSwiftEngine.swift:525`)
  and onto the `MLXLMCommon.generate(...)` family. Land it once;
  both ride on it.
- Sibling: `model-presets.md` (Group B) — a preset may bundle a
  recommended draft pairing (e.g. "Llama-3.1-70B + Llama-3.2-1B").
- Sampler audit:
  [sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md)
  confirmed processor + sampler are reached on the speculative
  path with explicit per-position sequencing
  (`Evaluate.swift:733-960`).

---

## Problem

Mac-MLX has no exposure for speculative decoding. The engine
always uses the single-model `TokenIterator` path: at
`MLXSwiftEngine.swift:525`, `runLLMGeneration` calls
`MLXLMCommon.generateTokens(...)` which constructs a plain
`TokenIterator`. For a 70B main paired with a 1B draft on the
same tokenizer family (Llama-3.1-70B + Llama-3.2-1B; Qwen2.5-32B +
Qwen2.5-0.5B), reported throughput uplift is 1.5–2.5× on
accepting workloads with **no quality loss** (main-model logits
remain the ground truth; rejected drafts are discarded).

## Upstream already has the iterator + a `generate(...)` overload

mlx-swift-lm 3.31.3 has speculative built end-to-end:

- `SpeculativeTokenIterator` at `Evaluate.swift:733-960` —
  handles draft proposal, main-model verification, KV-cache
  rewinding on rejection, and processor/sampler sequencing under
  speculation.
- `MLXLMCommon.generate(input:cache:parameters:context:draftModel:
  draftCache:numDraftTokens:wiredMemoryTicket:)` at
  `Evaluate.swift:1418-1449` — public entry point. Defaults
  `numDraftTokens: 2`.

Critical constraint stamped in the docstring at
`Evaluate.swift:1380`: **"Both models must share the same
tokenizer."** Not enforced at runtime by the iterator —
mismatch produces garbage, not a crash. Validation is our
responsibility.

## Proposed solution / Task

### Engine state

`LoadedSupport` today is `.none / .llm / .vlm`
(`MLXSwiftEngine.swift:110-127`). Keep it; add a sibling
`private var loadedDraft: ModelContainer?`. Rationale: the draft
is orthogonal to the main model's modality (speculative is
text-only) and **always** optional. Coupling them in the enum
forces a re-load of the main model just to swap drafts. The VLM
path simply ignores `loadedDraft`.

### Generation path

In `runLLMGeneration`, branch:

```
if let draft = loadedDraft {
    // route through MLXLMCommon.generate(... draftModel: ..., numDraftTokens: ...)
} else {
    // existing single-model path
}
```

The upstream `generate(...)` overload takes the draft as `any
LanguageModel` (not a `ModelContainer`). `ModelContainer.perform
{ context in ... }` exposes `context.model: any LanguageModel`,
so the draft's model must be extracted **inside** its own
`perform` closure. **Verify the actor-isolation story before
committing** — the existing pattern is at
`MLXSwiftEngine.swift:521-531`; the speculative variant likely
needs nested `perform` blocks or an API restructure. Read the
existing path first; don't sketch.

### Acceptance-rate telemetry

`SpeculativeTokenIterator` increments internal counters per
round. Surface "X proposed, Y accepted" via a final
`GenerateChunk` or extend `GenerateCompletionInfo`.

### UX surface

Parameters Inspector: "Draft Model" picker (filtered to
tokenizer-compatible models — see Acceptance #3) + "Draft tokens
per round" slider 1–8 default 2, with the textbox sibling per
`parameters-inspector-textbox-inputs.md`.

## Scope (in / out)

**In:** one optional draft model; speculative path through
`MLXLMCommon.generate(... draftModel:)`; tokenizer-compat
validation at draft load; acceptance-rate exposure; Parameters
Inspector picker + slider; settings persistence.

**Out:** multi-draft speculative; VLM speculative; EAGLE / Medusa
heads (different mechanism); auto-draft-selection (user picks);
speculative on the Python engine — `MLXSwiftEngine`-only.

## Acceptance

1. Loading a draft in the GUI populates the picker; clearing it
   unloads the draft and returns to single-model generation.
2. **Benchmark gate.** Reproducible fixture: same prompt + main +
   sampling parameters, with and without draft. Reports
   tokens/sec and acceptance rate. Must show **measurable
   speedup** on at least one pairing (e.g. Llama-3.2-1B drafting
   Llama-3.1-8B on a coding prompt) before merging.
3. **Tokenizer-compat validation at draft-load time.** Hash both
   tokenizer vocabularies (SHA-256 of sorted tokens-by-id list);
   reject the pairing if hashes differ with a clear error:
   *"Draft Llama-3.2-1B is not compatible with main
   Qwen2.5-32B: tokenizers differ."* Silently producing garbage
   on mismatch is **not** acceptable.
4. Quality test: identical responses speculative-on vs -off at
   `temperature: 0` (argmax path bypasses the sampler entirely
   per `Evaluate.swift:148`).

## Risks

- **Memory budget.** Two models loaded. A 70B @ 4-bit (~40 GB) +
  1B @ 4-bit (~700 MB) fits 64 GB. A 70B + 8B does not. Picker
  must show per-model footprint and warn on overcommit.
- **Latency on first token.** Speculative adds per-round
  overhead; on very short generations (<16 tokens) can net-loss.
  Tolerable for chat (`max_tokens` typically large); note in docs.
- **Same-tokenizer ≠ same-family in practice.** Cross-family
  drafts technically work if tokenizers match, but acceptance
  rates collapse and erase the speedup. Picker's default filter:
  restrict to same-family or curated-compatible.
- **TTL interaction.** Unloading the main should also unload the
  draft (cross-ref `model-ttl.md` / `auto-unload-jit.md`).
- **Prompt-cache compatibility.** `runLLMGeneration` saves the
  cache post-generation (`MLXSwiftEngine.swift:556-564`); under
  speculation the KV cache is rewound on rejection. Confirm the
  saved state still represents `prompt + accepted_tokens` and not
  a transient rewind-state before declaring done.

## Time / effort estimate

- Shared engine-path migration (with `tool-calling.md`): **2 days**
- Tokenizer-compat hash + draft-load API: **0.5 day**
- Inspector picker + slider: **1 day**
- Settings persistence + pairing: **0.5 day**
- Benchmark fixture + acceptance-rate exposure: **1.5 days**
- Total: **~5 days**, assuming shared migration is amortised.

---

## Decomposition

**GH issue:** [#16](https://github.com/buddhabelly/Mac-MLX/issues/16)
**Prereqs:** none
**Cross-ticket coordination:** with #15. Shared engine-path
migration (~2 days). If shipping #15 first, #16 inherits the
migration for free. If parallel, one PR owns the migration commit
+ shared helper.

### Atomic sub-tasks

1. **`draftModelID: String?` field** on `Settings` with
   back-compat decode — files:
   `MacMLXCore/Sources/MacMLXCore/Settings/Settings.swift`
   — test: nil round-trip; persisted value loads.
2. **Tokenizer-compat hash validation** at draft-load time —
   SHA-256 of sorted tokens-by-id list, both models — files:
   new `MacMLXCore/Sources/MacMLXCore/Engine/DraftModelLoader.swift`
   — test: mismatched tokenizers → clear `EngineError` with
   main/draft names.
3. **Draft load + unload via `ModelPool`** — files:
   `MacMLXCore/Sources/MacMLXCore/Engine/ModelPool.swift`
   — test: load draft → second slot in pool; unload main →
   unload draft as well (cross-ref #8/#9 lifecycle behaviour).
4. **Engine-path branch** to
   `MLXLMCommon.generate(... draftModel: draftCache: numDraftTokens: ...)`
   when draft loaded — files: `MLXSwiftEngine.swift`
   — test: with draft loaded → `SpeculativeTokenIterator` path;
   without → existing single-model path.
5. **Prompt-cache compatibility check** — confirm saved KV state
   represents `prompt + accepted_tokens`, not transient rewind
   state — files: `MLXSwiftEngine.swift` — test: turn N+1 with
   speculative-on still hits the cache.
6. **UI picker + "Draft tokens per round" slider 1-8 default 2**
   with textbox sibling per spec #2 — files:
   `macMLX/macMLX/Views/Inspector/ParametersInspectorView.swift`
   — test (manual): picker filtered to tokenizer-compatible
   models; clear → unloads draft.
7. **Benchmark fixture** (this is a **merge gate**): same prompt
   + main + sampling, with/without draft, reports tokens/sec +
   acceptance rate — files: new
   `scripts/benchmarks/speculative-decoding.sh` + Swift fixture
   — test: measurable speedup ≥1.2x on Llama-3.2-1B drafting
   Llama-3.1-8B on a coding prompt.
8. **Argmax quality test** — `temperature: 0` with/without
   draft → identical responses — files: tests — test:
   token-by-token equality.
9. **Acceptance-rate telemetry** surfaced in
   `GenerateCompletionInfo` — files: same — test: 20-token
   generation reports proposed vs accepted counts.

### PR boundaries

One PR for sub-tasks 1–9. **Benchmark gate (#7) is non-optional**
— do not merge without measurable speedup.

### Risks (decomp lens)

Memory budget (70B+8B does not fit 64 GB) — picker must show
per-model footprint and warn on overcommit. TTL interaction —
unloading main must also unload draft (cross-ref #8/#9).
