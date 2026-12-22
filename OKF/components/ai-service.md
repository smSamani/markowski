---
type: Swift Type
title: AIService
description: The @MainActor ObservableObject owning the AI conversation, provider selection, model list, and request state machine.
resource: MarkView/Services/AI/AIService.swift
tags: [component, ai, state-machine]
status: stable
generated: { by: claude-code/sonnet-5, at: 2026-08-12T00:00:00Z }
---

# What it does

`AIService` manages provider adapters, conversations, request state, proposals
and the model picker. It checks that a model supports current images before
adding a turn to the transcript.

# Model refresh

The picker caches only the presence of credentials and reads the enabled
model IDs once per provider. Saving, deleting or retrying a key in settings
triggers a refresh. Each request retrieves the key again. Refresh skips
unconfigured providers and the development mock. A newer refresh supersedes
an older one. A selection that still exists keeps its provider and ID and
receives refreshed capabilities. Otherwise the saved ID and then the first
available model determine the selection.

# The selected model picks the provider

The picker lists every configured provider in one flat list, so a
selection can cross providers. `requestProviderType` is
`selectedModel?.provider ?? activeProviderType`, and `sendMessage` routes
through that provider and reads *its* Keychain account. Routing by
`activeProviderType` instead is how a Gemini request could be sent with
an OpenAI key. `missingKeyProvider` reports the provider a request would
use when it has no key, which is what the sidebar gates on.

# Streaming preview

`streamingPreview` extracts a display-ready partial string from the raw
in-flight `.streaming(text:)` state via
`AIService.extractPartialContent`, so [AIAssistantSidebar](/views/ai-assistant-sidebar.md)
can render incremental Markdown instead of raw provider-specific
streaming chunks. It reads chat `content`. During edits, `streamingProgressNote`
reports that a proposal is being prepared. The model's `summary` appears only
alongside a validated proposal that changes the document. A failed operation,
including a failed repair, leaves the error in the request state.

# Preserving partial answers

`commitPartialResponse` appends whatever prose already arrived to the
conversation before entering `.cancelled` or `.failed`, so stopping a
response — or a mid-stream failure — leaves the text the user was
reading in the transcript. The same path salvages a truncated envelope:
a response cut off at the model's output limit is reported as such rather
than discarded as unreadable.

# Local lookups

`localSearchTerm(from:)` answers literal "where …" questions from the
in-memory [DocumentIndex](document-index.md) without a network call. The
rule is deliberately narrow — a prompt merely *containing* "find",
"mention", or "talk about" used to be intercepted, so requests like "find
the typos and fix them" never reached the model. Prompts carrying an
action verb ("should I", "rewrite", "summarize", …) are always sent on.

# In-flight tracking

`isRequestInFlight` is derived from `currentState`
(`true` for `.preparing/.thinking/.streaming/.validating/.applying`),
and `activeTask: Task<Void, Never>?` holds the in-flight streaming task
so a new request or a user-initiated cancel can supersede it.

Superseding a request or changing the active chat invalidates its generation. A late stream cannot append to the replacement chat. Stop in the same chat can still commit partial prose. Stream termination cancels the provider producer task.

A failed operation batch can be repaired once. The request keeps its captured document ID, baseline, selection, provider and handles. Both attempts share one task, so Stop or a session change covers either. Usage with provider evidence or partial output is recorded on exit. A repair is budgeted again before it starts. Test fixtures can inject providers, credentials and an isolated usage store.

In selection-only mode the service validates an exact, unique UTF-8 range before sending. For an Editor selection, the range comes from the visible text and the parser's source spans. Only the corresponding Markdown excerpt is indexed for block handles and sent with the current prompt. The service refuses a mapped excerpt that would include hidden data such as link destinations. The initial history is empty. A repair can refer to that attempt. The complete baseline stays on the device for Apply and Revert.

Request preparation builds the Markdown snapshot and handle listing off the main actor. Operation proposals reuse original source bytes for surviving untouched blocks and gap bytes for surviving boundaries. Independent block replacements retain selectable patches in the saved proposal. Structural changes and edits that require a shared separator are reviewed together.
