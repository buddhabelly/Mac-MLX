# FEATURE: Read model-author defaults from generation_config.json / config.json

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift:151-213`
  (`load(_:)` — peek `generation_config.json` after the existing
  Gemma 4 MoE preflight at `:157-168`, before the factory call at
  `:174` / `:181`)
- `MacMLXCore/Sources/MacMLXCore/Managers/ModelParametersStore.swift:68`
  (`ModelParameters.default` — semantic change: "default" is no
  longer a single struct constant)
- `MacMLXCore/Sources/MacMLXCore/Managers/ModelParametersStore.swift:101-108`
  (`load(for:)` — return a *per-model* default when no override
  file exists)
- `macMLX/macMLX/Views/Chat/ParametersInspector.swift:149-152`
  ("Reset to Defaults" button copy + disabled-state predicate at
  line 152)
- New helper: `ConfigJSONReader` in
  `MacMLXCore/Sources/MacMLXCore/Managers/` — extract the one-off
  config-peek logic currently inlined at
  `ModelLibraryManager.swift:161-171` (`upgradeFormatIfVLM`) and
  `MLXSwiftEngine.swift:225-246` (`isUnsupportedGemma4MoE`).
**Cross-refs:**
- [model-presets.md](./model-presets.md) — composition order
  resolves there; this ticket establishes step 2 of the chain.
- [model-card-display-ui.md](./model-card-display-ui.md) — the same
  `ConfigJSONReader` helper feeds the model card; pull-up
  refactor lands once, both tickets consume it.

---

## Problem

Every HuggingFace checkpoint ships a `generation_config.json` (and
some keys live in `config.json` directly) with the **author's
recommended sampling configuration** for that model — Qwen recommends
`temperature: 0.7, top_p: 0.8, top_k: 20, repetition_penalty: 1.05`;
Llama3-Instruct ships `temperature: 0.6, top_p: 0.9`; Phi-3.5 wants
`temperature: 0.0` for the "balanced" preset.

Mac-MLX **ignores all of it**. Every model that isn't manually tuned
gets the single hard-coded global default
(`ModelParameters.default` at `ModelParametersStore.swift:68` —
`temp 0.7, top_p 0.95, max 2048, "You are a helpful assistant."`).
The user has no signal that the author had a recommendation, and
"Reset to Defaults" returns to *our* defaults, not the model's.

This compounds on quantized variants whose authors specifically
adjust the sampling config to compensate for quantization drift —
the user gets numerically-bad output, retunes by trial-and-error,
and concludes the model itself is bad.

## Proposed solution / Task

At model-load time, read `generation_config.json` and any
sampling-relevant keys from `config.json`. Materialise the values
into a `ModelParameters` instance that becomes the **per-model
default** for the lifetime of that loaded model.

### Read site

In `MLXSwiftEngine.load(_:)` between the Gemma 4 MoE preflight
(`MLXSwiftEngine.swift:159-168`) and the factory load (`:174` /
`:181`):

```swift
let authorDefaults = ConfigJSONReader.readGenerationConfig(
    modelDirectory: model.directory
)
// Hand to AppState via the existing engine-coordinator notification
// path so ParametersInspector picks it up alongside the model load.
```

The result is plumbed into `AppState.parameters` (the
`ModelParametersViewModel` that backs `ParametersInspector`) via the
same plumbing that calls `loadForModel(_:)` at
`ParametersInspector.swift:163`.

### Keys to read

From `generation_config.json` (priority order — first one wins):

| ModelParameters field | generation_config.json key | config.json fallback |
|---|---|---|
| `temperature` | `temperature` | — |
| `topP` | `top_p` | — |
| `maxTokens` | `max_new_tokens` then `max_length` | — |
| `systemPrompt` | (none — keep current user/global value) | — |
| (future) `topK` | `top_k` | — |
| (future) `repetitionPenalty` | `repetition_penalty` | — |

A missing file falls back to `ModelParameters.default`. A missing
key inside the file falls back to the same default for that field
only — never half-merge a partial config.

### Semantic change to "default"

Today `ModelParameters.default` (line 68) is a static constant
representing the factory defaults. After this ticket:

- **Factory default** (`ModelParameters.default`) — unchanged at
  line 68. Used when no model is loaded and no author config exists.
- **Author default** — derived per-loaded-model from
  `generation_config.json` overlaid on the factory default. Lives
  on `AppState.parameters.authorDefaults: ModelParameters` (new
  field).
- **Stored override** — the per-model JSON written by
  `ModelParametersStore.save(_:for:)`.

`ParametersInspector`'s "Reset to Defaults" button at line 149
becomes "Reset to author defaults" when an author config exists,
otherwise stays "Reset to Defaults". The disabled-state predicate
at line 152 (`params.parameters == .default`) widens to
`params.parameters == params.effectiveDefault` where
`effectiveDefault` is `authorDefaults ?? .default`.

### `ConfigJSONReader` helper

Two existing inline implementations of "read config.json, JSON-
deserialise, fish out a key":

- `ModelLibraryManager.swift:161-171` — peeks `model_type`.
- `MLXSwiftEngine.swift:225-246` — peeks `model_type` and
  `num_experts` / `num_local_experts`.

Factor into `ConfigJSONReader` in MacMLXCore/Managers/:

```swift
public struct ConfigJSONReader {
    public static func readModelType(modelDirectory: URL) -> String?
    public static func readMoEExpertCount(modelDirectory: URL) -> Int?
    public static func readGenerationConfig(
        modelDirectory: URL
    ) -> ModelParameters  // author defaults overlaid on factory defaults
}
```

Best-effort throughout — any I/O / parse failure returns the
fallback value silently. Match the tolerance currently exhibited by
`upgradeFormatIfVLM`.

## Scope (in)

- `ConfigJSONReader` helper in MacMLXCore.
- Wire `readGenerationConfig` into `MLXSwiftEngine.load(_:)`.
- New `authorDefaults: ModelParameters?` field on the
  `ModelParametersViewModel` (or equivalent — wherever
  `params.parameters` lives today).
- "Reset to Defaults" copy + disabled-state widening in
  `ParametersInspector`.
- Refactor `upgradeFormatIfVLM` and `isUnsupportedGemma4MoE` to call
  through `ConfigJSONReader`. No behavior change for either.

## Scope (out)

- Reading the full HF model card / README. Author config only.
- Honouring `do_sample: false` in `generation_config.json` as a
  hard override (would force greedy decoding). Defer — needs a UI
  story for "this model author says greedy".
- Surfacing the author defaults in the model card UI — that's
  [model-card-display-ui.md](./model-card-display-ui.md).
- Editing per-key whether to honor the author default vs. global.
  Always-honor or always-ignore is the v1 stance.

## Acceptance

1. Loading a model that ships `generation_config.json` with
   `temperature: 0.6` populates `authorDefaults.temperature = 0.6`.
2. Loading a model without `generation_config.json` leaves
   `authorDefaults` equal to `ModelParameters.default`.
3. With a per-model override file already on disk, loading the
   model still honours the override — author defaults are the
   **fallback when no override exists**, not a forced replacement.
4. "Reset to Defaults" with an author config present writes
   `authorDefaults` to disk, not `ModelParameters.default`.
5. Reset button stays disabled when `params.parameters ==
   authorDefaults` (current "equals factory default" check
   widens).
6. `ConfigJSONReader.readModelType` returns the same result as the
   inline implementation at `ModelLibraryManager.swift:161-171` for
   the existing test fixtures.

## Risks

- **Schema drift across HF model families.** Different model
  authors stick the same conceptual setting in different keys —
  `max_new_tokens` vs `max_length` vs `n_predict`. Hard-coding a
  priority order means some models still get factory defaults
  silently. Mitigation: log at `info` level which keys were read /
  defaulted so users can self-diagnose via the Logs view.
- **Existing per-model JSONs become semantically ambiguous.**
  Today a stored value of `temp: 0.7` means "user accepted our
  default". Tomorrow it could mean "user accepted *Qwen's*
  default". Mitigation: leave the on-disk shape unchanged — only
  the *interpretation of equality with default* shifts. No
  migration.
- **`do_sample: false`** in `generation_config.json` (some models
  set this) implies greedy. We ignore it for now (see Scope-out),
  but logging will surface mismatches so users notice when output
  diverges from the model card's quoted samples.

## Time / effort estimate

~1 day. `ConfigJSONReader` + refactor (~3h), engine wiring + AppState
plumbing (~3h), Inspector copy + predicate (~1h), tests (~1h).

---

## Decomposition

**GH issue:** [#13](https://github.com/buddhabelly/Mac-MLX/issues/13)
**Prereqs:** none (independent), but coordinates with #14
**Cross-ticket coordination:** with #14 (model card display). Both
introduce `ConfigJSONReader`. **Strongly recommended: extract
`ConfigJSONReader` as a shared prereq PR** that lands first; #13
and #14 then build atop in parallel.

### Atomic sub-tasks

1. **(SHARED with #14) `ConfigJSONReader` helper** with
   `readModelType`, `readMoEExpertCount`, `readGenerationConfig`,
   `readArchitectureInfo` (extend in #14) — files: new
   `MacMLXCore/Sources/MacMLXCore/Managers/ConfigJSONReader.swift`
   — test: fixture model dirs → expected struct values.
2. **Refactor existing call sites** through `ConfigJSONReader`:
   `ModelLibraryManager.swift:161-171` (model_type) and
   `MLXSwiftEngine.swift:225-246` (MoE expert count) — files:
   both — test: VLM upgrade outcome unchanged; Gemma 4 MoE guard
   outcome unchanged for existing fixtures.
3. **Materialize `authorDefaults: ModelParameters`** from
   `generation_config.json` overlaid on factory defaults — files:
   `MacMLXCore/Sources/MacMLXCore/Managers/ConfigJSONReader.swift`
   + `ModelParametersStore.swift` — test: Qwen-recommended values
   surface in `authorDefaults`; missing config → factory defaults.
4. **AppState plumbing**: new `authorDefaults` field on the
   parameters view-model — files: `macMLX/macMLX/State/AppState.swift`
   — test: load model → field populates; unload → resets.
5. **Compose order**: existing override file wins over
   `authorDefaults` — files: model-load path — test: override
   on disk + author config present → override wins; absent →
   author defaults seed the params.
6. **"Reset to Defaults" copy + predicate** widening — files:
   `macMLX/macMLX/Views/Inspector/ParametersInspectorView.swift`
   — test: author config present → button reads "Reset to author
   defaults"; click → on-disk JSON equals `authorDefaults`;
   button disabled when `params == authorDefaults`.

### PR boundaries

**Option A (recommended):** sub-task 1+2 ship as a prep PR (shared
with #14); sub-tasks 3–6 ship as the feature PR.
**Option B:** one combined PR if a single contributor claims both
#13 and #14.

### Risks (decomp lens)

Schema drift across HF model families — `max_new_tokens` vs
`max_length` vs `n_predict`. Log at info level which keys read /
defaulted so users can self-diagnose via Logs view.
