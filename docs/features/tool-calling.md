# FEATURE: Tool calling — OpenAI `tools` parameter + MCP-server routing

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift`
  — `ChatCompletionRequest` at line 16-28 (add `tools`,
  `tool_choice`); handler at line 696-708; response shapers
  `nonStreamingChatResponse` (line 1145) and `streamingChatResponse`
  (line 1205) — render `choices[].message.tool_calls`
- `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift`
  — switch `runLLMGeneration` from `MLXLMCommon.generateTokens(...)`
  (line 525) to the tool-aware `MLXLMCommon.generate(input:cache:
  parameters:context:wiredMemoryTicket:)` overload which emits
  `Generation.toolCall(...)` events
- `MacMLXCore/Sources/MacMLXCore/Engine/GenerateChunk.swift` —
  extend to carry an optional `[ToolCallPayload]` (Sendable) on the
  engine→handler boundary
- `MacMLXCore/Sources/MacMLXCore/MCP/` — new `MCPClientPool` actor
  (config type already exists in `MCPClientConfig.swift`, but the
  pool that spawns and holds live MCP server connections is the gap)
  + a `ToolDispatcher` that routes a `ToolCall` to its owning server

**Cross-refs:**
- Open GH issue **magicnight/Mac-MLX#30 (reasoning content
  separation)** — same shape of work (streaming filter that
  buffers + reclassifies). The upstream `ToolCallProcessor` is a
  natural template; share the helper rather than duplicate.
- Sibling: `speculative-decoding.md` — **same engine-migration
  prerequisite** (both must move off `generateTokens(...)` onto
  the `generate(...)` family). Land the migration once.
- Sibling: `per-model-defaults-override.md` (Group B) — per-model
  tool-call-format override may want to ride on that schema.

---

## Problem

Mac-MLX serves OpenAI's `/v1/chat/completions` shape but **the
request decoder discards `tools` and `tool_choice` entirely** (see
`ChatCompletionRequest` at `HummingbirdServer.swift:16-28` — the
fields are simply absent). The response side never emits
`tool_calls`, so tool-using clients (Cursor, Continue, Claude
Desktop relays, any function-calling SDK) silently degrade to
hallucinated text. Paired gap: v0.5 landed `MCPClientConfig`
(`MCP/MCPClientConfig.swift:21-93`) — the on-disk schema mirroring
Claude Desktop's — but **no live connection pool** yet exists, so
the routing target is schema-only.

## Upstream already has the parser surface

mlx-swift-lm 3.31.3 ships a complete streaming tool-call parser
system. Scope-shifting fact: this is integration work, **not**
parser design.

- `Libraries/MLXLMCommon/Tool/ToolCallProcessor.swift` — brace-aware
  streaming state machine; surfaces extracted `ToolCall` values
  via `processChunk(_:) -> String?` (returns elided plain text)
- `Libraries/MLXLMCommon/Tool/Parsers/` — nine parsers:
  `JSONToolCallParser` (Hermes / Qwen3 `<tool_call>…</tool_call>`),
  `Llama3ToolCallParser` (`<|python_tag|>` inline JSON),
  `GemmaFunctionParser`, `GLM4ToolCallParser`, `MistralToolCallParser`
  ([TOOL_CALLS]/[ARGS]), `KimiK2ToolCallParser`, `MiniMaxM2`,
  `PythonicToolCallParser` (LFM2), `XMLFunctionParser` (Nemotron,
  Qwen3 Coder)
- `ToolCallFormat.infer(from: modelType, configData:)` at
  `Tool/ToolCallFormat.swift:138` auto-detects format per model
- The `generate(input:cache:parameters:context:wiredMemoryTicket:)`
  overload at `Evaluate.swift:1418` already emits
  `Generation.toolCall(ToolCall)` events on the stream

The audit at
[sampler-surface-audit-mlx-swift-lm.md](./sampler-surface-audit-mlx-swift-lm.md)
called `GemmaFunctionParser` (PR #183) forward-looking — it has
landed in 3.31.3.

## Proposed solution / Task

Two phases. Phase B is gated on a separate MCP-pool ticket.

### Phase A — Parse + surface tool calls (no MCP yet)

1. Decode `tools` and `tool_choice` on `ChatCompletionRequest` as
   lossy `[[String: any Sendable]]` (matches `ToolCallProcessor`'s
   `tools:` parameter shape — JSON-Schema validation is the model's
   job).
2. Switch `runLLMGeneration` to the tool-aware
   `MLXLMCommon.generate(...)` overload. The returned
   `AsyncStream<Generation>` emits `.chunk(String)`, `.toolCall(ToolCall)`,
   and `.info(GenerateCompletionInfo)` cases — adapt the
   detokeniser at `MLXSwiftEngine.swift:540-554`.
3. Extend `GenerateChunk` to carry Sendable tool calls.
4. Shape `choices[].message.tool_calls = [{id, type:"function",
   function:{name, arguments:"<JSON string>"}}]` and
   `finish_reason: "tool_calls"`. Streaming: emit each call in
   one `delta.tool_calls` (upstream surfaces calls atomically —
   technically off-spec vs OpenAI's per-character argument
   streaming, but canonical SDKs handle it).
5. Honour `tool_choice`: `"none"` (don't pass tools to chat
   template), `"auto"` (default), `"required"` (best-effort; no
   upstream hard-enforce surface), forced-name (system-prompt hint).

### Phase B — MCP routing + feedback loop (gated)

Gate: build `MCPClientPool` first (spawns server processes from
the config, exposes `listTools()` / `callTool(name:args:)`).

Then: enumerate live tools, merge with caller's `tools` (caller
wins on collision), execute returned `tool_calls`, append each
result as `role: "tool"` + `tool_call_id`, re-tokenise, continue.
Read `Libraries/MLXLMCommon/ChatSession.swift:433-452` for the
upstream reference loop before writing ours. Stop conditions:
max rounds (default 5), model emits plain text, or any tool
error (surface as `tool` message with `is_error: true`).

## Scope (in / out)

**In:** request decoding for `tools` / `tool_choice`; engine
migration to tool-aware `generate(...)`; `tool_calls` response
shaping (streaming + non-streaming); per-model format inference +
override; (Phase B) MCP dispatch loop.

**Out:** MCP client pool itself (prerequisite, separate ticket);
`parallel_tool_calls: false`; per-character argument streaming;
non-MCP tool backends.

## Acceptance

1. Phase A: round-trip integration test passes for **three formats**
   — `.json` (Qwen3), `.llama3`, `.mistral` — on a fixture
   conversation that forces a tool emission.
2. Legacy chat requests (no `tools`) return byte-identical
   responses vs main. Backward compat is non-negotiable.
3. `<tool_call>` envelope **never** appears in
   `choices[].message.content` — verify we route
   `ToolCallProcessor.processChunk(_:)`'s elided output, not raw
   chunks.
4. Phase B: end-to-end test against the upstream
   `@modelcontextprotocol/server-everything` completes a 2-round
   exchange.

## Risks

- **Engine-path migration.** `generateTokens(...)` returns
  `AsyncStream<TokenGeneration>`; the tool-aware overload returns
  `AsyncStream<Generation>`. The prompt-cache save path
  (`MLXSwiftEngine.swift:556-564`) needs careful porting —
  extracting final tokens from `Generation` events must produce
  the same `workingCache` semantics.
- **Format misdetection.** `ToolCallFormat.infer(...)` reads
  `config.json`; a repacked quant may have a stripped
  `model_type`. Plan per-model override (cross-ref
  `per-model-defaults-override.md`).
- **`tool_choice: "required"`** has no upstream hard-enforce —
  document as best-effort.

## Time / effort estimate

- Phase A (parse + surface, no MCP): **3–4 days**. Engine
  migration + response shaping dominate; parser ride-along is
  near-zero code.
- Phase B (MCP routing + loop): **3–5 days**, after the MCP
  client pool lands (separate ticket).
- Cross-ref work on #30 (reasoning separation): **0.5 day** to
  share the streaming helper once both ship.

---

## Decomposition

**GH issue:** [#15](https://github.com/buddhabelly/Mac-MLX/issues/15)
**Prereqs:** Phase A — none.
**Phase B prereq does not yet exist as a GH issue:** an MCP client
pool ticket (`FEATURE: MCP client connection pool`) must be filed
and shipped before Phase B is sized. **Action item:** file the MCP
pool ticket before Phase B leaves the queue.
**Cross-ticket coordination:** Phase A is independent. Phase B
blocked on the missing MCP-pool ticket. Cross-refs `#16
speculative-decoding.md` for the shared engine-path migration
(both move off the single-model `generateTokens(...)` path) —
~2 days of work amortised across the two tickets.

### Atomic sub-tasks (Phase A — parse + surface, no MCP)

1. **Decode `tools` and `tool_choice`** on
   `/v1/chat/completions` request — files:
   `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift`
   — test: full tools spec → engine-side `[ToolSpec]`.
2. **Engine-path migration** to tool-aware
   `MLXLMCommon.generate(... tools: ...)` overload — files:
   `MacMLXCore/Sources/MacMLXCore/Engine/MLXSwiftEngine.swift`
   — test: stream emits `.toolCall(...)` events on fixture
   prompt. **Coordinate with #16** — same engine-path migration.
3. **Route `ToolCallProcessor.processChunk(_:)` output** —
   elided content → `choices[].message.content`; structured
   tool-calls → `choices[].message.tool_calls` — files: handler
   — test: `<tool_call>` envelope NEVER appears in `content`.
4. **Per-model format inference + override** —
   `ToolCallFormat.infer(...)` reads `config.json`; allow
   per-model override (cross-ref `per-model-defaults-override.md`)
   — files: handler + config plumbing — test: stripped
   `model_type` → falls back to user-configured override.
5. **Round-trip integration tests for three formats**: `.json`
   (Qwen3), `.llama3`, `.mistral` — files: new
   `MacMLXCoreTests/Server/ToolCallingFormatTests.swift`
   — test: each format emits structurally correct `tool_calls`.
6. **Legacy-request byte-identity** test — files: existing
   handler tests — test: no-tools request → byte-identical
   stream vs main.

### Atomic sub-tasks (Phase B — gated on missing MCP pool ticket)

7. **(GATED) MCP client pool integration** — files: TBD;
   depends on MCP-pool ticket landing first.
8. **(GATED) Feedback loop**: emitter → MCP execute → re-prompt
   with `role: "tool"` result — files: handler — test: 2-round
   exchange against `@modelcontextprotocol/server-everything`.
9. **(GATED) Stop conditions**: max 5 rounds default, plain-text
   emission, or any tool error → surface as `tool` message with
   `is_error: true` — files: handler — test: each stop path.

### PR boundaries

Phase A is **one PR** (sub-tasks 1–6). Phase B is a **separate PR**
after the MCP-pool ticket ships.

### Risks (decomp lens)

Engine-path migration shares risk with #16 — if both planned in
parallel, one team owns the migration commit. Format misdetection
on repacked-quant `model_type` → handled by sub-task 4's override.
