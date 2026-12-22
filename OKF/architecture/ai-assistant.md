---
type: Architecture
title: AI assistant
description: How the AI provider abstraction, streaming, and the edit-proposal/diff-review loop fit together.
resource: MarkView/Services/AI/AIService.swift
tags: [architecture, ai, diff]
status: stable
generated: { by: claude-code/sonnet-5, at: 2026-08-12T00:00:00Z }
---

# Provider abstraction

[AIProvider](/components/ai-provider.md) is a small protocol
(`fetchModels`, `streamResponse`, `testConnection`) implemented by
`GeminiProvider`, `OpenAIProvider`, `AnthropicProvider`, the shared
`OpenAICompatibleProvider` used by OpenRouter/Mistral/Groq/xAI/DeepSeek,
and `MockAIProvider` (used for UI development and tests without live API
calls). [AIService](/components/ai-service.md)
is the `@MainActor` owner: it holds the active provider type, the model
list, the conversation, and the current `AIRequestState`.

A request is routed by the *selected model's* provider, not by whichever
provider was toggled last — the model picker is one flat list across
providers, so those two can disagree.

# The response envelope

Every provider is given the same prompt, built once by
`AIPromptBuilder.systemInstruction`, and must answer with one JSON object:

| `type` | Payload |
| --- | --- |
| `chat_response` | `content` (Markdown) |
| `document_reference` | `content`, `location: { heading, quote, startLine, endLine }` |
| `document_operations` | `summary`, `operations` — scoped changes addressed by block handle |
| `document_edit` | `summary`, `updated_document` (legacy; still accepted) |

For an empty file the block listing contains an explicit `EMPTY DOCUMENT`
insertion target. The assistant is instructed to return `insertBlock` with
no `after` handle, and that one operation may carry a complete multi-block
Markdown document. The decoder expands and inserts all blocks in order,
covering first-write requests such as a heading followed by Mermaid and code.

`location.quote` must be verbatim source text: it is what
[DocumentIndex](/components/document-index.md) and the renderer match on.
The schema deliberately has **no `blockId`** — a model cannot know the
renderer's IDs, and when the prompt showed one it was copied literally,
resolving every reference to the top of the document. `AIService` drops
any `blockId` a model sends.

# API keys never touch the document or defaults in plaintext

Each provider has its own stable `keychainAccount` (for example
`gemini_api_key`, `anthropic_api_key`, or `groq_api_key`).
[KeychainService](/components/keychain-service.md)
stores keys in macOS Keychain and migrates legacy base64 preferences on successful secure storage. The
[AISettingsView](/views/ai-settings-view.md) is the only place keys are
entered.

# Model catalog and provider scoping

The sidebar model picker is searchable and combines configured providers in
one vertical list, with each row carrying its provider logo. Every connected
provider's catalog is fetched from its live Models endpoint; Gemini additionally
requires `generateContent` support. Settings exposes that filtered catalog as
searchable checkboxes. `AIModelPreferences` persists an explicit allow-list;
on first connection only up to three recent non-preview models are selected,
while the user can opt into or remove any other text model.
Only checked models from providers with a stored API key reach the composer.
Audio,
realtime, transcription, speech, image, embedding, moderation, and related
non-text families are filtered out. When a provider has no configured key,
its models are omitted from the picker rather than shown as an empty provider.
`MockAIProvider` remains an internal test fixture; its development-only
models are not exposed in the user-facing picker.

The composer and service check image support before sending. Gemini uses
`inline_data`, OpenAI and compatible providers use `image_url`, and
Anthropic uses base64 image blocks. Catalogs can advertise support via
[Anthropic model capabilities](https://platform.claude.com/docs/en/api/models/list)
or [OpenRouter input modalities](https://openrouter.ai/docs/guides/overview/models).
Compatible and Anthropic adapters keep omission markers for earlier image turns.
A validation repair includes the original images once on the current request.

# Request lifecycle

## Token accounting and local limits

Provider streams carry text and, when the API supplies it, an authoritative
input/output token usage event. OpenAI requests `include_usage`; Gemini reads
`usageMetadata`; Anthropic and OpenAI-compatible streams consume usage objects
when those services include them. If a service omits usage, Markowski stores a
clearly marked conservative estimate rather than presenting it as exact.

`AITokenUsageStore` keeps a separate ledger and `AIModelTokenPolicy` for every
model. A model may have no limit or its own numeric cap, with an explicit reset
schedule: Manual keeps the counter until the user presses Reset now, while Daily
resets it automatically at local midnight. Before a request, `AIService`
estimates the complete input (document, selection, recent history, prompt, and
images), blocks an exhausted model, and caps the requested output to the
remaining allowance; after completion it records the provider's real usage.
Settings exposes these controls inline under each model rather than using shared
provider pools. Known reasoning models also expose Low / Medium / High effort;
that selected effort is passed to supported OpenAI-style request APIs.

The usage meter is local to requests sent by this app and key. It does not claim
to represent traffic generated elsewhere; an organization-wide OpenAI usage
view would require separate organization/admin credentials.

`AIRequestState` is the state machine driving the sidebar UI:

```
idle → preparing → thinking → streaming(text) → validating → proposedEdit(proposal)
                                                              ↘ applying → idle
                                                    (or) failed(message) / cancelled
```

Streamed text is parsed incrementally by
`AIService.extractPartialContent` so the [AIAssistantSidebar](/views/ai-assistant-sidebar.md)
can render partial Markdown while a response is still arriving. Partial chat
answers survive cancellation and failure. An edit summary enters the
conversation only after the proposal passes validation. Pinned Editor
selections use [the snapshot's source spans](/components/ai-document-operations.md)
to constrain the change even when Markdown syntax is hidden on the canvas.

Failures carry the provider's own words: a non-200 becomes an
`AIProviderError.httpStatus` holding the status and the API's `error.message`,
so the sidebar distinguishes a rejected key from a missing model from a
quota trip.

# Edit proposals and diff review

When the assistant's response includes a document rewrite, it becomes an
`AIEditProposal` (`summary`, `updatedDocument`, `originalDocument`, `originalHash`,
`status: pending|applied|discarded|reverted`). `originalHash` is the same
SHA-256 hash produced by
[DocumentSafetyService](/components/document-safety-service.md), to identify the original contents. Three-way merge preserves independent changes to the live document. [DiffEngine](/components/diff-engine.md)
computes an LCS-based line diff between the current text and
`updatedDocument`, rendered by [DiffReviewSheet](/views/diff-review-sheet.md)
and [AIDiffView](/views/diff-review-sheet.md) before the user accepts or
discards it. The original snapshot remains attached to the committed proposal,
so the latest AI change supports a guarded Revert. Native Undo remains available via the macOS Edit menu.

# Content blocks, not just chat bubbles

`AIMessage.blocks` is a list of `AIContentBlock` (`markdown`,
`documentReference`, `editProposal`, `status`, `error`) rather than one
flat string, so the sidebar can give a cited document location or a diff
its own UI treatment instead of collapsing everything into prose. Legacy
messages without `blocks` are synthesized on the fly from
`content`/`documentLocation`/`editProposal` (`AIMessage.contentBlocks`).

Each new proposal carries a document identifier. Saved files use a hash of their standardized path, and an untitled window uses its own identifier through first save in that window. Historical proposals without an identifier can be reviewed. Applying or reverting requires a match with the current document as well as the content and disk checks.

The system instruction labels document and selection data with delimiters chosen to avoid literal closing tags in the text. Validation and user review remain necessary. For invalid block operations, the service can request one correction in the same cancellable task, after recording the prior usage and checking the remaining budget. Anthropic requests opt into ephemeral system-prompt caching. Its input, cache, and cumulative output counters are combined across stream events; prices and cache hits depend on the provider.

Anthropic text history keeps a marker for earlier image attachments and combines adjacent same-role text in order. Image bytes from another provider’s chat history stay local.
