# AGENTS.md — Mac-MLX

Native macOS LLM inference app + CLI for Apple Silicon. SwiftUI GUI,
Hummingbird HTTP server (OpenAI- and Ollama-compatible), mlx-swift-lm
in-process inference. Swift 6 strict concurrency. macOS 14+, Apple
Silicon only.

`CLAUDE.md` is the long-form project context and vision. **This file
is the session-start brief and orchestration playbook.**

---

## Session start

1. Re-read this file + `CLAUDE.md`.
2. `git log --oneline -10` — what landed recently.
3. `git branch --show-current` — confirm where you are.
4. Skim `docs/features/` for the active ticket family. Open tickets
   declare their parent / blockers in the frontmatter; respect the
   dependency order.

---

## Project layout

```
Mac-MLX/
├── AGENTS.md                       # this file
├── CLAUDE.md                       # long-form project context
├── .claude/                        # specs, conventions, plans
│   ├── architecture.md
│   ├── swift-conventions.md
│   ├── features/                   # per-feature spec docs
│   └── ...
├── MacMLXCore/                     # SPM library: engine, server, managers
│   ├── Package.swift
│   ├── Sources/MacMLXCore/
│   └── Tests/MacMLXCoreTests/
├── macMLX/                         # Xcode project: SwiftUI GUI
│   ├── macMLX.xcodeproj
│   └── macMLX/                     # views, AppState, EngineCoordinator
├── macmlx-cli/                     # SPM executable: CLI + TUI
│   ├── Package.swift
│   ├── Sources/macmlx/
│   └── Tests/macmlxTests/
├── docs/                           # tickets (open + done)
│   └── features/                   # FEATURE / EPIC / SPEC docs
├── scripts/                        # build, package, sign, dev tools
│   ├── build.sh
│   ├── package-dmg.sh
│   ├── convert-model.sh            # dev-only: re-quantize MLX models
│   └── model-convert/              # uv-managed Python env for above
└── appcast.xml                     # Sparkle auto-update feed
```

---

## Actors

| Actor | Role |
|---|---|
| `MLXSwiftEngine` (actor) | In-process inference via mlx-swift-lm. Owns the `ModelContainer`, sampler config, generation loop. Single instance per process. |
| `HummingbirdServer` (actor) | HTTP server on `:8000` (configurable). Serves `/v1/*` (OpenAI) and `/api/*` (Ollama). Delegates to the engine. |
| `ModelLibraryManager` (actor) | Scans `settings.modelDirectory`, recursing up to depth 2 for HF-org-style layouts. Caches `lastScan`. |
| `SettingsManager` (actor) | Persists `~/.mac-mlx/settings.json`. Every added field uses `decodeIfPresent` for backward-compat. |
| `ModelParametersStore` (actor) | Per-model overrides at `~/.mac-mlx/model-params/<id>.json`. |
| `AdapterStore` (actor) | LoRA adapter discovery at `~/.mac-mlx/adapters/`. |
| `EngineCoordinator` | Engine lifecycle: load, swap, unload, resident-memory budget enforcement, post-load adapter application. |
| `AppState` (`@Observable` class) | GUI-side orchestrator. Owns the actors above. SwiftUI views `@Bindable` into it. |

---

## Key conventions

### Swift 6 / concurrency
- All shared mutable state lives in `actor`s.
- `@Observable`, never `ObservableObject`.
- `async/await` + structured concurrency; no callbacks.
- No `try!`, no force unwrap (`!`).
- One type per file; filename matches type name.
- `swift build -Xswiftc -strict-concurrency=complete` must be clean.

### Engine boundary
- All engines conform to `InferenceEngine`
  (`MacMLXCore/Sources/MacMLXCore/Engine/InferenceEngine.swift`).
- Callers (GUI, CLI, HTTP) hold `any InferenceEngine`. They never
  name a concrete engine.
- `MLXSwiftEngine` is the only implemented engine today. SwiftLM
  and Python paths are deferred enum cases on `EngineID`.

### HTTP API surface
- OpenAI-compatible: `/v1/chat/completions`, `/v1/models`, …
- Ollama-compatible: `/api/chat`, `/api/generate`, `/api/tags`.
- Localhost-bind by default; port configurable in `settings.json`.

### Settings & persistence
- All under `~/.mac-mlx/`:
  - `settings.json` — global
  - `model-params/<id>.json` — per-model overrides
  - `conversations/` — chat history
  - `logs/` — Pulse
  - `kv-cache/` — engine cache
  - `adapters/` — LoRA folder drops
  - `mcp.json` — MCP client config (Claude Desktop-compatible shape)
- Every persisted schema decodes added fields via `decodeIfPresent`.
  Pre-existing user files must continue to load unchanged.

### Tests
- `MacMLXCore` uses Swift Testing (`@Test`, `#expect`). Tests live
  in `Tests/MacMLXCoreTests/` mirroring the source tree.
- `macmlx-cli` uses Swift Testing too.
- GUI views have no snapshot tests today — verification is build +
  launch.
- Stop condition: both `swift test` invocations green.

### Dependencies
- Pinned via SPM `Package.resolved`. mlx-swift-lm currently `3.31.3`.
- No new dependencies without explicit approval — the project's
  ethos is "prefer self-contained". See `.claude/architecture.md`.

---

## Orchestration discipline

Adapted from `BinaryMatrix/AGENTS.md`'s pattern — proven approach,
keep it.

### Worktree discipline
- Multi-step orchestrated work uses `task/<name>` branches.
- The conductor (the foreground session) creates worker worktrees
  under `.claude/worktrees/<slug>` from the task branch.
- Worker changes are merged back into `task/<name>` by the conductor
  after review.
- **Never** commit directly to `main`.
- Merge to `main` only on **explicit user approval** — green build
  alone is not sufficient.

### Branch conventions
| Prefix | Use |
|---|---|
| `task/<name>` | Orchestrated multi-PR work tracked together |
| `feat/v<X>-<slug>` | Single-PR feature (e.g. `feat/v0.6-nested-model-scan`) |
| `fix/<slug>` | Bug fix |
| `docs/<slug>` | Documentation / ticket-only changes |
| `chore/<slug>` | Tooling, scripts, build, dev infra |

### Commit format

```
<type>(<scope>): <imperative summary>

<body if needed — what + why, not how>

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
```

Types: `feat | fix | docs | chore | refactor | test`.
Scopes from the existing log: `audio`, `mcp`, `lora`, `library`,
`scripts`, `features`, `release`.

### Ticket format (`docs/features/`)

```markdown
# FEATURE | EPIC | SPEC: <title>

**Status:** draft | open | in-progress | done
**Parent:** (link if part of an epic)
**Blocked by:** (link if any)
**Touches:** (files / modules)
**Required spec:** (link if a spec applies)

## Problem
## Proposed solution / Task
## Scope (in / out)
## Acceptance
## Risks
```

Close a ticket by setting `Status: done` and naming the merge
commit sha.

### Handoff protocol

End any implementation session by printing to chat:

```
HANDOFF — <branch>
Status: <what's done / what's left>
Tests: <pass / fail / skipped>
Approval needed: yes / no
```

### Delegation

**Default to delegating any task longer than ~3 tool calls.** Keeps
the conductor's context fresh for review and synthesis.

| Task shape | Tool |
|---|---|
| Read-only investigation, multi-file research | `Agent` with `subagent_type: Explore` |
| Swift / Apple-platform-fluent coding | `/codex-delegate` skill (gpt-5.4-mini, build-{ios,macos}-apps plugins) |
| Architecture / design / plan-before-write | `Agent` with `subagent_type: Plan` |
| Multi-file general-purpose tasks (build + run cycles, mixed shell) | `Agent` with `subagent_type: general-purpose` |
| Second opinion before risky decisions | `advisor` tool (no params; forwards full transcript) |

When delegating to a worker, brief it like a smart colleague who
just walked in: state what / why / what's already ruled out, name
the files, set the report-length cap.

### Stop conditions
- All acceptance criteria on the ticket are met.
- `swift test` clean for both `MacMLXCore` and `macmlx-cli`.
- `swift build -Xswiftc -strict-concurrency=complete` clean.
- `xcodebuild ... -scheme macMLX build` clean.
- `swiftformat .` clean (no changes pending).
- `swiftlint lint` clean (per upstream `CONTRIBUTING.md`).
- No unresolved TODOs in touched files.
- Either the user has approved the merge, or the work is parked on
  its branch waiting for approval (HANDOFF emitted).

### Upstream push discipline (per `CONTRIBUTING.md`)

The fork (`buddhabelly/Mac-MLX`) is where work is staged. Upstream
(`magicnight/Mac-MLX`) has its own contribution gates:

- **Bug fixes** → open a PR directly against upstream.
- **New features** → open a **GitHub Discussion** on upstream
  **first**, get alignment, then PR. Do not surprise upstream with
  a 10-PR drop.
- **`paths-ignore` already covers** `docs/**`, `**/*.md`, `LICENSE`,
  `CITATION.*`, so docs-only commits never burn macOS-runner CI
  minutes on push.
- For code commits that are docs-only locally but touch a path
  outside the ignore set, prepend `[skip ci]` to the commit
  message subject to skip CI explicitly.
- **Push in batches** — commit per logical unit locally, push at
  natural stopping points. `concurrency.cancel-in-progress` is on,
  so the latest push wins; older runs on the same ref auto-cancel.
- **Use `workflow_dispatch`** (Actions → CI → Run workflow) for
  on-demand verification without a push.

---

## Build commands

```bash
# Library
cd MacMLXCore && swift build && swift test

# CLI
cd macmlx-cli && swift build && swift test

# GUI (Debug)
xcodebuild -project macMLX/macMLX.xcodeproj \
  -scheme macMLX -configuration Debug \
  -destination 'platform=macOS' build

# Format + lint (required before push per CONTRIBUTING.md)
swiftformat .
swiftlint lint

# Release pipeline (DMG smoke)
GITHUB_REF_NAME=v<X.Y.Z> ./scripts/build.sh
./scripts/package-dmg.sh
```

`swiftformat` + `swiftlint` are declared in `Brewfile`; install via
`brew bundle` if missing.

---

## Out of scope (per CLAUDE.md)

- iOS / iPadOS / visionOS / Linux / Windows / Intel Macs.
- Inference engines other than `mlx-swift-lm` (SwiftLM and a Python
  `mlx-lm` engine are deferred enums, not implemented).
- Anything not marked `v0.6` (current) or earlier in the feature
  specs under `.claude/features/`.
