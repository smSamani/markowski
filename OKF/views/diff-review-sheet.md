---
type: View
title: DiffReviewSheet
description: Modal review of an AI edit proposal — the line diff, and accept/discard actions.
resource: MarkView/Views/AI/DiffReviewSheet.swift
tags: [view, ai, diff]
status: stable
generated: { by: claude-code/sonnet-5, at: 2026-08-12T00:00:00Z }
---

# What it does

Presents an `AIEditProposal` (`summary`, `updatedDocument`,
`originalHash`, `status`) as a diff between the current document and
`updatedDocument`, computed by
[DiffEngine.computeDiff](../components/diff-engine.md) and rendered line
by line (`AIDiffView.swift` holds the actual added/removed/same line
rendering; `DiffReviewSheet.swift` is the sheet chrome — summary text,
scroll-to-first-change via `DiffEngine.firstChangedLine`, and the
accept/discard buttons).

# Accept path

Accepting goes through `AIEditProposal.textToApply(onto:)`, which
three-way merges the proposal's own change (`originalDocument` →
`updatedDocument`) onto the document as it is now, using
[ThreeWayMerge](../components/diff-engine.md). Edits the user made after
asking are kept; only when both touched the same lines does an alert offer
"Apply Anyway" (replace the document with the proposal) or Cancel. The diff
shown is the proposal's own change, so later typing is not displayed as
"removed". Revert merges the other way (`textToRevert(from:)`), so undoing
an AI change no longer discards what was written after it. Legacy proposals
without `originalDocument` apply only to the exact text their
`originalHash` was computed from. See the "Edit proposals and diff review" section of
[ai-assistant](../architecture/ai-assistant.md) for the full flow this
sheet sits at the end of.
