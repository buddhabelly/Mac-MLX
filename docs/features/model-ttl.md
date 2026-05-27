# FEATURE: Model TTL — unload idle models after N seconds

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/ModelPool/ModelPool.swift` (the lifecycle actor — owns the resident set and LRU sweep today; the TTL sweep lives here)
- `MacMLXCore/Sources/MacMLXCore/ModelPool/PooledEngineEntry.swift` (already carries `lastAccess: Date`)
- `MacMLXCore/Sources/MacMLXCore/Managers/SettingsManager.swift:13-224` (add `modelIdleTTLSeconds` field with the `decodeIfPresent` pattern at lines 197-224)
- `macMLX/macMLX/App/EngineCoordinator.swift:53,256` (observable façade — surface "model evicted by TTL" status to the GUI)
- `macMLX/macMLX/Views/Settings/ModelPoolSection.swift` (settings UI)
**Cross-refs:**
- [auto-unload-jit.md](./auto-unload-jit.md) — sibling concept (memory-pressure driven). TTL is time-driven and predictable; JIT is reactive. Both can coexist; whichever fires first wins.
- [per-model-defaults-override.md](./per-model-defaults-override.md) (group B) — per-model TTL override is a natural extension once the global knob lands.

---

## Problem

`ModelPool` (`ModelPool.swift:14-151`) keeps a model resident until one
of:

1. Explicit `unload(_:)` call (today: only `EngineCoordinator.unload()`
   driven by the toolbar "Unload" button).
2. LRU eviction triggered by the byte budget in `evict(toFit:)`
   (`ModelPool.swift:132-150`) — but only fires when a *new* `load(_:)`
   is requested and the incoming cost exceeds headroom.

For a long-running app session — user loads a 14B model in the morning,
walks away for the day — the model stays in memory indefinitely.
`maxResidentMemoryGB` doesn't help because no second load happens.
Wired memory remains pinned, OS swap pressure mounts, battery on
laptops takes a hit.

No time-based eviction exists today.

## Proposed solution / Task

Add an idle TTL to `ModelPool`. Each entry's `lastAccess: Date` already
records the most recent `engine(for:)` or `load(_:)` touch
(`ModelPool.swift:54-61, 86-90`). A periodic sweeper inspects every
non-pinned entry and unloads any whose `Date().timeIntervalSince(
lastAccess) > ttl`.

### Settings

Add to `Settings`:

```swift
/// Idle TTL in seconds. After this many seconds without a `load`
/// or `engine(for:)` touch, a non-pinned model is unloaded by the
/// pool's TTL sweeper. `nil` = no TTL (current behaviour).
public var modelIdleTTLSeconds: Int?
```

Default: `nil` (opt-in, behaviour-preserving for existing installs).
Decode with `try c.decodeIfPresent(Int.self, forKey: .modelIdleTTLSeconds)`
mirroring the v0.4 KV-cache fields at `SettingsManager.swift:211-215`.

### Implementation outline

1. **`ModelPool` gains a sweeper.** Add an internal periodic task
   started on first `load(_:)` (lazily — no background work in unused
   pools, important for the CLI surface). Tick interval = `min(ttl/4,
   30s)` clamped to a 5s floor. Each tick: iterate `entries.values`,
   call `unload(modelID)` for any non-pinned entry whose `lastAccess`
   age exceeds the TTL. Skip the currently-generating model — query
   the engine's `status` and bail on `.generating`.

2. **`ModelPool.setTTL(_ seconds: Int?)`** — settable post-init. `nil`
   stops the sweeper task; non-nil starts/updates it. Mirrors
   `setMaxBytes(_:)` (`ModelPool.swift:43-45`).

3. **`EngineCoordinator` surfaces evictions.** When the sweeper unloads
   a model, the coordinator's `currentModelID` may still point at it.
   Add an `onTTLEvicted: (@MainActor (String) -> Void)?` hook so the
   GUI can show a transient "Model unloaded (idle)" toast and reset
   `currentModel = nil`. CLI consumers can ignore it.

4. **Settings → "Idle TTL" row in `ModelPoolSection`.** A discrete
   picker with `Off / 5 min / 15 min / 1 hr / 4 hr` covers ~all use
   cases; numeric input is unnecessary. Setting fires
   `coordinator.setPoolTTL(seconds:)` which forwards to
   `pool.setTTL(_:)`.

## Scope

In:
- Pool-level idle TTL with single global value.
- Settings field + decode-backward-compat.
- Settings UI row.
- Eviction hook from coordinator → GUI for toast notification.

Out (separate ticket if pursued):
- Per-model TTL override (depends on
  [per-model-defaults-override.md](./per-model-defaults-override.md)).
- Resetting TTL on HTTP server traffic (the server already calls
  `pool.engine(for:)` per request, which touches `lastAccess` — so
  this comes for free; just verify in acceptance).
- Suspending the sweeper when the app is in the dock-tray "background"
  state vs active foreground — premature.

## Acceptance

1. Setting `modelIdleTTLSeconds = 60`, loading a model, waiting >75s
   without any chat/server activity → pool reports the model as
   unloaded; `EngineCoordinator.currentModel == nil`; an info-level
   `LogManager` entry "Model unloaded by idle TTL" appears.
2. A pinned model (`setPinned(id, true)`) is **never** TTL-evicted, no
   matter how long it sits idle. Existing pin semantics in
   `ModelPool.swift:63-71` apply unchanged.
3. A model with an in-flight `generate(_:)` call is **never** evicted
   mid-stream. Acceptance test: start a generation that takes ~10s,
   force the sweeper tick during it, assert the model is still
   resident when the stream completes.
4. Setting `modelIdleTTLSeconds = nil` (or unset entirely on a fresh
   install) → no sweeper task is created and no idle eviction happens
   for arbitrary wall time. Existing installs upgrade silently.
5. `swift build -Xswiftc -strict-concurrency=complete` clean.
6. `swift test` clean. New unit tests in `ModelPoolTests` cover the
   ttl-elapsed, pinned-spare, and generating-spare paths using an
   injectable clock so tests don't sleep for 60s.

## Risks

- **Sweeper task lifetime under actor isolation.** `ModelPool` is an
  actor; the sweeper must be a child `Task` cancelled on TTL=nil and
  on deinit. Avoid the classic "Task captures `self` strongly and the
  actor never deinits" trap — use `[weak ModelPool]` and re-enter via
  isolated method calls.
- **Eviction race with HTTP request mid-flight.** The status-check
  guard rules out generations the engine knows about, but a request
  that's parsed the body and is about to call `pool.engine(for:)` can
  hit a just-evicted entry. The pool's `load(_:)` re-load on next
  request handles this — but TTFB on that one request is bad. Document
  the behaviour; don't try to fix it in this ticket.
- **Clock-skew.** `Date()`-based TTL is fine for the order of
  minutes/hours we care about; don't reach for monotonic clocks.

## Time / effort estimate

Small. ~150 LOC plus tests. Biggest unknown: the actor-hosted periodic
`Task` cancellation dance — solved patterns exist but easy to get
wrong on the first try.

---

## Decomposition

**GH issue:** [#8](https://github.com/buddhabelly/Mac-MLX/issues/8)
**Prereqs:** none (independent)
**Cross-ticket coordination:** with #9 (auto-unload JIT). Both
touch `ModelPool` eviction. Recommended sequence: **#8 first**
(simpler — timer-based path). #9 adds the pressure-driven path on
top of a shared `ModelPool.tryEvict(reason:)` helper extracted
during #8.

### Atomic sub-tasks

1. **`Settings.modelIdleTTLSeconds: Int?` field** with back-compat
   decode — files: `MacMLXCore/Sources/MacMLXCore/Settings/Settings.swift`
   — test: nil decode round-trip; existing settings file upgrades silently.
2. **Inject testable clock** into `ModelPool` — files:
   `MacMLXCore/Sources/MacMLXCore/Engine/ModelPool.swift` — test:
   existing tests pass with system-clock injection (no behavior change).
3. **Periodic sweeper task** spawned when `modelIdleTTLSeconds != nil`
   — files: same — test: mock clock, model unloads after TTL+epsilon;
   pinned models stay; setting back to nil cancels the sweeper.
4. **In-flight generation guard** — files: same — test: model with
   active `generate(_:)` is NOT evicted mid-stream even if sweeper
   ticks during it.
5. **LogManager info entry** on TTL eviction — files: same — test:
   captured log contains "Model unloaded by idle TTL".
6. **Extract `ModelPool.tryEvict(reason:)` helper** (sets up #9)
   — files: same — test: existing `evict(toFit:)` call site
   refactored to use new helper, byte-identical behavior.

### PR boundaries

One PR for sub-tasks 1–6. Sub-task 6 (helper extraction) is the
structural payoff for #9 — keep it in this PR so the diff is small.

### Risks (decomp lens)

Sweeper task cancellation on settings change — confirm `Task`
lifecycle aligns with `Settings` observation; classic
`[weak ModelPool]` capture trap.
