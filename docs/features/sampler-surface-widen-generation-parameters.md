# FEATURE: Widen GenerationParameters + engine wiring

**Status:** draft (not yet a GH issue)
**Parent:** [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
**Blocked by:** [sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md)
(can't widen for parameters the engine doesn't honour)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift`
- `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift`
- `MacMLXCore/Sources/MacMLXCore/Managers/ModelParametersStore.swift`
  (per-model persisted store — needs backward-compat decode for the
  new fields)
- Tests in `MacMLXCoreTests/Engine/` and
  `MacMLXCoreTests/Managers/ModelParametersStoreTests.swift`

---

## Task

For every parameter the audit confirms as supported by mlx-swift-lm
3.31.3, add a field to `GenerationParameters`. Thread each one
through `MLXSwiftEngine.generate(_:)` (or wherever the actor builds
the underlying sampler config) so the parameter actually takes
effect at inference time.

The struct widening and the engine wiring **must land together** —
fields without engine wiring create dead API surface that misleads
HTTP handler authors (who'd then wire fields that silently no-op).

## Post-audit update (2026-05-27)

Audit at
[sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md)
confirms five sampler controls + four context sizes are wired in
the engine. **Final field list:**

| Field | Type | Default | Maps to (mlx-swift-lm 3.31.3) |
|---|---|---|---|
| `topK` | `Int?` | `nil` → engine uses `0` (disabled) | `GenerateParameters.topK` |
| `minP` | `Float?` | `nil` → engine uses `0.0` (disabled) | `GenerateParameters.minP` |
| `repetitionPenalty` | `Float?` | `nil` | `GenerateParameters.repetitionPenalty` |
| `repetitionContextSize` | `Int?` | `nil` → engine uses `20` | `GenerateParameters.repetitionContextSize` |
| `frequencyPenalty` | `Float?` | `nil` | `GenerateParameters.frequencyPenalty` |
| `frequencyContextSize` | `Int?` | `nil` → engine uses `20` | `GenerateParameters.frequencyContextSize` |
| `presencePenalty` | `Float?` | `nil` | `GenerateParameters.presencePenalty` |
| `presenceContextSize` | `Int?` | `nil` → engine uses `20` | `GenerateParameters.presenceContextSize` |

**Use `Float` (not `Double`) for the penalty fields** — matches
upstream exactly and avoids a per-call conversion hop.

**Dropped from this ticket:**

- **`seed`** — engine has no public API to inject one. Two paths
  forward (parent epic's "Seed handling" section):
  - If we go with **option 2** (custom-sampler workaround), add
    `seed: UInt64?` here but **engine wiring uses the explicit-
    sampler `TokenIterator` overload at `Evaluate.swift:616-637`**,
    not `GenerateParameters.sampler()`. Spec that path in a
    follow-up note here before implementing.
  - If we go with **option 1** (accept-but-ignore), don't add the
    field at all — let the HTTP handlers respond with a clear
    caveat in the body.
- **`stop`** — engine stops on token IDs only. Substring stops are
  HTTP-handler-side concern; the field does not belong on
  `GenerationParameters`. Stays on `GenerateRequest` (or the
  handler's request context) so the streaming consumer can match.

## Implementation outline

1. **Widen `GenerationParameters`** with optional fields. All new
   fields default to `nil` (or the engine's documented default
   represented as `nil`) so existing callers continue to compile
   unchanged:

   ```swift
   public var topK: Int?
   public var minP: Double?
   public var repetitionPenalty: Double?
   public var repetitionContextSize: Int?
   public var seed: UInt64?
   public var stop: [String]
   // Etc. — only the fields the audit confirmed.
   ```

   Add the matching `CodingKeys` and a `decodeIfPresent`-style
   `init(from:)` so pre-v0.6 persisted JSON files at
   `~/.mac-mlx/model-params/<model-id>.json` decode unchanged with
   the new fields as `nil`/`[]`.

2. **`ModelParameters` persisted store** (if it composes
   `GenerationParameters` or duplicates fields): mirror the same
   backward-compat decode.

3. **`MLXSwiftEngine`**: in the path that builds
   `MLXLMCommon.GenerateParameters` from the incoming
   `GenerateRequest`, set each new field. Leave the field at its
   library default when the request value is `nil` — don't coerce
   `nil` into `0` or vice versa.

4. **`seed` specifically**: per the audit's finding on RNG
   isolation, either (a) wire the seed straight through if the
   library handles per-request isolation, or (b) seed a local RNG
   on each `generate(_:)` invocation if the library uses a shared
   one. Document the choice in code.

## Tests

Add to existing test files (don't create new bare-bones ones):

1. `GenerationParametersTests`:
   - encode → decode round-trip parity for the full widened struct.
   - **Legacy JSON decode**: take a pre-v0.6 `model-params` JSON
     blob (just temperature/topP/maxTokens/stream) and assert it
     decodes with the new fields as `nil`/`[]`.
2. `ModelParametersStoreTests`:
   - mirror the legacy-decode assertion.
3. `MLXSwiftEngineTests` (or the closest equivalent — the engine is
   harder to unit test directly):
   - **Seed determinism**: two successive `generate(_:)` calls with
     identical request bodies including `seed=42` produce identical
     token streams. Skip the test (don't fail) if the audit
     concluded the library doesn't honour seed — but leave the test
     in the file with an explicit skip reason so it's easy to flip
     once upstream fixes it.

## Acceptance

1. `swift build -Xswiftc -strict-concurrency=complete` clean.
2. `swift test` clean. New tests pass; legacy ones unchanged.
3. **No HTTP handler changes in this ticket.** Wire-up is a
   separate child. After this lands, internal callers can use the
   new fields; HTTP clients still get the old four-param surface
   until the handler tickets land.
4. Persistence round-trip: write params with the new fields set,
   read them back, assert equality.

## Risks

- **Default coercion drift.** If `topK == nil` becomes `topK = 0`
  somewhere down the call chain, that's "no top-k limit" with a
  garbage value — verify by reading the library's documented
  default.
- **Type mismatch between Mac-MLX's `Double` and the library's
  `Float`.** Add explicit conversions; don't rely on implicit ones.
- **`stop` sequences may need engine-side stopping criterion vs
  HTTP-handler-side post-processing.** The audit tells us which.
  Implement here whichever is engine-side.

---

## Decomposition

**GH issue:** [#4](https://github.com/buddhabelly/Mac-MLX/issues/4)
**Prereqs:** #3 (audit — completed)
**Cross-ticket coordination:** Field names frozen here become the
wire-contract for both #5 (OpenAI handler) and #6 (Ollama handler).
Coordinate field-name bikeshed BEFORE merging this ticket — renaming
after #5/#6 land is a 3-way diff.

### Atomic sub-tasks

1. **Widen `GenerationParameters`** with the eight optional fields
   from the post-audit table — files: `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift`
   — test: round-trip encode/decode with all eight fields set.
2. **Backward-compat decode** in `ModelParametersStore` — files:
   `MacMLXCore/Sources/MacMLXCore/Managers/ModelParametersStore.swift`
   — test: pre-v0.6 JSON blob (`temperature`/`topP`/`maxTokens`/`stream`
   only) decodes with new fields `nil`/`[]`.
3. **Engine wiring** in `MLXSwiftEngine.generate(_:)` — files:
   `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift`
   — test: each non-nil field reaches the underlying
   `MLXLMCommon.GenerateParameters` unchanged; `nil` leaves the
   library default in place.
4. **`Float` vs `Double` boundary discipline** for penalty fields
   — files: same — test: no implicit conversion (compile-time)
   between Mac-MLX's `GenerationParameters` and upstream's
   `GenerateParameters`.

### PR boundaries

All four sub-tasks ship as **one PR**. Partial landing creates dead
API surface that misleads handler authors — see Risks above.

### Risks (decomp lens)

Default coercion (`nil` → `0`) drift in sub-task 3. Tests must
assert against the *library's* documented default, not the
hard-coded zero.
