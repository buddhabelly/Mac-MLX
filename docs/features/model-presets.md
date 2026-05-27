# FEATURE: Model presets — pin sampling param sets, switch quickly

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Managers/ModelParametersStore.swift`
  (new sibling actor `PresetStore`; reuse the path/encoding pattern at
  `ModelParametersStore.swift:127-133`)
- `macMLX/macMLX/Views/Chat/ParametersInspector.swift:11-165` (preset
  picker row above the Sampling section + "Save current as preset…" /
  "Manage presets…" affordances)
- `MacMLXCore/Sources/MacMLXCore/Managers/ModelParametersStore.swift:68`
  (`ModelParameters.default` — semantic interplay with presets, see
  Composition below)
**Cross-refs:**
- [per-model-defaults-override.md](./per-model-defaults-override.md) —
  the **compose order** between author-recommended defaults, presets,
  and per-model overrides is decided in that ticket; this one
  consumes the decision.
- [expose-full-sampling-parameter-surface.md](./expose-full-sampling-parameter-surface.md)
  — once Top K / Min P / repetition / frequency / presence land, the
  preset payload must round-trip those too.
- [sampler-surface-inspector-ui.md](./sampler-surface-inspector-ui.md)
  — preset row lives above the Sampling section that ticket reshapes.

---

## Problem

The Parameters Inspector persists exactly one `ModelParameters` value
per loaded model to `~/.mac-mlx/model-params/<percent-encoded-id>.json`
(see `ModelParametersStore.save(_:for:)` at
`ModelParametersStore.swift:112-118`). Power users keep three or four
"modes" they cycle between — *Creative* (temp 1.0, top_p 0.98),
*Deterministic* (temp 0.1, top_p 0.5), *Research repro* (low temp,
fixed seed once seed is wired) — and today the only way to switch is
to retype the slider values by hand. They get lost between sessions
unless the user happened to be on the model they tuned for.

## Proposed solution / Task

Introduce **named presets**: model-agnostic by default, stored at
`~/.mac-mlx/presets/<percent-encoded-name>.json`. UI: a picker row
above the Sampling section in `ParametersInspector` plus a "Save
current as preset…" button next to "Reset to Defaults" (line 149).
Selecting a preset writes its values into the current
`ModelParameters` and calls `params.persist()` so the per-model JSON
captures the applied state (presets seed the model overrides; they
do **not** layer dynamically at request time).

### File shape (`~/.mac-mlx/presets/<name>.json`)

```json
{
  "name": "Creative",
  "temperature": 1.0,
  "topP": 0.98,
  "maxTokens": 4096,
  "systemPrompt": null,
  "compatibleModels": null,
  "schemaVersion": 1
}
```

- `name` is the user-supplied label; the filename is the percent-
  encoded form using the same allowed-character set as
  `ModelParametersStore.fileURL(for:)` at line 127.
- Any field set to `null` (or absent) means "don't touch this field
  on apply" — presets are a *partial* overlay.
- `compatibleModels: [String]?` is an optional filter; when present,
  the preset is hidden in the picker for models whose ID doesn't
  match any entry (prefix match — `mlx-community/Qwen3` matches
  `mlx-community/Qwen3-8B-4bit`).
- `schemaVersion` exists from day one so the v0.6+ widened sampler
  fields can be added without a silent-decode footgun.

### Storage actor

`PresetStore` mirrors `ModelParametersStore`:
- `init(directory: URL? = nil, fileManager: FileManager = .default)`
  defaulting to `DataRoot.macMLX("presets")`.
- `list() async -> [Preset]` — sorted by name.
- `save(_ preset: Preset) async throws` — atomic write, prettyPrinted
  sortedKeys to mirror line 115.
- `delete(name: String) async`.
- `load(name: String) async -> Preset?`.

### Composition order

Presets seed `ModelParameters`; they don't layer at request time.
The full read-order **after [per-model-defaults-override.md](./per-model-defaults-override.md) lands** is:

```
factory defaults (ModelParameters.default at :68)
  └─> overlaid by generation_config.json (author defaults, per-model)
       └─> overlaid by preset (when user picks one in the dropdown)
            └─> overlaid by per-model edits saved to ~/.mac-mlx/model-params/
```

Picking a preset *captures* the result of steps 1–3 into the model's
per-model JSON. "Reset to Defaults" still resets to the
author-recommended values (step 1+2), not back through the preset.

## Scope (in)

- `PresetStore` actor + `Preset` struct in MacMLXCore.
- "Apply preset" picker row in `ParametersInspector`.
- "Save current as preset…" sheet — prompts for a name, warns on
  overwrite.
- "Manage presets…" sheet — list, rename, delete.
- Three shipped built-in presets surfaced read-only: *Creative*,
  *Balanced (factory)*, *Deterministic*. Stored at app-bundle
  resources path, not on disk; user-saved presets on disk shadow
  built-ins of the same name.
- `compatibleModels` filtering in the picker.

## Scope (out)

- Per-request preset application via the HTTP API. (Possible
  follow-up; out of scope here to keep the OpenAI/Ollama handlers
  stable.)
- Sharing / import / export. JSON files are user-writable on disk;
  copy-paste between Macs is the v1 story.
- Preset versioning / undo history.
- Tying presets to LoRA adapters. Adapter selection stays in its own
  picker; presets cover sampling + system prompt only.

## Acceptance

1. Creating a preset writes a file under `~/.mac-mlx/presets/` whose
   name round-trips through the same percent-encoding as
   `ModelParametersStore.fileURL(for:)`.
2. Applying a preset updates every non-`null` field in the current
   `ModelParameters` and calls `persist()` so the per-model JSON
   captures it. `null` fields leave the current value untouched.
3. Picker is hidden / shows "(filtered out)" when
   `compatibleModels` excludes the loaded model.
4. Built-in *Balanced (factory)* preset values equal
   `ModelParameters.default` byte-for-byte at line 68.
5. Decoding a v1 preset file produced before the v0.6 sampler widen
   does not blow up — unknown future fields default per
   `decodeIfPresent`.
6. Renaming a preset moves the underlying file (not copy+delete) and
   does not change `schemaVersion`.

## Risks

- **Picker discoverability.** A second dropdown above the sliders
  could clutter the Inspector. Mitigation: ship collapsed by default
  if no user presets exist; only the three built-ins show.
- **Name collisions on case-insensitive filesystems.** APFS is
  case-insensitive by default — `Creative` and `creative` collide on
  disk. Normalise to NFC + lowercase for the filename derivation;
  preserve display casing inside the JSON `name` field.
- **Compose-order ambiguity.** This ticket cannot land alone — the
  precedence is meaningless until
  [per-model-defaults-override.md](./per-model-defaults-override.md)
  defines what "defaults" means. Block on that ticket's decision.

## Time / effort estimate

~1 day. Storage actor + struct (~2h), Inspector UI (~3h), built-in
presets + filter logic (~2h), tests (~1h). Add another half-day if
the "Manage presets" sheet ends up needing a custom list editor.

---

## Decomposition

**GH issue:** [#12](https://github.com/buddhabelly/Mac-MLX/issues/12)
**Prereqs:** ideally **#4 lands first** so presets can persist the
widened sampling field surface. Compose-order ambiguity flagged in
Risks above is resolved by #13 (per-model defaults) — sequence
#13 → #12 if compose-order matters for built-in presets.
**Cross-ticket coordination:** with #13. Compose order:
factory → generation_config.json (#13) → preset (#12) → per-model
edits. Both tickets touch `ModelParametersStore`.

### Atomic sub-tasks

1. **`PresetStore` actor + `Preset` struct** with disk schema at
   `~/.mac-mlx/presets/<percent-encoded-name>.json` — files: new
   `MacMLXCore/Sources/MacMLXCore/Managers/PresetStore.swift`
   — test: create + load + delete round-trip.
2. **Three built-in presets** (Creative, Balanced, Deterministic)
   shipped as bundle resources — files: same + `Resources/Presets/`
   — test: built-in Balanced equals `ModelParameters.default`
   byte-for-byte.
3. **Apply-preset compose logic** — files: same — test: `null`
   fields in preset do NOT touch current value; non-null fields
   overwrite + persist via `ModelParametersStore`.
4. **`compatibleModels: [String]?` filter** — files: same — test:
   loaded model not in list → picker hides preset or shows
   "(filtered out)".
5. **UI picker + "Save current as preset" + "Manage presets" sheets**
   — files: `macMLX/macMLX/Views/Inspector/ParametersInspectorView.swift`
   + new sheet views — test: manual; document the click-through.
6. **Rename = move (not copy+delete)** — files:
   `PresetStore.swift` — test: rename preserves inode;
   `schemaVersion` unchanged.

### PR boundaries

One PR for sub-tasks 1–6. Sub-task 5 (UI) is the largest piece
— if it grows past ~300 LOC, split storage (1–4, 6) from UI (5).

### Risks (decomp lens)

APFS case-insensitivity (`Creative` vs `creative`) — normalise to
NFC + lowercase for filename derivation; preserve display casing
in the JSON body.
