# Sampler-surface ticket family — lint report (2026-05-27)

**Scope:** the 7 files listed in this report's prompt
(`expose-full-sampling-parameter-surface.md`,
`parameters-inspector-textbox-inputs.md`,
`sampler-surface-audit-mlx-swift-lm.md`,
`sampler-surface-widen-generation-parameters.md`,
`sampler-surface-openai-handler.md`,
`sampler-surface-ollama-handler.md`,
`sampler-surface-inspector-ui.md`).
**Method:** mechanical link / anchor / file-path / status checks
against the working tree on branch `docs/improve-parameters-inspector`.

---

## Broken references found

None. Every `[label](./path.md)` link across the seven files resolves
to a sibling file that exists on disk. The complete set of internal
cross-references checked:

| File | Line | Link target | Resolves? |
|---|---|---|---|
| expose-full-sampling-parameter-surface.md | 50 | `./sampler-surface-audit-mlx-swift-lm.md` | yes |
| expose-full-sampling-parameter-surface.md | 79 | `./sampler-surface-audit-mlx-swift-lm.md` | yes |
| expose-full-sampling-parameter-surface.md | 83 | `./sampler-surface-widen-generation-parameters.md` | yes |
| expose-full-sampling-parameter-surface.md | 87 | `./sampler-surface-openai-handler.md` | yes |
| expose-full-sampling-parameter-surface.md | 91 | `./sampler-surface-ollama-handler.md` | yes |
| expose-full-sampling-parameter-surface.md | 94 | `./sampler-surface-inspector-ui.md` | yes |
| expose-full-sampling-parameter-surface.md | 97 | `./parameters-inspector-textbox-inputs.md` | yes |
| expose-full-sampling-parameter-surface.md | 103 | `./parameters-inspector-textbox-inputs.md` | yes |
| parameters-inspector-textbox-inputs.md | 6 | `./sampler-surface-inspector-ui.md` | yes |
| sampler-surface-widen-generation-parameters.md | 4 | `./expose-full-sampling-parameter-surface.md` | yes |
| sampler-surface-widen-generation-parameters.md | 5 | `./sampler-surface-audit-mlx-swift-lm.md` | yes |
| sampler-surface-widen-generation-parameters.md | 33 | `./sampler-surface-audit-mlx-swift-lm.md` | yes |
| sampler-surface-openai-handler.md | 4 | `./expose-full-sampling-parameter-surface.md` | yes |
| sampler-surface-openai-handler.md | 5 | `./sampler-surface-widen-generation-parameters.md` | yes |
| sampler-surface-openai-handler.md | 29 | `./sampler-surface-audit-mlx-swift-lm.md` | yes |
| sampler-surface-ollama-handler.md | 4 | `./expose-full-sampling-parameter-surface.md` | yes |
| sampler-surface-ollama-handler.md | 5 | `./sampler-surface-widen-generation-parameters.md` | yes |
| sampler-surface-inspector-ui.md | 4 | `./expose-full-sampling-parameter-surface.md` | yes |
| sampler-surface-inspector-ui.md | 6 | `./sampler-surface-widen-generation-parameters.md` | yes |
| sampler-surface-inspector-ui.md | 8 | `./sampler-surface-audit-mlx-swift-lm.md` | yes |
| sampler-surface-inspector-ui.md | 11 | `./parameters-inspector-textbox-inputs.md` | yes |
| sampler-surface-inspector-ui.md | 30 | `./sampler-surface-audit-mlx-swift-lm.md` | yes |
| sampler-surface-inspector-ui.md | 65 | `./parameters-inspector-textbox-inputs.md` | yes |

The audit file (`sampler-surface-audit-mlx-swift-lm.md`) refers to its
parent epic in plain text + inline code on line 7 — not a clickable
link, target file exists, fine.

## Suspicious citations (file:line possibly stale)

None today. All Swift-file citations spot-checked against the working
tree match:

| File | Citation | Resolves to (on disk) |
|---|---|---|
| expose-full-sampling-parameter-surface.md L17 | `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift:48-65` | `GenerationParameters` struct, lines 48-65 — match |
| expose-full-sampling-parameter-surface.md L18 | `HummingbirdServer.swift:696-700` | `GenerationParameters(...)` init in `/v1/chat/completions` handler, lines 696-700 — match |
| expose-full-sampling-parameter-surface.md L19 | `HummingbirdServer.swift:826-830` | `GenerationParameters(...)` init in `/api/chat` handler, lines 826-830 — match |
| sampler-surface-ollama-handler.md L10 | `OllamaChatRequest.Options` ~line 147 | struct on line 147 — match |
| sampler-surface-ollama-handler.md L10 | `OllamaGenerateRequest.Options` ~line 158-160 | struct on line 160, parent on 159 — close enough |
| parameters-inspector-textbox-inputs.md L32 | `ParametersInspector.swift:45-81` (Max Tokens row) | lines 45-81 are the Max Tokens row — match |
| parameters-inspector-textbox-inputs.md L62 | `ParametersInspector.swift:169` (parameterRow helper) | helper declared at line 169 — match |
| sampler-surface-inspector-ui.md L77 | `ParametersInspector.swift:169` | same — match |
| sampler-surface-audit-mlx-swift-lm.md (whole "Citations index" section) | `MacMLXCore/.build/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/Evaluate.swift` line ranges | checkout present; spot-checked `GenerateParameters` (54-139) and `sampler()` (141-153) — match |
| sampler-surface-audit-mlx-swift-lm.md L101-106 | `MacMLXCore/.build/checkouts/mlx-swift/Source/MLX/State.swift:34-37` | checkout present; cited file exists |

Caveat: line numbers in `MacMLXCore/Sources/...` and
`macMLX/macMLX/Views/...` will shift as soon as the widen / handler /
UI tickets land. The upstream-checkout citations under
`MacMLXCore/.build/checkouts/mlx-swift-lm/` and `.../mlx-swift/` are
pinned to specific revisions (3.31.3 / `1c05248bb…`), so those stay
stable for the lifetime of this epic — re-audit only when the SPM pin
bumps.

## Anchor mismatches

None — no `[text](./other.md#anchor)`-style links in any of the seven
files. Every relative link points at a whole file, no fragment.

## Status field issues

| File | Issue | Severity |
|---|---|---|
| `sampler-surface-audit-mlx-swift-lm.md` | **Missing `**Status:**` line entirely.** All other files in the family have one. Should be marked `done` (the audit is complete and dated) or `draft` if the family is still pre-implementation. | cosmetic / one-line fix |
| `expose-full-sampling-parameter-surface.md` | `**Status:** parent / epic (not implemented as a single PR — see child tickets)` — descriptive, not one of the prompt's `draft \| open \| in-progress \| done` enum. Intentional for an epic. | informational, not a defect |
| `parameters-inspector-textbox-inputs.md` | `**Status:** cross-cutting spec (not a single deliverable)` — same shape. Intentional for a spec. | informational, not a defect |

All four child tickets (`widen`, `openai`, `ollama`, `inspector-ui`)
have `**Status:** draft (not yet a GH issue)`. The leading token
matches the enum; the parenthetical is annotation.

## Blocked-by graph inconsistencies

None. The parent epic states (lines 78-99):

> Order matters: each child after the audit can land independently,
> but the audit blocks everything else.
> 1. audit (blocks all other children)
> 2. widen
> 3. openai
> 4. ollama
> 5. inspector-ui (must follow textbox-inputs spec)

Each child's `**Blocked by:**` agrees:

| Child | Declares blocked by | Consistent with parent? |
|---|---|---|
| widen | audit | yes |
| openai | widen | yes (transitively blocked by audit via widen) |
| ollama | widen | yes |
| inspector-ui | widen **and** audit | yes (parent says inspector-ui binds to widen's fields; redundant but stricter, not wrong) |

The textbox-inputs spec is invoked by inspector-ui as a `**Required
spec:**`, not a `**Blocked by:**`. The parent epic agrees ("Must
follow the spec at parameters-inspector-textbox-inputs.md"). The two
forms are consistent — spec compliance is a *constraint on* the
inspector-ui ticket, not a prerequisite *deliverable*.

## Summary

One missing `**Status:**` line on the audit file. Zero broken
cross-references, zero broken anchors (none present to break), zero
stale Swift file:line citations. Two non-defects in the Status check:
the epic and the cross-cutting spec use intentional descriptive
statuses outside the `draft|open|in-progress|done` enum because
they're not deliverable tickets — neither needs changing.

**Fix-needed: no.** The audit's missing Status is one line of
trivially-correctable cosmetic noise, not a blocker for anything
downstream.
