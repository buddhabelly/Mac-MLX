# FEATURE: Auto-unload under memory pressure (JIT eviction)

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/ModelPool/ModelPool.swift` (eviction
  path is here today, `evict(toFit:)` at lines 132-150 — the
  pressure-driven evict reuses the same LRU walk with `incoming = 0`
  and a tighter ceiling)
- `MacMLXCore/Sources/MacMLXCore/Util/MemoryProbe.swift` (already
  exposes `residentMemoryBytes()` / `totalMemoryGB()` — add nothing
  here unless the monitor needs a peer)
- **New:** `MacMLXCore/Sources/MacMLXCore/ModelPool/MemoryPressureMonitor.swift`
  (thin wrapper over `DispatchSource.makeMemoryPressureSource(...)`)
- `MacMLXCore/Sources/MacMLXCore/Managers/SettingsManager.swift:13-224`
  (add `autoEvictOnMemoryPressure` field; `decodeIfPresent`-style
  back-compat following lines 197-224)
- `macMLX/macMLX/App/EngineCoordinator.swift:83-86` (wire the monitor
  into the pool at init)
**Cross-refs:**
- [model-ttl.md](./model-ttl.md) — sibling lifecycle policy. TTL is
  predictable/time-driven; JIT is reactive to OS signals. Both unload
  through the same `ModelPool` plumbing.
- `Settings.maxResidentMemoryGB` (`SettingsManager.swift:65-70`) — the
  existing budget knob. JIT eviction is the safety net that fires
  when the budget *under-estimates* real RSS (e.g. KV caches grew
  unboundedly).

---

## Problem

`ModelPool`'s only eviction trigger today is `evict(toFit:)`, called
from inside `load(_:)` (`ModelPool.swift:98-101`). If no new load
happens, no eviction happens — even when the OS is about to start
killing things to reclaim memory.

`maxResidentMemoryGB` is a sizing estimate based on the model's
`sizeBytes`; it doesn't include KV-cache growth, the prompt-cache
hot tier (`PromptCacheStore`), or fragmentation. On a 16GB Mac with
`maxResidentMemoryGB = 8`, a long conversation can push real RSS to
13-14GB before the pool considers eviction. At that point the OS
issues memory-pressure notifications and may swap-kill macMLX
outright.

mlx-swift exposes `MLX.GPU.set(cacheLimit:)` and wired-memory tickets;
the OS exposes pressure notifications via
`DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: …)`.
We honour neither.

## Proposed solution / Task

Add a `MemoryPressureMonitor` that subscribes to the OS pressure
source and, on `.critical` (and optionally `.warning`), asks
`ModelPool` to evict non-pinned, non-generating models — newest-first
preference is wrong here; **LRU** matches the existing `evict(toFit:)`
ordering.

### Settings

Add to `Settings`:

```swift
/// When true, the pool listens for `.warning` / `.critical` OS memory
/// pressure events and proactively unloads LRU non-pinned models
/// rather than risking swap-kill.
public var autoEvictOnMemoryPressure: Bool
```

Default: `true`. This is a safety feature; the disabled path is for
power users who want deterministic behaviour for benchmarking. Decode
with `decodeIfPresent(Bool.self, …) ?? true` mirroring the v0.4 KV-
cache pattern.

### Implementation outline

1. **`MemoryPressureMonitor`** — actor or `final class` (the dispatch
   source's callback queue is configurable, so an actor with a
   `@Sendable` callback is fine):

   ```swift
   public protocol MemoryPressureDelegate: Sendable {
       func handleMemoryPressure(_ level: MemoryPressureLevel) async
   }

   public enum MemoryPressureLevel: Sendable {
       case warning, critical
   }
   ```

   Init creates a `DispatchSource.makeMemoryPressureSource(
   eventMask: [.warning, .critical], queue: .global(qos: .utility))`;
   the event handler maps the bitmask to our enum and forwards to the
   delegate. Cancel + resume in deinit.

2. **`ModelPool` conforms to `MemoryPressureDelegate`.** New method
   `evictForMemoryPressure(level:)` that:
   - On `.warning` — evict the single LRU non-pinned, non-generating
     entry (gentle).
   - On `.critical` — evict every non-pinned, non-generating entry
     (drastic; OS is about to swap-kill).

3. **In-flight generation policy (this ticket's hard call):**
   **Do not evict a model with an active generation.** Defer that
   model's eviction until the stream completes; if pressure persists
   and that's the only non-pinned model, the OS keeps pushing and we
   take the hit. Returning HTTP 503 mid-stream would be worse — the
   caller has no easy retry, and clients (Open WebUI, Ollama
   compatibility layer) don't expect 503 on /v1/chat/completions.
   Document this in `MemoryPressureMonitor`'s header and as comment
   on the policy branch.

4. **Wire-up.** `EngineCoordinator.init` (today
   `EngineCoordinator.swift:74-86`) instantiates the monitor when
   settings allow, sets `pool` as delegate. Toggling the setting
   live: `EngineCoordinator.setAutoEvictOnMemoryPressure(_:)`
   creates/tears down the monitor.

5. **Observability.** Each pressure-driven eviction emits a
   `LogManager.warn` entry "Auto-evicted <model> under memory pressure
   (.critical)" so the user can correlate with the Logs tab.

## Scope

In:
- New `MemoryPressureMonitor` type.
- `ModelPool.evictForMemoryPressure(level:)` method.
- Settings toggle + decode-backward-compat.
- Defer-not-cancel policy for in-flight generations.
- Log line per eviction.

Out (separate ticket if pursued):
- Tuning `MLX.GPU.set(cacheLimit:)` in response to pressure (the
  mlx-swift memory cache is a separate beast from our model pool).
- Pre-emptive throttling of new requests when pressure is warning
  (queueing / backpressure semantics in `HummingbirdServer`).
- Surfacing a GUI banner "macMLX is unloading models — memory full"
  beyond the log entry.

## Acceptance

1. With `autoEvictOnMemoryPressure = true`, two non-pinned models
   resident, no active generation, and a synthetic `.critical`
   pressure event injected via the monitor's test-only entrypoint:
   both models are unloaded; a `LogManager.warn` entry is emitted per
   eviction.
2. With one pinned + one non-pinned model and an injected `.warning`
   event: the non-pinned model is evicted, pinned stays. Identical
   semantics to LRU pin-skipping in `ModelPool.evict(toFit:)`.
3. With one non-pinned model **mid-generation** and a `.critical`
   event: the model stays resident until the stream finishes; once
   the stream ends, if pressure level is still observed as critical
   on the next event, eviction proceeds. **Test:** mock the engine's
   `status` to `.generating`, fire `.critical`, assert no unload;
   flip status to `.ready`, fire `.critical` again, assert unload.
4. With the setting `false` (whether the install is fresh or
   upgraded), no monitor is created and no pressure-driven eviction
   happens. Validates the safety-off path for benchmark users.
5. `swift build -Xswiftc -strict-concurrency=complete` clean.
6. `swift test` clean — including the new
   `MemoryPressureMonitorTests` that does not actually rely on OS
   pressure (use a delegate-direct-call pattern).

## Risks

- **`dispatch_source_create` lifecycle.** The pressure source must be
  retained for the life of the monitor; releasing it kills the
  subscription silently. Easy to get wrong; mirror Apple's own sample
  code.
- **Pressure event bursts.** macOS can fire `.warning` repeatedly
  during sustained pressure. Debouncing (don't act more than once
  per ~5s) prevents thrashing. Implement in the monitor, not the
  pool.
- **`maxResidentMemoryGB` interaction.** A user with budget 8GB and
  three 3GB models pinned + JIT enabled now has conflicting policies.
  Document precedence: pin > LRU > pressure (pinned never evicted by
  any path). Surface this in the settings row's help text.
- **VLM mid-stream + image preprocess.** VLM generations hold image
  tensors as private state in the model container; evicting mid-flight
  would orphan that state. The "defer until stream ends" policy
  handles this automatically — but worth a comment in the eviction
  branch.

## Time / effort estimate

Medium. ~250 LOC plus tests, but the `DispatchSource` + actor isolation
intersection is fiddly and there's no way to write a true end-to-end
test without inducing real OS pressure. Biggest unknown: whether
`.warning` events are noisy enough on real machines that we need
hysteresis beyond the simple 5s debounce.

---

## Decomposition

**GH issue:** [#9](https://github.com/buddhabelly/Mac-MLX/issues/9)
**Prereqs:** ideally **#8 lands first** so the shared
`ModelPool.tryEvict(reason:)` helper exists.
**Cross-ticket coordination:** with #8 (Model TTL) — see #8 for
helper sequencing.

### Atomic sub-tasks

1. **`MemoryPressureMonitor` actor** subscribing to
   `DispatchSource.makeMemoryPressureSource(...)` — files: new
   `MacMLXCore/Sources/MacMLXCore/Engine/MemoryPressureMonitor.swift`
   — test: synthetic event via test-only entry fires the delegate.
2. **`autoEvictOnMemoryPressure: Bool` setting** with back-compat
   decode — files: `Settings.swift` — test: default `false`; `true`
   on instantiate creates the monitor; `false` tears it down.
3. **Wire monitor to `ModelPool.tryEvict(reason: .pressure(level))`**
   — files: `ModelPool.swift` — test: `.critical` event evicts
   non-pinned non-generating models LRU-first; `.warning` evicts
   non-pinned only; pinned never evicted by any pressure path.
4. **Mid-stream eviction deferral policy** — files: same — test:
   stream active → eviction skipped; stream ends + next event still
   critical → eviction proceeds.
5. **5-second debounce** for pressure-event bursts — files:
   `MemoryPressureMonitor.swift` — test: fire 10 `.warning` events
   in 1s → at most 1 eviction call.
6. **Observability**: `LogManager.warn` entry per eviction
   including the level — files: same — test: log contains
   "Auto-evicted X under memory pressure (.critical)".

### PR boundaries

One PR for sub-tasks 1–6. Synthetic pressure must **never** rely on
real OS-pressure signal — delegate-direct-call pattern only.

### Risks (decomp lens)

`dispatch_source_create` lifecycle — retain the source for the life
of the monitor; release kills the subscription silently. Mirror
Apple sample code verbatim.
