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

DocumentView checks proposal ownership and the file on disk before applying or reverting. It merges the proposal onto the live buffer. Independent line edits survive; overlapping edits leave the proposal and document intact. A merged application records its actual before/after text so Revert undoes only the change the user accepted.
