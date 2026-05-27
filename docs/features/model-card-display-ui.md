# FEATURE: Model card — show param count, architecture, quantization in the Library + Inspector

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Managers/ModelLibraryManager.swift:101-130`
  (`buildLocalModel` — currently nil-stubs `parameterCount` and
  `architecture` at lines 127–128 with `// Deferred — v0.3+` comments)
- `MacMLXCore/Sources/MacMLXCore/Models/LocalModel.swift:11-12`
  (`parameterCount` and `architecture` fields already exist; consider
  adding `contextWindow: Int?` — see Scope)
- `macMLX/macMLX/Views/ModelLibrary/LocalModelRow.swift:33-60`
  (badge row — currently shows size, quantization suffix, MLX
  badge; extend with architecture + param-count chips)
- `macMLX/macMLX/Views/ModelLibrary/ModelLibraryView.swift` (info
  panel surface — wherever the per-row detail/inspector lives;
  build a small `ModelCardView` for the selection inspector pane)
- New helper: `ConfigJSONReader` in
  `MacMLXCore/Sources/MacMLXCore/Managers/` — also called for by
  [per-model-defaults-override.md](./per-model-defaults-override.md).
  Whoever lands first builds it; the other consumes.
**Cross-refs:**
- [per-model-defaults-override.md](./per-model-defaults-override.md)
  — shares the `ConfigJSONReader` helper. Factor once.
- [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
  — `max_position_embeddings` (context window) appears in both
  tickets' scope; this ticket owns the display side.

---

## Problem

`ModelLibraryManager.buildLocalModel` at
`ModelLibraryManager.swift:101-130` returns a `LocalModel` with
`parameterCount: nil` and `architecture: nil`. The fields exist on
the struct (`LocalModel.swift:11-12`) — they're hard-coded nil with
explicit `// Deferred — v0.3+` comments at lines 127–128. The
upshot in the UI:

- The row at `LocalModelRow.swift:33-60` shows only `humanSize`,
  the regex-extracted quantization suffix, and a static "MLX"
  badge. Two different 8B models render identically.
- The user has no in-app way to confirm "is this an 8B Qwen3 or
  a 7B Qwen2.5" until they load it (and even then, only by
  inference from VRAM use).
- Quantization is parsed from the **directory name suffix** via
  regex (`ModelLibraryManager.swift:117-118` → `extractQuantization`
  at `:173-187`), which misses any model not named with the
  `-Nbit` convention. The authoritative source — the
  `quantization_config` block in `config.json` — is unread.

Every checkpoint's `config.json` carries the data already:

- `model_type` — architecture (`qwen3`, `llama`, `phi3`,
  `gemma2`…).
- `num_hidden_layers`, `hidden_size`, `num_attention_heads`,
  `intermediate_size` — sufficient to compute parameter count when
  not given directly.
- `torch_dtype` — base dtype (`float16`, `bfloat16`).
- `quantization_config` block (mlx-converted checkpoints):
  `{ "bits": 4, "group_size": 64, "mode": "linear" }` or similar.
  Authoritative — supersedes the directory-name regex.
- `max_position_embeddings` — context window.

## Proposed solution / Task

At scan time, **read each model's `config.json` once** through a
new `ConfigJSONReader` helper, populate `LocalModel.parameterCount`,
`LocalModel.architecture`, and (new field — see Scope)
`LocalModel.contextWindow`. Surface the data:

1. As compact chips in `LocalModelRow` (architecture + param count).
2. As a richer panel — `ModelCardView` — in the library's
   per-selection inspector pane.

### Reading

Add to `ConfigJSONReader` (the helper introduced by
[per-model-defaults-override.md](./per-model-defaults-override.md)):

```swift
public struct ModelArchitectureInfo: Sendable {
    public let modelType: String?           // "qwen3", "llama", …
    public let parameterCount: String?      // "8B" / "70B" / "1.5B"
    public let parameterCountExact: Int64?  // computed, when available
    public let contextWindow: Int?          // max_position_embeddings
    public let baseDType: String?           // "bfloat16" / "float16"
    public let quantBits: Int?              // from quantization_config.bits
    public let quantGroupSize: Int?         // from quantization_config.group_size
    public let quantMode: String?           // from quantization_config.mode
}

public static func readArchitectureInfo(
    modelDirectory: URL
) -> ModelArchitectureInfo
```

`parameterCount` display string derivation, **in priority order**:

1. `config.json` `num_parameters` if present (rare — some authors
   add it). Format as "8B" / "1.5B".
2. Compute from `config.json` layer dims: `(num_hidden_layers *
   hidden_size * (...))`. Approximation only — round to the
   nearest 0.1B above 1B, otherwise nearest 10M. Document the
   formula inline so it can be revised without surprise.
3. Last resort: regex on directory name (`-(\d+(?:\.\d+)?[BM])-`).
   Same spirit as the existing `extractQuantization` at
   `ModelLibraryManager.swift:173-187`.

Best-effort throughout — all-nil result is fine; the UI handles it.

### `buildLocalModel` update

```swift
// MacMLXCore/Sources/MacMLXCore/Managers/ModelLibraryManager.swift:120-129
let arch = ConfigJSONReader.readArchitectureInfo(modelDirectory: dirURL)
let resolvedQuant = arch.quantBits.map { "\($0)bit" } ?? extractQuantization(from: dirName)
return LocalModel(
    id: dirName,
    displayName: dirName,
    directory: dirURL,
    sizeBytes: sizeBytes,
    format: format,
    quantization: resolvedQuant,
    parameterCount: arch.parameterCount,
    architecture: arch.modelType,
    contextWindow: arch.contextWindow  // new field
)
```

`config.json`'s `quantization_config.bits` becomes the authoritative
source; the existing directory-name regex stays as the fallback.

### Display

**`LocalModelRow.swift` badge row (currently lines 33–60):** add two
chips after the quantization chip — `architecture` (e.g. "qwen3")
and `parameterCount` (e.g. "8B"). Same chip styling as the existing
quantization chip at `:38-45`. Suppress chips whose value is `nil`.

**`ModelCardView`** (new — under
`macMLX/macMLX/Views/ModelLibrary/`): a vertical layout showing:

```
displayName                                    [Loaded · Pinned]
architecture · parameterCount · quantization
contextWindow tokens                  baseDType, quantization mode
─────
directory path (truncated middle)
sizeBytes (human)
```

Surfaced as a detail pane when a row is selected in the Library, or
as a sheet from a future "Info" action. Wire-up follows the existing
selection pattern in `ModelLibraryView.swift` /
`ModelLibraryViewModel`.

## Scope (in)

- `ConfigJSONReader.readArchitectureInfo` (or its consumption if
  [per-model-defaults-override.md](./per-model-defaults-override.md)
  lands first).
- Removing the `// Deferred — v0.3+` markers at
  `ModelLibraryManager.swift:127-128`.
- New `LocalModel.contextWindow: Int?` field. Backwards-compatible
  decode via `decodeIfPresent` mirroring `ModelParameters` at
  `ModelParametersStore.swift:58-65`.
- Authoritative quantization via `quantization_config.bits` with
  directory-name regex as the fallback.
- Chip extensions in `LocalModelRow`.
- `ModelCardView` for the selection inspector pane.

## Scope (out)

- **License tag.** Not in `config.json` — lives in `LICENSE` /
  `README.md` / HF metadata. Separate ticket if pursued.
- HF Hub metadata fetch (likes, downloads, tags). Local-only this
  ticket.
- Editable model display name override (alias). Separate concern.
- Model comparison / diff view. Separate epic.

## Acceptance

1. Loading an MLX 4-bit Qwen3-8B checkpoint shows
   `quantization: "4bit"`, `architecture: "qwen3"`,
   `parameterCount: "8B"`, `contextWindow: 32768` (or whatever the
   config says) in `LocalModel`.
2. A model directory missing `config.json` still scans
   successfully — every architecture-info field is `nil` and the
   row renders without the new chips (no empty pills).
3. A non-quantized model (no `quantization_config` block) shows
   no quantization chip even if the directory name has no `-Nbit`
   suffix. (Conversely, a quantized model with no `-Nbit` suffix
   shows the chip from `quantization_config.bits`.)
4. The `// Deferred — v0.3+` comments at
   `ModelLibraryManager.swift:127-128` are gone.
5. Selecting a row opens `ModelCardView` showing the full set.
6. `ConfigJSONReader.readModelType` (existing call site at
   `ModelLibraryManager.swift:161-171`) routes through the new
   helper without changing the VLM upgrade outcome for the existing
   fixtures.

## Risks

- **Parameter-count derivation is approximate.** Computing from
  layer dims misses gating layers, embedding tying, MoE expert
  counts. Document the formula and treat any output as "marketing
  size", not exact. Misreporting an 8B as 7.4B will frustrate
  users — when uncertain, prefer the directory-name regex.
- **`config.json` schema is not stable across families.** Pixtral
  and Llama4 nest sampling-relevant keys under `text_config` (the
  existing Gemma 4 MoE check at `MLXSwiftEngine.swift:225-246`
  already deals with this). The reader must walk both top-level and
  `text_config`.
- **Scan-time I/O cost.** Today the scan does one `config.json`
  read per VLM-detect call. This ticket adds a second read in the
  same path. Mitigation: have `ConfigJSONReader` cache the parsed
  JSON for the duration of a single scan (a request-scoped
  dictionary keyed by directory URL is sufficient — no eviction
  needed; the scan is one-shot).

## Time / effort estimate

~1–2 days. `ConfigJSONReader` (shared with the override ticket —
~3h if not already there), param-count derivation (~3h —
boundary cases dominate), `LocalModel` field add + Codable
back-compat (~1h), row chip extensions (~1h), `ModelCardView`
(~3h), tests with fixtures for at least Qwen3, Llama3, Gemma2,
mlx-community 4-bit (~2h).

---

## Decomposition

**GH issue:** [#14](https://github.com/buddhabelly/Mac-MLX/issues/14)
**Prereqs:** see #13 — shares `ConfigJSONReader`
**Cross-ticket coordination:** with #13 (per-model defaults).
**Recommended sequence:** #13's prep PR (extracting
`ConfigJSONReader`) lands first; then #13 and #14 build atop in
parallel.

### Atomic sub-tasks

1. **(Depends on #13's `ConfigJSONReader` prep)** Extend reader
   with `readArchitectureInfo`: param count from layer dims,
   context window from `max_position_embeddings`,
   `quantization_config.bits`, `model_type` — files:
   `MacMLXCore/Sources/MacMLXCore/Managers/ConfigJSONReader.swift`
   — test: Qwen3-8B fixture → `parameterCount: "8B"`,
   `architecture: "qwen3"`, `contextWindow: 32768`.
2. **`LocalModel.contextWindow: Int?` field** with back-compat
   `decodeIfPresent` — files:
   `MacMLXCore/Sources/MacMLXCore/Models/LocalModel.swift`
   — test: legacy decode → nil; current decode round-trips.
3. **Wire reader into `ModelLibraryManager.buildLocalModel`**
   — files: `ModelLibraryManager.swift` — test: scan returns
   populated `parameterCount`, `architecture`, `contextWindow`.
4. **Authoritative quantization** via `config.json`'s
   `quantization_config.bits`; name-suffix regex stays as
   fallback — files: same — test: model with config-bits=4 but
   no `-4bit` suffix → chip still shown.
5. **Param-count fallback chain** (config metadata → layer-dim
   math → directory-name regex) — files:
   `ConfigJSONReader.swift` — test: each fallback engages for
   its fixture.
6. **Scan-time I/O caching** (per-scan parsed-JSON dict to
   avoid duplicate reads) — files: same — test: scan with
   `ConfigJSONReader` calls `Data(contentsOf:)` ≤ once per dir.
7. **Compact chips in `LocalModelRow`** — files:
   `macMLX/macMLX/Views/Library/LocalModelRow.swift` — test:
   chips render when fields non-nil; suppressed when nil.
8. **`ModelCardView`** panel — files: new
   `macMLX/macMLX/Views/Library/ModelCardView.swift` — test:
   render with full architecture set.
9. **Remove `// Deferred — v0.3+` markers** at
   `ModelLibraryManager.swift:127-128` — files: same — test:
   grep-guard in CI.

### PR boundaries

One PR for sub-tasks 1–9 assuming #13's `ConfigJSONReader` prep
already merged. If #14 ships before #13, the reader extraction
moves into this PR's first commit.

### Risks (decomp lens)

Param-count derivation is approximate (misses gating layers,
embedding tying, MoE expert counts). Document the formula
inline; mark estimate as approximate in `ModelCardView` UI.
