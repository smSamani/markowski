# Markowski — AI product review (Claude, 2026-12-09)

Scope: the whole app, with depth on the AI assistant (the agentic part:
prompt → JSON envelope → validated block operations → diff review → apply).
Written to be merged with the parallel Codex review (see the last section).

**Method.** Code read end to end for `Services/AI`, `Services/Document`,
`Services/Diff`, `Services/Security`, the AI views and `DocumentView`; HIG
check with the `hig42-design` skill; audit style from `ponytail-audit`.
There is no Mac in this environment, so the app was **not run** and the
UI was not seen. Instead, the Foundation-only core (parser, serializer,
operations, diff, AI parsing, `AIService` itself) was compiled with Swift
6.1 on Linux and **72 XCTests** run: all 55 existing tests that can run
off-Mac, plus 17 new regression tests. The new tests were checked to fail
against the old code.

Severity: **P0** = data loss / security, **P1** = wrong result or money,
**P2** = quality.

---

## 1. Fixed in this branch (`claude/intelligent-newton-4m27di`)

| # | Sev | Finding | Fix |
|---|---|---|---|
| 1 | P0 | **Applying a proposal could erase the user's edits.** The stale check (`AIAssistantSidebar.applyProposal`) hashed the file *on disk*, not the open document. Typing done after asking was overwritten wholesale by `updatedDocument`; unsaved typing done *before* asking raised a false "file changed" alert. The Source-mode `AIDiffView` accepted with no check at all, and **Revert** restored the old snapshot, wiping everything written since. | `ThreeWayMerge` (diff3) in `DiffEngine.swift`; `AIEditProposal.textToApply(onto:)` / `textToRevert(from:)`; both apply paths and revert go through it. Only overlapping edits raise a "Document changed" alert with an explicit "Apply/Revert Anyway". |
| 2 | P0 | **API keys stored in plaintext.** `KeychainService` wrote the key base64-encoded into `UserDefaults` whenever `SecItemAdd` failed. With `kSecUseDataProtectionKeychain` that is the *normal* outcome for an ad-hoc-signed build (missing keychain-access-groups entitlement). Delete-then-add could also lose a working key. | Data-protection keychain, then the login keychain; never plaintext; errors surfaced in Settings; `SecItemUpdate` before add; legacy plaintext keys migrated and deleted; reads cached in memory (it was ~16 Keychain IPCs per picker render). |
| 3 | P1 | **Partial replies leaked into the wrong chat.** `startNewChat` / `openChat` cancelled the task but didn't bump `requestGeneration`, so the cancelled stream appended its partial text (and set "Cancelled") in the *next* chat, which was then saved into that chat's history. Deleting the current chat mid-stream did the same. | `abandonActiveRequest()` cancels and disowns. |
| 4 | P1 | **Stop didn't stop.** No provider set `continuation.onTermination`, so the inner `Task` kept downloading the HTTP stream to the end; the model kept generating and the user kept paying. | All 5 providers cancel their task on termination. |
| 5 | P1 | **Token limits could be bypassed.** Usage was recorded only on success; stopped or failed requests that streamed thousands of tokens didn't count. | Usage is recorded on every exit (estimated when the provider sent none). |
| 6 | P1 | **AI table row edits hit the wrong row.** The prompt says "row 0 is the header row", and `setCell` follows that, but `insertTableRow` / `deleteTableRow` passed `at` straight to the body-row index: "delete row 1" deleted row 2. | Header-inclusive numbering in the decoder; deleting the header is refused as `headerRow`; descriptions show the row number. |
| 7 | P1 | **Batches came out in the wrong order.** Two `insertBlock` after `b2` were inserted in reverse; an insert after a `replaceBlock` that expanded into several blocks landed *inside* the replacement. | `InsertionCursor` chains insertions per anchor; `"after": "end"` appends (models reach for it to append). |
| 8 | P1 | **Prompt injection via the opened file.** The document went into the system prompt unfenced, so a file saying "ignore previous instructions…" read as instructions. | `<document>` / `<selection>` fences plus a SECURITY rule. The diff review is still the final gate. |
| 9 | P2 | Prose around the JSON ("Here are the changes: ```json …```") was shown raw. | `AIResponseParsing.envelope` extracts an object that has a string `type`. |
| 10 | P2 | Escape repair corrupted code (`"é"` in a snippet), decoded bare look-alikes in identifiers, and broke emoji surrogate pairs (`😀`). | Code spans and fences skipped; the bare form is decoded only for non-Latin characters not glued to a letter; surrogate pairs handled, in partial streaming too. |
| 11 | P2 | One malformed operation ended the turn with an error the user couldn't act on. | **Self-repair:** the request is re-sent once with the model's answer plus the exact validation error. |
| 12 | P2 | Anthropic re-billed the whole document every turn; a 6-message window could start with an assistant turn or contain empty turns. | `cache_control` on the system prompt (cached reads cost about 10%), cached tokens counted; history sanitised. |

## 2. Open findings (not fixed yet)

### Engineering

| Sev | Finding | Suggested fix | Effort |
|---|---|---|---|
| P1 | **No structured outputs.** JSON is requested in prose; OpenAI uses only `json_object`, while Anthropic and Gemini get no schema at all. Malformed and truncated envelopes are the most common failure. | OpenAI `response_format: json_schema` (strict); Anthropic tool use with a single `respond` tool; Gemini `responseSchema`. Keep the parser as a fallback. | M |
| P1 | **No retry/backoff** for 429, 5xx or Anthropic 529 "overloaded"; one transient error ends the turn. | Retry before the first token with exponential backoff and jitter, honoring `Retry-After`. | S |
| P1 | **`AIService` isn't testable.** Providers are hard-wired, so the request lifecycle (cancel, chat switch, repair, usage) has no tests. | Inject a provider factory, and use `MockAIProvider` in tests. | S |
| P1 | **No CI.** Nothing runs the 200+ tests on push. | A GitHub Actions `macos` job running `xcodebuild test`, plus the Linux harness (`swift test`) for the pure core. | S |
| P2 | Whole document sent every turn; history hard-cut at 6 messages, no summary. | Outline plus relevant blocks for large documents; summarise older turns. See agentic gap A. | M |
| P2 | OpenAI history re-sends previous turns' images (base64) every request, and the token estimate ignores them. | Send images only on the turn they were attached, or include them in the estimate. | S |
| P2 | A literal `</document>` inside a file closes the fence early. | Escape or rename the tag per request (random suffix). | S |
| P2 | A user message stays in the transcript when the pre-flight check fails (no model, no key, limit reached). | Add the message only once the request starts, or attach the error to it. | S |
| P2 | `refreshModels` fetches providers sequentially and swallows errors (an empty list with no reason). | `withTaskGroup`, plus a per-provider error shown in Settings. | S |
| P2 | SSE parsers require `"data: "` with a space; the spec allows `data:`. | Accept both. | S |
| P2 | Chat history (with images) is stored unencrypted in Application Support, with no size cap or retention. | A retention setting and size cap; say in the privacy notice where chats are stored. | S |

### Design / HIG (from `hig42-design`, by code reading; not seen on screen)

| Sev | Finding | Suggested fix |
|---|---|---|
| P1 | **197 hard-coded `.font(.system(size:))`.** These ignore the macOS text-size setting (accessibility). | Use text styles (`.body`, `.callout`, `.headline`); macOS body is 13pt. |
| P1 | **Accessibility labels:** 22 `accessibilityLabel` across about 139 buttons; many icon-only buttons rely on `.help`, which VoiceOver doesn't read as a label. | Add a label to every icon-only button. |
| P1 | **Keyboard shortcuts live in hidden background buttons**, not the menu bar; there is no AI menu. The HIG says every toolbar action needs a menu command. | A `CommandMenu("Markowski")` with Ask, New Chat, Stop, Apply, Discard, Revert, Show History, Toggle Assistant (⌘⌥A); move the existing shortcuts there. |
| P2 | Header entrance uses a bouncy spring (damping 0.58). | `.smooth` or `.snappy` for a utility app; already reduce-motion aware. |
| P2 | Deployment target is macOS 14, so no Liquid Glass. | `#available(macOS 26, *)` glass on the toolbar and inspector chrome only (`liquid-glass-swiftui`); never on chat bubbles or the document canvas. |

## 3. Agentic-AI gap analysis (against current practice for AI products)

Markowski already does the hard part well: a scoped edit language, handles
instead of IDs, all-or-nothing batches, human review before apply, and now
merge-safe apply. What's missing is mostly *agency*, *verification* and
*operations*.

| | Gap | Why it creates value | Size |
|---|---|---|---|
| A | **Tool-using agent loop** instead of one-shot JSON: tools `outline()`, `read(blocks)`, `search(query)`, `propose(ops)`, run in a bounded loop (for example ≤ 6 steps) with a step trace. | Works on documents larger than the context window, gives cheaper turns (no full document each time), and handles multi-step requests ("reorganise by topic, then add a summary"). | L |
| B | **Per-change accept/reject.** `changes[]` already lists each operation; make each one a checkbox and apply only the checked ones. | Users rarely want all-or-nothing; this is the standard pattern in AI editors. | M |
| C | **Run trace / observability panel**: model, latency, tokens, cost, repair attempts and the decoded operations for each turn. | Builds trust and helps debugging; affectUI's "agent run / trace" patterns, done natively in SwiftUI. | M |
| D | **Eval harness**: a golden set of (document, prompt) → expected operations, run against each provider on every prompt change. Track decode-failure and repair rates. | Prompt changes currently ship untested; this is the main quality lever for an LLM product. | M |
| E | **Local and on-device models**: Ollama or LM Studio (an OpenAI-compatible base URL, nearly free given `OpenAICompatibleProvider`), and Apple Foundation Models on macOS 26. | Privacy, offline use, zero cost for small edits; a strong story for a native Mac app. | S (local) / M (on-device) |
| F | **Workspace context**: @-mention other files or a folder, so questions can span documents. | Multi-document notes are the main use case for a Markdown app. | M |
| G | **MCP**: a client (let the assistant call user-configured tools) and/or a server (expose open documents and operations to other agents such as Claude or Codex). | Puts Markowski in the agent ecosystem; the operation layer is already an MCP-shaped API. | M–L |
| H | **Inline AI in the editor**: selection → rewrite in place with an accept/reject ghost diff; `/` commands. | Fewer round-trips through the sidebar; this is where users expect AI in an editor. | M |
| I | **Custom instructions and memory**: a global and per-document style guide ("formal Persian", "American spelling"). | Consistent output without repeating preferences. | S |
| J | **Link safety in review**: flag external links the AI added or changed. | Covers the remaining prompt-injection risk (exfiltration and phishing links). | S |
| K | **Persian-first agent tools**: a proofreading pass (half-space, digits, punctuation) as an agent tool built on `PersianTextTools`. | A differentiator the existing tools already support. | S |

## 4. Suggested roadmap

1. **Now (S, high value):** retry/backoff (§2), injectable provider + lifecycle tests, CI, the AI menu and accessibility labels, local models (E), link safety (J).
2. **Next (M):** structured outputs, per-change accept (B), run trace (C), eval harness (D), custom instructions (I), text styles.
3. **Then (L):** tool-using agent loop (A), workspace context (F), MCP (G), inline AI (H), on-device model.

## 5. Merging with the Codex review

When the Codex analysis arrives, merge per finding:

- **Same finding** in both: keep one row, note "both". Agreement raises confidence.
- **Only one reviewer** has it: verify against the code before acting; add a test when it's a bug.
- **Already fixed** here (§1): check the fix against Codex's description of the failure.
- **Conflicting recommendations**: record both, decide by value ÷ effort, and note the decision here.

Then implement the combined roadmap in priority order on this branch.
