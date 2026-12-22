---
type: View
title: FindBarView
description: In-document search bar — query field, match count, and next/previous navigation.
resource: MarkView/Views/Search/FindBarView.swift
tags: [view, search]
status: stable
generated: { by: claude-code/sonnet-5, at: 2026-08-12T00:00:00Z }
---

# What it does

The bar occupies its own row above the document so it cannot cover a result.
The window's Find command presents the bar and focuses its field. Typing calls
`setQuery` on [DocumentNavigator](../components/document-navigator.md).
While the query runs, a progress indicator replaces the counter. The counter
uses `matchCount` and `selectedMatchIndex` for the active view. Return moves
forward, Shift+Return moves backward, and Escape cancels pending searches
and clears highlights. The window also provides ⌘G and ⇧⌘G.
