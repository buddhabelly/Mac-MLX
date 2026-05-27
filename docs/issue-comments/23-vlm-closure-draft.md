# Draft closing comment for #23

**Issue:** https://github.com/magicnight/Mac-MLX/issues/23
**Drafted:** 2026-05-27
**Status:** draft (not yet posted)

---

## What ships

VLM (vision-language model) support landed in full across the v0.4.1 three-PR split (Foundation → Engine → UI/Persistence/HTTP) and is included in the v0.5.0 release. Image + text input is wired end-to-end: chat UI image picker, multimodal HTTP on `/v1/chat/completions`, MLXVLM engine branch via `VLMModelFactory`, automatic `mlx → mlxVLM` format upgrade for 14 known VLM families, and conversation persistence that copies attached images into the conversation's directory.

## Specifics covered

- **Foundation (PR #33, v0.4.1 part 1):**
  - `ImageAttachment` value type — `eaeb8f0`
  - `ChatMessage.images: [ImageAttachment]` with backwards-compatible decode — `ad44c10`
  - `ModelFormat.mlxVLM` + library-scan upgrade via `config.json` model_type against `knownVLMTypes` (qwen2_vl, qwen2_5_vl, qwen3_vl, qwen3_5_vl, gemma3, smolvlm, smolvlm2, paligemma, pixtral, idefics3, fast_vlm, lfm2_vl, glm_ocr, …) — `9f241fe`
- **Engine (PR #34, v0.4.1 part 2):** `MLXSwiftEngine` branches between `LLMModelFactory` and `VLMModelFactory.shared.loadContainer`; `LoadedSupport.{none,llm,vlm}` tracks runtime modality; dedicated `runVLMGeneration` path; VLM messages map `images` to `UserInput.Image.url(URL)` for the model's `UserInputProcessor` — `deff928`. CI bumped to macos-26 / Xcode 26.4.1 for the MLXVLM build — `b801579`.
- **UI + Persistence + HTTP (PR #35, v0.4.1 part 3):**
  - Chat-input paperclip + `fileImporter` (jpeg, png, webp, gif, heic, bmp), disabled with explanatory tooltip on non-VLM models — `5c4d9c1`
  - `ConversationStore` copies images into `<conversations>/<conv-uuid>/images/` and tears down on delete — `16bfc17`
  - `HummingbirdServer` accepts OpenAI multimodal content arrays (`{type, text|image_url}`) and decodes `data:image/...;base64,...` URLs into tmpfile-backed `ImageAttachment`s, with caps (10 MB / image, 4 images / message) — `9897a54`
- **Tests:** `ModelLibraryManagerVLMTests`, `MLXSwiftEngineVLMTests`, `MLXSwiftEnginePreflightTests`, `ConversationStoreImagesTests` — all green at the v0.4.1 / v0.5.0 cut.
- **CHANGELOG:** see the v0.5.0 entry, lines 177–260, three VLM sub-entries.

## Follow-up tickets (if any gaps remain)

- **CLI `images: [base64]` field is stubbed but not yet wired through** (noted in CHANGELOG line 214: *"revisit in a follow-up"*). Worth a separate ticket if/when CLI multimodal becomes a priority — not a blocker for closing this issue.
- **Multimodal prompt-cache keys** don't fold image bytes (each VLM turn uses a fresh KV cache by design — CHANGELOG lines 222–225). Acceptable trade-off; revisit only if VLM throughput becomes a complaint.
- **Real VLM smoke loading** (e.g. SmolVLM-Instruct-4bit) is gated behind a manual run, not CI (CHANGELOG line 235). Acceptable given runner constraints; track separately if we want a CI fixture.

## Suggested action

Close the issue with the comment below.

---

## Comment body (paste into `gh issue comment 23`)

> Shipped in **v0.5.0** (rolled up from the v0.4.1 three-PR split: #33 Foundation, #34 Engine, #35 UI + Persistence + HTTP).
>
> End-to-end multimodal chat is live:
>
> - **Chat UI** — paperclip image picker in `ChatInputView` (jpeg/png/webp/gif/heic/bmp), inline 96pt thumbnail grid above the message bubble, disabled with explanatory tooltip when the loaded model isn't vision-capable. Image-only sends are valid on a VLM.
> - **Engine** — `MLXSwiftEngine` routes vision-language models through `MLXVLM.VLMModelFactory.shared.loadContainer` (vs `MLXLLM.LLMModelFactory` for text). Runtime modality is tracked in a `LoadedSupport` enum; `runVLMGeneration` maps `ChatMessage.images` to `UserInput.Image.url(URL)` so the VLM's `UserInputProcessor` injects image tokens correctly.
> - **Model detection** — `ModelLibraryManager` reads `config.json` `model_type` and upgrades `.mlx` → `.mlxVLM` for 14 known VLM families (qwen2_vl, qwen2_5_vl, qwen3_vl, qwen3_5_vl, gemma3, smolvlm, smolvlm2, paligemma, pixtral, idefics3, fast_vlm, lfm2_vl, glm_ocr, …).
> - **HTTP server** — `/v1/chat/completions` accepts OpenAI's multimodal content array (`{"type":"image_url","image_url":{"url":"data:image/png;base64,…"}}`); base64 data URLs are decoded into tmpfile-backed `ImageAttachment` values (caps: 10 MB per image, 4 images per message).
> - **Persistence** — `ConversationStore` copies attached images into `<conversations>/<conv-uuid>/images/` on save and tears the directory down on conversation delete.
> - **Tests** — `ModelLibraryManagerVLMTests`, `MLXSwiftEngineVLMTests`, `MLXSwiftEnginePreflightTests`, `ConversationStoreImagesTests`.
>
> See the [v0.5.0 CHANGELOG entries](https://github.com/magicnight/Mac-MLX/blob/main/CHANGELOG.md#050---2026-05-10) — search for the three "VLM" sub-entries.
>
> Known follow-ups (tracked separately, not blockers): the CLI's `images: [base64]` plumbing is still stubbed, multimodal prompt-cache keys don't fold image bytes (fresh KV cache per VLM turn by design), and real-model VLM smoke tests are gated behind a manual run rather than CI.
>
> Closing.
