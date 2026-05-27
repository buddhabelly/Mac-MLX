# v0.6.0 release notes — DRAFT (2026-05-27)

**Status:** draft, not for publication. Tracks what's queued for v0.6
across branches not yet merged to main.
**Scope window:** v0.5.0 (2026-05-10) → present.

---

## Headline summary

v0.6 is shaping up as a **quality-of-life + planning-foundation**
release rather than a marquee-feature release. The shippable user-
facing change so far is **recursive nested-directory model discovery**,
which fixes the silent empty-library footgun for users who organise
their downloads in HuggingFace's `<org>/<repo>/` shape. Alongside that,
v0.6 lays the planning foundation for a major **sampling parameter
surface expansion** (top_k / min_p / repetition / frequency / presence
penalties end-to-end across engine, OpenAI + Ollama handlers, and the
Parameters Inspector), and ships `AGENTS.md` plus a re-quantization
developer tool to support the work ahead.

## Added

- **Recursive nested-directory model scan** (v0.6, library). The Models
  tab and CLI `macmlx list` now find MLX checkpoints stored in
  HuggingFace-style `<models>/<org>/<repo>/` layouts, not just
  immediate children of the model directory. `ModelLibraryManager.scan(_:)`
  recurses up to a caller-controlled `maxDepth` (default 2 = HF
  org+repo), treats any directory matching `ModelFormat.detect` as a
  leaf (no descent into model internals), and uses the path relative to
  the scan root as `LocalModel.id` so colliding leaf names across orgs
  stay distinguishable while flat-layout ids stay unchanged.
  Pre-v0.6 users with flat `<models>/<repo>/` layouts see no behaviour
  change. 5 new tests cover the nested-discovery case, mixed flat+nested
  in the same root, the don't-recurse-into-models invariant, the
  `maxDepth=1` pre-patch opt-in, and deeper `maxDepth=3` discovery.

## Changed

(No user-visible behaviour changes or schema migrations landed this
cycle beyond the scan-recursion change above. The v0.5.0 settings audio
foundation — `audioEnabled` / `sttModel` / `ttsModel` / `ttsVoice` /
`ttsAutoSpeak` — remains schema-only; no STT/TTS runtime in v0.6.)

## Fixed

(No bug-fix-only commits landed since v0.5.0. The v0.6 scan-recursion
change above arguably fixes the long-standing "manually-copied HF-org-
layout models don't appear" footgun, but it ships as an Added entry
because the recursion behaviour is opt-in via `maxDepth` and is
genuinely new capability.)

## Planning artefacts shipped (not user-visible features)

These changes matter to contributors and to v0.6.x / v0.7 trajectory,
but don't change runtime behaviour for end users.

- **`AGENTS.md` foundation doc.** Project-foundational document, sits
  next to `CLAUDE.md`. `CLAUDE.md` keeps the long-form vision and v0.1+
  deliverables; `AGENTS.md` is the "what to read at session start" +
  actor map + orchestration discipline document. Covers worktree
  discipline (`task/<name>` branches under `.claude/worktrees/`, never
  commit to main, merge only on explicit approval), branch convention
  table, commit format, ticket format already in use under
  `docs/features/`, handoff protocol, and the delegation matrix
  (Explore / codex-delegate / Plan / general-purpose / advisor). Three-
  target layout (`MacMLXCore`, `macMLX`, `macmlx-cli`) + `scripts/`,
  actor table reflecting the actual code, build commands for all three
  targets + the release DMG pipeline, and the persistence map under
  `~/.mac-mlx/` (including v0.5's `mcp.json`).
- **Sampling parameter surface — epic + audit.** Multi-ticket plan for
  the biggest v0.6+ feature ahead. `expose-full-sampling-parameter-surface.md`
  is the parent / epic; five child tickets each scoped to one PR-sized
  chunk of work:
  - `sampler-surface-audit-mlx-swift-lm.md` (Phase 0, **already complete**
    — findings doc with line citations against mlx-swift-lm 3.31.3)
  - `sampler-surface-widen-generation-parameters.md` (struct + engine)
  - `sampler-surface-openai-handler.md` (decode + 400 on unsupported)
  - `sampler-surface-ollama-handler.md` (same, `/api/chat` +
    `/api/generate`)
  - `sampler-surface-inspector-ui.md` (uses the textbox spec)
  - `parameters-inspector-textbox-inputs.md` becomes a cross-cutting
    spec: every new continuous-value slider must pair with a
    `TextField`, mirroring the Max Tokens row pattern.

  **Audit verdict for mlx-swift-lm 3.31.3:** engine supports `top_k`,
  `min_p`, `repetition_penalty` + `repetition_context_size`,
  `frequency_penalty` + `frequency_context_size`, and `presence_penalty`
  + `presence_context_size` end-to-end. Engine-blocked: `seed` (no
  public RNG injection API — long-term fix is an upstream PR; per-
  request RNG isolation already holds via TaskLocal `withRandomState`,
  reproducibility does not) and `stop` substring sequences (the engine
  stops on token IDs only — substring stops must be implemented HTTP-
  handler-side as a streaming matcher with early AsyncStream
  termination).
- **Additional v0.6+ feature tickets in progress.** Eight further
  feature tickets being drafted concurrently for follow-up work,
  including (untracked / draft list — to be revised before publish):
  `auto-unload-jit.md`, `model-card-display-ui.md`, `model-presets.md`,
  `model-ttl.md`, `per-model-defaults-override.md`,
  `prefill-caching.md`, `prompt-caching.md`, `tool-calling.md`. None
  of these are shipping in v0.6 itself; they queue work for v0.6.x /
  v0.7.
- **`scripts/convert-model.sh` developer tool.** Wrapper around
  `python -m mlx_lm convert` in a uv-managed venv at
  `scripts/model-convert/.venv` (bootstrapped on first run, ~313 MB,
  gitignored). Lets a developer convert MX-format checkpoints to
  affine so mlx-swift-lm 3.31.x can load them — addresses the failing
  `Key …biases not found in …QuantizedLinear` error class users hit on
  certain HF MX-quantized models. Not shipped with `macMLX.app` or
  `macmlx` CLI; lives under `scripts/` alongside `build.sh` and
  friends. Pinned to `mlx-lm>=0.22`, Python 3.13 per project
  convention. Caveat surfaced during validation: `mlx-lm 0.31.3` cannot
  read mxfp4-quantized GptOss checkpoints (its loader expects affine
  `biases` keys even when the source is MX format) — useful for
  `{bf16, affine}` sources today; mxfp4 source support depends on
  future mlx-lm releases.

## Known issues / deferred

Items tracked in `docs/features/` that are **not** shipping in v0.6 —
preview of what's coming.

- **Full sampling parameter surface — runtime work.** Epic is planned
  and the audit is locked, but the four implementation children
  (widen-generation-parameters, openai-handler, ollama-handler,
  inspector-ui) are not yet started. Today every layer is still hard-
  coded to the same four fields (`temperature`, `top_p`, `max_tokens`,
  `stream`); OpenAI clients sending `seed` / `frequency_penalty` /
  `presence_penalty` / `stop` have those values silently dropped.
  Locked Inspector UI layout: Top K in the main section + Min P /
  Repetition Penalty (+ window) / Frequency / Presence in Advanced.
  Seed + stop rows deferred until the upstream / handler work lands.
- **STT / TTS runtime.** Settings schema (`audioEnabled`, `sttModel`,
  `ttsModel`, `ttsVoice`, `ttsAutoSpeak`) has been in place since
  v0.5.0 with audio-off defaults; the actual audio runtime is queued
  for a later v0.6.x or v0.7.
- **Multi-model pool pin persistence.** v0.5.0 shipped LRU + per-row
  pin button, but pinned-model state is in-memory only — pins reset
  across app restarts. Persistence is a known follow-up.
- **Ollama multimodal HTTP.** v0.5.0 added OpenAI multimodal
  (`content: [{type: image_url, …}]`) to `/v1/chat/completions`, but
  Ollama's `/api/chat` / `/api/generate` stay text-only — Ollama's
  wire format uses a separate top-level `images: [base64]` field,
  which needs handler-side decoding work.
- **Prompt cache for VLM.** v0.5.0's VLM engine bypasses the
  hot/cold KV prompt cache (multimodal cache keys would need to fold
  image bytes into the chained hash); text-only LLM models retain the
  full prompt-cache flow.

## Migration notes

- **Settings schema** unchanged in v0.6 — no `~/.mac-mlx/settings.json`
  migration required.
- **Model directory layout** — pre-v0.6 users with flat
  `<models>/<repo>/` layouts see no behaviour change from the recursive
  scan. Users with previously-undiscovered nested
  `<models>/<org>/<repo>/` layouts will see additional models appear
  in the Models tab and `macmlx list` after upgrade. The `LocalModel.id`
  for any newly-discovered nested model is its path relative to the
  scan root (e.g. `mlx-community/Qwen3-8B-4bit`); flat-layout ids
  remain unchanged.
- **`~/.mac-mlx/model-params/*.json`** — flat-layout model files
  unaffected. Newly-discovered nested models will have no persisted
  parameters file on first use and will fall back to the Parameters
  Inspector defaults (temperature, top_p, max_tokens, system).
- **No CHANGELOG.md changes yet** — this draft is consolidated into
  `CHANGELOG.md` only when v0.6 actually tags.
