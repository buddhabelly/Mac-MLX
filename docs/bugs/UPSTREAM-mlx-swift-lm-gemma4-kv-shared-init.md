# UPSTREAM: mlx-swift-lm — Gemma 4 KV-shared init mismatch

**Status:** open · finding documented · not filed upstream yet
**Target repo:** `ml-explore/mlx-swift-lm`
**Pinned version where reproduced:** `3.31.3` (Mac-MLX `Package.resolved`)
**Related upstream issue:** [`ml-explore/mlx-swift-lm#282`](https://github.com/ml-explore/mlx-swift-lm/issues/282)
(three Gemma 4 gaps already triaged; this is a fourth, distinct gap.
File a comment on #282 rather than a duplicate issue if/when surfacing.)

## Why this lives in Mac-MLX docs, not upstream yet

Local-first: validate the patch in our fork before bothering upstream
maintainers with an issue we haven't reproduced cleanly under test. Open
upstream once we have a tested local-fork override that exercises the
fix on real weights.

---

## Symptom

Loading a Gemma 4 checkpoint with `num_kv_shared_layers > 0` (default in
published Gemma-4 configs is `20`) fails at weight resolution. The
safetensors file has no `k_proj` / `v_proj` / `k_norm` / `v_norm` tensors
for the upper `num_kv_shared_layers` layers, but the Swift port allocates
those modules eagerly for every layer — so the weight loader looks for
keys that don't exist.

## Root cause

`Gemma4Text.swift:252-261` in mlx-swift-lm 3.31.3 unconditionally
allocates the projection + norm modules for every layer:

```swift
self._kProj.wrappedValue = Linear(dim, nKvHeads * effectiveHeadDim, bias: false)
if !useKeqV {
    self._vProj.wrappedValue = Linear(dim, nKvHeads * effectiveHeadDim, bias: false)
}
self._oProj.wrappedValue = Linear(nHeads * effectiveHeadDim, dim, bias: false)

self._qNorm.wrappedValue = RMSNorm(dimensions: effectiveHeadDim, eps: config.rmsNormEps)
self._kNorm.wrappedValue = RMSNorm(dimensions: effectiveHeadDim, eps: config.rmsNormEps)
self._vNorm.wrappedValue = RMSNormNoScale(eps: config.rmsNormEps)
```

The runtime forward branch at `Gemma4Text.swift:297-323` already handles
the `sharedKV` path correctly — only the init is missing the gate.

## Upstream Python fix (already shipped)

mlx-lm Python commit
[`4f5cbd2`](https://github.com/ml-explore/mlx-lm/commit/4f5cbd2) — landed
between `mlx-lm` 0.31.2 and 0.31.3 — gates the allocation:

```python
# mlx_lm/models/gemma4_text.py
self.has_kv = layer_idx < config.num_hidden_layers - config.num_kv_shared_layers
...
self.q_proj = nn.Linear(dim, self.n_heads * self.head_dim, bias=False)
if self.has_kv:
    self.k_proj = nn.Linear(dim, self.n_kv_heads * self.head_dim, bias=False)
    if not self.use_k_eq_v:
        self.v_proj = nn.Linear(dim, self.n_kv_heads * self.head_dim, bias=False)
self.o_proj = nn.Linear(self.n_heads * self.head_dim, dim, bias=False)

self.q_norm = nn.RMSNorm(self.head_dim, eps=config.rms_norm_eps)
if self.has_kv:
    self.k_norm = nn.RMSNorm(self.head_dim, eps=config.rms_norm_eps)
    self.v_norm = RMSNormNoScale(self.head_dim, eps=config.rms_norm_eps)
```

And the forward path raises explicitly if `shared_kv is None` and
`not has_kv`:

```python
if shared_kv is not None:
    keys, values = shared_kv
elif not self.has_kv:
    raise ValueError(
        f"Layer {self.layer_idx} is a KV-shared layer but received no shared_kv"
    )
else:
    # ... existing path
```

## Proposed Swift port

Mirror the Python fix, with two Swift-specific wrinkles:

1. `@ModuleInfo(key: "k_proj") var kProj: Linear` must become
   `Optional<Linear>`. Same for `vProj`, `kNorm`, `vNorm`. Property
   wrappers accept optional types but the load path needs to treat a
   missing key as expected for `!hasKV` layers.
2. `callAsFunction` already conditions on `sharedKV != nil` — just
   needs a typed-error fail-fast when both `sharedKV == nil && !hasKV`,
   matching the Python `ValueError`. Surface as a new
   `Gemma4Error.kvSharedLayerMissingSharedKV(layerIdx:)` so callers
   can distinguish from generic load failures.

```swift
let hasKV = layerIdx < config.numHiddenLayers - config.numKvSharedLayers

if hasKV {
    self._kProj.wrappedValue = Linear(dim, nKvHeads * effectiveHeadDim, bias: false)
    if !useKeqV {
        self._vProj.wrappedValue = Linear(dim, nKvHeads * effectiveHeadDim, bias: false)
    }
    self._kNorm.wrappedValue = RMSNorm(dimensions: effectiveHeadDim, eps: config.rmsNormEps)
    self._vNorm.wrappedValue = RMSNormNoScale(eps: config.rmsNormEps)
}
self.hasKV = hasKV
```

## Repro recipe (for upstream comment, once written)

Smallest published Gemma 4 with `num_kv_shared_layers > 0` accessible
from a Swift-only test rig. Candidates (from upstream #282's table):

- `mlx-community/gemma-4-E4B-it-assistant-bf16` (~182 MB) — but this
  is `model_type: gemma4_assistant` (Gap 1 of #282), so blocked
  before our gap fires.
- `mlx-community/gemma-4-26b-a4b-it-4bit` — 26B MoE, blocked by Gap 2
  of #282.
- `mlx-community/gemma-4-31b-it-4bit` — 31B dense; loads in current
  Swift port (per #282's Gap 3 description, the SIGTRAP fires at
  generate, not load — so this one passes the gap we're describing).

Implication: a clean repro on a **plain** `gemma4` checkpoint with
`num_kv_shared_layers > 0` may need a `gemma4` (not 4-assistant)
text-only model that doesn't fall into Gaps 2/3 first. Need to
identify or convert one before opening the upstream comment.

## Path forward

1. **Local fork override** of `Gemma4Text.swift` in a sibling SPM
   path (vendor the file) with the gate applied. Test against a
   `gemma4` checkpoint that's known to fail today.
2. **If the local override loads cleanly**, write a minimal Swift
   Testing probe in `MacMLXCoreTests/` exercising the patched
   weight-load path.
3. **Then comment on upstream #282** with the finding + repro + the
   tested patch. Don't open a duplicate top-level issue.

## Cross-refs in Mac-MLX

- Earlier debugging notes (incorrect root cause): documented
  mxfp4/mxfp8 Microscaling format as the load-failure cause. That
  diagnosis was wrong. The actual cause is the KV-shared-init gap
  identified here. mxfp4/mxfp8 may still be a parallel concern for
  GPT-OSS-Heretic et al, but it's a separate axis.
- Version mapping discovered while investigating:
  - `mlx-swift-lm 3.31.3` ↔ `mlx-lm 0.31.3` (share `.31.3` patch)
  - `mlx-swift-lm` releases are sparse: only `3.31.3`, `2.31.3`,
    `2.30.6`, … exist. No `3.31.2` tag. Python patches collapse
    into a single Swift release.
- Sibling project `SwiftLM` (cloned at `~/Documents/xcode.nosync/SwiftLM`)
  was earlier discussed for sandbox/submodule integration. Not
  related to this gap; left as separate ADR.
