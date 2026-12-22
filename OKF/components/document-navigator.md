---
type: Swift Type
title: DocumentNavigator
description: The @MainActor ObservableObject that owns the document index, search state, and drives scroll-sync between source and preview.
resource: MarkView/Services/Navigation/DocumentNavigator.swift
tags: [component, navigation, search]
status: stable
generated: { by: claude-code/sonnet-5, at: 2026-08-12T00:00:00Z }
---

# What it does

Holds a [DocumentIndex](document-index.md), the current `searchQuery`
and `searchMatches`, and weak references to the live `WKWebView` and
`NSTextView` so it can drive either without owning them.

Also defines `PreviewBridge`, a small wrapper that turns Swift calls
(`scrollToBlock`, `highlightSearchMatches`, `setCurrentSearchMatch`,
`clearSearch`, `find`) into `evaluateJavaScript` calls against the
renderer page described in
[rendering-pipeline](/architecture/rendering-pipeline.md).

# Key methods

- `updateDocumentText(_:)` invalidates the block index. Navigation builds it
  on demand. Native search counts refresh after edits without moving the caret.

- `navigateToLocation(_:text:viewMode:reduceMotion:)`: resolves the
  location via the index, then tells the preview to try the quote, heading,
  and resolved block until one is visibly found, or scrolls the source
  `NSTextView` to the resolved line. The candidate fallback keeps Mermaid
  citations navigable after their source has rendered into SVG.
- `refreshSearch` coalesces queries for 100 ms and ignores superseded results.
  `DocumentSearch` scans native text off the main actor, tracking line numbers
  in one pass. Preview gets its count from `highlightSearchMatches`.
- Next and previous use `matchCount` for the active surface. Native views
  select, scroll and show a find indicator without pinning a chat quote.
  Preview calls `setCurrentSearchMatch` to reveal the group.

# Deferred source scroll

If `navigateToLocation`/`scrollSourceToLine` fires before the source
`NSTextView` has attached (`sourceTextView` is `nil`), the target line is
stashed in `pendingSourceLine` and applied later via
`sourceViewReady()`, called once the view appears.
