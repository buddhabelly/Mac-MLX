# FEATURE: Prompt caching — content-keyed reuse of system-prompt KV state

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/PromptCache/PromptCacheKey.swift`
  (today: full-token-sequence key — needs a sibling prefix-content key)
- `MacMLXCore/Sources/MacMLXCore/PromptCache/PromptCacheStore.swift:24-126`
  (extend with a content-prefix index alongside the existing exact-key
  LRU)
- `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift:476-568`
  (the `runLLMGeneration` cache lookup path — needs to try content-
  prefix lookup as a second chance after exact-key miss)
- `MacMLXCore/Sources/MacMLXCore/Managers/SettingsManager.swift:54-63`
  (`kvCacheHotMB` / `kvCacheColdGB` exist but are currently
  unenforced — this ticket finally wires the byte budget)
**Cross-refs:**
- [prefill-caching.md](./prefill-caching.md) — the orthogonal half.
  Prefill cache is conversation-UUID-keyed; this one is content-
  prefix-hash-keyed. Both share `PromptCacheStore`.
- `SettingsManager.swift:54-56` MVP note: "engine ignores this value
  and uses the default 8-entry cap" — this ticket finally wires
  `kvCacheHotMB` for real.

---

## Existing state (read this first)

`MLXSwiftEngine.runLLMGeneration` (`MLXSwiftEngine.swift:476-568`)
**already does prefix-token KV caching across requests.** The flow:

1. Build `priorKey = PromptCacheKey(modelID:, tokens: inputTokens)` —
   exact full-input-sequence hash.
2. `promptCacheStore.get(priorKey)` — hit returns the saved KV state;
   miss falls back to fresh `[KVCache]` allocation.
3. After generation: store under
   `PromptCacheKey(modelID:, tokens: inputTokens + generatedTokenIDs)`
   so the next turn of the same conversation hits.

`PromptCacheStore` is a two-tier hot (in-memory) / cold (safetensors
on disk under `~/.mac-mlx/kv-cache/`) LRU with 8-entry hot capacity.

**What's broken:** the cache key is the *full* input token sequence.
A long system prompt followed by `messages = [user "hello"]` keys
differently from the same system prompt followed by
`messages = [user "what's up"]`. So a system prompt shared across
hundreds of independent conversations is **re-prefilled every time
the first user turn is different** — exactly the case prompt caching
is supposed to solve.

## Problem

Today's exact-prefix-match policy means:

- A 1500-token system prompt reused across 50 unrelated chats hits
  the cache 0 times, prefills 50 times.
- The 8-entry hot LRU is mostly thrashed by conversation-turn entries
  that won't be reused anyway.
- The disk-based cold tier accumulates per-conversation snapshots,
  none of which match across conversations.

The fix is to add **content-prefix** caching: hash a prefix of the
input tokens (e.g. the longest prefix that's a complete chat-template
turn boundary) and look it up separately. On hit, restore that KV
state and prefill only the suffix.

## Proposed solution / Task

### Phase 1 — content-prefix key

Add a second key type:

```swift
public struct PromptCachePrefixKey: Hashable, Sendable {
    public let modelID: String
    /// SHA-256 of the prefix's flattened `Int` tokens. Hex string.
    public let prefixHash: String
    /// Length in tokens of the prefix this key covers.
    public let prefixTokenCount: Int
}
```

`PromptCacheStore` gains a second hot dict / cold dir indexed by
`PromptCachePrefixKey`. Don't try to unify with the existing exact-
key dict — the access patterns differ (exact key is read-once-per-
turn, prefix key may be read-many-times-per-engine-session) and a
union type complicates the LRU bookkeeping.

### Phase 2 — engine-side prefix detection

In `runLLMGeneration`, after the exact-key miss:

1. Walk back from `inputTokens.count` looking for a turn boundary
   (chat-template ends with assistant/system marker — depends on
   tokenizer; punt to a tokenizer-agnostic strategy: "longest prefix
   such that decoding it back produces text ending in a recognised
   chat-template boundary"). For v0.1 of this feature, use a simpler
   heuristic: **the system-prompt-only prefix** — the tokens
   corresponding to `[ChatMessage(role: .system, content:
   systemPrompt)]` rendered through the same chat template.

2. Hash that prefix → `PromptCachePrefixKey`. Look up in the prefix-
   indexed cache.

3. On hit: restore KV state at length `prefixTokenCount`; prefill the
   suffix `inputTokens[prefixTokenCount...]`. On miss after first
   successful generation: save the post-prefill prefix KV under the
   prefix key. **Subtlety:** `KVCache` reference is shared with
   exact-key cache after generation; the prefix snapshot must clone
   the cache state at the prefix-token boundary, not the final
   boundary. mlx-swift-lm's `KVCache.state` is observable; saving
   mid-stream is awkward — see Risks.

### Phase 3 — wire byte budget

`SettingsManager.swift:54-56` notes "engine ignores this value and
uses the default 8-entry cap." Use this ticket to actually enforce
the `kvCacheHotMB` byte budget: track an estimated byte size per
cached snapshot (`KVCache.state` exposes the shapes; `MLXArray`
itemsize × element-count is straightforward), evict by total bytes
instead of entry count. Required because the prefix cache will hold
larger entries (full-prompt-length KV state) and 8 of those at 2GB
each is not a budget.

## Scope

In:
- `PromptCachePrefixKey` type + parallel hot/cold store.
- System-prompt-only prefix detection (v1 heuristic).
- Byte-budgeted LRU (replaces entry-count cap).
- Engine-side wire-up in `runLLMGeneration`.

Out (separate ticket if pursued):
- General turn-boundary prefix detection (multi-turn prefix that's
  not system-only). v2 of this feature.
- Cross-tokenizer cache sharing (each `modelID` keeps its own
  cache — fine, models have different tokenizers).
- Cache eviction policy beyond LRU (LFU, TTL-on-prefix-entries).

## Acceptance

1. **Cross-conversation reuse:** start conversation A with system
   prompt S and user "hi"; complete. Start conversation B (different
   UUID) with same system prompt S and user "hello"; complete.
   `LogManager.debug` log shows `prefix cache HIT` for conversation
   B; time-to-first-token on B's prefill is dominated by ~1 user-
   message worth of tokens, not the full S+user prefill. Measure
   wall-clock TTFT.
2. **Backwards-compat with exact-prefix cache:** a third turn within
   conversation A still hits the **exact-key** path (cheaper than
   the prefix path), not the prefix path. Both indexes coexist.
3. **Byte budget enforced:** setting `kvCacheHotMB = 100` and cycling
   through 5 distinct system prompts that each produce ~80MB KV
   snapshots → at most 1-2 are resident at any time; the rest are
   demoted to disk or evicted. Existing `kvCacheHotMB = 512` default
   continues to work for typical users.
4. **VLM bypass unchanged:** `runVLMGeneration` (`MLXSwiftEngine.swift:
   574-613`) does not engage the prefix cache, matching the comment
   at lines 453-456 about multimodal cache keys being deferred.
5. **`PromptCacheStore.clearAll`** clears both the exact-key and
   prefix-key dicts + both cold-tier subdirectories.
6. `swift build -Xswiftc -strict-concurrency=complete` clean.
7. `swift test` clean. New `PromptCachePrefixKeyTests` and extended
   `PromptCacheStoreTests` covering byte-budgeted eviction with
   `MLXArray`-stub fixtures.

## Risks

- **Mid-stream snapshot of prefix KV state.** mlx-swift-lm's
  `generateTokens` mutates the cache in-place. Capturing a snapshot
  *only of the prefix length* before generation begins is the clean
  path, but the cache is fully populated only *after* prefill — by
  which point the cache has consumed the full input length, not just
  the prefix. Workaround: clone the cache state right after prefill
  completes but before the first decode token, exposed by reading
  `cache[0].offset` / `cache[0].state` between the prefill and
  decode phases. Verify the upstream API actually permits this; if
  not, fall back to "run a one-token-warmup generation with just
  the prefix, snapshot, discard the warmup output."
- **Cache key stability across model upgrades.** A model with
  identical `modelID` but a different tokenizer version (e.g.
  user replaces the weights dir manually) would silently restore
  wrong-shape KV state. Include tokenizer config hash in the key, or
  add a magic-number version byte to the safetensors metadata.
- **Disk usage growth.** Prefix-cache entries don't naturally get
  invalidated. Pair with `Settings.kvCacheColdGB` enforcement (also
  unwired today per `SettingsManager.swift:62`) — list this in
  acceptance only if we're scoping in cold-tier pruning. Otherwise:
  document the Settings → "Clear All KV Caches" button as the user's
  escape hatch.

## Time / effort estimate

Large. ~600 LOC plus tests. Biggest unknown: whether mlx-swift-lm's
`KVCache` actually allows mid-pipeline state snapshotting cleanly, or
whether we need the warmup-and-snapshot dance. Spike that first
before committing to the design.
