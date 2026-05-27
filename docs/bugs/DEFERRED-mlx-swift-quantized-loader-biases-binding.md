# DEFERRED: mlx-swift Quantized* module loader — `biases` key not binding

**Status:** deferred · empirical observation only · no patch attempted
**Mac-MLX impact:** quantized Gemma 4 + GPT-OSS checkpoints fail to
load. Other quantized model families likely affected too — not
exhaustively tested.
**Two failed prior attempts at adjacent fixes** documented in
[UPSTREAM-mlx-swift-lm-gemma4-kv-shared-init.md](./UPSTREAM-mlx-swift-lm-gemma4-kv-shared-init.md)
— those attempts shipped patches that broke more than they fixed.
Picked up by the next session, not this one.

## Why deferred

Two consecutive patches against `Gemma4Text.swift` were structurally
informed but empirically wrong. The actual blocker is **not**
Gemma-4-architecture-specific — same error class hits across multiple
unrelated quantized checkpoints. Further patching without a primary-
source-validated repro is the same trap.

Per the feedback memory at
`~/.claude/projects/-Users-adammurphy-Documents-xcode-nosync-Mac-MLX/memory/feedback_validate_failure_mode_before_patching.md`:
get the error string + check safetensors keys + match against module
tree **before** proposing a patch. That work is bigger than the time
remaining in this session, and the advisor judgment was "smaller next
step, not another go."

## Empirical observations (load this when picking up)

### Error pattern

```
Model failed to load: Key <module.path>.biases not found in <ClassName>
```

Concrete instances observed in this session:

| Model | Quantization | Failing key |
|---|---|---|
| `huihui-ai/Huihui-gemma-4-E2B-it-abliterated-v2-mlx-8bit` | affine, 8-bit | `language_model.model.embed_tokens.biases not found in QuantizedEmbedding` |
| GPT-OSS variant (unnamed in transcript) | mxfp4 | `model.layers.0.mlp.experts.down_proj.biases not found in QuantizedSwitchLinear` |

The pattern is uniform: a `Quantized<X>` class fails to bind its
declared `.biases` (and presumably `.scales`) when loaded from a
safetensors that **does** contain those keys at the expected path.

### Safetensors verification (Huihui Gemma 4 E2B-it 8-bit)

```
language_model.model.embed_tokens.biases     # present
language_model.model.embed_tokens.scales     # present
language_model.model.embed_tokens.weight     # present
```

For every quantized linear in the file. The keys exist; the binding
fails on the Swift side.

### Class sites in mlx-swift (where to look)

- `QuantizedEmbedding` at `mlx-swift/Source/MLXNN/Quantized.swift:154`
  (subclass of `Embedding`, conforms to `Quantized` protocol)
- `QuantizedLinear` at `mlx-swift/Source/MLXNN/Quantized.swift:238`
  (subclass of `Linear`, conforms to `Quantized`)
- `QuantizedSwitchLinear` — does NOT appear in mlx-swift core; likely
  lives in mlx-swift-lm itself (for MoE expert routing). Worth
  locating before picking up.
- `Module.update(parameters:)` at
  `mlx-swift/Source/MLXNN/Module.swift:406` — the key-to-property
  binding entrypoint. The actual mismatch surfaces somewhere in this
  call's resolution path.

### What's NOT the bug

- Not a missing-class issue — `QuantizedEmbedding` and `QuantizedLinear`
  both exist in mlx-swift.
- Not Gemma-4 KV-shared-init — patched on a sibling branch, ruled out
  empirically. Patch reverted, retracted upstream
  ([comment on #282](https://github.com/ml-explore/mlx-swift-lm/issues/282#issuecomment-4555898182)).
- Not mxfp4/mxfp8 Microscaling format alone — the Huihui checkpoint is
  affine 8-bit and hits the same error class. mxfp may still be a
  separate concern but it's not THE blocker.

## Suggested path for next session

1. **Build a minimal Swift Testing repro** that loads
   `huihui-ai/Huihui-gemma-4-E2B-it-abliterated-v2-mlx-8bit` (smallest
   case-confirmed checkpoint) via mlx-swift-lm 3.31.3 stock and
   captures the load error. No patches yet.
2. **Trace the key-binding path** in `Module.update(parameters:)`:
   walk it under the debugger or via print-instrumentation. Compare
   against what the safetensors index actually offers for the offending
   keys.
3. **Bisect mlx-lm Python** to find the version that *does* load the
   same checkpoint — Python `0.31.2` was reported as working for
   adjacent Gemma 4 cases. If `0.31.2`-with-the-same-checkpoint works
   in Python, the diff between Python's quant loader and Swift's
   shows up cleanly.
4. **Only after the trace** propose a patch. Don't infer from Python
   commit messages this time.
5. **Upstream filing**: a clean Swift Testing repro + the trace output
   gives upstream maintainers something to triage. Posting before
   that earns the noise the prior comment did.

## What's safe to ship until then

v0.5.2 (already shipped, already on the user's machine). Non-quantized
checkpoints and quantized checkpoints that don't trigger this binding
pattern still work.

## Cross-refs

- [UPSTREAM-mlx-swift-lm-gemma4-kv-shared-init.md](./UPSTREAM-mlx-swift-lm-gemma4-kv-shared-init.md) — the wrong patch attempt + its retraction
- Upstream issue cluster: [ml-explore/mlx-swift-lm#282](https://github.com/ml-explore/mlx-swift-lm/issues/282) (three Gemma 4 gaps; my "Gap 4" comment retracted)
- Feedback memory: `feedback_validate_failure_mode_before_patching` — the lesson from this session
