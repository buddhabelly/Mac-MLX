# FEATURE: `/v1/embeddings` endpoint — OpenAI-compatible embeddings API

**Status:** draft (not yet a GH issue)
**Touches:**
- `MacMLXCore/Package.swift` — **add product**
  `.product(name: "MLXEmbedders", package: "mlx-swift-lm")` to
  `MacMLXCore`'s dependencies (line 21-26). Today only `MLXLLM`,
  `MLXVLM`, `MLXLMCommon` are imported; `MLXEmbedders` is **not**
  currently exposed.
- `MacMLXCore/Sources/MacMLXCore/Server/HummingbirdServer.swift`
  — new `POST /v1/embeddings` route registration (next to
  line 483); `EmbeddingsRequest` / `EmbeddingsResponse` structs
  in the request-types block (line 8-170); new
  `handleEmbeddings(...)` handler
- `MacMLXCore/Sources/MacMLXCore/Engine/` — **new file**
  `MLXEmbeddingEngine.swift` (per the architectural decision below)
- `HummingbirdServer` — server holds an `embeddingEngine:
  MLXEmbeddingEngine?` alongside its current `engine:
  InferenceEngine`
- Settings — `defaultEmbeddingModel: String?`; persist the
  currently-loaded embedding model id

**Cross-refs:**
- Sibling: `model-card-display-ui.md` (Group B) — embedding
  models need a different card layout (no chat template, no
  `max_tokens`; has output-dim, pooling strategy). Coordinate
  the card schema.
- Sibling: `model-ttl.md` / `auto-unload-jit.md` (Group A) —
  embedding model is a **second** loaded artefact; participates
  in TTL eviction independently of the chat model.

---

## Problem

Mac-MLX serves `/v1/chat/completions` but no `/v1/embeddings`.
Local RAG pipelines, vector-DB loaders, semantic-search tools,
and any LangChain / LlamaIndex / Continue setup wanting
all-local mode falls back to OpenAI or runs a second server
(typically `nomic` via Ollama) just to fill this gap.

## Upstream already has a separate embedder library

Critical scoping fact: mlx-swift-lm ships **`MLXEmbedders`** as
a sibling library to `MLXLLM` / `MLXVLM`. **It is not part of the
language-model surface** — different types, different protocol,
different container:

- `Libraries/MLXEmbedders/EmbedderModelContainer.swift:29` —
  `EmbedderModelContainer` (a `final class`, not the actor-y
  `ModelContainer` the LLM/VLM path uses)
- `Libraries/MLXEmbedders/EmbeddingModel.swift:13` — protocol
  `EmbeddingModel: BaseLanguageModel` with signature
  `(inputs, positionIds, tokenTypeIds, attentionMask) ->
  EmbeddingModelOutput`
- `Libraries/MLXEmbedders/ModelFactory.swift:131-218` —
  `EmbedderModelFactory.shared` plus a curated registry:
  `bge_micro`, `bge_small`, `bge_base`, `bge_large`, `bge_m3`,
  `minilm_l6`, `minilm_l12`, `nomic_text_v1`, `nomic_text_v1_5`,
  `snowflake_xs`, `snowflake_lg`, `mixedbread_large`,
  `multilingual_e5_small`, `gte_tiny`, `qwen3_embedding`
- `Pooling.swift` — handles mean / CLS / last-token pooling

Verified by grep: `Package.swift:21-30` does **not** declare
`MLXEmbedders` as a product. Step zero is the package wiring.

## Proposed solution / Task

### Architectural decision — declare it up front

Three shapes for hosting embeddings:

| Option | Description | Blast radius |
|---|---|---|
| **A** | Sibling actor `MLXEmbeddingEngine: Actor` with its own narrow `embed(_:)` API; **does not** conform to `InferenceEngine` | Smallest. Two engines coexist. Server holds both. |
| B | Extend `InferenceEngine` with optional `embed(_:)`; default-throws | Touches every engine impl (SwiftLM / Python adapters) |
| C | Bolt embeddings onto `MLXSwiftEngine` (it holds `EmbedderModelContainer?` alongside `LoadedSupport`) | Conflates concerns; complicates TTL / unload |

**Recommendation: A.** Embedding models lack `generate(...)`
semantics (no streaming, no chat template, no sampling). Forcing
them into `InferenceEngine` poisons the protocol with optional
methods. A separate actor with a narrow protocol composes
better; GUI's TTL / unload logic stays per-engine.

### Engine

New `MLXEmbeddingEngine` actor:

- `load(_ model: LocalModel) async throws` — uses
  `EmbedderModelFactory.shared.loadContainer(from: directory,
  using: HuggingFaceTokenizerLoader())` (same loader as
  `MLXSwiftEngine.swift:174`)
- `embed(texts: [String], normalize: Bool = true) async throws ->
  [[Float]]` — follows the README pattern at
  `MLXEmbedders/README.md:6-51`: batch, pad to max length, build
  attention mask, call model, apply pooling
- `unload()`, `loadedModel`, `status` — mirror `InferenceEngine`'s
  shape so existing status surfaces are reusable

### HTTP route

`POST /v1/embeddings` request (OpenAI spec):

```json
{
  "model": "nomic-embed-text-v1.5",
  "input": "string" | ["array","of","strings"],
  "encoding_format": "float" | "base64",
  "dimensions": 768
}
```

Response: `{object:"list", data:[{object:"embedding", index, embedding:[…]}, …], model, usage:{prompt_tokens, total_tokens}}`.

Implementation:

1. Decode `input` as `String` or `[String]` (same multi-form
   trick the chat handler uses for `content` at line 35-60).
2. Resolve `model` against the embedding registry; cold-swap if
   needed (mirror chat handler's `ensureModelLoaded` at
   line 714-737).
3. Call `embeddingEngine.embed(texts:normalize:)`.
4. `encoding_format == "base64"`: encode each `[Float]` as
   little-endian float32 bytes → base64. Default `"float"`
   returns the raw JSON array.
5. `dimensions < model_dim`: truncate (matryoshka pattern;
   nomic-v1.5 and bge-m3 support; others return 400). Capability
   tracked per-model in registry.
6. `usage.prompt_tokens` = sum of tokenizer output lengths.

## Scope (in / out)

**In:** `/v1/embeddings` route, float + base64 formats, single
string / array input, cold-swap on `model`, sibling
`MLXEmbeddingEngine` actor, Package.swift `MLXEmbedders` wiring.

**Out:** `dimensions` for non-matryoshka models (400);
hybrid checkpoints (Qwen3-Embedding can do both — defer); reranker
endpoints; image / CLIP embeddings; Ollama `/api/embeddings`
shape (follow-up); streaming (n/a).

## Acceptance

1. `POST /v1/embeddings` with single string against
   `nomic-embed-text-v1.5` returns a 768-dim float array.
2. Array input returns one embedding per input in `data[]`,
   indices stable.
3. `encoding_format: "base64"` returns base64 little-endian
   float32 bytes; round-trip-decoded values match the float form.
4. Cold-swap works: first `model: A`, second `model: B`; second
   returns B's embeddings, first unloaded between.
5. Chat completions still work after an embedding request — the
   two engines coexist without stomping each other.
6. Three families round-trip: **bge-small**,
   **all-MiniLM-L6-v2**, **nomic-embed-text-v1.5**.

## Risks

- **Package.swift exposure.** Adding `MLXEmbedders` increases
  compile time and binary size. Worth the cost — flag for
  review.
- **Pooling strategy per model.** Different models pool
  differently (CLS / mean / last-token). The upstream registry
  encodes this per-config, but a user-supplied embedder dir
  might lack metadata. If `poolingStrategy` is nil at load,
  reject with a clear message.
- **Tokenizer prefix conventions.** Some nomic variants require
  `"search_query: …"` / `"search_document: …"` prefixes (see
  upstream README line 16-21). OpenAI clients won't send them.
  Start by documenting the limitation in the model card; revisit
  if RAG-tool authors complain — possible follow-up: off-spec
  `task_type` extension.
- **Model registry collision.** The chat-model registry today
  resolves names like `qwen3-embedding-0.6b` as chat models. The
  embedder registry needs its own resolution path —
  `/v1/models` should distinguish (add a `type` field or expose
  `/v1/embedding_models`).
- **Memory budget when both engines hold models.** Chat 70B +
  500MB embedder is fine. Doc the worst case; lean on TTL
  eviction.

## Time / effort estimate

- Package.swift wiring + `MLXEmbeddingEngine` actor: **1.5 days**
- HTTP route + request/response + base64 codec: **1 day**
- Cold-swap on `model` (mirror existing pattern): **0.5 day**
- Tests for three families + base64 round-trip: **1 day**
- Settings + GUI picker (separate from chat picker): **1 day**
- Total: **~5 days**.
