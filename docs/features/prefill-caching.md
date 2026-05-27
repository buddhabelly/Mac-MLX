# FEATURE: Prefill caching — conversation-keyed KV reuse across turns

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift:68-91`
  (add an optional `conversationID: UUID?` so the engine can key the
  cache by conversation rather than by full token sequence)
- `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift:486-490`
  (the `priorKey = PromptCacheKey(modelID:, tokens: inputTokens)`
  lookup — needs a conversation-keyed first-chance lookup before the
  exact-token-key fallback)
- `MacMLXCore/Sources/MacMLXCore/PromptCache/PromptCacheKey.swift`
  (new key type `ConversationCacheKey`)
- `MacMLXCore/Sources/MacMLXCore/PromptCache/PromptCacheStore.swift:24-126`
  (parallel conversation-keyed dict alongside the existing exact-key
  dict; share the byte budget)
- `MacMLXCore/Sources/MacMLXCore/Managers/ConversationStore.swift:115+`
  (no schema change — only need the existing `Conversation.id: UUID`
  surfaced through to the engine via the request)
- `macMLX/macMLX/Views/Chat/ChatViewModel.swift` (pass the active
  conversation's UUID into the `GenerateRequest`)
- `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift:696-700`
  (the OpenAI handler maps OpenAI's lack-of-conversation-concept by
  hashing the message-thread-prefix as a synthetic conversation ID —
  see Implementation outline)
**Cross-refs:**
- [prompt-caching.md](./prompt-caching.md) — the orthogonal half.
  Content-hash keyed, cross-conversation reuse for shared system
  prompts. Different access pattern, same store.
- `SettingsManager.swift:54-56` MVP note that `kvCacheHotMB` is
  currently unwired — both caching tickets are blocked on real
  byte-budget enforcement.

---

## Existing state (read this first)

`MLXSwiftEngine.runLLMGeneration` (`MLXSwiftEngine.swift:476-568`)
**already does exact-prefix KV caching across turns of the same
conversation.** After turn N, it saves the cache under
`PromptCacheKey(modelID:, tokens: inputTokens + generatedTokenIDs)`.
On turn N+1, the new `inputTokens` start with exactly those bytes
(messages history is append-only), so the prior-key lookup hits and
prefill skips the shared prefix.

This works **until something breaks the strict-prefix invariant:**

1. User edits an earlier message in the conversation → tokens at
   position K diverge → cache key mismatches → full re-prefill.
2. The cache LRU evicts the entry between turn N completing and turn
   N+1 starting (default 8 hot entries; cross-conversation traffic
   pushes it out).
3. The user resumes a conversation after restart — the conversation
   file is on disk, but the engine's `PromptCacheStore` cold tier
   may or may not still hold the matching key (it does, if the disk
   tier wasn't cleared, because the key is deterministic from the
   token sequence).

## Problem

The cache is keyed by content (token sequence), not by conversation
identity. That's correct for cross-conversation reuse (covered by
[prompt-caching.md](./prompt-caching.md)) but it's the wrong index
for the "long conversation, every turn appends" use case:

- **Edit-resilience is zero.** Edit one user message at the top of a
  100-turn chat and every subsequent turn re-prefills from scratch.
  The cached state for the now-orphaned token sequence stays in the
  store, never to be hit again, occupying budget.
- **The cache has no way to know "these two keys belong to the same
  conversation."** It can't promote the conversation's working set,
  can't reserve budget for in-progress chats, can't sweep
  abandoned-conversation snapshots.

What's needed: a **conversation-UUID-keyed** index that explicitly
tracks one cache entry per active conversation, holding the
post-last-turn KV state. On turn N+1, look up by UUID, get back the
cached state plus the *number of tokens it covered*. Compare against
the new `inputTokens`: if the first M tokens match (where M = stored
length), restore and prefill only `inputTokens[M...]`. If they
diverge before M (user edited an earlier message), invalidate that
entry and fall through to exact-key / prefix-key lookups.

## Proposed solution / Task

### Phase 1 — surface conversation identity to the engine

```swift
// GenerateRequest.swift
public struct GenerateRequest: Codable, Hashable, Sendable {
    public let model: String
    public let messages: [ChatMessage]
    public let systemPrompt: String?
    public var parameters: GenerationParameters
    /// Conversation UUID. When set, the engine prefers conversation-
    /// keyed cache reuse. Nil = no conversation context (e.g. one-shot
    /// HTTP completions from an OpenAI client).
    public var conversationID: UUID?
}
```

Add a `decodeIfPresent` `init(from:)` so pre-v0.5 serialised requests
(none on disk today, but the server may ferry them through) decode
with `conversationID = nil` — exactly the back-compat pattern at
`SettingsManager.swift:197-224`.

### Phase 2 — `ConversationCacheKey` + store extension

```swift
public struct ConversationCacheKey: Hashable, Sendable {
    public let modelID: String
    public let conversationID: UUID
}

public struct ConversationCacheSnapshot: @unchecked Sendable {
    public let caches: [any KVCache]
    /// How many input tokens the cache state covers (so the engine
    /// can verify the prefix-match invariant before reusing).
    public let coveredTokenCount: Int
    /// The first N tokens (where N = coveredTokenCount) as a flat
    /// `[Int]`, used for the divergence check.
    public let coveredTokens: [Int]
}
```

`PromptCacheStore` gains:

- `func get(_ key: ConversationCacheKey) -> ConversationCacheSnapshot?`
- `func put(key: ConversationCacheKey, snapshot:
  ConversationCacheSnapshot)` — evicts older entry under the same
  key (per-conversation cache is single-slot; we never want two
  snapshots for the same conversation racing).
- `func invalidate(_ key: ConversationCacheKey)` — explicit drop on
  divergence detection.

Budget: this dict participates in the same byte total as the exact-
key dict; see [prompt-caching.md](./prompt-caching.md) Phase 3 for
the budget-enforcement work both tickets share.

### Phase 3 — engine wire-up

In `runLLMGeneration` (`MLXSwiftEngine.swift:486+`):

1. If `request.conversationID` is non-nil:
   - Look up `ConversationCacheKey(modelID:, conversationID:)`.
   - On hit, take the snapshot's `coveredTokens`. Compare against
     `inputTokens[0..<coveredTokenCount]` token-by-token.
     - **Match:** restore `snapshot.caches`, run generation prefilling
       only `inputTokens[coveredTokenCount...]`. Hot-path success.
     - **Mismatch** (user edited earlier turn): invalidate the entry.
       Fall through to exact-key path.
2. After generation completes, if `conversationID` was provided:
   - Save `ConversationCacheSnapshot(caches: workingCache,
     coveredTokenCount: finalTokens.count, coveredTokens: finalTokens)`
     under `ConversationCacheKey(modelID:, conversationID:)`,
     **in addition** to the existing exact-key save at
     `MLXSwiftEngine.swift:559-564`. Keeping both keys for the same
     state is fine: the same KVCache reference is shared between the
     two dict entries; we count the snapshot once against the byte
     budget by reference-counting.

### Phase 4 — caller wire-up

- `ChatViewModel`: every `GenerateRequest` builds with
  `conversationID: activeConversation.id` from `ConversationStore`.
- `HummingbirdServer` `/v1/chat/completions`: OpenAI has no
  conversation concept. **Synthesise** a UUID from a deterministic
  hash of the message-thread prefix (first N-1 messages) so two
  consecutive calls in the same chat-thread share a conversation ID.
  Document the heuristic as best-effort.

## Scope

In:
- `GenerateRequest.conversationID` field (+ back-compat decode).
- `ConversationCacheKey`, store API, divergence-check restore.
- Engine wire-up in LLM path (VLM bypass, same as today).
- ChatViewModel passes UUID through.
- HTTP server synthesised UUID heuristic for OpenAI calls.

Out (separate ticket if pursued):
- Cross-process conversation cache hand-off (CLI process generates
  turn 1, GUI process resumes turn 2 — needs cold-tier index lookup
  by conversation UUID, doable but adds complexity).
- Smarter divergence handling (find the longest matching prefix
  rather than all-or-nothing on first mismatch).
- Cache invalidation on conversation deletion in `ConversationStore`
  — out of scope but listed under Risks.

## Acceptance

1. **TTFT scales with new tokens, not total:** a fresh conversation
   has 1 system message + 1 user message + assistant reply. On
   turn 2 (user appends), measure TTFT. Repeat for turn 10, 50.
   TTFT on turn 50 should be within ~2x TTFT on turn 2 — both
   should reflect "one user-message worth of new prefill," not 50x.
   Bench script in `MacMLXCoreTests/Engine/`.
2. **Edit-resilience:** in a 5-turn conversation, modify the first
   user message and trigger turn 6. The engine logs
   `conversation cache MISMATCH at token K — invalidating` and falls
   through to fresh prefill. The next turn (7) re-establishes the
   cache and turn 8 hits.
3. **Conversation-id-less requests are unaffected:** sending a
   `GenerateRequest` with `conversationID = nil` runs the existing
   exact-key path verbatim. Validates the back-compat decode and
   handler-side default.
4. **VLM bypass unchanged:** `runVLMGeneration` ignores
   `conversationID`. Document with a comment near
   `MLXSwiftEngine.swift:574`.
5. `PromptCacheStore.clearAll` (`PromptCacheStore.swift:64-73`)
   clears the conversation-keyed dict + its cold-tier subdirectory.
6. `swift build -Xswiftc -strict-concurrency=complete` clean.
7. `swift test` clean. New `ConversationCacheKeyTests` and
   `PrefillCachingIntegrationTests` covering hit / mismatch /
   nil-conversationID paths.

## Risks

- **Stale conversation cache after `ConversationStore.delete(_:)`.**
  If the user deletes a chat from the sidebar, its cache snapshot
  sits in the store until LRU eviction. Memory-correctness: harmless
  (the UUID is never queried again). Disk-leak: real. Wire
  `ConversationStore.delete` to fire a `PromptCacheStore.invalidate`
  hook in a follow-up; flag it here so we don't forget.
- **HTTP-side synthesised UUID is fragile.** A client that sends the
  same message-thread twice with one byte different produces a
  different hash → cache miss. Acceptable: HTTP clients are the
  edge case; the GUI is the main consumer where the real UUID is
  available.
- **Divergence-check cost.** Comparing `coveredTokens: [Int]` against
  `inputTokens[0..<coveredTokenCount]` is O(N). For an N=100k-token
  conversation this is hundreds of microseconds — negligible vs
  prefill, but worth noting.
- **Double-save under load.** Two concurrent requests on the same
  conversation UUID could race on `put`. The actor isolation in
  `PromptCacheStore` serialises the puts, but the last-writer-wins
  result may be a stale snapshot if request order is unexpected.
  Document: callers should ensure one in-flight generation per
  conversation. The GUI already enforces this; the HTTP server
  doesn't.

## Time / effort estimate

Medium. ~400 LOC plus tests. Biggest unknown: the HTTP-side
synthesised-UUID heuristic — viable in principle, but every choice
(hash the messages content? include role? truncate trailing
whitespace?) affects hit rate. May want a separate spike to validate
the design against a recorded session of Open WebUI traffic.

---

## Decomposition

**GH issue:** [#11](https://github.com/buddhabelly/Mac-MLX/issues/11)
**Prereqs:** #10 (uses the byte-budget mechanism + `PromptCacheStore`
extension surface)
**Cross-ticket coordination:** with #10 — see #10 for sequencing.

### Atomic sub-tasks

1. **`conversationID: UUID?` field** on `GenerateRequest` with
   back-compat `decodeIfPresent` decode — files:
   `MacMLXCore/Sources/MacMLXCore/Engine/GenerateRequest.swift`
   — test: nil round-trip; present round-trip; pre-v0.5 blob decodes
   with `conversationID = nil`.
2. **`ConversationCacheKey` + store extension** (`get` / `put` /
   `invalidate`) — files:
   `MacMLXCore/Sources/MacMLXCore/Engine/PromptCacheStore.swift`
   — test: insert by UUID + retrieve returns matching snapshot;
   single-slot per UUID (last writer wins).
3. **Engine wire-up: divergence check + suffix prefill** in
   `MLXSwiftEngine.runLLMGeneration` — files: `MLXSwiftEngine.swift`
   — test: 5-turn conversation, edit message 1 → log contains
   "MISMATCH at token K — invalidating" + falls through to fresh
   prefill; turn 6 re-establishes cache; turn 7 hits.
4. **Caller wire-up (GUI)**: `ChatViewModel` passes
   `activeConversation.id` through — files:
   `macMLX/macMLX/ViewModels/ChatViewModel.swift` — test: smoke
   test confirms UUID makes it to engine.
5. **HTTP-side synthesised UUID** for OpenAI calls (deterministic
   hash of message-thread prefix) — files: `HummingbirdServer.swift`
   — test: two consecutive calls with same prefix → same UUID
   → cache hit on second call.
6. **`clearAll` extension** for conversation-keyed dict — files:
   `PromptCacheStore.swift` — test: full purge.
7. **`ConversationStore.delete` hook** to invalidate cache —
   files: `ConversationStore.swift` — test: deleting a chat fires
   `PromptCacheStore.invalidate` for that UUID. (May ship as a
   follow-up if scope grows — flag explicitly in PR.)

### PR boundaries

One PR for sub-tasks 1–6. Sub-task 7 (delete-hook) can split out
if scope grows.

### Risks (decomp lens)

Conversation cache growing unbounded with abandoned chats — needs
TTL or LRU. Lean on #8/#9 mechanisms; do NOT reinvent here.
Double-save under concurrent requests on the same UUID — actor
isolation in store serialises puts but the last-writer-wins result
may be stale. Document: callers should ensure one in-flight
generation per conversation.
